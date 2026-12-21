//! Unified 3-universe SQLite store (WAL + FTS5) and atomic JSON backup/restore.

use std::collections::{BTreeMap, HashMap, hash_map::Entry};
use std::path::Path;
use std::sync::{Arc, Mutex};

use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use uuid::Uuid;
use vehicoule_egress::EgressError;

use crate::error::CoreError;
use crate::model::{
    AppLanguage, AppSettings, AppTheme, Collection, CollectionItem, CollectionKind, DownloadRecord,
    DownloadStatus, InstalledPluginRecord, MediaId, MediaItem, MediaKind, PendingPluginUpdate,
    PlayHistoryEntry, PlaybackProgress, ProviderRef, RefRole, SessionQueue, Universe,
};

const SCHEMA_VERSION: i32 = 11;
const APP_SETTING_THEME_KEY: &str = "ui.theme";
const APP_SETTING_LANGUAGE_KEY: &str = "ui.language";
const MAX_SETTING_KEY_BYTES: usize = 128;
const MAX_SETTING_VALUE_BYTES: usize = 4096;
const TITLE_BUCKET_BACKFILL_BATCH_SIZE: usize = 512;

const BACKUP_SCHEMA_VERSION: u32 = 1;
/// Maximum JSON backup payload size accepted by [`LibraryStore::import_backup_json`] (32 MiB)
/// to bound memory usage against untrusted or corrupted backup files.
pub const MAX_BACKUP_JSON_BYTES: usize = 32 * 1024 * 1024;

const SCHEMA_V1_SQL: &str = r#"
CREATE TABLE IF NOT EXISTS media_items (
    id TEXT PRIMARY KEY NOT NULL,
    universe TEXT NOT NULL,
    kind TEXT NOT NULL,
    title TEXT NOT NULL,
    subtitle TEXT,
    artists_json TEXT NOT NULL DEFAULT '[]',
    artist_text TEXT NOT NULL DEFAULT '',
    album TEXT,
    album_id TEXT,
    track_number INTEGER,
    disc_number INTEGER,
    duration_ms INTEGER,
    isrc TEXT,
    artwork_url TEXT,
    artwork_plugin_id TEXT,
    explicit INTEGER NOT NULL DEFAULT 0,
    liked INTEGER NOT NULL DEFAULT 0,
    liked_at_ms INTEGER,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_media_items_universe_kind ON media_items(universe, kind);
CREATE INDEX IF NOT EXISTS idx_media_items_liked ON media_items(universe, liked, liked_at_ms DESC);

CREATE TABLE IF NOT EXISTS provider_refs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    media_id TEXT NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
    plugin_id TEXT NOT NULL,
    role TEXT NOT NULL,
    provider_item_id TEXT NOT NULL,
    pinned_by_user INTEGER NOT NULL DEFAULT 0,
    extra_json TEXT,
    updated_at_ms INTEGER NOT NULL,
    UNIQUE(plugin_id, role, provider_item_id)
);

CREATE INDEX IF NOT EXISTS idx_provider_refs_media_role ON provider_refs(media_id, role);

CREATE TABLE IF NOT EXISTS collections (
    id TEXT PRIMARY KEY NOT NULL,
    universe TEXT NOT NULL,
    kind TEXT NOT NULL,
    title TEXT NOT NULL,
    description TEXT,
    artwork_url TEXT,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_collections_universe_kind ON collections(universe, kind);

CREATE TABLE IF NOT EXISTS collection_items (
    collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
    media_id TEXT NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
    position INTEGER NOT NULL,
    added_at_ms INTEGER NOT NULL,
    PRIMARY KEY (collection_id, position)
);

CREATE INDEX IF NOT EXISTS idx_collection_items_media ON collection_items(media_id);

CREATE TABLE IF NOT EXISTS playback_progress (
    media_id TEXT PRIMARY KEY NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
    position_ms INTEGER NOT NULL,
    duration_ms INTEGER,
    completed INTEGER NOT NULL DEFAULT 0,
    updated_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_playback_progress_updated ON playback_progress(updated_at_ms DESC);

CREATE TABLE IF NOT EXISTS play_history (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    media_id TEXT NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
    started_at_ms INTEGER NOT NULL,
    played_ms INTEGER NOT NULL,
    completed INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_play_history_started ON play_history(started_at_ms DESC);
CREATE INDEX IF NOT EXISTS idx_play_history_media ON play_history(media_id);

CREATE TABLE IF NOT EXISTS downloads (
    id TEXT PRIMARY KEY NOT NULL,
    media_id TEXT NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
    plugin_id TEXT NOT NULL,
    provider_item_id TEXT NOT NULL,
    source_url TEXT NOT NULL,
    local_path TEXT NOT NULL,
    total_bytes INTEGER,
    downloaded_bytes INTEGER NOT NULL DEFAULT 0,
    etag TEXT,
    last_modified TEXT,
    sha256 TEXT,
    status TEXT NOT NULL,
    error_code TEXT,
    updated_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_downloads_media ON downloads(media_id);
CREATE INDEX IF NOT EXISTS idx_downloads_status ON downloads(status, updated_at_ms DESC);

CREATE VIRTUAL TABLE IF NOT EXISTS media_items_fts USING fts5(
    title,
    subtitle,
    artist_text,
    album,
    content='media_items',
    content_rowid='rowid',
    tokenize='unicode61 remove_diacritics 2'
);

CREATE TRIGGER IF NOT EXISTS media_items_ai AFTER INSERT ON media_items BEGIN
    INSERT INTO media_items_fts(rowid, title, subtitle, artist_text, album)
    VALUES (new.rowid, new.title, COALESCE(new.subtitle, ''), new.artist_text, COALESCE(new.album, ''));
END;

CREATE TRIGGER IF NOT EXISTS media_items_ad AFTER DELETE ON media_items BEGIN
    INSERT INTO media_items_fts(media_items_fts, rowid, title, subtitle, artist_text, album)
    VALUES ('delete', old.rowid, old.title, COALESCE(old.subtitle, ''), old.artist_text, COALESCE(old.album, ''));
END;

CREATE TRIGGER IF NOT EXISTS media_items_au AFTER UPDATE ON media_items BEGIN
    INSERT INTO media_items_fts(media_items_fts, rowid, title, subtitle, artist_text, album)
    VALUES ('delete', old.rowid, old.title, COALESCE(old.subtitle, ''), old.artist_text, COALESCE(old.album, ''));
    INSERT INTO media_items_fts(rowid, title, subtitle, artist_text, album)
    VALUES (new.rowid, new.title, COALESCE(new.subtitle, ''), new.artist_text, COALESCE(new.album, ''));
END;
"#;

/// Portable JSON backup document covering user library, refs, collections, progress, and history.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BackupDocument {
    pub schema_version: u32,
    pub exported_at_ms: i64,
    pub media_items: Vec<MediaItem>,
    pub provider_refs: Vec<ProviderRef>,
    pub collections: Vec<Collection>,
    pub collection_items: Vec<CollectionItem>,
    pub playback_progress: Vec<PlaybackProgress>,
    pub play_history: Vec<PlayHistoryEntry>,
}

/// Summary returned after restoring a [`BackupDocument`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct BackupImportStats {
    pub media_items: usize,
    pub provider_refs: usize,
    pub collections: usize,
    pub collection_items: usize,
    pub playback_progress: usize,
    pub play_history: usize,
}

/// Encodes a catalog preview URL into the canonical `extra_json` metadata shape read by
/// acoustic verification (`{"previewUrl": "..."}`). Returns `None` for empty/whitespace URLs.
pub fn encode_preview_url_extra(preview_url: &str) -> Option<String> {
    let trimmed = preview_url.trim();
    if trimmed.is_empty() {
        return None;
    }
    Some(serde_json::json!({ "previewUrl": trimmed }).to_string())
}

/// Maps an artist display name to its normalized uppercase `A`–`Z` index bucket, or `#`.
/// Matches `artistIndexBucket` in `apps/flutter/lib/music/artist_directory.dart`.
pub fn artist_index_bucket(name: &str) -> char {
    let trimmed = name.trim_matches(|c: char| c.is_whitespace() || c == '\u{FEFF}');
    let Some(ch) = trimmed.chars().next() else {
        return '#';
    };
    // Match Dart's 1-to-1 simple uppercase mapping (`String.toUpperCase`).
    let mut upper = ch.to_uppercase();
    let first = match (upper.next(), upper.next()) {
        (Some(single), None) => single,
        _ => ch,
    };
    let normalized = match first {
        'À' | 'Á' | 'Â' | 'Ã' | 'Ä' | 'Å' | 'Ā' | 'Ă' | 'Ą' | 'Æ' => 'A',
        'Ç' | 'Ć' | 'Ĉ' | 'Ċ' | 'Č' => 'C',
        'Ď' | 'Đ' => 'D',
        'È' | 'É' | 'Ê' | 'Ë' | 'Ē' | 'Ĕ' | 'Ė' | 'Ę' | 'Ě' => 'E',
        'Ĝ' | 'Ğ' | 'Ġ' | 'Ģ' => 'G',
        'Ĥ' | 'Ħ' => 'H',
        'Ì' | 'Í' | 'Î' | 'Ï' | 'Ĩ' | 'Ī' | 'Ĭ' | 'Į' | 'İ' => 'I',
        'Ĵ' => 'J',
        'Ķ' => 'K',
        'Ĺ' | 'Ļ' | 'Ľ' | 'Ŀ' | 'Ł' => 'L',
        'Ñ' | 'Ń' | 'Ņ' | 'Ň' => 'N',
        'Ò' | 'Ó' | 'Ô' | 'Õ' | 'Ö' | 'Ø' | 'Ō' | 'Ŏ' | 'Ő' | 'Œ' => 'O',
        'Ŕ' | 'Ŗ' | 'Ř' => 'R',
        'Ś' | 'Ŝ' | 'Ş' | 'Š' | 'ẞ' => 'S',
        'Ţ' | 'Ť' | 'Ŧ' => 'T',
        'Ù' | 'Ú' | 'Û' | 'Ü' | 'Ũ' | 'Ū' | 'Ŭ' | 'Ů' | 'Ű' | 'Ų' => 'U',
        'Ŵ' => 'W',
        'Ý' | 'Ŷ' | 'Ÿ' => 'Y',
        'Ź' | 'Ż' | 'Ž' => 'Z',
        _ => first,
    };
    if normalized.is_ascii_uppercase() {
        normalized
    } else {
        '#'
    }
}

fn is_valid_artist_bucket(bucket: &str) -> bool {
    matches!(bucket.as_bytes(), [b'A'..=b'Z' | b'#'])
}

fn backfill_music_artist_title_buckets(
    conn: &Connection,
    batch_size: usize,
) -> Result<(), CoreError> {
    let batch_size = batch_size.max(1);
    let limit = i64::try_from(batch_size).unwrap_or(i64::MAX);
    let mut select_first = conn.prepare(
        "SELECT rowid, title
         FROM media_items
         WHERE universe = 'music' AND kind = 'artist'
         ORDER BY rowid ASC
         LIMIT ?1",
    )?;
    let mut select_next = conn.prepare(
        "SELECT rowid, title
         FROM media_items
         WHERE universe = 'music' AND kind = 'artist' AND rowid > ?1
         ORDER BY rowid ASC
         LIMIT ?2",
    )?;
    let mut update = conn.prepare(
        "UPDATE media_items SET title_bucket = ?1 WHERE rowid = ?2 AND title_bucket != ?1",
    )?;

    let mut batch: Vec<(i64, String)> = Vec::with_capacity(batch_size.min(1024));
    let mut last_rowid: Option<i64> = None;
    loop {
        batch.clear();
        {
            let mut rows = match last_rowid {
                None => select_first.query(params![limit])?,
                Some(after_rowid) => select_next.query(params![after_rowid, limit])?,
            };
            while let Some(row) = rows.next()? {
                batch.push((row.get(0)?, row.get(1)?));
            }
        }
        if batch.is_empty() {
            break;
        }
        for (rowid, title) in &batch {
            let mut buf = [0u8; 4];
            let bucket: &str = artist_index_bucket(title).encode_utf8(&mut buf);
            update.execute(params![bucket, rowid])?;
        }
        if batch.len() < batch_size {
            break;
        }
        last_rowid = batch.last().map(|(rowid, _)| *rowid);
    }
    Ok(())
}

/// Thread-safe handle to the unified 3-universe SQLite library.
#[derive(Clone)]
pub struct LibraryStore {
    conn: Arc<Mutex<Connection>>,
}

pub struct ListeningEntry {
    pub track: MediaItem,
    pub occurrence: Option<i64>,
    pub started_at_ms: Option<i64>,
    pub plays: i64,
    pub delta: Option<i64>,
}

pub struct MusicPage {
    pub tracks: Vec<MediaItem>,
    pub overview: Option<MusicOverview>,
}

pub struct MusicOverview {
    pub saved_tracks: i64,
    pub liked_tracks: i64,
    pub has_history: bool,
    pub has_albums: bool,
    pub has_artists: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MusicPlaylist {
    pub id: String,
    pub title: String,
    pub version: String,
    pub count: u32,
    pub cover_id: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MusicPlaylistPage {
    pub playlist: MusicPlaylist,
    pub tracks: Vec<MediaItem>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PlaylistAction {
    Create,
    Rename,
    Append,
    Remove,
    Move,
    Delete,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlaylistEdit {
    pub action: PlaylistAction,
    pub id: Option<String>,
    pub version: Option<String>,
    pub title: Option<String>,
    pub track_id: Option<String>,
    pub position: Option<u32>,
    pub target: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlaylistEditResult {
    pub stale: bool,
    pub id: Option<String>,
    pub mutated: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LocalFolder {
    pub id: String,
    pub title: String,
    pub uri: String,
    pub count: u64,
    pub revoked: bool,
    pub failed: bool,
}

pub(crate) struct StoredPlaybackSession {
    pub queue: SessionQueue,
    pub position_ms: u64,
    pub items: HashMap<MediaId, Option<MediaItem>>,
}

macro_rules! local_track_ref_sql {
    () => {
        "EXISTS (
            SELECT 1 FROM provider_refs r
            WHERE r.media_id = t.id AND r.plugin_id = 'local' AND r.role = 'local_file'
        )"
    };
}

macro_rules! artist_track_match_sql {
    () => {
        "(
            EXISTS (
                SELECT 1
                FROM json_each(
                    CASE
                        WHEN json_valid(t.artists_json) AND json_type(t.artists_json) = 'array'
                        THEN t.artists_json
                        ELSE '[]'
                    END
                ) je
                WHERE je.type = 'text' AND je.value = ?1
            )
            OR (
                t.album_id IS NOT NULL
                AND EXISTS (
                    SELECT 1
                    FROM media_items a
                    WHERE a.id = t.album_id
                      AND a.universe = 'music'
                      AND a.kind = 'album'
                      AND EXISTS (
                          SELECT 1 FROM provider_refs ar
                          WHERE ar.media_id = a.id
                            AND ar.plugin_id = 'local'
                            AND ar.role = 'catalog'
                      )
                      AND EXISTS (
                          SELECT 1
                          FROM json_each(
                              CASE
                                  WHEN json_valid(a.artists_json)
                                       AND json_type(a.artists_json) = 'array'
                                  THEN a.artists_json
                                  ELSE '[]'
                              END
                          ) aje
                          WHERE aje.type = 'text' AND aje.value = ?1
                      )
                )
            )
        )"
    };
}

impl LibraryStore {
    /// Opens (or creates) a persistent SQLite library at `path` with WAL + FTS5 enabled.
    pub fn open(path: impl AsRef<Path>) -> Result<Self, CoreError> {
        if let Some(parent) = path.as_ref().parent()
            && !parent.as_os_str().is_empty()
        {
            std::fs::create_dir_all(parent)?;
        }
        let conn = Connection::open(path)?;
        Self::init_connection(conn, true)
    }

    /// Opens an in-memory SQLite library (for ephemeral sessions and unit tests).
    pub fn open_in_memory() -> Result<Self, CoreError> {
        let conn = Connection::open_in_memory()?;
        Self::init_connection(conn, false)
    }

    fn init_connection(mut conn: Connection, enable_wal: bool) -> Result<Self, CoreError> {
        conn.pragma_update(None, "foreign_keys", "ON")?;
        conn.pragma_update(None, "busy_timeout", 5_000i64)?;
        if enable_wal {
            conn.pragma_update(None, "journal_mode", "WAL")?;
            conn.pragma_update(None, "synchronous", "NORMAL")?;
        }

        let current_version: i32 = conn.pragma_query_value(None, "user_version", |r| r.get(0))?;
        if current_version > SCHEMA_VERSION {
            return Err(CoreError::Storage(format!(
                "unsupported schema version {current_version} (max {SCHEMA_VERSION})"
            )));
        }
        if current_version < SCHEMA_VERSION {
            let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
            if current_version < 1 {
                tx.execute_batch(SCHEMA_V1_SQL)?;
            }
            if current_version < 2 {
                tx.execute_batch(
                    "CREATE TABLE IF NOT EXISTS pending_download_removals (
                        local_path TEXT PRIMARY KEY NOT NULL
                    );",
                )?;
            }
            tx.execute_batch(
                "CREATE TABLE IF NOT EXISTS playback_session (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    queue_json TEXT NOT NULL,
                    position_ms INTEGER NOT NULL CHECK (position_ms >= 0)
                );",
            )?;
            if current_version < 6 {
                let has_title_bucket: bool = tx.query_row(
                    "SELECT EXISTS(SELECT 1 FROM pragma_table_info('media_items') WHERE name = 'title_bucket')",
                    [],
                    |row| row.get(0),
                )?;
                if !has_title_bucket {
                    tx.execute_batch(
                        "ALTER TABLE media_items ADD COLUMN title_bucket TEXT NOT NULL DEFAULT '#';",
                    )?;
                }
                backfill_music_artist_title_buckets(&tx, TITLE_BUCKET_BACKFILL_BATCH_SIZE)?;
            }
            if current_version < 7 {
                let has_cas_rev: bool = tx.query_row(
                    "SELECT EXISTS(SELECT 1 FROM pragma_table_info('collections') WHERE name = 'cas_rev')",
                    [],
                    |row| row.get(0),
                )?;
                if !has_cas_rev {
                    tx.execute_batch(
                        "ALTER TABLE collections ADD COLUMN cas_rev INTEGER NOT NULL DEFAULT 1;",
                    )?;
                }
                let has_cas_version: bool = tx.query_row(
                    "SELECT EXISTS(SELECT 1 FROM pragma_table_info('collections') WHERE name = 'cas_version')",
                    [],
                    |row| row.get(0),
                )?;
                if !has_cas_version {
                    tx.execute_batch(
                        "ALTER TABLE collections ADD COLUMN cas_version TEXT NOT NULL DEFAULT '';",
                    )?;
                }
                tx.execute_batch(
                    "UPDATE collections
                     SET cas_rev = CASE WHEN cas_rev < 1 THEN 1 ELSE cas_rev END,
                         cas_version = printf(
                             '%d:%s',
                             CASE WHEN cas_rev < 1 THEN 1 ELSE cas_rev END,
                             lower(hex(randomblob(16)))
                         )
                     WHERE cas_version = '';",
                )?;
            }
            if current_version < 8 {
                tx.execute_batch(
                    "CREATE TABLE IF NOT EXISTS local_folders (
                         id TEXT PRIMARY KEY NOT NULL,
                         uri TEXT NOT NULL UNIQUE,
                         title TEXT NOT NULL,
                         revoked INTEGER NOT NULL DEFAULT 0,
                         failed INTEGER NOT NULL DEFAULT 0,
                         scan_generation INTEGER NOT NULL DEFAULT 0,
                         active_scan TEXT,
                         created_at_ms INTEGER NOT NULL,
                         updated_at_ms INTEGER NOT NULL
                     );
                     CREATE TABLE IF NOT EXISTS local_folder_documents (
                         folder_id TEXT NOT NULL REFERENCES local_folders(id) ON DELETE CASCADE,
                         document_id TEXT NOT NULL,
                         media_id TEXT NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
                         stamp TEXT NOT NULL,
                         seen_scan TEXT NOT NULL,
                         updated_at_ms INTEGER NOT NULL,
                         PRIMARY KEY (folder_id, document_id)
                     );
                     CREATE TABLE IF NOT EXISTS local_individual_imports (
                         media_id TEXT PRIMARY KEY NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
                         imported_at_ms INTEGER NOT NULL
                     );
                     INSERT OR IGNORE INTO local_individual_imports (media_id, imported_at_ms)
                     SELECT m.id, MAX(r.updated_at_ms)
                     FROM media_items m
                     INNER JOIN provider_refs r ON r.media_id = m.id
                     WHERE m.universe = 'music'
                       AND m.kind = 'track'
                       AND r.plugin_id = 'local'
                       AND r.role = 'local_file'
                       AND r.pinned_by_user = 1
                     GROUP BY m.id;",
                )?;
            }
            tx.execute_batch(
                "CREATE INDEX IF NOT EXISTS idx_music_tracks
                 ON media_items(liked, liked_at_ms DESC, updated_at_ms DESC, id)
                 WHERE universe = 'music' AND kind = 'track';
                 CREATE INDEX IF NOT EXISTS idx_music_tracks_title
                 ON media_items(title COLLATE NOCASE, title, artist_text COLLATE NOCASE, artist_text, id)
                 WHERE universe = 'music' AND kind = 'track';
                 CREATE INDEX IF NOT EXISTS idx_music_directory
                 ON media_items(kind, title COLLATE NOCASE, title, artist_text COLLATE NOCASE, artist_text, id)
                 WHERE universe = 'music' AND kind IN ('album', 'artist');
                 CREATE INDEX IF NOT EXISTS idx_music_directory_liked
                 ON media_items(kind, title COLLATE NOCASE, title, artist_text COLLATE NOCASE, artist_text, id)
                 WHERE universe = 'music' AND kind IN ('album', 'artist') AND liked = 1;
                 CREATE INDEX IF NOT EXISTS idx_music_artists_bucket
                 ON media_items(title_bucket, title COLLATE NOCASE, title, artist_text COLLATE NOCASE, artist_text, id)
                 WHERE universe = 'music' AND kind = 'artist';
                 CREATE INDEX IF NOT EXISTS idx_music_artists_bucket_liked
                 ON media_items(title_bucket, title COLLATE NOCASE, title, artist_text COLLATE NOCASE, artist_text, id)
                 WHERE universe = 'music' AND kind = 'artist' AND liked = 1;
                 CREATE INDEX IF NOT EXISTS idx_music_tracks_album
                 ON media_items(album_id, disc_number IS NULL, disc_number, track_number IS NULL, track_number, title COLLATE NOCASE, title, id)
                 WHERE universe = 'music' AND kind = 'track' AND album_id IS NOT NULL;
                 CREATE INDEX IF NOT EXISTS idx_provider_refs_media_plugin_role
                 ON provider_refs(media_id, plugin_id, role);
                 CREATE INDEX IF NOT EXISTS idx_provider_refs_local_pinned
                 ON provider_refs(media_id)
                 WHERE plugin_id = 'local' AND role = 'local_file' AND pinned_by_user = 1;
                 CREATE INDEX IF NOT EXISTS idx_music_playlists
                 ON collections(updated_at_ms DESC, created_at_ms DESC, id ASC)
                 WHERE universe = 'music' AND kind = 'playlist';
                 CREATE INDEX IF NOT EXISTS idx_collection_items_collection_media
                 ON collection_items(collection_id, media_id);
                 CREATE INDEX IF NOT EXISTS idx_local_folders_title
                 ON local_folders(title COLLATE NOCASE, title, id);
                 CREATE INDEX IF NOT EXISTS idx_local_folder_docs_folder_media
                 ON local_folder_documents(folder_id, media_id);
                 CREATE INDEX IF NOT EXISTS idx_local_folder_docs_media
                 ON local_folder_documents(media_id);
                 CREATE INDEX IF NOT EXISTS idx_downloads_status_updated_id
                 ON downloads(status, updated_at_ms DESC, id ASC);
                 CREATE INDEX IF NOT EXISTS idx_downloads_updated_id
                 ON downloads(updated_at_ms DESC, id ASC);
                 CREATE INDEX IF NOT EXISTS idx_provider_refs_local_file_path
                 ON provider_refs(provider_item_id)
                 WHERE role = 'local_file';
                 CREATE TRIGGER IF NOT EXISTS collections_ai_cas
                 AFTER INSERT ON collections BEGIN
                     UPDATE collections
                     SET cas_rev = 1,
                         cas_version = printf('1:%s', lower(hex(randomblob(16))))
                     WHERE id = NEW.id;
                 END;
                 CREATE TRIGGER IF NOT EXISTS collections_au_cas
                 AFTER UPDATE OF id, universe, kind, title, description, artwork_url, created_at_ms, updated_at_ms ON collections BEGIN
                     UPDATE collections
                     SET cas_rev = cas_rev + 1,
                         cas_version = printf('%d:%s', cas_rev + 1, lower(hex(randomblob(16))))
                     WHERE id = NEW.id;
                 END;
                 CREATE TRIGGER IF NOT EXISTS collection_items_ai_cas
                 AFTER INSERT ON collection_items BEGIN
                     UPDATE collections
                     SET cas_rev = cas_rev + 1,
                         cas_version = printf('%d:%s', cas_rev + 1, lower(hex(randomblob(16))))
                     WHERE id = NEW.collection_id;
                 END;
                 CREATE TRIGGER IF NOT EXISTS collection_items_au_cas
                 AFTER UPDATE ON collection_items BEGIN
                     UPDATE collections
                     SET cas_rev = cas_rev + 1,
                         cas_version = printf('%d:%s', cas_rev + 1, lower(hex(randomblob(16))))
                     WHERE id IN (OLD.collection_id, NEW.collection_id);
                 END;
                 CREATE TRIGGER IF NOT EXISTS collection_items_ad_cas
                 AFTER DELETE ON collection_items BEGIN
                     UPDATE collections
                     SET cas_rev = cas_rev + 1,
                         cas_version = printf('%d:%s', cas_rev + 1, lower(hex(randomblob(16))))
                     WHERE id = OLD.collection_id;
                 END;
                 CREATE TRIGGER IF NOT EXISTS media_items_au_collection_cas
                 AFTER UPDATE OF universe, kind ON media_items
                 WHEN OLD.universe != NEW.universe OR OLD.kind != NEW.kind BEGIN
                     UPDATE collections
                     SET cas_rev = cas_rev + 1,
                         cas_version = printf('%d:%s', cas_rev + 1, lower(hex(randomblob(16))))
                     WHERE id IN (SELECT collection_id FROM collection_items WHERE media_id = NEW.id);
                 END;
                 CREATE TABLE IF NOT EXISTS app_settings (
                     key TEXT PRIMARY KEY NOT NULL,
                     value TEXT NOT NULL,
                     updated_at_ms INTEGER NOT NULL
                 );
                 CREATE TABLE IF NOT EXISTS installed_plugins (
                     plugin_id TEXT PRIMARY KEY NOT NULL,
                     repository TEXT NOT NULL,
                     channel TEXT NOT NULL,
                     version TEXT NOT NULL,
                     sha256 TEXT NOT NULL,
                     name TEXT NOT NULL,
                     contract_version TEXT NOT NULL,
                     universes_json TEXT NOT NULL,
                     capabilities_json TEXT NOT NULL,
                     allowlist_json TEXT NOT NULL,
                     index_revision INTEGER NOT NULL,
                     installed_at_ms INTEGER NOT NULL,
                     enabled INTEGER NOT NULL DEFAULT 1,
                     signed_index_json TEXT NOT NULL,
                     signed_keys_json TEXT NOT NULL
                 );
                 CREATE TABLE IF NOT EXISTS plugin_consent (
                     key TEXT PRIMARY KEY NOT NULL,
                     value TEXT NOT NULL,
                     updated_at_ms INTEGER NOT NULL
                 );
                 CREATE TABLE IF NOT EXISTS pending_updates (
                     plugin_id TEXT PRIMARY KEY NOT NULL,
                     available_version TEXT NOT NULL,
                     available_sha256 TEXT NOT NULL,
                     index_revision INTEGER NOT NULL,
                     detected_at_ms INTEGER NOT NULL
                 );",
            )?;
            tx.pragma_update(None, "user_version", SCHEMA_VERSION)?;
            tx.commit()?;
        }

        Ok(Self {
            conn: Arc::new(Mutex::new(conn)),
        })
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Connection> {
        self.conn
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Inserts or updates a [`MediaItem`], preserving existing liked state and richer
    /// non-null metadata fields when updating an existing row.
    pub fn upsert_media_item(&self, item: &MediaItem) -> Result<(), CoreError> {
        let conn = self.lock();
        upsert_media_item_conn(&conn, item)
    }

    /// Fetches a single [`MediaItem`] by internal [`MediaId`].
    pub fn get_media_item(&self, id: &MediaId) -> Result<Option<MediaItem>, CoreError> {
        let conn = self.lock();
        get_media_item_conn(&conn, id)
    }

    /// Read one consistent library snapshot in the requested order, including duplicates.
    /// A missing ID rejects the entire replacement before it can reach playback.
    pub fn queue_items(&self, ids: Vec<MediaId>) -> Result<Vec<MediaItem>, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let items = ids
            .into_iter()
            .map(|id| get_media_item_conn(&tx, &id)?.ok_or(CoreError::NotFound(id.0)))
            .collect::<Result<Vec<_>, CoreError>>()?;
        tx.commit()?;
        Ok(items)
    }

    pub(crate) fn load_playback_session(&self) -> Result<Option<StoredPlaybackSession>, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let row = tx
            .query_row(
                "SELECT queue_json, position_ms FROM playback_session WHERE id = 1",
                [],
                |row| Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)?)),
            )
            .optional()?;
        let Some((queue_json, position_ms)) = row else {
            return Ok(None);
        };
        let queue: SessionQueue = serde_json::from_str(&queue_json)
            .map_err(|error| CoreError::Storage(format!("invalid playback session: {error}")))?;
        let mut items = HashMap::new();
        for entry in &queue.entries {
            if let Entry::Vacant(item) = items.entry(entry.media_id.clone()) {
                let media = get_media_item_conn(&tx, item.key())?;
                item.insert(media);
            }
        }
        tx.commit()?;
        Ok(Some(StoredPlaybackSession {
            queue,
            position_ms: position_ms.max(0) as u64,
            items,
        }))
    }

    pub(crate) fn save_playback_session(
        &self,
        queue_json: &str,
        position_ms: u64,
    ) -> Result<(), CoreError> {
        self.lock().execute(
            "INSERT INTO playback_session (id, queue_json, position_ms) VALUES (1, ?1, ?2)
             ON CONFLICT(id) DO UPDATE SET queue_json = excluded.queue_json, position_ms = excluded.position_ms",
            params![queue_json, position_ms.min(i64::MAX as u64) as i64],
        )?;
        Ok(())
    }

    pub(crate) fn update_session_position(
        &self,
        queue_json: &str,
        position_ms: u64,
    ) -> Result<bool, CoreError> {
        let updated = self.lock().execute(
            "UPDATE playback_session SET position_ms = ?2 WHERE id = 1 AND queue_json = ?1",
            params![queue_json, position_ms.min(i64::MAX as u64) as i64],
        )?;
        Ok(updated != 0)
    }

    /// Deletes a [`MediaItem`] by ID, cascading to refs, collection entries, progress,
    /// history, and downloads, and updating the FTS5 index via triggers.
    /// Returns `true` if a row was deleted.
    pub fn delete_media_item(&self, id: &MediaId) -> Result<bool, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute(
            "INSERT OR IGNORE INTO pending_download_removals (local_path)
             SELECT local_path FROM downloads WHERE media_id = ?1",
            params![id.as_str()],
        )?;
        let deleted = tx.execute(
            "DELETE FROM media_items WHERE id = ?1",
            params![id.as_str()],
        )?;
        tx.commit()?;
        Ok(deleted > 0)
    }

    pub(crate) fn pending_download_removals(&self) -> Result<Vec<String>, CoreError> {
        let conn = self.lock();
        let mut statement =
            conn.prepare("SELECT local_path FROM pending_download_removals ORDER BY local_path")?;
        statement
            .query_map([], |row| row.get(0))?
            .collect::<Result<_, _>>()
            .map_err(CoreError::from)
    }

    pub(crate) fn finish_download_removal(
        &self,
        local_path: &str,
        on_pending: impl FnOnce(&DownloadTx<'_>) -> Result<(), CoreError>,
    ) -> Result<(), CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let pending = tx.execute(
            "DELETE FROM pending_download_removals WHERE local_path = ?1",
            params![local_path],
        )?;
        if pending != 0 {
            // Path aliases must be checked while the transaction also excludes new owners.
            let dtx = DownloadTx { tx: &tx };
            on_pending(&dtx)?;
        }
        tx.commit()?;
        Ok(())
    }

    pub(crate) fn with_download_read_tx<T>(
        &self,
        f: impl FnOnce(&DownloadTx<'_>) -> Result<T, CoreError>,
    ) -> Result<T, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let dtx = DownloadTx { tx: &tx };
        let result = f(&dtx)?;
        tx.commit()?;
        Ok(result)
    }

    pub(crate) fn with_download_write_tx<T>(
        &self,
        f: impl FnOnce(&DownloadTx<'_>) -> Result<T, CoreError>,
    ) -> Result<T, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let dtx = DownloadTx { tx: &tx };
        let result = f(&dtx)?;
        tx.commit()?;
        Ok(result)
    }

    /// Attaches or updates a [`ProviderRef`] for a [`MediaId`] without silently rebinding an
    /// existing `(plugin_id, role, provider_item_id)` to a different [`MediaId`].
    pub fn attach_provider_ref(&self, pref: &ProviderRef) -> Result<(), CoreError> {
        let conn = self.lock();
        attach_provider_ref_conn(&conn, pref, false)
    }

    /// Atomically ingests a provider-backed [`MediaItem`] inside a single `BEGIN IMMEDIATE`
    /// SQLite transaction: looks up any existing `MediaId` by `(plugin_id, Catalog|Playback,
    /// provider_item_id)`, upserts the item while preserving likes and richer metadata, and
    /// attaches `RefRole::Catalog` (plus `RefRole::Playback` when `attach_playback` is true)
    /// without ever rebinding an existing ref to a different `MediaId`.
    pub fn ingest_provider_item(
        &self,
        plugin_id: &str,
        provider_item_id: &str,
        attach_playback: bool,
        item: MediaItem,
    ) -> Result<MediaItem, CoreError> {
        self.ingest_provider_item_with_extra(
            plugin_id,
            provider_item_id,
            attach_playback,
            None,
            item,
        )
    }

    /// Variant of [`Self::ingest_provider_item`] that also attaches or merges `catalog_extra_json`
    /// (for example `{"previewUrl": "..."}` used by acoustic verification) onto the `RefRole::Catalog`
    /// reference inside the same `BEGIN IMMEDIATE` transaction.
    pub fn ingest_provider_item_with_extra(
        &self,
        plugin_id: &str,
        provider_item_id: &str,
        attach_playback: bool,
        catalog_extra_json: Option<&str>,
        mut item: MediaItem,
    ) -> Result<MediaItem, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;

        let existing =
            match find_by_provider_ref_conn(&tx, plugin_id, RefRole::Catalog, provider_item_id)? {
                Some(prev) => Some(prev),
                None => {
                    find_by_provider_ref_conn(&tx, plugin_id, RefRole::Playback, provider_item_id)?
                }
            };

        if let Some(prev) = existing {
            item.id = prev.id;
            item.created_at_ms = prev.created_at_ms;
            item.liked = item.liked || prev.liked;
            item.liked_at_ms = item.liked_at_ms.or(prev.liked_at_ms);
        }

        upsert_media_item_conn(&tx, &item)?;

        let merged_extra = match catalog_extra_json {
            Some(incoming) => {
                let existing_extra: Option<String> = tx
                    .query_row(
                        "SELECT extra_json FROM provider_refs
                         WHERE plugin_id = ?1 AND role = ?2 AND provider_item_id = ?3
                           AND media_id = ?4",
                        params![
                            plugin_id,
                            RefRole::Catalog.as_str(),
                            provider_item_id,
                            item.id.as_str()
                        ],
                        |r| r.get(0),
                    )
                    .optional()?
                    .flatten();
                Some(merge_extra_json(existing_extra.as_deref(), incoming))
            }
            None => None,
        };

        let now_ms = item.updated_at_ms;
        attach_provider_ref_conn(
            &tx,
            &ProviderRef {
                media_id: item.id.clone(),
                plugin_id: plugin_id.to_string(),
                role: RefRole::Catalog,
                provider_item_id: provider_item_id.to_string(),
                pinned_by_user: false,
                extra_json: merged_extra,
                updated_at_ms: now_ms,
            },
            false,
        )?;
        if attach_playback {
            attach_provider_ref_conn(
                &tx,
                &ProviderRef {
                    media_id: item.id.clone(),
                    plugin_id: plugin_id.to_string(),
                    role: RefRole::Playback,
                    provider_item_id: provider_item_id.to_string(),
                    pinned_by_user: false,
                    extra_json: None,
                    updated_at_ms: now_ms,
                },
                false,
            )?;
        }

        let persisted = get_media_item_conn(&tx, &item.id)?.unwrap_or(item);
        tx.commit()?;
        Ok(persisted)
    }

    /// Atomically ingests a local-file-backed [`MediaItem`] inside a single `BEGIN IMMEDIATE`
    /// SQLite transaction: looks up any existing `MediaId` by `("local", RefRole::LocalFile,
    /// canonical_path)`, preserves likes and existing identity, upserts metadata, and attaches
    /// `RefRole::LocalFile` without ever rebinding an existing ref to a different `MediaId`.
    pub fn ingest_local_file_item(
        &self,
        canonical_path: &str,
        item: MediaItem,
    ) -> Result<MediaItem, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let persisted = ingest_file_tx(&tx, canonical_path, item, None)?;
        tx.commit()?;
        Ok(persisted)
    }

    /// Register the track, its local catalog identities, and explicit individual import
    /// provenance in the same transaction. The immutable private copy may be inspected
    /// again with fewer available tags.
    pub fn ingest_audio_import(
        &self,
        canonical_path: &str,
        album_artist: Option<&str>,
        item: MediaItem,
    ) -> Result<MediaItem, CoreError> {
        let (item, credit) = normalize_audio_import(album_artist, item)?;
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let now_ms = item.updated_at_ms;
        let persisted = ingest_file_tx(&tx, canonical_path, item, Some(credit))?;
        tx.execute(
            "INSERT INTO local_individual_imports (media_id, imported_at_ms)
             VALUES (?1, ?2)
             ON CONFLICT(media_id) DO UPDATE SET
                 imported_at_ms = MAX(local_individual_imports.imported_at_ms, excluded.imported_at_ms)",
            params![persisted.id.as_str(), now_ms],
        )?;
        tx.commit()?;
        Ok(persisted)
    }

    /// Lists up to 100 tracked local folders in deterministic case-insensitive title order.
    pub fn local_folders(&self, offset: u32, limit: u32) -> Result<Vec<LocalFolder>, CoreError> {
        if !(1..=100).contains(&limit) {
            return Err(CoreError::InvalidInput(
                "local folder page size must be between 1 and 100".into(),
            ));
        }
        let conn = self.lock();
        let mut stmt = conn.prepare_cached(
            "SELECT f.id,
                    f.title,
                    f.uri,
                    (SELECT COUNT(DISTINCT d.media_id)
                     FROM local_folder_documents d
                     INNER JOIN media_items m ON m.id = d.media_id
                     WHERE d.folder_id = f.id
                       AND m.universe = 'music'
                       AND m.kind = 'track'
                       AND EXISTS (
                           SELECT 1 FROM provider_refs r INDEXED BY idx_provider_refs_local_pinned
                           WHERE r.media_id = m.id
                             AND r.plugin_id = 'local'
                             AND r.role = 'local_file'
                             AND r.pinned_by_user = 1
                       )),
                    f.revoked,
                    f.failed
             FROM local_folders f INDEXED BY idx_local_folders_title
             ORDER BY f.title COLLATE NOCASE ASC, f.title ASC, f.id ASC
             LIMIT ?1 OFFSET ?2",
        )?;
        stmt.query_map(params![limit, offset], row_to_local_folder)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(CoreError::from)
    }

    /// Fetches one tracked local folder by opaque ID with its current distinct track count.
    pub fn local_folder(&self, id: &str) -> Result<Option<LocalFolder>, CoreError> {
        let conn = self.lock();
        local_folder_conn(&conn, id)
    }

    /// Persists a tracked local folder URI idempotently (reusing the same folder ID on repeat
    /// grants and clearing revoked/failed flags on recovery). Returns `(folder, mutated)`.
    pub fn track_folder(
        &self,
        uri: &str,
        title: &str,
        now_ms: i64,
    ) -> Result<(LocalFolder, bool), CoreError> {
        if uri.trim().is_empty() {
            return Err(CoreError::InvalidInput(
                "folder uri must not be empty".into(),
            ));
        }
        let trimmed_title = title.trim();
        if trimmed_title.is_empty() {
            return Err(CoreError::InvalidInput(
                "folder title must not be empty".into(),
            ));
        }
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let existing: Option<(String, String, i64, i64)> = tx
            .query_row(
                "SELECT id, title, revoked, failed FROM local_folders WHERE uri = ?1",
                params![uri],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
            )
            .optional()?;
        if let Some((id, existing_title, revoked, failed)) = existing {
            let changed = existing_title != trimmed_title || revoked != 0 || failed != 0;
            if changed {
                tx.execute(
                    "UPDATE local_folders
                     SET title = ?1, revoked = 0, failed = 0, updated_at_ms = ?2
                     WHERE id = ?3",
                    params![trimmed_title, now_ms, &id],
                )?;
            }
            let folder = local_folder_conn(&tx, &id)?.ok_or_else(|| {
                CoreError::Storage("tracked folder vanished in transaction".into())
            })?;
            tx.commit()?;
            return Ok((folder, changed));
        }
        let id = Uuid::new_v4().to_string();
        tx.execute(
            "INSERT INTO local_folders (
                 id, uri, title, revoked, failed, scan_generation, active_scan,
                 created_at_ms, updated_at_ms
             ) VALUES (?1, ?2, ?3, 0, 0, 0, NULL, ?4, ?4)",
            params![&id, uri, trimmed_title, now_ms],
        )?;
        tx.commit()?;
        Ok((
            LocalFolder {
                id,
                title: trimmed_title.to_owned(),
                uri: uri.to_owned(),
                count: 0,
                revoked: false,
                failed: false,
            },
            true,
        ))
    }

    /// Stops tracking a local folder and clears its folder-document associations without deleting
    /// imported media items, private copies, likes, history, or playlists.
    pub fn stop_folder(&self, id: &str) -> Result<bool, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let deleted = tx.execute("DELETE FROM local_folders WHERE id = ?1", params![id])?;
        tx.commit()?;
        Ok(deleted > 0)
    }

    /// Starts a new scan generation for tracked folder `id`, fencing any prior in-flight scan.
    pub fn begin_folder_scan(&self, id: &str) -> Result<String, CoreError> {
        if id.is_empty() {
            return Err(CoreError::InvalidInput("folder id is required".into()));
        }
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let current_gen: Option<i64> = tx
            .query_row(
                "SELECT scan_generation FROM local_folders WHERE id = ?1",
                params![id],
                |row| row.get(0),
            )
            .optional()?;
        let Some(current_gen) = current_gen else {
            return Err(CoreError::NotFound(format!("local folder not found: {id}")));
        };
        let next_gen = current_gen.saturating_add(1);
        let scan = format!("{next_gen}:{}", Uuid::new_v4());
        tx.execute(
            "UPDATE local_folders
             SET scan_generation = ?1, active_scan = ?2
             WHERE id = ?3",
            params![next_gen, &scan, id],
        )?;
        tx.commit()?;
        Ok(scan)
    }

    /// Marks `(id, document)` seen in `scan` and returns `true` iff `stamp` is non-empty, matches
    /// the stored stamp, and the linked track has a complete existing local copy verified by
    /// `copy_exists`. Empty stamps always force reimport (`Ok(false)`).
    pub fn touch_folder_document(
        &self,
        id: &str,
        scan: &str,
        document: &str,
        stamp: &str,
        now_ms: i64,
        copy_exists: impl Fn(&str) -> bool,
    ) -> Result<bool, CoreError> {
        if id.is_empty() || scan.is_empty() || document.is_empty() {
            return Err(CoreError::InvalidInput(
                "folder id, scan, and document are required".into(),
            ));
        }
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        require_active_folder_scan(&tx, id, scan)?;
        if stamp.is_empty() {
            tx.commit()?;
            return Ok(false);
        }
        let existing: Option<(String, String)> = tx
            .prepare_cached(
                "SELECT d.stamp, d.media_id
                 FROM local_folder_documents d
                 INNER JOIN media_items m ON m.id = d.media_id
                 WHERE d.folder_id = ?1
                   AND d.document_id = ?2
                   AND m.universe = 'music'
                   AND m.kind = 'track'",
            )?
            .query_row(params![id, document], |row| Ok((row.get(0)?, row.get(1)?)))
            .optional()?;
        let Some((existing_stamp, media_id)) = existing else {
            tx.commit()?;
            return Ok(false);
        };
        if existing_stamp != stamp {
            tx.commit()?;
            return Ok(false);
        }
        let has_complete_copy = {
            let mut stmt = tx.prepare_cached(
                "SELECT provider_item_id
                 FROM provider_refs
                 WHERE media_id = ?1
                   AND plugin_id = 'local'
                   AND role = 'local_file'
                   AND pinned_by_user = 1",
            )?;
            let mut rows = stmt.query(params![&media_id])?;
            let mut found = false;
            while let Some(row) = rows.next()? {
                let path: String = row.get(0)?;
                if copy_exists(&path) {
                    found = true;
                    break;
                }
            }
            found
        };
        if !has_complete_copy {
            tx.commit()?;
            return Ok(false);
        }
        tx.prepare_cached(
            "UPDATE local_folder_documents
             SET seen_scan = ?1, updated_at_ms = ?2
             WHERE folder_id = ?3 AND document_id = ?4",
        )?
        .execute(params![scan, now_ms, id, document])?;
        tx.commit()?;
        Ok(true)
    }

    /// Atomically validates the active scan generation, ingests the local audio track and its
    /// local album/artist catalog links, and registers `(id, document)` provenance in one
    /// `BEGIN IMMEDIATE` transaction.
    #[allow(clippy::too_many_arguments)]
    pub fn ingest_folder_audio(
        &self,
        id: &str,
        scan: &str,
        document: &str,
        stamp: &str,
        canonical_path: &str,
        album_artist: Option<&str>,
        item: MediaItem,
    ) -> Result<MediaItem, CoreError> {
        if id.is_empty() || scan.is_empty() || document.is_empty() {
            return Err(CoreError::InvalidInput(
                "folder id, scan, and document are required".into(),
            ));
        }
        let (item, credit) = normalize_audio_import(album_artist, item)?;
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        require_active_folder_scan(&tx, id, scan)?;
        let now_ms = item.updated_at_ms;
        let persisted = ingest_file_tx(&tx, canonical_path, item, Some(credit))?;
        tx.prepare_cached(
            "INSERT INTO local_folder_documents (
                 folder_id, document_id, media_id, stamp, seen_scan, updated_at_ms
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(folder_id, document_id) DO UPDATE SET
                 media_id = excluded.media_id,
                 stamp = excluded.stamp,
                 seen_scan = excluded.seen_scan,
                 updated_at_ms = excluded.updated_at_ms",
        )?
        .execute(params![
            id,
            document,
            persisted.id.as_str(),
            stamp,
            scan,
            now_ms,
        ])?;
        tx.commit()?;
        Ok(persisted)
    }

    /// Finishes an active folder scan. Prunes unseen document associations ONLY when both
    /// `revoked` and `failed` are false. Stale or stopped scans are fenced into a no-op
    /// (`Ok(false)`). Returns `Ok(true)` when the scan result was committed.
    pub fn finish_folder_scan(
        &self,
        id: &str,
        scan: &str,
        revoked: bool,
        failed: bool,
        now_ms: i64,
    ) -> Result<bool, CoreError> {
        if id.is_empty() || scan.is_empty() {
            return Err(CoreError::InvalidInput(
                "folder id and scan are required".into(),
            ));
        }
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let active_scan: Option<Option<String>> = tx
            .query_row(
                "SELECT active_scan FROM local_folders WHERE id = ?1",
                params![id],
                |row| row.get(0),
            )
            .optional()?;
        let Some(Some(current_scan)) = active_scan else {
            tx.commit()?;
            return Ok(false);
        };
        if current_scan != scan {
            tx.commit()?;
            return Ok(false);
        }
        if !revoked && !failed {
            tx.execute(
                "DELETE FROM local_folder_documents
                 WHERE folder_id = ?1 AND seen_scan != ?2",
                params![id, scan],
            )?;
        }
        tx.execute(
            "UPDATE local_folders
             SET revoked = ?1, failed = ?2, active_scan = NULL, updated_at_ms = ?3
             WHERE id = ?4",
            params![i64::from(revoked), i64::from(failed), now_ms, id],
        )?;
        tx.commit()?;
        Ok(true)
    }

    /// Lists up to 100 local Music tracks in deterministic title order.
    /// When `folder_id` is `Some(id)`, returns distinct tracks tracked by that folder.
    /// When `folder_id` is `None`, returns individual imports plus retained copies no longer
    /// associated with any tracked folder.
    pub fn local_tracks(
        &self,
        folder_id: Option<&str>,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<MediaItem>, CoreError> {
        if !(1..=100).contains(&limit) {
            return Err(CoreError::InvalidInput(
                "local track page size must be between 1 and 100".into(),
            ));
        }
        let conn = self.lock();
        match folder_id {
            Some(fid) => {
                let mut stmt = conn.prepare_cached(
                    "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json,
                            m.album, m.album_id, m.track_number, m.disc_number, m.duration_ms,
                            m.isrc, m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked,
                            m.liked_at_ms, m.created_at_ms, m.updated_at_ms
                     FROM media_items m INDEXED BY idx_music_tracks_title
                     WHERE m.universe = 'music' AND m.kind = 'track'
                       AND EXISTS (SELECT 1 FROM local_folders f WHERE f.id = ?1)
                       AND EXISTS (
                           SELECT 1 FROM local_folder_documents d
                           WHERE d.folder_id = ?1 AND d.media_id = m.id
                       )
                       AND EXISTS (
                           SELECT 1 FROM provider_refs r INDEXED BY idx_provider_refs_local_pinned
                           WHERE r.media_id = m.id
                             AND r.plugin_id = 'local'
                             AND r.role = 'local_file'
                             AND r.pinned_by_user = 1
                       )
                     ORDER BY m.title COLLATE NOCASE ASC, m.title ASC,
                              m.artist_text COLLATE NOCASE ASC, m.artist_text ASC, m.id ASC
                     LIMIT ?2 OFFSET ?3",
                )?;
                stmt.query_map(params![fid, limit, offset], row_to_media_item)?
                    .collect::<Result<Vec<_>, _>>()
                    .map_err(CoreError::from)
            }
            None => {
                let mut stmt = conn.prepare_cached(
                    "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json,
                            m.album, m.album_id, m.track_number, m.disc_number, m.duration_ms,
                            m.isrc, m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked,
                            m.liked_at_ms, m.created_at_ms, m.updated_at_ms
                     FROM media_items m INDEXED BY idx_music_tracks_title
                     WHERE m.universe = 'music' AND m.kind = 'track'
                       AND EXISTS (
                           SELECT 1 FROM provider_refs r INDEXED BY idx_provider_refs_local_pinned
                           WHERE r.media_id = m.id
                             AND r.plugin_id = 'local'
                             AND r.role = 'local_file'
                             AND r.pinned_by_user = 1
                       )
                       AND (
                           EXISTS (
                               SELECT 1 FROM local_individual_imports i
                               WHERE i.media_id = m.id
                           )
                           OR NOT EXISTS (
                               SELECT 1 FROM local_folder_documents d
                               WHERE d.media_id = m.id
                           )
                       )
                     ORDER BY m.title COLLATE NOCASE ASC, m.title ASC,
                              m.artist_text COLLATE NOCASE ASC, m.artist_text ASC, m.id ASC
                     LIMIT ?1 OFFSET ?2",
                )?;
                stmt.query_map(params![limit, offset], row_to_media_item)?
                    .collect::<Result<Vec<_>, _>>()
                    .map_err(CoreError::from)
            }
        }
    }

    /// Validates whether `media_id` is a local Music track belonging to `folder_id` (or to
    /// individual imports / retained copies when `folder_id` is `None`).
    pub fn local_track_member(
        &self,
        folder_id: Option<&str>,
        media_id: &MediaId,
    ) -> Result<bool, CoreError> {
        let conn = self.lock();
        match folder_id {
            Some(fid) => conn
                .prepare_cached(
                    "SELECT EXISTS (
                         SELECT 1
                         FROM media_items m
                         WHERE m.id = ?2
                           AND m.universe = 'music'
                           AND m.kind = 'track'
                           AND EXISTS (SELECT 1 FROM local_folders f WHERE f.id = ?1)
                           AND EXISTS (
                               SELECT 1 FROM local_folder_documents d
                               WHERE d.folder_id = ?1 AND d.media_id = m.id
                           )
                           AND EXISTS (
                               SELECT 1 FROM provider_refs r INDEXED BY idx_provider_refs_local_pinned
                               WHERE r.media_id = m.id
                                 AND r.plugin_id = 'local'
                                 AND r.role = 'local_file'
                                 AND r.pinned_by_user = 1
                           )
                     )",
                )?
                .query_row(params![fid, media_id.as_str()], |row| row.get(0))
                .map_err(CoreError::from),
            None => conn
                .prepare_cached(
                    "SELECT EXISTS (
                         SELECT 1
                         FROM media_items m
                         WHERE m.id = ?1
                           AND m.universe = 'music'
                           AND m.kind = 'track'
                           AND EXISTS (
                               SELECT 1 FROM provider_refs r INDEXED BY idx_provider_refs_local_pinned
                               WHERE r.media_id = m.id
                                 AND r.plugin_id = 'local'
                                 AND r.role = 'local_file'
                                 AND r.pinned_by_user = 1
                           )
                           AND (
                               EXISTS (
                                   SELECT 1 FROM local_individual_imports i
                                   WHERE i.media_id = m.id
                               )
                               OR NOT EXISTS (
                                   SELECT 1 FROM local_folder_documents d
                                   WHERE d.media_id = m.id
                               )
                           )
                     )",
                )?
                .query_row(params![media_id.as_str()], |row| row.get(0))
                .map_err(CoreError::from),
        }
    }

    /// Bounded selection for the Android local import surface. Preview refs are not pinned.
    pub fn recent_audio_imports(&self, directory: &str) -> Result<Vec<String>, CoreError> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT r.media_id FROM provider_refs r JOIN media_items m ON m.id = r.media_id
             WHERE r.plugin_id = 'local' AND r.role = 'local_file' AND r.pinned_by_user = 1
               AND m.universe = 'music' AND m.kind = 'track'
               AND substr(r.provider_item_id, 1, length(?1)) = ?1
             GROUP BY r.media_id ORDER BY MAX(r.updated_at_ms) DESC, r.media_id LIMIT 10",
        )?;
        Ok(stmt
            .query_map([directory], |row| row.get(0))?
            .collect::<Result<_, _>>()?)
    }

    /// Pins a user-chosen playback override for `media_id` and `plugin_id`.
    pub fn set_playback_override(
        &self,
        media_id: &MediaId,
        plugin_id: &str,
        provider_item_id: &str,
        now_ms: i64,
    ) -> Result<(), CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute(
            "UPDATE provider_refs SET pinned_by_user = 0
             WHERE media_id = ?1 AND role = 'playback'",
            params![media_id.as_str()],
        )?;
        attach_provider_ref_conn(
            &tx,
            &ProviderRef {
                media_id: media_id.clone(),
                plugin_id: plugin_id.to_string(),
                role: RefRole::Playback,
                provider_item_id: provider_item_id.to_string(),
                pinned_by_user: true,
                extra_json: None,
                updated_at_ms: now_ms,
            },
            true,
        )?;
        tx.commit()?;
        Ok(())
    }

    /// Resolves an existing [`MediaItem`] by `(plugin_id, role, provider_item_id)`.
    pub fn find_by_provider_ref(
        &self,
        plugin_id: &str,
        role: RefRole,
        provider_item_id: &str,
    ) -> Result<Option<MediaItem>, CoreError> {
        let conn = self.lock();
        find_by_provider_ref_conn(&conn, plugin_id, role, provider_item_id)
    }

    /// Lists all [`ProviderRef`]s attached to `media_id` (user-pinned refs first).
    pub fn refs_for_media(&self, media_id: &MediaId) -> Result<Vec<ProviderRef>, CoreError> {
        let conn = self.lock();
        refs_for_media_conn(&conn, media_id)
    }

    /// Lists media items in `universe` (optionally filtered by `kind`), most recently updated first.
    pub fn list_media_items(
        &self,
        universe: Universe,
        kind: Option<MediaKind>,
        limit: usize,
    ) -> Result<Vec<MediaItem>, CoreError> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT id, universe, kind, title, subtitle, artists_json, album, album_id,
                    track_number, disc_number, duration_ms, isrc, artwork_url,
                    artwork_plugin_id, explicit, liked, liked_at_ms, created_at_ms, updated_at_ms
             FROM media_items
             WHERE universe = ?1 AND (?2 IS NULL OR kind = ?2)
             ORDER BY updated_at_ms DESC, title COLLATE NOCASE ASC
             LIMIT ?3",
        )?;
        let rows = stmt.query_map(
            params![universe.as_str(), kind.map(MediaKind::as_str), limit as i64],
            row_to_media_item,
        )?;
        rows.collect::<Result<Vec<_>, _>>().map_err(CoreError::from)
    }

    /// Sets or clears the liked flag on a [`MediaItem`].
    pub fn set_liked(
        &self,
        media_id: &MediaId,
        liked: bool,
        now_ms: i64,
    ) -> Result<bool, CoreError> {
        set_liked_conn(&self.lock(), media_id, liked, now_ms)
    }

    pub(crate) fn set_liked_and_list(
        &self,
        id: &MediaId,
        liked: bool,
        now_ms: i64,
        universe: Universe,
        limit: usize,
    ) -> Result<Vec<MediaItem>, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        if !set_liked_conn(&tx, id, liked, now_ms)? {
            return Err(CoreError::NotFound(id.0.clone()));
        }
        let items = list_liked_conn(&tx, universe, limit, 0)?;
        tx.commit()?;
        Ok(items)
    }

    /// Atomically toggles `liked` for `media_id` inside a single `BEGIN IMMEDIATE` transaction.
    /// Returns `Ok(Some(next_liked))` when updated, or `Ok(None)` if `media_id` does not exist.
    pub fn toggle_liked(&self, media_id: &MediaId, now_ms: i64) -> Result<Option<bool>, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let current: Option<i64> = tx
            .query_row(
                "SELECT liked FROM media_items WHERE id = ?1",
                params![media_id.as_str()],
                |r| r.get(0),
            )
            .optional()?;
        let Some(cur) = current else {
            tx.commit()?;
            return Ok(None);
        };
        let next = cur == 0;
        set_liked_conn(&tx, media_id, next, now_ms)?;
        tx.commit()?;
        Ok(Some(next))
    }

    /// Lists liked items for a universe ordered by most recently liked.
    pub fn list_liked(
        &self,
        universe: Universe,
        limit: usize,
    ) -> Result<Vec<MediaItem>, CoreError> {
        self.list_liked_page(universe, limit, 0)
    }

    /// Restart at offset zero after a Library notification changes the ordering.
    pub fn list_liked_page(
        &self,
        universe: Universe,
        limit: usize,
        offset: u32,
    ) -> Result<Vec<MediaItem>, CoreError> {
        list_liked_conn(&self.lock(), universe, limit, offset)
    }

    /// Counts and the first page share a SQLite snapshot. Later pages skip the aggregate.
    pub fn music_page(&self, offset: u32, limit: u32) -> Result<MusicPage, CoreError> {
        if !(1..=100).contains(&limit) {
            return Err(CoreError::InvalidInput(
                "music page size must be between 1 and 100".into(),
            ));
        }
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let overview = if offset == 0 {
            Some(tx.query_row(
                // Separate aggregates let SQLite use covering indexes for all overview checks.
                "SELECT
                    (SELECT COUNT(*) FROM media_items
                     WHERE universe = 'music' AND kind = 'track'),
                    (SELECT COUNT(*) FROM media_items
                     WHERE universe = 'music' AND kind = 'track' AND liked = 1),
                    EXISTS(SELECT 1 FROM play_history h JOIN media_items m ON m.id=h.media_id
                           WHERE m.universe='music' AND m.kind='track'),
                    EXISTS(SELECT 1 FROM provider_refs r JOIN media_items m ON m.id=r.media_id
                           WHERE r.plugin_id='local' AND r.role='catalog'
                             AND m.universe='music' AND m.kind='album'),
                    EXISTS(SELECT 1 FROM provider_refs r JOIN media_items m ON m.id=r.media_id
                           WHERE r.plugin_id='local' AND r.role='catalog'
                             AND m.universe='music' AND m.kind='artist')",
                [],
                |row| {
                    Ok(MusicOverview {
                        saved_tracks: row.get(0)?,
                        liked_tracks: row.get(1)?,
                        has_history: row.get(2)?,
                        has_albums: row.get(3)?,
                        has_artists: row.get(4)?,
                    })
                },
            )?)
        } else {
            None
        };
        let tracks = {
            let mut stmt = tx.prepare(
                "SELECT id, universe, kind, title, subtitle, artists_json, album, album_id,
                        track_number, disc_number, duration_ms, isrc, artwork_url, artwork_plugin_id,
                        explicit, liked, liked_at_ms, created_at_ms, updated_at_ms
                 FROM media_items
                 WHERE universe = 'music' AND kind = 'track' AND liked = 1
                 ORDER BY liked_at_ms DESC, updated_at_ms DESC, id ASC
                 LIMIT ?1 OFFSET ?2",
            )?;
            stmt.query_map(params![limit, offset], row_to_media_item)?
                .collect::<Result<Vec<_>, _>>()?
        };
        tx.commit()?;
        Ok(MusicPage { tracks, overview })
    }

    /// Validates a local Music album or artist backed by a local catalog reference.
    pub fn music_destination(&self, id: &MediaId) -> Result<Option<MediaItem>, CoreError> {
        music_destination_conn(&self.lock(), id)
    }

    /// Lists up to 100 local Music albums or artists in deterministic directory order.
    pub fn music_directory(
        &self,
        artists: bool,
        favorites_only: bool,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<MediaItem>, CoreError> {
        if !(1..=100).contains(&limit) {
            return Err(CoreError::InvalidInput(
                "music directory page size must be between 1 and 100".into(),
            ));
        }
        let kind = if artists {
            MediaKind::Artist
        } else {
            MediaKind::Album
        };
        // Repeat the partial index predicate explicitly so SQLite proves index eligibility
        // and streams pages in order without a temporary B-tree sort.
        let sql = if favorites_only {
            "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                    m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                    m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                    m.created_at_ms, m.updated_at_ms
             FROM media_items m
             WHERE m.universe = 'music' AND m.kind IN ('album', 'artist')
               AND m.kind = ?1 AND m.liked = 1
               AND EXISTS (
                   SELECT 1 FROM provider_refs r
                   WHERE r.media_id = m.id AND r.plugin_id = 'local' AND r.role = 'catalog'
               )
             ORDER BY m.title COLLATE NOCASE ASC, m.title ASC,
                      m.artist_text COLLATE NOCASE ASC, m.artist_text ASC, m.id ASC
             LIMIT ?2 OFFSET ?3"
        } else {
            "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                    m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                    m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                    m.created_at_ms, m.updated_at_ms
             FROM media_items m
             WHERE m.universe = 'music' AND m.kind IN ('album', 'artist')
               AND m.kind = ?1
               AND EXISTS (
                   SELECT 1 FROM provider_refs r
                   WHERE r.media_id = m.id AND r.plugin_id = 'local' AND r.role = 'catalog'
               )
             ORDER BY m.title COLLATE NOCASE ASC, m.title ASC,
                      m.artist_text COLLATE NOCASE ASC, m.artist_text ASC, m.id ASC
             LIMIT ?2 OFFSET ?3"
        };
        let conn = self.lock();
        let mut stmt = conn.prepare_cached(sql)?;
        stmt.query_map(params![kind.as_str(), limit, offset], row_to_media_item)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(CoreError::from)
    }

    /// Lists up to 100 local Music tracks for a local album or artist in disc, track order.
    pub fn music_detail(
        &self,
        parent_id: &MediaId,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<MediaItem>, CoreError> {
        if !(1..=100).contains(&limit) {
            return Err(CoreError::InvalidInput(
                "music detail page size must be between 1 and 100".into(),
            ));
        }
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let Some(parent) = music_destination_conn(&tx, parent_id)? else {
            tx.commit()?;
            return Ok(Vec::new());
        };
        let tracks = match parent.kind {
            MediaKind::Album => {
                let mut stmt = tx.prepare_cached(concat!(
                    "SELECT t.id, t.universe, t.kind, t.title, t.subtitle, t.artists_json,
                            t.album, t.album_id, t.track_number, t.disc_number, t.duration_ms,
                            t.isrc, t.artwork_url, t.artwork_plugin_id, t.explicit, t.liked,
                            t.liked_at_ms, t.created_at_ms, t.updated_at_ms
                     FROM media_items t
                     WHERE t.universe = 'music' AND t.kind = 'track'
                       AND t.album_id IS NOT NULL AND t.album_id = ?1
                       AND ",
                    local_track_ref_sql!(),
                    " ORDER BY t.disc_number IS NULL ASC, t.disc_number ASC,
                              t.track_number IS NULL ASC, t.track_number ASC,
                              t.title COLLATE NOCASE ASC, t.title ASC, t.id ASC
                      LIMIT ?2 OFFSET ?3",
                ))?;
                stmt.query_map(
                    params![parent.id.as_str(), limit, offset],
                    row_to_media_item,
                )?
                .collect::<Result<Vec<_>, _>>()?
            }
            MediaKind::Artist => {
                let mut stmt = tx.prepare_cached(concat!(
                    "SELECT t.id, t.universe, t.kind, t.title, t.subtitle, t.artists_json,
                            t.album, t.album_id, t.track_number, t.disc_number, t.duration_ms,
                            t.isrc, t.artwork_url, t.artwork_plugin_id, t.explicit, t.liked,
                            t.liked_at_ms, t.created_at_ms, t.updated_at_ms
                     FROM media_items t
                     WHERE t.universe = 'music' AND t.kind = 'track'
                       AND ",
                    local_track_ref_sql!(),
                    " AND ",
                    artist_track_match_sql!(),
                    " ORDER BY t.album IS NULL ASC, t.album COLLATE NOCASE ASC, t.album ASC,
                              COALESCE(t.album_id, '') ASC,
                              t.disc_number IS NULL ASC, t.disc_number ASC,
                              t.track_number IS NULL ASC, t.track_number ASC,
                              t.title COLLATE NOCASE ASC, t.title ASC, t.id ASC
                      LIMIT ?2 OFFSET ?3",
                ))?;
                stmt.query_map(params![parent.title, limit, offset], row_to_media_item)?
                    .collect::<Result<Vec<_>, _>>()?
            }
            _ => Vec::new(),
        };
        tx.commit()?;
        Ok(tracks)
    }

    /// Validates that `track_id` is a local Music track belonging to local album or artist `parent_id`.
    pub fn music_member(&self, parent_id: &MediaId, track_id: &MediaId) -> Result<bool, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let Some(parent) = music_destination_conn(&tx, parent_id)? else {
            tx.commit()?;
            return Ok(false);
        };
        let member = match parent.kind {
            MediaKind::Album => tx
                .prepare_cached(concat!(
                    "SELECT EXISTS (
                    SELECT 1 FROM media_items t
                    WHERE t.id = ?2 AND t.universe = 'music' AND t.kind = 'track'
                      AND t.album_id = ?1 AND ",
                    local_track_ref_sql!(),
                    ")",
                ))?
                .query_row(params![parent.id.as_str(), track_id.as_str()], |row| {
                    row.get(0)
                })?,
            MediaKind::Artist => tx
                .prepare_cached(concat!(
                    "SELECT EXISTS (
                    SELECT 1 FROM media_items t
                    WHERE t.id = ?2 AND t.universe = 'music' AND t.kind = 'track'
                      AND ",
                    local_track_ref_sql!(),
                    " AND ",
                    artist_track_match_sql!(),
                    ")",
                ))?
                .query_row(params![parent.title, track_id.as_str()], |row| row.get(0))?,
            _ => false,
        };
        tx.commit()?;
        Ok(member)
    }

    /// Samples one local Music track for a validated local album or artist, excluding `excluded`.
    pub fn shuffle_detail(
        &self,
        parent_id: &MediaId,
        excluded: Option<&str>,
    ) -> Result<Option<MediaItem>, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let Some(parent) = music_destination_conn(&tx, parent_id)? else {
            tx.commit()?;
            return Ok(None);
        };
        let track = match parent.kind {
            MediaKind::Album => tx
                .prepare_cached(concat!(
                    "SELECT t.id, t.universe, t.kind, t.title, t.subtitle, t.artists_json,
                            t.album, t.album_id, t.track_number, t.disc_number, t.duration_ms,
                            t.isrc, t.artwork_url, t.artwork_plugin_id, t.explicit, t.liked,
                            t.liked_at_ms, t.created_at_ms, t.updated_at_ms
                     FROM media_items t INDEXED BY idx_music_tracks_album
                     WHERE t.universe = 'music' AND t.kind = 'track'
                       AND t.album_id IS NOT NULL AND t.album_id = ?1
                       AND t.id IS NOT ?2
                       AND ",
                    local_track_ref_sql!(),
                    " ORDER BY RANDOM()
                      LIMIT 1",
                ))?
                .query_row(params![parent.id.as_str(), excluded], row_to_media_item)
                .optional()?,
            MediaKind::Artist => tx
                .prepare_cached(concat!(
                    "SELECT t.id, t.universe, t.kind, t.title, t.subtitle, t.artists_json,
                            t.album, t.album_id, t.track_number, t.disc_number, t.duration_ms,
                            t.isrc, t.artwork_url, t.artwork_plugin_id, t.explicit, t.liked,
                            t.liked_at_ms, t.created_at_ms, t.updated_at_ms
                     FROM media_items t
                     WHERE t.universe = 'music' AND t.kind = 'track'
                       AND t.id IS NOT ?2
                       AND ",
                    local_track_ref_sql!(),
                    " AND ",
                    artist_track_match_sql!(),
                    " ORDER BY RANDOM()
                      LIMIT 1",
                ))?
                .query_row(params![parent.title, excluded], row_to_media_item)
                .optional()?,
            _ => None,
        };
        tx.commit()?;
        Ok(track)
    }

    /// Returns distinct available normalized index buckets (`A`–`Z`, then `#`) for validated local Music artists.
    pub fn music_artist_index(&self, favorites_only: bool) -> Result<Vec<String>, CoreError> {
        let sql = if favorites_only {
            "WITH buckets(pos, bucket) AS (
                 VALUES (0,'A'),(1,'B'),(2,'C'),(3,'D'),(4,'E'),(5,'F'),(6,'G'),(7,'H'),
                        (8,'I'),(9,'J'),(10,'K'),(11,'L'),(12,'M'),(13,'N'),(14,'O'),(15,'P'),
                        (16,'Q'),(17,'R'),(18,'S'),(19,'T'),(20,'U'),(21,'V'),(22,'W'),(23,'X'),
                        (24,'Y'),(25,'Z'),(26,'#')
             )
             SELECT b.bucket
             FROM buckets b
             WHERE EXISTS (
                 SELECT 1
                 FROM media_items m INDEXED BY idx_music_artists_bucket_liked
                 WHERE m.universe = 'music' AND m.kind = 'artist' AND m.liked = 1
                   AND m.title_bucket = b.bucket
                   AND EXISTS (
                       SELECT 1 FROM provider_refs r
                       WHERE r.media_id = m.id AND r.plugin_id = 'local' AND r.role = 'catalog'
                   )
             )
             ORDER BY b.pos ASC"
        } else {
            "WITH buckets(pos, bucket) AS (
                 VALUES (0,'A'),(1,'B'),(2,'C'),(3,'D'),(4,'E'),(5,'F'),(6,'G'),(7,'H'),
                        (8,'I'),(9,'J'),(10,'K'),(11,'L'),(12,'M'),(13,'N'),(14,'O'),(15,'P'),
                        (16,'Q'),(17,'R'),(18,'S'),(19,'T'),(20,'U'),(21,'V'),(22,'W'),(23,'X'),
                        (24,'Y'),(25,'Z'),(26,'#')
             )
             SELECT b.bucket
             FROM buckets b
             WHERE EXISTS (
                 SELECT 1
                 FROM media_items m INDEXED BY idx_music_artists_bucket
                 WHERE m.universe = 'music' AND m.kind = 'artist'
                   AND m.title_bucket = b.bucket
                   AND EXISTS (
                       SELECT 1 FROM provider_refs r
                       WHERE r.media_id = m.id AND r.plugin_id = 'local' AND r.role = 'catalog'
                   )
             )
             ORDER BY b.pos ASC"
        };
        let conn = self.lock();
        let mut stmt = conn.prepare_cached(sql)?;
        stmt.query_map([], |row| row.get(0))?
            .collect::<Result<Vec<_>, _>>()
            .map_err(CoreError::from)
    }

    /// Lists up to 100 validated local Music artists in normalized bucket `bucket` (`A`–`Z` or `#`).
    pub fn music_artist_page(
        &self,
        bucket: &str,
        favorites_only: bool,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<MediaItem>, CoreError> {
        if !(1..=100).contains(&limit) {
            return Err(CoreError::InvalidInput(
                "music artist page size must be between 1 and 100".into(),
            ));
        }
        if !is_valid_artist_bucket(bucket) {
            return Err(CoreError::InvalidInput(
                "artist bucket must be A-Z or #".into(),
            ));
        }
        let sql = if favorites_only {
            "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                    m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                    m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                    m.created_at_ms, m.updated_at_ms
             FROM media_items m INDEXED BY idx_music_artists_bucket_liked
             WHERE m.universe = 'music' AND m.kind = 'artist' AND m.liked = 1
               AND m.title_bucket = ?1
               AND EXISTS (
                   SELECT 1 FROM provider_refs r
                   WHERE r.media_id = m.id AND r.plugin_id = 'local' AND r.role = 'catalog'
               )
             ORDER BY m.title COLLATE NOCASE ASC, m.title ASC,
                      m.artist_text COLLATE NOCASE ASC, m.artist_text ASC, m.id ASC
             LIMIT ?2 OFFSET ?3"
        } else {
            "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                    m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                    m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                    m.created_at_ms, m.updated_at_ms
             FROM media_items m INDEXED BY idx_music_artists_bucket
             WHERE m.universe = 'music' AND m.kind = 'artist'
               AND m.title_bucket = ?1
               AND EXISTS (
                   SELECT 1 FROM provider_refs r
                   WHERE r.media_id = m.id AND r.plugin_id = 'local' AND r.role = 'catalog'
               )
             ORDER BY m.title COLLATE NOCASE ASC, m.title ASC,
                      m.artist_text COLLATE NOCASE ASC, m.artist_text ASC, m.id ASC
             LIMIT ?2 OFFSET ?3"
        };
        let conn = self.lock();
        let mut stmt = conn.prepare_cached(sql)?;
        stmt.query_map(params![bucket, limit, offset], row_to_media_item)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(CoreError::from)
    }

    /// Returns sorted distinct disc numbers for a validated local Music album, with `0` for unnumbered tracks last.
    pub fn music_discs(&self, parent_id: &MediaId) -> Result<Vec<u32>, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let Some(parent) = music_destination_conn(&tx, parent_id)? else {
            tx.commit()?;
            return Ok(Vec::new());
        };
        if parent.kind != MediaKind::Album {
            tx.commit()?;
            return Ok(Vec::new());
        }
        let discs = {
            let mut stmt = tx.prepare_cached(concat!(
                "SELECT disc
                 FROM (
                     SELECT DISTINCT CASE
                         WHEN t.disc_number IS NOT NULL AND t.disc_number > 0 THEN t.disc_number
                         ELSE 0
                     END AS disc
                     FROM media_items t INDEXED BY idx_music_tracks_album
                     WHERE t.universe = 'music' AND t.kind = 'track'
                       AND t.album_id IS NOT NULL AND t.album_id = ?1
                       AND ",
                local_track_ref_sql!(),
                " )
                 ORDER BY disc = 0 ASC, disc ASC",
            ))?;
            stmt.query_map(params![parent.id.as_str()], |row| {
                let raw: i64 = row.get(0)?;
                u32::try_from(raw).map_err(|_| rusqlite::Error::IntegralValueOutOfRange(0, raw))
            })?
            .collect::<Result<Vec<_>, _>>()?
        };
        tx.commit()?;
        Ok(discs)
    }

    /// Lists up to 100 local Music tracks for one disc (`0` for unnumbered) of a validated local album.
    pub fn music_disc_page(
        &self,
        parent_id: &MediaId,
        disc: u32,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<MediaItem>, CoreError> {
        if !(1..=100).contains(&limit) {
            return Err(CoreError::InvalidInput(
                "music disc page size must be between 1 and 100".into(),
            ));
        }
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let Some(parent) = music_destination_conn(&tx, parent_id)? else {
            tx.commit()?;
            return Ok(Vec::new());
        };
        if parent.kind != MediaKind::Album {
            tx.commit()?;
            return Ok(Vec::new());
        }
        let tracks = if disc > 0 {
            let mut stmt = tx.prepare_cached(concat!(
                "SELECT t.id, t.universe, t.kind, t.title, t.subtitle, t.artists_json,
                        t.album, t.album_id, t.track_number, t.disc_number, t.duration_ms,
                        t.isrc, t.artwork_url, t.artwork_plugin_id, t.explicit, t.liked,
                        t.liked_at_ms, t.created_at_ms, t.updated_at_ms
                 FROM media_items t INDEXED BY idx_music_tracks_album
                 WHERE t.universe = 'music' AND t.kind = 'track'
                   AND t.album_id IS NOT NULL AND t.album_id = ?1
                   AND (t.disc_number IS NULL) = 0 AND t.disc_number = ?2
                   AND ",
                local_track_ref_sql!(),
                " ORDER BY t.track_number IS NULL ASC, t.track_number ASC,
                          t.title COLLATE NOCASE ASC, t.title ASC, t.id ASC
                  LIMIT ?3 OFFSET ?4",
            ))?;
            stmt.query_map(
                params![parent.id.as_str(), i64::from(disc), limit, offset],
                row_to_media_item,
            )?
            .collect::<Result<Vec<_>, _>>()?
        } else {
            let mut stmt = tx.prepare_cached(concat!(
                "SELECT t.id, t.universe, t.kind, t.title, t.subtitle, t.artists_json,
                        t.album, t.album_id, t.track_number, t.disc_number, t.duration_ms,
                        t.isrc, t.artwork_url, t.artwork_plugin_id, t.explicit, t.liked,
                        t.liked_at_ms, t.created_at_ms, t.updated_at_ms
                 FROM media_items t INDEXED BY idx_music_tracks_album
                 WHERE t.universe = 'music' AND t.kind = 'track'
                   AND t.album_id IS NOT NULL AND t.album_id = ?1
                   AND (t.disc_number IS NULL OR t.disc_number <= 0)
                   AND ",
                local_track_ref_sql!(),
                " ORDER BY t.track_number IS NULL ASC, t.track_number ASC,
                          t.title COLLATE NOCASE ASC, t.title ASC, t.id ASC
                  LIMIT ?2 OFFSET ?3",
            ))?;
            stmt.query_map(
                params![parent.id.as_str(), limit, offset],
                row_to_media_item,
            )?
            .collect::<Result<Vec<_>, _>>()?
        };
        tx.commit()?;
        Ok(tracks)
    }

    /// Samples one local Music track from `disc` (`0` for unnumbered) of a validated local album, excluding `excluded`.
    pub fn shuffle_disc(
        &self,
        parent_id: &MediaId,
        disc: u32,
        excluded: Option<&str>,
    ) -> Result<Option<MediaItem>, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let Some(parent) = music_destination_conn(&tx, parent_id)? else {
            tx.commit()?;
            return Ok(None);
        };
        if parent.kind != MediaKind::Album {
            tx.commit()?;
            return Ok(None);
        }
        let track = if disc > 0 {
            tx.prepare_cached(concat!(
                "SELECT t.id, t.universe, t.kind, t.title, t.subtitle, t.artists_json,
                        t.album, t.album_id, t.track_number, t.disc_number, t.duration_ms,
                        t.isrc, t.artwork_url, t.artwork_plugin_id, t.explicit, t.liked,
                        t.liked_at_ms, t.created_at_ms, t.updated_at_ms
                 FROM media_items t INDEXED BY idx_music_tracks_album
                 WHERE t.universe = 'music' AND t.kind = 'track'
                   AND t.album_id IS NOT NULL AND t.album_id = ?1
                   AND (t.disc_number IS NULL) = 0 AND t.disc_number = ?2
                   AND t.id IS NOT ?3
                   AND ",
                local_track_ref_sql!(),
                " ORDER BY RANDOM()
                  LIMIT 1",
            ))?
            .query_row(
                params![parent.id.as_str(), i64::from(disc), excluded],
                row_to_media_item,
            )
            .optional()?
        } else {
            tx.prepare_cached(concat!(
                "SELECT t.id, t.universe, t.kind, t.title, t.subtitle, t.artists_json,
                        t.album, t.album_id, t.track_number, t.disc_number, t.duration_ms,
                        t.isrc, t.artwork_url, t.artwork_plugin_id, t.explicit, t.liked,
                        t.liked_at_ms, t.created_at_ms, t.updated_at_ms
                 FROM media_items t INDEXED BY idx_music_tracks_album
                 WHERE t.universe = 'music' AND t.kind = 'track'
                   AND t.album_id IS NOT NULL AND t.album_id = ?1
                   AND (t.disc_number IS NULL OR t.disc_number <= 0)
                   AND t.id IS NOT ?2
                   AND ",
                local_track_ref_sql!(),
                " ORDER BY RANDOM()
                  LIMIT 1",
            ))?
            .query_row(params![parent.id.as_str(), excluded], row_to_media_item)
            .optional()?
        };
        tx.commit()?;
        Ok(track)
    }

    /// Lists up to 100 Music playlists in deterministic recently-updated order with track counts
    /// and first-track cover IDs.
    pub fn music_playlists(
        &self,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<MusicPlaylist>, CoreError> {
        if !(1..=100).contains(&limit) {
            return Err(CoreError::InvalidInput(
                "music playlist page size must be between 1 and 100".into(),
            ));
        }
        let conn = self.lock();
        let mut stmt = conn.prepare_cached(
            "SELECT c.id,
                    c.title,
                    c.cas_version,
                    (SELECT COUNT(*)
                     FROM collection_items ci
                     INNER JOIN media_items m ON m.id = ci.media_id
                     WHERE ci.collection_id = c.id
                       AND m.universe = 'music'
                       AND m.kind = 'track'),
                    (SELECT ci.media_id
                     FROM collection_items ci
                     INNER JOIN media_items m ON m.id = ci.media_id
                     WHERE ci.collection_id = c.id
                       AND m.universe = 'music'
                       AND m.kind = 'track'
                     ORDER BY ci.position ASC
                     LIMIT 1)
             FROM collections c INDEXED BY idx_music_playlists
             WHERE c.universe = 'music' AND c.kind = 'playlist'
             ORDER BY c.updated_at_ms DESC, c.created_at_ms DESC, c.id ASC
             LIMIT ?1 OFFSET ?2",
        )?;
        stmt.query_map(params![limit, offset], row_to_music_playlist)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(CoreError::from)
    }

    /// Reads one consistent Music playlist header and a page of up to 100 Music tracks ordered by
    /// occurrence. Returns `Ok(None)` when `id` does not identify a Music playlist.
    pub fn music_playlist_page(
        &self,
        id: &str,
        offset: u32,
        limit: u32,
    ) -> Result<Option<MusicPlaylistPage>, CoreError> {
        if !(1..=100).contains(&limit) {
            return Err(CoreError::InvalidInput(
                "music playlist track page size must be between 1 and 100".into(),
            ));
        }
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        let playlist = tx
            .prepare_cached(
                "SELECT c.id,
                        c.title,
                        c.cas_version,
                        (SELECT COUNT(*)
                         FROM collection_items ci
                         INNER JOIN media_items m ON m.id = ci.media_id
                         WHERE ci.collection_id = c.id
                           AND m.universe = 'music'
                           AND m.kind = 'track'),
                        (SELECT ci.media_id
                         FROM collection_items ci
                         INNER JOIN media_items m ON m.id = ci.media_id
                         WHERE ci.collection_id = c.id
                           AND m.universe = 'music'
                           AND m.kind = 'track'
                         ORDER BY ci.position ASC
                         LIMIT 1)
                 FROM collections c
                 WHERE c.id = ?1 AND c.universe = 'music' AND c.kind = 'playlist'",
            )?
            .query_row(params![id], row_to_music_playlist)
            .optional()?;
        let Some(playlist) = playlist else {
            tx.commit()?;
            return Ok(None);
        };
        let tracks = {
            let mut stmt = tx.prepare_cached(
                "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                        m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                        m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                        m.created_at_ms, m.updated_at_ms
                 FROM collection_items ci
                 INNER JOIN media_items m ON m.id = ci.media_id
                 WHERE ci.collection_id = ?1
                   AND m.universe = 'music'
                   AND m.kind = 'track'
                 ORDER BY ci.position ASC
                 LIMIT ?2 OFFSET ?3",
            )?;
            stmt.query_map(params![id, limit, offset], row_to_media_item)?
                .collect::<Result<Vec<_>, _>>()?
        };
        tx.commit()?;
        Ok(Some(MusicPlaylistPage { playlist, tracks }))
    }

    /// Lists up to 100 saved Music tracks (all saved tracks, regardless of liked state) in
    /// deterministic title order for playlist track selection.
    pub fn music_playlist_candidates(
        &self,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<MediaItem>, CoreError> {
        if !(1..=100).contains(&limit) {
            return Err(CoreError::InvalidInput(
                "music playlist candidates page size must be between 1 and 100".into(),
            ));
        }
        let conn = self.lock();
        let mut stmt = conn.prepare_cached(
            "SELECT id, universe, kind, title, subtitle, artists_json, album, album_id,
                    track_number, disc_number, duration_ms, isrc, artwork_url, artwork_plugin_id,
                    explicit, liked, liked_at_ms, created_at_ms, updated_at_ms
             FROM media_items INDEXED BY idx_music_tracks_title
             WHERE universe = 'music' AND kind = 'track'
             ORDER BY title COLLATE NOCASE ASC, title ASC,
                      artist_text COLLATE NOCASE ASC, artist_text ASC, id ASC
             LIMIT ?1 OFFSET ?2",
        )?;
        stmt.query_map(params![limit, offset], row_to_media_item)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(CoreError::from)
    }

    /// Checks whether `track_id` is a Music track present in Music playlist `id`.
    pub fn music_playlist_member(&self, id: &str, track_id: &MediaId) -> Result<bool, CoreError> {
        let conn = self.lock();
        conn.prepare_cached(
            "SELECT EXISTS (
                 SELECT 1
                 FROM collections c
                 INNER JOIN collection_items ci ON ci.collection_id = c.id
                 INNER JOIN media_items m ON m.id = ci.media_id
                 WHERE c.id = ?1
                   AND c.universe = 'music'
                   AND c.kind = 'playlist'
                   AND ci.media_id = ?2
                   AND m.universe = 'music'
                   AND m.kind = 'track'
             )",
        )?
        .query_row(params![id, track_id.as_str()], |row| row.get(0))
        .map_err(CoreError::from)
    }

    /// Samples one Music track from Music playlist `id` across all pages, excluding every
    /// occurrence of `excluded`.
    pub fn shuffle_playlist(
        &self,
        id: &str,
        excluded: Option<&str>,
    ) -> Result<Option<MediaItem>, CoreError> {
        let conn = self.lock();
        conn.prepare_cached(
            "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                    m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                    m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                    m.created_at_ms, m.updated_at_ms
             FROM collections c
             INNER JOIN collection_items ci ON ci.collection_id = c.id
             INNER JOIN media_items m ON m.id = ci.media_id
             WHERE c.id = ?1
               AND c.universe = 'music'
               AND c.kind = 'playlist'
               AND m.universe = 'music'
               AND m.kind = 'track'
               AND m.id IS NOT ?2
             ORDER BY RANDOM()
             LIMIT 1",
        )?
        .query_row(params![id, excluded], row_to_media_item)
        .optional()
        .map_err(CoreError::from)
    }

    /// Applies one atomic Music playlist mutation guarded by an opaque CAS `version` token
    /// (required for every action except [`PlaylistAction::Create`]).
    ///
    /// Preserves `added_at_ms`, duplicate track occurrences, and sparse position gaps without
    /// partial writes. Returns `stale: true` when the target Music playlist no longer exists or
    /// its CAS version has changed.
    pub fn edit_music_playlist(
        &self,
        edit: PlaylistEdit,
        now_ms: i64,
    ) -> Result<PlaylistEditResult, CoreError> {
        match edit.action {
            PlaylistAction::Create => {
                let title = require_playlist_title(edit.title.as_deref())?;
                let mut conn = self.lock();
                let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
                let new_id = Uuid::new_v4().to_string();
                tx.execute(
                    "INSERT INTO collections (
                         id, universe, kind, title, description, artwork_url,
                         created_at_ms, updated_at_ms
                     ) VALUES (?1, 'music', 'playlist', ?2, NULL, NULL, ?3, ?3)",
                    params![&new_id, title, now_ms],
                )?;
                tx.commit()?;
                Ok(PlaylistEditResult {
                    stale: false,
                    id: Some(new_id),
                    mutated: true,
                })
            }
            PlaylistAction::Rename => {
                let id = require_non_empty(edit.id, "playlist id")?;
                let version = require_version(edit.version)?;
                let title = require_playlist_title(edit.title.as_deref())?;
                let mut conn = self.lock();
                let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
                if !music_playlist_cas_matches(&tx, &id, &version)? {
                    tx.commit()?;
                    return Ok(PlaylistEditResult {
                        stale: true,
                        id: None,
                        mutated: false,
                    });
                }
                tx.execute(
                    "UPDATE collections
                     SET title = ?1, updated_at_ms = ?2
                     WHERE id = ?3 AND universe = 'music' AND kind = 'playlist'",
                    params![title, now_ms, &id],
                )?;
                tx.commit()?;
                Ok(PlaylistEditResult {
                    stale: false,
                    id: Some(id),
                    mutated: true,
                })
            }
            PlaylistAction::Append => {
                let id = require_non_empty(edit.id, "playlist id")?;
                let version = require_version(edit.version)?;
                let track_id = require_non_empty(edit.track_id, "track id")?;
                let mut conn = self.lock();
                let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
                if !music_playlist_cas_matches(&tx, &id, &version)? {
                    tx.commit()?;
                    return Ok(PlaylistEditResult {
                        stale: true,
                        id: None,
                        mutated: false,
                    });
                }
                let media_kind: Option<(String, String)> = tx
                    .query_row(
                        "SELECT universe, kind FROM media_items WHERE id = ?1",
                        params![&track_id],
                        |row| Ok((row.get(0)?, row.get(1)?)),
                    )
                    .optional()?;
                let Some((universe, kind)) = media_kind else {
                    return Err(CoreError::NotFound(track_id));
                };
                if universe != Universe::Music.as_str() || kind != MediaKind::Track.as_str() {
                    return Err(CoreError::InvalidInput(
                        "only music tracks can be added to a music playlist".into(),
                    ));
                }
                let last_pos: i64 = tx.query_row(
                    "SELECT COALESCE(MAX(position), -1)
                     FROM collection_items
                     WHERE collection_id = ?1",
                    params![&id],
                    |row| row.get(0),
                )?;
                let next_pos = if last_pos >= i64::MAX - 1 {
                    Self::compact_collection_positions(&tx, &id)?
                } else {
                    last_pos + 1
                };
                tx.execute(
                    "INSERT INTO collection_items (collection_id, media_id, position, added_at_ms)
                     VALUES (?1, ?2, ?3, ?4)",
                    params![&id, &track_id, next_pos, now_ms],
                )?;
                tx.execute(
                    "UPDATE collections
                     SET updated_at_ms = ?1
                     WHERE id = ?2 AND universe = 'music' AND kind = 'playlist'",
                    params![now_ms, &id],
                )?;
                tx.commit()?;
                Ok(PlaylistEditResult {
                    stale: false,
                    id: Some(id),
                    mutated: true,
                })
            }
            PlaylistAction::Remove => {
                let id = require_non_empty(edit.id, "playlist id")?;
                let version = require_version(edit.version)?;
                let position = edit.position.ok_or_else(|| {
                    CoreError::InvalidInput("playlist remove position is required".into())
                })?;
                let mut conn = self.lock();
                let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
                if !music_playlist_cas_matches(&tx, &id, &version)? {
                    tx.commit()?;
                    return Ok(PlaylistEditResult {
                        stale: true,
                        id: None,
                        mutated: false,
                    });
                }
                let db_pos: Option<i64> = tx
                    .query_row(
                        "SELECT ci.position
                         FROM collection_items ci
                         INNER JOIN media_items m ON m.id = ci.media_id
                         WHERE ci.collection_id = ?1
                           AND m.universe = 'music'
                           AND m.kind = 'track'
                         ORDER BY ci.position ASC
                         LIMIT 1 OFFSET ?2",
                        params![&id, i64::from(position)],
                        |row| row.get(0),
                    )
                    .optional()?;
                let Some(db_pos) = db_pos else {
                    return Err(CoreError::InvalidInput(
                        "playlist position out of range".into(),
                    ));
                };
                tx.execute(
                    "DELETE FROM collection_items WHERE collection_id = ?1 AND position = ?2",
                    params![&id, db_pos],
                )?;
                tx.execute(
                    "UPDATE collections
                     SET updated_at_ms = ?1
                     WHERE id = ?2 AND universe = 'music' AND kind = 'playlist'",
                    params![now_ms, &id],
                )?;
                tx.commit()?;
                Ok(PlaylistEditResult {
                    stale: false,
                    id: Some(id),
                    mutated: true,
                })
            }
            PlaylistAction::Move => {
                let id = require_non_empty(edit.id, "playlist id")?;
                let version = require_version(edit.version)?;
                let from = edit.position.ok_or_else(|| {
                    CoreError::InvalidInput("playlist move position is required".into())
                })?;
                let to = edit.target.ok_or_else(|| {
                    CoreError::InvalidInput("playlist move target is required".into())
                })?;
                let mut conn = self.lock();
                let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
                if !music_playlist_cas_matches(&tx, &id, &version)? {
                    tx.commit()?;
                    return Ok(PlaylistEditResult {
                        stale: true,
                        id: None,
                        mutated: false,
                    });
                }
                let lo = from.min(to);
                let hi = from.max(to);
                let span = i64::from(hi) - i64::from(lo) + 1;
                let rows: Vec<(i64, String, i64)> = {
                    let mut stmt = tx.prepare_cached(
                        "SELECT ci.position, ci.media_id, ci.added_at_ms
                         FROM collection_items ci
                         INNER JOIN media_items m ON m.id = ci.media_id
                         WHERE ci.collection_id = ?1
                           AND m.universe = 'music'
                           AND m.kind = 'track'
                         ORDER BY ci.position ASC
                         LIMIT ?2 OFFSET ?3",
                    )?;
                    stmt.query_map(params![&id, span, i64::from(lo)], |row| {
                        Ok((row.get(0)?, row.get(1)?, row.get(2)?))
                    })?
                    .collect::<Result<Vec<_>, _>>()?
                };
                if i64::try_from(rows.len()).ok() != Some(span) {
                    return Err(CoreError::InvalidInput(
                        "playlist move index out of range".into(),
                    ));
                }
                if from == to {
                    tx.commit()?;
                    return Ok(PlaylistEditResult {
                        stale: false,
                        id: Some(id),
                        mutated: false,
                    });
                }
                let len = rows.len();
                {
                    let mut update = tx.prepare_cached(
                        "UPDATE collection_items
                         SET media_id = ?1, added_at_ms = ?2
                         WHERE collection_id = ?3 AND position = ?4",
                    )?;
                    for (i, (db_pos, _, _)) in rows.iter().enumerate() {
                        let src = if from < to {
                            if i + 1 == len { 0 } else { i + 1 }
                        } else if i == 0 {
                            len - 1
                        } else {
                            i - 1
                        };
                        let (_, media_id, added_at_ms) = &rows[src];
                        update.execute(params![media_id.as_str(), *added_at_ms, &id, *db_pos])?;
                    }
                }
                tx.execute(
                    "UPDATE collections
                     SET updated_at_ms = ?1
                     WHERE id = ?2 AND universe = 'music' AND kind = 'playlist'",
                    params![now_ms, &id],
                )?;
                tx.commit()?;
                Ok(PlaylistEditResult {
                    stale: false,
                    id: Some(id),
                    mutated: true,
                })
            }
            PlaylistAction::Delete => {
                let id = require_non_empty(edit.id, "playlist id")?;
                let version = require_version(edit.version)?;
                let mut conn = self.lock();
                let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
                if !music_playlist_cas_matches(&tx, &id, &version)? {
                    tx.commit()?;
                    return Ok(PlaylistEditResult {
                        stale: true,
                        id: None,
                        mutated: false,
                    });
                }
                tx.execute(
                    "DELETE FROM collections
                     WHERE id = ?1 AND universe = 'music' AND kind = 'playlist'",
                    params![&id],
                )?;
                tx.commit()?;
                Ok(PlaylistEditResult {
                    stale: false,
                    id: Some(id),
                    mutated: true,
                })
            }
        }
    }

    /// Deletes a collection by ID, cascading to `collection_items`.
    /// Returns `true` if a collection was deleted.
    pub fn delete_collection(&self, collection_id: &str) -> Result<bool, CoreError> {
        let conn = self.lock();
        let deleted = conn.execute(
            "DELETE FROM collections WHERE id = ?1",
            params![collection_id],
        )?;
        Ok(deleted > 0)
    }

    /// Renames an existing collection to a non-empty trimmed `title`.
    /// Returns `true` if the collection existed and was updated.
    pub fn rename_collection(
        &self,
        collection_id: &str,
        title: &str,
        now_ms: i64,
    ) -> Result<bool, CoreError> {
        let trimmed = title.trim();
        if trimmed.is_empty() {
            return Err(CoreError::InvalidInput(
                "collection title must not be empty".into(),
            ));
        }
        let conn = self.lock();
        let updated = conn.execute(
            "UPDATE collections SET title = ?1, updated_at_ms = ?2 WHERE id = ?3",
            params![trimmed, now_ms, collection_id],
        )?;
        Ok(updated > 0)
    }

    /// Creates or updates a user collection (playlist, album, series, reading list, watched folder).
    pub fn upsert_collection(&self, collection: &Collection) -> Result<(), CoreError> {
        let conn = self.lock();
        upsert_collection_conn(&conn, collection)
    }

    /// Appends a [`MediaId`] to a collection at the next position.
    pub fn add_to_collection(
        &self,
        collection_id: &str,
        media_id: &MediaId,
        now_ms: i64,
    ) -> Result<i64, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let last_pos: i64 = tx.query_row(
            "SELECT COALESCE(MAX(position), -1) FROM collection_items WHERE collection_id = ?1",
            params![collection_id],
            |r| r.get(0),
        )?;
        // Backups reserve i64::MAX, so compact before an append would reach it.
        let next_pos = if last_pos >= i64::MAX - 1 {
            Self::compact_collection_positions(&tx, collection_id)?
        } else {
            last_pos + 1
        };
        tx.execute(
            "INSERT INTO collection_items (collection_id, media_id, position, added_at_ms)
             VALUES (?1, ?2, ?3, ?4)",
            params![collection_id, media_id.as_str(), next_pos, now_ms],
        )?;
        tx.execute(
            "UPDATE collections SET updated_at_ms = ?1 WHERE id = ?2",
            params![now_ms, collection_id],
        )?;
        tx.commit()?;
        Ok(next_pos)
    }

    /// Removes the item at 0-based ordered index `position` from a collection and compacts
    /// remaining positions to contiguous `0..N-1` so indices always match [`Self::collection_items`].
    pub fn remove_from_collection(
        &self,
        collection_id: &str,
        position: i64,
        now_ms: i64,
    ) -> Result<bool, CoreError> {
        if position < 0 {
            return Ok(false);
        }
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let target_pos: Option<i64> = tx
            .query_row(
                "SELECT position FROM collection_items
                 WHERE collection_id = ?1
                 ORDER BY position ASC
                 LIMIT 1 OFFSET ?2",
                params![collection_id, position],
                |r| r.get(0),
            )
            .optional()?;
        let Some(target_pos) = target_pos else {
            tx.commit()?;
            return Ok(false);
        };
        tx.execute(
            "DELETE FROM collection_items WHERE collection_id = ?1 AND position = ?2",
            params![collection_id, target_pos],
        )?;
        Self::compact_collection_positions(&tx, collection_id)?;
        tx.execute(
            "UPDATE collections SET updated_at_ms = ?1 WHERE id = ?2",
            params![now_ms, collection_id],
        )?;
        tx.commit()?;
        Ok(true)
    }

    /// Returns the next available position after compaction.
    fn compact_collection_positions(
        tx: &rusqlite::Transaction<'_>,
        collection_id: &str,
    ) -> Result<i64, CoreError> {
        let remaining_positions: Vec<i64> = {
            let mut stmt = tx.prepare(
                "SELECT position FROM collection_items
                 WHERE collection_id = ?1
                 ORDER BY position ASC",
            )?;
            let rows = stmt.query_map(params![collection_id], |r| r.get(0))?;
            rows.collect::<Result<Vec<_>, _>>()?
        };
        if remaining_positions
            .iter()
            .enumerate()
            .any(|(idx, &pos)| pos != idx as i64)
        {
            let rows: Vec<(String, i64)> = {
                let mut stmt = tx.prepare(
                    "SELECT media_id, added_at_ms FROM collection_items
                     WHERE collection_id = ?1
                     ORDER BY position ASC",
                )?;
                let iter =
                    stmt.query_map(params![collection_id], |r| Ok((r.get(0)?, r.get(1)?)))?;
                iter.collect::<Result<Vec<_>, _>>()?
            };
            tx.execute(
                "DELETE FROM collection_items WHERE collection_id = ?1",
                params![collection_id],
            )?;
            let mut insert_stmt = tx.prepare(
                "INSERT INTO collection_items (collection_id, media_id, position, added_at_ms)
                 VALUES (?1, ?2, ?3, ?4)",
            )?;
            for (idx, (media_id, added_at_ms)) in rows.into_iter().enumerate() {
                insert_stmt.execute(params![collection_id, media_id, idx as i64, added_at_ms])?;
            }
        }
        Ok(remaining_positions.len() as i64)
    }

    /// Lists collections in a universe ordered by most recently updated.
    pub fn list_collections(
        &self,
        universe: Universe,
        kind: Option<CollectionKind>,
    ) -> Result<Vec<Collection>, CoreError> {
        let conn = self.lock();
        let mut out = Vec::new();
        if let Some(k) = kind {
            let mut stmt = conn.prepare(
                "SELECT id, universe, kind, title, description, artwork_url, created_at_ms, updated_at_ms
                 FROM collections
                 WHERE universe = ?1 AND kind = ?2
                 ORDER BY updated_at_ms DESC",
            )?;
            let rows = stmt.query_map(params![universe.as_str(), k.as_str()], row_to_collection)?;
            for row in rows {
                out.push(row?);
            }
        } else {
            let mut stmt = conn.prepare(
                "SELECT id, universe, kind, title, description, artwork_url, created_at_ms, updated_at_ms
                 FROM collections
                 WHERE universe = ?1
                 ORDER BY updated_at_ms DESC",
            )?;
            let rows = stmt.query_map(params![universe.as_str()], row_to_collection)?;
            for row in rows {
                out.push(row?);
            }
        }
        Ok(out)
    }

    /// Returns ordered [`MediaItem`] entries inside a collection.
    pub fn collection_items(&self, collection_id: &str) -> Result<Vec<MediaItem>, CoreError> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                    m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                    m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                    m.created_at_ms, m.updated_at_ms
             FROM collection_items ci
             INNER JOIN media_items m ON m.id = ci.media_id
             WHERE ci.collection_id = ?1
             ORDER BY ci.position ASC",
        )?;
        let rows = stmt.query_map(params![collection_id], row_to_media_item)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(CoreError::from)
    }

    /// Upserts playback resume progress for a [`MediaId`].
    pub fn upsert_progress(&self, progress: &PlaybackProgress) -> Result<(), CoreError> {
        let conn = self.lock();
        upsert_progress_conn(&conn, progress)
    }

    /// Lists recently updated playback progress entries for a universe.
    pub fn recent_progress(
        &self,
        universe: Universe,
        limit: usize,
    ) -> Result<Vec<(MediaItem, PlaybackProgress)>, CoreError> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                    m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                    m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                    m.created_at_ms, m.updated_at_ms,
                    p.position_ms, p.duration_ms, p.completed, p.updated_at_ms
             FROM playback_progress p
             INNER JOIN media_items m ON m.id = p.media_id
             WHERE m.universe = ?1
             ORDER BY p.updated_at_ms DESC
             LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![universe.as_str(), limit as i64], |r| {
            let item = row_to_media_item(r)?;
            let prog = PlaybackProgress {
                media_id: item.id.clone(),
                position_ms: r.get::<_, i64>(19)?.max(0) as u64,
                duration_ms: r.get::<_, Option<i64>>(20)?.map(|v| v.max(0) as u64),
                completed: r.get::<_, i64>(21)? != 0,
                updated_at_ms: r.get(22)?,
            };
            Ok((item, prog))
        })?;
        rows.collect::<Result<Vec<_>, _>>().map_err(CoreError::from)
    }

    /// Records a play history session.
    pub fn record_play_history(
        &self,
        media_id: &MediaId,
        started_at_ms: i64,
        played_ms: u64,
        completed: bool,
    ) -> Result<i64, CoreError> {
        let conn = self.lock();
        insert_history_conn(&conn, media_id, started_at_ms, played_ms, completed)
    }

    pub(crate) fn persist_playback(
        &self,
        progress: &PlaybackProgress,
        history_started_at_ms: Option<i64>,
    ) -> Result<(), CoreError> {
        let Some(started_at_ms) = history_started_at_ms else {
            return self.upsert_progress(progress);
        };
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        upsert_progress_conn(&tx, progress)?;
        insert_history_conn(
            &tx,
            &progress.media_id,
            started_at_ms,
            progress.position_ms,
            progress.completed,
        )?;
        tx.commit()?;
        Ok(())
    }

    /// Lists recent play history entries for a universe.
    pub fn recent_history(
        &self,
        universe: Universe,
        limit: usize,
    ) -> Result<Vec<(PlayHistoryEntry, MediaItem)>, CoreError> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                    m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                    m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                    m.created_at_ms, m.updated_at_ms,
                    h.id, h.started_at_ms, h.played_ms, h.completed
             FROM play_history h
             INNER JOIN media_items m ON m.id = h.media_id
             WHERE m.universe = ?1
             ORDER BY h.started_at_ms DESC
             LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![universe.as_str(), limit as i64], |r| {
            let item = row_to_media_item(r)?;
            let entry = PlayHistoryEntry {
                id: r.get(19)?,
                media_id: item.id.clone(),
                started_at_ms: r.get(20)?,
                played_ms: r.get::<_, i64>(21)?.max(0) as u64,
                completed: r.get::<_, i64>(22)? != 0,
            };
            Ok((entry, item))
        })?;
        rows.collect::<Result<Vec<_>, _>>().map_err(CoreError::from)
    }

    pub fn heard_track(&self, id: &MediaId) -> Result<bool, CoreError> {
        Ok(self.lock().query_row(
            "SELECT EXISTS(SELECT 1 FROM play_history h JOIN media_items m ON m.id=h.media_id
              WHERE h.media_id=?1 AND m.universe='music' AND m.kind='track')",
            [&id.0],
            |row| row.get(0),
        )?)
    }

    /// The history row ID disambiguates repeated listens at the same instant.
    pub fn music_history(&self, offset: u32, limit: u32) -> Result<Vec<ListeningEntry>, CoreError> {
        if !(1..=100).contains(&limit) {
            return Err(CoreError::InvalidInput("invalid history page size".into()));
        }
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                    m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                    m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                    m.created_at_ms, m.updated_at_ms, h.id, h.started_at_ms
             FROM play_history h JOIN media_items m ON m.id=h.media_id
             WHERE m.universe='music' AND m.kind='track'
             ORDER BY h.started_at_ms DESC, h.id DESC LIMIT ?1 OFFSET ?2",
        )?;
        Ok(stmt
            .query_map(params![limit, offset], history_row)?
            .collect::<Result<Vec<_>, _>>()?)
    }

    /// Sample one listen across all pages, excluding every occurrence of the active track.
    pub fn shuffle_history(
        &self,
        excluded: Option<&str>,
    ) -> Result<Option<ListeningEntry>, CoreError> {
        Ok(self
            .lock()
            .query_row(
                "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                    m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                    m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                    m.created_at_ms, m.updated_at_ms, h.id, h.started_at_ms
             FROM play_history h JOIN media_items m ON m.id=h.media_id
             WHERE m.universe='music' AND m.kind='track' AND m.id IS NOT ?1
             ORDER BY RANDOM() LIMIT 1",
                [excluded],
                history_row,
            )
            .optional()?)
    }

    /// Rank both half-open windows in one snapshot, comparing only tracks present in both Top 50s.
    pub fn music_chart(
        &self,
        previous: i64,
        current: i64,
        end: i64,
    ) -> Result<Vec<ListeningEntry>, CoreError> {
        if previous >= current || current >= end {
            return Err(CoreError::InvalidInput("invalid chart windows".into()));
        }
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "WITH counts AS (
                SELECT h.media_id, h.started_at_ms >= ?2 AS recent, COUNT(*) AS plays,
                       TOTAL(h.played_ms) AS duration, MAX(h.started_at_ms) AS latest
                FROM play_history h JOIN media_items m ON m.id=h.media_id
                WHERE h.started_at_ms >= ?1 AND h.started_at_ms < ?3
                  AND m.universe='music' AND m.kind='track'
                GROUP BY h.media_id, recent
             ), ranks AS (
                SELECT *, ROW_NUMBER() OVER (PARTITION BY recent
                    ORDER BY plays DESC, duration DESC, latest DESC, media_id) AS place FROM counts
             )
             SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                    m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                    m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                    m.created_at_ms, m.updated_at_ms, r.plays, p.place-r.place
             FROM ranks r JOIN media_items m ON m.id=r.media_id
             LEFT JOIN ranks p ON p.media_id=r.media_id AND p.recent=0 AND p.place<=50
             WHERE r.recent=1 AND r.place<=50 ORDER BY r.place",
        )?;
        Ok(stmt
            .query_map(params![previous, current, end], |row| {
                Ok(ListeningEntry {
                    track: row_to_media_item(row)?,
                    occurrence: None,
                    started_at_ms: None,
                    plays: row.get(19)?,
                    delta: row.get(20)?,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?)
    }

    /// Lists top-played items for a universe ordered by play count, total played duration,
    /// and most recent play (backing Library Personal Top 50).
    pub fn top_played(
        &self,
        universe: Universe,
        limit: usize,
    ) -> Result<Vec<(MediaItem, u64)>, CoreError> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                    m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                    m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                    m.created_at_ms, m.updated_at_ms,
                    COUNT(h.id) AS play_count
             FROM play_history h
             INNER JOIN media_items m ON m.id = h.media_id
             WHERE m.universe = ?1
             GROUP BY m.id
             ORDER BY play_count DESC, SUM(h.played_ms) DESC, MAX(h.started_at_ms) DESC
             LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![universe.as_str(), limit as i64], |r| {
            let item = row_to_media_item(r)?;
            let count = r.get::<_, i64>(19)?.max(0) as u64;
            Ok((item, count))
        })?;
        rows.collect::<Result<Vec<_>, _>>().map_err(CoreError::from)
    }

    /// Pick one playable or readable item. Albums, artists, playlists and series
    /// are navigation destinations, not individual picks.
    pub fn random_pick(&self, universe: Universe) -> Result<Option<MediaItem>, CoreError> {
        let conn = self.lock();
        conn.query_row(
            "SELECT id, universe, kind, title, subtitle, artists_json, album, album_id,
                    track_number, disc_number, duration_ms, isrc, artwork_url, artwork_plugin_id,
                    explicit, liked, liked_at_ms, created_at_ms, updated_at_ms
             FROM media_items
             WHERE universe = ?1 AND (
                 (universe = 'music' AND kind = 'track') OR
                 (universe = 'video' AND kind IN ('movie', 'episode')) OR
                 (universe = 'books' AND kind IN ('book', 'chapter', 'comic', 'article'))
             )
             ORDER BY RANDOM()
             LIMIT 1",
            params![universe.as_str()],
            row_to_media_item,
        )
        .optional()
        .map_err(CoreError::from)
    }

    /// Inserts or updates a persistent download record.
    pub fn upsert_download(&self, record: &DownloadRecord) -> Result<(), CoreError> {
        let conn = self.lock();
        upsert_download_conn(&conn, record)
    }

    /// Fetches a download record by ID.
    pub fn get_download(&self, download_id: &str) -> Result<Option<DownloadRecord>, CoreError> {
        let conn = self.lock();
        conn.query_row(
            "SELECT id, media_id, plugin_id, provider_item_id, source_url, local_path,
                    total_bytes, downloaded_bytes, etag, last_modified, sha256, status,
                    error_code, updated_at_ms
             FROM downloads WHERE id = ?1",
            params![download_id],
            row_to_download,
        )
        .optional()
        .map_err(CoreError::from)
    }

    /// Lists completed downloads for `media_id` ordered by most recently updated.
    pub fn completed_downloads_for_media(
        &self,
        media_id: &MediaId,
    ) -> Result<Vec<DownloadRecord>, CoreError> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT id, media_id, plugin_id, provider_item_id, source_url, local_path,
                    total_bytes, downloaded_bytes, etag, last_modified, sha256, status,
                    error_code, updated_at_ms
             FROM downloads
             WHERE media_id = ?1 AND status = ?2
             ORDER BY updated_at_ms DESC",
        )?;
        let rows = stmt.query_map(
            params![media_id.as_str(), DownloadStatus::Completed.as_str()],
            row_to_download,
        )?;
        rows.collect::<Result<Vec<_>, _>>().map_err(CoreError::from)
    }

    /// Lists all download records for `media_id` ordered by most recently updated.
    pub fn downloads_for_media(
        &self,
        media_id: &MediaId,
    ) -> Result<Vec<DownloadRecord>, CoreError> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT id, media_id, plugin_id, provider_item_id, source_url, local_path,
                    total_bytes, downloaded_bytes, etag, last_modified, sha256, status,
                    error_code, updated_at_ms
             FROM downloads
             WHERE media_id = ?1
             ORDER BY updated_at_ms DESC",
        )?;
        let rows = stmt.query_map(params![media_id.as_str()], row_to_download)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(CoreError::from)
    }

    /// Lists all download records whose status is not [`DownloadStatus::Completed`].
    pub fn list_incomplete_downloads(&self) -> Result<Vec<DownloadRecord>, CoreError> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT id, media_id, plugin_id, provider_item_id, source_url, local_path,
                    total_bytes, downloaded_bytes, etag, last_modified, sha256, status,
                    error_code, updated_at_ms
             FROM downloads
             WHERE status != ?1
             ORDER BY updated_at_ms DESC",
        )?;
        let rows = stmt.query_map(params![DownloadStatus::Completed.as_str()], row_to_download)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(CoreError::from)
    }

    /// Lists downloads ordered by most recently updated.
    pub fn list_downloads(
        &self,
        status: Option<DownloadStatus>,
    ) -> Result<Vec<DownloadRecord>, CoreError> {
        let conn = self.lock();
        let mut out = Vec::new();
        if let Some(st) = status {
            let mut stmt = conn.prepare(
                "SELECT id, media_id, plugin_id, provider_item_id, source_url, local_path,
                        total_bytes, downloaded_bytes, etag, last_modified, sha256, status,
                        error_code, updated_at_ms
                 FROM downloads WHERE status = ?1 ORDER BY updated_at_ms DESC",
            )?;
            let rows = stmt.query_map(params![st.as_str()], row_to_download)?;
            for row in rows {
                out.push(row?);
            }
        } else {
            let mut stmt = conn.prepare(
                "SELECT id, media_id, plugin_id, provider_item_id, source_url, local_path,
                        total_bytes, downloaded_bytes, etag, last_modified, sha256, status,
                        error_code, updated_at_ms
                 FROM downloads ORDER BY updated_at_ms DESC",
            )?;
            let rows = stmt.query_map([], row_to_download)?;
            for row in rows {
                out.push(row?);
            }
        }
        Ok(out)
    }

    /// Lists downloads belonging to items in a specific [`Universe`].
    pub fn list_downloads_for_universe(
        &self,
        universe: Universe,
        status: Option<DownloadStatus>,
    ) -> Result<Vec<DownloadRecord>, CoreError> {
        let conn = self.lock();
        let mut out = Vec::new();
        if let Some(st) = status {
            let mut stmt = conn.prepare(
                "SELECT d.id, d.media_id, d.plugin_id, d.provider_item_id, d.source_url,
                        d.local_path, d.total_bytes, d.downloaded_bytes, d.etag,
                        d.last_modified, d.sha256, d.status, d.error_code, d.updated_at_ms
                 FROM downloads d
                 INNER JOIN media_items m ON m.id = d.media_id
                 WHERE m.universe = ?1 AND d.status = ?2
                 ORDER BY d.updated_at_ms DESC",
            )?;
            let rows = stmt.query_map(params![universe.as_str(), st.as_str()], row_to_download)?;
            for row in rows {
                out.push(row?);
            }
        } else {
            let mut stmt = conn.prepare(
                "SELECT d.id, d.media_id, d.plugin_id, d.provider_item_id, d.source_url,
                        d.local_path, d.total_bytes, d.downloaded_bytes, d.etag,
                        d.last_modified, d.sha256, d.status, d.error_code, d.updated_at_ms
                 FROM downloads d
                 INNER JOIN media_items m ON m.id = d.media_id
                 WHERE m.universe = ?1
                 ORDER BY d.updated_at_ms DESC",
            )?;
            let rows = stmt.query_map(params![universe.as_str()], row_to_download)?;
            for row in rows {
                out.push(row?);
            }
        }
        Ok(out)
    }

    /// Searches local library items using SQLite FTS5 prefix matching (safely sanitized).
    /// When `kind` is `Some(k)`, only items of that exact `MediaKind` are returned.
    pub fn search_fts(
        &self,
        raw_query: &str,
        universe: Option<Universe>,
        kind: Option<MediaKind>,
        limit: usize,
    ) -> Result<Vec<MediaItem>, CoreError> {
        let Some(fts_query) = sanitize_fts_query(raw_query) else {
            return Ok(Vec::new());
        };
        let conn = self.lock();
        let mut out = Vec::new();
        match (universe, kind) {
            (Some(u), Some(k)) => {
                let mut stmt = conn.prepare(
                    "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                            m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                            m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                            m.created_at_ms, m.updated_at_ms
                     FROM media_items_fts f
                     INNER JOIN media_items m ON m.rowid = f.rowid
                     WHERE media_items_fts MATCH ?1 AND m.universe = ?2 AND m.kind = ?3
                     ORDER BY bm25(media_items_fts), m.updated_at_ms DESC
                     LIMIT ?4",
                )?;
                let rows = stmt.query_map(
                    params![fts_query, u.as_str(), k.as_str(), limit as i64],
                    row_to_media_item,
                )?;
                for row in rows {
                    out.push(row?);
                }
            }
            (Some(u), None) => {
                let mut stmt = conn.prepare(
                    "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                            m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                            m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                            m.created_at_ms, m.updated_at_ms
                     FROM media_items_fts f
                     INNER JOIN media_items m ON m.rowid = f.rowid
                     WHERE media_items_fts MATCH ?1 AND m.universe = ?2
                     ORDER BY bm25(media_items_fts), m.updated_at_ms DESC
                     LIMIT ?3",
                )?;
                let rows = stmt.query_map(
                    params![fts_query, u.as_str(), limit as i64],
                    row_to_media_item,
                )?;
                for row in rows {
                    out.push(row?);
                }
            }
            (None, Some(k)) => {
                let mut stmt = conn.prepare(
                    "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                            m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                            m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                            m.created_at_ms, m.updated_at_ms
                     FROM media_items_fts f
                     INNER JOIN media_items m ON m.rowid = f.rowid
                     WHERE media_items_fts MATCH ?1 AND m.kind = ?2
                     ORDER BY bm25(media_items_fts), m.updated_at_ms DESC
                     LIMIT ?3",
                )?;
                let rows = stmt.query_map(
                    params![fts_query, k.as_str(), limit as i64],
                    row_to_media_item,
                )?;
                for row in rows {
                    out.push(row?);
                }
            }
            (None, None) => {
                let mut stmt = conn.prepare(
                    "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                            m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                            m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                            m.created_at_ms, m.updated_at_ms
                     FROM media_items_fts f
                     INNER JOIN media_items m ON m.rowid = f.rowid
                     WHERE media_items_fts MATCH ?1
                     ORDER BY bm25(media_items_fts), m.updated_at_ms DESC
                     LIMIT ?2",
                )?;
                let rows = stmt.query_map(params![fts_query, limit as i64], row_to_media_item)?;
                for row in rows {
                    out.push(row?);
                }
            }
        }
        Ok(out)
    }

    /// Exports the full user library into a versioned JSON backup document
    /// from a consistent read transaction snapshot.
    pub fn export_backup_json(&self, now_ms: i64) -> Result<String, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Deferred)?;
        let media_items = {
            let mut stmt = tx.prepare(
                "SELECT id, universe, kind, title, subtitle, artists_json, album, album_id,
                        track_number, disc_number, duration_ms, isrc, artwork_url, artwork_plugin_id,
                        explicit, liked, liked_at_ms, created_at_ms, updated_at_ms
                 FROM media_items ORDER BY created_at_ms ASC, id ASC",
            )?;
            let rows = stmt.query_map([], row_to_media_item)?;
            rows.collect::<Result<Vec<_>, _>>()?
        };
        let provider_refs = {
            let mut stmt = tx.prepare(
                "SELECT media_id, plugin_id, role, provider_item_id, pinned_by_user, extra_json, updated_at_ms
                 FROM provider_refs ORDER BY media_id ASC, role ASC, plugin_id ASC",
            )?;
            let rows = stmt.query_map([], row_to_provider_ref)?;
            rows.collect::<Result<Vec<_>, _>>()?
        };
        let collections = {
            let mut stmt = tx.prepare(
                "SELECT id, universe, kind, title, description, artwork_url, created_at_ms, updated_at_ms
                 FROM collections ORDER BY created_at_ms ASC, id ASC",
            )?;
            let rows = stmt.query_map([], row_to_collection)?;
            rows.collect::<Result<Vec<_>, _>>()?
        };
        let collection_items = {
            let mut stmt = tx.prepare(
                "SELECT collection_id, media_id, position, added_at_ms
                 FROM collection_items ORDER BY collection_id ASC, position ASC",
            )?;
            let rows = stmt.query_map([], |r| {
                Ok(CollectionItem {
                    collection_id: r.get(0)?,
                    media_id: MediaId(r.get(1)?),
                    position: r.get(2)?,
                    added_at_ms: r.get(3)?,
                })
            })?;
            rows.collect::<Result<Vec<_>, _>>()?
        };
        let playback_progress = {
            let mut stmt = tx.prepare(
                "SELECT media_id, position_ms, duration_ms, completed, updated_at_ms
                 FROM playback_progress ORDER BY media_id ASC",
            )?;
            let rows = stmt.query_map([], |r| {
                Ok(PlaybackProgress {
                    media_id: MediaId(r.get(0)?),
                    position_ms: r.get::<_, i64>(1)?.max(0) as u64,
                    duration_ms: r.get::<_, Option<i64>>(2)?.map(|v| v.max(0) as u64),
                    completed: r.get::<_, i64>(3)? != 0,
                    updated_at_ms: r.get(4)?,
                })
            })?;
            rows.collect::<Result<Vec<_>, _>>()?
        };
        let play_history = {
            let mut stmt = tx.prepare(
                "SELECT id, media_id, started_at_ms, played_ms, completed
                 FROM play_history ORDER BY started_at_ms ASC, id ASC",
            )?;
            let rows = stmt.query_map([], |r| {
                Ok(PlayHistoryEntry {
                    id: r.get(0)?,
                    media_id: MediaId(r.get(1)?),
                    started_at_ms: r.get(2)?,
                    played_ms: r.get::<_, i64>(3)?.max(0) as u64,
                    completed: r.get::<_, i64>(4)? != 0,
                })
            })?;
            rows.collect::<Result<Vec<_>, _>>()?
        };
        tx.commit()?;

        let doc = BackupDocument {
            schema_version: BACKUP_SCHEMA_VERSION,
            exported_at_ms: now_ms,
            media_items,
            provider_refs,
            collections,
            collection_items,
            playback_progress,
            play_history,
        };
        serde_json::to_string_pretty(&doc).map_err(|e| CoreError::BackupFormat(e.to_string()))
    }

    /// Atomically imports a JSON backup without rebinding references or rolling back progress.
    /// Existing collections must match the complete set of positions and media IDs.
    /// Rejects payloads larger than [`MAX_BACKUP_JSON_BYTES`] before deserialization.
    pub fn import_backup_json(&self, json: &str) -> Result<BackupImportStats, CoreError> {
        if json.len() > MAX_BACKUP_JSON_BYTES {
            return Err(CoreError::BackupFormat(format!(
                "backup JSON exceeds maximum size of {MAX_BACKUP_JSON_BYTES} bytes"
            )));
        }
        let doc: BackupDocument =
            serde_json::from_str(json).map_err(|e| CoreError::BackupFormat(e.to_string()))?;
        if doc.schema_version != BACKUP_SCHEMA_VERSION {
            return Err(CoreError::BackupFormat(format!(
                "unsupported backup schemaVersion {}",
                doc.schema_version
            )));
        }

        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;

        for item in &doc.media_items {
            upsert_media_item_conn(&tx, item).map_err(|error| match error {
                CoreError::InvalidInput(reason) => CoreError::BackupFormat(reason),
                other => other,
            })?;
        }
        for pref in &doc.provider_refs {
            if let Some(existing) =
                find_by_provider_ref_conn(&tx, &pref.plugin_id, pref.role, &pref.provider_item_id)?
                && existing.id != pref.media_id
            {
                return Err(CoreError::BackupFormat(
                    "backup contains a provider reference already linked to another media item"
                        .into(),
                ));
            }
            attach_provider_ref_conn(&tx, pref, false)?;
        }
        import_collections(&tx, &doc)?;
        for prog in &doc.playback_progress {
            upsert_progress_conn(&tx, prog)?;
        }
        for h in &doc.play_history {
            let exists: bool = tx.query_row(
                "SELECT EXISTS(
                    SELECT 1 FROM play_history
                    WHERE media_id = ?1 AND started_at_ms = ?2 AND played_ms = ?3
                )",
                params![h.media_id.as_str(), h.started_at_ms, h.played_ms as i64],
                |r| r.get(0),
            )?;
            if !exists {
                tx.execute(
                    "INSERT INTO play_history (media_id, started_at_ms, played_ms, completed)
                     VALUES (?1, ?2, ?3, ?4)",
                    params![
                        h.media_id.as_str(),
                        h.started_at_ms,
                        h.played_ms as i64,
                        i64::from(h.completed)
                    ],
                )?;
            }
        }

        tx.commit()?;
        Ok(BackupImportStats {
            media_items: doc.media_items.len(),
            provider_refs: doc.provider_refs.len(),
            collections: doc.collections.len(),
            collection_items: doc.collection_items.len(),
            playback_progress: doc.playback_progress.len(),
            play_history: doc.play_history.len(),
        })
    }

    pub fn get_setting(&self, key: &str) -> Result<Option<String>, CoreError> {
        validate_setting_key(key)?;
        let conn = self.lock();
        conn.query_row(
            "SELECT value FROM app_settings WHERE key = ?1",
            params![key],
            |r| r.get(0),
        )
        .optional()
        .map_err(CoreError::from)
    }

    pub fn set_setting(&self, key: &str, value: &str, now_ms: i64) -> Result<(), CoreError> {
        validate_setting_key(key)?;
        if value.len() > MAX_SETTING_VALUE_BYTES {
            return Err(CoreError::InvalidInput(format!(
                "setting value exceeds {MAX_SETTING_VALUE_BYTES} bytes"
            )));
        }
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        upsert_setting_tx(&tx, key, value, now_ms)?;
        tx.commit()?;
        Ok(())
    }

    pub fn delete_setting(&self, key: &str) -> Result<bool, CoreError> {
        validate_setting_key(key)?;
        let conn = self.lock();
        let deleted = conn.execute("DELETE FROM app_settings WHERE key = ?1", params![key])?;
        Ok(deleted > 0)
    }

    pub fn get_app_settings(&self) -> Result<AppSettings, CoreError> {
        let conn = self.lock();
        let mut stmt = conn.prepare("SELECT key, value FROM app_settings WHERE key IN (?1, ?2)")?;
        let mut settings = AppSettings::default();
        let mut rows = stmt.query(params![APP_SETTING_THEME_KEY, APP_SETTING_LANGUAGE_KEY])?;
        while let Some(row) = rows.next()? {
            let key: String = row.get(0)?;
            let value: String = row.get(1)?;
            match key.as_str() {
                APP_SETTING_THEME_KEY => {
                    if let Some(theme) = AppTheme::from_db_str(&value) {
                        settings.theme = theme;
                    }
                }
                APP_SETTING_LANGUAGE_KEY => {
                    if let Some(language) = AppLanguage::from_db_str(&value) {
                        settings.language = language;
                    }
                }
                _ => {}
            }
        }
        Ok(settings)
    }

    pub fn set_app_settings(
        &self,
        settings: &AppSettings,
        now_ms: i64,
    ) -> Result<AppSettings, CoreError> {
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        upsert_setting_tx(&tx, APP_SETTING_THEME_KEY, settings.theme.as_str(), now_ms)?;
        upsert_setting_tx(
            &tx,
            APP_SETTING_LANGUAGE_KEY,
            settings.language.as_str(),
            now_ms,
        )?;
        tx.commit()?;
        Ok(*settings)
    }

    // -------------------------------------------------------------------------
    // Persistent plugin registry, update consent & catalog consent (M3.2)
    // -------------------------------------------------------------------------

    /// Atomically upserts an installed plugin record and clears any matching pending update.
    /// Returns the previously recorded `sha256` if an older version was replaced so the caller
    /// can garbage-collect unreferenced `.wasm` files.
    pub fn commit_plugin_install(
        &self,
        record: &InstalledPluginRecord,
    ) -> Result<Option<String>, CoreError> {
        validate_plugin_id(&record.plugin_id)?;
        let universes_json = serde_json::to_string(&record.universes)
            .map_err(|e| CoreError::Storage(e.to_string()))?;
        let capabilities_json = serde_json::to_string(&record.capabilities)
            .map_err(|e| CoreError::Storage(e.to_string()))?;
        let allowlist_json = serde_json::to_string(&record.allowlist)
            .map_err(|e| CoreError::Storage(e.to_string()))?;
        let revision = i64::try_from(record.index_revision)
            .map_err(|_| CoreError::InvalidInput("index revision exceeds i64".into()))?;

        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let previous_sha256: Option<String> = tx
            .query_row(
                "SELECT sha256 FROM installed_plugins WHERE plugin_id = ?1",
                params![record.plugin_id],
                |row| row.get(0),
            )
            .optional()?;
        tx.execute(
            "INSERT INTO installed_plugins (
                 plugin_id, repository, channel, version, sha256, name, contract_version,
                 universes_json, capabilities_json, allowlist_json, index_revision,
                 installed_at_ms, enabled, signed_index_json, signed_keys_json
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15)
             ON CONFLICT(plugin_id) DO UPDATE SET
                 repository = excluded.repository,
                 channel = excluded.channel,
                 version = excluded.version,
                 sha256 = excluded.sha256,
                 name = excluded.name,
                 contract_version = excluded.contract_version,
                 universes_json = excluded.universes_json,
                 capabilities_json = excluded.capabilities_json,
                 allowlist_json = excluded.allowlist_json,
                 index_revision = excluded.index_revision,
                 installed_at_ms = excluded.installed_at_ms,
                 enabled = excluded.enabled,
                 signed_index_json = excluded.signed_index_json,
                 signed_keys_json = excluded.signed_keys_json",
            params![
                record.plugin_id,
                record.repository,
                record.channel,
                record.version,
                record.sha256,
                record.name,
                record.contract_version,
                universes_json,
                capabilities_json,
                allowlist_json,
                revision,
                record.installed_at_ms,
                i64::from(record.enabled),
                record.signed_index_json,
                record.signed_keys_json,
            ],
        )?;
        tx.execute(
            "DELETE FROM pending_updates WHERE plugin_id = ?1",
            params![record.plugin_id],
        )?;
        tx.commit()?;
        Ok(previous_sha256.filter(|prev| prev != &record.sha256))
    }

    pub fn list_installed_plugins(&self) -> Result<Vec<InstalledPluginRecord>, CoreError> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT plugin_id, repository, channel, version, sha256, name, contract_version,
                    universes_json, capabilities_json, allowlist_json, index_revision,
                    installed_at_ms, enabled, signed_index_json, signed_keys_json
             FROM installed_plugins
             ORDER BY plugin_id ASC",
        )?;
        let mut rows = stmt.query([])?;
        let mut out = Vec::new();
        while let Some(row) = rows.next()? {
            out.push(row_to_installed_plugin(row)?);
        }
        Ok(out)
    }

    pub fn get_installed_plugin(
        &self,
        plugin_id: &str,
    ) -> Result<Option<InstalledPluginRecord>, CoreError> {
        validate_plugin_id(plugin_id)?;
        let conn = self.lock();
        conn.query_row(
            "SELECT plugin_id, repository, channel, version, sha256, name, contract_version,
                    universes_json, capabilities_json, allowlist_json, index_revision,
                    installed_at_ms, enabled, signed_index_json, signed_keys_json
             FROM installed_plugins
             WHERE plugin_id = ?1",
            params![plugin_id],
            row_to_installed_plugin,
        )
        .optional()
        .map_err(CoreError::from)
    }

    pub fn set_installed_plugin_enabled(
        &self,
        plugin_id: &str,
        enabled: bool,
    ) -> Result<bool, CoreError> {
        validate_plugin_id(plugin_id)?;
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let updated = tx.execute(
            "UPDATE installed_plugins SET enabled = ?2 WHERE plugin_id = ?1",
            params![plugin_id, i64::from(enabled)],
        )?;
        tx.commit()?;
        Ok(updated > 0)
    }

    /// Atomically removes an installed plugin and any pending update row, returning the
    /// deleted record so the caller can remove unreferenced `.wasm` files.
    pub fn delete_installed_plugin(
        &self,
        plugin_id: &str,
    ) -> Result<Option<InstalledPluginRecord>, CoreError> {
        validate_plugin_id(plugin_id)?;
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let existing = tx
            .query_row(
                "SELECT plugin_id, repository, channel, version, sha256, name, contract_version,
                        universes_json, capabilities_json, allowlist_json, index_revision,
                        installed_at_ms, enabled, signed_index_json, signed_keys_json
                 FROM installed_plugins
                 WHERE plugin_id = ?1",
                params![plugin_id],
                row_to_installed_plugin,
            )
            .optional()?;
        tx.execute(
            "DELETE FROM installed_plugins WHERE plugin_id = ?1",
            params![plugin_id],
        )?;
        tx.execute(
            "DELETE FROM pending_updates WHERE plugin_id = ?1",
            params![plugin_id],
        )?;
        tx.commit()?;
        Ok(existing)
    }

    pub fn is_plugin_wasm_referenced(&self, sha256: &str) -> Result<bool, CoreError> {
        let conn = self.lock();
        let exists: bool = conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM installed_plugins WHERE sha256 = ?1)",
            params![sha256],
            |row| row.get(0),
        )?;
        Ok(exists)
    }

    pub fn upsert_pending_plugin_update(
        &self,
        update: &PendingPluginUpdate,
    ) -> Result<(), CoreError> {
        validate_plugin_id(&update.plugin_id)?;
        let revision = i64::try_from(update.index_revision)
            .map_err(|_| CoreError::InvalidInput("index revision exceeds i64".into()))?;
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute(
            "INSERT INTO pending_updates (
                 plugin_id, available_version, available_sha256, index_revision, detected_at_ms
             ) VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(plugin_id) DO UPDATE SET
                 available_version = excluded.available_version,
                 available_sha256 = excluded.available_sha256,
                 index_revision = excluded.index_revision,
                 detected_at_ms = excluded.detected_at_ms",
            params![
                update.plugin_id,
                update.available_version,
                update.available_sha256,
                revision,
                update.detected_at_ms,
            ],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn list_pending_plugin_updates(&self) -> Result<Vec<PendingPluginUpdate>, CoreError> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT plugin_id, available_version, available_sha256, index_revision, detected_at_ms
             FROM pending_updates
             ORDER BY plugin_id ASC",
        )?;
        let mut rows = stmt.query([])?;
        let mut out = Vec::new();
        while let Some(row) = rows.next()? {
            let revision: i64 = row.get(3)?;
            out.push(PendingPluginUpdate {
                plugin_id: row.get(0)?,
                available_version: row.get(1)?,
                available_sha256: row.get(2)?,
                index_revision: u64::try_from(revision).unwrap_or(0),
                detected_at_ms: row.get(4)?,
            });
        }
        Ok(out)
    }

    pub fn delete_pending_plugin_update(&self, plugin_id: &str) -> Result<bool, CoreError> {
        validate_plugin_id(plugin_id)?;
        let conn = self.lock();
        let deleted = conn.execute(
            "DELETE FROM pending_updates WHERE plugin_id = ?1",
            params![plugin_id],
        )?;
        Ok(deleted > 0)
    }

    pub fn clear_pending_plugin_updates(&self) -> Result<(), CoreError> {
        let conn = self.lock();
        conn.execute("DELETE FROM pending_updates", [])?;
        Ok(())
    }

    pub fn get_plugin_consent(&self, key: &str) -> Result<Option<String>, CoreError> {
        validate_setting_key(key)?;
        let conn = self.lock();
        conn.query_row(
            "SELECT value FROM plugin_consent WHERE key = ?1",
            params![key],
            |row| row.get(0),
        )
        .optional()
        .map_err(CoreError::from)
    }

    pub fn set_plugin_consent(&self, key: &str, value: &str, now_ms: i64) -> Result<(), CoreError> {
        validate_setting_key(key)?;
        if value.len() > MAX_SETTING_VALUE_BYTES {
            return Err(CoreError::InvalidInput(format!(
                "consent value exceeds {MAX_SETTING_VALUE_BYTES} bytes"
            )));
        }
        let mut conn = self.lock();
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute(
            "INSERT INTO plugin_consent (key, value, updated_at_ms) VALUES (?1, ?2, ?3)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at_ms = excluded.updated_at_ms",
            params![key, value, now_ms],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn delete_plugin_consent(&self, key: &str) -> Result<bool, CoreError> {
        validate_setting_key(key)?;
        let conn = self.lock();
        let deleted = conn.execute("DELETE FROM plugin_consent WHERE key = ?1", params![key])?;
        Ok(deleted > 0)
    }
}

fn validate_plugin_id(plugin_id: &str) -> Result<(), CoreError> {
    if plugin_id.is_empty() || plugin_id.len() > 128 || plugin_id.trim() != plugin_id {
        return Err(CoreError::InvalidInput(
            "plugin_id must be non-empty, trimmed, and at most 128 bytes".into(),
        ));
    }
    Ok(())
}

fn row_to_installed_plugin(row: &rusqlite::Row<'_>) -> rusqlite::Result<InstalledPluginRecord> {
    let universes_json: String = row.get(7)?;
    let capabilities_json: String = row.get(8)?;
    let allowlist_json: String = row.get(9)?;
    let revision: i64 = row.get(10)?;
    let enabled: i64 = row.get(12)?;
    let universes: Vec<String> = serde_json::from_str(&universes_json).unwrap_or_default();
    let capabilities: Vec<String> = serde_json::from_str(&capabilities_json).unwrap_or_default();
    let allowlist: Vec<String> = serde_json::from_str(&allowlist_json).unwrap_or_default();
    Ok(InstalledPluginRecord {
        plugin_id: row.get(0)?,
        repository: row.get(1)?,
        channel: row.get(2)?,
        version: row.get(3)?,
        sha256: row.get(4)?,
        name: row.get(5)?,
        contract_version: row.get(6)?,
        universes,
        capabilities,
        allowlist,
        index_revision: u64::try_from(revision).unwrap_or(0),
        installed_at_ms: row.get(11)?,
        enabled: enabled != 0,
        signed_index_json: row.get(13)?,
        signed_keys_json: row.get(14)?,
    })
}

fn validate_setting_key(key: &str) -> Result<(), CoreError> {
    if key.is_empty() || key.len() > MAX_SETTING_KEY_BYTES || key.trim() != key {
        return Err(CoreError::InvalidInput(
            "setting key must be non-empty, trimmed, and at most 128 bytes".into(),
        ));
    }
    Ok(())
}

fn upsert_setting_tx(
    tx: &rusqlite::Transaction<'_>,
    key: &str,
    value: &str,
    now_ms: i64,
) -> Result<(), CoreError> {
    tx.execute(
        "INSERT INTO app_settings (key, value, updated_at_ms) VALUES (?1, ?2, ?3)
         ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at_ms = excluded.updated_at_ms",
        params![key, value, now_ms],
    )?;
    Ok(())
}

fn import_collections(
    tx: &rusqlite::Transaction<'_>,
    doc: &BackupDocument,
) -> Result<(), CoreError> {
    // A declared collection with no rows is an empty snapshot.
    let mut snapshots = HashMap::new();
    for col in &doc.collections {
        if snapshots.insert(&col.id, BTreeMap::new()).is_some() {
            return Err(CoreError::BackupFormat("duplicate collection ID".into()));
        }
    }
    for item in &doc.collection_items {
        let snapshot = snapshots.get_mut(&item.collection_id).ok_or_else(|| {
            CoreError::BackupFormat("collection item has no declared collection".into())
        })?;
        // Appending uses MAX(position) + 1.
        if !(0..i64::MAX).contains(&item.position) {
            return Err(CoreError::BackupFormat(
                "invalid collection position".into(),
            ));
        }
        if snapshot.insert(item.position, item).is_some() {
            return Err(CoreError::BackupFormat(
                "duplicate collection position".into(),
            ));
        }
    }

    let mut members = tx.prepare(
        "SELECT position, media_id FROM collection_items WHERE collection_id = ?1 ORDER BY position",
    )?;
    for col in &doc.collections {
        let snapshot = &snapshots[&col.id];
        let local_updated = tx
            .query_row(
                "SELECT updated_at_ms FROM collections WHERE id = ?1",
                [&col.id],
                |row| row.get::<_, i64>(0),
            )
            .optional()?;
        if let Some(updated_at_ms) = local_updated {
            let conflict = || {
                CoreError::BackupFormat(format!(
                    "collection {} has different local membership",
                    col.id
                ))
            };
            let mut rows = members.query([&col.id])?;
            for item in snapshot.values() {
                let row = rows.next()?.ok_or_else(conflict)?;
                if row.get::<_, i64>(0)? != item.position
                    || row.get::<_, String>(1)? != item.media_id.as_str()
                {
                    return Err(conflict());
                }
            }
            if rows.next()?.is_some() {
                return Err(conflict());
            }
            if updated_at_ms > col.updated_at_ms {
                continue;
            }
        }
        upsert_collection_conn(tx, col)?;
        if local_updated.is_none() {
            for item in snapshot.values() {
                tx.execute(
                    "INSERT INTO collection_items (collection_id, media_id, position, added_at_ms)
                     VALUES (?1, ?2, ?3, ?4)",
                    params![
                        col.id,
                        item.media_id.as_str(),
                        item.position,
                        item.added_at_ms
                    ],
                )?;
            }
        }
    }
    Ok(())
}

fn merge_extra_json(existing: Option<&str>, incoming: &str) -> String {
    if let (Some(prev), Ok(serde_json::Value::Object(inc_map))) = (
        existing.and_then(|raw| serde_json::from_str::<serde_json::Value>(raw).ok()),
        serde_json::from_str::<serde_json::Value>(incoming),
    ) && let serde_json::Value::Object(mut base_map) = prev
    {
        if inc_map.contains_key("previewUrl") {
            base_map.remove("preview_url");
        } else if inc_map.contains_key("preview_url") {
            base_map.remove("previewUrl");
        }
        for (k, v) in inc_map {
            base_map.insert(k, v);
        }
        return serde_json::Value::Object(base_map).to_string();
    }
    incoming.to_string()
}

fn set_liked_conn(
    conn: &Connection,
    media_id: &MediaId,
    liked: bool,
    now_ms: i64,
) -> Result<bool, CoreError> {
    let liked_at = if liked { Some(now_ms) } else { None };
    let updated = conn.execute(
        "UPDATE media_items SET liked = ?1, liked_at_ms = ?2, updated_at_ms = ?3 WHERE id = ?4",
        params![i64::from(liked), liked_at, now_ms, media_id.as_str()],
    )?;
    Ok(updated > 0)
}

fn list_liked_conn(
    conn: &Connection,
    universe: Universe,
    limit: usize,
    offset: u32,
) -> Result<Vec<MediaItem>, CoreError> {
    let mut stmt = conn.prepare(
        "SELECT id, universe, kind, title, subtitle, artists_json, album, album_id,
                    track_number, disc_number, duration_ms, isrc, artwork_url, artwork_plugin_id,
                    explicit, liked, liked_at_ms, created_at_ms, updated_at_ms
             FROM media_items
             WHERE universe = ?1 AND liked = 1
             ORDER BY liked_at_ms DESC, updated_at_ms DESC, id ASC
             LIMIT ?2 OFFSET ?3",
    )?;
    let rows = stmt.query_map(
        params![
            universe.as_str(),
            i64::try_from(limit).unwrap_or(i64::MAX),
            i64::from(offset)
        ],
        row_to_media_item,
    )?;
    rows.collect::<Result<Vec<_>, _>>().map_err(CoreError::from)
}

fn upsert_media_item_conn(conn: &Connection, item: &MediaItem) -> Result<(), CoreError> {
    if item.universe != item.kind.universe() {
        return Err(CoreError::InvalidInput(
            "media kind does not belong to this universe".into(),
        ));
    }
    let artists_json = serde_json::to_string(&item.artists)
        .map_err(|e| CoreError::Storage(format!("serialize artists failed: {e}")))?;
    let artist_text = item.artists.join(" ");
    let mut bucket_buf = [0u8; 4];
    let title_bucket: &str = if item.universe == Universe::Music && item.kind == MediaKind::Artist {
        artist_index_bucket(&item.title).encode_utf8(&mut bucket_buf)
    } else {
        "#"
    };
    let changed = conn.execute(
        "INSERT INTO media_items (
            id, universe, kind, title, subtitle, artists_json, artist_text, album, album_id,
            track_number, disc_number, duration_ms, isrc, artwork_url, artwork_plugin_id,
            explicit, liked, liked_at_ms, created_at_ms, updated_at_ms, title_bucket
         ) VALUES (
            ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21
         )
         ON CONFLICT(id) DO UPDATE SET
            title = excluded.title,
            title_bucket = excluded.title_bucket,
            subtitle = COALESCE(excluded.subtitle, media_items.subtitle),
            artists_json = excluded.artists_json,
            artist_text = excluded.artist_text,
            album = COALESCE(excluded.album, media_items.album),
            album_id = COALESCE(excluded.album_id, media_items.album_id),
            track_number = COALESCE(excluded.track_number, media_items.track_number),
            disc_number = COALESCE(excluded.disc_number, media_items.disc_number),
            duration_ms = COALESCE(excluded.duration_ms, media_items.duration_ms),
            isrc = COALESCE(excluded.isrc, media_items.isrc),
            artwork_url = COALESCE(excluded.artwork_url, media_items.artwork_url),
            artwork_plugin_id = COALESCE(excluded.artwork_plugin_id, media_items.artwork_plugin_id),
            explicit = excluded.explicit,
            liked = CASE WHEN excluded.liked = 1 THEN 1 ELSE media_items.liked END,
            liked_at_ms = COALESCE(excluded.liked_at_ms, media_items.liked_at_ms),
            updated_at_ms = excluded.updated_at_ms
         WHERE media_items.universe = excluded.universe AND media_items.kind = excluded.kind",
        params![
            item.id.as_str(),
            item.universe.as_str(),
            item.kind.as_str(),
            item.title,
            item.subtitle,
            artists_json,
            artist_text,
            item.album,
            item.album_id,
            item.track_number.map(i64::from),
            item.disc_number.map(i64::from),
            item.duration_ms.map(|v| v as i64),
            item.isrc,
            item.artwork_url,
            item.artwork_plugin_id,
            i64::from(item.explicit),
            i64::from(item.liked),
            item.liked_at_ms,
            item.created_at_ms,
            item.updated_at_ms,
            title_bucket,
        ],
    )?;
    if changed == 0 {
        return Err(CoreError::InvalidInput(
            "media ID already belongs to a different kind".into(),
        ));
    }
    Ok(())
}

fn get_media_item_conn(conn: &Connection, id: &MediaId) -> Result<Option<MediaItem>, CoreError> {
    conn.prepare_cached(
        "SELECT id, universe, kind, title, subtitle, artists_json, album, album_id,
                track_number, disc_number, duration_ms, isrc, artwork_url, artwork_plugin_id,
                explicit, liked, liked_at_ms, created_at_ms, updated_at_ms
         FROM media_items WHERE id = ?1",
    )?
    .query_row(params![id.as_str()], row_to_media_item)
    .optional()
    .map_err(CoreError::from)
}

fn music_destination_conn(conn: &Connection, id: &MediaId) -> Result<Option<MediaItem>, CoreError> {
    conn.prepare_cached(
        "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                m.created_at_ms, m.updated_at_ms
         FROM media_items m
         WHERE m.id = ?1
           AND m.universe = 'music'
           AND m.kind IN ('album', 'artist')
           AND EXISTS (
               SELECT 1 FROM provider_refs r
               WHERE r.media_id = m.id AND r.plugin_id = 'local' AND r.role = 'catalog'
           )",
    )?
    .query_row(params![id.as_str()], row_to_media_item)
    .optional()
    .map_err(CoreError::from)
}

struct ImportCredit<'a> {
    album_artist: Option<&'a str>,
}

fn normalize_audio_import<'a>(
    album_artist: Option<&'a str>,
    mut item: MediaItem,
) -> Result<(MediaItem, ImportCredit<'a>), CoreError> {
    if item.universe != Universe::Music || item.kind != MediaKind::Track || item.album_id.is_some()
    {
        return Err(CoreError::InvalidInput(
            "expected an unlinked audio track".into(),
        ));
    }
    item.artists = item
        .artists
        .iter()
        .map(|name| name.trim())
        .filter(|name| !name.is_empty())
        .map(str::to_owned)
        .collect();
    item.album = item
        .album
        .as_deref()
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .map(str::to_owned);
    Ok((
        item,
        ImportCredit {
            album_artist: album_artist.map(str::trim).filter(|name| !name.is_empty()),
        },
    ))
}

fn ingest_file_tx(
    tx: &rusqlite::Transaction<'_>,
    canonical_path: &str,
    mut item: MediaItem,
    credit: Option<ImportCredit<'_>>,
) -> Result<MediaItem, CoreError> {
    if let Some(prev) = find_by_provider_ref_conn(tx, "local", RefRole::LocalFile, canonical_path)?
    {
        item.id = prev.id;
        item.created_at_ms = prev.created_at_ms;
        item.liked = item.liked || prev.liked;
        item.liked_at_ms = item.liked_at_ms.or(prev.liked_at_ms);
        if credit.is_some() {
            if item.artists.is_empty() {
                item.artists = prev.artists;
            }
            // A digest identifies immutable bytes. Never downgrade an existing
            // album credit to a guest performer on a sparse second inspection.
            item.album = item.album.or(prev.album.clone());
            if let Some(id) = prev.album_id {
                let linked: bool = tx.query_row(
                    "SELECT EXISTS(SELECT 1 FROM media_items m
                     JOIN provider_refs r ON r.media_id = m.id
                     WHERE m.id = ?1 AND m.kind = 'album' AND m.universe = 'music'
                     AND r.plugin_id = 'local' AND r.role = 'catalog')",
                    [&id],
                    |row| row.get(0),
                )?;
                if linked {
                    item.album = prev.album;
                    item.album_id = Some(id);
                } else {
                    // The normal upsert preserves absent tags via COALESCE.
                    tx.execute(
                        "UPDATE media_items SET album_id = NULL WHERE id = ?1",
                        [item.id.as_str()],
                    )?;
                }
            }
        }
    }

    if let Some(credit) = credit {
        for name in &item.artists {
            local_credit(tx, MediaKind::Artist, name, None, item.updated_at_ms)?;
        }
        if item.album_id.is_none()
            && let Some(album) = &item.album
            && let Some(name) = credit
                .album_artist
                .or_else(|| item.artists.first().map(String::as_str))
        {
            if !item.artists.iter().any(|a| a == name) {
                local_credit(tx, MediaKind::Artist, name, None, item.updated_at_ms)?;
            }
            item.album_id =
                Some(local_credit(tx, MediaKind::Album, album, Some(name), item.updated_at_ms)?.0);
        }
    }

    upsert_media_item_conn(tx, &item)?;

    // First-writer-wins album cover backfill: a track import carrying embedded artwork
    // seeds its linked album's cover only when the album has none yet (`M3.3`).
    if item.kind == MediaKind::Track
        && let (Some(artwork_url), Some(album_id)) = (&item.artwork_url, &item.album_id)
    {
        tx.execute(
            "UPDATE media_items SET artwork_url = ?1, updated_at_ms = ?2
             WHERE id = ?3 AND kind = 'album' AND artwork_url IS NULL",
            params![artwork_url, item.updated_at_ms, album_id],
        )?;
    }

    let now_ms = item.updated_at_ms;
    attach_provider_ref_conn(
        tx,
        &ProviderRef {
            media_id: item.id.clone(),
            plugin_id: "local".into(),
            role: RefRole::LocalFile,
            provider_item_id: canonical_path.to_string(),
            pinned_by_user: true,
            extra_json: None,
            updated_at_ms: now_ms,
        },
        false,
    )?;

    Ok(get_media_item_conn(tx, &item.id)?.unwrap_or(item))
}

fn require_active_folder_scan(
    tx: &rusqlite::Transaction<'_>,
    id: &str,
    scan: &str,
) -> Result<(), CoreError> {
    let active_scan: Option<Option<String>> = tx
        .prepare_cached("SELECT active_scan FROM local_folders WHERE id = ?1")?
        .query_row(params![id], |row| row.get(0))
        .optional()?;
    match active_scan {
        None => Err(CoreError::NotFound(format!("local folder not found: {id}"))),
        Some(Some(current)) if current == scan => Ok(()),
        Some(_) => Err(CoreError::Egress(EgressError::Cancelled)),
    }
}

fn local_folder_conn(conn: &Connection, id: &str) -> Result<Option<LocalFolder>, CoreError> {
    conn.prepare_cached(
        "SELECT f.id,
                f.title,
                f.uri,
                (SELECT COUNT(DISTINCT d.media_id)
                 FROM local_folder_documents d
                 INNER JOIN media_items m ON m.id = d.media_id
                 WHERE d.folder_id = f.id
                   AND m.universe = 'music'
                   AND m.kind = 'track'
                   AND EXISTS (
                       SELECT 1 FROM provider_refs r INDEXED BY idx_provider_refs_local_pinned
                       WHERE r.media_id = m.id
                         AND r.plugin_id = 'local'
                         AND r.role = 'local_file'
                         AND r.pinned_by_user = 1
                   )),
                f.revoked,
                f.failed
         FROM local_folders f
         WHERE f.id = ?1",
    )?
    .query_row(params![id], row_to_local_folder)
    .optional()
    .map_err(CoreError::from)
}

fn row_to_local_folder(r: &rusqlite::Row<'_>) -> rusqlite::Result<LocalFolder> {
    let count_raw: i64 = r.get(3)?;
    let count = u64::try_from(count_raw)
        .map_err(|_| rusqlite::Error::IntegralValueOutOfRange(3, count_raw))?;
    Ok(LocalFolder {
        id: r.get(0)?,
        title: r.get(1)?,
        uri: r.get(2)?,
        count,
        revoked: r.get::<_, i64>(4)? != 0,
        failed: r.get::<_, i64>(5)? != 0,
    })
}

// Structured keys keep delimiters in tags unambiguous. Local catalog references
// are distinct from both playback paths and unscoped remote album identifiers.
fn local_credit(
    conn: &Connection,
    kind: MediaKind,
    title: &str,
    artist: Option<&str>,
    now: i64,
) -> Result<MediaId, CoreError> {
    let key = serde_json::to_string(&(kind.as_str(), title, artist))
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if let Some(existing) = find_by_provider_ref_conn(conn, "local", RefRole::Catalog, &key)? {
        if existing.kind != kind || existing.universe != Universe::Music {
            return Err(CoreError::InvalidInput(
                "conflicting local music identity".into(),
            ));
        }
        return Ok(existing.id);
    }
    let item = MediaItem {
        id: MediaId::new(),
        universe: Universe::Music,
        kind,
        title: title.to_owned(),
        subtitle: None,
        artists: artist.into_iter().map(str::to_owned).collect(),
        album: None,
        album_id: None,
        track_number: None,
        disc_number: None,
        duration_ms: None,
        isrc: None,
        artwork_url: None,
        artwork_plugin_id: None,
        explicit: false,
        liked: false,
        liked_at_ms: None,
        created_at_ms: now,
        updated_at_ms: now,
    };
    upsert_media_item_conn(conn, &item)?;
    attach_provider_ref_conn(
        conn,
        &ProviderRef {
            media_id: item.id.clone(),
            plugin_id: "local".into(),
            role: RefRole::Catalog,
            provider_item_id: key,
            pinned_by_user: false,
            extra_json: None,
            updated_at_ms: now,
        },
        false,
    )?;
    Ok(item.id)
}

fn find_by_provider_ref_conn(
    conn: &Connection,
    plugin_id: &str,
    role: RefRole,
    provider_item_id: &str,
) -> Result<Option<MediaItem>, CoreError> {
    conn.query_row(
        "SELECT m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album,
                m.album_id, m.track_number, m.disc_number, m.duration_ms, m.isrc,
                m.artwork_url, m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms,
                m.created_at_ms, m.updated_at_ms
         FROM media_items m
         INNER JOIN provider_refs r ON r.media_id = m.id
         WHERE r.plugin_id = ?1 AND r.role = ?2 AND r.provider_item_id = ?3",
        params![plugin_id, role.as_str(), provider_item_id],
        row_to_media_item,
    )
    .optional()
    .map_err(CoreError::from)
}

fn attach_provider_ref_conn(
    conn: &Connection,
    pref: &ProviderRef,
    allow_rebind: bool,
) -> Result<(), CoreError> {
    let sql = if allow_rebind {
        "INSERT INTO provider_refs (
            media_id, plugin_id, role, provider_item_id, pinned_by_user, extra_json, updated_at_ms
         ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
         ON CONFLICT(plugin_id, role, provider_item_id) DO UPDATE SET
            media_id = excluded.media_id,
            pinned_by_user = MAX(provider_refs.pinned_by_user, excluded.pinned_by_user),
            extra_json = COALESCE(excluded.extra_json, provider_refs.extra_json),
            updated_at_ms = excluded.updated_at_ms"
    } else {
        "INSERT INTO provider_refs (
            media_id, plugin_id, role, provider_item_id, pinned_by_user, extra_json, updated_at_ms
         ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
         ON CONFLICT(plugin_id, role, provider_item_id) DO UPDATE SET
            pinned_by_user = MAX(provider_refs.pinned_by_user, excluded.pinned_by_user),
            extra_json = COALESCE(excluded.extra_json, provider_refs.extra_json),
            updated_at_ms = excluded.updated_at_ms
         WHERE provider_refs.media_id = excluded.media_id"
    };
    conn.execute(
        sql,
        params![
            pref.media_id.as_str(),
            pref.plugin_id,
            pref.role.as_str(),
            pref.provider_item_id,
            i64::from(pref.pinned_by_user),
            pref.extra_json,
            pref.updated_at_ms,
        ],
    )?;
    Ok(())
}

fn upsert_collection_conn(conn: &Connection, col: &Collection) -> Result<(), CoreError> {
    conn.execute(
        "INSERT INTO collections (
            id, universe, kind, title, description, artwork_url, created_at_ms, updated_at_ms
         ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
         ON CONFLICT(id) DO UPDATE SET
            universe = excluded.universe,
            kind = excluded.kind,
            title = excluded.title,
            description = excluded.description,
            artwork_url = excluded.artwork_url,
            updated_at_ms = excluded.updated_at_ms",
        params![
            col.id,
            col.universe.as_str(),
            col.kind.as_str(),
            col.title,
            col.description,
            col.artwork_url,
            col.created_at_ms,
            col.updated_at_ms,
        ],
    )?;
    Ok(())
}

fn upsert_progress_conn(conn: &Connection, progress: &PlaybackProgress) -> Result<(), CoreError> {
    conn.execute(
        "INSERT INTO playback_progress (media_id, position_ms, duration_ms, completed, updated_at_ms)
         VALUES (?1, ?2, ?3, ?4, ?5)
         ON CONFLICT(media_id) DO UPDATE SET
            position_ms = excluded.position_ms,
            duration_ms = COALESCE(excluded.duration_ms, playback_progress.duration_ms),
            completed = excluded.completed,
            updated_at_ms = excluded.updated_at_ms
         WHERE excluded.updated_at_ms >= playback_progress.updated_at_ms",
        params![
            progress.media_id.as_str(),
            progress.position_ms as i64,
            progress.duration_ms.map(|v| v as i64),
            i64::from(progress.completed),
            progress.updated_at_ms,
        ],
    )?;
    Ok(())
}

fn insert_history_conn(
    conn: &Connection,
    media_id: &MediaId,
    started_at_ms: i64,
    played_ms: u64,
    completed: bool,
) -> Result<i64, CoreError> {
    conn.execute(
        "INSERT INTO play_history (media_id, started_at_ms, played_ms, completed)
         VALUES (?1, ?2, ?3, ?4)",
        params![
            media_id.as_str(),
            started_at_ms,
            played_ms as i64,
            i64::from(completed)
        ],
    )?;
    Ok(conn.last_insert_rowid())
}

fn sanitize_fts_query(raw: &str) -> Option<String> {
    let tokens: Vec<String> = raw
        .split(|c: char| !c.is_alphanumeric())
        .filter(|tok| !tok.is_empty())
        .map(|tok| format!("\"{tok}\"*"))
        .collect();
    if tokens.is_empty() {
        None
    } else {
        Some(tokens.join(" "))
    }
}

fn history_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<ListeningEntry> {
    Ok(ListeningEntry {
        track: row_to_media_item(row)?,
        occurrence: Some(row.get(19)?),
        started_at_ms: Some(row.get(20)?),
        plays: 1,
        delta: None,
    })
}

fn row_to_media_item(r: &rusqlite::Row<'_>) -> rusqlite::Result<MediaItem> {
    row_to_media_item_at(r, 0)
}

fn row_to_media_item_at(r: &rusqlite::Row<'_>, offset: usize) -> rusqlite::Result<MediaItem> {
    let universe_raw: String = r.get(offset + 1)?;
    let kind_raw: String = r.get(offset + 2)?;
    let invalid_text = |index, reason: &'static str| {
        rusqlite::Error::FromSqlConversionFailure(index, rusqlite::types::Type::Text, reason.into())
    };
    let universe = Universe::parse(&universe_raw)
        .ok_or_else(|| invalid_text(offset + 1, "unknown media universe"))?;
    let kind = MediaKind::parse(&kind_raw)
        .ok_or_else(|| invalid_text(offset + 2, "unknown media kind"))?;
    if kind.universe() != universe {
        return Err(invalid_text(
            offset + 2,
            "media kind does not belong to this universe",
        ));
    }
    let artists_json: String = r.get(offset + 5)?;
    let artists: Vec<String> = serde_json::from_str(&artists_json).unwrap_or_default();
    Ok(MediaItem {
        id: MediaId(r.get(offset)?),
        universe,
        kind,
        title: r.get(offset + 3)?,
        subtitle: r.get(offset + 4)?,
        artists,
        album: r.get(offset + 6)?,
        album_id: r.get(offset + 7)?,
        track_number: r
            .get::<_, Option<i64>>(offset + 8)?
            .map(|v| v.max(0) as u32),
        disc_number: r
            .get::<_, Option<i64>>(offset + 9)?
            .map(|v| v.max(0) as u32),
        duration_ms: r
            .get::<_, Option<i64>>(offset + 10)?
            .map(|v| v.max(0) as u64),
        isrc: r.get(offset + 11)?,
        artwork_url: r.get(offset + 12)?,
        artwork_plugin_id: r.get(offset + 13)?,
        explicit: r.get::<_, i64>(offset + 14)? != 0,
        liked: r.get::<_, i64>(offset + 15)? != 0,
        liked_at_ms: r.get(offset + 16)?,
        created_at_ms: r.get(offset + 17)?,
        updated_at_ms: r.get(offset + 18)?,
    })
}

fn row_to_provider_ref(r: &rusqlite::Row<'_>) -> rusqlite::Result<ProviderRef> {
    let role_raw: String = r.get(2)?;
    Ok(ProviderRef {
        media_id: MediaId(r.get(0)?),
        plugin_id: r.get(1)?,
        role: RefRole::parse(&role_raw).unwrap_or(RefRole::Catalog),
        provider_item_id: r.get(3)?,
        pinned_by_user: r.get::<_, i64>(4)? != 0,
        extra_json: r.get(5)?,
        updated_at_ms: r.get(6)?,
    })
}

fn row_to_collection(r: &rusqlite::Row<'_>) -> rusqlite::Result<Collection> {
    let universe_raw: String = r.get(1)?;
    let kind_raw: String = r.get(2)?;
    Ok(Collection {
        id: r.get(0)?,
        universe: Universe::parse(&universe_raw).unwrap_or(Universe::Music),
        kind: CollectionKind::parse(&kind_raw).unwrap_or(CollectionKind::Playlist),
        title: r.get(3)?,
        description: r.get(4)?,
        artwork_url: r.get(5)?,
        created_at_ms: r.get(6)?,
        updated_at_ms: r.get(7)?,
    })
}

fn require_playlist_title(title: Option<&str>) -> Result<String, CoreError> {
    let trimmed = title.map(str::trim).unwrap_or("");
    if trimmed.is_empty() {
        return Err(CoreError::InvalidInput(
            "playlist title must not be empty".into(),
        ));
    }
    Ok(trimmed.to_owned())
}

fn require_non_empty(value: Option<String>, field: &str) -> Result<String, CoreError> {
    match value {
        Some(v) if !v.is_empty() => Ok(v),
        _ => Err(CoreError::InvalidInput(format!("{field} is required"))),
    }
}

fn require_version(version: Option<String>) -> Result<String, CoreError> {
    match version {
        Some(v) if !v.trim().is_empty() => Ok(v),
        _ => Err(CoreError::InvalidInput(
            "playlist version is required".into(),
        )),
    }
}

fn music_playlist_cas_matches(
    tx: &rusqlite::Transaction<'_>,
    id: &str,
    expected_version: &str,
) -> Result<bool, CoreError> {
    let current: Option<String> = tx
        .prepare_cached(
            "SELECT cas_version
             FROM collections
             WHERE id = ?1 AND universe = 'music' AND kind = 'playlist'",
        )?
        .query_row(params![id], |row| row.get(0))
        .optional()?;
    Ok(current.as_deref() == Some(expected_version))
}

fn row_to_music_playlist(r: &rusqlite::Row<'_>) -> rusqlite::Result<MusicPlaylist> {
    let count_raw: i64 = r.get(3)?;
    let count = u32::try_from(count_raw)
        .map_err(|_| rusqlite::Error::IntegralValueOutOfRange(3, count_raw))?;
    Ok(MusicPlaylist {
        id: r.get(0)?,
        title: r.get(1)?,
        version: r.get(2)?,
        count,
        cover_id: r.get(4)?,
    })
}

fn row_to_download(r: &rusqlite::Row<'_>) -> rusqlite::Result<DownloadRecord> {
    let status_raw: String = r.get(11)?;
    Ok(DownloadRecord {
        id: r.get(0)?,
        media_id: MediaId(r.get(1)?),
        plugin_id: r.get(2)?,
        provider_item_id: r.get(3)?,
        source_url: r.get(4)?,
        local_path: r.get(5)?,
        total_bytes: r.get::<_, Option<i64>>(6)?.map(|v| v.max(0) as u64),
        downloaded_bytes: r.get::<_, i64>(7)?.max(0) as u64,
        etag: r.get(8)?,
        last_modified: r.get(9)?,
        sha256: r.get(10)?,
        status: DownloadStatus::parse(&status_raw).unwrap_or(DownloadStatus::Failed),
        error_code: r.get(12)?,
        updated_at_ms: r.get(13)?,
    })
}

fn row_to_download_with_item(
    r: &rusqlite::Row<'_>,
) -> rusqlite::Result<(DownloadRecord, MediaItem)> {
    Ok((row_to_download(r)?, row_to_media_item_at(r, 14)?))
}

fn refs_for_media_conn(
    conn: &Connection,
    media_id: &MediaId,
) -> Result<Vec<ProviderRef>, CoreError> {
    let mut stmt = conn.prepare(
        "SELECT media_id, plugin_id, role, provider_item_id, pinned_by_user, extra_json, updated_at_ms
         FROM provider_refs
         WHERE media_id = ?1
         ORDER BY pinned_by_user DESC, updated_at_ms DESC, plugin_id ASC, provider_item_id ASC",
    )?;
    let rows = stmt.query_map(params![media_id.as_str()], row_to_provider_ref)?;
    rows.collect::<Result<Vec<_>, _>>().map_err(CoreError::from)
}

fn upsert_download_conn(conn: &Connection, record: &DownloadRecord) -> Result<(), CoreError> {
    let changed = conn.execute(
        "INSERT INTO downloads (
            id, media_id, plugin_id, provider_item_id, source_url, local_path,
            total_bytes, downloaded_bytes, etag, last_modified, sha256, status,
            error_code, updated_at_ms
         ) SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14
           WHERE NOT EXISTS (SELECT 1 FROM pending_download_removals WHERE local_path = ?6)
         ON CONFLICT(id) DO UPDATE SET
            source_url = excluded.source_url,
            local_path = excluded.local_path,
            total_bytes = excluded.total_bytes,
            downloaded_bytes = excluded.downloaded_bytes,
            etag = excluded.etag,
            last_modified = excluded.last_modified,
            sha256 = excluded.sha256,
            status = excluded.status,
            error_code = excluded.error_code,
            updated_at_ms = excluded.updated_at_ms
         WHERE downloads.media_id = excluded.media_id
           AND downloads.plugin_id = excluded.plugin_id
           AND downloads.provider_item_id = excluded.provider_item_id
           AND downloads.local_path = excluded.local_path",
        params![
            record.id,
            record.media_id.as_str(),
            record.plugin_id,
            record.provider_item_id,
            record.source_url,
            record.local_path,
            record.total_bytes.map(|v| v as i64),
            record.downloaded_bytes as i64,
            record.etag,
            record.last_modified,
            record.sha256,
            record.status.as_str(),
            record.error_code,
            record.updated_at_ms,
        ],
    )?;
    if changed == 0 {
        return Err(CoreError::InvalidInput(
            "download ID or destination conflicts with an existing download".into(),
        ));
    }
    Ok(())
}

const DOWNLOAD_WITH_ITEM_SELECT: &str = "
    SELECT d.id, d.media_id, d.plugin_id, d.provider_item_id, d.source_url, d.local_path,
           d.total_bytes, d.downloaded_bytes, d.etag, d.last_modified, d.sha256, d.status,
           d.error_code, d.updated_at_ms,
           m.id, m.universe, m.kind, m.title, m.subtitle, m.artists_json, m.album, m.album_id,
           m.track_number, m.disc_number, m.duration_ms, m.isrc, m.artwork_url,
           m.artwork_plugin_id, m.explicit, m.liked, m.liked_at_ms, m.created_at_ms, m.updated_at_ms
    FROM downloads d
    INNER JOIN media_items m ON m.id = d.media_id
";

/// Transaction-scoped SQLite handle used by [`crate::DownloadManager`] for bounded pagination,
/// CAS-guarded state transitions, and atomic alias checks without whole-library materialization.
pub(crate) struct DownloadTx<'a> {
    tx: &'a rusqlite::Transaction<'a>,
}

impl DownloadTx<'_> {
    pub(crate) fn get_download_with_item(
        &self,
        download_id: &str,
    ) -> Result<Option<(DownloadRecord, MediaItem)>, CoreError> {
        let sql = format!("{DOWNLOAD_WITH_ITEM_SELECT} WHERE d.id = ?1");
        self.tx
            .query_row(&sql, params![download_id], row_to_download_with_item)
            .optional()
            .map_err(CoreError::from)
    }

    pub(crate) fn download_exists(&self, download_id: &str) -> Result<bool, CoreError> {
        self.tx
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM downloads WHERE id = ?1)",
                params![download_id],
                |row| row.get(0),
            )
            .map_err(CoreError::from)
    }

    pub(crate) fn get_media_item(
        &self,
        media_id: &MediaId,
    ) -> Result<Option<MediaItem>, CoreError> {
        get_media_item_conn(self.tx, media_id)
    }

    pub(crate) fn refs_for_media(&self, media_id: &MediaId) -> Result<Vec<ProviderRef>, CoreError> {
        refs_for_media_conn(self.tx, media_id)
    }

    pub(crate) fn is_pending_removal(&self, local_path: &str) -> Result<bool, CoreError> {
        self.tx
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM pending_download_removals WHERE local_path = ?1)",
                params![local_path],
                |row| row.get(0),
            )
            .map_err(CoreError::from)
    }

    pub(crate) fn count_non_completed_downloads_with_item(&self) -> Result<u64, CoreError> {
        let count: i64 = self.tx.query_row(
            "SELECT COUNT(*)
             FROM downloads d
             INNER JOIN media_items m ON m.id = d.media_id
             WHERE d.status != ?1",
            params![DownloadStatus::Completed.as_str()],
            |row| row.get(0),
        )?;
        Ok(count.max(0) as u64)
    }

    pub(crate) fn page_non_completed_downloads_with_item(
        &self,
        offset: u64,
        limit: u32,
    ) -> Result<Vec<(DownloadRecord, MediaItem)>, CoreError> {
        let sql = format!(
            "{DOWNLOAD_WITH_ITEM_SELECT}
             WHERE d.status != ?1
             ORDER BY d.updated_at_ms DESC, d.id ASC
             LIMIT ?2 OFFSET ?3"
        );
        let mut stmt = self.tx.prepare(&sql)?;
        let rows = stmt.query_map(
            params![
                DownloadStatus::Completed.as_str(),
                i64::from(limit),
                i64::try_from(offset).unwrap_or(i64::MAX),
            ],
            row_to_download_with_item,
        )?;
        rows.collect::<Result<Vec<_>, _>>().map_err(CoreError::from)
    }

    pub(crate) fn batch_completed_downloads_with_item(
        &self,
        after: Option<(i64, &str)>,
        limit: u32,
    ) -> Result<Vec<(DownloadRecord, MediaItem)>, CoreError> {
        match after {
            None => {
                let sql = format!(
                    "{DOWNLOAD_WITH_ITEM_SELECT}
                     WHERE d.status = ?1
                     ORDER BY d.updated_at_ms DESC, d.id ASC
                     LIMIT ?2"
                );
                let mut stmt = self.tx.prepare(&sql)?;
                let rows = stmt.query_map(
                    params![DownloadStatus::Completed.as_str(), i64::from(limit)],
                    row_to_download_with_item,
                )?;
                rows.collect::<Result<Vec<_>, _>>().map_err(CoreError::from)
            }
            Some((updated_at_ms, id)) => {
                let sql = format!(
                    "{DOWNLOAD_WITH_ITEM_SELECT}
                     WHERE d.status = ?1
                       AND (d.updated_at_ms < ?2 OR (d.updated_at_ms = ?2 AND d.id > ?3))
                     ORDER BY d.updated_at_ms DESC, d.id ASC
                     LIMIT ?4"
                );
                let mut stmt = self.tx.prepare(&sql)?;
                let rows = stmt.query_map(
                    params![
                        DownloadStatus::Completed.as_str(),
                        updated_at_ms,
                        id,
                        i64::from(limit),
                    ],
                    row_to_download_with_item,
                )?;
                rows.collect::<Result<Vec<_>, _>>().map_err(CoreError::from)
            }
        }
    }

    /// Streams `(id, local_path)` from `downloads` row-by-row without materializing the table.
    /// Stops early when `visitor` returns `true`.
    pub(crate) fn scan_download_paths(
        &self,
        mut visitor: impl FnMut(&str, &str) -> bool,
    ) -> Result<(), CoreError> {
        let mut stmt = self.tx.prepare("SELECT id, local_path FROM downloads")?;
        let mut rows = stmt.query([])?;
        while let Some(row) = rows.next()? {
            let id: String = row.get(0)?;
            let path: String = row.get(1)?;
            if visitor(&id, &path) {
                break;
            }
        }
        Ok(())
    }

    /// Streams `provider_item_id` from `provider_refs` (`role = 'local_file'`) row-by-row.
    /// Stops early when `visitor` returns `true`.
    pub(crate) fn scan_local_file_ref_paths(
        &self,
        mut visitor: impl FnMut(&str) -> bool,
    ) -> Result<(), CoreError> {
        let mut stmt = self
            .tx
            .prepare("SELECT provider_item_id FROM provider_refs WHERE role = 'local_file'")?;
        let mut rows = stmt.query([])?;
        while let Some(row) = rows.next()? {
            let path: String = row.get(0)?;
            if visitor(&path) {
                break;
            }
        }
        Ok(())
    }

    /// Queues `local_path` into `pending_download_removals` and deletes only the single
    /// `downloads` row, preserving `media_items`, likes, playlists, progress, history, and refs.
    pub(crate) fn queue_and_delete_download(
        &self,
        download_id: &str,
        local_path: &str,
    ) -> Result<bool, CoreError> {
        self.tx.execute(
            "INSERT OR IGNORE INTO pending_download_removals (local_path) VALUES (?1)",
            params![local_path],
        )?;
        let deleted = self
            .tx
            .execute("DELETE FROM downloads WHERE id = ?1", params![download_id])?;
        Ok(deleted > 0)
    }

    pub(crate) fn upsert_download(&self, record: &DownloadRecord) -> Result<(), CoreError> {
        upsert_download_conn(self.tx, record)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn history_shuffle_reaches_older_pages_and_excludes_all_active_repeats() {
        let store = LibraryStore::open_in_memory().unwrap();
        let old = sample_track("old", "A", Universe::Music, MediaKind::Track);
        let active = sample_track("active", "B", Universe::Music, MediaKind::Track);
        for item in [&old, &active] {
            store.upsert_media_item(item).unwrap();
        }
        for time in 1..=50 {
            store
                .record_play_history(&active.id, time, 10, false)
                .unwrap();
        }
        assert!(store.shuffle_history(Some(&active.id.0)).unwrap().is_none());
        store.record_play_history(&old.id, 0, 10, false).unwrap();
        assert_eq!(
            store
                .shuffle_history(Some(&active.id.0))
                .unwrap()
                .unwrap()
                .track
                .id,
            old.id
        );
    }

    #[test]
    fn listening_pages_preserve_occurrences_and_compare_adjacent_windows() {
        let store = LibraryStore::open_in_memory().unwrap();
        for (id, kind, times) in [
            ("a", MediaKind::Track, vec![0, 10, 10, 20]),
            ("b", MediaKind::Track, vec![1, 2, 11]),
            ("c", MediaKind::Track, vec![12]),
            ("d", MediaKind::Album, vec![12, 13, 14]),
        ] {
            let mut item = sample_track(id, "artist", Universe::Music, kind);
            item.id = MediaId(id.into());
            store.upsert_media_item(&item).unwrap();
            for time in times {
                store
                    .record_play_history(&item.id, time, 100, false)
                    .unwrap();
            }
        }
        assert!(
            store
                .music_page(0, 1)
                .unwrap()
                .overview
                .unwrap()
                .has_history
        );
        let first = store.music_history(0, 4).unwrap();
        let next = store.music_history(4, 4).unwrap();
        assert_eq!(first.len() + next.len(), 8);
        assert_eq!(first[3].started_at_ms, Some(10));
        assert_eq!(next[0].started_at_ms, Some(10));
        assert!(first[3].occurrence > next[0].occurrence);
        assert!(store.music_history(0, 101).is_err());
        assert!(store.music_chart(0, 0, 20).is_err());
        let chart = store.music_chart(0, 10, 20).unwrap();
        assert_eq!(
            chart
                .iter()
                .map(|r| (r.track.id.0.as_str(), r.plays, r.delta))
                .collect::<Vec<_>>(),
            [("a", 2, Some(1)), ("c", 1, None), ("b", 1, Some(-2))]
        );
    }

    fn sample_track(title: &str, artist: &str, universe: Universe, kind: MediaKind) -> MediaItem {
        MediaItem {
            id: MediaId::new(),
            universe,
            kind,
            title: title.into(),
            subtitle: None,
            artists: vec![artist.into()],
            album: Some("Discovery".into()),
            album_id: None,
            track_number: Some(1),
            disc_number: Some(1),
            duration_ms: Some(240_000),
            isrc: Some("FR1234567890".into()),
            artwork_url: None,
            artwork_plugin_id: None,
            explicit: false,
            liked: false,
            liked_at_ms: None,
            created_at_ms: 1_000,
            updated_at_ms: 1_000,
        }
    }

    #[test]
    fn library_commit_invalidates_pages_even_when_a_legacy_row_blocks_reload() {
        let store = LibraryStore::open_in_memory().unwrap();
        let item = sample_track("Legacy", "Author", Universe::Music, MediaKind::Track);
        store.upsert_media_item(&item).unwrap();
        store.set_liked(&item.id, true, 10).unwrap();
        let hub = crate::snapshots::SnapshotHub::new();
        hub.refresh_active_library(&store);
        let mut updates = hub.subscribe_library();
        store
            .lock()
            .execute("UPDATE media_items SET kind = 'book'", [])
            .unwrap();
        assert!(store.list_liked(Universe::Music, 100).is_err());
        hub.refresh_active_library(&store);
        assert!(updates.has_changed().unwrap());
        let current = updates.borrow_and_update();
        assert_eq!(current.version, 2);
        assert_eq!(current.liked_items[0].id, item.id);
    }

    #[test]
    fn legacy_kind_mismatch_cannot_produce_an_unrestorable_backup() {
        let store = LibraryStore::open_in_memory().unwrap();
        let item = sample_track("Legacy", "Author", Universe::Books, MediaKind::Book);
        store.upsert_media_item(&item).unwrap();
        store
            .lock()
            .execute("UPDATE media_items SET kind = 'track'", [])
            .unwrap();
        assert!(matches!(
            store.search_fts("Legacy", Some(Universe::Books), None, 1),
            Err(CoreError::Storage(_))
        ));
        assert!(matches!(
            store.export_backup_json(10),
            Err(CoreError::Storage(_))
        ));

        // The rejected export leaves the row intact for repair.
        store
            .lock()
            .execute("UPDATE media_items SET kind = 'book'", [])
            .unwrap();
        let restored = LibraryStore::open_in_memory().unwrap();
        restored
            .import_backup_json(&store.export_backup_json(20).unwrap())
            .unwrap();
        assert_eq!(restored.get_media_item(&item.id).unwrap(), Some(item));
    }

    fn insert_pre_v6_media_item(conn: &Connection, item: &MediaItem) {
        let artists_json = serde_json::to_string(&item.artists).unwrap();
        let artist_text = item.artists.join(" ");
        conn.execute(
            "INSERT INTO media_items (
                id, universe, kind, title, subtitle, artists_json, artist_text, album, album_id,
                track_number, disc_number, duration_ms, isrc, artwork_url, artwork_plugin_id,
                explicit, liked, liked_at_ms, created_at_ms, updated_at_ms
             ) VALUES (
                ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20
             )",
            params![
                item.id.as_str(),
                item.universe.as_str(),
                item.kind.as_str(),
                item.title,
                item.subtitle,
                artists_json,
                artist_text,
                item.album,
                item.album_id,
                item.track_number.map(i64::from),
                item.disc_number.map(i64::from),
                item.duration_ms.map(|v| v as i64),
                item.isrc,
                item.artwork_url,
                item.artwork_plugin_id,
                i64::from(item.explicit),
                i64::from(item.liked),
                item.liked_at_ms,
                item.created_at_ms,
                item.updated_at_ms,
            ],
        )
        .unwrap();
    }

    #[test]
    fn migrating_v3_indexes_existing_music_without_changing_likes() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(SCHEMA_V1_SQL).unwrap();
        conn.pragma_update(None, "user_version", 3).unwrap();
        let track = sample_track("Track", "Artist", Universe::Music, MediaKind::Track);
        insert_pre_v6_media_item(&conn, &track);
        set_liked_conn(&conn, &track.id, true, 42).unwrap();
        let store = LibraryStore::init_connection(conn, false).unwrap();
        let page = store.music_page(0, 4).unwrap();
        assert_eq!(page.overview.unwrap().liked_tracks, 1);
        assert_eq!(page.tracks[0].id, track.id);
        assert_eq!(page.tracks[0].liked_at_ms, Some(42));
        let indexed: bool = store.lock().query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type = 'index' AND name = 'idx_music_tracks')",
            [], |row| row.get(0),
        ).unwrap();
        assert!(indexed);
    }

    #[test]
    fn migrating_v2_keeps_library_rows_and_initializes_playback_session_storage() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(SCHEMA_V1_SQL).unwrap();
        conn.execute_batch(
            "CREATE TABLE pending_download_removals (local_path TEXT PRIMARY KEY NOT NULL);",
        )
        .unwrap();
        conn.pragma_update(None, "user_version", 2).unwrap();
        let track = sample_track("Track", "Artist", Universe::Music, MediaKind::Track);
        insert_pre_v6_media_item(&conn, &track);

        let store = LibraryStore::init_connection(conn, false).unwrap();
        assert_eq!(
            store.get_media_item(&track.id).unwrap().unwrap().title,
            track.title
        );
        assert!(store.load_playback_session().unwrap().is_none());
    }

    #[test]
    fn three_universe_crud_fts5_and_backup_restore_roundtrip() {
        let store = LibraryStore::open_in_memory().expect("in-memory db");

        let song = sample_track(
            "Instant Crush",
            "Daft Punk",
            Universe::Music,
            MediaKind::Track,
        );
        let movie = sample_track(
            "Spirited Away",
            "Hayao Miyazaki",
            Universe::Video,
            MediaKind::Movie,
        );
        let book = sample_track("Dune", "Frank Herbert", Universe::Books, MediaKind::Book);

        store.upsert_media_item(&song).unwrap();
        store.upsert_media_item(&movie).unwrap();
        store.upsert_media_item(&book).unwrap();

        store
            .attach_provider_ref(&ProviderRef {
                media_id: song.id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                role: RefRole::Catalog,
                provider_item_id: "ytm-1".into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 1_100,
            })
            .unwrap();
        store
            .set_playback_override(&song.id, "org.vehicoule.ytm", "ytm-pinned", 1_200)
            .unwrap();

        let found = store
            .find_by_provider_ref("org.vehicoule.ytm", RefRole::Playback, "ytm-pinned")
            .unwrap()
            .expect("found by playback ref");
        assert_eq!(found.id, song.id);
        let refs = store.refs_for_media(&song.id).unwrap();
        assert!(refs[0].pinned_by_user);

        // FTS5 search with punctuation sanitization & universe scoping.
        let hits = store
            .search_fts("Daft: (Instant)!", Some(Universe::Music), None, 10)
            .unwrap();
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].id, song.id);
        assert!(
            store
                .search_fts("Spirited", Some(Universe::Music), None, 10)
                .unwrap()
                .is_empty()
        );
        assert_eq!(
            store
                .search_fts("Spirited", Some(Universe::Video), None, 10)
                .unwrap()
                .len(),
            1
        );

        // Likes, collections, progress, history.
        store.set_liked(&song.id, true, 1_300).unwrap();
        assert_eq!(store.list_liked(Universe::Music, 10).unwrap().len(), 1);

        let col = Collection {
            id: "pl-1".into(),
            universe: Universe::Music,
            kind: CollectionKind::Playlist,
            title: "Night Drive".into(),
            description: None,
            artwork_url: None,
            created_at_ms: 1_400,
            updated_at_ms: 1_400,
        };
        store.upsert_collection(&col).unwrap();
        store.add_to_collection(&col.id, &song.id, 1_450).unwrap();
        assert_eq!(store.collection_items(&col.id).unwrap().len(), 1);

        store
            .upsert_progress(&PlaybackProgress {
                media_id: book.id.clone(),
                position_ms: 42_000,
                duration_ms: Some(100_000),
                completed: false,
                updated_at_ms: 1_500,
            })
            .unwrap();
        store
            .record_play_history(&song.id, 1_600, 120_000, false)
            .unwrap();

        // Export JSON backup and restore into a brand new database twice (idempotent).
        let backup_json = store.export_backup_json(2_000).unwrap();
        let restored = LibraryStore::open_in_memory().unwrap();
        let stats1 = restored.import_backup_json(&backup_json).unwrap();
        let stats2 = restored.import_backup_json(&backup_json).unwrap();
        assert_eq!(stats1.media_items, 3);
        assert_eq!(stats1, stats2);
        assert_eq!(restored.list_liked(Universe::Music, 10).unwrap().len(), 1);
        assert_eq!(restored.collection_items(&col.id).unwrap().len(), 1);
        assert_eq!(
            restored.recent_progress(Universe::Books, 10).unwrap().len(),
            1
        );
        assert_eq!(
            restored.recent_history(Universe::Music, 10).unwrap().len(),
            1
        );
        assert_eq!(
            restored
                .search_fts("Frank Herbert", Some(Universe::Books), None, 10)
                .unwrap()
                .len(),
            1
        );

        // Re-ingesting a playback ref with pinned_by_user=false must preserve user pin,
        // and re-upserting a search item with missing album_id/track_number must keep existing values.
        let mut enriched = song.clone();
        enriched.album_id = Some("alb-99".into());
        enriched.track_number = Some(7);
        store.upsert_media_item(&enriched).unwrap();

        let mut sparse = song.clone();
        sparse.album_id = None;
        sparse.track_number = None;
        store.upsert_media_item(&sparse).unwrap();
        let kept = store.get_media_item(&song.id).unwrap().unwrap();
        assert_eq!(kept.album_id.as_deref(), Some("alb-99"));
        assert_eq!(kept.track_number, Some(7));

        store
            .attach_provider_ref(&ProviderRef {
                media_id: song.id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                role: RefRole::Playback,
                provider_item_id: "ytm-pinned".into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 2_500,
            })
            .unwrap();
        let pinned_ref = store
            .refs_for_media(&song.id)
            .unwrap()
            .into_iter()
            .find(|r| r.provider_item_id == "ytm-pinned")
            .unwrap();
        assert!(pinned_ref.pinned_by_user);
    }

    #[test]
    fn file_backed_store_uses_wal_and_persists_across_reopen() {
        let dir = std::env::temp_dir().join(format!(
            "vehicoule-db-wal-test-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let db_path = dir.join("library.sqlite");

        let song = sample_track(
            "Veridis Quo",
            "Daft Punk",
            Universe::Music,
            MediaKind::Track,
        );
        {
            let store = LibraryStore::open(&db_path).expect("open file-backed store");
            let mode: String = store
                .lock()
                .pragma_query_value(None, "journal_mode", |r| r.get(0))
                .expect("query journal_mode");
            assert_eq!(mode.to_ascii_lowercase(), "wal");
            store.upsert_media_item(&song).unwrap();
        }

        // Reopen from disk and verify persistence + FTS5 index.
        let reopened = LibraryStore::open(&db_path).expect("reopen file-backed store");
        let loaded = reopened
            .get_media_item(&song.id)
            .unwrap()
            .expect("item persisted across reopen");
        assert_eq!(loaded.title, "Veridis Quo");
        let hits = reopened
            .search_fts("Veridis", Some(Universe::Music), None, 10)
            .unwrap();
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].id, song.id);

        let _ = std::fs::remove_dir_all(&dir);
    }

    fn playlist_backup(id: &str, tracks: &[&str]) -> BackupDocument {
        let store = LibraryStore::open_in_memory().unwrap();
        store
            .upsert_collection(&Collection {
                id: id.into(),
                universe: Universe::Music,
                kind: CollectionKind::Playlist,
                title: id.into(),
                description: None,
                artwork_url: None,
                created_at_ms: 100,
                updated_at_ms: 100,
            })
            .unwrap();
        for &name in tracks {
            let mut track = sample_track(name, "Artist", Universe::Music, MediaKind::Track);
            track.id = MediaId(name.into());
            store.upsert_media_item(&track).unwrap();
            store.add_to_collection(id, &track.id, 110).unwrap();
        }
        serde_json::from_str(&store.export_backup_json(200).unwrap()).unwrap()
    }

    #[test]
    fn import_backup_rejects_divergent_playlists_atomically() {
        let local = ["B", "C", "A", "B"];
        for (before, incoming) in [
            (&local[..], &["A", "B", "C"][..]),
            (&local, &local[..3]),
            (&local[..3], &local),
            (&local, &["B", "A", "C", "B"]),
            (&local, &[]),
            (&[], &local),
        ] {
            let store = LibraryStore::open_in_memory().unwrap();
            let seed = playlist_backup("mix", before);
            store
                .import_backup_json(&serde_json::to_string(&seed).unwrap())
                .unwrap();
            let original = store.export_backup_json(200).unwrap();
            let mut doc = playlist_backup("mix", incoming);
            doc.collections[0].title = "Changed".into();
            let extra = playlist_backup("extra", &["D"]);
            doc.media_items.extend(extra.media_items);
            doc.collections.splice(0..0, extra.collections);
            doc.collection_items.extend(extra.collection_items);
            let result = store.import_backup_json(&serde_json::to_string(&doc).unwrap());
            assert!(
                matches!(result, Err(CoreError::BackupFormat(_))),
                "{before:?} -> {incoming:?}"
            );
            assert_eq!(store.export_backup_json(200).unwrap(), original);
        }
    }

    #[test]
    fn import_backup_preserves_repeats_empty_and_omitted_collections() {
        let store = LibraryStore::open_in_memory().unwrap();
        let omitted = playlist_backup("local", &["D"]);
        store
            .import_backup_json(&serde_json::to_string(&omitted).unwrap())
            .unwrap();
        let mut doc = playlist_backup("mix", &["A", "B", "A"]);
        doc.collections
            .extend(playlist_backup("empty", &[]).collections);
        doc.collection_items.swap(0, 1);
        let json = serde_json::to_string(&doc).unwrap();
        let stats = store.import_backup_json(&json).unwrap();
        let first = store.export_backup_json(200).unwrap();
        assert_eq!(store.import_backup_json(&json).unwrap(), stats);
        assert_eq!(store.export_backup_json(200).unwrap(), first);
        let restored: BackupDocument = serde_json::from_str(&first).unwrap();
        assert_eq!(restored.collections.len(), 3);
        assert!(restored.collections.iter().any(|c| c.id == "empty"));
        assert_eq!(
            restored
                .collection_items
                .iter()
                .map(|item| (item.collection_id.as_str(), item.media_id.as_str()))
                .collect::<Vec<_>>(),
            [("local", "D"), ("mix", "A"), ("mix", "B"), ("mix", "A")]
        );
    }

    #[test]
    fn import_backup_rejects_duplicate_positions_and_undeclared_parents() {
        let store = LibraryStore::open_in_memory().unwrap();
        let mut doc = playlist_backup("mix", &["A", "B"]);
        store
            .import_backup_json(&serde_json::to_string(&doc).unwrap())
            .unwrap();
        let original = store.export_backup_json(200).unwrap();
        let mut duplicate = doc.clone();
        duplicate
            .collection_items
            .push(duplicate.collection_items[1].clone());
        duplicate.collection_items[1].media_id = MediaId("A".into());
        doc.collections.clear();
        for malformed in [duplicate, doc] {
            let result = store.import_backup_json(&serde_json::to_string(&malformed).unwrap());
            assert!(matches!(result, Err(CoreError::BackupFormat(_))));
            assert_eq!(store.export_backup_json(200).unwrap(), original);
        }
    }

    #[test]
    fn import_backup_preserves_newer_rename_but_still_checks_membership() {
        let store = LibraryStore::open_in_memory().unwrap();
        let mut doc = playlist_backup("mix", &["A"]);
        let json = serde_json::to_string(&doc).unwrap();
        store.import_backup_json(&json).unwrap();
        assert!(store.rename_collection("mix", "Local", 300).unwrap());
        let renamed = store.export_backup_json(400).unwrap();
        store.import_backup_json(&json).unwrap();
        assert_eq!(store.export_backup_json(400).unwrap(), renamed);

        doc.collection_items.clear();
        let result = store.import_backup_json(&serde_json::to_string(&doc).unwrap());
        assert!(matches!(result, Err(CoreError::BackupFormat(_))));
        assert_eq!(store.export_backup_json(400).unwrap(), renamed);
    }

    #[test]
    fn import_backup_checks_position_bounds_and_allows_sparse_positions() {
        let store = LibraryStore::open_in_memory().unwrap();
        let mut doc = playlist_backup("mix", &["A", "B"]);
        for position in [-1, i64::MAX] {
            doc.collection_items[1].position = position;
            let result = store.import_backup_json(&serde_json::to_string(&doc).unwrap());
            assert!(
                matches!(result, Err(CoreError::BackupFormat(_))),
                "{position}"
            );
        }
        doc.collection_items[1].position = 7;
        let json = serde_json::to_string(&doc).unwrap();
        store.import_backup_json(&json).unwrap();
        store.import_backup_json(&json).unwrap();
        assert_eq!(
            store
                .add_to_collection("mix", &doc.collection_items[0].media_id, 300)
                .unwrap(),
            8
        );
    }

    #[test]
    fn append_at_position_limit_keeps_backup_restorable() {
        let store = LibraryStore::open_in_memory().unwrap();
        let mut doc = playlist_backup("mix", &["A", "B", "A"]);
        doc.collection_items[2].position = i64::MAX - 1;
        doc.collection_items[2].added_at_ms = 120;
        store
            .import_backup_json(&serde_json::to_string(&doc).unwrap())
            .unwrap();
        let position = store
            .add_to_collection("mix", &MediaId("B".into()), 300)
            .unwrap();

        let json = store.export_backup_json(400).unwrap();
        let restored = LibraryStore::open_in_memory().unwrap();
        restored.import_backup_json(&json).unwrap();
        assert_eq!(position, 3);
        let backup: BackupDocument =
            serde_json::from_str(&restored.export_backup_json(400).unwrap()).unwrap();
        assert_eq!(
            backup
                .collection_items
                .iter()
                .map(|item| (item.media_id.as_str(), item.position, item.added_at_ms))
                .collect::<Vec<_>>(),
            [("A", 0, 110), ("B", 1, 110), ("A", 2, 120), ("B", 3, 300)]
        );
    }

    #[test]
    fn import_backup_rolls_back_atomically_on_malformed_or_unsupported_version() {
        let store = LibraryStore::open_in_memory().unwrap();
        let existing = sample_track(
            "Around the World",
            "Daft Punk",
            Universe::Music,
            MediaKind::Track,
        );
        store.upsert_media_item(&existing).unwrap();

        // 1. Malformed JSON must fail with BackupFormat and leave existing DB untouched.
        let err = store.import_backup_json("{not valid json").unwrap_err();
        assert!(matches!(err, CoreError::BackupFormat(_)));
        assert!(store.get_media_item(&existing.id).unwrap().is_some());

        // 2. Unsupported schema version must fail with BackupFormat.
        let unsupported = r#"{"schemaVersion":999,"exportedAtMs":1,"mediaItems":[],"providerRefs":[],"collections":[],"collectionItems":[],"playbackProgress":[],"playHistory":[]}"#;
        let err2 = store.import_backup_json(unsupported).unwrap_err();
        assert!(matches!(err2, CoreError::BackupFormat(_)));

        // 3. Valid JSON that fails a FK constraint mid-transaction must roll back completely.
        let orphan_item = sample_track("New Song", "New Artist", Universe::Music, MediaKind::Track);
        let broken_doc = BackupDocument {
            schema_version: BACKUP_SCHEMA_VERSION,
            exported_at_ms: 2_000,
            media_items: vec![orphan_item.clone()],
            provider_refs: vec![ProviderRef {
                media_id: MediaId("nonexistent-media-id".into()),
                plugin_id: "org.vehicoule.ytm".into(),
                role: RefRole::Catalog,
                provider_item_id: "bad-ref".into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 2_000,
            }],
            collections: vec![],
            collection_items: vec![],
            playback_progress: vec![],
            play_history: vec![],
        };
        let broken_json = serde_json::to_string(&broken_doc).unwrap();
        let fk_err = store.import_backup_json(&broken_json).unwrap_err();
        assert!(matches!(fk_err, CoreError::Storage(_)));

        // Orphan item inserted before the failing FK must have been rolled back.
        assert!(store.get_media_item(&orphan_item.id).unwrap().is_none());
        assert!(store.get_media_item(&existing.id).unwrap().is_some());
    }

    #[test]
    fn delete_media_item_cascades_and_updates_fts5_triggers() {
        let store = LibraryStore::open_in_memory().unwrap();
        let mut song = sample_track(
            "Digital Love",
            "Daft Punk",
            Universe::Music,
            MediaKind::Track,
        );
        store.upsert_media_item(&song).unwrap();

        // Update title and verify FTS5 UPDATE trigger removes old token and indexes new one.
        song.title = "Harder Better Faster Stronger".into();
        song.updated_at_ms = 2_000;
        store.upsert_media_item(&song).unwrap();
        assert!(
            store
                .search_fts("Digital", Some(Universe::Music), None, 10)
                .unwrap()
                .is_empty(),
            "old title token should be removed by FTS5 UPDATE trigger"
        );
        assert_eq!(
            store
                .search_fts("Harder", Some(Universe::Music), None, 10)
                .unwrap()
                .len(),
            1
        );

        // Attach child rows across all cascading tables.
        store
            .attach_provider_ref(&ProviderRef {
                media_id: song.id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                role: RefRole::Playback,
                provider_item_id: "vid-hbfs".into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 2_100,
            })
            .unwrap();
        let col = Collection {
            id: "col-cascade".into(),
            universe: Universe::Music,
            kind: CollectionKind::Playlist,
            title: "Favorites".into(),
            description: None,
            artwork_url: None,
            created_at_ms: 2_100,
            updated_at_ms: 2_100,
        };
        store.upsert_collection(&col).unwrap();
        store.add_to_collection(&col.id, &song.id, 2_100).unwrap();
        store
            .upsert_progress(&PlaybackProgress {
                media_id: song.id.clone(),
                position_ms: 12_000,
                duration_ms: Some(224_000),
                completed: false,
                updated_at_ms: 2_100,
            })
            .unwrap();
        store
            .record_play_history(&song.id, 2_100, 60_000, false)
            .unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-cascade".into(),
                media_id: song.id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-hbfs".into(),
                source_url: "https://example.invalid/stream".into(),
                local_path: "/tmp/hbfs.opus".into(),
                total_bytes: Some(1024),
                downloaded_bytes: 1024,
                etag: None,
                last_modified: None,
                sha256: None,
                status: DownloadStatus::Completed,
                error_code: None,
                updated_at_ms: 2_100,
            })
            .unwrap();

        // Deleting the media item must cascade and trigger FTS5 DELETE.
        assert!(store.delete_media_item(&song.id).unwrap());
        assert!(!store.delete_media_item(&song.id).unwrap());
        assert!(store.get_media_item(&song.id).unwrap().is_none());
        assert!(store.refs_for_media(&song.id).unwrap().is_empty());
        assert!(store.collection_items(&col.id).unwrap().is_empty());
        assert!(
            store
                .recent_progress(Universe::Music, 10)
                .unwrap()
                .is_empty()
        );
        assert!(
            store
                .recent_history(Universe::Music, 10)
                .unwrap()
                .is_empty()
        );
        assert!(store.get_download("dl-cascade").unwrap().is_none());
        assert!(
            store
                .search_fts("Harder", Some(Universe::Music), None, 10)
                .unwrap()
                .is_empty(),
            "FTS5 DELETE trigger should remove deleted item"
        );
    }

    #[test]
    fn list_media_items_filters_by_universe_kind_order_and_limit() {
        let store = LibraryStore::open_in_memory().unwrap();
        let mut older = sample_track("Older Track", "Artist A", Universe::Music, MediaKind::Track);
        older.updated_at_ms = 1_000;
        let mut newer = sample_track("Newer Track", "Artist B", Universe::Music, MediaKind::Track);
        newer.updated_at_ms = 2_000;
        let mut album = sample_track("Album Item", "Artist C", Universe::Music, MediaKind::Album);
        album.updated_at_ms = 3_000;
        let mut video = sample_track("Movie Item", "Director", Universe::Video, MediaKind::Movie);
        video.updated_at_ms = 4_000;

        for item in [&older, &newer, &album, &video] {
            store.upsert_media_item(item).unwrap();
        }

        let all_music = store.list_media_items(Universe::Music, None, 10).unwrap();
        assert_eq!(all_music.len(), 3);
        assert_eq!(all_music[0].id, album.id);
        assert_eq!(all_music[1].id, newer.id);
        assert_eq!(all_music[2].id, older.id);

        let only_tracks = store
            .list_media_items(Universe::Music, Some(MediaKind::Track), 1)
            .unwrap();
        assert_eq!(only_tracks.len(), 1);
        assert_eq!(only_tracks[0].id, newer.id);

        let videos = store.list_media_items(Universe::Video, None, 10).unwrap();
        assert_eq!(videos.len(), 1);
        assert_eq!(videos[0].id, video.id);
    }

    #[test]
    fn imports_share_local_album_across_discs_and_keep_favorites_independent() {
        let store = LibraryStore::open_in_memory().unwrap();
        let music = Universe::Music;
        let mut song = sample_track("One", "Guest", music, MediaKind::Track);
        song.disc_number = Some(2);
        song.track_number = Some(3);
        let one = store
            .ingest_audio_import("/one", Some(" Band "), song)
            .unwrap();
        let album = MediaId(one.album_id.clone().unwrap());
        store.set_liked(&one.id, true, 10).unwrap();
        store.set_liked(&album, true, 11).unwrap();
        let artist = store
            .list_media_items(music, Some(MediaKind::Artist), 10)
            .unwrap()
            .into_iter()
            .find(|row| row.title == "Band")
            .unwrap();
        store.set_liked(&artist.id, true, 12).unwrap();

        let two = store
            .ingest_audio_import(
                "/two",
                None,
                sample_track("Two", "Band", music, MediaKind::Track),
            )
            .unwrap();
        assert_eq!(two.album_id, one.album_id);
        assert!(!two.liked);
        let other = store
            .ingest_audio_import(
                "/other",
                None,
                sample_track("Other", "Someone", music, MediaKind::Track),
            )
            .unwrap();
        assert_ne!(other.album_id, one.album_id);
        let mut sparse = sample_track("One", " ", music, MediaKind::Track);
        sparse.album = None;
        sparse.disc_number = None;
        sparse.track_number = None;
        let again = store.ingest_audio_import("/one", None, sparse).unwrap();
        assert_eq!(again.id, one.id);
        assert_eq!(again.artists, one.artists);
        assert_eq!(again.album_id, one.album_id);
        assert_eq!(again.album, one.album);
        assert_eq!(again.disc_number, Some(2));
        assert_eq!(again.track_number, Some(3));
        assert!(again.liked);
        assert!(store.get_media_item(&album).unwrap().unwrap().liked);
        assert!(store.get_media_item(&artist.id).unwrap().unwrap().liked);
        let page = store.music_page(0, 10).unwrap();
        assert_eq!(page.tracks, [again]);
        assert_eq!(page.overview.unwrap().saved_tracks, 3);
    }

    #[test]
    fn reimport_links_missing_credits_and_repairs_deleted_albums() {
        let store = LibraryStore::open_in_memory().unwrap();
        let music = Universe::Music;
        let song = |artist| sample_track("One", artist, music, MediaKind::Track);
        let import = |credit, track| store.ingest_audio_import("/one", credit, track).unwrap();
        assert!(import(None, song("")).album_id.is_none());
        let mut sparse = song("Guest");
        sparse.album = None;
        let linked = import(Some("Band"), sparse);
        let album = MediaId(linked.album_id.clone().unwrap());
        for credit in [None, Some("Unrelated")] {
            assert_eq!(import(credit, song("Guest")).album_id, linked.album_id);
        }
        assert_eq!(
            store
                .list_media_items(music, Some(MediaKind::Artist), 10)
                .unwrap()
                .len(),
            2
        );
        assert!(store.delete_media_item(&album).unwrap());
        let repaired = import(Some("Band"), song("Guest"));
        assert_eq!(repaired.id, linked.id);
        let replacement = MediaId(repaired.album_id.unwrap());
        assert_ne!(replacement, album);
        assert_eq!(
            store.get_media_item(&replacement).unwrap().unwrap().artists,
            ["Band"]
        );
    }

    #[test]
    fn local_credits_are_source_scoped_and_conflicts_roll_back_the_whole_import() {
        let store = LibraryStore::open_in_memory().unwrap();
        let key = r#"["album","Discovery","Band"]"#;
        let music = Universe::Music;
        let remote = store
            .ingest_provider_item(
                "remote",
                key,
                false,
                sample_track("Discovery", "Band", music, MediaKind::Album),
            )
            .unwrap();
        let song = || sample_track("One", "Guest", music, MediaKind::Track);
        let track = store
            .ingest_audio_import("/one", Some("Band"), song())
            .unwrap();
        assert_ne!(track.album_id.unwrap(), remote.id.0);
        let conflict = r#"["album","Discovery","Other"]"#;
        store
            .ingest_provider_item("local", conflict, false, song())
            .unwrap();
        let before = store.list_media_items(music, None, 100).unwrap();
        assert!(matches!(
            store.ingest_audio_import("/two", Some("Other"), song()),
            Err(CoreError::InvalidInput(_))
        ));
        assert_eq!(store.list_media_items(music, None, 100).unwrap(), before);
        assert!(
            store
                .find_by_provider_ref("local", RefRole::LocalFile, "/two")
                .unwrap()
                .is_none()
        );
    }

    #[test]
    fn ingest_local_file_item_preserves_identity_likes_and_artwork_on_reingest() {
        let store = LibraryStore::open_in_memory().unwrap();
        let mut first = sample_track("Track One", "Artist", Universe::Music, MediaKind::Track);
        first.artwork_url = Some("local-artwork:///music/one.wav".into());
        let saved = store
            .ingest_local_file_item("/music/one.wav", first)
            .unwrap();
        store.set_liked(&saved.id, true, 5_000).unwrap();

        let mut second = sample_track(
            "Track One (Remaster)",
            "Artist",
            Universe::Music,
            MediaKind::Track,
        );
        second.artwork_url = None;
        second.updated_at_ms = 6_000;
        let reingested = store
            .ingest_local_file_item("/music/one.wav", second)
            .unwrap();

        assert_eq!(reingested.id, saved.id);
        assert!(reingested.liked);
        assert_eq!(
            reingested.artwork_url.as_deref(),
            Some("local-artwork:///music/one.wav")
        );
        assert_eq!(reingested.title, "Track One (Remaster)");
    }

    #[test]
    fn album_cover_backfill_is_first_writer_wins_and_survives_reimport_without_art() {
        let store = LibraryStore::open_in_memory().unwrap();
        let music = Universe::Music;

        // First track import carries embedded artwork; the linked album gets the cover.
        let mut first = sample_track("One", "Band", music, MediaKind::Track);
        first.artwork_url = Some("embedded:aaa".into());
        let one = store
            .ingest_audio_import("/one", Some("Band"), first)
            .unwrap();
        let album_id = MediaId(one.album_id.clone().unwrap());
        let album = store.get_media_item(&album_id).unwrap().unwrap();
        assert_eq!(album.artwork_url.as_deref(), Some("embedded:aaa"));

        // Second track on the same album with different art must NOT overwrite (first-writer-wins).
        let mut second = sample_track("Two", "Band", music, MediaKind::Track);
        second.artwork_url = Some("embedded:bbb".into());
        let two = store
            .ingest_audio_import("/two", Some("Band"), second)
            .unwrap();
        assert_eq!(two.album_id, one.album_id);
        let album = store.get_media_item(&album_id).unwrap().unwrap();
        assert_eq!(album.artwork_url.as_deref(), Some("embedded:aaa"));

        // Re-import of the first track WITHOUT art preserves the existing album cover.
        let mut sparse = sample_track("One", "Band", music, MediaKind::Track);
        sparse.artwork_url = None;
        let again = store
            .ingest_audio_import("/one", Some("Band"), sparse)
            .unwrap();
        assert_eq!(again.id, one.id);
        let album = store.get_media_item(&album_id).unwrap().unwrap();
        assert_eq!(album.artwork_url.as_deref(), Some("embedded:aaa"));

        // A track with art but no album link does not crash and changes nothing.
        let mut solo = sample_track("Solo", "Guest", music, MediaKind::Track);
        solo.album = None;
        solo.artwork_url = Some("embedded:ccc".into());
        let solo_saved = store.ingest_audio_import("/solo", None, solo).unwrap();
        assert!(solo_saved.album_id.is_none());

        // Inverse order: track 1 without art leaves the album cover empty, then track 2 with art seeds it.
        let mut late_one = sample_track("Late One", "Late Band", music, MediaKind::Track);
        late_one.album = Some("Late Album".into());
        late_one.artwork_url = None;
        let late_saved_one = store
            .ingest_audio_import("/late-one", Some("Late Band"), late_one)
            .unwrap();
        let late_album_id = MediaId(late_saved_one.album_id.clone().unwrap());
        assert_eq!(
            store
                .get_media_item(&late_album_id)
                .unwrap()
                .unwrap()
                .artwork_url,
            None
        );

        let mut late_two = sample_track("Late Two", "Late Band", music, MediaKind::Track);
        late_two.album = Some("Late Album".into());
        late_two.artwork_url = Some("embedded:late-cover".into());
        store
            .ingest_audio_import("/late-two", Some("Late Band"), late_two)
            .unwrap();
        assert_eq!(
            store
                .get_media_item(&late_album_id)
                .unwrap()
                .unwrap()
                .artwork_url
                .as_deref(),
            Some("embedded:late-cover")
        );
    }

    #[test]
    fn toggle_liked_updates_atomically_and_returns_none_for_missing_item() {
        let store = LibraryStore::open_in_memory().unwrap();
        let track = sample_track("Toggle Song", "Artist", Universe::Music, MediaKind::Track);
        store.upsert_media_item(&track).unwrap();

        assert_eq!(store.toggle_liked(&track.id, 1_000).unwrap(), Some(true));
        assert!(store.get_media_item(&track.id).unwrap().unwrap().liked);
        assert_eq!(store.toggle_liked(&track.id, 2_000).unwrap(), Some(false));
        assert!(!store.get_media_item(&track.id).unwrap().unwrap().liked);
        assert_eq!(
            store
                .toggle_liked(&MediaId("missing-id".into()), 3_000)
                .unwrap(),
            None
        );
    }

    #[test]
    fn ingest_provider_item_with_extra_merges_and_preserves_preview_url_metadata() {
        let store = LibraryStore::open_in_memory().unwrap();
        let track = sample_track("Preview Track", "Artist", Universe::Music, MediaKind::Track);
        let saved = store
            .ingest_provider_item_with_extra(
                "org.vehicoule.catalog",
                "cat-1",
                false,
                Some(r#"{"genre":"electronic"}"#),
                track.clone(),
            )
            .unwrap();

        let preview_extra =
            encode_preview_url_extra("  https://cdn.example/preview.mp3  ").unwrap();
        store
            .ingest_provider_item_with_extra(
                "org.vehicoule.catalog",
                "cat-1",
                false,
                Some(&preview_extra),
                track.clone(),
            )
            .unwrap();

        // Re-ingesting without extra_json preserves the merged catalog metadata.
        store
            .ingest_provider_item("org.vehicoule.catalog", "cat-1", false, track)
            .unwrap();

        let refs = store.refs_for_media(&saved.id).unwrap();
        let cat = refs.iter().find(|r| r.role == RefRole::Catalog).unwrap();
        let parsed: serde_json::Value =
            serde_json::from_str(cat.extra_json.as_deref().unwrap()).unwrap();
        assert_eq!(parsed["genre"], "electronic");
        assert_eq!(parsed["previewUrl"], "https://cdn.example/preview.mp3");
        assert!(encode_preview_url_extra("   ").is_none());
    }

    #[test]
    fn collection_rename_delete_and_top_played_queries() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = sample_track("Alpha", "Artist A", Universe::Music, MediaKind::Track);
        let t2 = sample_track("Beta", "Artist B", Universe::Music, MediaKind::Track);
        store.upsert_media_item(&t1).unwrap();
        store.upsert_media_item(&t2).unwrap();

        let col = Collection {
            id: "col-manage".into(),
            universe: Universe::Music,
            kind: CollectionKind::Playlist,
            title: "Original".into(),
            description: None,
            artwork_url: None,
            created_at_ms: 100,
            updated_at_ms: 100,
        };
        store.upsert_collection(&col).unwrap();
        store.add_to_collection(&col.id, &t1.id, 110).unwrap();

        // Empty rename is rejected.
        assert!(matches!(
            store.rename_collection(&col.id, "   ", 120),
            Err(CoreError::InvalidInput(_))
        ));
        assert!(
            store
                .rename_collection(&col.id, "  Renamed  ", 120)
                .unwrap()
        );
        assert!(!store.rename_collection("missing", "X", 120).unwrap());
        let cols = store.list_collections(Universe::Music, None).unwrap();
        assert_eq!(cols[0].title, "Renamed");
        assert_eq!(cols[0].updated_at_ms, 120);

        assert!(store.delete_collection(&col.id).unwrap());
        assert!(!store.delete_collection(&col.id).unwrap());
        assert!(
            store
                .list_collections(Universe::Music, None)
                .unwrap()
                .is_empty()
        );
        assert!(store.collection_items(&col.id).unwrap().is_empty());

        // Top played orders by play count then total played_ms.
        store
            .record_play_history(&t1.id, 1_000, 30_000, false)
            .unwrap();
        store
            .record_play_history(&t2.id, 2_000, 120_000, true)
            .unwrap();
        store
            .record_play_history(&t2.id, 3_000, 120_000, true)
            .unwrap();
        let top = store.top_played(Universe::Music, 10).unwrap();
        assert_eq!(top.len(), 2);
        assert_eq!(top[0].0.id, t2.id);
        assert_eq!(top[0].1, 2);
        assert_eq!(top[1].0.id, t1.id);
        assert_eq!(top[1].1, 1);
    }

    #[test]
    fn import_backup_json_rejects_oversized_payload_before_parsing() {
        let store = LibraryStore::open_in_memory().unwrap();
        let oversized = " ".repeat(MAX_BACKUP_JSON_BYTES + 1);
        let err = store.import_backup_json(&oversized).unwrap_err();
        assert!(matches!(err, CoreError::BackupFormat(_)));
    }

    #[test]
    fn remove_from_collection_compacts_positions_and_handles_sparse_legacy_rows() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = sample_track("One", "A", Universe::Music, MediaKind::Track);
        let t2 = sample_track("Two", "B", Universe::Music, MediaKind::Track);
        let t3 = sample_track("Three", "C", Universe::Music, MediaKind::Track);
        let t4 = sample_track("Four", "D", Universe::Music, MediaKind::Track);
        for t in [&t1, &t2, &t3, &t4] {
            store.upsert_media_item(t).unwrap();
        }

        let col = Collection {
            id: "col-compact".into(),
            universe: Universe::Music,
            kind: CollectionKind::Playlist,
            title: "Compact Test".into(),
            description: None,
            artwork_url: None,
            created_at_ms: 100,
            updated_at_ms: 100,
        };
        store.upsert_collection(&col).unwrap();
        assert_eq!(store.add_to_collection(&col.id, &t1.id, 110).unwrap(), 0);
        assert_eq!(store.add_to_collection(&col.id, &t2.id, 120).unwrap(), 1);
        assert_eq!(store.add_to_collection(&col.id, &t3.id, 130).unwrap(), 2);

        // Out-of-bounds and negative positions are safe no-ops.
        assert!(!store.remove_from_collection(&col.id, -1, 135).unwrap());
        assert!(!store.remove_from_collection(&col.id, 3, 136).unwrap());

        // Removing index 0 compacts remaining items to contiguous 0..N-1 so a second remove(0) works.
        assert!(store.remove_from_collection(&col.id, 0, 140).unwrap());
        let after_first = store.collection_items(&col.id).unwrap();
        assert_eq!(
            after_first.iter().map(|m| m.id.clone()).collect::<Vec<_>>(),
            vec![t2.id.clone(), t3.id.clone()]
        );
        assert!(store.remove_from_collection(&col.id, 0, 150).unwrap());
        let after_second = store.collection_items(&col.id).unwrap();
        assert_eq!(
            after_second
                .iter()
                .map(|m| m.id.clone())
                .collect::<Vec<_>>(),
            vec![t3.id.clone()]
        );
        assert_eq!(store.add_to_collection(&col.id, &t4.id, 160).unwrap(), 1);

        // Legacy sparse positions (2, 5, 9): removing 0-based index 1 deletes position 5 and compacts.
        let legacy = Collection {
            id: "col-sparse".into(),
            ..col
        };
        store.upsert_collection(&legacy).unwrap();
        {
            let conn = store.lock();
            conn.execute(
                "INSERT INTO collection_items (collection_id, media_id, position, added_at_ms)
                 VALUES (?1, ?2, 2, 10), (?1, ?3, 5, 20), (?1, ?4, 9, 30)",
                params![&legacy.id, t1.id.as_str(), t2.id.as_str(), t3.id.as_str()],
            )
            .unwrap();
        }
        assert!(store.remove_from_collection(&legacy.id, 1, 200).unwrap());
        let remaining = store.collection_items(&legacy.id).unwrap();
        assert_eq!(
            remaining.iter().map(|m| m.id.clone()).collect::<Vec<_>>(),
            vec![t1.id.clone(), t3.id.clone()]
        );
        let stored_positions: Vec<i64> = {
            let conn = store.lock();
            let mut stmt = conn
                .prepare("SELECT position FROM collection_items WHERE collection_id = ?1 ORDER BY position ASC")
                .unwrap();
            stmt.query_map(params![&legacy.id], |r| r.get(0))
                .unwrap()
                .map(Result::unwrap)
                .collect()
        };
        assert_eq!(stored_positions, vec![0, 1]);
    }

    #[test]
    fn merge_extra_json_normalizes_preview_url_aliases_symmetrically() {
        let merged_camel = merge_extra_json(
            Some(r#"{"preview_url":"https://old.example/a.mp3","keep":42}"#),
            r#"{"previewUrl":"https://new.example/b.mp3"}"#,
        );
        let parsed: serde_json::Value = serde_json::from_str(&merged_camel).unwrap();
        assert_eq!(parsed["previewUrl"], "https://new.example/b.mp3");
        assert!(parsed.get("preview_url").is_none());
        assert_eq!(parsed["keep"], 42);

        let merged_snake = merge_extra_json(
            Some(r#"{"previewUrl":"https://old.example/a.mp3","keep":42}"#),
            r#"{"preview_url":"https://legacy.example/c.mp3"}"#,
        );
        let parsed_snake: serde_json::Value = serde_json::from_str(&merged_snake).unwrap();
        assert_eq!(parsed_snake["preview_url"], "https://legacy.example/c.mp3");
        assert!(parsed_snake.get("previewUrl").is_none());
        assert_eq!(parsed_snake["keep"], 42);
    }

    #[test]
    fn refs_for_media_orders_ties_deterministically() {
        let store = LibraryStore::open_in_memory().unwrap();
        let track = sample_track("Tie Break", "Artist", Universe::Music, MediaKind::Track);
        store.upsert_media_item(&track).unwrap();
        for (plugin, item_id) in [
            ("org.vehicoule.zeta", "z-1"),
            ("org.vehicoule.alpha", "a-2"),
            ("org.vehicoule.alpha", "a-1"),
        ] {
            store
                .attach_provider_ref(&ProviderRef {
                    media_id: track.id.clone(),
                    plugin_id: plugin.into(),
                    role: RefRole::Playback,
                    provider_item_id: item_id.into(),
                    pinned_by_user: false,
                    extra_json: None,
                    updated_at_ms: 500,
                })
                .unwrap();
        }
        let refs = store.refs_for_media(&track.id).unwrap();
        let pairs: Vec<(&str, &str)> = refs
            .iter()
            .map(|r| (r.plugin_id.as_str(), r.provider_item_id.as_str()))
            .collect();
        assert_eq!(
            pairs,
            vec![
                ("org.vehicoule.alpha", "a-1"),
                ("org.vehicoule.alpha", "a-2"),
                ("org.vehicoule.zeta", "z-1"),
            ]
        );
    }

    #[test]
    fn migrating_v4_indexes_music_directories_and_album_tracks() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(SCHEMA_V1_SQL).unwrap();
        conn.execute_batch(
            "CREATE TABLE pending_download_removals (local_path TEXT PRIMARY KEY NOT NULL);
             CREATE TABLE playback_session (
                 id INTEGER PRIMARY KEY CHECK (id = 1),
                 queue_json TEXT NOT NULL,
                 position_ms INTEGER NOT NULL CHECK (position_ms >= 0)
             );
             CREATE INDEX idx_music_tracks
             ON media_items(liked, liked_at_ms DESC, updated_at_ms DESC, id)
             WHERE universe = 'music' AND kind = 'track';",
        )
        .unwrap();
        conn.pragma_update(None, "user_version", 4).unwrap();

        let store = LibraryStore::init_connection(conn, false).unwrap();
        let version: i32 = store
            .lock()
            .pragma_query_value(None, "user_version", |row| row.get(0))
            .unwrap();
        assert_eq!(version, SCHEMA_VERSION);
        for index in [
            "idx_music_directory",
            "idx_music_directory_liked",
            "idx_music_tracks_album",
            "idx_provider_refs_media_plugin_role",
        ] {
            let exists: bool = store
                .lock()
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type = 'index' AND name = ?1)",
                    [index],
                    |row| row.get(0),
                )
                .unwrap();
            assert!(exists, "missing migrated index {index}");
        }
    }

    #[test]
    fn music_directory_and_destination_isolate_local_catalog_refs_and_paginate_stably() {
        let store = LibraryStore::open_in_memory().unwrap();
        let music = Universe::Music;

        let empty = store.music_page(0, 10).unwrap().overview.unwrap();
        assert!(!empty.has_albums);
        assert!(!empty.has_artists);
        assert!(
            store
                .music_directory(false, false, 0, 10)
                .unwrap()
                .is_empty()
        );
        assert!(
            store
                .music_directory(true, false, 0, 10)
                .unwrap()
                .is_empty()
        );

        // Remote, unattached, and non-music items must never appear as local Music destinations.
        let remote_album = store
            .ingest_provider_item(
                "remote",
                r#"["album","Discovery","Band"]"#,
                false,
                sample_track("Discovery", "Band", music, MediaKind::Album),
            )
            .unwrap();
        let remote_artist = store
            .ingest_provider_item(
                "remote",
                r#"["artist","Band",null]"#,
                false,
                sample_track("Band", "", music, MediaKind::Artist),
            )
            .unwrap();
        store.set_liked(&remote_album.id, true, 10).unwrap();
        store.set_liked(&remote_artist.id, true, 11).unwrap();
        let unattached_album = sample_track("Unattached", "Solo", music, MediaKind::Album);
        store.upsert_media_item(&unattached_album).unwrap();
        let movie = sample_track("Movie", "Director", Universe::Video, MediaKind::Movie);
        store.upsert_media_item(&movie).unwrap();

        let still_empty = store.music_page(0, 10).unwrap().overview.unwrap();
        assert!(!still_empty.has_albums);
        assert!(!still_empty.has_artists);
        for id in [
            &remote_album.id,
            &remote_artist.id,
            &unattached_album.id,
            &movie.id,
            &MediaId("missing".into()),
        ] {
            assert!(store.music_destination(id).unwrap().is_none());
        }
        assert!(
            store
                .music_directory(false, false, 0, 10)
                .unwrap()
                .is_empty()
        );
        assert!(
            store
                .music_directory(true, false, 0, 10)
                .unwrap()
                .is_empty()
        );

        // Import 101 albums and artists in reverse order, including same-title albums by different artists.
        let mut song_a = sample_track("Same Title B", "Artist B", music, MediaKind::Track);
        song_a.album = Some("Greatest".into());
        let track_b = store
            .ingest_audio_import("/greatest-b", Some("Artist B"), song_a)
            .unwrap();
        let mut song_b = sample_track("Same Title A", "Artist A", music, MediaKind::Track);
        song_b.album = Some("Greatest".into());
        let track_a = store
            .ingest_audio_import("/greatest-a", Some("Artist A"), song_b)
            .unwrap();
        // Adding a second local catalog ref on the same album must not duplicate directory rows.
        store
            .attach_provider_ref(&ProviderRef {
                media_id: MediaId(track_a.album_id.clone().unwrap()),
                plugin_id: "local".into(),
                role: RefRole::Catalog,
                provider_item_id: r#"["album","Greatest","Artist A","extra"]"#.into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 99,
            })
            .unwrap();

        for idx in (0..99).rev() {
            let mut track = sample_track(
                &format!("Song {idx:03}"),
                &format!("Artist {idx:03}"),
                music,
                MediaKind::Track,
            );
            track.album = Some(format!("Album {idx:03}"));
            store
                .ingest_audio_import(&format!("/bulk/{idx:03}"), None, track)
                .unwrap();
        }

        let overview = store.music_page(0, 10).unwrap().overview.unwrap();
        assert_eq!(overview.saved_tracks, 101);
        assert_eq!(overview.liked_tracks, 0);
        assert!(overview.has_albums);
        assert!(overview.has_artists);
        assert!(store.music_page(1, 10).unwrap().overview.is_none());

        for limit in [0, 101] {
            assert!(matches!(
                store.music_directory(false, false, 0, limit),
                Err(CoreError::InvalidInput(_))
            ));
            assert!(matches!(
                store.music_directory(true, false, 0, limit),
                Err(CoreError::InvalidInput(_))
            ));
        }

        let albums_p1 = store.music_directory(false, false, 0, 100).unwrap();
        let albums_p2 = store.music_directory(false, false, 100, 100).unwrap();
        assert_eq!(albums_p1.len(), 100);
        assert_eq!(albums_p2.len(), 1);
        assert!(
            store
                .music_directory(false, false, 101, 100)
                .unwrap()
                .is_empty()
        );
        let all_albums: Vec<_> = albums_p1.into_iter().chain(albums_p2).collect();
        assert_eq!(all_albums.len(), 101);
        assert_eq!(all_albums[0].title, "Album 000");
        assert_eq!(all_albums[98].title, "Album 098");
        assert_eq!(all_albums[99].id.0, track_a.album_id.clone().unwrap());
        assert_eq!(all_albums[99].artists, ["Artist A"]);
        assert_eq!(all_albums[100].id.0, track_b.album_id.clone().unwrap());
        assert_eq!(all_albums[100].artists, ["Artist B"]);

        let artists_p1 = store.music_directory(true, false, 0, 100).unwrap();
        let artists_p2 = store.music_directory(true, false, 100, 100).unwrap();
        assert_eq!(artists_p1.len(), 100);
        assert_eq!(artists_p2.len(), 1);
        assert_eq!(artists_p1[0].title, "Artist 000");
        assert_eq!(artists_p1[99].title, "Artist A");
        assert_eq!(artists_p2[0].title, "Artist B");

        // Favorites filter returns only liked local albums/artists while keeping track reads untouched.
        store.set_liked(&all_albums[100].id, true, 500).unwrap();
        store.set_liked(&all_albums[99].id, true, 501).unwrap();
        store.set_liked(&artists_p2[0].id, true, 502).unwrap();
        let fav_albums = store.music_directory(false, true, 0, 10).unwrap();
        assert_eq!(
            fav_albums.iter().map(|a| &a.id).collect::<Vec<_>>(),
            vec![&all_albums[99].id, &all_albums[100].id]
        );
        let fav_artists = store.music_directory(true, true, 0, 10).unwrap();
        assert_eq!(fav_artists.len(), 1);
        assert_eq!(fav_artists[0].id, artists_p2[0].id);

        assert!(
            store
                .music_destination(&all_albums[99].id)
                .unwrap()
                .unwrap()
                .liked
        );
        assert!(
            store
                .music_destination(&artists_p2[0].id)
                .unwrap()
                .unwrap()
                .liked
        );
        assert!(store.music_destination(&track_a.id).unwrap().is_none());

        let track_only = store.music_page(0, 10).unwrap();
        assert!(track_only.tracks.is_empty());
        assert_eq!(track_only.overview.unwrap().liked_tracks, 0);

        // Verify directory queries use the dedicated partial indexes without full table scan or temp sort.
        let plan = |sql: &str, kind: &str| -> Vec<String> {
            let conn = store.lock();
            let mut stmt = conn.prepare(&format!("EXPLAIN QUERY PLAN {sql}")).unwrap();
            stmt.query_map(params![kind, 10i64, 0i64], |r| r.get::<_, String>(3))
                .unwrap()
                .collect::<Result<Vec<_>, _>>()
                .unwrap()
        };
        let dir_plan = plan(
            "SELECT m.id FROM media_items m
             WHERE m.universe = 'music' AND m.kind IN ('album', 'artist')
               AND m.kind = ?1
               AND EXISTS (
                   SELECT 1 FROM provider_refs r
                   WHERE r.media_id = m.id AND r.plugin_id = 'local' AND r.role = 'catalog'
               )
             ORDER BY m.title COLLATE NOCASE ASC, m.title ASC,
                      m.artist_text COLLATE NOCASE ASC, m.artist_text ASC, m.id ASC
             LIMIT ?2 OFFSET ?3",
            "album",
        );
        assert!(
            dir_plan.iter().any(|p| p.contains("idx_music_directory")),
            "unexpected directory plan: {dir_plan:?}"
        );
        assert!(
            !dir_plan.iter().any(|p| p.contains("TEMP B-TREE")),
            "unexpected temp sort in directory plan: {dir_plan:?}"
        );
        let liked_plan = plan(
            "SELECT m.id FROM media_items m
             WHERE m.universe = 'music' AND m.kind IN ('album', 'artist')
               AND m.kind = ?1 AND m.liked = 1
               AND EXISTS (
                   SELECT 1 FROM provider_refs r
                   WHERE r.media_id = m.id AND r.plugin_id = 'local' AND r.role = 'catalog'
               )
             ORDER BY m.title COLLATE NOCASE ASC, m.title ASC,
                      m.artist_text COLLATE NOCASE ASC, m.artist_text ASC, m.id ASC
             LIMIT ?2 OFFSET ?3",
            "artist",
        );
        assert!(
            liked_plan
                .iter()
                .any(|p| p.contains("idx_music_directory_liked")),
            "unexpected liked directory plan: {liked_plan:?}"
        );
        assert!(
            !liked_plan.iter().any(|p| p.contains("TEMP B-TREE")),
            "unexpected temp sort in liked directory plan: {liked_plan:?}"
        );
        let album_detail_plan = plan(
            "SELECT t.id FROM media_items t
             WHERE t.universe = 'music' AND t.kind = 'track'
               AND t.album_id IS NOT NULL AND t.album_id = ?1
               AND EXISTS (
                   SELECT 1 FROM provider_refs r
                   WHERE r.media_id = t.id AND r.plugin_id = 'local' AND r.role = 'local_file'
               )
             ORDER BY t.disc_number IS NULL ASC, t.disc_number ASC,
                      t.track_number IS NULL ASC, t.track_number ASC,
                      t.title COLLATE NOCASE ASC, t.title ASC, t.id ASC
             LIMIT ?2 OFFSET ?3",
            track_a.album_id.as_deref().unwrap(),
        );
        assert!(
            album_detail_plan
                .iter()
                .any(|p| p.contains("idx_music_tracks_album")),
            "unexpected album detail plan: {album_detail_plan:?}"
        );
        assert!(
            !album_detail_plan.iter().any(|p| p.contains("TEMP B-TREE")),
            "unexpected temp sort in album detail plan: {album_detail_plan:?}"
        );
    }

    #[test]
    fn music_detail_and_member_cover_multidisc_order_album_artist_performer_and_source_isolation() {
        let store = LibraryStore::open_in_memory().unwrap();
        let music = Universe::Music;

        let import = |path: &str,
                      title: &str,
                      performer: &str,
                      album: Option<&str>,
                      album_artist: Option<&str>,
                      disc: Option<u32>,
                      track_no: Option<u32>| {
            let mut item = sample_track(title, performer, music, MediaKind::Track);
            item.album = album.map(str::to_owned);
            item.disc_number = disc;
            item.track_number = track_no;
            store.ingest_audio_import(path, album_artist, item).unwrap()
        };

        let encore = import(
            "/d2t1",
            "Encore",
            "Guest",
            Some("Live"),
            Some("Ensemble"),
            Some(2),
            Some(1),
        );
        let second = import(
            "/d1t2",
            "Second",
            "Ensemble",
            Some("Live"),
            Some("Ensemble"),
            Some(1),
            Some(2),
        );
        let first = import(
            "/d1t1",
            "First",
            "Guest",
            Some("Live"),
            Some("Ensemble"),
            Some(1),
            Some(1),
        );
        let bonus = import(
            "/d1tn",
            "Bonus",
            "Guest",
            Some("Live"),
            Some("Ensemble"),
            Some(1),
            None,
        );
        let unnumbered_disc = import(
            "/dnt1",
            "Unnumbered Disc",
            "Guest",
            Some("Live"),
            Some("Ensemble"),
            None,
            Some(1),
        );
        let loose_b = import(
            "/dntn-b",
            "Loose B",
            "Guest",
            Some("Live"),
            Some("Ensemble"),
            None,
            None,
        );
        let loose_a = import(
            "/dntn-a",
            "Loose A",
            "Guest",
            Some("Live"),
            Some("Ensemble"),
            None,
            None,
        );

        let alpha_intro = import(
            "/alpha-1",
            "Intro",
            "Ensemble",
            Some("Alpha"),
            Some("Ensemble"),
            Some(1),
            Some(1),
        );
        let solo = import("/solo", "Solo", "Guest", None, None, None, None);
        // Substring trap: exact trimmed credit matching must not confuse "Ensemble & Guest" with either artist.
        let combo = import(
            "/combo",
            "Collab",
            "Ensemble & Guest",
            None,
            None,
            None,
            None,
        );

        let live_album = MediaId(first.album_id.clone().unwrap());
        let artists = store.music_directory(true, false, 0, 20).unwrap();
        let ensemble = artists
            .iter()
            .find(|a| a.title == "Ensemble")
            .unwrap()
            .id
            .clone();
        let guest = artists
            .iter()
            .find(|a| a.title == "Guest")
            .unwrap()
            .id
            .clone();

        // Remote track colliding with local album MediaId and local artist names must be isolated.
        let mut remote_collision =
            sample_track("Remote Collide", "Ensemble", music, MediaKind::Track);
        remote_collision.artists = vec!["Ensemble".into(), "Guest".into()];
        remote_collision.album = Some("Live".into());
        remote_collision.album_id = Some(live_album.0.clone());
        remote_collision.disc_number = Some(1);
        remote_collision.track_number = Some(1);
        let remote_collision = store
            .ingest_provider_item("remote", "rem-track-1", true, remote_collision)
            .unwrap();

        // Local file track whose album_id points to a REMOTE album by "Ensemble" must not match via album artist.
        let remote_album = store
            .ingest_provider_item(
                "remote",
                "rem-alb-1",
                false,
                sample_track("Remote Album", "Ensemble", music, MediaKind::Album),
            )
            .unwrap();
        let mut foreign_album_track =
            sample_track("Foreign Album Song", "Other", music, MediaKind::Track);
        foreign_album_track.album = Some("Remote Album".into());
        foreign_album_track.album_id = Some(remote_album.id.0.clone());
        let foreign_album_track = store
            .ingest_local_file_item("/foreign-alb", foreign_album_track)
            .unwrap();

        // Invalid page sizes are rejected even for missing parents.
        for limit in [0, 101] {
            assert!(matches!(
                store.music_detail(&live_album, 0, limit),
                Err(CoreError::InvalidInput(_))
            ));
            assert!(matches!(
                store.music_detail(&MediaId("missing".into()), 0, limit),
                Err(CoreError::InvalidInput(_))
            ));
        }

        // Album detail: exact disc, track, title, id order with NULLS LAST and no remote collision.
        let expected_live = vec![
            first.id.clone(),
            second.id.clone(),
            bonus.id.clone(),
            encore.id.clone(),
            unnumbered_disc.id.clone(),
            loose_a.id.clone(),
            loose_b.id.clone(),
        ];
        let live_tracks = store.music_detail(&live_album, 0, 100).unwrap();
        assert_eq!(
            live_tracks.iter().map(|t| t.id.clone()).collect::<Vec<_>>(),
            expected_live
        );

        // Bounded paging across album detail reproduces the exact full list.
        let mut paged = Vec::new();
        for offset in (0..10).step_by(2) {
            paged.extend(store.music_detail(&live_album, offset, 2).unwrap());
        }
        assert_eq!(
            paged.iter().map(|t| t.id.clone()).collect::<Vec<_>>(),
            expected_live
        );

        // Artist detail for album artist "Ensemble": includes both performer & album-artist tracks without duplicates.
        let mut expected_ensemble = vec![alpha_intro.id.clone()];
        expected_ensemble.extend(expected_live.iter().cloned());
        let ensemble_tracks = store.music_detail(&ensemble, 0, 100).unwrap();
        assert_eq!(
            ensemble_tracks
                .iter()
                .map(|t| t.id.clone())
                .collect::<Vec<_>>(),
            expected_ensemble
        );

        // Artist detail for performer "Guest": includes its performed album tracks in disc,track order, then singles.
        let expected_guest = vec![
            first.id.clone(),
            bonus.id.clone(),
            encore.id.clone(),
            unnumbered_disc.id.clone(),
            loose_a.id.clone(),
            loose_b.id.clone(),
            solo.id.clone(),
        ];
        let guest_tracks = store.music_detail(&guest, 0, 100).unwrap();
        assert_eq!(
            guest_tracks
                .iter()
                .map(|t| t.id.clone())
                .collect::<Vec<_>>(),
            expected_guest
        );

        // Membership checks match detail results and enforce source isolation.
        for id in &expected_live {
            assert!(store.music_member(&live_album, id).unwrap());
            assert!(store.music_member(&ensemble, id).unwrap());
        }
        assert!(store.music_member(&ensemble, &alpha_intro.id).unwrap());
        assert!(!store.music_member(&ensemble, &solo.id).unwrap());
        assert!(!store.music_member(&ensemble, &combo.id).unwrap());
        assert!(!store.music_member(&ensemble, &remote_collision.id).unwrap());
        assert!(
            !store
                .music_member(&ensemble, &foreign_album_track.id)
                .unwrap()
        );

        assert!(store.music_member(&guest, &first.id).unwrap());
        assert!(store.music_member(&guest, &solo.id).unwrap());
        assert!(!store.music_member(&guest, &second.id).unwrap());
        assert!(!store.music_member(&guest, &combo.id).unwrap());
        assert!(!store.music_member(&guest, &remote_collision.id).unwrap());

        assert!(
            !store
                .music_member(&live_album, &remote_collision.id)
                .unwrap()
        );
        assert!(!store.music_member(&live_album, &alpha_intro.id).unwrap());
        assert!(
            !store
                .music_member(&remote_album.id, &foreign_album_track.id)
                .unwrap()
        );
        assert!(!store.music_member(&first.id, &second.id).unwrap());
        assert!(!store.music_member(&live_album, &live_album).unwrap());
        assert!(
            store
                .music_detail(&remote_album.id, 0, 10)
                .unwrap()
                .is_empty()
        );

        // Malformed JSON in an unrelated track row must not break artist queries.
        let mut corrupt = sample_track("Corrupt", "Nobody", music, MediaKind::Track);
        corrupt.album = None;
        let corrupt = store.ingest_local_file_item("/corrupt", corrupt).unwrap();
        store
            .lock()
            .execute(
                "UPDATE media_items SET artists_json = '{not-json' WHERE id = ?1",
                [corrupt.id.as_str()],
            )
            .unwrap();
        assert!(!store.music_member(&ensemble, &corrupt.id).unwrap());
        assert_eq!(store.music_detail(&ensemble, 0, 100).unwrap().len(), 8);

        // Deleting the local album removes album-artist membership for tracks that do not credit Ensemble directly.
        assert!(store.delete_media_item(&live_album).unwrap());
        assert!(store.music_destination(&live_album).unwrap().is_none());
        assert!(store.music_detail(&live_album, 0, 10).unwrap().is_empty());
        assert!(!store.music_member(&live_album, &first.id).unwrap());
        assert!(!store.music_member(&ensemble, &first.id).unwrap());
        assert!(store.music_member(&ensemble, &second.id).unwrap());
        assert!(store.music_member(&ensemble, &alpha_intro.id).unwrap());
        assert!(store.music_member(&guest, &first.id).unwrap());
    }

    #[test]
    fn shuffle_detail_samples_eligible_local_album_and_artist_members_with_isolation() {
        let store = LibraryStore::open_in_memory().unwrap();
        let music = Universe::Music;

        let import = |path: &str,
                      title: &str,
                      performer: &str,
                      album: Option<&str>,
                      album_artist: Option<&str>,
                      disc: Option<u32>,
                      track_no: Option<u32>| {
            let mut item = sample_track(title, performer, music, MediaKind::Track);
            item.album = album.map(str::to_owned);
            item.disc_number = disc;
            item.track_number = track_no;
            store.ingest_audio_import(path, album_artist, item).unwrap()
        };

        // Single-track album and artist: excluding the only member yields None.
        let single = import(
            "/single-1",
            "Only Track",
            "Soloist",
            Some("Single EP"),
            Some("Soloist"),
            Some(1),
            Some(1),
        );
        let single_album = MediaId(single.album_id.clone().unwrap());
        let soloist = store
            .music_directory(true, false, 0, 20)
            .unwrap()
            .into_iter()
            .find(|a| a.title == "Soloist")
            .unwrap()
            .id;

        // Remote track colliding with the single-track album and artist must stay isolated.
        let mut remote_on_single =
            sample_track("Remote Single", "Soloist", music, MediaKind::Track);
        remote_on_single.album = Some("Single EP".into());
        remote_on_single.album_id = Some(single_album.0.clone());
        store
            .ingest_provider_item("remote", "rem-single", true, remote_on_single)
            .unwrap();

        assert_eq!(
            store
                .shuffle_detail(&single_album, None)
                .unwrap()
                .unwrap()
                .id,
            single.id
        );
        assert_eq!(
            store.shuffle_detail(&soloist, None).unwrap().unwrap().id,
            single.id
        );
        assert!(
            store
                .shuffle_detail(&single_album, Some(&single.id.0))
                .unwrap()
                .is_none()
        );
        assert!(
            store
                .shuffle_detail(&soloist, Some(&single.id.0))
                .unwrap()
                .is_none()
        );

        // Two-track album & artist where displayed page (offset=0, limit=1) has only the excluded member.
        let first = import(
            "/pair-1",
            "Opening",
            "Ensemble",
            Some("Dual"),
            Some("Ensemble"),
            Some(1),
            Some(1),
        );
        let unloaded = import(
            "/pair-2",
            "Finale",
            "Guest",
            Some("Dual"),
            Some("Ensemble"),
            Some(2),
            Some(1),
        );
        let guest_solo = import("/guest-solo", "Solo Cut", "Guest", None, None, None, None);
        // Substring trap must never match Ensemble or Guest.
        let _combo = import(
            "/combo",
            "Collab",
            "Ensemble & Guest",
            None,
            None,
            None,
            None,
        );

        let dual_album = MediaId(first.album_id.clone().unwrap());
        let artists = store.music_directory(true, false, 0, 20).unwrap();
        let ensemble = artists
            .iter()
            .find(|a| a.title == "Ensemble")
            .unwrap()
            .id
            .clone();
        let guest = artists
            .iter()
            .find(|a| a.title == "Guest")
            .unwrap()
            .id
            .clone();

        // Remote album and local track pointing to that remote album must never leak into Ensemble.
        let remote_album = store
            .ingest_provider_item(
                "remote",
                "rem-alb-shuffle",
                false,
                sample_track("Remote Album", "Ensemble", music, MediaKind::Album),
            )
            .unwrap();
        let remote_artist = store
            .ingest_provider_item(
                "remote",
                "rem-art-shuffle",
                false,
                sample_track("Ensemble", "", music, MediaKind::Artist),
            )
            .unwrap();
        let mut foreign_album_track =
            sample_track("Foreign Album Song", "Other", music, MediaKind::Track);
        foreign_album_track.album = Some("Remote Album".into());
        foreign_album_track.album_id = Some(remote_album.id.0.clone());
        store
            .ingest_local_file_item("/foreign-alb-shuffle", foreign_album_track)
            .unwrap();

        // Unattached local-less album and non-music item must never validate.
        let unattached = sample_track("Unattached", "Ensemble", music, MediaKind::Album);
        store.upsert_media_item(&unattached).unwrap();
        let movie = sample_track("Movie", "Director", Universe::Video, MediaKind::Movie);
        store.upsert_media_item(&movie).unwrap();

        // Malformed artists_json on an unrelated local track must not break artist shuffle.
        let mut corrupt = sample_track("Corrupt", "Nobody", music, MediaKind::Track);
        corrupt.album = None;
        let corrupt = store
            .ingest_local_file_item("/corrupt-shuffle", corrupt)
            .unwrap();
        store
            .lock()
            .execute(
                "UPDATE media_items SET artists_json = '{not-json' WHERE id = ?1",
                [corrupt.id.as_str()],
            )
            .unwrap();

        // First page of Dual has only `first`; shuffling excluding `first` picks unloaded `unloaded`.
        assert_eq!(
            store
                .music_detail(&dual_album, 0, 1)
                .unwrap()
                .into_iter()
                .map(|t| t.id)
                .collect::<Vec<_>>(),
            vec![first.id.clone()]
        );
        assert_eq!(
            store
                .shuffle_detail(&dual_album, Some(&first.id.0))
                .unwrap()
                .unwrap()
                .id,
            unloaded.id
        );
        assert_eq!(
            store
                .shuffle_detail(&dual_album, Some(&unloaded.id.0))
                .unwrap()
                .unwrap()
                .id,
            first.id
        );

        // Artist Ensemble: page 1 has `first`; excluding `first` deterministically picks album-artist member `unloaded`.
        assert_eq!(
            store
                .music_detail(&ensemble, 0, 1)
                .unwrap()
                .into_iter()
                .map(|t| t.id)
                .collect::<Vec<_>>(),
            vec![first.id.clone()]
        );
        assert_eq!(
            store
                .shuffle_detail(&ensemble, Some(&first.id.0))
                .unwrap()
                .unwrap()
                .id,
            unloaded.id
        );
        assert_eq!(
            store
                .shuffle_detail(&ensemble, Some(&unloaded.id.0))
                .unwrap()
                .unwrap()
                .id,
            first.id
        );

        // Artist Guest: page 1 has `unloaded`; excluding `unloaded` picks unloaded single `guest_solo`.
        assert_eq!(
            store
                .music_detail(&guest, 0, 1)
                .unwrap()
                .into_iter()
                .map(|t| t.id)
                .collect::<Vec<_>>(),
            vec![unloaded.id.clone()]
        );
        assert_eq!(
            store
                .shuffle_detail(&guest, Some(&unloaded.id.0))
                .unwrap()
                .unwrap()
                .id,
            guest_solo.id
        );

        // Invalid / non-local parents always yield None.
        for bad in [
            &remote_album.id,
            &remote_artist.id,
            &unattached.id,
            &movie.id,
            &first.id,
            &MediaId("missing".into()),
        ] {
            assert!(store.shuffle_detail(bad, None).unwrap().is_none());
        }

        // Album shuffle uses idx_music_tracks_album to scope the candidate scan.
        let plan: Vec<String> = {
            let conn = store.lock();
            let mut stmt = conn
                .prepare(concat!(
                    "EXPLAIN QUERY PLAN SELECT t.id FROM media_items t INDEXED BY idx_music_tracks_album
                     WHERE t.universe = 'music' AND t.kind = 'track'
                       AND t.album_id IS NOT NULL AND t.album_id = ?1
                       AND t.id IS NOT ?2
                       AND ",
                    local_track_ref_sql!(),
                    " ORDER BY RANDOM() LIMIT 1",
                ))
                .unwrap();
            stmt.query_map(params![dual_album.as_str(), first.id.as_str()], |r| {
                r.get::<_, String>(3)
            })
            .unwrap()
            .collect::<Result<Vec<_>, _>>()
            .unwrap()
        };
        assert!(
            plan.iter().any(|p| p.contains("idx_music_tracks_album")),
            "unexpected album shuffle plan: {plan:?}"
        );

        // Deleting the local album removes album shuffle and album-artist eligibility for Ensemble.
        assert!(store.delete_media_item(&dual_album).unwrap());
        assert!(store.shuffle_detail(&dual_album, None).unwrap().is_none());
        assert!(
            store
                .shuffle_detail(&ensemble, Some(&first.id.0))
                .unwrap()
                .is_none()
        );
        assert_eq!(
            store.shuffle_detail(&ensemble, None).unwrap().unwrap().id,
            first.id
        );
    }

    #[test]
    fn artist_index_bucket_matches_flutter_normalization() {
        let cases = [
            ("Ari", 'A'),
            ("  ari", 'A'),
            ("\u{FEFF}abc", 'A'),
            ("Àlex", 'A'),
            ("águila", 'A'),
            ("Âme", 'A'),
            ("Ão", 'A'),
            ("Ärzte", 'A'),
            ("Åkerfeldt", 'A'),
            ("Ānanda", 'A'),
            ("Ăl", 'A'),
            ("Ąžuolas", 'A'),
            ("Æon", 'A'),
            ("æther", 'A'),
            ("Çağıl", 'C'),
            ("ćwiczenie", 'C'),
            ("Ĉefo", 'C'),
            ("Ċirkewwa", 'C'),
            ("Čech", 'C'),
            ("Ďábel", 'D'),
            ("đàn", 'D'),
            ("Ève", 'E'),
            ("Édith Piaf", 'E'),
            ("êta", 'E'),
            ("Ël", 'E'),
            ("Ēriks", 'E'),
            ("Ĕl", 'E'),
            ("Ėglė", 'E'),
            ("Ęst", 'E'),
            ("Ěl", 'E'),
            ("Ĝi", 'G'),
            ("ğ", 'G'),
            ("Ġ", 'G'),
            ("Ģ", 'G'),
            ("Ĥ", 'H'),
            ("ħ", 'H'),
            ("Ì", 'I'),
            ("í", 'I'),
            ("Î", 'I'),
            ("ï", 'I'),
            ("Ĩ", 'I'),
            ("ī", 'I'),
            ("Ĭ", 'I'),
            ("į", 'I'),
            ("İzmir", 'I'),
            ("ıstanbul", 'I'),
            ("Ĵ", 'J'),
            ("ķ", 'K'),
            ("Ĺ", 'L'),
            ("ļ", 'L'),
            ("Ľ", 'L'),
            ("ŀ", 'L'),
            ("Łódź", 'L'),
            ("Ñandú", 'N'),
            ("ń", 'N'),
            ("Ņ", 'N'),
            ("ň", 'N'),
            ("Ò", 'O'),
            ("ó", 'O'),
            ("Ô", 'O'),
            ("õ", 'O'),
            ("Öl", 'O'),
            ("ø", 'O'),
            ("Ō", 'O'),
            ("ŏ", 'O'),
            ("Ő", 'O'),
            ("Œdipus", 'O'),
            ("œuf", 'O'),
            ("Ŕ", 'R'),
            ("ŗ", 'R'),
            ("Ř", 'R'),
            ("Ś", 'S'),
            ("ŝ", 'S'),
            ("Ş", 'S'),
            ("Š", 'S'),
            ("ẞarp", 'S'),
            ("ſong", 'S'),
            ("Ţ", 'T'),
            ("ť", 'T'),
            ("Ŧ", 'T'),
            ("Ù", 'U'),
            ("ú", 'U'),
            ("Û", 'U'),
            ("ü", 'U'),
            ("Ũ", 'U'),
            ("ū", 'U'),
            ("Ŭ", 'U'),
            ("ů", 'U'),
            ("Ű", 'U'),
            ("ų", 'U'),
            ("ŵ", 'W'),
            ("Ý", 'Y'),
            ("ŷ", 'Y'),
            ("ÿ", 'Y'),
            ("Ź", 'Z'),
            ("ż", 'Z'),
            ("Željko", 'Z'),
            ("ßeta", '#'),
            ("ﬁlm", '#'),
            ("21 Savage", '#'),
            ("   ", '#'),
            ("", '#'),
            ("😀", '#'),
            ("Яндекс", '#'),
            ("音楽", '#'),
        ];
        for (name, expected) in cases {
            assert_eq!(artist_index_bucket(name), expected, "input: {name:?}");
        }
    }

    #[test]
    fn migrating_v5_backfills_title_bucket_and_indexes_artist_buckets() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(SCHEMA_V1_SQL).unwrap();
        conn.execute_batch(
            "CREATE TABLE pending_download_removals (local_path TEXT PRIMARY KEY NOT NULL);
             CREATE TABLE playback_session (
                 id INTEGER PRIMARY KEY CHECK (id = 1),
                 queue_json TEXT NOT NULL,
                 position_ms INTEGER NOT NULL CHECK (position_ms >= 0)
             );
             CREATE INDEX idx_music_tracks
             ON media_items(liked, liked_at_ms DESC, updated_at_ms DESC, id)
             WHERE universe = 'music' AND kind = 'track';
             CREATE INDEX idx_music_directory
             ON media_items(kind, title COLLATE NOCASE, title, artist_text COLLATE NOCASE, artist_text, id)
             WHERE universe = 'music' AND kind IN ('album', 'artist');
             CREATE INDEX idx_music_directory_liked
             ON media_items(kind, title COLLATE NOCASE, title, artist_text COLLATE NOCASE, artist_text, id)
             WHERE universe = 'music' AND kind IN ('album', 'artist') AND liked = 1;
             CREATE INDEX idx_music_tracks_album
             ON media_items(album_id, disc_number IS NULL, disc_number, track_number IS NULL, track_number, title COLLATE NOCASE, title, id)
             WHERE universe = 'music' AND kind = 'track' AND album_id IS NOT NULL;
             CREATE INDEX idx_provider_refs_media_plugin_role
             ON provider_refs(media_id, plugin_id, role);",
        )
        .unwrap();
        conn.pragma_update(None, "user_version", 5).unwrap();

        for (id, title, liked) in [
            ("art-e", "Édith Piaf", true),
            ("art-z", "Željko", false),
            ("art-num", "21 Savage", true),
        ] {
            let mut item = sample_track(title, "", Universe::Music, MediaKind::Artist);
            item.id = MediaId(id.into());
            item.liked = liked;
            insert_pre_v6_media_item(&conn, &item);
            attach_provider_ref_conn(
                &conn,
                &ProviderRef {
                    media_id: item.id,
                    plugin_id: "local".into(),
                    role: RefRole::Catalog,
                    provider_item_id: format!(r#"["artist","{title}",null]"#),
                    pinned_by_user: false,
                    extra_json: None,
                    updated_at_ms: 10,
                },
                false,
            )
            .unwrap();
        }

        let store = LibraryStore::init_connection(conn, false).unwrap();
        let version: i32 = store
            .lock()
            .pragma_query_value(None, "user_version", |row| row.get(0))
            .unwrap();
        assert_eq!(version, SCHEMA_VERSION);
        for index in ["idx_music_artists_bucket", "idx_music_artists_bucket_liked"] {
            let exists: bool = store
                .lock()
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type = 'index' AND name = ?1)",
                    [index],
                    |row| row.get(0),
                )
                .unwrap();
            assert!(exists, "missing migrated index {index}");
        }

        assert_eq!(
            store.music_artist_index(false).unwrap(),
            vec!["E", "Z", "#"]
        );
        assert_eq!(store.music_artist_index(true).unwrap(), vec!["E", "#"]);
        assert_eq!(
            store
                .music_artist_page("E", false, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.title)
                .collect::<Vec<_>>(),
            vec!["Édith Piaf"]
        );
        assert_eq!(
            store
                .music_artist_page("Z", false, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.title)
                .collect::<Vec<_>>(),
            vec!["Željko"]
        );
        assert_eq!(
            store
                .music_artist_page("#", true, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.title)
                .collect::<Vec<_>>(),
            vec!["21 Savage"]
        );
    }

    #[test]
    fn migrating_v5_backfills_only_music_artists_in_keyset_batches_without_touching_non_artists() {
        let mut conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(SCHEMA_V1_SQL).unwrap();
        conn.execute_batch(
            "CREATE TABLE pending_download_removals (local_path TEXT PRIMARY KEY NOT NULL);
             CREATE TABLE playback_session (
                 id INTEGER PRIMARY KEY CHECK (id = 1),
                 queue_json TEXT NOT NULL,
                 position_ms INTEGER NOT NULL CHECK (position_ms >= 0)
             );
             CREATE INDEX idx_music_tracks
             ON media_items(liked, liked_at_ms DESC, updated_at_ms DESC, id)
             WHERE universe = 'music' AND kind = 'track';
             CREATE INDEX idx_music_directory
             ON media_items(kind, title COLLATE NOCASE, title, artist_text COLLATE NOCASE, artist_text, id)
             WHERE universe = 'music' AND kind IN ('album', 'artist');
             CREATE INDEX idx_music_directory_liked
             ON media_items(kind, title COLLATE NOCASE, title, artist_text COLLATE NOCASE, artist_text, id)
             WHERE universe = 'music' AND kind IN ('album', 'artist') AND liked = 1;
             CREATE INDEX idx_music_tracks_album
             ON media_items(album_id, disc_number IS NULL, disc_number, track_number IS NULL, track_number, title COLLATE NOCASE, title, id)
             WHERE universe = 'music' AND kind = 'track' AND album_id IS NOT NULL;
             CREATE INDEX idx_provider_refs_media_plugin_role
             ON provider_refs(media_id, plugin_id, role);",
        )
        .unwrap();
        conn.pragma_update(None, "user_version", 5).unwrap();

        let non_artists = [
            (
                "track-alpha",
                "Alpha Track",
                Universe::Music,
                MediaKind::Track,
            ),
            (
                "album-beta",
                "Beta Album",
                Universe::Music,
                MediaKind::Album,
            ),
            (
                "playlist-gamma",
                "Gamma Playlist",
                Universe::Music,
                MediaKind::Playlist,
            ),
            (
                "movie-delta",
                "Delta Movie",
                Universe::Video,
                MediaKind::Movie,
            ),
            (
                "book-epsilon",
                "Epsilon Book",
                Universe::Books,
                MediaKind::Book,
            ),
        ];
        let total_artists = TITLE_BUCKET_BACKFILL_BATCH_SIZE + 5;
        let mut expected_updated_artists = 0usize;

        {
            let tx = conn.transaction().unwrap();
            for (id, title, universe, kind) in non_artists {
                let mut item = sample_track(title, "Someone", universe, kind);
                item.id = MediaId(id.into());
                insert_pre_v6_media_item(&tx, &item);
            }

            let letters = [
                "Alpha", "Bravo", "Charlie", "Delta", "Echo", "Foxtrot", "Golf", "Hotel", "India",
                "Juliet", "Kilo", "Lima", "Mike", "November", "Oscar", "Papa", "Quebec", "Romeo",
                "Sierra", "Tango", "Uniform", "Victor", "Whiskey", "X-Ray", "Yankee", "Zulu",
            ];
            for idx in 0..total_artists {
                let (id, title, attach_catalog) = if idx == 0 {
                    (String::new(), "Édith Piaf".to_string(), true)
                } else if idx == 1 {
                    ("art-hash-batch1".to_string(), "21 Savage".to_string(), true)
                } else if idx + 1 == TITLE_BUCKET_BACKFILL_BATCH_SIZE {
                    ("art-boundary".to_string(), "Ça plane".to_string(), true)
                } else if idx == TITLE_BUCKET_BACKFILL_BATCH_SIZE {
                    ("art-batch2-z".to_string(), "Željko".to_string(), true)
                } else if idx == TITLE_BUCKET_BACKFILL_BATCH_SIZE + 1 {
                    ("art-batch2-o".to_string(), "Œdipe".to_string(), false)
                } else if idx == TITLE_BUCKET_BACKFILL_BATCH_SIZE + 2 {
                    ("art-batch2-hash".to_string(), "音楽".to_string(), true)
                } else if idx == TITLE_BUCKET_BACKFILL_BATCH_SIZE + 3 {
                    ("art-batch2-a".to_string(), "alpha".to_string(), false)
                } else if idx == TITLE_BUCKET_BACKFILL_BATCH_SIZE + 4 {
                    ("art-batch2-s".to_string(), "Święty".to_string(), false)
                } else {
                    (
                        format!("art-{idx:04}"),
                        format!("{} {idx}", letters[idx % letters.len()]),
                        false,
                    )
                };
                if artist_index_bucket(&title) != '#' {
                    expected_updated_artists += 1;
                }
                let mut item = sample_track(&title, "", Universe::Music, MediaKind::Artist);
                item.id = MediaId(id);
                insert_pre_v6_media_item(&tx, &item);
                if attach_catalog {
                    attach_provider_ref_conn(
                        &tx,
                        &ProviderRef {
                            media_id: item.id,
                            plugin_id: "local".into(),
                            role: RefRole::Catalog,
                            provider_item_id: format!(r#"["artist","{title}",null]"#),
                            pinned_by_user: false,
                            extra_json: None,
                            updated_at_ms: 10,
                        },
                        false,
                    )
                    .unwrap();
                }
            }
            tx.commit().unwrap();
        }

        conn.execute_batch(
            "CREATE TABLE media_update_audit (media_id TEXT NOT NULL, kind TEXT NOT NULL);
             CREATE TRIGGER audit_media_updates AFTER UPDATE ON media_items BEGIN
                 INSERT INTO media_update_audit(media_id, kind) VALUES (new.id, new.kind);
             END;",
        )
        .unwrap();

        let store = LibraryStore::init_connection(conn, false).unwrap();

        {
            let conn = store.lock();
            let version: i32 = conn
                .pragma_query_value(None, "user_version", |row| row.get(0))
                .unwrap();
            assert_eq!(version, SCHEMA_VERSION);

            // Non-artist rows must remain '#' and never fire UPDATE / FTS triggers.
            for (id, _, _, _) in non_artists {
                let bucket: String = conn
                    .query_row(
                        "SELECT title_bucket FROM media_items WHERE id = ?1",
                        [id],
                        |row| row.get(0),
                    )
                    .unwrap();
                assert_eq!(bucket, "#", "non-artist {id} must keep '#' title_bucket");
            }
            let non_artist_updates: i64 = conn
                .query_row(
                    "SELECT COUNT(*) FROM media_update_audit WHERE kind != 'artist'",
                    [],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(non_artist_updates, 0);

            // All >1 batch music artists (including empty string ID) get accurate buckets,
            // and '#' artists incur zero redundant UPDATEs.
            let mut stmt = conn
                .prepare(
                    "SELECT id, title, title_bucket
                     FROM media_items
                     WHERE universe = 'music' AND kind = 'artist'",
                )
                .unwrap();
            let artists: Vec<(String, String, String)> = stmt
                .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
                .unwrap()
                .collect::<Result<Vec<_>, _>>()
                .unwrap();
            assert_eq!(artists.len(), total_artists);
            assert!(
                artists.iter().any(|(id, title, bucket)| id.is_empty()
                    && title == "Édith Piaf"
                    && bucket == "E"),
                "empty-string ID music artist must be backfilled"
            );
            for (id, title, bucket) in &artists {
                let expected = artist_index_bucket(title).to_string();
                assert_eq!(
                    bucket, &expected,
                    "artist {id:?} ({title:?}) bucket mismatch"
                );
            }

            let total_updates: usize = conn
                .query_row("SELECT COUNT(*) FROM media_update_audit", [], |row| {
                    row.get::<_, i64>(0)
                })
                .unwrap()
                .try_into()
                .unwrap();
            assert_eq!(total_updates, expected_updated_artists);
            let distinct_updated: usize = conn
                .query_row(
                    "SELECT COUNT(DISTINCT media_id) FROM media_update_audit",
                    [],
                    |row| row.get::<_, i64>(0),
                )
                .unwrap()
                .try_into()
                .unwrap();
            assert_eq!(distinct_updated, expected_updated_artists);
            let hash_artist_updates: i64 = conn
                .query_row(
                    "SELECT COUNT(*) FROM media_update_audit
                     WHERE media_id IN ('art-hash-batch1', 'art-batch2-hash')",
                    [],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(hash_artist_updates, 0);

            // Verify keyset backfill plan seeks idx_media_items_universe_kind with no temp sort.
            let plan: Vec<String> = conn
                .prepare(
                    "EXPLAIN QUERY PLAN
                     SELECT rowid, title
                     FROM media_items
                     WHERE universe = 'music' AND kind = 'artist' AND rowid > ?1
                     ORDER BY rowid ASC
                     LIMIT ?2",
                )
                .unwrap()
                .query_map(params![10i64, 512i64], |r| r.get::<_, String>(3))
                .unwrap()
                .collect::<Result<Vec<_>, _>>()
                .unwrap();
            assert!(
                plan.iter().any(|p| p
                    .contains("idx_media_items_universe_kind (universe=? AND kind=? AND rowid>?)")),
                "unexpected backfill query plan: {plan:?}"
            );
            assert!(
                !plan.iter().any(|p| p.contains("TEMP B-TREE")),
                "unexpected temp sort in backfill query plan: {plan:?}"
            );

            // Re-running backfill repairs stale artist buckets (including -> '#') across batches
            // without touching already-accurate artists or non-artist rows.
            conn.execute(
                "UPDATE media_items SET title_bucket = 'Z' WHERE id = 'art-hash-batch1'",
                [],
            )
            .unwrap();
            conn.execute(
                "UPDATE media_items SET title_bucket = '#' WHERE id = 'art-batch2-z'",
                [],
            )
            .unwrap();
            conn.execute("DELETE FROM media_update_audit", []).unwrap();
            backfill_music_artist_title_buckets(&conn, TITLE_BUCKET_BACKFILL_BATCH_SIZE).unwrap();
            let repaired_ids: Vec<String> = conn
                .prepare("SELECT media_id FROM media_update_audit ORDER BY media_id ASC")
                .unwrap()
                .query_map([], |row| row.get(0))
                .unwrap()
                .collect::<Result<Vec<_>, _>>()
                .unwrap();
            assert_eq!(repaired_ids, vec!["art-batch2-z", "art-hash-batch1"]);
            let repaired_hash: String = conn
                .query_row(
                    "SELECT title_bucket FROM media_items WHERE id = 'art-hash-batch1'",
                    [],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(repaired_hash, "#");
            let repaired_z: String = conn
                .query_row(
                    "SELECT title_bucket FROM media_items WHERE id = 'art-batch2-z'",
                    [],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(repaired_z, "Z");
        }

        // Catalog-attached artists across batch 1 (including empty ID) and batch 2 are indexed.
        assert_eq!(
            store
                .music_artist_page("E", false, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| (a.id.0, a.title))
                .collect::<Vec<_>>(),
            vec![(String::new(), "Édith Piaf".to_string())]
        );
        assert_eq!(
            store
                .music_artist_page("C", false, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.title)
                .collect::<Vec<_>>(),
            vec!["Ça plane"]
        );
        assert_eq!(
            store
                .music_artist_page("Z", false, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.title)
                .collect::<Vec<_>>(),
            vec!["Željko"]
        );
        assert_eq!(
            store
                .music_artist_page("#", false, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.title)
                .collect::<Vec<_>>(),
            vec!["21 Savage", "音楽"]
        );

        // Upserting non-artists stores '#' on insert and title update; music artists compute & update buckets.
        let mut new_track = sample_track("Zebra Song", "Artist", Universe::Music, MediaKind::Track);
        new_track.id = MediaId("upsert-track".into());
        store.upsert_media_item(&new_track).unwrap();
        new_track.title = "Omega Song".into();
        store.upsert_media_item(&new_track).unwrap();

        let mut new_movie = sample_track("Matrix", "", Universe::Video, MediaKind::Movie);
        new_movie.id = MediaId("upsert-movie".into());
        store.upsert_media_item(&new_movie).unwrap();

        let mut new_artist = sample_track("Björk", "", Universe::Music, MediaKind::Artist);
        new_artist.id = MediaId("upsert-artist".into());
        store.upsert_media_item(&new_artist).unwrap();
        {
            let conn = store.lock();
            for id in ["upsert-track", "upsert-movie"] {
                let bucket: String = conn
                    .query_row(
                        "SELECT title_bucket FROM media_items WHERE id = ?1",
                        [id],
                        |row| row.get(0),
                    )
                    .unwrap();
                assert_eq!(bucket, "#", "upserted non-artist {id} must store '#'");
            }
            let artist_bucket: String = conn
                .query_row(
                    "SELECT title_bucket FROM media_items WHERE id = 'upsert-artist'",
                    [],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(artist_bucket, "B");
        }

        new_artist.title = "99 Luftballons".into();
        store.upsert_media_item(&new_artist).unwrap();
        let artist_bucket: String = store
            .lock()
            .query_row(
                "SELECT title_bucket FROM media_items WHERE id = 'upsert-artist'",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(artist_bucket, "#");
    }

    #[test]
    fn music_artist_index_and_page_cover_diacritics_favorites_deep_letters_isolation_and_plans() {
        let store = LibraryStore::open_in_memory().unwrap();
        let music = Universe::Music;

        assert!(store.music_artist_index(false).unwrap().is_empty());
        assert!(store.music_artist_index(true).unwrap().is_empty());
        assert!(
            store
                .music_artist_page("A", false, 0, 10)
                .unwrap()
                .is_empty()
        );

        // Remote, unattached, album, and non-music rows must never leak into artist index/pages.
        let remote_artist = store
            .ingest_provider_item(
                "remote",
                "rem-art-q",
                false,
                sample_track("Queen", "", music, MediaKind::Artist),
            )
            .unwrap();
        store.set_liked(&remote_artist.id, true, 1).unwrap();
        let unattached = sample_track("Unattached", "", music, MediaKind::Artist);
        store.upsert_media_item(&unattached).unwrap();
        store.set_liked(&unattached.id, true, 2).unwrap();
        let movie = sample_track("Matrix", "Director", Universe::Video, MediaKind::Movie);
        store.upsert_media_item(&movie).unwrap();

        assert!(store.music_artist_index(false).unwrap().is_empty());
        assert!(store.music_artist_index(true).unwrap().is_empty());

        // Seed >100 'A' artists so deep letters ('Z', '#') and accented letters live far past page 1.
        for idx in (0..103).rev() {
            let mut track = sample_track(
                &format!("Song A {idx:03}"),
                &format!("Artist {idx:03}"),
                music,
                MediaKind::Track,
            );
            track.album = Some("Bulk Album".into());
            store
                .ingest_audio_import(&format!("/a/{idx:03}"), None, track)
                .unwrap();
        }
        for (path, artist) in [
            ("/acc/a", "Àlex"),
            ("/acc/ae", "Æon"),
            ("/acc/c", "Çağıl"),
            ("/acc/e1", "Édith Piaf"),
            ("/acc/e2", "Enya"),
            ("/acc/o", "Œdipus"),
            ("/deep/z1", "Zoe"),
            ("/deep/z2", "Željko"),
            ("/hash/1", "21 Savage"),
            ("/hash/2", "ßeta"),
            ("/hash/3", "音楽"),
        ] {
            let track = sample_track("Cut", artist, music, MediaKind::Track);
            store.ingest_audio_import(path, None, track).unwrap();
        }

        // Duplicate local catalog ref on an existing artist must not duplicate bucket rows.
        let edith = store
            .music_artist_page("E", false, 0, 10)
            .unwrap()
            .into_iter()
            .find(|a| a.title == "Édith Piaf")
            .unwrap();
        store
            .attach_provider_ref(&ProviderRef {
                media_id: edith.id.clone(),
                plugin_id: "local".into(),
                role: RefRole::Catalog,
                provider_item_id: r#"["artist","Édith Piaf","extra"]"#.into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 50,
            })
            .unwrap();

        assert_eq!(
            store.music_artist_index(false).unwrap(),
            vec!["A", "C", "E", "O", "Z", "#"]
        );
        assert!(store.music_artist_index(true).unwrap().is_empty());

        // Paginating bucket 'A' covers >100 artists stably (103 ASCII + 2 accented = 105).
        let a_p1 = store.music_artist_page("A", false, 0, 100).unwrap();
        let a_p2 = store.music_artist_page("A", false, 100, 100).unwrap();
        assert_eq!(a_p1.len(), 100);
        assert_eq!(a_p2.len(), 5);
        assert!(
            store
                .music_artist_page("A", false, 105, 100)
                .unwrap()
                .is_empty()
        );
        assert_eq!(a_p1[0].title, "Artist 000");
        assert_eq!(a_p2[3].title, "Àlex");
        assert_eq!(a_p2[4].title, "Æon");

        // Accented, deep letter, and '#' buckets resolve directly without scanning earlier pages.
        assert_eq!(
            store
                .music_artist_page("E", false, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.title)
                .collect::<Vec<_>>(),
            vec!["Enya", "Édith Piaf"]
        );
        assert_eq!(
            store
                .music_artist_page("C", false, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.title)
                .collect::<Vec<_>>(),
            vec!["Çağıl"]
        );
        assert_eq!(
            store
                .music_artist_page("O", false, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.title)
                .collect::<Vec<_>>(),
            vec!["Œdipus"]
        );
        assert_eq!(
            store
                .music_artist_page("Z", false, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.title)
                .collect::<Vec<_>>(),
            vec!["Zoe", "Željko"]
        );
        assert_eq!(
            store
                .music_artist_page("#", false, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.title)
                .collect::<Vec<_>>(),
            vec!["21 Savage", "ßeta", "音楽"]
        );
        assert!(
            store
                .music_artist_page("Q", false, 0, 10)
                .unwrap()
                .is_empty()
        );

        // Favorites scope exposes only buckets with liked local artists.
        let zeljko = store
            .music_artist_page("Z", false, 0, 10)
            .unwrap()
            .into_iter()
            .find(|a| a.title == "Željko")
            .unwrap();
        let japan = store
            .music_artist_page("#", false, 0, 10)
            .unwrap()
            .into_iter()
            .find(|a| a.title == "音楽")
            .unwrap();
        store.set_liked(&edith.id, true, 100).unwrap();
        store.set_liked(&zeljko.id, true, 101).unwrap();
        store.set_liked(&japan.id, true, 102).unwrap();

        assert_eq!(store.music_artist_index(true).unwrap(), vec!["E", "Z", "#"]);
        assert_eq!(
            store
                .music_artist_page("E", true, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.id)
                .collect::<Vec<_>>(),
            vec![edith.id.clone()]
        );
        assert_eq!(
            store
                .music_artist_page("Z", true, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.id)
                .collect::<Vec<_>>(),
            vec![zeljko.id.clone()]
        );
        assert_eq!(
            store
                .music_artist_page("#", true, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.id)
                .collect::<Vec<_>>(),
            vec![japan.id.clone()]
        );
        assert!(
            store
                .music_artist_page("A", true, 0, 10)
                .unwrap()
                .is_empty()
        );

        // Updating an artist's title updates title_bucket atomically.
        let mut renamed = zeljko.clone();
        renamed.title = "Milo".into();
        renamed.updated_at_ms = 200;
        store.upsert_media_item(&renamed).unwrap();
        assert_eq!(store.music_artist_index(true).unwrap(), vec!["E", "M", "#"]);
        assert!(
            store
                .music_artist_page("Z", true, 0, 10)
                .unwrap()
                .is_empty()
        );
        assert_eq!(
            store
                .music_artist_page("M", true, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.id)
                .collect::<Vec<_>>(),
            vec![zeljko.id.clone()]
        );

        // Invalid bucket values and limits return CoreError::InvalidInput.
        for bad_bucket in ["", "a", "AB", "É", "1", " ", " A", "A "] {
            assert!(
                matches!(
                    store.music_artist_page(bad_bucket, false, 0, 10),
                    Err(CoreError::InvalidInput(_))
                ),
                "expected InvalidInput for bucket {bad_bucket:?}"
            );
        }
        for bad_limit in [0, 101] {
            assert!(matches!(
                store.music_artist_page("A", false, 0, bad_limit),
                Err(CoreError::InvalidInput(_))
            ));
        }

        // Verify query plans use dedicated bucket partial indexes with no full table scan or temp sort.
        let explain = |sql: &str, bucket: Option<&str>| -> Vec<String> {
            let conn = store.lock();
            let mut stmt = conn.prepare(&format!("EXPLAIN QUERY PLAN {sql}")).unwrap();
            let mapper = |r: &rusqlite::Row<'_>| r.get::<_, String>(3);
            if let Some(b) = bucket {
                stmt.query_map(params![b, 10i64, 0i64], mapper)
                    .unwrap()
                    .collect::<Result<Vec<_>, _>>()
                    .unwrap()
            } else {
                stmt.query_map([], mapper)
                    .unwrap()
                    .collect::<Result<Vec<_>, _>>()
                    .unwrap()
            }
        };
        let index_plan = explain(
            "WITH buckets(pos, bucket) AS (
                 VALUES (0,'A'),(1,'B'),(2,'C'),(3,'D'),(4,'E'),(5,'F'),(6,'G'),(7,'H'),
                        (8,'I'),(9,'J'),(10,'K'),(11,'L'),(12,'M'),(13,'N'),(14,'O'),(15,'P'),
                        (16,'Q'),(17,'R'),(18,'S'),(19,'T'),(20,'U'),(21,'V'),(22,'W'),(23,'X'),
                        (24,'Y'),(25,'Z'),(26,'#')
             )
             SELECT b.bucket FROM buckets b
             WHERE EXISTS (
                 SELECT 1 FROM media_items m INDEXED BY idx_music_artists_bucket
                 WHERE m.universe = 'music' AND m.kind = 'artist'
                   AND m.title_bucket = b.bucket
                   AND EXISTS (
                       SELECT 1 FROM provider_refs r
                       WHERE r.media_id = m.id AND r.plugin_id = 'local' AND r.role = 'catalog'
                   )
             )
             ORDER BY b.pos ASC",
            None,
        );
        assert!(
            index_plan
                .iter()
                .any(|p| p.contains("idx_music_artists_bucket (title_bucket=?)")),
            "unexpected artist index plan: {index_plan:?}"
        );
        let index_liked_plan = explain(
            "WITH buckets(pos, bucket) AS (
                 VALUES (0,'A'),(1,'B'),(2,'C'),(3,'D'),(4,'E'),(5,'F'),(6,'G'),(7,'H'),
                        (8,'I'),(9,'J'),(10,'K'),(11,'L'),(12,'M'),(13,'N'),(14,'O'),(15,'P'),
                        (16,'Q'),(17,'R'),(18,'S'),(19,'T'),(20,'U'),(21,'V'),(22,'W'),(23,'X'),
                        (24,'Y'),(25,'Z'),(26,'#')
             )
             SELECT b.bucket FROM buckets b
             WHERE EXISTS (
                 SELECT 1 FROM media_items m INDEXED BY idx_music_artists_bucket_liked
                 WHERE m.universe = 'music' AND m.kind = 'artist' AND m.liked = 1
                   AND m.title_bucket = b.bucket
                   AND EXISTS (
                       SELECT 1 FROM provider_refs r
                       WHERE r.media_id = m.id AND r.plugin_id = 'local' AND r.role = 'catalog'
                   )
             )
             ORDER BY b.pos ASC",
            None,
        );
        assert!(
            index_liked_plan
                .iter()
                .any(|p| p.contains("idx_music_artists_bucket_liked (title_bucket=?)")),
            "unexpected liked artist index plan: {index_liked_plan:?}"
        );
        let page_plan = explain(
            "SELECT m.id FROM media_items m INDEXED BY idx_music_artists_bucket
             WHERE m.universe = 'music' AND m.kind = 'artist'
               AND m.title_bucket = ?1
               AND EXISTS (
                   SELECT 1 FROM provider_refs r
                   WHERE r.media_id = m.id AND r.plugin_id = 'local' AND r.role = 'catalog'
               )
             ORDER BY m.title COLLATE NOCASE ASC, m.title ASC,
                      m.artist_text COLLATE NOCASE ASC, m.artist_text ASC, m.id ASC
             LIMIT ?2 OFFSET ?3",
            Some("Z"),
        );
        assert!(
            page_plan
                .iter()
                .any(|p| p.contains("idx_music_artists_bucket")),
            "unexpected artist page plan: {page_plan:?}"
        );
        assert!(
            !page_plan.iter().any(|p| p.contains("TEMP B-TREE")),
            "unexpected temp sort in artist page plan: {page_plan:?}"
        );
        let page_liked_plan = explain(
            "SELECT m.id FROM media_items m INDEXED BY idx_music_artists_bucket_liked
             WHERE m.universe = 'music' AND m.kind = 'artist' AND m.liked = 1
               AND m.title_bucket = ?1
               AND EXISTS (
                   SELECT 1 FROM provider_refs r
                   WHERE r.media_id = m.id AND r.plugin_id = 'local' AND r.role = 'catalog'
               )
             ORDER BY m.title COLLATE NOCASE ASC, m.title ASC,
                      m.artist_text COLLATE NOCASE ASC, m.artist_text ASC, m.id ASC
             LIMIT ?2 OFFSET ?3",
            Some("E"),
        );
        assert!(
            page_liked_plan
                .iter()
                .any(|p| p.contains("idx_music_artists_bucket_liked")),
            "unexpected liked artist page plan: {page_liked_plan:?}"
        );
        assert!(
            !page_liked_plan.iter().any(|p| p.contains("TEMP B-TREE")),
            "unexpected temp sort in liked artist page plan: {page_liked_plan:?}"
        );
    }

    #[test]
    fn music_discs_disc_page_and_shuffle_disc_cover_multidisc_beyond_page_one_exclusion_isolation_and_plans()
     {
        let store = LibraryStore::open_in_memory().unwrap();
        let music = Universe::Music;

        let import = |path: &str,
                      title: &str,
                      performer: &str,
                      album: Option<&str>,
                      album_artist: Option<&str>,
                      disc: Option<u32>,
                      track_no: Option<u32>| {
            let mut item = sample_track(title, performer, music, MediaKind::Track);
            item.album = album.map(str::to_owned);
            item.disc_number = disc;
            item.track_number = track_no;
            store.ingest_audio_import(path, album_artist, item).unwrap()
        };

        // Multi-disc album with >100 tracks on disc 1, plus disc 2, disc 10, and unnumbered tracks.
        let mut d1_ids = Vec::new();
        for idx in (1..=105u32).rev() {
            let t = import(
                &format!("/box/d1-{idx:03}"),
                &format!("Disc1 Track {idx:03}"),
                "Orchestra",
                Some("Box Set"),
                Some("Orchestra"),
                Some(1),
                Some(idx),
            );
            d1_ids.push((idx, t.id));
        }
        d1_ids.sort_by_key(|(idx, _)| *idx);
        let box_album = MediaId(
            store
                .get_media_item(&d1_ids[0].1)
                .unwrap()
                .unwrap()
                .album_id
                .unwrap(),
        );
        let d2_t1 = import(
            "/box/d2-1",
            "Disc2 First",
            "Orchestra",
            Some("Box Set"),
            Some("Orchestra"),
            Some(2),
            Some(1),
        );
        let d2_t2 = import(
            "/box/d2-2",
            "Disc2 Second",
            "Guest",
            Some("Box Set"),
            Some("Orchestra"),
            Some(2),
            Some(2),
        );
        let d10_only = import(
            "/box/d10-1",
            "Disc10 Solo",
            "Orchestra",
            Some("Box Set"),
            Some("Orchestra"),
            Some(10),
            Some(1),
        );
        let unnumbered_none = import(
            "/box/un-b",
            "Bonus B",
            "Orchestra",
            Some("Box Set"),
            Some("Orchestra"),
            None,
            Some(2),
        );
        // Manually upserted disc_number = Some(0) with local file ref also maps to unnumbered disc 0.
        let mut unnumbered_zero = sample_track("Bonus A", "Orchestra", music, MediaKind::Track);
        unnumbered_zero.album = Some("Box Set".into());
        unnumbered_zero.album_id = Some(box_album.0.clone());
        unnumbered_zero.disc_number = Some(0);
        unnumbered_zero.track_number = Some(1);
        let unnumbered_zero = store
            .ingest_local_file_item("/box/un-a", unnumbered_zero)
            .unwrap();

        // Single-disc and unnumbered-only albums.
        let single_disc_track = import(
            "/single/1",
            "Only Disc",
            "Solo",
            Some("Single Disc"),
            Some("Solo"),
            Some(1),
            Some(1),
        );
        let single_disc_album = MediaId(single_disc_track.album_id.clone().unwrap());
        let untagged_only_track = import(
            "/untagged/1",
            "No Disc Tag",
            "Solo",
            Some("Untagged Album"),
            Some("Solo"),
            None,
            Some(1),
        );
        let untagged_only_album = MediaId(untagged_only_track.album_id.clone().unwrap());

        // Source isolation: remote track on disc 3 attached to box_album must never appear.
        let mut remote_d3 = sample_track("Remote D3", "Orchestra", music, MediaKind::Track);
        remote_d3.album = Some("Box Set".into());
        remote_d3.album_id = Some(box_album.0.clone());
        remote_d3.disc_number = Some(3);
        remote_d3.track_number = Some(1);
        store
            .ingest_provider_item("remote", "rem-box-d3", true, remote_d3)
            .unwrap();
        let remote_album = store
            .ingest_provider_item(
                "remote",
                "rem-alb-disc",
                false,
                sample_track("Remote Album", "Orchestra", music, MediaKind::Album),
            )
            .unwrap();
        let unattached_album = sample_track("Unattached", "Orchestra", music, MediaKind::Album);
        store.upsert_media_item(&unattached_album).unwrap();
        let movie = sample_track("Film", "Director", Universe::Video, MediaKind::Movie);
        store.upsert_media_item(&movie).unwrap();
        let orchestra = store
            .music_directory(true, false, 0, 20)
            .unwrap()
            .into_iter()
            .find(|a| a.title == "Orchestra")
            .unwrap()
            .id;

        // First page of unfiltered music_detail only sees disc 1, yet music_discs returns all discs sorted with 0 last.
        assert_eq!(store.music_detail(&box_album, 0, 100).unwrap().len(), 100);
        assert_eq!(store.music_discs(&box_album).unwrap(), vec![1, 2, 10, 0]);
        assert_eq!(store.music_discs(&single_disc_album).unwrap(), vec![1]);
        assert_eq!(store.music_discs(&untagged_only_album).unwrap(), vec![0]);

        // Paginating disc 1 beyond page 1.
        let d1_p1 = store.music_disc_page(&box_album, 1, 0, 100).unwrap();
        let d1_p2 = store.music_disc_page(&box_album, 1, 100, 100).unwrap();
        assert_eq!(d1_p1.len(), 100);
        assert_eq!(d1_p2.len(), 5);
        assert!(
            store
                .music_disc_page(&box_album, 1, 105, 100)
                .unwrap()
                .is_empty()
        );
        assert_eq!(d1_p1[0].id, d1_ids[0].1);
        assert_eq!(d1_p2[4].id, d1_ids[104].1);

        // Direct disc 2, disc 10, and unnumbered disc 0 pages.
        assert_eq!(
            store
                .music_disc_page(&box_album, 2, 0, 10)
                .unwrap()
                .into_iter()
                .map(|t| t.id)
                .collect::<Vec<_>>(),
            vec![d2_t1.id.clone(), d2_t2.id.clone()]
        );
        assert_eq!(
            store
                .music_disc_page(&box_album, 10, 0, 10)
                .unwrap()
                .into_iter()
                .map(|t| t.id)
                .collect::<Vec<_>>(),
            vec![d10_only.id.clone()]
        );
        assert_eq!(
            store
                .music_disc_page(&box_album, 0, 0, 10)
                .unwrap()
                .into_iter()
                .map(|t| t.id)
                .collect::<Vec<_>>(),
            vec![unnumbered_zero.id.clone(), unnumbered_none.id.clone()]
        );
        // Remote disc 3 and absent disc 99 yield empty.
        assert!(
            store
                .music_disc_page(&box_album, 3, 0, 10)
                .unwrap()
                .is_empty()
        );
        assert!(
            store
                .music_disc_page(&box_album, 99, 0, 10)
                .unwrap()
                .is_empty()
        );

        // shuffle_disc scopes strictly to the requested disc and honors excluded.
        assert_eq!(
            store
                .shuffle_disc(&box_album, 2, Some(&d2_t1.id.0))
                .unwrap()
                .unwrap()
                .id,
            d2_t2.id
        );
        assert_eq!(
            store
                .shuffle_disc(&box_album, 2, Some(&d2_t2.id.0))
                .unwrap()
                .unwrap()
                .id,
            d2_t1.id
        );
        // Sole track on disc 10: excluding it returns None even though other discs have tracks.
        assert_eq!(
            store
                .shuffle_disc(&box_album, 10, Some(&d2_t1.id.0))
                .unwrap()
                .unwrap()
                .id,
            d10_only.id
        );
        assert!(
            store
                .shuffle_disc(&box_album, 10, Some(&d10_only.id.0))
                .unwrap()
                .is_none()
        );
        // Unnumbered disc 0 shuffle excludes currently playing and picks the other unnumbered track.
        assert_eq!(
            store
                .shuffle_disc(&box_album, 0, Some(&unnumbered_none.id.0))
                .unwrap()
                .unwrap()
                .id,
            unnumbered_zero.id
        );
        assert_eq!(
            store
                .shuffle_disc(&box_album, 0, Some(&unnumbered_zero.id.0))
                .unwrap()
                .unwrap()
                .id,
            unnumbered_none.id
        );
        // Absent or remote-only disc yields None.
        assert!(store.shuffle_disc(&box_album, 3, None).unwrap().is_none());
        assert!(store.shuffle_disc(&box_album, 99, None).unwrap().is_none());

        // Non-album, remote, unattached, track, non-music, and missing parent IDs yield empty/None.
        for bad in [
            &orchestra,
            &remote_album.id,
            &unattached_album.id,
            &d2_t1.id,
            &movie.id,
            &MediaId("missing".into()),
            &MediaId(String::new()),
        ] {
            assert!(store.music_discs(bad).unwrap().is_empty());
            assert!(store.music_disc_page(bad, 1, 0, 10).unwrap().is_empty());
            assert!(store.shuffle_disc(bad, 1, None).unwrap().is_none());
        }

        // Invalid page limits return CoreError::InvalidInput regardless of parent validity.
        for bad_limit in [0, 101] {
            assert!(matches!(
                store.music_disc_page(&box_album, 1, 0, bad_limit),
                Err(CoreError::InvalidInput(_))
            ));
            assert!(matches!(
                store.music_disc_page(&MediaId("missing".into()), 1, 0, bad_limit),
                Err(CoreError::InvalidInput(_))
            ));
        }

        // Verify query plans use idx_music_tracks_album without full table scans.
        let conn = store.lock();
        let discs_plan: Vec<String> = conn
            .prepare(concat!(
                "EXPLAIN QUERY PLAN SELECT disc FROM (
                     SELECT DISTINCT CASE
                         WHEN t.disc_number IS NOT NULL AND t.disc_number > 0 THEN t.disc_number
                         ELSE 0
                     END AS disc
                     FROM media_items t INDEXED BY idx_music_tracks_album
                     WHERE t.universe = 'music' AND t.kind = 'track'
                       AND t.album_id IS NOT NULL AND t.album_id = ?1
                       AND ",
                local_track_ref_sql!(),
                " ) ORDER BY disc = 0 ASC, disc ASC",
            ))
            .unwrap()
            .query_map(params![box_album.as_str()], |r| r.get::<_, String>(3))
            .unwrap()
            .collect::<Result<Vec<_>, _>>()
            .unwrap();
        assert!(
            discs_plan
                .iter()
                .any(|p| p.contains("idx_music_tracks_album (album_id=?)")),
            "unexpected music_discs plan: {discs_plan:?}"
        );

        let disc_page_plan: Vec<String> = conn
            .prepare(concat!(
                "EXPLAIN QUERY PLAN SELECT t.id
                 FROM media_items t INDEXED BY idx_music_tracks_album
                 WHERE t.universe = 'music' AND t.kind = 'track'
                   AND t.album_id IS NOT NULL AND t.album_id = ?1
                   AND (t.disc_number IS NULL) = 0 AND t.disc_number = ?2
                   AND ",
                local_track_ref_sql!(),
                " ORDER BY t.track_number IS NULL ASC, t.track_number ASC,
                          t.title COLLATE NOCASE ASC, t.title ASC, t.id ASC
                  LIMIT ?3 OFFSET ?4",
            ))
            .unwrap()
            .query_map(params![box_album.as_str(), 2i64, 10i64, 0i64], |r| {
                r.get::<_, String>(3)
            })
            .unwrap()
            .collect::<Result<Vec<_>, _>>()
            .unwrap();
        assert!(
            disc_page_plan
                .iter()
                .any(|p| p.contains("idx_music_tracks_album")),
            "unexpected music_disc_page plan: {disc_page_plan:?}"
        );
        assert!(
            !disc_page_plan.iter().any(|p| p.contains("TEMP B-TREE")),
            "unexpected temp sort in music_disc_page plan: {disc_page_plan:?}"
        );

        let disc_zero_plan: Vec<String> = conn
            .prepare(concat!(
                "EXPLAIN QUERY PLAN SELECT t.id
                 FROM media_items t INDEXED BY idx_music_tracks_album
                 WHERE t.universe = 'music' AND t.kind = 'track'
                   AND t.album_id IS NOT NULL AND t.album_id = ?1
                   AND (t.disc_number IS NULL OR t.disc_number <= 0)
                   AND ",
                local_track_ref_sql!(),
                " ORDER BY t.track_number IS NULL ASC, t.track_number ASC,
                          t.title COLLATE NOCASE ASC, t.title ASC, t.id ASC
                  LIMIT ?2 OFFSET ?3",
            ))
            .unwrap()
            .query_map(params![box_album.as_str(), 10i64, 0i64], |r| {
                r.get::<_, String>(3)
            })
            .unwrap()
            .collect::<Result<Vec<_>, _>>()
            .unwrap();
        assert!(
            disc_zero_plan
                .iter()
                .any(|p| p.contains("idx_music_tracks_album")),
            "unexpected disc 0 page plan: {disc_zero_plan:?}"
        );

        let shuffle_disc_plan: Vec<String> = conn
            .prepare(concat!(
                "EXPLAIN QUERY PLAN SELECT t.id
                 FROM media_items t INDEXED BY idx_music_tracks_album
                 WHERE t.universe = 'music' AND t.kind = 'track'
                   AND t.album_id IS NOT NULL AND t.album_id = ?1
                   AND (t.disc_number IS NULL) = 0 AND t.disc_number = ?2
                   AND t.id IS NOT ?3
                   AND ",
                local_track_ref_sql!(),
                " ORDER BY RANDOM() LIMIT 1",
            ))
            .unwrap()
            .query_map(params![box_album.as_str(), 2i64, d2_t1.id.as_str()], |r| {
                r.get::<_, String>(3)
            })
            .unwrap()
            .collect::<Result<Vec<_>, _>>()
            .unwrap();
        assert!(
            shuffle_disc_plan
                .iter()
                .any(|p| p.contains("idx_music_tracks_album")),
            "unexpected shuffle_disc plan: {shuffle_disc_plan:?}"
        );
    }

    fn playlist_edit(action: PlaylistAction) -> PlaylistEdit {
        PlaylistEdit {
            action,
            id: None,
            version: None,
            title: None,
            track_id: None,
            position: None,
            target: None,
        }
    }

    fn raw_collection_rows(store: &LibraryStore, collection_id: &str) -> Vec<(i64, String, i64)> {
        let conn = store.lock();
        let mut stmt = conn
            .prepare(
                "SELECT position, media_id, added_at_ms
                 FROM collection_items
                 WHERE collection_id = ?1
                 ORDER BY position ASC",
            )
            .unwrap();
        stmt.query_map(params![collection_id], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })
        .unwrap()
        .collect::<Result<Vec<_>, _>>()
        .unwrap()
    }

    #[test]
    fn migrating_v6_backfills_collection_cas_versions_and_triggers() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(SCHEMA_V1_SQL).unwrap();
        conn.execute_batch(
            "CREATE TABLE pending_download_removals (local_path TEXT PRIMARY KEY NOT NULL);
             CREATE TABLE playback_session (
                 id INTEGER PRIMARY KEY CHECK (id = 1),
                 queue_json TEXT NOT NULL,
                 position_ms INTEGER NOT NULL CHECK (position_ms >= 0)
             );
             ALTER TABLE media_items ADD COLUMN title_bucket TEXT NOT NULL DEFAULT '#';",
        )
        .unwrap();
        conn.pragma_update(None, "user_version", 6).unwrap();

        let track = sample_track("Migrated Song", "Artist", Universe::Music, MediaKind::Track);
        insert_pre_v6_media_item(&conn, &track);
        conn.execute(
            "INSERT INTO collections (id, universe, kind, title, created_at_ms, updated_at_ms)
             VALUES ('legacy-pl', 'music', 'playlist', 'Legacy Mix', 10, 20)",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO collection_items (collection_id, media_id, position, added_at_ms)
             VALUES ('legacy-pl', ?1, 7, 15)",
            params![track.id.as_str()],
        )
        .unwrap();

        let store = LibraryStore::init_connection(conn, false).unwrap();
        let version: i32 = store
            .lock()
            .pragma_query_value(None, "user_version", |row| row.get(0))
            .unwrap();
        assert_eq!(version, SCHEMA_VERSION);

        let page = store
            .music_playlist_page("legacy-pl", 0, 10)
            .unwrap()
            .expect("migrated playlist should be readable");
        assert_eq!(page.playlist.title, "Legacy Mix");
        assert_eq!(page.playlist.count, 1);
        assert_eq!(page.playlist.cover_id.as_deref(), Some(track.id.as_str()));
        assert!(!page.playlist.version.is_empty());
        assert_eq!(page.tracks.len(), 1);

        let v1 = page.playlist.version;
        let renamed = store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some("legacy-pl".into()),
                    version: Some(v1.clone()),
                    title: Some("  Migrated Renamed  ".into()),
                    ..playlist_edit(PlaylistAction::Rename)
                },
                20,
            )
            .unwrap();
        assert!(!renamed.stale);
        assert_eq!(renamed.id.as_deref(), Some("legacy-pl"));

        // Reusing pre-rename version after same-timestamp rename is rejected atomically.
        let stale = store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some("legacy-pl".into()),
                    version: Some(v1),
                    title: Some("Stale".into()),
                    ..playlist_edit(PlaylistAction::Rename)
                },
                20,
            )
            .unwrap();
        assert!(stale.stale);
        assert!(stale.id.is_none());
        assert_eq!(
            store
                .music_playlist_page("legacy-pl", 0, 10)
                .unwrap()
                .unwrap()
                .playlist
                .title,
            "Migrated Renamed"
        );
    }

    #[test]
    fn music_playlist_duplicate_move_remove_preserves_added_at_ms_and_gaps() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = sample_track("Alpha", "A", Universe::Music, MediaKind::Track);
        let t2 = sample_track("Beta", "B", Universe::Music, MediaKind::Track);
        let t3 = sample_track("Gamma", "C", Universe::Music, MediaKind::Track);
        for item in [&t1, &t2, &t3] {
            store.upsert_media_item(item).unwrap();
        }

        let created = store
            .edit_music_playlist(
                PlaylistEdit {
                    title: Some("  Road Trip  ".into()),
                    ..playlist_edit(PlaylistAction::Create)
                },
                100,
            )
            .unwrap();
        assert!(!created.stale);
        let pl_id = created.id.expect("create returns playlist id");

        // Seed sparse positions (gaps) with duplicate t1 and distinct added_at_ms.
        {
            let conn = store.lock();
            for (pos, id, added) in [
                (10i64, t1.id.as_str(), 101i64),
                (25, t2.id.as_str(), 202),
                (40, t1.id.as_str(), 303),
                (90, t3.id.as_str(), 404),
            ] {
                conn.execute(
                    "INSERT INTO collection_items (collection_id, media_id, position, added_at_ms)
                     VALUES (?1, ?2, ?3, ?4)",
                    params![&pl_id, id, pos, added],
                )
                .unwrap();
            }
        }

        // Forward move: 0 -> final index 2.
        // [t1@101, t2@202, t1@303, t3@404] -> [t2@202, t1@303, t1@101, t3@404]
        let v = store
            .music_playlist_page(&pl_id, 0, 10)
            .unwrap()
            .unwrap()
            .playlist
            .version;
        let res = store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some(pl_id.clone()),
                    version: Some(v),
                    position: Some(0),
                    target: Some(2),
                    ..playlist_edit(PlaylistAction::Move)
                },
                150,
            )
            .unwrap();
        assert!(!res.stale);
        assert_eq!(res.id.as_deref(), Some(pl_id.as_str()));
        assert_eq!(
            raw_collection_rows(&store, &pl_id),
            vec![
                (10, t2.id.0.clone(), 202),
                (25, t1.id.0.clone(), 303),
                (40, t1.id.0.clone(), 101),
                (90, t3.id.0.clone(), 404),
            ]
        );
        let page = store.music_playlist_page(&pl_id, 0, 10).unwrap().unwrap();
        assert_eq!(page.playlist.cover_id.as_deref(), Some(t2.id.as_str()));
        assert_eq!(page.playlist.count, 4);

        // Backward move: 3 -> final index 1.
        // [t2@202, t1@303, t1@101, t3@404] -> [t2@202, t3@404, t1@303, t1@101]
        let res = store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some(pl_id.clone()),
                    version: Some(page.playlist.version),
                    position: Some(3),
                    target: Some(1),
                    ..playlist_edit(PlaylistAction::Move)
                },
                150,
            )
            .unwrap();
        assert!(!res.stale);
        assert_eq!(
            raw_collection_rows(&store, &pl_id),
            vec![
                (10, t2.id.0.clone(), 202),
                (25, t3.id.0.clone(), 404),
                (40, t1.id.0.clone(), 303),
                (90, t1.id.0.clone(), 101),
            ]
        );

        // No-op move 1 -> 1 succeeds and leaves order, added_at_ms, and gaps intact.
        let v = store
            .music_playlist_page(&pl_id, 0, 10)
            .unwrap()
            .unwrap()
            .playlist
            .version;
        let noop = store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some(pl_id.clone()),
                    version: Some(v.clone()),
                    position: Some(1),
                    target: Some(1),
                    ..playlist_edit(PlaylistAction::Move)
                },
                160,
            )
            .unwrap();
        assert!(!noop.stale);
        assert!(!noop.mutated);
        assert_eq!(noop.id.as_deref(), Some(pl_id.as_str()));

        // Remove only the first duplicate of t1 (ordered index 2 = t1@303 at db_pos 40).
        let removed = store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some(pl_id.clone()),
                    version: Some(v),
                    position: Some(2),
                    ..playlist_edit(PlaylistAction::Remove)
                },
                170,
            )
            .unwrap();
        assert!(!removed.stale);
        assert_eq!(
            raw_collection_rows(&store, &pl_id),
            vec![
                (10, t2.id.0.clone(), 202),
                (25, t3.id.0.clone(), 404),
                (90, t1.id.0.clone(), 101),
            ]
        );
        assert!(store.music_playlist_member(&pl_id, &t1.id).unwrap());

        // Append duplicate t2 -> placed at MAX(position)+1 = 91, preserving gaps.
        let v = store
            .music_playlist_page(&pl_id, 0, 10)
            .unwrap()
            .unwrap()
            .playlist
            .version;
        let appended = store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some(pl_id.clone()),
                    version: Some(v),
                    track_id: Some(t2.id.0.clone()),
                    ..playlist_edit(PlaylistAction::Append)
                },
                505,
            )
            .unwrap();
        assert!(!appended.stale);
        assert_eq!(
            raw_collection_rows(&store, &pl_id),
            vec![
                (10, t2.id.0.clone(), 202),
                (25, t3.id.0.clone(), 404),
                (90, t1.id.0.clone(), 101),
                (91, t2.id.0.clone(), 505),
            ]
        );

        // Removing the remaining t1 occurrence (ordered index 2) clears membership for t1.
        let v = store
            .music_playlist_page(&pl_id, 0, 10)
            .unwrap()
            .unwrap()
            .playlist
            .version;
        store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some(pl_id.clone()),
                    version: Some(v),
                    position: Some(2),
                    ..playlist_edit(PlaylistAction::Remove)
                },
                510,
            )
            .unwrap();
        assert!(!store.music_playlist_member(&pl_id, &t1.id).unwrap());
        assert!(store.music_playlist_member(&pl_id, &t2.id).unwrap());

        // Delete returns the deleted ID and removes the playlist.
        let v = store
            .music_playlist_page(&pl_id, 0, 10)
            .unwrap()
            .unwrap()
            .playlist
            .version;
        let deleted = store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some(pl_id.clone()),
                    version: Some(v),
                    ..playlist_edit(PlaylistAction::Delete)
                },
                520,
            )
            .unwrap();
        assert!(!deleted.stale);
        assert_eq!(deleted.id.as_deref(), Some(pl_id.as_str()));
        assert!(store.music_playlist_page(&pl_id, 0, 10).unwrap().is_none());
    }

    #[test]
    fn music_playlist_cas_rejects_legacy_writes_cascades_backup_aba_and_same_timestamp() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = sample_track("One", "A", Universe::Music, MediaKind::Track);
        let t2 = sample_track("Two", "B", Universe::Music, MediaKind::Track);
        let unrelated = sample_track("Other", "C", Universe::Music, MediaKind::Track);
        for item in [&t1, &t2, &unrelated] {
            store.upsert_media_item(item).unwrap();
        }

        let pl_id = store
            .edit_music_playlist(
                PlaylistEdit {
                    title: Some("CAS Mix".into()),
                    ..playlist_edit(PlaylistAction::Create)
                },
                1_000,
            )
            .unwrap()
            .id
            .unwrap();

        let version_of = |s: &LibraryStore| {
            s.music_playlist_page(&pl_id, 0, 10)
                .unwrap()
                .unwrap()
                .playlist
                .version
        };

        // 1. Same-timestamp edit_music_playlist invalidates previous version.
        let v0 = version_of(&store);
        let r = store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some(pl_id.clone()),
                    version: Some(v0.clone()),
                    track_id: Some(t1.id.0.clone()),
                    ..playlist_edit(PlaylistAction::Append)
                },
                1_000,
            )
            .unwrap();
        assert!(!r.stale);
        assert!(
            store
                .edit_music_playlist(
                    PlaylistEdit {
                        id: Some(pl_id.clone()),
                        version: Some(v0),
                        title: Some("Old".into()),
                        ..playlist_edit(PlaylistAction::Rename)
                    },
                    1_000,
                )
                .unwrap()
                .stale
        );

        // 2. Legacy rename_collection with identical title & timestamp invalidates CAS.
        let v1 = version_of(&store);
        assert!(store.rename_collection(&pl_id, "CAS Mix", 1_000).unwrap());
        assert!(
            store
                .edit_music_playlist(
                    PlaylistEdit {
                        id: Some(pl_id.clone()),
                        version: Some(v1),
                        title: Some("Blocked".into()),
                        ..playlist_edit(PlaylistAction::Rename)
                    },
                    1_000,
                )
                .unwrap()
                .stale
        );

        // 3. Legacy upsert_collection with identical fields & timestamp invalidates CAS.
        let v2 = version_of(&store);
        store
            .upsert_collection(&Collection {
                id: pl_id.clone(),
                universe: Universe::Music,
                kind: CollectionKind::Playlist,
                title: "CAS Mix".into(),
                description: None,
                artwork_url: None,
                created_at_ms: 1_000,
                updated_at_ms: 1_000,
            })
            .unwrap();
        assert!(
            store
                .edit_music_playlist(
                    PlaylistEdit {
                        id: Some(pl_id.clone()),
                        version: Some(v2),
                        title: Some("Blocked".into()),
                        ..playlist_edit(PlaylistAction::Rename)
                    },
                    1_000,
                )
                .unwrap()
                .stale
        );

        // 4. Legacy add_to_collection with same timestamp invalidates CAS.
        let v3 = version_of(&store);
        store.add_to_collection(&pl_id, &t2.id, 1_000).unwrap();
        assert!(
            store
                .edit_music_playlist(
                    PlaylistEdit {
                        id: Some(pl_id.clone()),
                        version: Some(v3),
                        position: Some(0),
                        ..playlist_edit(PlaylistAction::Remove)
                    },
                    1_000,
                )
                .unwrap()
                .stale
        );

        // 5. Legacy remove_from_collection with same timestamp invalidates CAS.
        let v4 = version_of(&store);
        assert!(store.remove_from_collection(&pl_id, 1, 1_000).unwrap());
        assert!(
            store
                .edit_music_playlist(
                    PlaylistEdit {
                        id: Some(pl_id.clone()),
                        version: Some(v4),
                        title: Some("Blocked".into()),
                        ..playlist_edit(PlaylistAction::Rename)
                    },
                    1_000,
                )
                .unwrap()
                .stale
        );

        // 6. Deleting an unrelated track or liking a member track does NOT stale the playlist.
        let v5 = version_of(&store);
        assert!(store.delete_media_item(&unrelated.id).unwrap());
        assert!(store.set_liked(&t1.id, true, 1_050).unwrap());
        assert_eq!(version_of(&store), v5);

        // 7. Deleting a track inside the playlist (ON DELETE CASCADE) invalidates CAS.
        assert!(store.delete_media_item(&t1.id).unwrap());
        assert!(
            store
                .edit_music_playlist(
                    PlaylistEdit {
                        id: Some(pl_id.clone()),
                        version: Some(v5),
                        title: Some("Blocked after cascade".into()),
                        ..playlist_edit(PlaylistAction::Rename)
                    },
                    1_100,
                )
                .unwrap()
                .stale
        );
        let after_cascade = store.music_playlist_page(&pl_id, 0, 10).unwrap().unwrap();
        assert_eq!(after_cascade.playlist.count, 0);
        assert!(after_cascade.playlist.cover_id.is_none());

        // 8. Backup import touching an existing playlist (even same updated_at_ms) invalidates CAS.
        let v6 = after_cascade.playlist.version;
        let mut backup: BackupDocument =
            serde_json::from_str(&store.export_backup_json(1_200).unwrap()).unwrap();
        let backup_col = backup
            .collections
            .iter_mut()
            .find(|c| c.id == pl_id)
            .unwrap();
        backup_col.title = "From Backup".into();
        let backup_json = serde_json::to_string(&backup).unwrap();
        store.import_backup_json(&backup_json).unwrap();
        assert!(
            store
                .edit_music_playlist(
                    PlaylistEdit {
                        id: Some(pl_id.clone()),
                        version: Some(v6),
                        title: Some("Blocked after backup".into()),
                        ..playlist_edit(PlaylistAction::Rename)
                    },
                    1_200,
                )
                .unwrap()
                .stale
        );
        assert_eq!(
            store
                .music_playlist_page(&pl_id, 0, 10)
                .unwrap()
                .unwrap()
                .playlist
                .title,
            "From Backup"
        );

        // 9. Delete + recreate with the SAME ID (ABA) generates a fresh version and rejects old CAS.
        let v7 = version_of(&store);
        assert!(store.delete_collection(&pl_id).unwrap());
        store
            .upsert_collection(&Collection {
                id: pl_id.clone(),
                universe: Universe::Music,
                kind: CollectionKind::Playlist,
                title: "Recreated".into(),
                description: None,
                artwork_url: None,
                created_at_ms: 1_000,
                updated_at_ms: 1_000,
            })
            .unwrap();
        assert_ne!(version_of(&store), v7);
        assert!(
            store
                .edit_music_playlist(
                    PlaylistEdit {
                        id: Some(pl_id.clone()),
                        version: Some(v7),
                        title: Some("Blocked ABA".into()),
                        ..playlist_edit(PlaylistAction::Rename)
                    },
                    1_300,
                )
                .unwrap()
                .stale
        );
    }

    #[test]
    fn music_playlist_isolation_validation_paging_and_shuffle() {
        let store = LibraryStore::open_in_memory().unwrap();
        let movie = sample_track("Film", "Dir", Universe::Video, MediaKind::Movie);
        let book = sample_track("Novel", "Auth", Universe::Books, MediaKind::Book);
        let album = sample_track("LP", "Band", Universe::Music, MediaKind::Album);
        let artist = sample_track("Band", "", Universe::Music, MediaKind::Artist);
        for item in [&movie, &book, &album, &artist] {
            store.upsert_media_item(item).unwrap();
        }

        // Non-music and non-playlist collections must stay invisible and immutable.
        for (id, universe, kind) in [
            ("vid-pl", Universe::Video, CollectionKind::Playlist),
            ("book-rl", Universe::Books, CollectionKind::ReadingList),
            ("mus-alb", Universe::Music, CollectionKind::Album),
            ("mus-wf", Universe::Music, CollectionKind::WatchedFolder),
        ] {
            store
                .upsert_collection(&Collection {
                    id: id.into(),
                    universe,
                    kind,
                    title: id.into(),
                    description: None,
                    artwork_url: None,
                    created_at_ms: 10,
                    updated_at_ms: 10,
                })
                .unwrap();
        }

        // Create 105 Music tracks (unliked and liked, no local ref needed) and 105 Music playlists.
        let mut tracks = Vec::new();
        for i in 0..105 {
            let mut t = sample_track(
                &format!("Track {i:03}"),
                "Artist",
                Universe::Music,
                MediaKind::Track,
            );
            t.liked = i % 2 == 0;
            t.liked_at_ms = t.liked.then_some(i as i64);
            store.upsert_media_item(&t).unwrap();
            tracks.push(t);
        }

        let mut playlist_ids = Vec::new();
        for i in 0..105 {
            let id = store
                .edit_music_playlist(
                    PlaylistEdit {
                        title: Some(format!("Playlist {i:03}")),
                        ..playlist_edit(PlaylistAction::Create)
                    },
                    1_000 + i as i64,
                )
                .unwrap()
                .id
                .unwrap();
            playlist_ids.push(id);
        }

        // Directory paging covers >100 playlists and excludes non-music/non-playlist collections.
        let p0 = store.music_playlists(0, 100).unwrap();
        let p1 = store.music_playlists(100, 100).unwrap();
        assert_eq!(p0.len(), 100);
        assert_eq!(p1.len(), 5);
        assert!(
            p0.iter()
                .chain(&p1)
                .all(|p| !matches!(p.id.as_str(), "vid-pl" | "book-rl" | "mus-alb" | "mus-wf"))
        );

        // Candidates paging covers all 105 saved music tracks (liked + unliked) and excludes non-tracks.
        let c0 = store.music_playlist_candidates(0, 100).unwrap();
        let c1 = store.music_playlist_candidates(100, 100).unwrap();
        assert_eq!(c0.len(), 100);
        assert_eq!(c1.len(), 5);
        assert!(
            c0.iter()
                .chain(&c1)
                .all(|m| m.universe == Universe::Music && m.kind == MediaKind::Track)
        );
        assert_eq!(c0[0].title, "Track 000");
        assert_eq!(c1[4].title, "Track 104");

        // Overview remains untouched by playlists.
        let overview = store.music_page(0, 1).unwrap().overview.unwrap();
        assert_eq!(overview.saved_tracks, 105);
        assert_eq!(overview.liked_tracks, 53);

        // Isolated collections cannot be read, checked, shuffled, or edited.
        for foreign in ["vid-pl", "book-rl", "mus-alb", "mus-wf"] {
            assert!(store.music_playlist_page(foreign, 0, 10).unwrap().is_none());
            assert!(!store.music_playlist_member(foreign, &tracks[0].id).unwrap());
            assert!(store.shuffle_playlist(foreign, None).unwrap().is_none());
            let foreign_ver: String = store
                .lock()
                .query_row(
                    "SELECT cas_version FROM collections WHERE id = ?1",
                    [foreign],
                    |row| row.get(0),
                )
                .unwrap();
            let res = store
                .edit_music_playlist(
                    PlaylistEdit {
                        id: Some(foreign.into()),
                        version: Some(foreign_ver),
                        title: Some("Hijack".into()),
                        ..playlist_edit(PlaylistAction::Rename)
                    },
                    9_999,
                )
                .unwrap();
            assert!(res.stale);
        }

        // Validation: blank title, missing version, wrong track kind, out-of-range page limits.
        for blank in [None, Some(""), Some("   \t\n ")] {
            assert!(matches!(
                store.edit_music_playlist(
                    PlaylistEdit {
                        title: blank.map(str::to_owned),
                        ..playlist_edit(PlaylistAction::Create)
                    },
                    2_000,
                ),
                Err(CoreError::InvalidInput(_))
            ));
        }
        let target_pl = &playlist_ids[0];
        for action in [
            PlaylistAction::Rename,
            PlaylistAction::Append,
            PlaylistAction::Remove,
            PlaylistAction::Move,
            PlaylistAction::Delete,
        ] {
            for missing_ver in [None, Some("".into()), Some("   ".into())] {
                assert!(matches!(
                    store.edit_music_playlist(
                        PlaylistEdit {
                            action,
                            id: Some(target_pl.clone()),
                            version: missing_ver,
                            title: Some("Valid".into()),
                            track_id: Some(tracks[0].id.0.clone()),
                            position: Some(0),
                            target: Some(0),
                        },
                        2_000,
                    ),
                    Err(CoreError::InvalidInput(_))
                ));
            }
        }
        for bad_limit in [0, 101] {
            assert!(matches!(
                store.music_playlists(0, bad_limit),
                Err(CoreError::InvalidInput(_))
            ));
            assert!(matches!(
                store.music_playlist_page(target_pl, 0, bad_limit),
                Err(CoreError::InvalidInput(_))
            ));
            assert!(matches!(
                store.music_playlist_candidates(0, bad_limit),
                Err(CoreError::InvalidInput(_))
            ));
        }

        // Reject appending non-Music/non-Track and missing media IDs.
        let v = store
            .music_playlist_page(target_pl, 0, 10)
            .unwrap()
            .unwrap()
            .playlist
            .version;
        for non_track in [&movie.id, &book.id, &album.id, &artist.id] {
            assert!(matches!(
                store.edit_music_playlist(
                    PlaylistEdit {
                        id: Some(target_pl.clone()),
                        version: Some(v.clone()),
                        track_id: Some(non_track.0.clone()),
                        ..playlist_edit(PlaylistAction::Append)
                    },
                    2_000,
                ),
                Err(CoreError::InvalidInput(_))
            ));
        }
        assert!(matches!(
            store.edit_music_playlist(
                PlaylistEdit {
                    id: Some(target_pl.clone()),
                    version: Some(v.clone()),
                    track_id: Some("missing-track".into()),
                    ..playlist_edit(PlaylistAction::Append)
                },
                2_000,
            ),
            Err(CoreError::NotFound(_))
        ));

        // Legacy non-track rows inside a Music playlist are filtered from count, cover, tracks,
        // membership, and shuffle; shuffle reaches across >100-track pages and excludes duplicates.
        store
            .add_to_collection(target_pl, &movie.id, 2_000)
            .unwrap();
        for _ in 0..101 {
            let ver = store
                .music_playlist_page(target_pl, 0, 1)
                .unwrap()
                .unwrap()
                .playlist
                .version;
            store
                .edit_music_playlist(
                    PlaylistEdit {
                        id: Some(target_pl.clone()),
                        version: Some(ver),
                        track_id: Some(tracks[0].id.0.clone()),
                        ..playlist_edit(PlaylistAction::Append)
                    },
                    2_010,
                )
                .unwrap();
        }
        assert!(
            store
                .shuffle_playlist(target_pl, Some(tracks[0].id.as_str()))
                .unwrap()
                .is_none()
        );
        let ver = store
            .music_playlist_page(target_pl, 0, 1)
            .unwrap()
            .unwrap()
            .playlist
            .version;
        store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some(target_pl.clone()),
                    version: Some(ver),
                    track_id: Some(tracks[104].id.0.clone()),
                    ..playlist_edit(PlaylistAction::Append)
                },
                2_020,
            )
            .unwrap();

        let page0 = store
            .music_playlist_page(target_pl, 0, 100)
            .unwrap()
            .unwrap();
        let page1 = store
            .music_playlist_page(target_pl, 100, 100)
            .unwrap()
            .unwrap();
        assert_eq!(page0.playlist.count, 102);
        assert_eq!(page1.playlist.count, 102);
        assert_eq!(
            page0.playlist.cover_id.as_deref(),
            Some(tracks[0].id.as_str())
        );
        assert_eq!(
            page1.playlist.cover_id.as_deref(),
            Some(tracks[0].id.as_str())
        );
        assert_eq!(page0.tracks.len(), 100);
        assert_eq!(page1.tracks.len(), 2);
        assert_eq!(page1.tracks[1].id, tracks[104].id);
        assert!(!store.music_playlist_member(target_pl, &movie.id).unwrap());
        assert_eq!(
            store
                .shuffle_playlist(target_pl, Some(tracks[0].id.as_str()))
                .unwrap()
                .unwrap()
                .id,
            tracks[104].id
        );
    }

    #[test]
    fn music_playlist_concurrent_stale_race_and_reopen_on_disk() {
        let dir = std::env::temp_dir().join(format!("vehicoule-pl-race-{}", Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let db_path = dir.join("library.sqlite");

        struct DirGuard(std::path::PathBuf);
        impl Drop for DirGuard {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }
        let _cleanup = DirGuard(dir);

        let store_a = LibraryStore::open(&db_path).unwrap();
        let t1 = sample_track("Track A", "Art", Universe::Music, MediaKind::Track);
        let t2 = sample_track("Track B", "Art", Universe::Music, MediaKind::Track);
        store_a.upsert_media_item(&t1).unwrap();
        store_a.upsert_media_item(&t2).unwrap();

        let pl_id = store_a
            .edit_music_playlist(
                PlaylistEdit {
                    title: Some("Initial".into()),
                    ..playlist_edit(PlaylistAction::Create)
                },
                100,
            )
            .unwrap()
            .id
            .unwrap();
        for track in [&t1, &t2] {
            let v = store_a
                .music_playlist_page(&pl_id, 0, 10)
                .unwrap()
                .unwrap()
                .playlist
                .version;
            store_a
                .edit_music_playlist(
                    PlaylistEdit {
                        id: Some(pl_id.clone()),
                        version: Some(v),
                        track_id: Some(track.id.0.clone()),
                        ..playlist_edit(PlaylistAction::Append)
                    },
                    110,
                )
                .unwrap();
        }
        let persisted_version = store_a
            .music_playlist_page(&pl_id, 0, 10)
            .unwrap()
            .unwrap()
            .playlist
            .version;
        drop(store_a);

        // Reopen on two separate persistent connections and race two CAS edits with the same version.
        let conn_a = LibraryStore::open(&db_path).unwrap();
        let conn_b = LibraryStore::open(&db_path).unwrap();
        assert_eq!(
            conn_a
                .music_playlist_page(&pl_id, 0, 10)
                .unwrap()
                .unwrap()
                .playlist
                .version,
            persisted_version
        );

        let barrier = Arc::new(std::sync::Barrier::new(2));
        let b1 = Arc::clone(&barrier);
        let id1 = pl_id.clone();
        let v1 = persisted_version.clone();
        let h1 = std::thread::spawn(move || {
            b1.wait();
            conn_a
                .edit_music_playlist(
                    PlaylistEdit {
                        id: Some(id1),
                        version: Some(v1),
                        title: Some("Winner A".into()),
                        ..playlist_edit(PlaylistAction::Rename)
                    },
                    200,
                )
                .unwrap()
        });
        let b2 = Arc::clone(&barrier);
        let id2 = pl_id.clone();
        let v2 = persisted_version;
        let h2 = std::thread::spawn(move || {
            b2.wait();
            conn_b
                .edit_music_playlist(
                    PlaylistEdit {
                        id: Some(id2),
                        version: Some(v2),
                        position: Some(0),
                        target: Some(1),
                        ..playlist_edit(PlaylistAction::Move)
                    },
                    200,
                )
                .unwrap()
        });

        let r1 = h1.join().unwrap();
        let r2 = h2.join().unwrap();
        assert_ne!(
            r1.stale, r2.stale,
            "exactly one concurrent CAS edit must win: r1={r1:?}, r2={r2:?}"
        );

        let verify = LibraryStore::open(&db_path).unwrap();
        let final_page = verify.music_playlist_page(&pl_id, 0, 10).unwrap().unwrap();
        if !r1.stale {
            assert_eq!(r1.id.as_deref(), Some(pl_id.as_str()));
            assert!(r2.id.is_none());
            assert_eq!(final_page.playlist.title, "Winner A");
            assert_eq!(
                final_page
                    .tracks
                    .iter()
                    .map(|t| t.id.0.as_str())
                    .collect::<Vec<_>>(),
                vec![t1.id.as_str(), t2.id.as_str()]
            );
        } else {
            assert_eq!(r2.id.as_deref(), Some(pl_id.as_str()));
            assert!(r1.id.is_none());
            assert_eq!(final_page.playlist.title, "Initial");
            assert_eq!(
                final_page
                    .tracks
                    .iter()
                    .map(|t| t.id.0.as_str())
                    .collect::<Vec<_>>(),
                vec![t2.id.as_str(), t1.id.as_str()]
            );
        }
    }

    #[test]
    fn music_playlist_move_validates_bounds_noop_and_legacy_rows() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = sample_track("Alpha", "A", Universe::Music, MediaKind::Track);
        let t2 = sample_track("Beta", "B", Universe::Music, MediaKind::Track);
        let movie = sample_track("Film", "Dir", Universe::Video, MediaKind::Movie);
        for item in [&t1, &t2, &movie] {
            store.upsert_media_item(item).unwrap();
        }

        let pl_id = store
            .edit_music_playlist(
                PlaylistEdit {
                    title: Some("Bounds".into()),
                    ..playlist_edit(PlaylistAction::Create)
                },
                100,
            )
            .unwrap()
            .id
            .unwrap();

        let state_of = |s: &LibraryStore| -> (String, i64) {
            let ver = s
                .music_playlist_page(&pl_id, 0, 10)
                .unwrap()
                .unwrap()
                .playlist
                .version;
            let updated_at_ms: i64 = s
                .lock()
                .query_row(
                    "SELECT updated_at_ms FROM collections WHERE id = ?1",
                    [&pl_id],
                    |row| row.get(0),
                )
                .unwrap();
            (ver, updated_at_ms)
        };

        // Empty playlist rejects invalid equal and huge indices without mutating version.
        let empty_state = state_of(&store);
        for (from, to) in [(0, 0), (u32::MAX, u32::MAX), (0, u32::MAX)] {
            assert!(matches!(
                store.edit_music_playlist(
                    PlaylistEdit {
                        id: Some(pl_id.clone()),
                        version: Some(empty_state.0.clone()),
                        position: Some(from),
                        target: Some(to),
                        ..playlist_edit(PlaylistAction::Move)
                    },
                    150,
                ),
                Err(CoreError::InvalidInput(_))
            ));
            assert_eq!(state_of(&store), empty_state);
        }

        // Seed 3 music tracks (duplicate t1 with distinct added_at_ms) + 1 interleaved legacy movie.
        let initial_rows = vec![
            (10i64, t1.id.0.clone(), 101i64),
            (15, movie.id.0.clone(), 150),
            (25, t2.id.0.clone(), 202),
            (40, t1.id.0.clone(), 303),
        ];
        {
            let conn = store.lock();
            for (pos, media_id, added) in &initial_rows {
                conn.execute(
                    "INSERT INTO collection_items (collection_id, media_id, position, added_at_ms)
                     VALUES (?1, ?2, ?3, ?4)",
                    params![&pl_id, media_id, pos, added],
                )
                .unwrap();
            }
        }

        // Valid no-op (1 -> 1) succeeds with mutated: false and keeps version/updated_at_ms/rows intact.
        let before_noop = state_of(&store);
        let noop = store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some(pl_id.clone()),
                    version: Some(before_noop.0.clone()),
                    position: Some(1),
                    target: Some(1),
                    ..playlist_edit(PlaylistAction::Move)
                },
                200,
            )
            .unwrap();
        assert_eq!(
            noop,
            PlaylistEditResult {
                stale: false,
                id: Some(pl_id.clone()),
                mutated: false,
            }
        );
        assert_eq!(state_of(&store), before_noop);
        assert_eq!(raw_collection_rows(&store, &pl_id), initial_rows);

        // Invalid equal (including boundary count=3 despite 4 raw rows) and huge unequal indices fail cleanly.
        for (from, to) in [
            (3, 3),
            (u32::MAX, u32::MAX),
            (0, 3),
            (3, 0),
            (0, u32::MAX),
            (u32::MAX, 0),
        ] {
            assert!(matches!(
                store.edit_music_playlist(
                    PlaylistEdit {
                        id: Some(pl_id.clone()),
                        version: Some(before_noop.0.clone()),
                        position: Some(from),
                        target: Some(to),
                        ..playlist_edit(PlaylistAction::Move)
                    },
                    250,
                ),
                Err(CoreError::InvalidInput(_))
            ));
            assert_eq!(state_of(&store), before_noop);
            assert_eq!(raw_collection_rows(&store, &pl_id), initial_rows);
        }

        // Forward move (0 -> 2) rotates only music tracks, leaving the interleaved legacy movie untouched.
        let moved = store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some(pl_id.clone()),
                    version: Some(before_noop.0.clone()),
                    position: Some(0),
                    target: Some(2),
                    ..playlist_edit(PlaylistAction::Move)
                },
                300,
            )
            .unwrap();
        assert!(moved.mutated && !moved.stale);
        assert_ne!(state_of(&store).0, before_noop.0);
        assert_eq!(
            raw_collection_rows(&store, &pl_id),
            vec![
                (10, t2.id.0.clone(), 202),
                (15, movie.id.0.clone(), 150),
                (25, t1.id.0.clone(), 303),
                (40, t1.id.0.clone(), 101),
            ]
        );

        // Backward move (2 -> 0) restores exact initial order and added_at_ms.
        let after_forward = state_of(&store);
        let moved_back = store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some(pl_id.clone()),
                    version: Some(after_forward.0),
                    position: Some(2),
                    target: Some(0),
                    ..playlist_edit(PlaylistAction::Move)
                },
                350,
            )
            .unwrap();
        assert!(moved_back.mutated && !moved_back.stale);
        assert_eq!(raw_collection_rows(&store, &pl_id), initial_rows);
    }

    fn local_track_fixture(
        title: &str,
        artist: &str,
        album: Option<&str>,
        now_ms: i64,
    ) -> MediaItem {
        MediaItem {
            id: MediaId::new(),
            universe: Universe::Music,
            kind: MediaKind::Track,
            title: title.into(),
            subtitle: None,
            artists: vec![artist.into()],
            album: album.map(str::to_owned),
            album_id: None,
            track_number: Some(1),
            disc_number: Some(1),
            duration_ms: Some(180_000),
            isrc: None,
            artwork_url: None,
            artwork_plugin_id: None,
            explicit: false,
            liked: false,
            liked_at_ms: None,
            created_at_ms: now_ms,
            updated_at_ms: now_ms,
        }
    }

    #[test]
    fn schema_v7_to_v8_migration_backfills_legacy_imports_and_backup_compat() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch("PRAGMA foreign_keys = ON;").unwrap();
        conn.execute_batch(SCHEMA_V1_SQL).unwrap();
        conn.execute_batch(
            "ALTER TABLE media_items ADD COLUMN title_bucket TEXT NOT NULL DEFAULT '#';
             ALTER TABLE collections ADD COLUMN version TEXT NOT NULL DEFAULT '';
             PRAGMA user_version = 7;",
        )
        .unwrap();

        let legacy_path =
            "/app/imports/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        let preview_path =
            "/app/imports/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
        let video_path =
            "/app/imports/cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc";

        conn.execute(
            "INSERT INTO media_items (
                 id, universe, kind, title, artists_json, album, duration_ms,
                 liked, liked_at_ms, created_at_ms, updated_at_ms, artist_text, title_bucket
             ) VALUES
             ('legacy-track', 'music', 'track', 'Legacy Single', '[\"Solo Artist\"]', 'Debut', 180000, 1, 500, 100, 100, 'Solo Artist', 'L'),
             ('preview-track', 'music', 'track', 'Debug Preview', '[\"Sample\"]', NULL, 90000, 0, NULL, 100, 100, 'Sample', 'D'),
             ('local-video', 'video', 'movie', 'Clip', '[]', NULL, 60000, 0, NULL, 100, 100, '', 'C')",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO provider_refs (
                 media_id, plugin_id, role, provider_item_id, pinned_by_user, updated_at_ms
             ) VALUES
             ('legacy-track', 'local', 'local_file', ?1, 1, 100),
             ('preview-track', 'local', 'local_file', ?2, 0, 100),
             ('local-video', 'local', 'local_file', ?3, 1, 100)",
            params![legacy_path, preview_path, video_path],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO collections (id, universe, kind, title, created_at_ms, updated_at_ms, version)
             VALUES ('pl-legacy', 'music', 'playlist', 'Roadtrip', 100, 100, 'v1')",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO collection_items (collection_id, media_id, position, added_at_ms)
             VALUES ('pl-legacy', 'legacy-track', 0, 100)",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO play_history (media_id, started_at_ms, played_ms, completed)
             VALUES ('legacy-track', 900, 180000, 1)",
            [],
        )
        .unwrap();

        let store = LibraryStore::init_connection(conn, false).unwrap();
        let version: i32 = store
            .lock()
            .pragma_query_value(None, "user_version", |row| row.get(0))
            .unwrap();
        assert_eq!(version, SCHEMA_VERSION);

        // Only legacy pinned Music track is backfilled as an individual local import.
        let individual = store.local_tracks(None, 0, 10).unwrap();
        assert_eq!(individual.len(), 1);
        assert_eq!(individual[0].id.0, "legacy-track");
        assert!(individual[0].liked);
        assert!(
            store
                .local_track_member(None, &MediaId("legacy-track".into()))
                .unwrap()
        );
        assert!(
            !store
                .local_track_member(None, &MediaId("preview-track".into()))
                .unwrap()
        );
        assert!(
            !store
                .local_track_member(None, &MediaId("local-video".into()))
                .unwrap()
        );

        // Later tracking a folder containing the same file keeps legacy track in BOTH views
        // and preserves its ID, like, history, and playlist membership.
        let (folder, mutated) = store
            .track_folder("content://tree/music", "Music", 200)
            .unwrap();
        assert!(mutated);
        let scan = store.begin_folder_scan(&folder.id).unwrap();
        let imported = store
            .ingest_folder_audio(
                &folder.id,
                &scan,
                "doc-legacy",
                "1000:1234",
                legacy_path,
                Some("Solo Artist"),
                local_track_fixture("Legacy Single", "Solo Artist", Some("Debut"), 250),
            )
            .unwrap();
        assert_eq!(imported.id.0, "legacy-track");
        assert!(imported.liked);
        assert!(
            store
                .finish_folder_scan(&folder.id, &scan, false, false, 260)
                .unwrap()
        );

        assert!(
            store
                .local_track_member(None, &MediaId("legacy-track".into()))
                .unwrap()
        );
        assert!(
            store
                .local_track_member(Some(&folder.id), &MediaId("legacy-track".into()))
                .unwrap()
        );
        assert!(store.heard_track(&MediaId("legacy-track".into())).unwrap());
        assert!(
            store
                .music_playlist_member("pl-legacy", &MediaId("legacy-track".into()))
                .unwrap()
        );

        // Existing v1 backup export/import stays portable (no SAF URI leaked) and restores pinned
        // local Music tracks cleanly into individual/retained local tracks.
        let backup = store.export_backup_json(300).unwrap();
        assert!(!backup.contains("content://tree/music"));
        let restored = LibraryStore::open_in_memory().unwrap();
        restored.import_backup_json(&backup).unwrap();
        assert!(restored.local_folders(0, 10).unwrap().is_empty());
        let restored_tracks = restored.local_tracks(None, 0, 10).unwrap();
        assert_eq!(restored_tracks.len(), 1);
        assert_eq!(restored_tracks[0].id.0, "legacy-track");
        assert!(restored_tracks[0].liked);
        assert!(
            restored
                .music_playlist_member("pl-legacy", &MediaId("legacy-track".into()))
                .unwrap()
        );
    }

    #[test]
    fn local_folders_lifecycle_fast_path_revocation_failure_overlap_and_orphans() {
        let store = LibraryStore::open_in_memory().unwrap();

        // Validation errors.
        for (uri, title) in [
            ("", "Music"),
            ("   ", "Music"),
            ("content://a", ""),
            ("content://a", "   "),
        ] {
            assert!(matches!(
                store.track_folder(uri, title, 10),
                Err(CoreError::InvalidInput(_))
            ));
        }
        assert!(matches!(
            store.begin_folder_scan("missing-folder"),
            Err(CoreError::NotFound(_))
        ));
        assert!(matches!(
            store.begin_folder_scan(""),
            Err(CoreError::InvalidInput(_))
        ));
        assert!(!store.stop_folder("missing-folder").unwrap());

        // Idempotent track_folder on same URI and title update.
        let (f1, mutated1) = store
            .track_folder("content://tree/albums", "  Albums  ", 100)
            .unwrap();
        assert!(mutated1);
        assert_eq!(f1.title, "Albums");
        assert_eq!(f1.count, 0);
        assert!(!f1.revoked && !f1.failed);

        let (f1_repeat, mutated_repeat) = store
            .track_folder("content://tree/albums", "Albums", 110)
            .unwrap();
        assert!(!mutated_repeat);
        assert_eq!(f1_repeat.id, f1.id);

        let (f1_renamed, mutated_rename) = store
            .track_folder("content://tree/albums", "Lossless Albums", 120)
            .unwrap();
        assert!(mutated_rename);
        assert_eq!(f1_renamed.id, f1.id);
        assert_eq!(f1_renamed.title, "Lossless Albums");

        let p1 = "/app/imports/1111111111111111111111111111111111111111111111111111111111111111";
        let p2 = "/app/imports/2222222222222222222222222222222222222222222222222222222222222222";
        let p3 = "/app/imports/3333333333333333333333333333333333333333333333333333333333333333";

        // Scan 1: two distinct tracks + duplicate document referencing p1.
        let scan1 = store.begin_folder_scan(&f1.id).unwrap();
        let t1 = store
            .ingest_folder_audio(
                &f1.id,
                &scan1,
                "doc-1",
                "100:5000",
                p1,
                Some("Band A"),
                local_track_fixture("Alpha", "Band A", Some("LP1"), 130),
            )
            .unwrap();
        let t1_dup = store
            .ingest_folder_audio(
                &f1.id,
                &scan1,
                "doc-1-copy",
                "100:5000",
                p1,
                Some("Band A"),
                local_track_fixture("Alpha", "Band A", Some("LP1"), 131),
            )
            .unwrap();
        assert_eq!(t1_dup.id, t1.id);
        let t2 = store
            .ingest_folder_audio(
                &f1.id,
                &scan1,
                "doc-2",
                "", // empty stamp stored intentionally to test empty-stamp reimport rule
                p2,
                Some("Band B"),
                local_track_fixture("Beta", "Band B", Some("LP2"), 132),
            )
            .unwrap();
        assert!(
            store
                .finish_folder_scan(&f1.id, &scan1, false, false, 140)
                .unwrap()
        );

        // Folder count deduplicates by media_id; folder tracks stay out of individual imports.
        let f1_after = store.local_folder(&f1.id).unwrap().unwrap();
        assert_eq!(f1_after.count, 2);
        let f1_tracks = store.local_tracks(Some(&f1.id), 0, 10).unwrap();
        assert_eq!(
            f1_tracks
                .iter()
                .map(|t| t.title.as_str())
                .collect::<Vec<_>>(),
            vec!["Alpha", "Beta"]
        );
        assert!(store.local_tracks(None, 0, 10).unwrap().is_empty());
        assert!(store.local_track_member(Some(&f1.id), &t1.id).unwrap());
        assert!(!store.local_track_member(None, &t1.id).unwrap());

        // Attach like, play history, and playlist entry to t1 to verify retention across disappearance.
        store.set_liked(&t1.id, true, 150).unwrap();
        store
            .record_play_history(&t1.id, 155, 180_000, true)
            .unwrap();
        let pl_id = store
            .edit_music_playlist(
                PlaylistEdit {
                    title: Some("Keepers".into()),
                    ..playlist_edit(PlaylistAction::Create)
                },
                160,
            )
            .unwrap()
            .id
            .unwrap();
        let pl_ver = store
            .music_playlist_page(&pl_id, 0, 10)
            .unwrap()
            .unwrap()
            .playlist
            .version;
        store
            .edit_music_playlist(
                PlaylistEdit {
                    id: Some(pl_id.clone()),
                    version: Some(pl_ver),
                    track_id: Some(t1.id.0.clone()),
                    ..playlist_edit(PlaylistAction::Append)
                },
                165,
            )
            .unwrap();

        // Scan 2: test unchanged metadata fast path, empty stamp, missing copy, changed stamp,
        // and partial scan failure (must NOT prune unseen documents).
        let scan2 = store.begin_folder_scan(&f1.id).unwrap();
        // Matching non-empty stamp with missing copy -> false.
        assert!(
            !store
                .touch_folder_document(&f1.id, &scan2, "doc-1", "100:5000", 170, |_| false)
                .unwrap()
        );
        // Changed stamp -> false.
        assert!(
            !store
                .touch_folder_document(&f1.id, &scan2, "doc-1", "101:5000", 170, |_| true)
                .unwrap()
        );
        // Matching non-empty stamp with complete copy -> true (marks seen).
        assert!(
            store
                .touch_folder_document(&f1.id, &scan2, "doc-1", "100:5000", 171, |p| p == p1)
                .unwrap()
        );
        // Empty stamp always returns false even when stored stamp is empty and copy exists.
        assert!(
            !store
                .touch_folder_document(&f1.id, &scan2, "doc-2", "", 172, |_| true)
                .unwrap()
        );
        // Partial failure leaves unseen docs intact and marks failed = true.
        assert!(
            store
                .finish_folder_scan(&f1.id, &scan2, false, true, 175)
                .unwrap()
        );
        let f1_failed = store.local_folder(&f1.id).unwrap().unwrap();
        assert!(f1_failed.failed && !f1_failed.revoked);
        assert_eq!(f1_failed.count, 2);

        // Scan 3: revocation preserves associations and marks revoked = true.
        let scan3 = store.begin_folder_scan(&f1.id).unwrap();
        assert!(
            store
                .finish_folder_scan(&f1.id, &scan3, true, false, 180)
                .unwrap()
        );
        let f1_revoked = store.local_folder(&f1.id).unwrap().unwrap();
        assert!(f1_revoked.revoked && !f1_revoked.failed);
        assert_eq!(f1_revoked.count, 2);

        // Recovery via track_folder clears revoked/failed without losing associations.
        let (f1_recovered, mutated_rec) = store
            .track_folder("content://tree/albums", "Lossless Albums", 185)
            .unwrap();
        assert!(mutated_rec);
        assert!(!f1_recovered.revoked && !f1_recovered.failed);
        assert_eq!(f1_recovered.count, 2);

        // Scan 4: clean rescan where doc-1-copy disappears, doc-1 stays, doc-2 disappears.
        let scan4 = store.begin_folder_scan(&f1.id).unwrap();
        assert!(
            store
                .touch_folder_document(&f1.id, &scan4, "doc-1", "100:5000", 190, |p| p == p1)
                .unwrap()
        );
        assert!(
            store
                .finish_folder_scan(&f1.id, &scan4, false, false, 195)
                .unwrap()
        );
        assert_eq!(store.local_folder(&f1.id).unwrap().unwrap().count, 1);
        assert!(store.local_track_member(Some(&f1.id), &t1.id).unwrap());
        assert!(!store.local_track_member(Some(&f1.id), &t2.id).unwrap());
        // Disappeared track t2 is retained as an orphan local copy accessible under None.
        assert!(store.local_track_member(None, &t2.id).unwrap());
        assert_eq!(
            store
                .local_tracks(None, 0, 10)
                .unwrap()
                .iter()
                .map(|t| t.id.clone())
                .collect::<Vec<_>>(),
            vec![t2.id.clone()]
        );

        // Overlap with explicit individual import (p3 imported individually, then seen in folder).
        let t3 = store
            .ingest_audio_import(
                p3,
                Some("Solo"),
                local_track_fixture("Gamma", "Solo", Some("EP"), 200),
            )
            .unwrap();
        assert!(store.local_track_member(None, &t3.id).unwrap());
        let scan5 = store.begin_folder_scan(&f1.id).unwrap();
        assert!(
            store
                .touch_folder_document(&f1.id, &scan5, "doc-1", "100:5000", 205, |_| true)
                .unwrap()
        );
        let t3_in_f1 = store
            .ingest_folder_audio(
                &f1.id,
                &scan5,
                "doc-3",
                "200:3000",
                p3,
                Some("Solo"),
                local_track_fixture("Gamma", "Solo", Some("EP"), 206),
            )
            .unwrap();
        assert_eq!(t3_in_f1.id, t3.id);
        assert!(
            store
                .finish_folder_scan(&f1.id, &scan5, false, false, 210)
                .unwrap()
        );
        // t3 appears in BOTH individual imports and folder f1.
        assert!(store.local_track_member(None, &t3.id).unwrap());
        assert!(store.local_track_member(Some(&f1.id), &t3.id).unwrap());

        // Overlap across two folders (f1 and f2 both contain t1).
        let (f2, _) = store
            .track_folder("content://tree/backup", "Backup", 220)
            .unwrap();
        let scan_f2 = store.begin_folder_scan(&f2.id).unwrap();
        let t1_in_f2 = store
            .ingest_folder_audio(
                &f2.id,
                &scan_f2,
                "doc-b1",
                "100:5000",
                p1,
                Some("Band A"),
                local_track_fixture("Alpha", "Band A", Some("LP1"), 225),
            )
            .unwrap();
        assert_eq!(t1_in_f2.id, t1.id);
        assert!(
            store
                .finish_folder_scan(&f2.id, &scan_f2, false, false, 230)
                .unwrap()
        );
        assert!(store.local_track_member(Some(&f1.id), &t1.id).unwrap());
        assert!(store.local_track_member(Some(&f2.id), &t1.id).unwrap());
        assert!(!store.local_track_member(None, &t1.id).unwrap());

        // Stopping f1 keeps t1 in f2 (still NOT in None), while t3 stays in None.
        assert!(store.stop_folder(&f1.id).unwrap());
        assert!(store.local_folder(&f1.id).unwrap().is_none());
        assert!(!store.local_track_member(Some(&f1.id), &t1.id).unwrap());
        assert!(store.local_track_member(Some(&f2.id), &t1.id).unwrap());
        assert!(!store.local_track_member(None, &t1.id).unwrap());
        assert!(store.local_track_member(None, &t3.id).unwrap());

        // Stopping f2 moves t1 to None (retained orphan copy) with like/history/playlist/album intact.
        assert!(store.stop_folder(&f2.id).unwrap());
        assert!(store.local_track_member(None, &t1.id).unwrap());
        let retained_t1 = store.get_media_item(&t1.id).unwrap().unwrap();
        assert!(retained_t1.liked);
        assert!(retained_t1.album_id.is_some());
        assert!(store.heard_track(&t1.id).unwrap());
        assert!(store.music_playlist_member(&pl_id, &t1.id).unwrap());
        assert_eq!(store.local_tracks(None, 0, 10).unwrap().len(), 3);
    }

    #[test]
    fn local_folders_paging_bounds_and_query_plans() {
        let store = LibraryStore::open_in_memory().unwrap();

        for bad_limit in [0, 101] {
            assert!(matches!(
                store.local_folders(0, bad_limit),
                Err(CoreError::InvalidInput(_))
            ));
            assert!(matches!(
                store.local_tracks(None, 0, bad_limit),
                Err(CoreError::InvalidInput(_))
            ));
            assert!(matches!(
                store.local_tracks(Some("any"), 0, bad_limit),
                Err(CoreError::InvalidInput(_))
            ));
        }

        // Seed 105 folders and 105 tracks (60 in folder 0, 45 individual).
        let mut first_folder_id = String::new();
        for i in 0..105u32 {
            let (folder, _) = store
                .track_folder(
                    &format!("content://tree/folder-{i:03}"),
                    &format!("Folder {i:03}"),
                    100 + i64::from(i),
                )
                .unwrap();
            if i == 0 {
                first_folder_id = folder.id;
            }
        }
        let scan = store.begin_folder_scan(&first_folder_id).unwrap();
        for i in 0..105u32 {
            let path = format!("/app/imports/{i:064x}");
            let title = format!("Track {i:03}");
            if i < 60 {
                store
                    .ingest_folder_audio(
                        &first_folder_id,
                        &scan,
                        &format!("doc-{i:03}"),
                        "1:1",
                        &path,
                        None,
                        local_track_fixture(&title, "Artist", None, 200 + i64::from(i)),
                    )
                    .unwrap();
            } else {
                store
                    .ingest_audio_import(
                        &path,
                        None,
                        local_track_fixture(&title, "Artist", None, 200 + i64::from(i)),
                    )
                    .unwrap();
            }
        }
        assert!(
            store
                .finish_folder_scan(&first_folder_id, &scan, false, false, 400)
                .unwrap()
        );

        let f_page1 = store.local_folders(0, 100).unwrap();
        let f_page2 = store.local_folders(100, 100).unwrap();
        assert_eq!(f_page1.len(), 100);
        assert_eq!(f_page2.len(), 5);
        assert_eq!(f_page1[0].title, "Folder 000");
        assert_eq!(f_page1[0].count, 60);
        assert_eq!(f_page2[4].title, "Folder 104");

        let t_folder_p1 = store.local_tracks(Some(&first_folder_id), 0, 40).unwrap();
        let t_folder_p2 = store.local_tracks(Some(&first_folder_id), 40, 40).unwrap();
        assert_eq!(t_folder_p1.len(), 40);
        assert_eq!(t_folder_p2.len(), 20);
        assert_eq!(t_folder_p1[0].title, "Track 000");
        assert_eq!(t_folder_p2[19].title, "Track 059");

        let t_indiv = store.local_tracks(None, 0, 100).unwrap();
        assert_eq!(t_indiv.len(), 45);
        assert_eq!(t_indiv[0].title, "Track 060");
        assert_eq!(t_indiv[44].title, "Track 104");

        // Verify EXPLAIN QUERY PLAN uses dedicated indexes with zero temporary B-tree sorts.
        let conn = store.lock();
        let explain_folders: Vec<String> = conn
            .prepare(
                "EXPLAIN QUERY PLAN
                 SELECT f.id, f.title, f.uri,
                        (SELECT COUNT(DISTINCT d.media_id)
                         FROM local_folder_documents d
                         INNER JOIN media_items m ON m.id = d.media_id
                         WHERE d.folder_id = f.id
                           AND m.universe = 'music'
                           AND m.kind = 'track'
                           AND EXISTS (
                               SELECT 1 FROM provider_refs r INDEXED BY idx_provider_refs_local_pinned
                               WHERE r.media_id = m.id
                                 AND r.plugin_id = 'local'
                                 AND r.role = 'local_file'
                                 AND r.pinned_by_user = 1
                           )),
                        f.revoked, f.failed
                 FROM local_folders f INDEXED BY idx_local_folders_title
                 ORDER BY f.title COLLATE NOCASE ASC, f.title ASC, f.id ASC
                 LIMIT ?1 OFFSET ?2",
            )
            .unwrap()
            .query_map(params![100i64, 0i64], |r| r.get(3))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        assert!(
            explain_folders
                .iter()
                .any(|p| p.contains("idx_local_folders_title")),
            "unexpected local_folders plan: {explain_folders:?}"
        );
        assert!(
            explain_folders
                .iter()
                .any(|p| p.contains("idx_local_folder_docs_folder_media")),
            "unexpected local_folders count plan: {explain_folders:?}"
        );
        assert!(
            explain_folders
                .iter()
                .any(|p| p.contains("idx_provider_refs_local_pinned (media_id=?)")),
            "unexpected local_folders ref plan: {explain_folders:?}"
        );
        assert!(
            !explain_folders.iter().any(|p| p.contains("TEMP B-TREE")),
            "unexpected temp sort in local_folders plan: {explain_folders:?}"
        );

        let explain_folder_tracks: Vec<String> = conn
            .prepare(
                "EXPLAIN QUERY PLAN
                 SELECT m.id
                 FROM media_items m INDEXED BY idx_music_tracks_title
                 WHERE m.universe = 'music' AND m.kind = 'track'
                   AND EXISTS (SELECT 1 FROM local_folders f WHERE f.id = ?1)
                   AND EXISTS (
                       SELECT 1 FROM local_folder_documents d
                       WHERE d.folder_id = ?1 AND d.media_id = m.id
                   )
                   AND EXISTS (
                       SELECT 1 FROM provider_refs r INDEXED BY idx_provider_refs_local_pinned
                       WHERE r.media_id = m.id
                         AND r.plugin_id = 'local'
                         AND r.role = 'local_file'
                         AND r.pinned_by_user = 1
                   )
                 ORDER BY m.title COLLATE NOCASE ASC, m.title ASC,
                          m.artist_text COLLATE NOCASE ASC, m.artist_text ASC, m.id ASC
                 LIMIT ?2 OFFSET ?3",
            )
            .unwrap()
            .query_map(params![&first_folder_id, 100i64, 0i64], |r| r.get(3))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        assert!(
            explain_folder_tracks
                .iter()
                .any(|p| p.contains("idx_music_tracks_title")),
            "unexpected folder tracks plan: {explain_folder_tracks:?}"
        );
        assert!(
            explain_folder_tracks
                .iter()
                .any(|p| p.contains("idx_local_folder_docs_folder_media")),
            "unexpected folder tracks membership plan: {explain_folder_tracks:?}"
        );
        assert!(
            explain_folder_tracks
                .iter()
                .any(|p| p.contains("idx_provider_refs_local_pinned (media_id=?)")),
            "unexpected folder tracks ref plan: {explain_folder_tracks:?}"
        );
        assert!(
            !explain_folder_tracks
                .iter()
                .any(|p| p.contains("TEMP B-TREE")),
            "unexpected temp sort in folder tracks plan: {explain_folder_tracks:?}"
        );

        let explain_indiv_tracks: Vec<String> = conn
            .prepare(
                "EXPLAIN QUERY PLAN
                 SELECT m.id
                 FROM media_items m INDEXED BY idx_music_tracks_title
                 WHERE m.universe = 'music' AND m.kind = 'track'
                   AND EXISTS (
                       SELECT 1 FROM provider_refs r INDEXED BY idx_provider_refs_local_pinned
                       WHERE r.media_id = m.id
                         AND r.plugin_id = 'local'
                         AND r.role = 'local_file'
                         AND r.pinned_by_user = 1
                   )
                   AND (
                       EXISTS (SELECT 1 FROM local_individual_imports i WHERE i.media_id = m.id)
                       OR NOT EXISTS (SELECT 1 FROM local_folder_documents d WHERE d.media_id = m.id)
                   )
                 ORDER BY m.title COLLATE NOCASE ASC, m.title ASC,
                          m.artist_text COLLATE NOCASE ASC, m.artist_text ASC, m.id ASC
                 LIMIT ?1 OFFSET ?2",
            )
            .unwrap()
            .query_map(params![100i64, 0i64], |r| r.get(3))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        assert!(
            explain_indiv_tracks
                .iter()
                .any(|p| p.contains("idx_music_tracks_title")),
            "unexpected individual tracks plan: {explain_indiv_tracks:?}"
        );
        assert!(
            explain_indiv_tracks
                .iter()
                .any(|p| p.contains("idx_provider_refs_local_pinned (media_id=?)")),
            "unexpected individual tracks ref plan: {explain_indiv_tracks:?}"
        );
        assert!(
            explain_indiv_tracks
                .iter()
                .any(|p| p.contains("idx_local_folder_docs_media")),
            "unexpected individual tracks exclusion plan: {explain_indiv_tracks:?}"
        );
        assert!(
            !explain_indiv_tracks
                .iter()
                .any(|p| p.contains("TEMP B-TREE")),
            "unexpected temp sort in individual tracks plan: {explain_indiv_tracks:?}"
        );
    }

    #[test]
    fn local_folders_concurrent_scan_stop_and_restart_fencing() {
        let root = std::env::temp_dir().join(format!("vehicoule-db-l7-{}", Uuid::new_v4()));
        std::fs::create_dir_all(&root).unwrap();
        struct DirGuard(std::path::PathBuf);
        impl Drop for DirGuard {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }
        let _cleanup = DirGuard(root.clone());
        let db_path = root.join("library.sqlite");

        let store_a = LibraryStore::open(&db_path).unwrap();
        let store_b = LibraryStore::open(&db_path).unwrap();
        let (folder, _) = store_a
            .track_folder("content://tree/race", "Race Folder", 100)
            .unwrap();

        // Race 1: scan1 started, then scan2 supersedes scan1 before scan1 tries to import/finish.
        let scan1 = store_a.begin_folder_scan(&folder.id).unwrap();
        let scan2 = store_b.begin_folder_scan(&folder.id).unwrap();
        assert_ne!(scan1, scan2);

        let p1 = "/app/imports/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        let p2 = "/app/imports/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

        let barrier = Arc::new(std::sync::Barrier::new(2));
        let t_stale = {
            let store = store_a.clone();
            let fid = folder.id.clone();
            let scan = scan1.clone();
            let barrier = Arc::clone(&barrier);
            std::thread::spawn(move || {
                barrier.wait();
                let touch = store.touch_folder_document(&fid, &scan, "doc-1", "1:1", 200, |_| true);
                let import = store.ingest_folder_audio(
                    &fid,
                    &scan,
                    "doc-stale",
                    "1:1",
                    p1,
                    None,
                    local_track_fixture("Stale", "A", None, 200),
                );
                let finish = store.finish_folder_scan(&fid, &scan, true, true, 205);
                (touch, import, finish)
            })
        };
        let t_fresh = {
            let store = store_b.clone();
            let fid = folder.id.clone();
            let scan = scan2.clone();
            let barrier = Arc::clone(&barrier);
            std::thread::spawn(move || {
                barrier.wait();
                let imported = store
                    .ingest_folder_audio(
                        &fid,
                        &scan,
                        "doc-fresh",
                        "2:2",
                        p2,
                        Some("Fresh Artist"),
                        local_track_fixture("Fresh", "Fresh Artist", Some("Fresh LP"), 210),
                    )
                    .unwrap();
                let committed = store
                    .finish_folder_scan(&fid, &scan, false, false, 215)
                    .unwrap();
                (imported, committed)
            })
        };

        let (stale_touch, stale_import, stale_finish) = t_stale.join().unwrap();
        let (fresh_item, fresh_committed) = t_fresh.join().unwrap();
        assert!(matches!(
            stale_touch,
            Err(CoreError::Egress(EgressError::Cancelled))
        ));
        assert!(matches!(
            stale_import,
            Err(CoreError::Egress(EgressError::Cancelled))
        ));
        assert!(!stale_finish.unwrap());
        assert!(fresh_committed);

        // Stale scan neither ingested p1 nor marked folder revoked/failed.
        let persisted_folder = store_a.local_folder(&folder.id).unwrap().unwrap();
        assert_eq!(persisted_folder.count, 1);
        assert!(!persisted_folder.revoked && !persisted_folder.failed);
        assert!(
            store_a
                .local_track_member(Some(&folder.id), &fresh_item.id)
                .unwrap()
        );
        assert!(
            store_a
                .find_by_provider_ref("local", RefRole::LocalFile, p1)
                .unwrap()
                .is_none()
        );

        // Race 2: concurrent stop_folder vs ingest_folder_audio + finish_folder_scan.
        let scan3 = store_a.begin_folder_scan(&folder.id).unwrap();
        let p3 = "/app/imports/cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc";
        let race_barrier = Arc::new(std::sync::Barrier::new(2));
        let t_stop = {
            let store = store_b.clone();
            let fid = folder.id.clone();
            let barrier = Arc::clone(&race_barrier);
            std::thread::spawn(move || {
                barrier.wait();
                store.stop_folder(&fid).unwrap()
            })
        };
        let t_import = {
            let store = store_a.clone();
            let fid = folder.id.clone();
            let scan = scan3.clone();
            let barrier = Arc::clone(&race_barrier);
            std::thread::spawn(move || {
                barrier.wait();
                let res = store.ingest_folder_audio(
                    &fid,
                    &scan,
                    "doc-race",
                    "3:3",
                    p3,
                    None,
                    local_track_fixture("Race Track", "Artist", None, 250),
                );
                let finished = store
                    .finish_folder_scan(&fid, &scan, false, false, 255)
                    .unwrap();
                (res, finished)
            })
        };

        assert!(t_stop.join().unwrap());
        let (import_res, finish_committed) = t_import.join().unwrap();
        assert!(!finish_committed || store_a.local_folder(&folder.id).unwrap().is_none());
        match import_res {
            Ok(item) => {
                // Committed before stop: track is retained under None, zero dangling folder docs.
                assert!(store_a.local_track_member(None, &item.id).unwrap());
            }
            Err(CoreError::NotFound(_)) => {
                // Stopped before import: atomically rejected with no partial track inserted.
                assert!(
                    store_a
                        .find_by_provider_ref("local", RefRole::LocalFile, p3)
                        .unwrap()
                        .is_none()
                );
            }
            other => panic!("unexpected race outcome: {other:?}"),
        }
        let dangling_docs: i64 = store_a
            .lock()
            .query_row("SELECT COUNT(*) FROM local_folder_documents", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(dangling_docs, 0);

        // Restart persistence: re-track a folder, close all handles, and reopen from disk.
        let (retracked, _) = store_a
            .track_folder("content://tree/persisted", "Persisted", 300)
            .unwrap();
        let scan_p = store_a.begin_folder_scan(&retracked.id).unwrap();
        assert!(
            store_a
                .finish_folder_scan(&retracked.id, &scan_p, false, true, 305)
                .unwrap()
        );
        drop(store_a);
        drop(store_b);

        let reopened = LibraryStore::open(&db_path).unwrap();
        let folders = reopened.local_folders(0, 10).unwrap();
        assert_eq!(folders.len(), 1);
        assert_eq!(folders[0].id, retracked.id);
        assert!(folders[0].failed && !folders[0].revoked);
        assert!(reopened.local_track_member(None, &fresh_item.id).unwrap());
    }

    #[test]
    fn schema_v8_to_v9_migration_creates_offline_download_indexes_without_data_loss() {
        let dir = std::env::temp_dir().join(format!("vehicoule-v8-v9-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let db_path = dir.join("library.sqlite");

        // Build a v8 database by opening a fresh store, populating rows, then downgrading
        // user_version to 8 and dropping the v9 indexes.
        let store = LibraryStore::open(&db_path).unwrap();
        let track = sample_track("v8-track", "Artist", Universe::Music, MediaKind::Track);
        store.upsert_media_item(&track).unwrap();
        store
            .attach_provider_ref(&ProviderRef {
                media_id: track.id.clone(),
                plugin_id: "local".into(),
                role: RefRole::LocalFile,
                provider_item_id: "/tmp/example-local.flac".into(),
                pinned_by_user: true,
                extra_json: None,
                updated_at_ms: 100,
            })
            .unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-v8".into(),
                media_id: track.id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-v8".into(),
                source_url: "https://example.invalid/audio".into(),
                local_path: "/tmp/dl-v8.audio".into(),
                total_bytes: Some(42),
                downloaded_bytes: 42,
                etag: Some("\"v8\"".into()),
                last_modified: None,
                sha256: None,
                status: DownloadStatus::Completed,
                error_code: None,
                updated_at_ms: 500,
            })
            .unwrap();
        drop(store);

        {
            let raw = Connection::open(&db_path).unwrap();
            raw.execute_batch(
                "DROP INDEX IF EXISTS idx_downloads_status_updated_id;
                 DROP INDEX IF EXISTS idx_downloads_updated_id;
                 DROP INDEX IF EXISTS idx_provider_refs_local_file_path;
                 PRAGMA user_version = 8;",
            )
            .unwrap();
        }

        let migrated = LibraryStore::open(&db_path).unwrap();
        {
            let conn = migrated.lock();
            let version: i64 = conn
                .query_row("PRAGMA user_version;", [], |r| r.get(0))
                .unwrap();
            assert_eq!(version, i64::from(SCHEMA_VERSION));
            for index in [
                "idx_downloads_status_updated_id",
                "idx_downloads_updated_id",
                "idx_provider_refs_local_file_path",
            ] {
                let exists: bool = conn
                    .query_row(
                        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = ?1)",
                        params![index],
                        |r| r.get(0),
                    )
                    .unwrap();
                assert!(exists, "expected v9 index {index} to exist after migration");
            }
        }
        assert_eq!(
            migrated.get_download("dl-v8").unwrap().unwrap().media_id,
            track.id
        );
        assert_eq!(migrated.refs_for_media(&track.id).unwrap().len(), 1);
        drop(migrated);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn schema_v9_to_v10_migration_creates_app_settings_without_data_loss() {
        let dir = std::env::temp_dir().join(format!("vehicoule-v9-v10-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let db_path = dir.join("library.sqlite");

        let store = LibraryStore::open(&db_path).unwrap();
        let track = sample_track("v9-track", "Artist", Universe::Music, MediaKind::Track);
        store.upsert_media_item(&track).unwrap();
        drop(store);

        {
            let raw = Connection::open(&db_path).unwrap();
            raw.execute_batch(
                "DROP TABLE IF EXISTS app_settings;
                 PRAGMA user_version = 9;",
            )
            .unwrap();
        }

        let migrated = LibraryStore::open(&db_path).unwrap();
        {
            let conn = migrated.lock();
            let version: i64 = conn
                .query_row("PRAGMA user_version;", [], |r| r.get(0))
                .unwrap();
            assert_eq!(version, i64::from(SCHEMA_VERSION));
            let exists: bool = conn
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'app_settings')",
                    [],
                    |r| r.get(0),
                )
                .unwrap();
            assert!(
                exists,
                "expected app_settings table after v9->v10 migration"
            );
        }
        assert_eq!(
            migrated.get_media_item(&track.id).unwrap().unwrap().title,
            "v9-track"
        );
        assert_eq!(migrated.get_app_settings().unwrap(), AppSettings::default());
        drop(migrated);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn app_settings_round_trip_validation_and_unknown_fallback() {
        let store = LibraryStore::open_in_memory().unwrap();
        assert_eq!(store.get_app_settings().unwrap(), AppSettings::default());

        let saved = store
            .set_app_settings(
                &AppSettings {
                    theme: AppTheme::Zinc,
                    language: AppLanguage::Fr,
                },
                1_000,
            )
            .unwrap();
        assert_eq!(
            saved,
            AppSettings {
                theme: AppTheme::Zinc,
                language: AppLanguage::Fr,
            }
        );
        assert_eq!(store.get_app_settings().unwrap(), saved);

        // Generic key-value settings validation and deletion.
        assert!(store.set_setting("", "x", 1_000).is_err());
        assert!(store.set_setting(" padded ", "x", 1_000).is_err());
        assert!(
            store
                .set_setting(&"k".repeat(MAX_SETTING_KEY_BYTES + 1), "x", 1_000)
                .is_err()
        );
        assert!(
            store
                .set_setting("valid.key", &"v".repeat(MAX_SETTING_VALUE_BYTES + 1), 1_000)
                .is_err()
        );
        store
            .set_setting("plugins.onboarding", "not_now", 1_100)
            .unwrap();
        assert_eq!(
            store.get_setting("plugins.onboarding").unwrap().as_deref(),
            Some("not_now")
        );
        assert!(store.delete_setting("plugins.onboarding").unwrap());
        assert!(!store.delete_setting("plugins.onboarding").unwrap());
        assert_eq!(store.get_setting("plugins.onboarding").unwrap(), None);

        // Corrupt or future enum values fall back safely to defaults on read.
        store
            .set_setting(APP_SETTING_THEME_KEY, "future_theme", 1_200)
            .unwrap();
        store
            .set_setting(APP_SETTING_LANGUAGE_KEY, "de", 1_200)
            .unwrap();
        assert_eq!(store.get_app_settings().unwrap(), AppSettings::default());
    }

    #[test]
    fn migrates_v10_database_to_v11_and_persists_plugins_consent_and_updates() {
        let dir = std::env::temp_dir().join(format!("vehicoule-db-v10-{}", Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let db_path = dir.join("library.sqlite");

        let store = LibraryStore::open(&db_path).unwrap();
        store
            .set_app_settings(
                &AppSettings {
                    theme: AppTheme::Graphite,
                    language: AppLanguage::Fr,
                },
                100,
            )
            .unwrap();
        drop(store);

        {
            let raw = Connection::open(&db_path).unwrap();
            raw.execute_batch(
                "DROP TABLE IF EXISTS installed_plugins;
                 DROP TABLE IF EXISTS plugin_consent;
                 DROP TABLE IF EXISTS pending_updates;
                 PRAGMA user_version = 10;",
            )
            .unwrap();
        }

        let migrated = LibraryStore::open(&db_path).unwrap();
        assert_eq!(
            migrated.get_app_settings().unwrap(),
            AppSettings {
                theme: AppTheme::Graphite,
                language: AppLanguage::Fr,
            }
        );

        let rec_v1 = InstalledPluginRecord {
            plugin_id: "org.vehicoule.lrclib".into(),
            repository: "vehicoule-plugins".into(),
            channel: "team".into(),
            version: "0.3.0".into(),
            sha256: "a".repeat(64),
            name: "LRCLIB".into(),
            contract_version: "1.0".into(),
            universes: vec!["music".into()],
            capabilities: vec!["lyrics".into()],
            allowlist: vec!["lrclib.net".into()],
            index_revision: 8,
            installed_at_ms: 1_000,
            enabled: true,
            signed_index_json: "{}".into(),
            signed_keys_json: "[]".into(),
        };
        assert_eq!(migrated.commit_plugin_install(&rec_v1).unwrap(), None);
        assert_eq!(
            migrated
                .get_installed_plugin("org.vehicoule.lrclib")
                .unwrap(),
            Some(rec_v1.clone())
        );
        assert!(migrated.is_plugin_wasm_referenced(&rec_v1.sha256).unwrap());

        let pending = PendingPluginUpdate {
            plugin_id: "org.vehicoule.lrclib".into(),
            available_version: "0.4.0".into(),
            available_sha256: "b".repeat(64),
            index_revision: 9,
            detected_at_ms: 2_000,
        };
        migrated.upsert_pending_plugin_update(&pending).unwrap();
        assert_eq!(
            migrated.list_pending_plugin_updates().unwrap(),
            vec![pending.clone()]
        );

        // Committing an updated version returns the previous sha256 and atomically clears pending_updates.
        let mut rec_v2 = rec_v1.clone();
        rec_v2.version = "0.4.0".into();
        rec_v2.sha256 = "b".repeat(64);
        rec_v2.index_revision = 9;
        assert_eq!(
            migrated.commit_plugin_install(&rec_v2).unwrap(),
            Some(rec_v1.sha256.clone())
        );
        assert!(migrated.list_pending_plugin_updates().unwrap().is_empty());
        assert!(!migrated.is_plugin_wasm_referenced(&rec_v1.sha256).unwrap());
        assert!(migrated.is_plugin_wasm_referenced(&rec_v2.sha256).unwrap());

        assert!(
            migrated
                .set_installed_plugin_enabled("org.vehicoule.lrclib", false)
                .unwrap()
        );
        assert!(
            !migrated
                .get_installed_plugin("org.vehicoule.lrclib")
                .unwrap()
                .unwrap()
                .enabled
        );

        migrated
            .set_plugin_consent("first_run_complete", "1", 3_000)
            .unwrap();
        assert_eq!(
            migrated
                .get_plugin_consent("first_run_complete")
                .unwrap()
                .as_deref(),
            Some("1")
        );
        assert!(
            migrated
                .delete_plugin_consent("first_run_complete")
                .unwrap()
        );
        assert_eq!(
            migrated.get_plugin_consent("first_run_complete").unwrap(),
            None
        );

        let deleted = migrated
            .delete_installed_plugin("org.vehicoule.lrclib")
            .unwrap()
            .unwrap();
        assert_eq!(deleted.sha256, rec_v2.sha256);
        assert!(migrated.list_installed_plugins().unwrap().is_empty());

        drop(migrated);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn search_fts_filters_by_kind() {
        let store = LibraryStore::open_in_memory().unwrap();
        for (title, kind) in [
            ("Neon Horizon", MediaKind::Track),
            ("Neon Horizon", MediaKind::Album),
            ("Neon Horizon", MediaKind::Artist),
            ("Neon Horizon", MediaKind::Playlist),
        ] {
            let item = MediaItem {
                id: MediaId::new(),
                universe: Universe::Music,
                kind,
                title: title.into(),
                subtitle: None,
                artists: vec!["Synthwave".into()],
                album: None,
                album_id: None,
                track_number: None,
                disc_number: None,
                duration_ms: Some(200_000),
                isrc: None,
                artwork_url: None,
                artwork_plugin_id: None,
                explicit: false,
                liked: false,
                liked_at_ms: None,
                created_at_ms: 1_000,
                updated_at_ms: 1_000,
            };
            store.upsert_media_item(&item).unwrap();
        }

        // No kind filter: all four kinds match.
        let all = store
            .search_fts("Neon", Some(Universe::Music), None, 10)
            .unwrap();
        assert_eq!(all.len(), 4);

        // Kind filter: only the requested kind is returned.
        for kind in [
            MediaKind::Track,
            MediaKind::Album,
            MediaKind::Artist,
            MediaKind::Playlist,
        ] {
            let filtered = store
                .search_fts("Neon", Some(Universe::Music), Some(kind), 10)
                .unwrap();
            assert_eq!(filtered.len(), 1, "kind={kind:?}");
            assert_eq!(filtered[0].kind, kind);
        }

        // Kind filter without universe also works.
        let tracks_only = store
            .search_fts("Neon", None, Some(MediaKind::Track), 10)
            .unwrap();
        assert_eq!(tracks_only.len(), 1);
        assert_eq!(tracks_only[0].kind, MediaKind::Track);

        // A kind that has no matching items returns empty.
        let no_movies = store
            .search_fts("Neon", Some(Universe::Music), Some(MediaKind::Movie), 10)
            .unwrap();
        assert!(no_movies.is_empty());
    }
}
