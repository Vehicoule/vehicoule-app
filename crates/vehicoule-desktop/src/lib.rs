//! Pure-Rust desktop host library orchestrating `vehicoule-core`, `vehicoule-plugins-host`,
//! `vehicoule-plugin-gateway`, and LGPL `vehicoule-playback-desktop` (`libmpv 0.42`).
//!
//! Consumed by native Desktop shells and the shared `nsh` content layer.

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use tokio::sync::watch;
use vehicoule_core::{
    AccentPalette, AccentSeed, ArtworkCache, CoordinatorConfig, CoreError,
    DEFAULT_MAX_ARTWORK_BYTES, HomeSnapshot, LibraryStore, MediaId, MediaItem, MediaKind,
    PlaybackCoordinator, PlayerSnapshot, PlayheadSnapshot, ProviderDescriptor, ProviderGateway,
    QueueSnapshot, RepeatMode, SnapshotHub, Universe,
};
use vehicoule_playback_desktop::{MpvConfig, MpvPlaybackBackend};
use vehicoule_plugin_gateway::PluginRuntimeGateway;
use vehicoule_plugins_host::{Limits, PluginRuntime};

/// Default artwork LRU cache cap (64 MiB).
pub const DESKTOP_ARTWORK_CACHE_BYTES: u64 = 64 * 1024 * 1024;

/// Configuration for opening [`DesktopHost`].
#[derive(Debug, Clone)]
pub struct DesktopConfig {
    /// Directory holding `library.db` (SQLite WAL+FTS5) and `trust/` (TUF-lite `TrustStateStore`).
    pub data_dir: PathBuf,
    /// Directory backing `ArtworkCache` on local disk.
    pub artwork_cache_dir: PathBuf,
    /// Maximum disk budget for the LRU artwork cache.
    pub artwork_max_bytes: u64,
    /// Authorized local directories (downloads + watched folders). Local files outside these
    /// roots are refused fail-closed before reaching `libmpv`.
    pub allowed_local_roots: Vec<PathBuf>,
    /// Uses `libmpv` `ao=null` headless audio output (unit tests only).
    #[cfg(test)]
    pub(crate) mpv_audio_null: bool,
}

impl DesktopConfig {
    /// Creates a standard production desktop configuration rooted at `data_dir` and `artwork_cache_dir`.
    pub fn new(data_dir: impl Into<PathBuf>, artwork_cache_dir: impl Into<PathBuf>) -> Self {
        Self {
            data_dir: data_dir.into(),
            artwork_cache_dir: artwork_cache_dir.into(),
            artwork_max_bytes: DESKTOP_ARTWORK_CACHE_BYTES.max(DEFAULT_MAX_ARTWORK_BYTES as u64),
            allowed_local_roots: Vec::new(),
            #[cfg(test)]
            mpv_audio_null: false,
        }
    }
}

/// Metadata attached when ingesting a local audio file via [`DesktopHost::ingest_local_audio`].
#[derive(Debug, Clone, Default)]
pub struct LocalAudioMetadata {
    pub title: String,
    pub artists: Vec<String>,
    pub album: Option<String>,
    pub duration_ms: Option<u64>,
}

/// Snapshot of the active player enriched with fresh SQLite `liked` status and WCAG accent palette.
#[derive(Debug, Clone)]
pub struct DesktopPlayerState {
    pub snapshot: PlayerSnapshot,
    pub playhead: PlayheadSnapshot,
    pub current_liked: bool,
    pub artwork_path: Option<PathBuf>,
    pub accent_palette: AccentPalette,
}

/// Local-first desktop engine wiring SQLite, `wasmi` plugins, `ArtworkCache`,
/// and hardened LGPL `libmpv 0.42` playback.
pub struct DesktopHost {
    store: LibraryStore,
    gateway: Arc<PluginRuntimeGateway>,
    artwork: Arc<ArtworkCache>,
    snapshots: SnapshotHub,
    playback: PlaybackCoordinator,
    playhead_rx: watch::Receiver<PlayheadSnapshot>,
    // Declared last so `playback` (and `MpvPlaybackBackend`) and `gateway` always drop
    // before the Tokio runtime shuts down.
    tokio: tokio::runtime::Runtime,
}

impl DesktopHost {
    /// Opens the desktop engine. Propagates [`MpvPlaybackBackend::new`] failures directly
    /// instead of silently falling back to a muted no-op player (`docs/NOTES.md`).
    pub fn open(config: DesktopConfig) -> Result<Self, CoreError> {
        std::fs::create_dir_all(&config.data_dir)?;
        std::fs::create_dir_all(&config.artwork_cache_dir)?;

        let tokio = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("vehicoule-desktop")
            .enable_all()
            .build()
            .map_err(|e| CoreError::Io(format!("failed to start tokio runtime: {e}")))?;

        let store = LibraryStore::open(config.data_dir.join("library.db"))?;
        let plugins = Arc::new(PluginRuntime::with_trust_dir(
            Limits::default(),
            Some(config.data_dir.join("trust")),
        ));
        let gateway = Arc::new(PluginRuntimeGateway::new(
            Arc::clone(&plugins),
            tokio.handle().clone(),
        ));
        let artwork = Arc::new(ArtworkCache::new(
            &config.artwork_cache_dir,
            config.artwork_max_bytes,
        )?);
        let snapshots = SnapshotHub::new();

        #[cfg(test)]
        let audio_null = config.mpv_audio_null;
        #[cfg(not(test))]
        let audio_null = false;

        let backend = Arc::new(MpvPlaybackBackend::new(
            tokio.handle().clone(),
            MpvConfig { audio_null },
        )?);

        let coord_cfg = CoordinatorConfig {
            allowed_local_roots: config.allowed_local_roots,
            ..CoordinatorConfig::default()
        };
        let playback = {
            let _guard = tokio.enter();
            PlaybackCoordinator::spawn(
                store.clone(),
                gateway.clone(),
                backend,
                snapshots.clone(),
                coord_cfg,
            )
        };
        let playhead_rx = playback.playhead_watch();

        let host = Self {
            store,
            gateway,
            artwork,
            snapshots,
            playback,
            playhead_rx,
            tokio,
        };
        let _ = host.refresh_home(Universe::Music);
        Ok(host)
    }

    pub fn store(&self) -> &LibraryStore {
        &self.store
    }

    pub fn snapshots(&self) -> &SnapshotHub {
        &self.snapshots
    }

    pub fn artwork(&self) -> &Arc<ArtworkCache> {
        &self.artwork
    }

    pub fn active_providers(&self) -> Vec<ProviderDescriptor> {
        self.gateway.active_providers()
    }

    /// Reads the latest decoupled 4 Hz playhead state without locking the command actor.
    pub fn playhead_snapshot(&self) -> PlayheadSnapshot {
        (*self.playhead_rx.borrow()).for_load(self.snapshots.player_load_id())
    }

    /// Returns the current player state with fresh SQLite `liked` status and WCAG accent palette.
    pub fn player_state(&self) -> DesktopPlayerState {
        let mut snapshot = self.snapshots.player_snapshot();
        let playhead = (*self.playhead_rx.borrow()).for_load(snapshot.load_id);

        // Always read mutable `liked` from SQLite, never from a stale queue clone (`docs/NOTES.md`).
        let current_liked = snapshot
            .current_item
            .as_ref()
            .and_then(|item| self.store.get_media_item(&item.id).ok().flatten())
            .map(|fresh| fresh.liked)
            .unwrap_or(false);

        let cached_art = snapshot.current_item.as_ref().and_then(|item| {
            let url = item.artwork_url.as_deref()?;
            let Some(plugin_id) = &item.artwork_plugin_id else {
                return self.artwork.get_cached(url);
            };
            let (egress, grant) = self.gateway.egress_for(plugin_id)?;
            self.artwork
                .get_cached_for_plugin(plugin_id, url, &egress, &grant)
        });

        let artwork_path = cached_art.as_ref().map(|cached| cached.path.clone());

        // Derive accent strictly from the active track's cached artwork (falling back to brand
        // `#5B7CFA` when uncached or low-chroma) so track transitions never leak a prior accent.
        let effective_accent = cached_art
            .as_ref()
            .map(|cached| cached.accent)
            .unwrap_or_else(AccentSeed::brand_fallback);
        snapshot.accent = effective_accent;

        DesktopPlayerState {
            snapshot,
            playhead,
            current_liked,
            artwork_path,
            accent_palette: AccentPalette::from_seed(effective_accent),
        }
    }

    /// Returns the current Up Next queue snapshot.
    pub fn queue_snapshot(&self) -> QueueSnapshot {
        self.snapshots.queue_snapshot()
    }

    /// Rebuilds and returns the Home snapshot for `universe`.
    pub fn refresh_home(&self, universe: Universe) -> Result<HomeSnapshot, CoreError> {
        self.tokio.block_on(
            self.snapshots
                .refresh_home(&self.store, universe, Vec::new()),
        )
    }

    /// Returns the cached local artwork file path if `url_or_key` is already cached on disk.
    pub fn artwork_path_for(&self, url_or_key: &str) -> Option<PathBuf> {
        Some(self.artwork.get_cached(url_or_key)?.path)
    }

    /// Stores validated local artwork bytes into the disk LRU cache and returns
    /// `(cached_path, extracted_oklab_accent)`.
    pub fn cache_local_artwork(
        &self,
        key_seed: &str,
        bytes: &[u8],
    ) -> Result<(PathBuf, AccentSeed), CoreError> {
        let cached = self.artwork.store_bytes(key_seed, bytes)?;
        Ok((cached.path, cached.accent))
    }

    /// Replaces the playback queue and starts playing at `start_index`.
    pub fn play_queue(&self, items: Vec<MediaItem>, start_index: usize) -> Result<(), CoreError> {
        self.tokio
            .block_on(self.playback.set_queue(items, start_index))
    }

    pub fn toggle_play_pause(&self) -> Result<(), CoreError> {
        self.tokio.block_on(self.playback.toggle_play_pause())
    }

    pub fn next(&self) -> Result<(), CoreError> {
        self.tokio.block_on(self.playback.next())
    }

    pub fn previous(&self) -> Result<(), CoreError> {
        self.tokio.block_on(self.playback.previous())
    }

    pub fn jump_to(&self, index: usize) -> Result<(), CoreError> {
        self.tokio.block_on(self.playback.jump_to(index))
    }

    pub fn seek(&self, position_ms: u64) -> Result<(), CoreError> {
        self.tokio.block_on(self.playback.seek(position_ms))
    }

    pub fn set_volume(&self, volume: f32) -> Result<(), CoreError> {
        self.tokio.block_on(self.playback.set_volume(volume))
    }

    pub fn set_repeat_mode(&self, mode: RepeatMode) -> Result<(), CoreError> {
        self.tokio.block_on(self.playback.set_repeat_mode(mode))
    }

    pub fn toggle_shuffle(&self) -> Result<(), CoreError> {
        self.tokio.block_on(self.playback.toggle_shuffle())
    }

    /// Atomically toggles `liked` for `media_id` in SQLite.
    pub fn toggle_like(&self, media_id: &MediaId) -> Result<bool, CoreError> {
        self.store
            .toggle_liked(media_id, now_ms())?
            .ok_or_else(|| CoreError::NotFound(media_id.0.clone()))
    }

    /// Lists media items in `universe` from SQLite, most recently updated first.
    pub fn list_items(
        &self,
        universe: Universe,
        limit: usize,
    ) -> Result<Vec<MediaItem>, CoreError> {
        self.store.list_media_items(universe, None, limit)
    }

    /// Ingests a real local audio file into SQLite and attaches a [`RefRole::LocalFile`]
    /// so `MpvPlaybackBackend` plays it exclusively through the hardened `vehicoule://` bridge.
    pub fn ingest_local_audio(
        &self,
        audio_path: &Path,
        metadata: LocalAudioMetadata,
        artwork_bytes: Option<&[u8]>,
    ) -> Result<MediaItem, CoreError> {
        let canonical = std::fs::canonicalize(audio_path)?;
        let canonical_str = canonical.to_string_lossy().into_owned();
        let ts = now_ms();

        let artwork_key = if let Some(bytes) = artwork_bytes {
            let key_seed = format!("local-artwork://{canonical_str}");
            let _ = self.cache_local_artwork(&key_seed, bytes)?;
            Some(key_seed)
        } else {
            None
        };

        let item = MediaItem {
            id: MediaId::new(),
            universe: Universe::Music,
            kind: MediaKind::Track,
            title: metadata.title,
            subtitle: None,
            artists: metadata.artists,
            album: metadata.album,
            album_id: None,
            track_number: None,
            disc_number: None,
            duration_ms: metadata.duration_ms,
            isrc: None,
            artwork_url: artwork_key,
            artwork_plugin_id: None,
            explicit: false,
            liked: false,
            liked_at_ms: None,
            created_at_ms: ts,
            updated_at_ms: ts,
        };
        let persisted = self.store.ingest_local_file_item(&canonical_str, item)?;
        let _ = self.refresh_home(Universe::Music);
        Ok(persisted)
    }
}

impl Drop for DesktopHost {
    fn drop(&mut self) {
        if let Err(error) = self.tokio.block_on(self.playback.shutdown()) {
            eprintln!("Could not finish saving playback on shutdown: {error}");
        }
    }
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::io::Write;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::time::Duration;

    use vehicoule_core::PlaybackState;

    use super::*;

    struct TempDir(PathBuf);

    impl TempDir {
        fn new(prefix: &str) -> Self {
            static SEQ: AtomicU64 = AtomicU64::new(0);
            let seq = SEQ.fetch_add(1, Ordering::Relaxed);
            let dir = std::env::temp_dir().join(format!(
                "vehicoule-desktop-{prefix}-{}-{}-{seq}",
                std::process::id(),
                now_ms()
            ));
            fs::create_dir_all(&dir).unwrap();
            Self(dir)
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    /// Writes a minimal valid 44.1 kHz mono 16-bit PCM WAV file (2.0 s) for real `libmpv` tests.
    fn write_test_wav(path: &Path) {
        let sample_rate: u32 = 44_100;
        let num_samples: u32 = sample_rate * 2;
        let data_bytes: u32 = num_samples * 2;
        let mut f = fs::File::create(path).unwrap();
        f.write_all(b"RIFF").unwrap();
        f.write_all(&(36 + data_bytes).to_le_bytes()).unwrap();
        f.write_all(b"WAVE").unwrap();
        f.write_all(b"fmt ").unwrap();
        f.write_all(&16u32.to_le_bytes()).unwrap();
        f.write_all(&1u16.to_le_bytes()).unwrap();
        f.write_all(&1u16.to_le_bytes()).unwrap();
        f.write_all(&sample_rate.to_le_bytes()).unwrap();
        f.write_all(&(sample_rate * 2).to_le_bytes()).unwrap();
        f.write_all(&2u16.to_le_bytes()).unwrap();
        f.write_all(&16u16.to_le_bytes()).unwrap();
        f.write_all(b"data").unwrap();
        f.write_all(&data_bytes.to_le_bytes()).unwrap();
        let samples = vec![0u8; data_bytes as usize];
        f.write_all(&samples).unwrap();
    }

    /// Minimal valid 1x1 chromatic PNG for testing `ArtworkCache` + OkLab accent wiring.
    const TEST_PNG_RED_1X1: &[u8] = &[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44,
        0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00, 0x90,
        0x77, 0x53, 0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41, 0x54, 0x08, 0xD7, 0x63, 0xF8,
        0xCF, 0xC0, 0x00, 0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D, 0xB0, 0x00, 0x00, 0x00,
        0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ];

    fn live_libmpv_required(lgpl_dir: Option<&str>, require_env: Option<&str>) -> bool {
        lgpl_dir.is_some_and(|v| !v.is_empty())
            || matches!(require_env, Some("1") | Some("true") | Some("TRUE"))
    }

    fn open_test_desktop_host(cfg: DesktopConfig) -> Option<DesktopHost> {
        match DesktopHost::open(cfg) {
            Ok(h) => Some(h),
            Err(CoreError::Playback(msg)) if msg.contains("libmpv") => {
                if live_libmpv_required(
                    std::env::var("LIBMPV_LGPL_DIR").ok().as_deref(),
                    std::env::var("VEHICOULE_REQUIRE_LIVE_LIBMPV")
                        .ok()
                        .as_deref(),
                ) {
                    panic!(
                        "live libmpv is required (LIBMPV_LGPL_DIR or VEHICOULE_REQUIRE_LIVE_LIBMPV) but DesktopHost::open failed: {msg}"
                    );
                }
                // Local builds without libmpv installed still verify compilation and error propagation.
                None
            }
            Err(other) => panic!("unexpected DesktopHost::open error: {other:?}"),
        }
    }

    #[test]
    fn live_libmpv_required_honors_ci_and_lgpl_env_flags() {
        assert!(!live_libmpv_required(None, None));
        assert!(!live_libmpv_required(Some(""), Some("0")));
        assert!(live_libmpv_required(Some("/nix/store/libmpv/lib"), None));
        assert!(live_libmpv_required(None, Some("1")));
        assert!(live_libmpv_required(None, Some("true")));
    }

    #[test]
    fn desktop_host_e2e_local_ingest_artwork_like_and_mpv_playback() {
        let tmp = TempDir::new("e2e");
        let media_dir = tmp.0.join("media");
        fs::create_dir_all(&media_dir).unwrap();

        let mut cfg = DesktopConfig::new(tmp.0.join("data"), tmp.0.join("artwork"));
        cfg.allowed_local_roots = vec![media_dir.clone()];
        cfg.mpv_audio_null = true;

        let Some(host) = open_test_desktop_host(cfg) else {
            return;
        };

        let wav = media_dir.join("sample.wav");
        write_test_wav(&wav);

        let track = host
            .ingest_local_audio(
                &wav,
                LocalAudioMetadata {
                    title: "Midnight Drive".into(),
                    artists: vec!["Kavinsky".into()],
                    album: Some("OutRun".into()),
                    duration_ms: Some(500),
                },
                Some(TEST_PNG_RED_1X1),
            )
            .unwrap();

        let listed = host.list_items(Universe::Music, 10).unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].id, track.id);

        let mut rx = host.snapshots().subscribe_player();
        host.play_queue(vec![track.clone()], 0).unwrap();

        // Wait deterministically for real libmpv playback to start or finish (no fixed sleeps).
        host.tokio.block_on(async {
            tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    {
                        let snap = rx.borrow();
                        let loaded = snap.current_item.as_ref().is_some_and(|i| i.id == track.id);
                        if loaded && snap.state == PlaybackState::Playing {
                            break;
                        }
                        if let Some(err) = &snap.last_error {
                            panic!("unexpected playback error during local E2E: {err:?}");
                        }
                    }
                    rx.changed().await.unwrap();
                }
            })
            .await
            .expect("timed out waiting for libmpv playback");
        });

        let state = host.player_state();
        assert!(state.snapshot.last_error.is_none());
        assert_eq!(
            state.snapshot.current_item.as_ref().map(|i| &i.id),
            Some(&track.id)
        );
        assert!(
            state
                .artwork_path
                .as_deref()
                .is_some_and(|p| p.starts_with(tmp.0.join("artwork")) && p.exists())
        );
        assert!(!state.snapshot.accent.is_fallback);
        assert!(!state.current_liked);

        // Like updates SQLite and is read fresh in player_state without replacing the queue.
        assert!(host.toggle_like(&track.id).unwrap());
        let after_like = host.player_state();
        assert!(after_like.current_liked);

        // Switching to a track without artwork resets dynamic accent cleanly to `#5B7CFA` fallback.
        let wav2 = media_dir.join("plain.wav");
        write_test_wav(&wav2);
        let plain_track = host
            .ingest_local_audio(
                &wav2,
                LocalAudioMetadata {
                    title: "Plain Track".into(),
                    artists: vec!["Local".into()],
                    ..LocalAudioMetadata::default()
                },
                None,
            )
            .unwrap();
        host.play_queue(vec![track, plain_track.clone()], 1)
            .unwrap();
        host.tokio.block_on(async {
            tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    if rx
                        .borrow()
                        .current_item
                        .as_ref()
                        .is_some_and(|i| i.id == plain_track.id)
                    {
                        break;
                    }
                    rx.changed().await.unwrap();
                }
            })
            .await
            .expect("timed out waiting for second track");
        });
        let plain_state = host.player_state();
        assert!(plain_state.artwork_path.is_none());
        assert!(plain_state.snapshot.accent.is_fallback);
    }

    #[test]
    fn desktop_host_refuses_local_audio_outside_allowed_roots_fail_closed() {
        let tmp = TempDir::new("fail-closed");
        let mut cfg = DesktopConfig::new(tmp.0.join("data"), tmp.0.join("artwork"));
        cfg.mpv_audio_null = true; // allowed_local_roots intentionally empty

        let Some(host) = open_test_desktop_host(cfg) else {
            return;
        };

        let wav = tmp.0.join("outside.wav");
        write_test_wav(&wav);
        let track = host
            .ingest_local_audio(
                &wav,
                LocalAudioMetadata {
                    title: "Blocked Track".into(),
                    artists: vec!["Local".into()],
                    ..LocalAudioMetadata::default()
                },
                None,
            )
            .unwrap();

        let mut rx = host.snapshots().subscribe_player();
        host.play_queue(vec![track], 0).unwrap();

        host.tokio.block_on(async {
            tokio::time::timeout(Duration::from_secs(3), async {
                loop {
                    if rx.borrow().last_error.is_some() {
                        break;
                    }
                    rx.changed().await.unwrap();
                }
            })
            .await
            .expect("expected fail-closed playback error for unauthorized local path");
        });

        let err = rx.borrow().last_error.clone();
        assert!(
            matches!(err, Some(CoreError::Playback(ref msg)) if msg.contains("authorized")),
            "expected authorized-root playback denial, got: {err:?}"
        );
    }
}
