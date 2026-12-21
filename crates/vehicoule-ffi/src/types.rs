//! Flat UniFFI `0.33` data records, enums, and typed error mappings between `vehicoule-core`
//! and foreign mobile bindings (Android Kotlin / future iOS Swift).

use thiserror::Error;
use vehicoule_core::contract::{CatalogItemRef, CatalogShelf, LyricsOutput};
use vehicoule_core::{
    AccentSeed, BackupImportStats, CachedArtwork, Collection, CollectionKind, CoreError,
    DownloadRecord, DownloadStatus, FailedProvider, HomeCatalogShelf, HomeSnapshot,
    LibrarySnapshot, LocalFolder, LyricMatch, MediaId, MediaItem, MediaKind, MusicPlaylist,
    MusicPlaylistPage, OfflineAction, OfflineEntry, PlayHistoryEntry, PlaybackProgress,
    PlaybackState, PlayerSnapshot, PlayheadSnapshot, PlaylistAction, PlaylistEdit,
    PlaylistEditResult, QueueEntry, QueueSnapshot, RemoteSearchHit, RepeatMode,
    UnifiedSearchResults, Universe,
};
use vehicoule_egress::{EgressError, ResourceIdentity};
use vehicoule_plugins_host::HostError;

/// Typed FFI errors mapped from trust, plugin-host, egress, and core failures (never UI prose).
#[derive(Debug, Clone, PartialEq, Eq, Error, uniffi::Error)]
pub enum FfiError {
    #[error("runtime init failed: {detail}")]
    Init { detail: String },
    #[error("trust verification failed ({code}): {detail}")]
    Trust { code: String, detail: String },
    #[error("bad signature or digest: {detail}")]
    BadSignature { detail: String },
    #[error("preflight rejected module: {detail}")]
    Preflight { detail: String },
    #[error("policy denied: {detail}")]
    PolicyDenied { detail: String },
    #[error("offline: {detail}")]
    Offline { detail: String },
    #[error("upstream timeout: {detail}")]
    UpstreamTimeout { detail: String },
    #[error("deadline exceeded")]
    DeadlineExceeded,
    #[error("grant revoked")]
    Revoked,
    #[error("cancelled")]
    Cancelled,
    #[error("plugin not installed: {plugin_id}")]
    NotInstalled { plugin_id: String },
    #[error("stream resource identity mismatch")]
    IdentityMismatch,
    #[error("unexpected HTTP status {status}")]
    HttpStatus { status: u16 },
    #[error("response exceeded cap of {limit} bytes")]
    ResponseTooLarge { limit: u64 },
    #[error("plugin error: {detail}")]
    Plugin { detail: String },
    #[error("invalid argument: {detail}")]
    InvalidArgument { detail: String },
    #[error("storage error: {detail}")]
    Storage { detail: String },
    #[error("not found: {detail}")]
    NotFound { detail: String },
    #[error("invalid backup format: {detail}")]
    BackupFormat { detail: String },
    #[error("no active provider for capability")]
    NoActiveProvider,
    #[error("no matching playback candidate")]
    NoMatch,
    #[error("matching playback candidate requires user review")]
    MatchNeedsReview,
    #[error("playback error: {detail}")]
    Playback { detail: String },
    #[error("io error: {detail}")]
    Io { detail: String },
}

impl From<EgressError> for FfiError {
    fn from(err: EgressError) -> Self {
        match err {
            EgressError::PolicyDenied(detail) => Self::PolicyDenied { detail },
            EgressError::Offline(detail) => Self::Offline { detail },
            EgressError::UpstreamTimeout(detail) => Self::UpstreamTimeout { detail },
            EgressError::DeadlineExceeded => Self::DeadlineExceeded,
            EgressError::Revoked => Self::Revoked,
            EgressError::Cancelled => Self::Cancelled,
            EgressError::TooManyRedirects => Self::PolicyDenied {
                detail: "too many redirects".into(),
            },
            EgressError::ResponseTooLarge { limit } => Self::ResponseTooLarge {
                limit: limit as u64,
            },
            EgressError::IdentityMismatch => Self::IdentityMismatch,
            EgressError::HttpStatus(status) => Self::HttpStatus { status },
        }
    }
}

impl From<HostError> for FfiError {
    fn from(err: HostError) -> Self {
        match err {
            HostError::Domain(e) => Self::Plugin {
                detail: format!("{:?}: {}", e.code, e.message),
            },
            HostError::Trust { code, detail } => Self::Trust { code, detail },
            HostError::Io(detail) => Self::Io { detail },
            HostError::BadSignature(detail) => Self::BadSignature { detail },
            HostError::Preflight(detail) => Self::Preflight { detail },
            HostError::PolicyDenied(detail) => Self::PolicyDenied { detail },
            HostError::Offline(detail) => Self::Offline { detail },
            HostError::UpstreamTimeout(detail) => Self::UpstreamTimeout { detail },
            HostError::Timeout => Self::DeadlineExceeded,
            HostError::Trap(detail) | HostError::MalformedOutput(detail) => Self::Plugin { detail },
            HostError::Revoked => Self::Revoked,
            HostError::Cancelled => Self::Cancelled,
            HostError::NotInstalled(plugin_id) => Self::NotInstalled { plugin_id },
        }
    }
}

impl From<CoreError> for FfiError {
    fn from(err: CoreError) -> Self {
        match err {
            CoreError::Storage(detail) => Self::Storage { detail },
            CoreError::NotFound(detail) => Self::NotFound { detail },
            CoreError::InvalidInput(detail) => Self::InvalidArgument { detail },
            CoreError::BackupFormat(detail) => Self::BackupFormat { detail },
            CoreError::Egress(e) => Self::from(e),
            CoreError::Provider(e) => Self::Plugin {
                detail: format!("{:?}: {}", e.code, e.message),
            },
            CoreError::NoActiveProvider => Self::NoActiveProvider,
            CoreError::NoMatch => Self::NoMatch,
            CoreError::MatchNeedsReview => Self::MatchNeedsReview,
            CoreError::Playback(detail) => Self::Playback { detail },
            CoreError::PlatformPlayerUnavailable => Self::Playback {
                detail: err.to_string(),
            },
            CoreError::DownloadCancelled => Self::Cancelled,
            CoreError::Revoked => Self::Revoked,
            CoreError::Io(detail) => Self::Io { detail },
        }
    }
}

/// Immutable representation identity checked across Range reopens to prevent splicing.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct StreamIdentity {
    pub total_len: Option<u64>,
    pub strong_etag: Option<String>,
    pub last_modified: Option<String>,
}

impl From<&ResourceIdentity> for StreamIdentity {
    fn from(id: &ResourceIdentity) -> Self {
        Self {
            total_len: id.total_len,
            strong_etag: id.strong_etag.clone(),
            last_modified: id.last_modified.clone(),
        }
    }
}

impl From<&StreamIdentity> for ResourceIdentity {
    fn from(id: &StreamIdentity) -> Self {
        Self {
            total_len: id.total_len,
            strong_etag: id.strong_etag.clone(),
            last_modified: id.last_modified.clone(),
        }
    }
}

/// Minimal verified plugin metadata returned after activation.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PluginSummary {
    pub id: String,
    pub name: String,
    pub version: String,
    pub contract_version: String,
}

/// Persisted and live state for a single installed plugin (`M3.2`).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginInfo {
    pub id: String,
    pub name: String,
    pub version: String,
    pub contract_version: String,
    pub universes: Vec<String>,
    pub capabilities: Vec<String>,
    pub enabled: bool,
    pub active: bool,
    pub update_available_version: Option<String>,
}

/// Catalog entry verified from the signed catalog index (`M3.2`).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiCatalogEntry {
    pub id: String,
    pub name: String,
    pub version: String,
    pub contract_version: String,
    pub universes: Vec<String>,
    pub capabilities: Vec<String>,
    pub installed_version: Option<String>,
    pub update_available: bool,
}

/// Full local plugin + consent + pending-update state (readable completely offline).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginCatalogState {
    pub first_run_complete: bool,
    pub catalog_url: Option<String>,
    pub default_catalog_url: String,
    pub plugins: Vec<FfiPluginInfo>,
    pub pending_update_count: u32,
}

/// Combined verified catalog entries and updated local plugin state after a catalog check.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiCatalogCheckResult {
    pub entries: Vec<FfiCatalogEntry>,
    pub state: FfiPluginCatalogState,
}

/// Combined affected plugin summary and updated local plugin state after an install/update/toggle.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginActionResult {
    pub plugin: FfiPluginInfo,
    pub state: FfiPluginCatalogState,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiUniverse {
    Music,
    Video,
    Books,
}

impl From<FfiUniverse> for Universe {
    fn from(u: FfiUniverse) -> Self {
        match u {
            FfiUniverse::Music => Self::Music,
            FfiUniverse::Video => Self::Video,
            FfiUniverse::Books => Self::Books,
        }
    }
}

impl From<Universe> for FfiUniverse {
    fn from(u: Universe) -> Self {
        match u {
            Universe::Music => Self::Music,
            Universe::Video => Self::Video,
            Universe::Books => Self::Books,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiMediaKind {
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

impl From<FfiMediaKind> for MediaKind {
    fn from(k: FfiMediaKind) -> Self {
        match k {
            FfiMediaKind::Track => Self::Track,
            FfiMediaKind::Album => Self::Album,
            FfiMediaKind::Artist => Self::Artist,
            FfiMediaKind::Playlist => Self::Playlist,
            FfiMediaKind::Movie => Self::Movie,
            FfiMediaKind::Episode => Self::Episode,
            FfiMediaKind::Series => Self::Series,
            FfiMediaKind::Book => Self::Book,
            FfiMediaKind::Chapter => Self::Chapter,
            FfiMediaKind::Comic => Self::Comic,
            FfiMediaKind::Article => Self::Article,
        }
    }
}

impl From<MediaKind> for FfiMediaKind {
    fn from(k: MediaKind) -> Self {
        match k {
            MediaKind::Track => Self::Track,
            MediaKind::Album => Self::Album,
            MediaKind::Artist => Self::Artist,
            MediaKind::Playlist => Self::Playlist,
            MediaKind::Movie => Self::Movie,
            MediaKind::Episode => Self::Episode,
            MediaKind::Series => Self::Series,
            MediaKind::Book => Self::Book,
            MediaKind::Chapter => Self::Chapter,
            MediaKind::Comic => Self::Comic,
            MediaKind::Article => Self::Article,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiCollectionKind {
    Playlist,
    Album,
    Series,
    ReadingList,
    WatchedFolder,
}

impl From<FfiCollectionKind> for CollectionKind {
    fn from(k: FfiCollectionKind) -> Self {
        match k {
            FfiCollectionKind::Playlist => Self::Playlist,
            FfiCollectionKind::Album => Self::Album,
            FfiCollectionKind::Series => Self::Series,
            FfiCollectionKind::ReadingList => Self::ReadingList,
            FfiCollectionKind::WatchedFolder => Self::WatchedFolder,
        }
    }
}

impl From<CollectionKind> for FfiCollectionKind {
    fn from(k: CollectionKind) -> Self {
        match k {
            CollectionKind::Playlist => Self::Playlist,
            CollectionKind::Album => Self::Album,
            CollectionKind::Series => Self::Series,
            CollectionKind::ReadingList => Self::ReadingList,
            CollectionKind::WatchedFolder => Self::WatchedFolder,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiDownloadStatus {
    Queued,
    Downloading,
    Completed,
    Failed,
    Cancelled,
}

impl From<FfiDownloadStatus> for DownloadStatus {
    fn from(s: FfiDownloadStatus) -> Self {
        match s {
            FfiDownloadStatus::Queued => Self::Queued,
            FfiDownloadStatus::Downloading => Self::Downloading,
            FfiDownloadStatus::Completed => Self::Completed,
            FfiDownloadStatus::Failed => Self::Failed,
            FfiDownloadStatus::Cancelled => Self::Cancelled,
        }
    }
}

impl From<DownloadStatus> for FfiDownloadStatus {
    fn from(s: DownloadStatus) -> Self {
        match s {
            DownloadStatus::Queued => Self::Queued,
            DownloadStatus::Downloading => Self::Downloading,
            DownloadStatus::Completed => Self::Completed,
            DownloadStatus::Failed => Self::Failed,
            DownloadStatus::Cancelled => Self::Cancelled,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiRepeatMode {
    Off,
    All,
    One,
}

impl From<FfiRepeatMode> for RepeatMode {
    fn from(r: FfiRepeatMode) -> Self {
        match r {
            FfiRepeatMode::Off => Self::Off,
            FfiRepeatMode::All => Self::All,
            FfiRepeatMode::One => Self::One,
        }
    }
}

impl From<RepeatMode> for FfiRepeatMode {
    fn from(r: RepeatMode) -> Self {
        match r {
            RepeatMode::Off => Self::Off,
            RepeatMode::All => Self::All,
            RepeatMode::One => Self::One,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPlaybackState {
    Idle,
    Loading,
    Buffering,
    Playing,
    Paused,
    Error,
}

impl From<FfiPlaybackState> for PlaybackState {
    fn from(s: FfiPlaybackState) -> Self {
        match s {
            FfiPlaybackState::Idle => Self::Idle,
            FfiPlaybackState::Loading => Self::Loading,
            FfiPlaybackState::Buffering => Self::Buffering,
            FfiPlaybackState::Playing => Self::Playing,
            FfiPlaybackState::Paused => Self::Paused,
            FfiPlaybackState::Error => Self::Error,
        }
    }
}

impl From<PlaybackState> for FfiPlaybackState {
    fn from(s: PlaybackState) -> Self {
        match s {
            PlaybackState::Idle => Self::Idle,
            PlaybackState::Loading => Self::Loading,
            PlaybackState::Buffering => Self::Buffering,
            PlaybackState::Playing => Self::Playing,
            PlaybackState::Paused => Self::Paused,
            PlaybackState::Error => Self::Error,
        }
    }
}

/// OkLab dynamic accent seed (`r`, `g`, `b` in sRGB `0..=255`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FfiAccentSeed {
    pub r: u8,
    pub g: u8,
    pub b: u8,
    pub is_fallback: bool,
}

impl From<AccentSeed> for FfiAccentSeed {
    fn from(a: AccentSeed) -> Self {
        Self {
            r: a.rgb[0],
            g: a.rgb[1],
            b: a.rgb[2],
            is_fallback: a.is_fallback,
        }
    }
}

impl From<FfiAccentSeed> for AccentSeed {
    fn from(a: FfiAccentSeed) -> Self {
        Self {
            rgb: [a.r, a.g, a.b],
            is_fallback: a.is_fallback,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiAudioTags {
    pub title: String,
    pub artist: Option<String>,
    pub duration_ms: u64,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub disc_number: Option<u32>,
    pub track_number: Option<u32>,
    pub embedded_art: Option<Vec<u8>>,
}

/// Raw artwork bytes plus their OkLab accent seed, returned to the UI without
/// leaking file paths or source URLs (`M3.3`).
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiArtworkBytes {
    pub bytes: Vec<u8>,
    pub accent: FfiAccentSeed,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMediaItem {
    pub id: String,
    pub universe: FfiUniverse,
    pub kind: FfiMediaKind,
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

impl From<MediaItem> for FfiMediaItem {
    fn from(m: MediaItem) -> Self {
        Self {
            id: m.id.0,
            universe: m.universe.into(),
            kind: m.kind.into(),
            title: m.title,
            subtitle: m.subtitle,
            artists: m.artists,
            album: m.album,
            album_id: m.album_id,
            track_number: m.track_number,
            disc_number: m.disc_number,
            duration_ms: m.duration_ms,
            isrc: m.isrc,
            artwork_url: m.artwork_url,
            artwork_plugin_id: m.artwork_plugin_id,
            explicit: m.explicit,
            liked: m.liked,
            liked_at_ms: m.liked_at_ms,
            created_at_ms: m.created_at_ms,
            updated_at_ms: m.updated_at_ms,
        }
    }
}

impl From<FfiMediaItem> for MediaItem {
    fn from(m: FfiMediaItem) -> Self {
        Self {
            id: MediaId(m.id),
            universe: m.universe.into(),
            kind: m.kind.into(),
            title: m.title,
            subtitle: m.subtitle,
            artists: m.artists,
            album: m.album,
            album_id: m.album_id,
            track_number: m.track_number,
            disc_number: m.disc_number,
            duration_ms: m.duration_ms,
            isrc: m.isrc,
            artwork_url: m.artwork_url,
            artwork_plugin_id: m.artwork_plugin_id,
            explicit: m.explicit,
            liked: m.liked,
            liked_at_ms: m.liked_at_ms,
            created_at_ms: m.created_at_ms,
            updated_at_ms: m.updated_at_ms,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiCollection {
    pub id: String,
    pub universe: FfiUniverse,
    pub kind: FfiCollectionKind,
    pub title: String,
    pub description: Option<String>,
    pub artwork_url: Option<String>,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
}

impl From<Collection> for FfiCollection {
    fn from(c: Collection) -> Self {
        Self {
            id: c.id,
            universe: c.universe.into(),
            kind: c.kind.into(),
            title: c.title,
            description: c.description,
            artwork_url: c.artwork_url,
            created_at_ms: c.created_at_ms,
            updated_at_ms: c.updated_at_ms,
        }
    }
}

impl From<FfiCollection> for Collection {
    fn from(c: FfiCollection) -> Self {
        Self {
            id: c.id,
            universe: c.universe.into(),
            kind: c.kind.into(),
            title: c.title,
            description: c.description,
            artwork_url: c.artwork_url,
            created_at_ms: c.created_at_ms,
            updated_at_ms: c.updated_at_ms,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPlaybackProgress {
    pub media_id: String,
    pub position_ms: u64,
    pub duration_ms: Option<u64>,
    pub completed: bool,
    pub updated_at_ms: i64,
}

impl From<PlaybackProgress> for FfiPlaybackProgress {
    fn from(p: PlaybackProgress) -> Self {
        Self {
            media_id: p.media_id.0,
            position_ms: p.position_ms,
            duration_ms: p.duration_ms,
            completed: p.completed,
            updated_at_ms: p.updated_at_ms,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPlayHistoryEntry {
    pub id: i64,
    pub media_id: String,
    pub started_at_ms: i64,
    pub played_ms: u64,
    pub completed: bool,
}

impl From<PlayHistoryEntry> for FfiPlayHistoryEntry {
    fn from(h: PlayHistoryEntry) -> Self {
        Self {
            id: h.id,
            media_id: h.media_id.0,
            started_at_ms: h.started_at_ms,
            played_ms: h.played_ms,
            completed: h.completed,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiDownloadRecord {
    pub id: String,
    pub media_id: String,
    pub plugin_id: String,
    pub provider_item_id: String,
    pub source_url: String,
    pub local_path: String,
    pub total_bytes: Option<u64>,
    pub downloaded_bytes: u64,
    pub etag: Option<String>,
    pub last_modified: Option<String>,
    pub sha256: Option<String>,
    pub status: FfiDownloadStatus,
    pub error_code: Option<String>,
    pub updated_at_ms: i64,
}

impl From<DownloadRecord> for FfiDownloadRecord {
    fn from(d: DownloadRecord) -> Self {
        Self {
            id: d.id,
            media_id: d.media_id.0,
            plugin_id: d.plugin_id,
            provider_item_id: d.provider_item_id,
            source_url: d.source_url,
            local_path: d.local_path,
            total_bytes: d.total_bytes,
            downloaded_bytes: d.downloaded_bytes,
            etag: d.etag,
            last_modified: d.last_modified,
            sha256: d.sha256,
            status: d.status.into(),
            error_code: d.error_code,
            updated_at_ms: d.updated_at_ms,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiOfflineAction {
    Cancel,
    Retry,
    Remove,
}

impl From<FfiOfflineAction> for OfflineAction {
    fn from(action: FfiOfflineAction) -> Self {
        match action {
            FfiOfflineAction::Cancel => Self::Cancel,
            FfiOfflineAction::Retry => Self::Retry,
            FfiOfflineAction::Remove => Self::Remove,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiOfflineEntry {
    pub id: String,
    pub version: String,
    pub item: FfiMediaItem,
    pub status: FfiDownloadStatus,
    pub downloaded_bytes: u64,
    pub total_bytes: Option<u64>,
    pub reclaimable_bytes: u64,
    pub playable: bool,
    pub can_cancel: bool,
    pub can_retry: bool,
    pub can_remove: bool,
}

impl From<OfflineEntry> for FfiOfflineEntry {
    fn from(entry: OfflineEntry) -> Self {
        Self {
            id: entry.id,
            version: entry.version,
            item: entry.item.into(),
            status: entry.status.into(),
            downloaded_bytes: entry.downloaded_bytes,
            total_bytes: entry.total_bytes,
            reclaimable_bytes: entry.reclaimable_bytes,
            playable: entry.playable,
            can_cancel: entry.can_cancel,
            can_retry: entry.can_retry,
            can_remove: entry.can_remove,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiCatalogItemRef {
    pub provider_id: String,
    pub kind: String,
    pub title: String,
    pub subtitle: Option<String>,
    pub artwork_url: Option<String>,
    pub explicit: Option<bool>,
}

impl From<CatalogItemRef> for FfiCatalogItemRef {
    fn from(i: CatalogItemRef) -> Self {
        Self {
            provider_id: i.provider_id,
            kind: i.kind,
            title: i.title,
            subtitle: i.subtitle,
            artwork_url: i.artwork_url,
            explicit: i.explicit,
        }
    }
}

impl From<FfiCatalogItemRef> for CatalogItemRef {
    fn from(i: FfiCatalogItemRef) -> Self {
        Self {
            provider_id: i.provider_id,
            kind: i.kind,
            title: i.title,
            subtitle: i.subtitle,
            artwork_url: i.artwork_url,
            explicit: i.explicit,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiCatalogShelf {
    pub id: Option<String>,
    pub title: String,
    pub subtitle: Option<String>,
    pub items: Vec<FfiCatalogItemRef>,
}

impl From<CatalogShelf> for FfiCatalogShelf {
    fn from(s: CatalogShelf) -> Self {
        Self {
            id: s.id,
            title: s.title,
            subtitle: s.subtitle,
            items: s.items.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<FfiCatalogShelf> for CatalogShelf {
    fn from(s: FfiCatalogShelf) -> Self {
        Self {
            id: s.id,
            title: s.title,
            subtitle: s.subtitle,
            items: s.items.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiHomeCatalogShelf {
    pub plugin_id: String,
    pub shelf: FfiCatalogShelf,
}

impl From<HomeCatalogShelf> for FfiHomeCatalogShelf {
    fn from(s: HomeCatalogShelf) -> Self {
        Self {
            plugin_id: s.plugin_id,
            shelf: s.shelf.into(),
        }
    }
}

impl From<FfiHomeCatalogShelf> for HomeCatalogShelf {
    fn from(s: FfiHomeCatalogShelf) -> Self {
        Self {
            plugin_id: s.plugin_id,
            shelf: s.shelf.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiHomeResumeEntry {
    pub item: FfiMediaItem,
    pub progress: FfiPlaybackProgress,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiHomeSnapshot {
    pub universe: FfiUniverse,
    pub resume_items: Vec<FfiHomeResumeEntry>,
    pub random_pick: Option<FfiMediaItem>,
    pub recent_items: Vec<FfiMediaItem>,
    pub catalog_shelves: Vec<FfiHomeCatalogShelf>,
    pub version: u64,
}

impl From<HomeSnapshot> for FfiHomeSnapshot {
    fn from(s: HomeSnapshot) -> Self {
        Self {
            universe: s.universe.into(),
            resume_items: s
                .resume_items
                .into_iter()
                .map(|(item, progress)| FfiHomeResumeEntry {
                    item: item.into(),
                    progress: progress.into(),
                })
                .collect(),
            random_pick: s.random_pick.map(Into::into),
            recent_items: s.recent_items.into_iter().map(Into::into).collect(),
            catalog_shelves: s.catalog_shelves.into_iter().map(Into::into).collect(),
            version: s.version,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiHistoryEntryWithItem {
    pub entry: FfiPlayHistoryEntry,
    pub item: FfiMediaItem,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMusicOverview {
    pub saved_tracks: i64,
    pub liked_tracks: i64,
    pub has_history: bool,
    pub has_albums: bool,
    pub has_artists: bool,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiListeningEntry {
    pub track: FfiMediaItem,
    pub occurrence: Option<i64>,
    pub started_at_ms: Option<i64>,
    pub plays: i64,
    pub delta: Option<i64>,
}

impl From<vehicoule_core::db::ListeningEntry> for FfiListeningEntry {
    fn from(entry: vehicoule_core::db::ListeningEntry) -> Self {
        Self {
            track: entry.track.into(),
            occurrence: entry.occurrence,
            started_at_ms: entry.started_at_ms,
            plays: entry.plays,
            delta: entry.delta,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMusicPage {
    pub tracks: Vec<FfiMediaItem>,
    pub overview: Option<FfiMusicOverview>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMusicPlaylist {
    pub id: String,
    pub title: String,
    pub version: String,
    pub count: u32,
    pub cover_id: Option<String>,
}

impl From<MusicPlaylist> for FfiMusicPlaylist {
    fn from(playlist: MusicPlaylist) -> Self {
        Self {
            id: playlist.id,
            title: playlist.title,
            version: playlist.version,
            count: playlist.count,
            cover_id: playlist.cover_id,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMusicPlaylistPage {
    pub playlist: FfiMusicPlaylist,
    pub tracks: Vec<FfiMediaItem>,
}

impl From<MusicPlaylistPage> for FfiMusicPlaylistPage {
    fn from(page: MusicPlaylistPage) -> Self {
        Self {
            playlist: page.playlist.into(),
            tracks: page.tracks.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPlaylistAction {
    Create,
    Rename,
    Append,
    Remove,
    Move,
    Delete,
}

impl From<FfiPlaylistAction> for PlaylistAction {
    fn from(action: FfiPlaylistAction) -> Self {
        match action {
            FfiPlaylistAction::Create => Self::Create,
            FfiPlaylistAction::Rename => Self::Rename,
            FfiPlaylistAction::Append => Self::Append,
            FfiPlaylistAction::Remove => Self::Remove,
            FfiPlaylistAction::Move => Self::Move,
            FfiPlaylistAction::Delete => Self::Delete,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPlaylistEdit {
    pub action: FfiPlaylistAction,
    pub id: Option<String>,
    pub version: Option<String>,
    pub title: Option<String>,
    pub track_id: Option<String>,
    pub position: Option<u32>,
    pub target: Option<u32>,
}

impl From<FfiPlaylistEdit> for PlaylistEdit {
    fn from(edit: FfiPlaylistEdit) -> Self {
        Self {
            action: edit.action.into(),
            id: edit.id,
            version: edit.version,
            title: edit.title,
            track_id: edit.track_id,
            position: edit.position,
            target: edit.target,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPlaylistResult {
    pub stale: bool,
    pub id: Option<String>,
}

impl From<PlaylistEditResult> for FfiPlaylistResult {
    fn from(result: PlaylistEditResult) -> Self {
        Self {
            stale: result.stale,
            id: result.id,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiLibrarySnapshot {
    pub universe: FfiUniverse,
    pub liked_items: Vec<FfiMediaItem>,
    pub collections: Vec<FfiCollection>,
    pub recent_history: Vec<FfiHistoryEntryWithItem>,
    pub downloads: Vec<FfiDownloadRecord>,
    pub version: u64,
}

impl From<LibrarySnapshot> for FfiLibrarySnapshot {
    fn from(s: LibrarySnapshot) -> Self {
        Self {
            universe: s.universe.into(),
            liked_items: s.liked_items.into_iter().map(Into::into).collect(),
            collections: s.collections.into_iter().map(Into::into).collect(),
            recent_history: s
                .recent_history
                .into_iter()
                .map(|(entry, item)| FfiHistoryEntryWithItem {
                    entry: entry.into(),
                    item: item.into(),
                })
                .collect(),
            downloads: s.downloads.into_iter().map(Into::into).collect(),
            version: s.version,
        }
    }
}

/// Typed player error variant exposed on [`FfiPlayerSnapshot`] so UI localizes cleanly
/// without receiving raw English `Display` strings (`AGENTS.md` §4).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPlayerError {
    NoActiveProvider,
    NoMatch,
    MatchNeedsReview,
    Revoked,
    Offline,
    UpstreamTimeout,
    PolicyDenied,
    HttpStatus { status: u16 },
    Playback,
    Storage,
    Io,
    Plugin,
}

impl From<CoreError> for FfiPlayerError {
    fn from(err: CoreError) -> Self {
        match err {
            CoreError::NoActiveProvider => Self::NoActiveProvider,
            CoreError::NoMatch => Self::NoMatch,
            CoreError::MatchNeedsReview => Self::MatchNeedsReview,
            CoreError::Revoked => Self::Revoked,
            CoreError::Egress(EgressError::Revoked) => Self::Revoked,
            CoreError::Egress(EgressError::Offline(_)) => Self::Offline,
            CoreError::Egress(EgressError::UpstreamTimeout(_) | EgressError::DeadlineExceeded) => {
                Self::UpstreamTimeout
            }
            CoreError::Egress(EgressError::PolicyDenied(_) | EgressError::TooManyRedirects) => {
                Self::PolicyDenied
            }
            CoreError::Egress(EgressError::HttpStatus(status)) => Self::HttpStatus { status },
            CoreError::Egress(_) => Self::Playback,
            CoreError::Playback(_)
            | CoreError::PlatformPlayerUnavailable
            | CoreError::DownloadCancelled => Self::Playback,
            CoreError::Storage(_) | CoreError::BackupFormat(_) => Self::Storage,
            CoreError::Io(_) | CoreError::NotFound(_) | CoreError::InvalidInput(_) => Self::Io,
            CoreError::Provider(_) => Self::Plugin,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiPlayerSnapshot {
    pub current_item: Option<FfiMediaItem>,
    pub load_id: Option<u64>,
    pub state: FfiPlaybackState,
    pub toggle_will_pause: bool,
    pub seekable: bool,
    pub repeat_mode: FfiRepeatMode,
    pub shuffle: bool,
    pub volume: f32,
    pub accent: FfiAccentSeed,
    pub last_error: Option<FfiPlayerError>,
    pub version: u64,
}

impl From<PlayerSnapshot> for FfiPlayerSnapshot {
    fn from(s: PlayerSnapshot) -> Self {
        Self {
            current_item: s.current_item.map(Into::into),
            load_id: s.load_id,
            state: s.state.into(),
            toggle_will_pause: s.toggle_will_pause,
            seekable: s.seekable,
            repeat_mode: s.repeat_mode.into(),
            shuffle: s.shuffle,
            volume: s.volume,
            accent: s.accent.into(),
            last_error: s.last_error.map(Into::into),
            version: s.version,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiQueueEntry {
    pub entry_id: u64,
    pub media_id: String,
    pub title: String,
    pub artists: Vec<String>,
    pub album: Option<String>,
    pub duration_ms: Option<u64>,
    pub artwork_url: Option<String>,
}

impl From<QueueEntry> for FfiQueueEntry {
    fn from(q: QueueEntry) -> Self {
        Self {
            entry_id: q.entry_id,
            media_id: q.media_id.0,
            title: q.title,
            artists: q.artists,
            album: q.album,
            duration_ms: q.duration_ms,
            artwork_url: q.artwork_url,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiQueueSnapshot {
    pub entries: Vec<FfiQueueEntry>,
    pub current_index: Option<u64>,
    pub current_entry_id: Option<u64>,
    pub pre_resolved_next: bool,
    pub version: u64,
}

impl From<QueueSnapshot> for FfiQueueSnapshot {
    fn from(s: QueueSnapshot) -> Self {
        Self {
            entries: s.entries.into_iter().map(Into::into).collect(),
            current_index: s.current_index.map(|i| i as u64),
            current_entry_id: s.current_entry_id,
            pre_resolved_next: s.pre_resolved_next,
            version: s.version,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FfiPlayheadSnapshot {
    pub load_id: u64,
    pub position_ms: u64,
    pub buffered_ms: u64,
    pub duration_ms: Option<u64>,
    pub is_playing: bool,
    pub updated_at_ms: i64,
}

impl From<PlayheadSnapshot> for FfiPlayheadSnapshot {
    fn from(p: PlayheadSnapshot) -> Self {
        Self {
            load_id: p.load_id,
            position_ms: p.position_ms,
            buffered_ms: p.buffered_ms,
            duration_ms: p.duration_ms,
            is_playing: p.is_playing,
            updated_at_ms: p.updated_at_ms,
        }
    }
}

impl From<FfiPlayheadSnapshot> for PlayheadSnapshot {
    fn from(p: FfiPlayheadSnapshot) -> Self {
        Self {
            load_id: p.load_id,
            position_ms: p.position_ms,
            buffered_ms: p.buffered_ms,
            duration_ms: p.duration_ms,
            is_playing: p.is_playing,
            updated_at_ms: p.updated_at_ms,
            ..Self::default()
        }
    }
}

/// Policy-enforced playback source handed to Android Media3 (`VehicouleDataSource`).
/// Remote streams carry an opaque host-minted `stream_token` (never a raw URL) so players
/// can only open bytes through `VehicouleHost::open_playback_stream` (`docs/PLAN.md` §4.4).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPlaybackSource {
    RemoteStream {
        stream_token: String,
        plugin_id: String,
        mime: String,
        content_length: Option<u64>,
    },
    LocalFile {
        path: String,
    },
}

/// Input parameters for starting or resuming an offline download over `vehicoule-egress`.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiDownloadParams {
    pub download_id: String,
    pub media_id: String,
    pub plugin_id: String,
    pub provider_item_id: String,
    pub source_url: String,
    pub file_name: String,
    pub expected_identity: Option<StreamIdentity>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiCachedArtwork {
    pub path: String,
    pub accent: FfiAccentSeed,
    pub bytes_len: u64,
}

impl From<CachedArtwork> for FfiCachedArtwork {
    fn from(a: CachedArtwork) -> Self {
        Self {
            path: a.path.to_string_lossy().to_string(),
            accent: a.accent.into(),
            bytes_len: a.bytes_len,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiLyricMatch {
    pub plugin_id: String,
    pub provider_name: String,
    pub provider_id: String,
    pub title: String,
    pub artists: Vec<String>,
    pub album: Option<String>,
    pub duration_ms: Option<u64>,
}

impl From<LyricMatch> for FfiLyricMatch {
    fn from(m: LyricMatch) -> Self {
        let cand = m.candidate;
        Self {
            plugin_id: m.plugin_id,
            provider_name: m.provider_name,
            provider_id: cand.provider_id,
            title: cand.title,
            artists: cand.artists,
            album: cand.album,
            duration_ms: cand.duration_ms,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiRemoteSearchHit {
    pub plugin_id: String,
    pub provider_name: String,
    pub provider_id: String,
    pub item: FfiMediaItem,
    pub preview_url: Option<String>,
}

impl From<RemoteSearchHit> for FfiRemoteSearchHit {
    fn from(hit: RemoteSearchHit) -> Self {
        Self {
            plugin_id: hit.plugin_id,
            provider_name: hit.provider_name,
            provider_id: hit.provider_id,
            item: hit.item.into(),
            preview_url: hit.preview_url,
        }
    }
}

impl From<FfiRemoteSearchHit> for RemoteSearchHit {
    fn from(hit: FfiRemoteSearchHit) -> Self {
        Self {
            plugin_id: hit.plugin_id,
            provider_name: hit.provider_name,
            provider_id: hit.provider_id,
            item: hit.item.into(),
            preview_url: hit.preview_url,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiFailedProvider {
    pub plugin_id: String,
    pub name: String,
}

impl From<FailedProvider> for FfiFailedProvider {
    fn from(f: FailedProvider) -> Self {
        Self {
            plugin_id: f.plugin_id,
            name: f.name,
        }
    }
}

impl From<FfiFailedProvider> for FailedProvider {
    fn from(f: FfiFailedProvider) -> Self {
        Self {
            plugin_id: f.plugin_id,
            name: f.name,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiUnifiedSearchResults {
    pub query: String,
    pub local_items: Vec<FfiMediaItem>,
    pub remote_items: Vec<FfiRemoteSearchHit>,
    pub lyric_matches: Vec<FfiLyricMatch>,
    pub failed_providers: Vec<FfiFailedProvider>,
}

impl From<UnifiedSearchResults> for FfiUnifiedSearchResults {
    fn from(r: UnifiedSearchResults) -> Self {
        Self {
            query: r.query,
            local_items: r.local_items.into_iter().map(Into::into).collect(),
            remote_items: r.remote_items.into_iter().map(Into::into).collect(),
            failed_providers: r.failed_providers.into_iter().map(Into::into).collect(),
            lyric_matches: r.lyric_matches.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiBackupImportStats {
    pub media_items: u64,
    pub provider_refs: u64,
    pub collections: u64,
    pub collection_items: u64,
    pub playback_progress: u64,
    pub play_history: u64,
}

impl From<BackupImportStats> for FfiBackupImportStats {
    fn from(s: BackupImportStats) -> Self {
        Self {
            media_items: s.media_items as u64,
            provider_refs: s.provider_refs as u64,
            collections: s.collections as u64,
            collection_items: s.collection_items as u64,
            playback_progress: s.playback_progress as u64,
            play_history: s.play_history as u64,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiCatalogHomePage {
    pub plugin_id: String,
    pub shelves: Vec<FfiCatalogShelf>,
    pub continuation: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiCatalogCollectionPage {
    pub provider_id: String,
    pub title: String,
    pub subtitle: Option<String>,
    pub year: Option<u32>,
    pub artwork_url: Option<String>,
    pub description: Option<String>,
    pub tracks: Vec<FfiMediaItem>,
    pub shelves: Vec<FfiCatalogShelf>,
    pub continuation: Option<String>,
}

/// Identifies which scoped snapshot channel updated for [`crate::SnapshotObserver`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSnapshotKind {
    Home,
    Library,
    Player,
    Queue,
    PausedPlayhead,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiLyrics {
    pub plugin_id: String,
    pub provider_id: String,
    pub track_name: String,
    pub artist_name: String,
    pub album_name: Option<String>,
    pub duration_ms: Option<u64>,
    pub instrumental: bool,
    pub plain_lyrics: Option<String>,
    pub synced_lyrics: Option<String>,
    pub has_word_sync: Option<bool>,
}

impl FfiLyrics {
    pub fn from_pair((plugin_id, out): (String, LyricsOutput)) -> Self {
        Self {
            plugin_id,
            provider_id: out.provider_id,
            track_name: out.track_name,
            artist_name: out.artist_name,
            album_name: out.album_name,
            duration_ms: out.duration_ms,
            instrumental: out.instrumental,
            plain_lyrics: out.plain_lyrics,
            synced_lyrics: out.synced_lyrics,
            has_word_sync: out.has_word_sync,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiTopPlayedEntry {
    pub item: FfiMediaItem,
    pub play_count: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiLocalFolder {
    pub id: String,
    pub title: String,
    pub uri: String,
    pub count: u64,
    pub revoked: bool,
    pub failed: bool,
}

impl From<LocalFolder> for FfiLocalFolder {
    fn from(f: LocalFolder) -> Self {
        Self {
            id: f.id,
            title: f.title,
            uri: f.uri,
            count: f.count,
            revoked: f.revoked,
            failed: f.failed,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiAppTheme {
    System,
    Zinc,
    Graphite,
}

impl From<vehicoule_core::AppTheme> for FfiAppTheme {
    fn from(value: vehicoule_core::AppTheme) -> Self {
        match value {
            vehicoule_core::AppTheme::System => Self::System,
            vehicoule_core::AppTheme::Zinc => Self::Zinc,
            vehicoule_core::AppTheme::Graphite => Self::Graphite,
        }
    }
}

impl From<FfiAppTheme> for vehicoule_core::AppTheme {
    fn from(value: FfiAppTheme) -> Self {
        match value {
            FfiAppTheme::System => Self::System,
            FfiAppTheme::Zinc => Self::Zinc,
            FfiAppTheme::Graphite => Self::Graphite,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiAppLanguage {
    System,
    En,
    Fr,
}

impl From<vehicoule_core::AppLanguage> for FfiAppLanguage {
    fn from(value: vehicoule_core::AppLanguage) -> Self {
        match value {
            vehicoule_core::AppLanguage::System => Self::System,
            vehicoule_core::AppLanguage::En => Self::En,
            vehicoule_core::AppLanguage::Fr => Self::Fr,
        }
    }
}

impl From<FfiAppLanguage> for vehicoule_core::AppLanguage {
    fn from(value: FfiAppLanguage) -> Self {
        match value {
            FfiAppLanguage::System => Self::System,
            FfiAppLanguage::En => Self::En,
            FfiAppLanguage::Fr => Self::Fr,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FfiAppSettings {
    pub theme: FfiAppTheme,
    pub language: FfiAppLanguage,
}

impl From<vehicoule_core::AppSettings> for FfiAppSettings {
    fn from(value: vehicoule_core::AppSettings) -> Self {
        Self {
            theme: value.theme.into(),
            language: value.language.into(),
        }
    }
}

impl From<FfiAppSettings> for vehicoule_core::AppSettings {
    fn from(value: FfiAppSettings) -> Self {
        Self {
            theme: value.theme.into(),
            language: value.language.into(),
        }
    }
}
