//! Stable 3-universe domain identities and data models (Music, Video, Books).

use serde::{Deserialize, Serialize};
use uuid::Uuid;

/// Default Vehicoule Neutral Expressive brand accent seed (`#5B7CFA`) used when
/// artwork is missing, undecodable, or has low chroma (`docs/DESIGN.md`).
pub const BRAND_ACCENT_SEED_RGB: [u8; 3] = [0x5B, 0x7C, 0xFA];

/// One of the three equally important product universes (`docs/PLAN.md` §1).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Universe {
    Music,
    Video,
    Books,
}

impl Universe {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Music => "music",
            Self::Video => "video",
            Self::Books => "books",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "music" => Some(Self::Music),
            "video" => Some(Self::Video),
            "books" | "book" => Some(Self::Books),
            _ => None,
        }
    }
}

/// Kind of item stored in `media_items` across all three universes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MediaKind {
    Track,
    Album,
    Artist,
    Playlist,
    Movie,
    Episode,
    Series,
    Book,
    Chapter,
    Comic,
    Article,
}

impl MediaKind {
    pub fn universe(self) -> Universe {
        match self {
            Self::Track | Self::Album | Self::Artist | Self::Playlist => Universe::Music,
            Self::Movie | Self::Episode | Self::Series => Universe::Video,
            Self::Book | Self::Chapter | Self::Comic | Self::Article => Universe::Books,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Track => "track",
            Self::Album => "album",
            Self::Artist => "artist",
            Self::Playlist => "playlist",
            Self::Movie => "movie",
            Self::Episode => "episode",
            Self::Series => "series",
            Self::Book => "book",
            Self::Chapter => "chapter",
            Self::Comic => "comic",
            Self::Article => "article",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "track" | "song" => Some(Self::Track),
            "album" => Some(Self::Album),
            "artist" => Some(Self::Artist),
            "playlist" => Some(Self::Playlist),
            "movie" | "film" => Some(Self::Movie),
            "episode" => Some(Self::Episode),
            "series" | "show" => Some(Self::Series),
            "book" | "novel" => Some(Self::Book),
            "chapter" => Some(Self::Chapter),
            "comic" | "manga" => Some(Self::Comic),
            "article" => Some(Self::Article),
            _ => None,
        }
    }
}

/// Stable internal identity (`docs/PLAN.md` §2). Likes, playlists, history, and progress
/// point exclusively to `MediaId`.
#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
pub struct MediaId(pub String);

impl MediaId {
    pub fn new() -> Self {
        Self(Uuid::new_v4().to_string())
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl Default for MediaId {
    fn default() -> Self {
        Self::new()
    }
}

/// Role of a [`ProviderRef`] attached to a [`MediaId`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RefRole {
    Catalog,
    Playback,
    LocalFile,
    Lyrics,
}

impl RefRole {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Catalog => "catalog",
            Self::Playback => "playback",
            Self::LocalFile => "local_file",
            Self::Lyrics => "lyrics",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "catalog" => Some(Self::Catalog),
            "playback" => Some(Self::Playback),
            "local_file" => Some(Self::LocalFile),
            "lyrics" => Some(Self::Lyrics),
            _ => None,
        }
    }
}

/// Link between an internal [`MediaId`] and a plugin/local-file provider identifier.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProviderRef {
    pub media_id: MediaId,
    pub plugin_id: String,
    pub role: RefRole,
    pub provider_item_id: String,
    pub pinned_by_user: bool,
    pub extra_json: Option<String>,
    pub updated_at_ms: i64,
}

/// Canonical domain item stored in `media_items`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MediaItem {
    pub id: MediaId,
    pub universe: Universe,
    pub kind: MediaKind,
    pub title: String,
    pub subtitle: Option<String>,
    pub artists: Vec<String>,
    pub album: Option<String>,
    pub album_id: Option<String>,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    pub duration_ms: Option<u64>,
    pub isrc: Option<String>,
    pub artwork_url: Option<String>,
    pub artwork_plugin_id: Option<String>,
    pub explicit: bool,
    pub liked: bool,
    pub liked_at_ms: Option<i64>,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
}

/// Kind of user or library collection.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CollectionKind {
    Playlist,
    Album,
    Series,
    ReadingList,
    WatchedFolder,
}

impl CollectionKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Playlist => "playlist",
            Self::Album => "album",
            Self::Series => "series",
            Self::ReadingList => "reading_list",
            Self::WatchedFolder => "watched_folder",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "playlist" => Some(Self::Playlist),
            "album" => Some(Self::Album),
            "series" => Some(Self::Series),
            "reading_list" => Some(Self::ReadingList),
            "watched_folder" => Some(Self::WatchedFolder),
            _ => None,
        }
    }
}

/// User playlist, saved album, series, reading list, or watched local folder.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Collection {
    pub id: String,
    pub universe: Universe,
    pub kind: CollectionKind,
    pub title: String,
    pub description: Option<String>,
    pub artwork_url: Option<String>,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
}

/// Ordered membership row in `collection_items`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CollectionItem {
    pub collection_id: String,
    pub media_id: MediaId,
    pub position: i64,
    pub added_at_ms: i64,
}

/// Resume position for an item across Music, Video, or Books.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PlaybackProgress {
    pub media_id: MediaId,
    pub position_ms: u64,
    pub duration_ms: Option<u64>,
    pub completed: bool,
    pub updated_at_ms: i64,
}

/// Historical playback session entry.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PlayHistoryEntry {
    pub id: i64,
    pub media_id: MediaId,
    pub started_at_ms: i64,
    pub played_ms: u64,
    pub completed: bool,
}

/// Lifecycle state of an offline download.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DownloadStatus {
    Queued,
    Downloading,
    Completed,
    Failed,
    Cancelled,
}

impl DownloadStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Queued => "queued",
            Self::Downloading => "downloading",
            Self::Completed => "completed",
            Self::Failed => "failed",
            Self::Cancelled => "cancelled",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "queued" => Some(Self::Queued),
            "downloading" => Some(Self::Downloading),
            "completed" => Some(Self::Completed),
            "failed" => Some(Self::Failed),
            "cancelled" => Some(Self::Cancelled),
            _ => None,
        }
    }
}

/// Persistent download tracking row.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DownloadRecord {
    pub id: String,
    pub media_id: MediaId,
    pub plugin_id: String,
    pub provider_item_id: String,
    pub source_url: String,
    pub local_path: String,
    pub total_bytes: Option<u64>,
    pub downloaded_bytes: u64,
    pub etag: Option<String>,
    pub last_modified: Option<String>,
    pub sha256: Option<String>,
    pub status: DownloadStatus,
    pub error_code: Option<String>,
    pub updated_at_ms: i64,
}

/// Queue repeat behavior.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RepeatMode {
    #[default]
    Off,
    All,
    One,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct SessionQueueEntry {
    pub entry_id: u64,
    pub media_id: MediaId,
}

/// Local resume state. Source URLs and playback grants are resolved again for each load.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct SessionQueue {
    pub entries: Vec<SessionQueueEntry>,
    pub unshuffled_order: Vec<u64>,
    pub current_entry_id: Option<u64>,
    pub repeat_mode: RepeatMode,
    pub shuffle: bool,
    pub next_entry_id: u64,
}

/// Dynamic OkLab accent seed computed in Rust (`docs/DESIGN.md`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct AccentSeed {
    pub rgb: [u8; 3],
    pub is_fallback: bool,
}

impl AccentSeed {
    pub const fn brand_fallback() -> Self {
        Self {
            rgb: BRAND_ACCENT_SEED_RGB,
            is_fallback: true,
        }
    }
}

/// User-selected visual theme preference persisted in `app_settings`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AppTheme {
    #[default]
    System,
    Zinc,
    Graphite,
}

impl AppTheme {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::System => "system",
            Self::Zinc => "zinc",
            Self::Graphite => "graphite",
        }
    }

    pub fn from_db_str(value: &str) -> Option<Self> {
        match value.trim() {
            "system" => Some(Self::System),
            "zinc" => Some(Self::Zinc),
            "graphite" => Some(Self::Graphite),
            _ => None,
        }
    }
}

/// User-selected interface language preference persisted in `app_settings`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AppLanguage {
    #[default]
    System,
    En,
    Fr,
}

impl AppLanguage {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::System => "system",
            Self::En => "en",
            Self::Fr => "fr",
        }
    }

    pub fn from_db_str(value: &str) -> Option<Self> {
        match value.trim() {
            "system" => Some(Self::System),
            "en" => Some(Self::En),
            "fr" => Some(Self::Fr),
            _ => None,
        }
    }
}

/// Typed application settings stored in SQLite `app_settings`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct AppSettings {
    pub theme: AppTheme,
    pub language: AppLanguage,
}

/// Persisted metadata and cryptographically signed catalog proof for an installed plugin.
///
/// The unsigned display fields (`name`, `universes`, `capabilities`, `allowlist`) exist only
/// to render disabled plugins without re-instantiating Wasm. On activation or startup
/// reactivation, the host MUST re-verify `signed_keys_json` + `signed_index_json` against
/// the pinned trust anchor and latest monotonic `TrustState`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InstalledPluginRecord {
    pub plugin_id: String,
    pub repository: String,
    pub channel: String,
    pub version: String,
    pub sha256: String,
    pub name: String,
    pub contract_version: String,
    pub universes: Vec<String>,
    pub capabilities: Vec<String>,
    pub allowlist: Vec<String>,
    pub index_revision: u64,
    pub installed_at_ms: i64,
    pub enabled: bool,
    pub signed_index_json: String,
    pub signed_keys_json: String,
}

/// Persisted pending plugin update waiting for explicit user consent (`docs/PLAN.md` §1, §4).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PendingPluginUpdate {
    pub plugin_id: String,
    pub available_version: String,
    pub available_sha256: String,
    pub index_revision: u64,
    pub detected_at_ms: i64,
}
