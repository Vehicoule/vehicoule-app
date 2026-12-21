//! Pure domain core: 3-universe MediaId/ProviderRef identities, SQLite (WAL + FTS5) library,
//! Contract `1.1` catalog service, deterministic recording matcher, playback coordinator,
//! scoped snapshots, egress-backed artwork LRU cache + OkLab accent extractor, and downloads.
//!
//! Strictly decoupled from UI, Wasm runtimes (`wasmi`), and platform players (`libmpv`/Media3).

pub mod artwork;
pub mod catalog;
pub mod db;
pub mod downloads;
pub mod error;
pub mod fingerprint;
pub mod gateway;
pub mod matcher;
pub mod model;
pub mod palette;
pub mod playback;
pub mod snapshots;

pub use vehicoule_contract as contract;
pub use vehicoule_egress::CallCancel;

pub use artwork::{
    ArtworkCache, CachedArtwork, DEFAULT_MAX_ARTWORK_BYTES, EMBEDDED_ART_URL_PREFIX,
    MAX_EMBEDDED_ART_BYTES,
};
pub use catalog::{
    CatalogService, FailedProvider, LyricMatch, RemoteSearchHit, UnifiedSearchResults,
};
pub use db::{
    BackupDocument, BackupImportStats, LibraryStore, LocalFolder, MAX_BACKUP_JSON_BYTES,
    MusicPlaylist, MusicPlaylistPage, PlaylistAction, PlaylistEdit, PlaylistEditResult,
    encode_preview_url_extra,
};
pub use downloads::{
    DownloadManager, DownloadParams, OfflineAction, OfflineActionOutcome, OfflineEntry,
    ReservedSavedTrackRetry,
};
pub use error::CoreError;
pub use fingerprint::{
    AudioFingerprint, DecodedAudioExcerpt, FINGERPRINT_SAMPLE_RATE, FingerprintConfig, compare_pcm,
    compare_pcm_with_config, decode_wav_to_mono_8khz,
};
pub use gateway::{BoxFuture, ProviderDescriptor, ProviderGateway};
pub use matcher::{
    AudioVerificationOutcome, MatchDecision, MatchOutcome, MatchTarget, ScoredCandidate,
    apply_audio_verification, rank_candidates,
};
pub use model::{
    AccentSeed, AppLanguage, AppSettings, AppTheme, BRAND_ACCENT_SEED_RGB, Collection,
    CollectionItem, CollectionKind, DownloadRecord, DownloadStatus, InstalledPluginRecord, MediaId,
    MediaItem, MediaKind, PendingPluginUpdate, PlayHistoryEntry, PlaybackProgress, ProviderRef,
    RefRole, RepeatMode, Universe,
};
pub use palette::{
    AccentPalette, decode_and_extract_accent, extract_accent_from_bytes, rgb_to_hex,
    wcag_contrast_ratio,
};
pub use playback::{
    AudioExcerptDecoder, AudioVerificationRequest, AudioVerifier, BackendEvent, CoordinatorConfig,
    DEFAULT_PROGRESS_PERSIST_INTERVAL, PlaybackBackend, PlaybackCoordinator, PlaybackSource,
    PlaybackState, PlayheadSnapshot, StreamUrlCache, build_acoustic_audio_verifier,
};
pub use snapshots::{
    HomeCatalogShelf, HomeSnapshot, LibrarySnapshot, PlayerSnapshot, QueueEntry, QueueSnapshot,
    SnapshotHub,
};
