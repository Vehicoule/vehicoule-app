//! Pure-Rust desktop host library orchestrating `vehicoule-core`, `vehicoule-plugins-host`,
//! `vehicoule-plugin-gateway`, and LGPL `vehicoule-playback-desktop` (`libmpv 0.42`).
//!
//! Provides the original Rust desktop API alongside the shared UniFFI host.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use time::OffsetDateTime;
use tokio::sync::watch;
use vehicoule_core::contract::{LyricsOutput, Manifest};
use vehicoule_core::{
    AccentPalette, AccentSeed, ArtworkCache, CallCancel, CatalogService, CoreError,
    DEFAULT_MAX_ARTWORK_BYTES, HomeSnapshot, LibraryStore, MediaId, MediaItem, MediaKind,
    PlaybackCoordinator, PlayerSnapshot, PlayheadSnapshot, ProviderDescriptor, ProviderGateway,
    QueueSnapshot, RepeatMode, SnapshotHub, Universe,
};
use vehicoule_playback_desktop::{MpvConfig, start_desktop_playback};
use vehicoule_plugin_gateway::PluginRuntimeGateway;
use vehicoule_plugins_host::{HostError, Limits, PluginRuntime};

const CATALOG_TRUST_ANCHOR: &str = include_str!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../../vehicoule-plugins/catalog/trust-anchor.json"
));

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
    plugins: Option<Arc<PluginRuntime>>,
    plugin_changes: Mutex<()>,
    gateway: Arc<dyn ProviderGateway>,
    catalog: CatalogService,
    artwork: Arc<ArtworkCache>,
    snapshots: SnapshotHub,
    playback: PlaybackCoordinator,
    playhead_rx: watch::Receiver<PlayheadSnapshot>,
    // Declared last so `playback` (and `MpvPlaybackBackend`) and `gateway` always drop
    // before the Tokio runtime shuts down.
    tokio: tokio::runtime::Runtime,
}

impl DesktopHost {
    /// Opens the desktop engine. Propagates [`start_desktop_playback`] failures directly
    /// instead of silently falling back to a muted no-op player (`docs/NOTES.md`).
    pub fn open(config: DesktopConfig) -> Result<Self, CoreError> {
        let trust_dir = config.data_dir.join("trust");
        let plugins = Arc::new(PluginRuntime::with_trust_dir(
            Limits::default(),
            Some(trust_dir),
        ));
        let plugins_for_gw = Arc::clone(&plugins);
        Self::open_internal(config, Some(plugins), move |handle| {
            Arc::new(PluginRuntimeGateway::new(plugins_for_gw, handle))
        })
    }

    fn open_internal(
        config: DesktopConfig,
        plugins: Option<Arc<PluginRuntime>>,
        build_gateway: impl FnOnce(tokio::runtime::Handle) -> Arc<dyn ProviderGateway>,
    ) -> Result<Self, CoreError> {
        std::fs::create_dir_all(&config.data_dir)?;
        std::fs::create_dir_all(&config.artwork_cache_dir)?;

        let tokio = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("vehicoule-desktop")
            .enable_all()
            .build()
            .map_err(|e| CoreError::Io(format!("failed to start tokio runtime: {e}")))?;

        let store = LibraryStore::open(config.data_dir.join("library.db"))?;
        let gateway = build_gateway(tokio.handle().clone());
        let catalog = CatalogService::new(store.clone(), Arc::clone(&gateway));
        let artwork = Arc::new(ArtworkCache::new(
            &config.artwork_cache_dir,
            config.artwork_max_bytes,
        )?);

        #[cfg(test)]
        let audio_null = config.mpv_audio_null;
        #[cfg(not(test))]
        let audio_null = false;

        let playback = start_desktop_playback(
            &tokio,
            store.clone(),
            Arc::clone(&gateway),
            config.allowed_local_roots,
            MpvConfig { audio_null },
        )?;
        let snapshots = playback.snapshots().clone();
        let playhead_rx = playback.playhead_watch();

        let host = Self {
            store,
            plugins,
            plugin_changes: Mutex::new(()),
            gateway,
            catalog,
            artwork,
            snapshots,
            playback,
            playhead_rx,
            tokio,
        };
        let _ = host.tokio.block_on(
            host.snapshots
                .refresh_home_local_sections(&host.store, Universe::Music),
        );
        Ok(host)
    }

    pub fn store(&self) -> &LibraryStore {
        &self.store
    }

    pub fn catalog(&self) -> &CatalogService {
        &self.catalog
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

    /// Verifies a signed plugin catalog against the pinned trust anchor and atomically activates
    /// `plugin_id` using the current UTC clock, evicting any revoked/delisted active plugins and
    /// invalidating prior cached streams before committing the replacement slot.
    pub fn install_signed_plugin(
        &self,
        keys_chain: &[&[u8]],
        index_json: &[u8],
        plugin_id: &str,
        wasm_bytes: &[u8],
    ) -> Result<Manifest, HostError> {
        self.install_signed_plugin_at(
            keys_chain,
            index_json,
            OffsetDateTime::now_utc(),
            plugin_id,
            wasm_bytes,
        )
    }

    /// Verifies and activates a signed plugin at an explicit `now` timestamp (for deterministic
    /// trust-window verification).
    pub fn install_signed_plugin_at(
        &self,
        keys_chain: &[&[u8]],
        index_json: &[u8],
        now: OffsetDateTime,
        plugin_id: &str,
        wasm_bytes: &[u8],
    ) -> Result<Manifest, HostError> {
        let Some(plugins) = &self.plugins else {
            return Err(HostError::NotInstalled(plugin_id.to_string()));
        };
        let _operation = self
            .plugin_changes
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut evicted = Vec::new();
        let verify_res = plugins.verify_catalog_collecting(
            CATALOG_TRUST_ANCHOR.as_bytes(),
            keys_chain,
            index_json,
            now,
            &mut evicted,
        );
        for evicted_id in evicted.drain(..) {
            let _ = self
                .tokio
                .block_on(self.playback.invalidate_plugin(evicted_id));
        }
        let verified_index = verify_res?;
        let prepared = plugins.prepare_from_verified(&verified_index, plugin_id, wasm_bytes)?;
        let prepared_id = prepared.plugin_id().to_string();
        let commit_res = plugins.commit_prepared_plugin_collecting(prepared, &mut evicted);
        for evicted_id in evicted.drain(..) {
            let _ = self
                .tokio
                .block_on(self.playback.invalidate_plugin(evicted_id));
        }
        let manifest = commit_res?;
        // Invalidate only revoked stream cache & playback state AFTER committing the replacement
        // slot so concurrent loads using the newly committed grant are preserved.
        let _ = self
            .tokio
            .block_on(self.playback.invalidate_revoked_plugin(prepared_id));
        Ok(manifest)
    }

    /// Deactivates a plugin, immediately retiring its grant, evicting its cached streams, and
    /// stopping active remote playback sourced from it.
    pub fn deactivate_plugin(&self, plugin_id: &str) {
        let _operation = self
            .plugin_changes
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(plugins) = &self.plugins {
            plugins.deactivate(plugin_id);
        }
        let _ = self
            .tokio
            .block_on(self.playback.invalidate_plugin(plugin_id.to_string()));
    }

    /// Fetches synced or plain lyrics for a stored library item from an active `lyrics` plugin.
    pub fn fetch_lyrics(
        &self,
        media_id: &MediaId,
        plugin_id: Option<&str>,
    ) -> Result<(String, LyricsOutput), CoreError> {
        let item = self
            .store
            .get_media_item(media_id)?
            .ok_or_else(|| CoreError::NotFound(media_id.0.clone()))?;
        self.tokio.block_on(
            self.catalog
                .lyrics_for_item(&item, plugin_id, CallCancel::new()),
        )
    }

    /// Reads the latest decoupled 4 Hz playhead state without locking the command actor.
    pub fn playhead_snapshot(&self) -> PlayheadSnapshot {
        self.snapshots.scope_playhead(*self.playhead_rx.borrow())
    }

    /// Returns the current player state with fresh SQLite `liked` status and WCAG accent palette.
    pub fn player_state(&self) -> DesktopPlayerState {
        let mut snapshot = self.snapshots.player_snapshot();
        let playhead = snapshot.scope_playhead(*self.playhead_rx.borrow());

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

    /// Rebuilds and returns the Home snapshot for `universe`, aggregating shelves from active
    /// `catalog` plugins while degrading gracefully when offline or when no plugins are installed.
    pub fn refresh_home(&self, universe: Universe) -> Result<HomeSnapshot, CoreError> {
        self.refresh_home_with_locale(universe, None)
    }

    /// Rebuilds and returns the Home snapshot for `universe` with an optional BCP-47 `locale`.
    pub fn refresh_home_with_locale(
        &self,
        universe: Universe,
        locale: Option<String>,
    ) -> Result<HomeSnapshot, CoreError> {
        self.tokio.block_on(self.catalog.refresh_home(
            &self.snapshots,
            universe,
            locale,
            CallCancel::new(),
        ))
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
    pub fn play_queue(&self, media_ids: Vec<MediaId>, start_index: usize) -> Result<(), CoreError> {
        let items = self.store.queue_items(media_ids)?;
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

    pub fn jump_to_entry(&self, entry_id: u64) -> Result<(), CoreError> {
        self.tokio.block_on(self.playback.jump_to_entry(entry_id))
    }

    pub fn remove_entry(&self, entry_id: u64) -> Result<(), CoreError> {
        self.tokio.block_on(self.playback.remove_entry(entry_id))
    }

    pub fn move_entry(&self, entry_id: u64, to: usize) -> Result<(), CoreError> {
        self.tokio.block_on(self.playback.move_entry(entry_id, to))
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
        let _ = self.tokio.block_on(
            self.snapshots
                .refresh_home_local_sections(&self.store, Universe::Music),
        );
        Ok(persisted)
    }
}

impl Drop for DesktopHost {
    fn drop(&mut self) {
        self.snapshots.cancel_home_refresh();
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
    use std::collections::HashMap;
    use std::fs;
    use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
    use std::time::Duration;

    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use vehicoule_core::contract::{
        CandidatesInput, CandidatesOutput, CatalogAlbumInput, CatalogAlbumOutput,
        CatalogArtistInput, CatalogArtistOutput, CatalogHomeInput, CatalogHomeOutput,
        CatalogItemRef, CatalogPlaylistInput, CatalogPlaylistOutput, CatalogShelf, EditionHints,
        LyricsInput, LyricsOutput, LyricsSearchInput, LyricsSearchOutput, ResolveInput,
        ResolveOutput, SearchInput, SearchOutput, Stream, TrackCandidate,
    };
    use vehicoule_core::{BoxFuture, PlaybackState, ProviderRef, RefRole};
    use vehicoule_egress::{EgressClient, EgressError, GrantToken, HostAllowlist};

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

    fn encode_pcm16_wav(samples: &[i16], sr: u32, channels: u16) -> Vec<u8> {
        let data_bytes = (samples.len() * usize::from(channels) * 2) as u32;
        let mut wav = Vec::with_capacity(44 + data_bytes as usize);
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&(36 + data_bytes).to_le_bytes());
        wav.extend_from_slice(b"WAVEfmt ");
        wav.extend_from_slice(&16u32.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes());
        wav.extend_from_slice(&channels.to_le_bytes());
        wav.extend_from_slice(&sr.to_le_bytes());
        wav.extend_from_slice(&(sr * u32::from(channels) * 2).to_le_bytes());
        wav.extend_from_slice(&(channels * 2).to_le_bytes());
        wav.extend_from_slice(&16u16.to_le_bytes());
        wav.extend_from_slice(b"data");
        wav.extend_from_slice(&data_bytes.to_le_bytes());
        for &s in samples {
            for _ in 0..channels {
                wav.extend_from_slice(&s.to_le_bytes());
            }
        }
        wav
    }

    fn write_test_wav(path: &Path) {
        fs::write(path, encode_pcm16_wav(&vec![0i16; 88_200], 44_100, 1)).unwrap();
    }

    fn synth_music_wav_44k(seed: u64, duration_secs: f64, start_s: f64, len_s: f64) -> Vec<u8> {
        use std::f64::consts::PI;
        let (sr, sr_f) = (44_100u32, 44_100.0_f64);
        let mut rng = seed ^ 0x9E37_79B9_7F4A_7C15;
        let mut next = || {
            rng ^= rng << 13;
            rng ^= rng >> 7;
            rng ^= rng << 17;
            rng
        };
        let mut events = Vec::new();
        let mut t = 0.05_f64;
        while t < duration_secs {
            events.push((
                t,
                115.0 + (next() % 430) as f64,
                620.0 + (next() % 1_700) as f64,
                0.09 + (next() % 160) as f64 / 1_000.0,
                0.4 + (next() % 40) as f64 / 100.0,
            ));
            t += 0.18 + (next() % 210) as f64 / 1_000.0;
        }
        let lo = (start_s * sr_f).round() as usize;
        let hi = ((start_s + len_s).min(duration_secs) * sr_f).round() as usize;
        let pcm: Vec<i16> = (lo..hi)
            .map(|idx| {
                let sec = (idx as f64) / sr_f;
                let v: f64 = events
                    .iter()
                    .filter(|&&(st, ..)| sec >= st && sec < st + 0.5)
                    .map(|&(st, f0, f1, decay, amp)| {
                        let dt = sec - st;
                        let env = (-dt / decay).exp() * (1.0 - (-dt / 0.004).exp());
                        amp * env * ((2.0 * PI * f0 * dt).sin() + 0.5 * (2.0 * PI * f1 * dt).sin())
                    })
                    .sum();
                ((v * 0.4).clamp(-1.0, 1.0) * 32_767.0).round() as i16
            })
            .collect();
        encode_pcm16_wav(&pcm, sr, 2)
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

    fn unwrap_test_host(res: Result<DesktopHost, CoreError>) -> Option<DesktopHost> {
        match res {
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
                None
            }
            Err(other) => panic!("unexpected DesktopHost::open error: {other:?}"),
        }
    }

    fn wait_for_playing(
        host: &DesktopHost,
        rx: &mut watch::Receiver<PlayerSnapshot>,
        track_id: &MediaId,
        timeout: Duration,
    ) {
        host.tokio.block_on(async {
            tokio::time::timeout(timeout, async {
                loop {
                    {
                        let snap = rx.borrow();
                        let loaded = snap
                            .current_item
                            .as_ref()
                            .is_some_and(|i| &i.id == track_id);
                        if loaded && snap.state == PlaybackState::Playing {
                            break;
                        }
                        if let Some(err) = &snap.last_error {
                            panic!("unexpected playback error: {err:?}");
                        }
                    }
                    rx.changed().await.unwrap();
                }
            })
            .await
            .expect("timed out waiting for libmpv playback");
        });
    }

    #[derive(Default)]
    struct TestGateway {
        providers: Vec<ProviderDescriptor>,
        home_calls: AtomicUsize,
        recovery_candidates: Vec<TrackCandidate>,
        origin: String,
        egress: Option<(EgressClient, GrantToken)>,
    }

    impl ProviderGateway for TestGateway {
        fn active_providers(&self) -> Vec<ProviderDescriptor> {
            self.providers.clone()
        }
        fn search<'a>(
            &'a self,
            _: &'a str,
            _: SearchInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<SearchOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }
        fn catalog_home<'a>(
            &'a self,
            plugin_id: &'a str,
            _: CatalogHomeInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogHomeOutput, CoreError>> {
            self.home_calls.fetch_add(1, Ordering::SeqCst);
            let pid = plugin_id.to_string();
            Box::pin(async move {
                if pid == "org.vehicoule.offline" {
                    return Err(CoreError::Egress(EgressError::Offline("offline".into())));
                }
                Ok(CatalogHomeOutput {
                    shelves: vec![CatalogShelf {
                        id: Some("quick-picks".into()),
                        title: "Quick Picks".into(),
                        subtitle: Some("From YTM".into()),
                        items: vec![CatalogItemRef {
                            provider_id: "vid-qp-1".into(),
                            kind: "track".into(),
                            title: "Aerodynamic".into(),
                            subtitle: Some("Daft Punk".into()),
                            artwork_url: None,
                            explicit: None,
                        }],
                    }],
                    continuation: None,
                })
            })
        }
        fn catalog_album<'a>(
            &'a self,
            _: &'a str,
            _: CatalogAlbumInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogAlbumOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }
        fn catalog_artist<'a>(
            &'a self,
            _: &'a str,
            _: CatalogArtistInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogArtistOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }
        fn catalog_playlist<'a>(
            &'a self,
            _: &'a str,
            _: CatalogPlaylistInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogPlaylistOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }
        fn candidates<'a>(
            &'a self,
            _: &'a str,
            input: CandidatesInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<CandidatesOutput, CoreError>> {
            let cands = if input.verification_only {
                self.recovery_candidates.clone()
            } else {
                Vec::new()
            };
            Box::pin(async move { Ok(CandidatesOutput { candidates: cands }) })
        }
        fn resolve<'a>(
            &'a self,
            _: &'a str,
            input: ResolveInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<ResolveOutput, CoreError>> {
            let url = format!("{}/{}.wav", self.origin, input.provider_id);
            Box::pin(async move {
                Ok(ResolveOutput {
                    provider_id: input.provider_id,
                    streams: vec![Stream {
                        url,
                        mime: "audio/wav".into(),
                        codec: Some("pcm".into()),
                        bitrate: Some(1_411_200),
                        expires_at: Some((now_ms() / 1_000 + 3_600) as u64),
                        content_length: None,
                        itag: None,
                        is_progressive: Some(true),
                    }],
                    client_used: None,
                })
            })
        }
        fn lyrics<'a>(
            &'a self,
            _: &'a str,
            _: LyricsInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<LyricsOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }
        fn lyrics_search<'a>(
            &'a self,
            _: &'a str,
            _: LyricsSearchInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<LyricsSearchOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }
        fn egress_for(&self, _: &str) -> Option<(EgressClient, GrantToken)> {
            self.egress.clone()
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

        let Some(host) = unwrap_test_host(DesktopHost::open(cfg.clone())) else {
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
        host.play_queue(vec![track.id.clone()], 0).unwrap();
        wait_for_playing(&host, &mut rx, &track.id, Duration::from_secs(5));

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
        host.play_queue(vec![track.id, plain_track.id.clone()], 1)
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

        drop(host);
        let reopened = DesktopHost::open(cfg).unwrap();
        let restored = reopened.player_state();
        assert_eq!(restored.snapshot.state, PlaybackState::Paused);
        assert_eq!(restored.snapshot.current_item.unwrap().id, plain_track.id);
    }

    #[test]
    fn desktop_host_refuses_local_audio_outside_allowed_roots_fail_closed() {
        let tmp = TempDir::new("fail-closed");
        let mut cfg = DesktopConfig::new(tmp.0.join("data"), tmp.0.join("artwork"));
        cfg.mpv_audio_null = true; // allowed_local_roots intentionally empty

        let Some(host) = unwrap_test_host(DesktopHost::open(cfg)) else {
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
        host.play_queue(vec![track.id], 0).unwrap();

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

    #[test]
    fn desktop_host_refresh_home_populates_provider_shelves_and_local_ingest_preserves_them() {
        let tmp = TempDir::new("refresh-home");
        let media_dir = tmp.0.join("media");
        fs::create_dir_all(&media_dir).unwrap();
        let mut cfg = DesktopConfig::new(tmp.0.join("data"), tmp.0.join("artwork"));
        cfg.allowed_local_roots = vec![media_dir.clone()];
        cfg.mpv_audio_null = true;

        let gw = Arc::new(TestGateway {
            providers: vec![
                ProviderDescriptor {
                    id: "org.vehicoule.offline".into(),
                    name: "Offline".into(),
                    version: "1.0.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["catalog".into()],
                },
                ProviderDescriptor {
                    id: "org.vehicoule.ytm".into(),
                    name: "YTM".into(),
                    version: "0.4.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["catalog".into(), "resolve-stream".into()],
                },
            ],
            ..TestGateway::default()
        });
        let Some(host) = unwrap_test_host(DesktopHost::open_internal(cfg, None, {
            let gw = Arc::clone(&gw);
            move |_| gw
        })) else {
            return;
        };

        // DesktopHost::open must stay local-only and not fire remote catalogHome calls.
        assert_eq!(gw.home_calls.load(Ordering::SeqCst), 0);

        let home = host.refresh_home(Universe::Music).unwrap();
        assert_eq!(home.catalog_shelves.len(), 1);
        assert_eq!(home.catalog_shelves[0].plugin_id, "org.vehicoule.ytm");
        assert_eq!(home.catalog_shelves[0].shelf.title, "Quick Picks");
        let calls_after_refresh = gw.home_calls.load(Ordering::SeqCst);
        assert_eq!(calls_after_refresh, 2);

        // Local file ingestion updates SQLite sections while preserving fetched shelves without
        // hitting remote providers again.
        let wav = media_dir.join("local.wav");
        write_test_wav(&wav);
        let track = host
            .ingest_local_audio(
                &wav,
                LocalAudioMetadata {
                    title: "Local Track".into(),
                    artists: vec!["Local".into()],
                    ..LocalAudioMetadata::default()
                },
                None,
            )
            .unwrap();
        assert_eq!(gw.home_calls.load(Ordering::SeqCst), calls_after_refresh);
        let after_ingest = host.snapshots().home_snapshot();
        assert_eq!(after_ingest.catalog_shelves.len(), 1);
        assert_eq!(
            after_ingest.random_pick.as_ref().map(|item| &item.id),
            Some(&track.id)
        );

        // Universe with no active catalog plugins cleanly yields empty shelves.
        let books_home = host.refresh_home(Universe::Books).unwrap();
        assert!(books_home.catalog_shelves.is_empty());

        // Ingesting local Music audio while viewing Books Home must NOT clobber Books Home.
        let wav2 = media_dir.join("local2.wav");
        write_test_wav(&wav2);
        let _ = host
            .ingest_local_audio(
                &wav2,
                LocalAudioMetadata {
                    title: "Local Track 2".into(),
                    artists: vec!["Local".into()],
                    ..LocalAudioMetadata::default()
                },
                None,
            )
            .unwrap();
        assert_eq!(host.snapshots().home_snapshot().universe, Universe::Books);
    }

    #[test]
    fn desktop_host_acoustic_verification_uses_live_mpv_decoder_end_to_end() {
        let tmp = TempDir::new("acoustic-e2e");
        let mut cfg = DesktopConfig::new(tmp.0.join("data"), tmp.0.join("artwork"));
        cfg.mpv_audio_null = true;

        let routes: Arc<HashMap<String, Vec<u8>>> = Arc::new(HashMap::from([
            (
                "/preview.wav".into(),
                synth_music_wav_44k(707, 10.0, 2.0, 4.5),
            ),
            (
                "/wrong-vid.wav".into(),
                synth_music_wav_44k(909, 10.0, 0.0, 10.0),
            ),
            (
                "/right-vid.wav".into(),
                synth_music_wav_44k(707, 10.0, 0.0, 10.0),
            ),
        ]));

        let server_rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(1)
            .enable_all()
            .build()
            .unwrap();
        let origin = server_rt.block_on(async {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let addr = listener.local_addr().unwrap();
            let routes_bg = Arc::clone(&routes);
            tokio::spawn(async move {
                while let Ok((mut sock, _)) = listener.accept().await {
                    let routes = Arc::clone(&routes_bg);
                    tokio::spawn(async move {
                        let mut req_buf = [0u8; 2048];
                        let n = sock.read(&mut req_buf).await.unwrap_or(0);
                        let req = String::from_utf8_lossy(&req_buf[..n]);
                        let path = req
                            .lines()
                            .next()
                            .and_then(|l| l.split_whitespace().nth(1))
                            .unwrap_or("/");
                        let start: usize = req
                            .lines()
                            .find_map(|l| {
                                l.to_ascii_lowercase()
                                    .strip_prefix("range: bytes=")
                                    .map(str::to_string)
                            })
                            .and_then(|v| v.split('-').next()?.parse::<usize>().ok())
                            .unwrap_or(0);
                        if let Some(body) = routes.get(path) {
                            let slice = &body[start.min(body.len())..];
                            let end = body.len().saturating_sub(1);
                            let resp = format!(
                                "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {start}-{end}/{}\r\nETag: \"v1\"\r\nContent-Length: {}\r\n\r\n",
                                body.len(),
                                slice.len()
                            );
                            let _ = sock.write_all(resp.as_bytes()).await;
                            let _ = sock.write_all(slice).await;
                        } else {
                            let _ = sock
                                .write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n")
                                .await;
                        }
                        let _ = sock.shutdown().await;
                    });
                }
            });
            format!("http://{addr}")
        });

        let mut hints = EditionHints::default();
        hints.labels.push("requires_audio_verification".into());
        let make_cand = |pid: &str| TrackCandidate {
            provider_id: pid.into(),
            title: "Veridis Quo".into(),
            artists: vec!["Daft Punk".into()],
            album: Some("Discovery".into()),
            duration_ms: Some(180_000),
            isrc: None,
            artwork_url: None,
            edition_hints: hints.clone(),
        };

        let gw = Arc::new(TestGateway {
            providers: vec![ProviderDescriptor {
                id: "org.vehicoule.ytm".into(),
                name: "YTM".into(),
                version: "0.4.0".into(),
                universes: vec![Universe::Music],
                capabilities: vec![
                    "catalog".into(),
                    "candidates".into(),
                    "resolve-stream".into(),
                ],
            }],
            recovery_candidates: vec![make_cand("wrong-vid"), make_cand("right-vid")],
            origin: origin.clone(),
            egress: Some((
                EgressClient::new_for_loopback_tests(
                    HostAllowlist::parse(&["example.com"]).unwrap(),
                ),
                GrantToken::new(),
            )),
            ..TestGateway::default()
        });

        let Some(host) = unwrap_test_host(DesktopHost::open_internal(cfg, None, move |_| gw))
        else {
            return;
        };

        let track = MediaItem {
            id: MediaId::new(),
            universe: Universe::Music,
            kind: MediaKind::Track,
            title: "Veridis Quo".into(),
            subtitle: None,
            artists: vec!["Daft Punk".into()],
            album: Some("Discovery".into()),
            album_id: None,
            track_number: None,
            disc_number: None,
            duration_ms: Some(180_000),
            isrc: None,
            artwork_url: None,
            artwork_plugin_id: None,
            explicit: false,
            liked: false,
            liked_at_ms: None,
            created_at_ms: 1,
            updated_at_ms: 1,
        };
        host.store().upsert_media_item(&track).unwrap();
        host.store()
            .attach_provider_ref(&ProviderRef {
                media_id: track.id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                role: RefRole::Catalog,
                provider_item_id: "cat-vq".into(),
                pinned_by_user: false,
                extra_json: Some(format!(r#"{{"previewUrl":"{origin}/preview.wav"}}"#)),
                updated_at_ms: 1,
            })
            .unwrap();

        let mut rx = host.snapshots().subscribe_player();
        host.play_queue(vec![track.id.clone()], 0).unwrap();
        wait_for_playing(&host, &mut rx, &track.id, Duration::from_secs(10));

        // Shut down host so persistence worker flushes attached Playback ref before inspecting SQLite.
        let store = host.store().clone();
        drop(host);

        let refs = store.refs_for_media(&track.id).unwrap();
        assert!(
            refs.iter()
                .any(|r| r.role == RefRole::Playback && r.provider_item_id == "right-vid"),
            "expected verified right-vid playback ref, got {refs:?}"
        );
    }

    #[test]
    fn desktop_host_activates_and_deactivates_real_signed_plugin() {
        let tmp = TempDir::new("plugin-lifecycle");
        let mut cfg = DesktopConfig::new(tmp.0.join("data"), tmp.0.join("artwork"));
        cfg.mpv_audio_null = true;

        let Some(host) = unwrap_test_host(DesktopHost::open(cfg)) else {
            return;
        };
        assert!(host.active_providers().is_empty());

        let catalog =
            PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../vehicoule-plugins/catalog");
        let keys = fs::read(catalog.join("keys.json")).unwrap();
        let index = fs::read(catalog.join("index.json")).unwrap();
        let index_str = std::str::from_utf8(&index).unwrap();
        let lrclib_url = index_str
            .split("\"id\": \"org.vehicoule.lrclib\"")
            .nth(1)
            .unwrap()
            .split("\"url\": \"")
            .nth(1)
            .unwrap()
            .split('"')
            .next()
            .unwrap();
        let lrclib_wasm = fs::read(catalog.join(lrclib_url)).unwrap();
        let ts = index_str
            .split("\"generatedAt\": \"")
            .nth(1)
            .unwrap()
            .split('"')
            .next()
            .unwrap();
        let now = OffsetDateTime::new_utc(
            time::Date::from_calendar_date(
                ts[0..4].parse().unwrap(),
                time::Month::try_from(ts[5..7].parse::<u8>().unwrap()).unwrap(),
                ts[8..10].parse().unwrap(),
            )
            .unwrap(),
            time::Time::from_hms(
                ts[11..13].parse().unwrap(),
                ts[14..16].parse().unwrap(),
                ts[17..19].parse().unwrap(),
            )
            .unwrap(),
        ) + time::Duration::hours(1);

        let manifest = host
            .install_signed_plugin_at(
                &[keys.as_slice()],
                index.as_slice(),
                now,
                "org.vehicoule.lrclib",
                &lrclib_wasm,
            )
            .expect("activate real signed lrclib plugin on DesktopHost");
        assert_eq!(manifest.id, "org.vehicoule.lrclib");
        assert_eq!(host.active_providers().len(), 1);
        let original_grant = host
            .plugins
            .as_ref()
            .unwrap()
            .grant_for("org.vehicoule.lrclib")
            .expect("live desktop grant");

        // Tampered bytes must be rejected before committing without disturbing the live grant.
        let mut tampered = lrclib_wasm.clone();
        tampered[0] ^= 0xFF;
        assert!(matches!(
            host.install_signed_plugin_at(
                &[keys.as_slice()],
                index.as_slice(),
                now,
                "org.vehicoule.lrclib",
                &tampered,
            ),
            Err(HostError::BadSignature(_))
        ));
        assert!(
            !original_grant.is_revoked(),
            "failed replacement must preserve live plugin grant"
        );
        assert_eq!(host.active_providers().len(), 1);

        // Valid replacement commits the new slot (retiring old grant) and keeps the plugin active.
        host.install_signed_plugin_at(
            &[keys.as_slice()],
            index.as_slice(),
            now,
            "org.vehicoule.lrclib",
            &lrclib_wasm,
        )
        .expect("replace real signed lrclib plugin on DesktopHost");
        assert!(
            original_grant.is_revoked(),
            "successful replacement must retire old plugin grant"
        );
        let replacement_grant = host
            .plugins
            .as_ref()
            .unwrap()
            .grant_for("org.vehicoule.lrclib")
            .expect("replacement desktop grant");
        assert!(!replacement_grant.is_revoked());
        assert!(!original_grant.same_activation(&replacement_grant));

        host.deactivate_plugin("org.vehicoule.lrclib");
        assert!(replacement_grant.is_revoked());
        assert!(host.active_providers().is_empty());
    }
}
