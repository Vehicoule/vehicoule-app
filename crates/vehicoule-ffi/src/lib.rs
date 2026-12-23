//! Thin UniFFI `0.33` facade exposing `vehicoule-core` (SQLite library, Contract `1.1`
//! catalog & search, scoped snapshots, `PlaybackCoordinator`, LRU artwork + OkLab accent,
//! downloads), signed Wasm plugin activation (`vehicoule-plugins-host`), and revocable
//! [`EgressStreamHandle`] byte streams to native mobile and desktop shells (Android + Media3, iOS, Desktop).

mod bridge;
mod types;

use std::collections::{BTreeMap, HashSet};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use time::OffsetDateTime;
use tokio::sync::watch;
use uuid::Uuid;
use vehicoule_core::{
    ArtworkCache, CatalogService, Collection, CoordinatorConfig, CoreError, DownloadManager,
    DownloadParams, InstalledPluginRecord, LibraryStore, MediaId, MediaItem, OfflineActionOutcome,
    PendingPluginUpdate, PlaybackCoordinator, PlayheadSnapshot, SnapshotHub,
};
use vehicoule_egress::{CallCancel, EgressError, EgressRangeStream, GrantToken, ResourceIdentity};
#[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
use vehicoule_playback_desktop::{MpvConfig, start_desktop_playback};
use vehicoule_plugins_host::{
    CatalogFetcher, DEFAULT_CATALOG_URL, FetchedCatalog, Limits, PersistedTrustStatus,
    PluginRuntime, ReactivationOutcome, VerifiedIndex, compare_semver, decode_signed_keys,
    encode_signed_keys, is_newer_version, validate_catalog_url,
};

pub use bridge::{PlatformPlayerBridge, SnapshotObserver};
pub use types::{
    FfiAccentSeed, FfiAppLanguage, FfiAppSettings, FfiAppTheme, FfiArtworkBytes, FfiAudioTags,
    FfiBackupImportStats, FfiCachedArtwork, FfiCatalogCheckResult, FfiCatalogCollectionPage,
    FfiCatalogEntry, FfiCatalogHomePage, FfiCatalogItemRef, FfiCatalogShelf, FfiCollection,
    FfiCollectionKind, FfiDownloadParams, FfiDownloadRecord, FfiDownloadStatus, FfiError,
    FfiFailedProvider, FfiHistoryEntryWithItem, FfiHomeCatalogShelf, FfiHomeResumeEntry,
    FfiHomeSnapshot, FfiLibrarySnapshot, FfiListeningEntry, FfiLocalFolder, FfiLyricMatch,
    FfiLyrics, FfiMediaItem, FfiMediaKind, FfiMusicOverview, FfiMusicPage, FfiMusicPlaylist,
    FfiMusicPlaylistPage, FfiOfflineAction, FfiOfflineEntry, FfiPlayHistoryEntry,
    FfiPlaybackProgress, FfiPlaybackSource, FfiPlaybackState, FfiPlayerError, FfiPlayerSnapshot,
    FfiPlayheadSnapshot, FfiPlaylistAction, FfiPlaylistEdit, FfiPlaylistResult,
    FfiPluginActionResult, FfiPluginCatalogState, FfiPluginInfo, FfiQueueEntry, FfiQueueSnapshot,
    FfiRemoteSearchHit, FfiRepeatMode, FfiSnapshotKind, FfiTopPlayedEntry, FfiUnifiedSearchResults,
    FfiUniverse, PluginSummary, StreamIdentity,
};

use bridge::{FfiPlaybackBackend, SnapshotObserverRelay};
use vehicoule_plugin_gateway::PluginRuntimeGateway;

const CATALOG_TRUST_ANCHOR: &str = include_str!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../../vehicoule-plugins/catalog/trust-anchor.json"
));

const DEFAULT_ARTWORK_CACHE_BYTES: u64 = 64 * 1024 * 1024;
const CONSENT_FIRST_RUN_COMPLETE: &str = "first_run_complete";
const CONSENT_CATALOG_URL: &str = "catalog_url";

uniffi::setup_scaffolding!();

/// Revocable byte-stream handle consumed by Android Media3 `VehicouleDataSource`.
/// Guarantees immediate revocation and post-read zero-fill (`docs/PLAN.md` §4).
#[derive(uniffi::Object)]
pub struct EgressStreamHandle {
    tokio: tokio::runtime::Handle,
    stream: Mutex<Option<EgressRangeStream>>,
    identity: StreamIdentity,
    grant: GrantToken,
    cancel: CallCancel,
}

impl EgressStreamHandle {
    fn new(
        stream: EgressRangeStream,
        tokio: tokio::runtime::Handle,
        grant: GrantToken,
        cancel: CallCancel,
    ) -> Self {
        let identity = StreamIdentity::from(&stream.identity);
        Self {
            tokio,
            stream: Mutex::new(Some(stream)),
            identity,
            grant,
            cancel,
        }
    }
}

#[uniffi::export]
impl EgressStreamHandle {
    /// Synchronously reads the next chunk (returns `None` at EOF).
    /// Enforces pre-read and post-read grant revocation with zero-fill on withdrawal.
    pub fn read_chunk(&self, timeout_ms: u64) -> Result<Option<Vec<u8>>, FfiError> {
        if self.grant.is_revoked() {
            return Err(FfiError::Revoked);
        }
        if self.cancel.is_cancelled() {
            return Err(FfiError::Cancelled);
        }

        let mut guard = self
            .stream
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let Some(stream) = guard.as_mut() else {
            return if self.grant.is_revoked() {
                Err(FfiError::Revoked)
            } else {
                Err(FfiError::Cancelled)
            };
        };

        let chunk = self
            .tokio
            .block_on(stream.read_chunk(Duration::from_millis(timeout_ms)))
            .map_err(FfiError::from)?;

        let Some(mut bytes) = chunk else {
            if self.grant.is_revoked() {
                return Err(FfiError::Revoked);
            }
            return Ok(None);
        };

        // Defense-in-depth post-read revocation zero-fill at the FFI boundary.
        if self.grant.is_revoked() {
            bytes.fill(0);
            return Err(FfiError::Revoked);
        }
        if self.cancel.is_cancelled() {
            bytes.fill(0);
            return Err(FfiError::Cancelled);
        }
        Ok(Some(bytes))
    }

    /// Returns the immutable stream identity (`total_len`, strong `ETag`, `Last-Modified`).
    pub fn identity(&self) -> StreamIdentity {
        self.identity.clone()
    }

    /// Returns `true` if the backing plugin grant has been retired.
    pub fn is_revoked(&self) -> bool {
        self.grant.is_revoked()
    }

    /// Cancels any in-flight read immediately and releases the underlying HTTP stream.
    /// Call before `AutoCloseable.close()` (handle destruction) so blocked reads abort immediately.
    pub fn close_stream(&self) {
        self.cancel.cancel();
        let mut guard = self
            .stream
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let _ = guard.take();
    }
}

impl Drop for EgressStreamHandle {
    fn drop(&mut self) {
        self.cancel.cancel();
    }
}

/// Narrow UniFFI host object owning the Tokio runtime, `wasmi` plugin runtime,
/// `vehicoule-core` domain services, and delegated `vehicoule-plugins-host` trust persistence.
#[derive(uniffi::Object)]
pub struct VehicouleHost {
    plugins: Arc<PluginRuntime>,
    plugin_changes: Mutex<()>,
    plugins_dir: PathBuf,
    catalog_cancel: CallCancel,
    #[cfg(test)]
    test_catalog_fetcher: Mutex<Option<CatalogFetcher>>,
    #[cfg(test)]
    test_clock: Mutex<Option<OffsetDateTime>>,
    gateway: Arc<PluginRuntimeGateway>,
    store: LibraryStore,
    catalog: CatalogService,
    active_search: Mutex<(u64, Option<CallCancel>)>,
    snapshots: SnapshotHub,
    observer_relay: SnapshotObserverRelay,
    platform_player: Option<Arc<FfiPlaybackBackend>>,
    coordinator: PlaybackCoordinator,
    // Cover validation through command submission, or the actor check through SQLite deletion.
    queue_admission: Mutex<()>,
    #[cfg(test)]
    deletion_race: std::sync::OnceLock<tests::DeletionRace>,
    playhead_rx: watch::Receiver<PlayheadSnapshot>,
    artwork: ArtworkCache,
    downloads: DownloadManager,
    retry_tasks: Mutex<Vec<tokio::task::JoinHandle<()>>>,
    audio_imports: PathBuf,
    ephemeral_root: Option<PathBuf>,
    // Declared last so the observer, playback backend, coordinator, and gateway drop
    // and join dispatcher threads before the Tokio runtime shuts down.
    tokio: tokio::runtime::Runtime,
}

struct HostStorage {
    store: LibraryStore,
    artwork_dir: PathBuf,
    downloads_dir: PathBuf,
    plugins_dir: PathBuf,
    trust_dir: Option<PathBuf>,
    ephemeral_root: Option<PathBuf>,
}

enum HostPlayer {
    PlatformBridge,
    #[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
    Desktop(MpvConfig),
}

impl VehicouleHost {
    // Catalog detail calls commit one track at a time. Even an error may follow
    // a committed change to the metadata or ordering of an existing like.
    fn finish_catalog_tracks<T>(
        &self,
        result: Result<(T, Vec<MediaItem>), CoreError>,
    ) -> Result<(T, Vec<MediaItem>), CoreError> {
        match &result {
            Ok((_, tracks)) if tracks.is_empty() => {}
            Ok((_, tracks)) if tracks.iter().all(|track| !track.liked) => {
                self.snapshots.invalidate_music_overview();
            }
            _ => self.snapshots.refresh_active_library(&self.store),
        }
        result
    }

    // Hold through the actor send so a concurrent delete cannot pass a pending admission.
    fn lock_queue_admission(&self) -> std::sync::MutexGuard<'_, ()> {
        #[cfg(test)]
        if let Some(race) = self.deletion_race.get()
            && matches!(
                self.queue_admission.try_lock(),
                Err(std::sync::TryLockError::WouldBlock)
            )
        {
            race.blocked.send(()).unwrap();
        }
        self.queue_admission
            .lock()
            .unwrap_or_else(|e| e.into_inner())
    }

    fn queue_item(&self, media_id: String) -> Result<MediaItem, CoreError> {
        let id = MediaId(media_id);
        self.store
            .get_media_item(&id)?
            .ok_or(CoreError::NotFound(id.0))
    }

    fn build(storage: HostStorage, player: HostPlayer) -> Result<Arc<Self>, FfiError> {
        let HostStorage {
            store,
            artwork_dir,
            downloads_dir,
            plugins_dir,
            trust_dir,
            ephemeral_root,
        } = storage;
        let tokio = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("vehicoule-rt")
            .enable_all()
            .build()
            .map_err(|e| FfiError::Init {
                detail: e.to_string(),
            })?;
        let plugins = Arc::new(PluginRuntime::with_trust_dir(Limits::default(), trust_dir));
        let gateway = Arc::new(PluginRuntimeGateway::new(
            Arc::clone(&plugins),
            tokio.handle().clone(),
        ));
        let catalog = CatalogService::new(store.clone(), gateway.clone());
        let artwork = ArtworkCache::new(artwork_dir, DEFAULT_ARTWORK_CACHE_BYTES)?;
        let downloads = DownloadManager::new(store.clone(), &downloads_dir)?;
        let audio_imports = std::fs::canonicalize(&downloads_dir)
            .map_err(CoreError::from)?
            .join("imports");
        let (coordinator, platform_player) = match player {
            HostPlayer::PlatformBridge => {
                let bridge = Arc::new(FfiPlaybackBackend::new());
                let coordinator = tokio.block_on(PlaybackCoordinator::start(
                    store.clone(),
                    gateway.clone(),
                    bridge.clone(),
                    CoordinatorConfig {
                        allowed_local_roots: vec![downloads_dir],
                        ..CoordinatorConfig::default()
                    },
                ))?;
                (coordinator, Some(bridge))
            }
            #[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
            HostPlayer::Desktop(config) => (
                start_desktop_playback(
                    &tokio,
                    store.clone(),
                    gateway.clone(),
                    vec![downloads_dir],
                    config,
                )?,
                None,
            ),
        };
        let observer_relay = SnapshotObserverRelay::new();
        let snapshots = coordinator.snapshots().clone();
        let playhead_rx = coordinator.playhead_watch();
        let library_snapshots = snapshots.clone();
        let downloads = downloads.with_on_change(Arc::new(move || {
            library_snapshots.invalidate_library_downloads();
        }));

        let host = Arc::new(Self {
            plugins,
            plugin_changes: Mutex::new(()),
            plugins_dir,
            catalog_cancel: CallCancel::new(),
            #[cfg(test)]
            test_catalog_fetcher: Mutex::new(None),
            #[cfg(test)]
            test_clock: Mutex::new(None),
            gateway,
            store,
            catalog,
            active_search: Mutex::new((0, None)),
            snapshots,
            observer_relay,
            platform_player,
            coordinator,
            queue_admission: Mutex::new(()),
            #[cfg(test)]
            deletion_race: std::sync::OnceLock::new(),
            playhead_rx,
            artwork,
            downloads,
            retry_tasks: Mutex::new(Vec::new()),
            audio_imports,
            ephemeral_root,
            tokio,
        });
        host.reactivate_persisted_plugins_on_startup();
        Ok(host)
    }

    fn open_persistent(
        data: PathBuf,
        cache: PathBuf,
        player: HostPlayer,
    ) -> Result<Arc<Self>, FfiError> {
        std::fs::create_dir_all(&data).map_err(|e| FfiError::Init {
            detail: format!("failed to create data_dir: {e}"),
        })?;
        std::fs::create_dir_all(&cache).map_err(|e| FfiError::Init {
            detail: format!("failed to create cache_dir: {e}"),
        })?;
        let library_name = match player {
            HostPlayer::PlatformBridge => "library.sqlite",
            #[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
            HostPlayer::Desktop(_) => "library.db",
        };
        Self::build(
            HostStorage {
                store: LibraryStore::open(data.join(library_name))?,
                artwork_dir: cache.join("artwork"),
                downloads_dir: data.join("downloads"),
                plugins_dir: data.join("plugins"),
                trust_dir: Some(data.join("trust")),
                ephemeral_root: None,
            },
            player,
        )
    }

    fn current_time(&self) -> OffsetDateTime {
        #[cfg(test)]
        if let Some(override_now) = *self
            .test_clock
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
        {
            return override_now;
        }
        OffsetDateTime::now_utc()
    }

    fn build_catalog_fetcher(
        &self,
        allow_default_if_unset: bool,
    ) -> Result<(CatalogFetcher, String), FfiError> {
        let configured = self.store.get_plugin_consent(CONSENT_CATALOG_URL)?;
        let effective = match configured {
            Some(url) => url,
            None if allow_default_if_unset => DEFAULT_CATALOG_URL.to_string(),
            None => {
                return Err(FfiError::PolicyDenied {
                    detail: "catalog source is turned off".into(),
                });
            }
        };
        #[cfg(test)]
        if let Some(override_fetcher) = self
            .test_catalog_fetcher
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
        {
            return Ok((override_fetcher, effective));
        }
        let fetcher = CatalogFetcher::new(&effective).map_err(FfiError::from)?;
        Ok((fetcher, effective))
    }

    fn plugin_wasm_path(&self, sha256: &str) -> Result<PathBuf, FfiError> {
        if !is_sha256_hex(sha256) {
            return Err(FfiError::BadSignature {
                detail: format!("invalid plugin sha256 digest: {sha256}"),
            });
        }
        Ok(self.plugins_dir.join(format!("{sha256}.wasm")))
    }

    fn write_plugin_wasm_atomic(&self, sha256: &str, wasm_bytes: &[u8]) -> Result<(), FfiError> {
        let target = self.plugin_wasm_path(sha256)?;
        std::fs::create_dir_all(&self.plugins_dir).map_err(|e| FfiError::Io {
            detail: format!("failed to create plugins dir: {e}"),
        })?;
        let tmp = self
            .plugins_dir
            .join(format!("{sha256}.{}.tmp", Uuid::new_v4()));
        let write_res = (|| -> std::io::Result<()> {
            let mut f = std::fs::File::create(&tmp)?;
            f.write_all(wasm_bytes)?;
            f.sync_all()?;
            Ok(())
        })();
        if let Err(e) = write_res {
            let _ = std::fs::remove_file(&tmp);
            return Err(FfiError::Io {
                detail: format!("failed to write plugin wasm temp file: {e}"),
            });
        }
        if let Err(e) = std::fs::rename(&tmp, &target) {
            let _ = std::fs::remove_file(&tmp);
            return Err(FfiError::Io {
                detail: format!("failed to commit plugin wasm file: {e}"),
            });
        }
        #[cfg(unix)]
        if let Ok(dir_handle) = std::fs::File::open(&self.plugins_dir) {
            let _ = dir_handle.sync_all();
        }
        Ok(())
    }

    fn remove_wasm_if_unreferenced(&self, sha256: &str) {
        if matches!(self.store.is_plugin_wasm_referenced(sha256), Ok(false))
            && let Ok(path) = self.plugin_wasm_path(sha256)
        {
            let _ = std::fs::remove_file(path);
        }
    }

    fn gc_orphan_plugin_files(&self) {
        let Ok(records) = self.store.list_installed_plugins() else {
            return;
        };
        let referenced: HashSet<String> = records
            .into_iter()
            .map(|r| format!("{}.wasm", r.sha256))
            .collect();
        let Ok(entries) = std::fs::read_dir(&self.plugins_dir) else {
            return;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            if !path.is_file() {
                continue;
            }
            let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            if name.ends_with(".tmp") || (name.ends_with(".wasm") && !referenced.contains(name)) {
                let _ = std::fs::remove_file(path);
            }
        }
    }

    fn purge_evicted_plugin(&self, plugin_id: &str) {
        self.plugins.deactivate(plugin_id);
        self.invalidate_plugin_state(plugin_id);
        if let Ok(Some(deleted)) = self.store.delete_installed_plugin(plugin_id) {
            self.remove_wasm_if_unreferenced(&deleted.sha256);
        }
    }

    fn reconcile_channel_evictions(&self, repository: &str, channel: &str) -> bool {
        let Ok(records) = self.store.list_installed_plugins() else {
            return false;
        };
        let mut evicted_any = false;
        for rec in records {
            if rec.repository != repository || rec.channel != channel {
                continue;
            }
            if matches!(
                self.plugins.check_persisted_trust_status(
                    CATALOG_TRUST_ANCHOR.as_bytes(),
                    repository,
                    channel,
                    &rec.plugin_id,
                    &rec.version,
                    &rec.sha256,
                ),
                Ok(PersistedTrustStatus::Evicted { .. })
            ) {
                self.purge_evicted_plugin(&rec.plugin_id);
                evicted_any = true;
            }
        }
        evicted_any
    }

    fn reactivate_persisted_plugins_on_startup(&self) {
        let Ok(records) = self.store.list_installed_plugins() else {
            return;
        };
        let mut evicted_slots = Vec::new();
        for rec in records {
            if !rec.enabled {
                if matches!(
                    self.plugins.check_persisted_trust_status(
                        CATALOG_TRUST_ANCHOR.as_bytes(),
                        &rec.repository,
                        &rec.channel,
                        &rec.plugin_id,
                        &rec.version,
                        &rec.sha256,
                    ),
                    Ok(PersistedTrustStatus::Evicted { .. })
                ) && let Ok(Some(deleted)) = self.store.delete_installed_plugin(&rec.plugin_id)
                {
                    self.remove_wasm_if_unreferenced(&deleted.sha256);
                }
                continue;
            }

            let Ok(wasm_path) = self.plugin_wasm_path(&rec.sha256) else {
                eprintln!(
                    "Skipping persisted plugin {} with invalid digest",
                    rec.plugin_id
                );
                continue;
            };
            let Ok(wasm_bytes) = std::fs::read(&wasm_path) else {
                eprintln!(
                    "Skipping persisted plugin {} because wasm file is missing",
                    rec.plugin_id
                );
                continue;
            };
            let Ok(keys_docs) = decode_signed_keys(&rec.signed_keys_json) else {
                eprintln!(
                    "Skipping persisted plugin {} with malformed keys chain",
                    rec.plugin_id
                );
                continue;
            };
            let key_slices: Vec<&[u8]> = keys_docs.iter().map(|s| s.as_bytes()).collect();
            match self.plugins.reactivate_persisted(
                CATALOG_TRUST_ANCHOR.as_bytes(),
                &key_slices,
                rec.signed_index_json.as_bytes(),
                &rec.plugin_id,
                &rec.version,
                &rec.sha256,
                &wasm_bytes,
                &mut evicted_slots,
            ) {
                Ok(
                    ReactivationOutcome::Active { .. }
                    | ReactivationOutcome::ActiveWithUpdate { .. },
                ) => {}
                Ok(ReactivationOutcome::Evicted { reason }) => {
                    eprintln!(
                        "Evicting persisted plugin {} on startup: {reason}",
                        rec.plugin_id
                    );
                    if let Ok(Some(deleted)) = self.store.delete_installed_plugin(&rec.plugin_id) {
                        self.remove_wasm_if_unreferenced(&deleted.sha256);
                    }
                }
                Err(err) => {
                    eprintln!(
                        "Could not reactivate persisted plugin {} on startup: {err}",
                        rec.plugin_id
                    );
                }
            }
            for evicted_id in evicted_slots.drain(..) {
                if let Ok(Some(deleted)) = self.store.delete_installed_plugin(&evicted_id) {
                    self.remove_wasm_if_unreferenced(&deleted.sha256);
                }
            }
        }
        self.gc_orphan_plugin_files();
    }

    fn build_catalog_state(&self) -> Result<FfiPluginCatalogState, FfiError> {
        let first_run_complete = self
            .store
            .get_plugin_consent(CONSENT_FIRST_RUN_COMPLETE)?
            .as_deref()
            == Some("true");
        let catalog_url = self.store.get_plugin_consent(CONSENT_CATALOG_URL)?;
        let installed = self.store.list_installed_plugins()?;
        let pending = self.store.list_pending_plugin_updates()?;
        let pending_map: BTreeMap<String, PendingPluginUpdate> = pending
            .into_iter()
            .map(|u| (u.plugin_id.clone(), u))
            .collect();

        let mut pending_update_count: u32 = 0;
        let plugins: Vec<FfiPluginInfo> = installed
            .into_iter()
            .map(|rec| {
                let update_available_version = pending_map
                    .get(&rec.plugin_id)
                    .filter(|u| is_newer_version(&u.available_version, &rec.version))
                    .map(|u| {
                        pending_update_count = pending_update_count.saturating_add(1);
                        u.available_version.clone()
                    });
                let active = self.plugins.is_active(&rec.plugin_id);
                FfiPluginInfo {
                    id: rec.plugin_id,
                    name: rec.name,
                    version: rec.version,
                    contract_version: rec.contract_version,
                    universes: rec.universes,
                    capabilities: rec.capabilities,
                    enabled: rec.enabled,
                    active,
                    update_available_version,
                }
            })
            .collect();

        Ok(FfiPluginCatalogState {
            first_run_complete,
            catalog_url,
            default_catalog_url: DEFAULT_CATALOG_URL.to_string(),
            plugins,
            pending_update_count,
        })
    }

    fn reactivate_record_offline_best_effort(&self, rec: &InstalledPluginRecord) {
        if !rec.enabled {
            return;
        }
        let Ok(wasm_path) = self.plugin_wasm_path(&rec.sha256) else {
            return;
        };
        let Ok(wasm_bytes) = std::fs::read(&wasm_path) else {
            return;
        };
        let Ok(keys_docs) = decode_signed_keys(&rec.signed_keys_json) else {
            return;
        };
        let keys_slices: Vec<&[u8]> = keys_docs.iter().map(String::as_bytes).collect();
        let mut evicted = Vec::new();
        let _ = self.plugins.reactivate_persisted(
            CATALOG_TRUST_ANCHOR.as_bytes(),
            &keys_slices,
            rec.signed_index_json.as_bytes(),
            &rec.plugin_id,
            &rec.version,
            &rec.sha256,
            &wasm_bytes,
            &mut evicted,
        );
    }

    #[allow(clippy::too_many_arguments)]
    fn persist_prepared_plugin_locked(
        &self,
        prepared: vehicoule_plugins_host::PreparedPlugin,
        keys_chain: &[&[u8]],
        index_json: &[u8],
        wasm_bytes: &[u8],
        enabled: bool,
        eligibility_changed: &mut bool,
    ) -> Result<PluginSummary, FfiError> {
        let entry = prepared.entry().clone();
        let prev_record = self.store.get_installed_plugin(&entry.id)?;
        let record = InstalledPluginRecord {
            plugin_id: entry.id.clone(),
            repository: prepared.repository().to_string(),
            channel: prepared.channel().to_string(),
            version: entry.version.clone(),
            sha256: entry.sha256.clone(),
            name: entry.name.clone(),
            contract_version: entry.contract_version.clone(),
            universes: entry.universes.clone(),
            capabilities: entry.capabilities.clone(),
            allowlist: entry.allowlist.clone(),
            index_revision: prepared.index_revision(),
            installed_at_ms: now_unix_ms(),
            enabled,
            signed_index_json: std::str::from_utf8(index_json)
                .map_err(|_| FfiError::BadSignature {
                    detail: "index.json is not valid UTF-8".into(),
                })?
                .to_string(),
            signed_keys_json: encode_signed_keys(keys_chain)?,
        };

        // Write `.wasm` atomically BEFORE swapping live slot or committing SQLite so a crash
        // leaves the previous plugin intact and startup orphan GC cleans up any unused file.
        self.write_plugin_wasm_atomic(&record.sha256, wasm_bytes)?;

        let summary = if enabled {
            let mut evicted = Vec::new();
            let commit_res = self
                .plugins
                .commit_prepared_plugin_collecting(prepared, &mut evicted);
            for evicted_id in evicted.drain(..) {
                *eligibility_changed = true;
                self.purge_evicted_plugin(&evicted_id);
            }
            let manifest = match commit_res {
                Ok(manifest) => manifest,
                Err(err) => {
                    self.remove_wasm_if_unreferenced(&record.sha256);
                    return Err(err.into());
                }
            };
            *eligibility_changed = true;
            self.invalidate_revoked_plugin_state(&record.plugin_id);
            PluginSummary {
                id: manifest.id,
                name: manifest.name,
                version: manifest.version,
                contract_version: manifest.contract_version,
            }
        } else {
            let summary = PluginSummary {
                id: entry.id,
                name: entry.name,
                version: entry.version,
                contract_version: entry.contract_version,
            };
            drop(prepared);
            summary
        };

        let previous_sha256 = match self.store.commit_plugin_install(&record) {
            Ok(prev) => prev,
            Err(err) => {
                if enabled {
                    self.plugins.deactivate(&record.plugin_id);
                    self.invalidate_plugin_state(&record.plugin_id);
                    if let Some(prev) = prev_record.as_ref() {
                        // Restore the previously active slot so a SQLite failure never leaves
                        // an already-working plugin stranded inactive until restart.
                        self.reactivate_record_offline_best_effort(prev);
                    }
                }
                self.remove_wasm_if_unreferenced(&record.sha256);
                return Err(err.into());
            }
        };
        if let Some(prev_sha) = previous_sha256 {
            self.remove_wasm_if_unreferenced(&prev_sha);
        }
        Ok(summary)
    }

    fn fetch_and_verify_catalog_locked(
        &self,
        allow_default_if_unset: bool,
        eligibility_changed: &mut bool,
    ) -> Result<(CatalogFetcher, String, FetchedCatalog, VerifiedIndex), FfiError> {
        let (fetcher, effective_url) = self.build_catalog_fetcher(allow_default_if_unset)?;
        let fetched = self
            .tokio
            .block_on(fetcher.fetch_catalog(&self.catalog_cancel))?;
        let mut evicted = Vec::new();
        let verify_res = self.plugins.verify_catalog_collecting(
            CATALOG_TRUST_ANCHOR.as_bytes(),
            &[fetched.keys_json.as_bytes()],
            fetched.index_json.as_bytes(),
            self.current_time(),
            &mut evicted,
        );
        for evicted_id in evicted.drain(..) {
            *eligibility_changed = true;
            self.purge_evicted_plugin(&evicted_id);
        }
        let verified = verify_res?;
        if self.reconcile_channel_evictions(
            &verified.payload().repository,
            &verified.payload().channel,
        ) {
            *eligibility_changed = true;
        }
        Ok((fetcher, effective_url, fetched, verified))
    }

    fn activate_signed_plugin(
        &self,
        keys_chain: &[&[u8]],
        index_json: &[u8],
        now: OffsetDateTime,
        plugin_id: &str,
        wasm_bytes: &[u8],
    ) -> Result<PluginSummary, FfiError> {
        let mut eligibility_changed = false;
        let result = (|| {
            let _operation = self
                .plugin_changes
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let mut evicted = Vec::new();
            let verify_res = self.plugins.verify_catalog_collecting(
                CATALOG_TRUST_ANCHOR.as_bytes(),
                keys_chain,
                index_json,
                now,
                &mut evicted,
            );
            // Immediately invalidate backend tokens, cached stream URLs, and active playback for
            // any active plugin evicted by revocations, delistings, or cross-host disk syncs
            // even if activating `plugin_id` itself subsequently fails.
            for evicted_id in evicted.drain(..) {
                eligibility_changed = true;
                self.purge_evicted_plugin(&evicted_id);
            }
            let verified_index = verify_res?;
            if self.reconcile_channel_evictions(
                &verified_index.payload().repository,
                &verified_index.payload().channel,
            ) {
                eligibility_changed = true;
            }
            let prepared =
                self.plugins
                    .prepare_from_verified(&verified_index, plugin_id, wasm_bytes)?;
            self.persist_prepared_plugin_locked(
                prepared,
                keys_chain,
                index_json,
                wasm_bytes,
                true,
                &mut eligibility_changed,
            )
        })();
        if eligibility_changed {
            self.snapshots.invalidate_library_revision();
        }
        result
    }

    fn invalidate_plugin_state(&self, plugin_id: &str) {
        if let Some(player) = &self.platform_player {
            player.invalidate_plugin_streams(plugin_id);
        }
        let _ = self
            .tokio
            .block_on(self.coordinator.invalidate_plugin(plugin_id.to_string()));
    }

    fn invalidate_revoked_plugin_state(&self, plugin_id: &str) {
        if let Some(player) = &self.platform_player {
            player.invalidate_revoked_plugin_streams(plugin_id);
        }
        let _ = self.tokio.block_on(
            self.coordinator
                .invalidate_revoked_plugin(plugin_id.to_string()),
        );
    }

    fn is_complete_audio_copy(&self, path: &str) -> bool {
        let candidate = Path::new(path);
        let Some(name) = candidate.file_name().and_then(|value| value.to_str()) else {
            return false;
        };
        if !is_sha256_hex(name) {
            return false;
        }
        let expected = self.audio_imports.join(name);
        if candidate != expected {
            return false;
        }
        Self::is_complete_audio_copy_path(&expected)
    }

    fn is_complete_audio_copy_path(path: &Path) -> bool {
        let Ok(canonical) = std::fs::canonicalize(path) else {
            return false;
        };
        if canonical != path {
            return false;
        }
        std::fs::metadata(&canonical).is_ok_and(|meta| meta.is_file() && meta.len() > 0)
    }

    fn prepare_audio_import(
        &self,
        digest: String,
        tags: FfiAudioTags,
    ) -> Result<(String, Option<String>, MediaItem), FfiError> {
        if !is_sha256_hex(&digest) || tags.title.trim().is_empty() || tags.duration_ms == 0 {
            return Err(CoreError::InvalidInput("invalid audio import".into()).into());
        }
        let path = self.audio_imports.join(digest);
        if !Self::is_complete_audio_copy_path(&path) {
            return Err(CoreError::InvalidInput("missing private audio copy".into()).into());
        }
        let path = path
            .to_str()
            .ok_or_else(|| CoreError::InvalidInput("invalid import root".into()))?
            .to_owned();
        // Fail-soft: invalid or oversize embedded art becomes `None` and never
        // rejects the audio import (`M3.3`).
        let artwork_url = tags
            .embedded_art
            .as_deref()
            .and_then(|body| self.artwork.store_embedded(body));
        let now = now_unix_ms();
        let item = MediaItem {
            id: MediaId::new(),
            universe: vehicoule_core::Universe::Music,
            kind: vehicoule_core::MediaKind::Track,
            title: tags.title.trim().to_owned(),
            artists: tags.artist.into_iter().collect(),
            duration_ms: Some(tags.duration_ms),
            subtitle: None,
            album: tags.album,
            album_id: None,
            track_number: tags.track_number.filter(|n| *n > 0),
            disc_number: tags.disc_number.filter(|n| *n > 0),
            isrc: None,
            artwork_url,
            artwork_plugin_id: None,
            explicit: false,
            liked: false,
            liked_at_ms: None,
            created_at_ms: now,
            updated_at_ms: now,
        };
        Ok((path, tags.album_artist, item))
    }
}

fn now_unix_ms() -> i64 {
    (OffsetDateTime::now_utc().unix_timestamp_nanos() / 1_000_000) as i64
}

fn is_sha256_hex(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|byte| byte.is_ascii_digit() || matches!(byte, b'a'..=b'f'))
}

fn validate_ffi_plugin_id(plugin_id: &str) -> Result<(), FfiError> {
    if plugin_id.is_empty() || plugin_id.len() > 128 || plugin_id.trim() != plugin_id {
        return Err(FfiError::InvalidArgument {
            detail: "plugin_id must be non-empty, trimmed, and at most 128 bytes".into(),
        });
    }
    Ok(())
}

impl Drop for VehicouleHost {
    fn drop(&mut self) {
        self.observer_relay.detach();
        self.catalog_cancel.cancel();
        self.snapshots.cancel_home_refresh();
        self.downloads.cancel_all();
        let handles = std::mem::take(
            &mut *self
                .retry_tasks
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner()),
        );
        if !handles.is_empty() {
            self.tokio.block_on(async {
                for mut handle in handles {
                    if tokio::time::timeout(Duration::from_secs(2), &mut handle)
                        .await
                        .is_err()
                    {
                        handle.abort();
                        let _ = handle.await;
                    }
                }
            });
        }
        if let Err(error) = self.tokio.block_on(self.coordinator.shutdown()) {
            eprintln!("Could not finish saving playback on shutdown: {error}");
        }
        if let Some(root) = self.ephemeral_root.take() {
            let _ = std::fs::remove_dir_all(root);
        }
    }
}

#[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
#[uniffi::export]
impl VehicouleHost {
    /// Opens `library.db` and initializes the hardened libmpv backend for Desktop.
    ///
    /// libmpv owns transport and stream delivery on this host. The platform bridge and its
    /// stream tokens apply to hosts created with `open` or `new`.
    #[uniffi::constructor]
    pub fn open_desktop(data_dir: String, cache_dir: String) -> Result<Arc<Self>, FfiError> {
        Self::open_persistent(
            data_dir.into(),
            cache_dir.into(),
            HostPlayer::Desktop(MpvConfig::default()),
        )
    }
}

#[uniffi::export]
impl VehicouleHost {
    /// Initializes an ephemeral Rust host runtime (in-memory SQLite + temp cache/downloads).
    #[uniffi::constructor]
    pub fn new() -> Result<Arc<Self>, FfiError> {
        let store = LibraryStore::open_in_memory()?;
        let root = std::env::temp_dir().join(format!("vehicoule-host-{}", Uuid::new_v4()));
        Self::build(
            HostStorage {
                store,
                artwork_dir: root.join("artwork"),
                downloads_dir: root.join("downloads"),
                plugins_dir: root.join("plugins"),
                trust_dir: None,
                ephemeral_root: Some(root),
            },
            HostPlayer::PlatformBridge,
        )
    }

    /// Initializes a persistent Rust host runtime rooted at `data_dir` (SQLite + downloads +
    /// crash-safe `TrustState`) and `cache_dir` (64 MiB LRU artwork cache).
    #[uniffi::constructor]
    pub fn open(data_dir: String, cache_dir: String) -> Result<Arc<Self>, FfiError> {
        Self::open_persistent(
            data_dir.into(),
            cache_dir.into(),
            HostPlayer::PlatformBridge,
        )
    }

    /// Returns the crate version of the native host library.
    pub fn version(&self) -> String {
        env!("CARGO_PKG_VERSION").to_string()
    }

    // -------------------------------------------------------------------------
    // Plugin lifecycle, signed catalog management & revocable egress streams
    // -------------------------------------------------------------------------

    /// Activates a plugin using the build-pinned catalog root and the current clock.
    /// The caller supplies signed artifacts from the approved installation source.
    pub fn install_signed_plugin(
        &self,
        root_keys_chain: Vec<String>,
        index_json: String,
        plugin_id: String,
        wasm_bytes: Vec<u8>,
    ) -> Result<PluginSummary, FfiError> {
        let keys_chain: Vec<_> = root_keys_chain.iter().map(|keys| keys.as_bytes()).collect();
        self.activate_signed_plugin(
            &keys_chain,
            index_json.as_bytes(),
            self.current_time(),
            &plugin_id,
            &wasm_bytes,
        )
    }

    /// Returns the number of currently active plugins.
    pub fn plugin_count(&self) -> u32 {
        self.plugins.active_entries().len() as u32
    }

    /// Deactivates a plugin, immediately retires its grant (aborting all active streams),
    /// invalidates its registered playback tokens, and evicts its cached stream URLs.
    pub fn deactivate_plugin(&self, plugin_id: String) {
        {
            let _operation = self
                .plugin_changes
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            self.plugins.deactivate(&plugin_id);
            self.invalidate_plugin_state(&plugin_id);
            let _ = self.store.set_installed_plugin_enabled(&plugin_id, false);
        }
        self.snapshots.invalidate_library_revision();
    }

    /// Returns persisted plugin, consent, catalog-source, and pending-update state completely
    /// offline (zero network traffic).
    pub fn plugin_catalog_state(&self) -> Result<FfiPluginCatalogState, FfiError> {
        self.build_catalog_state()
    }

    /// Completes the first-run plugin consent flow (`docs/PLAN.md` §4).
    ///
    /// When `install_all` is `false` ("Not now"), zero network calls occur and only the consent
    /// flag is persisted. When `install_all` is `true` ("Install all"), the signed catalog and
    /// all listed plugins are fetched, verified, preflighted, persisted, and activated before
    /// marking first-run complete.
    pub fn complete_first_run(&self, install_all: bool) -> Result<FfiPluginCatalogState, FfiError> {
        let mut eligibility_changed = false;
        let result = (|| {
            let _operation = self
                .plugin_changes
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if !install_all {
                self.store
                    .set_plugin_consent(CONSENT_FIRST_RUN_COMPLETE, "true", now_unix_ms())?;
                return self.build_catalog_state();
            }

            let (fetcher, effective_url, fetched, verified) =
                self.fetch_and_verify_catalog_locked(true, &mut eligibility_changed)?;
            let mut prepared_all = Vec::with_capacity(verified.payload().plugins.len());
            for entry in &verified.payload().plugins {
                let wasm_bytes = self.tokio.block_on(fetcher.fetch_wasm(
                    &entry.url,
                    entry.size,
                    &self.catalog_cancel,
                ))?;
                let prepared =
                    self.plugins
                        .prepare_from_verified(&verified, &entry.id, &wasm_bytes)?;
                prepared_all.push((prepared, wasm_bytes));
            }

            let keys_chain = [fetched.keys_json.as_bytes()];
            for (prepared, wasm_bytes) in prepared_all {
                self.persist_prepared_plugin_locked(
                    prepared,
                    &keys_chain,
                    fetched.index_json.as_bytes(),
                    &wasm_bytes,
                    true,
                    &mut eligibility_changed,
                )?;
            }

            let now_ms = now_unix_ms();
            if self
                .store
                .get_plugin_consent(CONSENT_CATALOG_URL)?
                .is_none()
            {
                self.store
                    .set_plugin_consent(CONSENT_CATALOG_URL, &effective_url, now_ms)?;
            }
            self.store
                .set_plugin_consent(CONSENT_FIRST_RUN_COMPLETE, "true", now_ms)?;
            self.build_catalog_state()
        })();
        if eligibility_changed {
            self.snapshots.invalidate_library_revision();
        }
        result
    }

    /// Configures an HTTPS catalog base URL (official or custom) or turns the catalog source
    /// off (`None` / empty string). Clears stale pending updates if the catalog source changed.
    pub fn set_catalog_source(
        &self,
        url: Option<String>,
    ) -> Result<FfiPluginCatalogState, FfiError> {
        let _operation = self
            .plugin_changes
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let prev = self.store.get_plugin_consent(CONSENT_CATALOG_URL)?;
        let next = match url.as_deref().map(str::trim) {
            None | Some("") => None,
            Some(raw) => {
                let (normalized, _) =
                    validate_catalog_url(raw).map_err(|err| FfiError::InvalidArgument {
                        detail: err.to_string(),
                    })?;
                Some(normalized)
            }
        };
        if next != prev {
            match &next {
                Some(normalized) => {
                    self.store.set_plugin_consent(
                        CONSENT_CATALOG_URL,
                        normalized,
                        now_unix_ms(),
                    )?;
                }
                None => {
                    let _ = self.store.delete_plugin_consent(CONSENT_CATALOG_URL)?;
                }
            }
            self.store.clear_pending_plugin_updates()?;
        }
        self.build_catalog_state()
    }

    /// Explicitly checks the configured signed catalog for available plugins and updates.
    ///
    /// Verifies Ed25519 signatures and monotonic trust state, immediately evicts any revoked or
    /// delisted plugins, records non-revoked strictly newer semver versions for the same
    /// `(repository, channel)` in `pending_updates` (never auto-updating), and returns the
    /// verified catalog listing alongside updated local state.
    pub fn check_catalog_updates(&self) -> Result<FfiCatalogCheckResult, FfiError> {
        let mut eligibility_changed = false;
        let result = (|| {
            let _operation = self
                .plugin_changes
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let (_fetcher, _effective_url, _fetched, verified) =
                self.fetch_and_verify_catalog_locked(false, &mut eligibility_changed)?;
            let installed = self.store.list_installed_plugins()?;
            let installed_map: BTreeMap<String, InstalledPluginRecord> = installed
                .into_iter()
                .map(|r| (r.plugin_id.clone(), r))
                .collect();

            let now_ms = now_unix_ms();
            let revision = verified.payload().revision;
            let repo = &verified.payload().repository;
            let channel = &verified.payload().channel;
            let mut entries = Vec::with_capacity(verified.payload().plugins.len());
            for entry in &verified.payload().plugins {
                let installed_rec = installed_map.get(&entry.id);
                let installed_version = installed_rec.map(|r| r.version.clone());
                let same_source =
                    installed_rec.is_some_and(|r| r.repository == *repo && r.channel == *channel);
                let update_available = same_source
                    && installed_version
                        .as_deref()
                        .is_some_and(|v| is_newer_version(&entry.version, v));
                if update_available {
                    self.store
                        .upsert_pending_plugin_update(&PendingPluginUpdate {
                            plugin_id: entry.id.clone(),
                            available_version: entry.version.clone(),
                            available_sha256: entry.sha256.clone(),
                            index_revision: revision,
                            detected_at_ms: now_ms,
                        })?;
                } else if installed_rec.is_some() {
                    let _ = self.store.delete_pending_plugin_update(&entry.id)?;
                }
                entries.push(FfiCatalogEntry {
                    id: entry.id.clone(),
                    name: entry.name.clone(),
                    version: entry.version.clone(),
                    contract_version: entry.contract_version.clone(),
                    universes: entry.universes.clone(),
                    capabilities: entry.capabilities.clone(),
                    installed_version,
                    update_available,
                });
            }
            entries.sort_by(|a, b| a.id.cmp(&b.id));
            let state = self.build_catalog_state()?;
            Ok(FfiCatalogCheckResult { entries, state })
        })();
        if eligibility_changed {
            self.snapshots.invalidate_library_revision();
        }
        result
    }

    /// Downloads, verifies, persists, and activates a single plugin from the configured catalog.
    pub fn install_catalog_plugin(
        &self,
        plugin_id: String,
    ) -> Result<FfiPluginActionResult, FfiError> {
        validate_ffi_plugin_id(&plugin_id)?;
        let mut eligibility_changed = false;
        let result = (|| {
            let _operation = self
                .plugin_changes
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let (fetcher, _effective_url, fetched, verified) =
                self.fetch_and_verify_catalog_locked(false, &mut eligibility_changed)?;
            let entry = verified
                .payload()
                .plugins
                .iter()
                .find(|p| p.id == plugin_id)
                .ok_or_else(|| FfiError::NotFound {
                    detail: format!("plugin not found in catalog: {plugin_id}"),
                })?
                .clone();
            let wasm_bytes = self.tokio.block_on(fetcher.fetch_wasm(
                &entry.url,
                entry.size,
                &self.catalog_cancel,
            ))?;
            let prepared =
                self.plugins
                    .prepare_from_verified(&verified, &plugin_id, &wasm_bytes)?;
            let keys_chain = [fetched.keys_json.as_bytes()];
            self.persist_prepared_plugin_locked(
                prepared,
                &keys_chain,
                fetched.index_json.as_bytes(),
                &wasm_bytes,
                true,
                &mut eligibility_changed,
            )?;
            let state = self.build_catalog_state()?;
            let plugin = state
                .plugins
                .iter()
                .find(|p| p.id == plugin_id)
                .cloned()
                .ok_or(FfiError::NotInstalled { plugin_id })?;
            Ok(FfiPluginActionResult { plugin, state })
        })();
        if eligibility_changed {
            self.snapshots.invalidate_library_revision();
        }
        result
    }

    /// Updates an already-installed plugin with explicit user consent, preserving its enabled
    /// state and keeping the previous slot active if download, verification, or persistence fails.
    pub fn update_plugin(&self, plugin_id: String) -> Result<FfiPluginActionResult, FfiError> {
        validate_ffi_plugin_id(&plugin_id)?;
        let mut eligibility_changed = false;
        let result = (|| {
            let _operation = self
                .plugin_changes
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let existing = self
                .store
                .get_installed_plugin(&plugin_id)?
                .ok_or_else(|| FfiError::NotInstalled {
                    plugin_id: plugin_id.clone(),
                })?;
            let (fetcher, _effective_url, fetched, verified) =
                self.fetch_and_verify_catalog_locked(false, &mut eligibility_changed)?;
            if verified.payload().repository != existing.repository
                || verified.payload().channel != existing.channel
            {
                return Err(FfiError::PolicyDenied {
                    detail: format!(
                        "catalog source {}/{} does not match installed plugin {}/{}",
                        verified.payload().repository,
                        verified.payload().channel,
                        existing.repository,
                        existing.channel,
                    ),
                });
            }
            let entry = verified
                .payload()
                .plugins
                .iter()
                .find(|p| p.id == plugin_id)
                .ok_or_else(|| FfiError::NotFound {
                    detail: format!("plugin not found in catalog: {plugin_id}"),
                })?
                .clone();
            match compare_semver(&entry.version, &existing.version) {
                Some(std::cmp::Ordering::Greater | std::cmp::Ordering::Equal) => {}
                Some(std::cmp::Ordering::Less) => {
                    return Err(FfiError::PolicyDenied {
                        detail: format!(
                            "refusing to downgrade {plugin_id} from {} to {}",
                            existing.version, entry.version
                        ),
                    });
                }
                None => {
                    return Err(FfiError::InvalidArgument {
                        detail: format!(
                            "invalid semver version comparison: {} -> {}",
                            existing.version, entry.version
                        ),
                    });
                }
            }
            let wasm_bytes = self.tokio.block_on(fetcher.fetch_wasm(
                &entry.url,
                entry.size,
                &self.catalog_cancel,
            ))?;
            let prepared =
                self.plugins
                    .prepare_from_verified(&verified, &plugin_id, &wasm_bytes)?;
            let keys_chain = [fetched.keys_json.as_bytes()];
            self.persist_prepared_plugin_locked(
                prepared,
                &keys_chain,
                fetched.index_json.as_bytes(),
                &wasm_bytes,
                existing.enabled,
                &mut eligibility_changed,
            )?;
            let state = self.build_catalog_state()?;
            let plugin = state
                .plugins
                .iter()
                .find(|p| p.id == plugin_id)
                .cloned()
                .ok_or(FfiError::NotInstalled { plugin_id })?;
            Ok(FfiPluginActionResult { plugin, state })
        })();
        if eligibility_changed {
            self.snapshots.invalidate_library_revision();
        }
        result
    }

    /// Dismisses a pending update notification for `plugin_id` without modifying the installed
    /// plugin or performing any network access.
    pub fn dismiss_plugin_update(
        &self,
        plugin_id: String,
    ) -> Result<FfiPluginCatalogState, FfiError> {
        validate_ffi_plugin_id(&plugin_id)?;
        let _operation = self
            .plugin_changes
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let _ = self.store.delete_pending_plugin_update(&plugin_id)?;
        self.build_catalog_state()
    }

    /// Enables or disables an installed plugin completely offline.
    ///
    /// Disabling immediately retires the plugin's grant and invalidates streams. Enabling
    /// re-verifies the persisted signed catalog proof, latest monotonic `TrustState`, Wasm
    /// digest, preflight, and manifest before activating.
    pub fn set_plugin_enabled(
        &self,
        plugin_id: String,
        enabled: bool,
    ) -> Result<FfiPluginActionResult, FfiError> {
        validate_ffi_plugin_id(&plugin_id)?;
        let mut eligibility_changed = false;
        let result = (|| {
            let _operation = self
                .plugin_changes
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let record = self
                .store
                .get_installed_plugin(&plugin_id)?
                .ok_or_else(|| FfiError::NotInstalled {
                    plugin_id: plugin_id.clone(),
                })?;

            if !enabled {
                self.plugins.deactivate(&plugin_id);
                self.invalidate_plugin_state(&plugin_id);
                self.store.set_installed_plugin_enabled(&plugin_id, false)?;
                eligibility_changed = true;
            } else if !self.plugins.is_active(&plugin_id) {
                let wasm_path = self.plugin_wasm_path(&record.sha256)?;
                let wasm_bytes = std::fs::read(&wasm_path).map_err(|e| FfiError::Io {
                    detail: format!("failed to read persisted plugin wasm: {e}"),
                })?;
                let keys_docs = decode_signed_keys(&record.signed_keys_json)?;
                let key_slices: Vec<&[u8]> = keys_docs.iter().map(|s| s.as_bytes()).collect();
                let mut evicted = Vec::new();
                let outcome = self.plugins.reactivate_persisted(
                    CATALOG_TRUST_ANCHOR.as_bytes(),
                    &key_slices,
                    record.signed_index_json.as_bytes(),
                    &record.plugin_id,
                    &record.version,
                    &record.sha256,
                    &wasm_bytes,
                    &mut evicted,
                );
                for evicted_id in evicted.drain(..) {
                    eligibility_changed = true;
                    self.purge_evicted_plugin(&evicted_id);
                }
                match outcome? {
                    ReactivationOutcome::Active { .. }
                    | ReactivationOutcome::ActiveWithUpdate { .. } => {
                        self.store.set_installed_plugin_enabled(&plugin_id, true)?;
                        eligibility_changed = true;
                    }
                    ReactivationOutcome::Evicted { reason } => {
                        self.purge_evicted_plugin(&plugin_id);
                        eligibility_changed = true;
                        return Err(FfiError::BadSignature { detail: reason });
                    }
                }
            } else {
                self.store.set_installed_plugin_enabled(&plugin_id, true)?;
            }

            let state = self.build_catalog_state()?;
            let plugin = state
                .plugins
                .iter()
                .find(|p| p.id == plugin_id)
                .cloned()
                .ok_or(FfiError::NotInstalled { plugin_id })?;
            Ok(FfiPluginActionResult { plugin, state })
        })();
        if eligibility_changed {
            self.snapshots.invalidate_library_revision();
        }
        result
    }

    /// Completely uninstalls a plugin: retires its live grant and playback streams, deletes its
    /// SQLite record and pending updates, and removes its unreferenced `.wasm` file from disk.
    pub fn uninstall_plugin(&self, plugin_id: String) -> Result<FfiPluginCatalogState, FfiError> {
        validate_ffi_plugin_id(&plugin_id)?;
        {
            let _operation = self
                .plugin_changes
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            self.purge_evicted_plugin(&plugin_id);
        }
        self.snapshots.invalidate_library_revision();
        self.build_catalog_state()
    }

    /// Opens a revocable Range stream through an active plugin's allowlisted `EgressClient`.
    pub fn open_plugin_stream(
        &self,
        plugin_id: String,
        url: String,
        offset: u64,
        expected_identity: Option<StreamIdentity>,
        timeout_ms: u64,
    ) -> Result<Arc<EgressStreamHandle>, FfiError> {
        let (egress, grant) = self
            .plugins
            .egress_and_grant_for(&plugin_id)
            .ok_or(FfiError::NotInstalled { plugin_id })?;
        let cancel = CallCancel::new();
        let expected_res = expected_identity.as_ref().map(ResourceIdentity::from);
        let stream = self.tokio.block_on(egress.open_range(
            &url,
            offset,
            expected_res.as_ref(),
            Duration::from_millis(timeout_ms),
            grant.clone(),
            cancel.clone(),
        ))?;
        Ok(Arc::new(EgressStreamHandle::new(
            stream,
            self.tokio.handle().clone(),
            grant,
            cancel,
        )))
    }

    /// Opens a revocable Range stream from an opaque `stream_token` emitted by
    /// `PlatformPlayerBridge::on_load`, keeping raw stream URLs out of platform players.
    pub fn open_playback_stream(
        &self,
        stream_token: String,
        offset: u64,
        expected_identity: Option<StreamIdentity>,
        timeout_ms: u64,
    ) -> Result<Arc<EgressStreamHandle>, FfiError> {
        let player = self
            .platform_player
            .as_ref()
            .ok_or_else(|| FfiError::NotFound {
                detail: format!("unknown stream token: {stream_token}"),
            })?;
        let (reg, cancel) = player.resolve_stream_token(&stream_token)?;
        let expected_res = expected_identity.as_ref().map(ResourceIdentity::from);
        let stream = match self.tokio.block_on(reg.egress.open_range(
            &reg.url,
            offset,
            expected_res.as_ref(),
            Duration::from_millis(timeout_ms),
            reg.grant.clone(),
            cancel.clone(),
        )) {
            Ok(stream) => stream,
            Err(err) => {
                cancel.cancel();
                return Err(err.into());
            }
        };
        Ok(Arc::new(EgressStreamHandle::new(
            stream,
            self.tokio.handle().clone(),
            reg.grant,
            cancel,
        )))
    }

    // -------------------------------------------------------------------------
    // Library, collections, FTS5 search, and JSON backup
    // -------------------------------------------------------------------------

    pub fn upsert_media_item(&self, item: FfiMediaItem) -> Result<(), FfiError> {
        let music_item = item.universe == FfiUniverse::Music
            && matches!(
                item.kind,
                FfiMediaKind::Track | FfiMediaKind::Album | FfiMediaKind::Artist
            );
        let domain: MediaItem = item.into();
        self.store.upsert_media_item(&domain)?;
        // A metadata-only edit can reorder an existing like. Invalidate
        // conservatively if the committed row cannot be reread.
        if domain.liked
            || !matches!(self.store.get_media_item(&domain.id), Ok(Some(item)) if !item.liked)
        {
            self.snapshots.refresh_active_library(&self.store);
        } else if music_item {
            self.snapshots.invalidate_music_overview();
        }
        Ok(())
    }

    pub fn get_media_item(&self, media_id: String) -> Result<Option<FfiMediaItem>, FfiError> {
        Ok(self
            .store
            .get_media_item(&MediaId(media_id))?
            .map(Into::into))
    }

    pub fn delete_media_item(&self, media_id: String) -> Result<bool, FfiError> {
        let id = MediaId(media_id);
        let _guard = self
            .queue_admission
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        self.tokio
            .block_on(self.coordinator.prepare_media_deletion(id.clone()))?;
        #[cfg(test)]
        if let Some(race) = self.deletion_race.get() {
            race.wait_for_enqueue();
        }
        let deleted = self.downloads.delete_media_item(&id)?;
        drop(_guard);
        if deleted {
            self.snapshots.refresh_active_library(&self.store);
        }
        Ok(deleted)
    }

    pub fn set_liked(&self, media_id: String, liked: bool, now_ms: i64) -> Result<(), FfiError> {
        self.snapshots
            .set_liked(&self.store, &MediaId(media_id), liked, now_ms)?;
        Ok(())
    }

    /// Android stages private copies here. This path stays on the native side of Pigeon.
    pub fn audio_import_directory(&self) -> Result<String, FfiError> {
        self.audio_imports
            .to_str()
            .map(str::to_owned)
            .ok_or_else(|| CoreError::InvalidInput("invalid import root".into()).into())
    }

    /// Register a complete, app-private copy. The document name is never a path component.
    pub fn import_audio(&self, digest: String, tags: FfiAudioTags) -> Result<String, FfiError> {
        let (path, album_artist, item) = self.prepare_audio_import(digest, tags)?;
        let item = self
            .store
            .ingest_audio_import(&path, album_artist.as_deref(), item)?;
        if item.liked {
            self.snapshots.refresh_active_library(&self.store);
        } else {
            self.snapshots.invalidate_music_overview();
        }
        Ok(item.id.0)
    }

    /// Lists up to 100 tracked local folders in deterministic title order.
    pub fn local_folders(&self, offset: u32, limit: u32) -> Result<Vec<FfiLocalFolder>, FfiError> {
        Ok(self
            .store
            .local_folders(offset, limit)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Fetches one tracked local folder by opaque ID.
    pub fn local_folder(&self, id: String) -> Result<Option<FfiLocalFolder>, FfiError> {
        Ok(self.store.local_folder(&id)?.map(Into::into))
    }

    /// Persists a tracked local folder URI idempotently and clears revoked/failed state on recovery.
    pub fn track_folder(&self, uri: String, title: String) -> Result<FfiLocalFolder, FfiError> {
        let (folder, mutated) = self.store.track_folder(&uri, &title, now_unix_ms())?;
        if mutated {
            self.snapshots.invalidate_music_overview();
        }
        Ok(folder.into())
    }

    /// Stops tracking a local folder without deleting originals or imported private copies.
    pub fn stop_folder(&self, id: String) -> Result<bool, FfiError> {
        let stopped = self.store.stop_folder(&id)?;
        if stopped {
            self.snapshots.invalidate_music_overview();
        }
        Ok(stopped)
    }

    /// Starts a new opaque scan generation for tracked folder `id`, fencing earlier scans.
    pub fn begin_folder_scan(&self, id: String) -> Result<String, FfiError> {
        Ok(self.store.begin_folder_scan(&id)?)
    }

    /// Marks `(id, document)` seen in `scan` and returns `true` iff `stamp` is non-empty,
    /// unchanged, and the existing app-private copy is complete on disk.
    pub fn touch_folder_document(
        &self,
        id: String,
        scan: String,
        document: String,
        stamp: String,
    ) -> Result<bool, FfiError> {
        Ok(self.store.touch_folder_document(
            &id,
            &scan,
            &document,
            &stamp,
            now_unix_ms(),
            |path| self.is_complete_audio_copy(path),
        )?)
    }

    /// Atomically validates `scan`, registers a complete app-private copy with L5 tags, and
    /// records folder-document provenance without emitting per-file UI notifications.
    #[allow(clippy::too_many_arguments)]
    pub fn import_folder_audio(
        &self,
        id: String,
        scan: String,
        document: String,
        stamp: String,
        digest: String,
        tags: FfiAudioTags,
    ) -> Result<String, FfiError> {
        let (path, album_artist, item) = self.prepare_audio_import(digest, tags)?;
        let item = self.store.ingest_folder_audio(
            &id,
            &scan,
            &document,
            &stamp,
            &path,
            album_artist.as_deref(),
            item,
        )?;
        Ok(item.id.0)
    }

    /// Commits a folder scan, pruning unseen associations only when `!revoked && !failed`.
    /// Stale or stopped scans are fenced into a no-op; committed scans emit one Library refresh.
    pub fn finish_folder_scan(
        &self,
        id: String,
        scan: String,
        revoked: bool,
        failed: bool,
    ) -> Result<(), FfiError> {
        if self
            .store
            .finish_folder_scan(&id, &scan, revoked, failed, now_unix_ms())?
        {
            self.snapshots.refresh_active_library(&self.store);
        }
        Ok(())
    }

    /// Lists up to 100 local Music tracks for `folder_id`, or individual imports plus retained
    /// copies no longer tracked by any folder when `folder_id` is `None`.
    pub fn local_tracks(
        &self,
        folder_id: Option<String>,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<FfiMediaItem>, FfiError> {
        Ok(self
            .store
            .local_tracks(folder_id.as_deref(), offset, limit)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Checks whether `media_id` belongs to `folder_id` (or individual/retained copies when `None`).
    pub fn local_track_member(
        &self,
        folder_id: Option<String>,
        media_id: String,
    ) -> Result<bool, FfiError> {
        Ok(self
            .store
            .local_track_member(folder_id.as_deref(), &MediaId(media_id))?)
    }

    pub fn recent_audio_imports(&self) -> Result<Vec<String>, FfiError> {
        Ok(self
            .store
            .recent_audio_imports(&format!("{}/", self.audio_import_directory()?))?)
    }

    pub fn heard_track(&self, id: String) -> Result<bool, FfiError> {
        Ok(self.store.heard_track(&MediaId(id))?)
    }

    pub fn shuffle_history(
        &self,
        excluded: Option<String>,
    ) -> Result<Option<FfiListeningEntry>, FfiError> {
        Ok(self
            .store
            .shuffle_history(excluded.as_deref())?
            .map(Into::into))
    }

    pub fn music_history(
        &self,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<FfiListeningEntry>, FfiError> {
        Ok(self
            .store
            .music_history(offset, limit)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn music_chart(
        &self,
        previous: i64,
        current: i64,
        end: i64,
    ) -> Result<Vec<FfiListeningEntry>, FfiError> {
        Ok(self
            .store
            .music_chart(previous, current, end)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Read up to 100 liked Music tracks, with saved and liked totals at offset zero.
    pub fn music_page(&self, offset: u32, limit: u32) -> Result<FfiMusicPage, FfiError> {
        let page = self.store.music_page(offset, limit)?;
        Ok(FfiMusicPage {
            tracks: page.tracks.into_iter().map(Into::into).collect(),
            overview: page.overview.map(|counts| FfiMusicOverview {
                saved_tracks: counts.saved_tracks,
                liked_tracks: counts.liked_tracks,
                has_history: counts.has_history,
                has_albums: counts.has_albums,
                has_artists: counts.has_artists,
            }),
        })
    }

    /// Read up to 100 local Music albums or artists in deterministic directory order.
    pub fn music_directory(
        &self,
        artists: bool,
        favorites_only: bool,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<FfiMediaItem>, FfiError> {
        Ok(self
            .store
            .music_directory(artists, favorites_only, offset, limit)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Read up to 100 local Music tracks for a local album or artist in disc, track order.
    pub fn music_detail(
        &self,
        parent_id: String,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<FfiMediaItem>, FfiError> {
        Ok(self
            .store
            .music_detail(&MediaId(parent_id), offset, limit)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Check whether `track_id` is a local Music track belonging to local album or artist `parent_id`.
    pub fn music_member(&self, parent_id: String, track_id: String) -> Result<bool, FfiError> {
        Ok(self
            .store
            .music_member(&MediaId(parent_id), &MediaId(track_id))?)
    }

    /// Sample one local Music track for a validated local album or artist, excluding `excluded`.
    pub fn shuffle_detail(
        &self,
        parent_id: String,
        excluded: Option<String>,
    ) -> Result<Option<FfiMediaItem>, FfiError> {
        Ok(self
            .store
            .shuffle_detail(&MediaId(parent_id), excluded.as_deref())?
            .map(Into::into))
    }

    /// Validate and return a local Music album or artist destination.
    pub fn music_destination(&self, id: String) -> Result<Option<FfiMediaItem>, FfiError> {
        Ok(self.store.music_destination(&MediaId(id))?.map(Into::into))
    }

    /// Read distinct available normalized artist index buckets (`A`–`Z`, then `#`).
    pub fn music_artist_index(&self, favorites_only: bool) -> Result<Vec<String>, FfiError> {
        Ok(self.store.music_artist_index(favorites_only)?)
    }

    /// Read up to 100 validated local Music artists in normalized bucket `bucket` (`A`–`Z` or `#`).
    pub fn music_artist_page(
        &self,
        bucket: String,
        favorites_only: bool,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<FfiMediaItem>, FfiError> {
        Ok(self
            .store
            .music_artist_page(&bucket, favorites_only, offset, limit)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Read sorted distinct disc numbers for a validated local Music album (`0` for unnumbered last).
    pub fn music_discs(&self, parent_id: String) -> Result<Vec<u32>, FfiError> {
        Ok(self.store.music_discs(&MediaId(parent_id))?)
    }

    /// Read up to 100 local Music tracks for one disc (`0` for unnumbered) of a validated local album.
    pub fn music_disc_page(
        &self,
        parent_id: String,
        disc: u32,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<FfiMediaItem>, FfiError> {
        Ok(self
            .store
            .music_disc_page(&MediaId(parent_id), disc, offset, limit)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Sample one local Music track from `disc` (`0` for unnumbered) of a validated local album, excluding `excluded`.
    pub fn shuffle_disc(
        &self,
        parent_id: String,
        disc: u32,
        excluded: Option<String>,
    ) -> Result<Option<FfiMediaItem>, FfiError> {
        Ok(self
            .store
            .shuffle_disc(&MediaId(parent_id), disc, excluded.as_deref())?
            .map(Into::into))
    }

    /// Read up to 100 Music playlists in deterministic directory order.
    pub fn music_playlists(
        &self,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<FfiMusicPlaylist>, FfiError> {
        Ok(self
            .store
            .music_playlists(offset, limit)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Read one consistent Music playlist header and up to 100 tracks ordered by occurrence.
    pub fn music_playlist_page(
        &self,
        id: String,
        offset: u32,
        limit: u32,
    ) -> Result<Option<FfiMusicPlaylistPage>, FfiError> {
        Ok(self
            .store
            .music_playlist_page(&id, offset, limit)?
            .map(Into::into))
    }

    /// Read up to 100 saved Music tracks eligible to add to a Music playlist.
    pub fn music_playlist_candidates(
        &self,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<FfiMediaItem>, FfiError> {
        Ok(self
            .store
            .music_playlist_candidates(offset, limit)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Check whether `track_id` is a Music track present in Music playlist `id`.
    pub fn music_playlist_member(&self, id: String, track_id: String) -> Result<bool, FfiError> {
        Ok(self.store.music_playlist_member(&id, &MediaId(track_id))?)
    }

    /// Sample one Music track from Music playlist `id`, excluding every occurrence of `excluded`.
    pub fn shuffle_playlist(
        &self,
        id: String,
        excluded: Option<String>,
    ) -> Result<Option<FfiMediaItem>, FfiError> {
        Ok(self
            .store
            .shuffle_playlist(&id, excluded.as_deref())?
            .map(Into::into))
    }

    /// Apply one atomic CAS-guarded Music playlist edit and publish a Library update on writes.
    pub fn edit_music_playlist(
        &self,
        edit: FfiPlaylistEdit,
    ) -> Result<FfiPlaylistResult, FfiError> {
        let now_ms = (OffsetDateTime::now_utc().unix_timestamp_nanos() / 1_000_000) as i64;
        let result = self.store.edit_music_playlist(edit.into(), now_ms)?;
        if result.mutated {
            self.snapshots.refresh_active_library(&self.store);
        }
        Ok(result.into())
    }

    /// Fetch up to 100 liked items. Restart at offset zero when Library changes.
    pub fn list_liked_page(
        &self,
        universe: FfiUniverse,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<FfiMediaItem>, FfiError> {
        if !(1..=100).contains(&limit) {
            return Err(FfiError::InvalidArgument {
                detail: "liked page size must be between 1 and 100".into(),
            });
        }
        Ok(self
            .store
            .list_liked_page(universe.into(), limit as usize, offset)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn set_playback_override(
        &self,
        media_id: String,
        plugin_id: String,
        provider_item_id: String,
        now_ms: i64,
    ) -> Result<(), FfiError> {
        self.store.set_playback_override(
            &MediaId(media_id),
            &plugin_id,
            &provider_item_id,
            now_ms,
        )?;
        Ok(())
    }

    pub fn search_local(
        &self,
        query: String,
        universe: Option<FfiUniverse>,
        kind: Option<FfiMediaKind>,
        limit: u32,
    ) -> Result<Vec<FfiMediaItem>, FfiError> {
        let items = self.store.search_fts(
            &query,
            universe.map(Into::into),
            kind.map(Into::into),
            limit as usize,
        )?;
        Ok(items.into_iter().map(Into::into).collect())
    }

    pub fn upsert_collection(&self, collection: FfiCollection) -> Result<(), FfiError> {
        let domain: Collection = collection.into();
        self.store.upsert_collection(&domain)?;
        Ok(())
    }

    pub fn delete_collection(&self, collection_id: String) -> Result<bool, FfiError> {
        Ok(self.store.delete_collection(&collection_id)?)
    }

    pub fn rename_collection(
        &self,
        collection_id: String,
        title: String,
        now_ms: i64,
    ) -> Result<bool, FfiError> {
        Ok(self
            .store
            .rename_collection(&collection_id, &title, now_ms)?)
    }

    pub fn add_to_collection(
        &self,
        collection_id: String,
        media_id: String,
        added_at_ms: i64,
    ) -> Result<(), FfiError> {
        self.store
            .add_to_collection(&collection_id, &MediaId(media_id), added_at_ms)?;
        Ok(())
    }

    pub fn remove_from_collection(
        &self,
        collection_id: String,
        position: i64,
        now_ms: i64,
    ) -> Result<bool, FfiError> {
        Ok(self
            .store
            .remove_from_collection(&collection_id, position, now_ms)?)
    }

    pub fn collection_items(&self, collection_id: String) -> Result<Vec<FfiMediaItem>, FfiError> {
        let items = self.store.collection_items(&collection_id)?;
        Ok(items.into_iter().map(Into::into).collect())
    }

    pub fn top_played(
        &self,
        universe: FfiUniverse,
        limit: u32,
    ) -> Result<Vec<FfiTopPlayedEntry>, FfiError> {
        let entries = self.store.top_played(universe.into(), limit as usize)?;
        Ok(entries
            .into_iter()
            .map(|(item, play_count)| FfiTopPlayedEntry {
                item: item.into(),
                play_count,
            })
            .collect())
    }

    pub fn export_backup_json(&self, now_ms: i64) -> Result<String, FfiError> {
        Ok(self.store.export_backup_json(now_ms)?)
    }

    pub fn import_backup_json(&self, json: String) -> Result<FfiBackupImportStats, FfiError> {
        let stats = self.store.import_backup_json(&json)?;
        self.snapshots.refresh_active_library(&self.store);
        Ok(stats.into())
    }

    pub fn app_settings(&self) -> Result<FfiAppSettings, FfiError> {
        Ok(self.store.get_app_settings()?.into())
    }

    pub fn set_app_settings(&self, settings: FfiAppSettings) -> Result<FfiAppSettings, FfiError> {
        let core_settings: vehicoule_core::AppSettings = settings.into();
        let saved = self.store.set_app_settings(&core_settings, now_unix_ms())?;
        Ok(saved.into())
    }

    // -------------------------------------------------------------------------
    // Catalog & unified search (Contract 1.1)
    // -------------------------------------------------------------------------

    pub fn search_unified(
        &self,
        query: String,
        universe: FfiUniverse,
        kind: Option<FfiMediaKind>,
        limit: u32,
        include_lyrics_search: bool,
    ) -> Result<FfiUnifiedSearchResults, FfiError> {
        let cancel = CallCancel::new();
        let (generation, previous) = {
            let mut active = self
                .active_search
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            active.0 = active.0.wrapping_add(1);
            let generation = active.0;
            let prev = active.1.replace(cancel.clone());
            (generation, prev)
        };
        if let Some(previous) = previous {
            previous.cancel();
        }
        let res = self.tokio.block_on(self.catalog.search_unified(
            &query,
            universe.into(),
            kind.map(Into::into),
            limit as usize,
            include_lyrics_search,
            cancel,
        ));
        {
            let mut active = self
                .active_search
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if active.0 == generation {
                active.1 = None;
            }
        }
        Ok(res?.into())
    }

    pub fn cancel_search(&self) {
        let previous = {
            let mut active = self
                .active_search
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            active.0 = active.0.wrapping_add(1);
            active.1.take()
        };
        if let Some(search) = previous {
            search.cancel();
        }
    }

    pub fn save_search_hit(&self, hit: FfiRemoteSearchHit) -> Result<FfiMediaItem, FfiError> {
        let item = self.catalog.save_search_hit(hit.into())?;
        if item.liked {
            self.snapshots.refresh_active_library(&self.store);
        } else if item.universe == vehicoule_core::Universe::Music
            && item.kind == vehicoule_core::MediaKind::Track
        {
            self.snapshots.invalidate_music_overview();
        } else {
            self.snapshots.invalidate_library_revision();
        }
        Ok(item.into())
    }

    pub fn catalog_home(
        &self,
        plugin_id: Option<String>,
        universe: FfiUniverse,
        locale: Option<String>,
        continuation: Option<String>,
    ) -> Result<FfiCatalogHomePage, FfiError> {
        let (pid, out) = self.tokio.block_on(self.catalog.catalog_home(
            plugin_id.as_deref(),
            universe.into(),
            locale,
            continuation,
            CallCancel::new(),
        ))?;
        Ok(FfiCatalogHomePage {
            plugin_id: pid,
            shelves: out.shelves.into_iter().map(Into::into).collect(),
            continuation: out.continuation,
        })
    }

    pub fn catalog_album(
        &self,
        plugin_id: Option<String>,
        provider_album_id: String,
        locale: Option<String>,
    ) -> Result<FfiCatalogCollectionPage, FfiError> {
        let (out, tracks) =
            self.finish_catalog_tracks(self.tokio.block_on(self.catalog.catalog_album(
                plugin_id.as_deref(),
                &provider_album_id,
                locale,
                CallCancel::new(),
            )))?;
        let subtitle = if out.artists.is_empty() {
            None
        } else {
            Some(out.artists.join(", "))
        };
        Ok(FfiCatalogCollectionPage {
            provider_id: out.provider_id,
            title: out.title,
            subtitle,
            year: out.year,
            artwork_url: out.artwork_url,
            description: out.description,
            tracks: tracks.into_iter().map(Into::into).collect(),
            shelves: Vec::new(),
            continuation: None,
        })
    }

    pub fn catalog_artist(
        &self,
        plugin_id: Option<String>,
        provider_artist_id: String,
        locale: Option<String>,
    ) -> Result<FfiCatalogCollectionPage, FfiError> {
        let (out, tracks) =
            self.finish_catalog_tracks(self.tokio.block_on(self.catalog.catalog_artist(
                plugin_id.as_deref(),
                &provider_artist_id,
                locale,
                CallCancel::new(),
            )))?;
        Ok(FfiCatalogCollectionPage {
            provider_id: out.provider_id,
            title: out.name,
            subtitle: None,
            year: None,
            artwork_url: out.artwork_url,
            description: out.description,
            tracks: tracks.into_iter().map(Into::into).collect(),
            shelves: out.shelves.into_iter().map(Into::into).collect(),
            continuation: None,
        })
    }

    pub fn catalog_playlist(
        &self,
        plugin_id: Option<String>,
        provider_playlist_id: String,
        locale: Option<String>,
        continuation: Option<String>,
    ) -> Result<FfiCatalogCollectionPage, FfiError> {
        let (out, tracks) =
            self.finish_catalog_tracks(self.tokio.block_on(self.catalog.catalog_playlist(
                plugin_id.as_deref(),
                &provider_playlist_id,
                locale,
                continuation,
                CallCancel::new(),
            )))?;
        Ok(FfiCatalogCollectionPage {
            provider_id: out.provider_id,
            title: out.title,
            subtitle: out.author,
            year: None,
            artwork_url: out.artwork_url,
            description: out.description,
            tracks: tracks.into_iter().map(Into::into).collect(),
            shelves: Vec::new(),
            continuation: out.continuation,
        })
    }

    pub fn fetch_lyrics(
        &self,
        media_id: String,
        plugin_id: Option<String>,
    ) -> Result<FfiLyrics, FfiError> {
        let item = self
            .store
            .get_media_item(&MediaId(media_id.clone()))?
            .ok_or(FfiError::NotFound { detail: media_id })?;
        let pair = self.tokio.block_on(self.catalog.lyrics_for_item(
            &item,
            plugin_id.as_deref(),
            CallCancel::new(),
        ))?;
        Ok(FfiLyrics::from_pair(pair))
    }

    // -------------------------------------------------------------------------
    // Scoped snapshots & decoupled playhead
    // -------------------------------------------------------------------------

    /// Attaches a reactive observer receiving scoped snapshot change notifications off-Tokio.
    pub fn attach_snapshot_observer(&self, observer: Box<dyn SnapshotObserver>) {
        self.observer_relay
            .attach(&self.snapshots, self.tokio.handle(), observer);
    }

    /// Detaches any active reactive snapshot observer.
    pub fn detach_snapshot_observer(&self) {
        self.observer_relay.detach();
    }

    /// Rebuilds and publishes `HomeSnapshot` combining local SQLite sections with shelves
    /// collected concurrently from active `catalog` plugins for `universe`.
    pub fn refresh_home(
        &self,
        universe: FfiUniverse,
        locale: Option<String>,
    ) -> Result<FfiHomeSnapshot, FfiError> {
        let snap = self.tokio.block_on(self.catalog.refresh_home(
            &self.snapshots,
            universe.into(),
            locale,
            CallCancel::new(),
        ))?;
        Ok(snap.into())
    }

    pub fn cancel_home_refresh(&self) {
        self.snapshots.cancel_home_refresh();
    }

    pub fn refresh_library(&self, universe: FfiUniverse) -> Result<FfiLibrarySnapshot, FfiError> {
        let snap = self
            .tokio
            .block_on(self.snapshots.refresh_library(&self.store, universe.into()))?;
        Ok(snap.into())
    }

    pub fn home_snapshot(&self) -> FfiHomeSnapshot {
        self.snapshots.home_snapshot().into()
    }

    pub fn library_snapshot(&self) -> FfiLibrarySnapshot {
        self.snapshots
            .library_snapshot_with_store(&self.store)
            .into()
    }

    pub fn player_snapshot(&self) -> FfiPlayerSnapshot {
        self.snapshots.player_snapshot().into()
    }

    pub fn queue_snapshot(&self) -> FfiQueueSnapshot {
        self.snapshots.queue_snapshot().into()
    }

    pub fn playhead_snapshot(&self) -> FfiPlayheadSnapshot {
        self.snapshots
            .scope_playhead(*self.playhead_rx.borrow())
            .into()
    }

    // -------------------------------------------------------------------------
    // PlaybackCoordinator commands & platform player bridge
    // -------------------------------------------------------------------------

    pub fn attach_player_bridge(&self, bridge: Box<dyn PlatformPlayerBridge>) {
        if let Some(player) = &self.platform_player {
            player.attach_bridge(bridge);
        }
    }

    pub fn detach_player_bridge(&self) {
        if let Some(player) = &self.platform_player {
            player.detach_bridge();
        }
    }

    /// Releases the transport and saves the playhead for the current queue entry.
    pub fn playback_suspend(&self) -> Result<(), FfiError> {
        self.tokio.block_on(self.coordinator.suspend())?;
        Ok(())
    }

    pub fn report_playback_loaded(&self, load_id: u64) {
        if let Some(player) = &self.platform_player {
            player.emit_loaded(load_id);
        }
    }

    pub fn report_playback_state(&self, load_id: u64, state: FfiPlaybackState) {
        if let Some(player) = &self.platform_player {
            player.emit_state(load_id, state.into());
        }
    }

    pub fn report_playback_ended(&self, load_id: u64) {
        if let Some(player) = &self.platform_player {
            player.emit_ended(load_id);
        }
    }

    pub fn report_playback_error(&self, load_id: u64, error: FfiError) {
        let Some(player) = &self.platform_player else {
            return;
        };
        let core_err = match error {
            FfiError::Revoked => CoreError::Revoked,
            FfiError::NotFound { detail } => CoreError::NotFound(detail),
            FfiError::NotInstalled { .. } => CoreError::NoActiveProvider,
            FfiError::Cancelled => CoreError::Egress(EgressError::Cancelled),
            FfiError::Offline { detail } => CoreError::Egress(EgressError::Offline(detail)),
            FfiError::UpstreamTimeout { detail } => {
                CoreError::Egress(EgressError::UpstreamTimeout(detail))
            }
            FfiError::DeadlineExceeded => CoreError::Egress(EgressError::DeadlineExceeded),
            FfiError::PolicyDenied { detail } => {
                CoreError::Egress(EgressError::PolicyDenied(detail))
            }
            FfiError::IdentityMismatch => CoreError::Egress(EgressError::IdentityMismatch),
            FfiError::HttpStatus { status } => CoreError::Egress(EgressError::HttpStatus(status)),
            FfiError::ResponseTooLarge { limit } => {
                CoreError::Egress(EgressError::ResponseTooLarge {
                    limit: limit.min(usize::MAX as u64) as usize,
                })
            }
            other => CoreError::Playback(other.to_string()),
        };
        player.emit_error(load_id, core_err);
    }

    pub fn report_playhead(&self, playhead: FfiPlayheadSnapshot, seek_id: u64) {
        if let Some(player) = &self.platform_player {
            let mut snapshot: PlayheadSnapshot = playhead.into();
            snapshot.seek_id = seek_id;
            player.update_playhead(snapshot);
        }
    }

    pub fn playback_set_queue(
        &self,
        media_ids: Vec<String>,
        start_index: u64,
    ) -> Result<(), FfiError> {
        let start = checked_index(start_index)?;
        let _guard = self.lock_queue_admission();
        let domain_items = self
            .store
            .queue_items(media_ids.into_iter().map(MediaId).collect())?;
        self.tokio
            .block_on(self.coordinator.set_queue(domain_items, start))?;
        Ok(())
    }

    pub fn playback_set_queue_for_selection(
        &self,
        media_ids: Vec<String>,
        start_index: u64,
        expected_media_id: Option<String>,
        expected_load_id: Option<u64>,
    ) -> Result<bool, FfiError> {
        let start = checked_index(start_index)?;
        let _guard = self.lock_queue_admission();
        let domain_items = self
            .store
            .queue_items(media_ids.into_iter().map(MediaId).collect())?;
        let applied = self
            .tokio
            .block_on(self.coordinator.set_queue_for_selection(
                domain_items,
                start,
                expected_media_id.map(MediaId),
                expected_load_id,
            ))?;
        Ok(applied)
    }

    pub fn playback_enqueue_next(&self, media_id: String) -> Result<(), FfiError> {
        let _guard = self.lock_queue_admission();
        let item = self.queue_item(media_id)?;
        self.tokio.block_on(self.coordinator.enqueue_next(item))?;
        Ok(())
    }

    pub fn playback_enqueue_end(&self, media_id: String) -> Result<(), FfiError> {
        let _guard = self.lock_queue_admission();
        let item = self.queue_item(media_id)?;
        self.tokio.block_on(self.coordinator.enqueue_end(item))?;
        Ok(())
    }

    pub fn playback_remove_at(&self, index: u64) -> Result<(), FfiError> {
        let idx = checked_index(index)?;
        self.tokio.block_on(self.coordinator.remove_at(idx))?;
        Ok(())
    }

    pub fn playback_remove_entry(&self, entry_id: u64) -> Result<(), FfiError> {
        self.tokio
            .block_on(self.coordinator.remove_entry(entry_id))?;
        Ok(())
    }

    pub fn playback_move_item(&self, from: u64, to: u64) -> Result<(), FfiError> {
        let from_idx = checked_index(from)?;
        let to_idx = checked_index(to)?;
        self.tokio
            .block_on(self.coordinator.move_item(from_idx, to_idx))?;
        Ok(())
    }

    pub fn playback_move_entry(&self, entry_id: u64, to: u64) -> Result<(), FfiError> {
        let to_idx = checked_index(to)?;
        self.tokio
            .block_on(self.coordinator.move_entry(entry_id, to_idx))?;
        Ok(())
    }

    pub fn playback_clear_queue(&self) -> Result<(), FfiError> {
        self.tokio.block_on(self.coordinator.clear_queue())?;
        Ok(())
    }

    pub fn playback_play(&self) -> Result<(), FfiError> {
        self.tokio.block_on(self.coordinator.play())?;
        Ok(())
    }

    pub fn playback_pause(&self) -> Result<(), FfiError> {
        self.tokio.block_on(self.coordinator.pause())?;
        Ok(())
    }

    pub fn playback_toggle_play_pause(&self) -> Result<(), FfiError> {
        self.tokio.block_on(self.coordinator.toggle_play_pause())?;
        Ok(())
    }

    pub fn playback_toggle_play_pause_for_selection(
        &self,
        expected_media_id: String,
        expected_load_id: Option<u64>,
        expected_will_pause: bool,
    ) -> Result<bool, FfiError> {
        let applied = self
            .tokio
            .block_on(self.coordinator.toggle_play_pause_for_selection(
                MediaId(expected_media_id),
                expected_load_id,
                expected_will_pause,
            ))?;
        Ok(applied)
    }

    pub fn playback_stop(&self) -> Result<(), FfiError> {
        self.tokio.block_on(self.coordinator.stop())?;
        Ok(())
    }

    pub fn playback_next(&self) -> Result<(), FfiError> {
        self.tokio.block_on(self.coordinator.next())?;
        Ok(())
    }

    pub fn playback_previous(&self) -> Result<(), FfiError> {
        self.tokio.block_on(self.coordinator.previous())?;
        Ok(())
    }

    pub fn playback_jump_to(&self, index: u64) -> Result<(), FfiError> {
        let idx = checked_index(index)?;
        self.tokio.block_on(self.coordinator.jump_to(idx))?;
        Ok(())
    }

    pub fn playback_jump_to_entry(&self, entry_id: u64) -> Result<(), FfiError> {
        self.tokio
            .block_on(self.coordinator.jump_to_entry(entry_id))?;
        Ok(())
    }

    pub fn playback_seek(&self, position_ms: u64) -> Result<(), FfiError> {
        self.tokio.block_on(self.coordinator.seek(position_ms))?;
        Ok(())
    }

    pub fn playback_seek_for_load(&self, load_id: u64, position_ms: u64) -> Result<(), FfiError> {
        self.tokio
            .block_on(self.coordinator.seek_for_load(load_id, position_ms))?;
        Ok(())
    }

    pub fn playback_seek_for_selection(
        &self,
        expected_media_id: String,
        expected_load_id: Option<u64>,
        position_ms: u64,
    ) -> Result<bool, FfiError> {
        let accepted = self.tokio.block_on(self.coordinator.seek_for_selection(
            MediaId(expected_media_id),
            expected_load_id,
            position_ms,
        ))?;
        Ok(accepted)
    }

    pub fn playback_set_volume(&self, volume: f32) -> Result<(), FfiError> {
        self.tokio.block_on(self.coordinator.set_volume(volume))?;
        Ok(())
    }

    /// Returns the mode after the coordinator publishes it to Player.
    pub fn playback_cycle_repeat(&self) -> Result<FfiRepeatMode, FfiError> {
        Ok(self.tokio.block_on(self.coordinator.cycle_repeat())?.into())
    }

    pub fn playback_set_repeat_mode(&self, mode: FfiRepeatMode) -> Result<(), FfiError> {
        self.tokio
            .block_on(self.coordinator.set_repeat_mode(mode.into()))?;
        Ok(())
    }

    pub fn playback_toggle_shuffle(&self) -> Result<(), FfiError> {
        self.tokio.block_on(self.coordinator.toggle_shuffle())?;
        Ok(())
    }

    // -------------------------------------------------------------------------
    // Artwork LRU + OkLab accent & downloads
    // -------------------------------------------------------------------------

    /// Resolves the library item's artwork through the Rust cache and active plugin, if any.
    pub fn artwork_for_media(
        &self,
        media_id: String,
    ) -> Result<Option<FfiCachedArtwork>, FfiError> {
        let media_id = MediaId(media_id);
        let Some(item) = self.store.get_media_item(&media_id)? else {
            return Ok(None);
        };
        let Some(url) = item.artwork_url else {
            return Ok(None);
        };
        if let Some(plugin_id) = item.artwork_plugin_id {
            return self
                .fetch_artwork(plugin_id, url, Some(media_id.0))
                .map(Some);
        }
        let Some(cached) = self.artwork.get_cached(&url) else {
            return Ok(None);
        };
        self.tokio
            .block_on(self.coordinator.set_current_accent(media_id, cached.accent))?;
        Ok(Some(cached.into()))
    }

    /// Fetches (or hits disk LRU cache for) artwork strictly through `plugin_id`'s
    /// allowlisted `EgressClient` + revocable `GrantToken`, computing its OkLab accent.
    pub fn fetch_artwork(
        &self,
        plugin_id: String,
        url: String,
        accent_for_media_id: Option<String>,
    ) -> Result<FfiCachedArtwork, FfiError> {
        let Some((egress, grant)) = self.plugins.egress_and_grant_for(&plugin_id) else {
            return Err(FfiError::NotInstalled { plugin_id });
        };
        let cached = self.tokio.block_on(self.artwork.get_or_fetch(
            &plugin_id,
            &url,
            &egress,
            &grant,
            &CallCancel::new(),
        ))?;
        if let Some(media_id) = accent_for_media_id {
            let _ = self.tokio.block_on(
                self.coordinator
                    .set_current_accent(MediaId(media_id), cached.accent),
            );
        }
        Ok(cached.into())
    }

    /// Returns the raw artwork bytes + OkLab accent for a library item, without
    /// leaking file paths or source URLs across the FFI boundary (`M3.3`).
    ///
    /// Embedded/local artwork is read directly from the disk LRU cache. Plugin-attributed
    /// artwork is resolved through the plugin's egress grant. Missing items, uninstalled
    /// plugins, and cache misses all resolve to `Ok(None)`.
    pub fn artwork_bytes_for_media(
        &self,
        media_id: String,
    ) -> Result<Option<FfiArtworkBytes>, FfiError> {
        let id = MediaId(media_id.clone());
        let Some(item) = self.store.get_media_item(&id)? else {
            return Ok(None);
        };
        let Some(url) = item.artwork_url else {
            return Ok(None);
        };
        let resolved: Option<(Vec<u8>, vehicoule_core::AccentSeed)> =
            if let Some(plugin_id) = item.artwork_plugin_id {
                let Some((egress, grant)) = self.plugins.egress_and_grant_for(&plugin_id) else {
                    return Ok(None);
                };
                let cached = self.tokio.block_on(self.artwork.get_or_fetch(
                    &plugin_id,
                    &url,
                    &egress,
                    &grant,
                    &CallCancel::new(),
                ))?;
                // Remote cache keys are plugin-scoped; read through the shared capped reader.
                self.artwork.read_cached_bytes(&cached)
            } else {
                self.artwork.read_bytes(&url)
            };
        let Some((bytes, accent)) = resolved else {
            return Ok(None);
        };
        // Best-effort accent notification: an artwork byte read must not fail solely
        // because the playback coordinator declined or ignored an accent update.
        let _ = self
            .tokio
            .block_on(self.coordinator.set_current_accent(id, accent));
        Ok(Some(FfiArtworkBytes {
            bytes,
            accent: accent.into(),
        }))
    }

    /// Returns raw artwork bytes + OkLab accent for a transient plugin-attributed
    /// artwork URL (e.g. Explore/Home shelf cards or remote search hits before the
    /// item is persisted into SQLite), strictly through `plugin_id`'s allowlisted
    /// `EgressClient` + revocable `GrantToken` and bounded disk LRU cache.
    ///
    /// Empty inputs and uninstalled/disabled plugins resolve to `Ok(None)`.
    pub fn artwork_bytes_for_plugin_url(
        &self,
        plugin_id: String,
        url: String,
    ) -> Result<Option<FfiArtworkBytes>, FfiError> {
        if plugin_id.trim().is_empty() || url.trim().is_empty() {
            return Ok(None);
        }
        let Some((egress, grant)) = self.plugins.egress_and_grant_for(&plugin_id) else {
            return Ok(None);
        };
        let cached = self.tokio.block_on(self.artwork.get_or_fetch(
            &plugin_id,
            &url,
            &egress,
            &grant,
            &CallCancel::new(),
        ))?;
        let Some((bytes, accent)) = self.artwork.read_cached_bytes(&cached) else {
            return Ok(None);
        };
        Ok(Some(FfiArtworkBytes {
            bytes,
            accent: accent.into(),
        }))
    }

    /// Starts or resumes a verifiable, cancellable offline download strictly through
    /// the active plugin's allowlisted `EgressClient` + revocable `GrantToken`.
    pub fn download_media(&self, params: FfiDownloadParams) -> Result<FfiDownloadRecord, FfiError> {
        let (egress, grant) = self
            .plugins
            .egress_and_grant_for(&params.plugin_id)
            .ok_or_else(|| FfiError::NotInstalled {
                plugin_id: params.plugin_id.clone(),
            })?;
        let expected_identity = params
            .expected_identity
            .as_ref()
            .map(ResourceIdentity::from);
        let domain_params = DownloadParams {
            download_id: params.download_id,
            media_id: MediaId(params.media_id),
            plugin_id: params.plugin_id,
            provider_item_id: params.provider_item_id,
            source_url: params.source_url,
            file_name: params.file_name,
            expected_identity,
        };
        let record = self.tokio.block_on(self.downloads.download_stream(
            domain_params,
            &egress,
            grant,
        ))?;
        Ok(record.into())
    }

    /// Resolves and downloads a saved track without requiring the shell to supply a URL.
    pub fn download_saved_track(&self, media_id: String) -> Result<FfiDownloadRecord, FfiError> {
        let record = self.tokio.block_on(
            self.downloads
                .download_saved_track(MediaId(media_id), self.gateway.as_ref()),
        )?;
        Ok(record.into())
    }

    pub fn list_downloads(
        &self,
        universe: Option<FfiUniverse>,
        status: Option<FfiDownloadStatus>,
    ) -> Result<Vec<FfiDownloadRecord>, FfiError> {
        let records = match universe {
            Some(u) => self
                .store
                .list_downloads_for_universe(u.into(), status.map(Into::into))?,
            None => self.store.list_downloads(status.map(Into::into))?,
        };
        Ok(records.into_iter().map(Into::into).collect())
    }

    pub fn cancel_download(&self, download_id: String) -> bool {
        self.downloads.cancel(&download_id)
    }

    /// Cancel active downloads for a media item, even before a download ID is returned.
    pub fn cancel_downloads_for_media(&self, media_id: String) -> bool {
        self.downloads
            .cancel_downloads_for_media(&MediaId(media_id))
    }

    /// Lists bounded, deterministic offline pages (`1..=100`) across all universes.
    /// `transfers = true` returns active, non-completed, interrupted, and broken records;
    /// `transfers = false` returns only inactive verified regular final copies.
    pub fn offline_page(
        &self,
        transfers: bool,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<FfiOfflineEntry>, FfiError> {
        let entries =
            self.downloads
                .offline_page(transfers, offset, limit, self.gateway.as_ref())?;
        Ok(entries.into_iter().map(Into::into).collect())
    }

    /// Returns `true` iff `id` is a verified offline copy for playable Music track `media_id`.
    pub fn offline_member(&self, id: String, media_id: String) -> Result<bool, FfiError> {
        Ok(self.downloads.offline_member(&id, &MediaId(media_id))?)
    }

    /// Executes a version-checked `Cancel`, `Retry`, or `Remove` action on an offline entry.
    pub fn manage_download(
        &self,
        id: String,
        version: String,
        action: FfiOfflineAction,
    ) -> Result<bool, FfiError> {
        match self
            .downloads
            .manage_download(&id, &version, action.into(), self.gateway.as_ref())?
        {
            OfflineActionOutcome::Rejected => Ok(false),
            OfflineActionOutcome::Applied => Ok(true),
            OfflineActionOutcome::RetryReserved(reserved) => {
                let downloads = self.downloads.clone();
                let gateway = Arc::clone(&self.gateway);
                let handle = self.tokio.handle().spawn(async move {
                    let _ = downloads
                        .run_reserved_retry(reserved, gateway.as_ref())
                        .await;
                });
                let mut tasks = self
                    .retry_tasks
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                tasks.retain(|task| !task.is_finished());
                tasks.push(handle);
                Ok(true)
            }
        }
    }
}

fn checked_index(idx: u64) -> Result<usize, FfiError> {
    usize::try_from(idx).map_err(|_| FfiError::InvalidArgument {
        detail: format!("index out of range: {idx}"),
    })
}

#[cfg(test)]
mod tests {
    use std::path::{Path, PathBuf};
    use std::sync::mpsc;

    use super::*;

    struct TempDirGuard(PathBuf);

    impl TempDirGuard {
        fn new(prefix: &str) -> Self {
            let path = std::env::temp_dir().join(format!("{prefix}-{}", Uuid::new_v4()));
            Self(path)
        }

        fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for TempDirGuard {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn catalog_dir() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../vehicoule-plugins/catalog")
    }

    fn catalog_valid_now(catalog: &Path) -> OffsetDateTime {
        let raw = std::fs::read_to_string(catalog.join("index.json")).unwrap();
        let ts = raw
            .split("\"generatedAt\": \"")
            .nth(1)
            .unwrap()
            .split('"')
            .next()
            .unwrap();
        let y: i32 = ts[0..4].parse().unwrap();
        let mo = time::Month::try_from(ts[5..7].parse::<u8>().unwrap()).unwrap();
        let d: u8 = ts[8..10].parse().unwrap();
        let h: u8 = ts[11..13].parse().unwrap();
        let mi: u8 = ts[14..16].parse().unwrap();
        let s: u8 = ts[17..19].parse().unwrap();
        OffsetDateTime::new_utc(
            time::Date::from_calendar_date(y, mo, d).unwrap(),
            time::Time::from_hms(h, mi, s).unwrap(),
        ) + time::Duration::hours(1)
    }

    fn catalog_plugin_wasm_path(catalog: &Path, plugin_id: &str) -> PathBuf {
        let raw = std::fs::read_to_string(catalog.join("index.json")).unwrap();
        let needle = format!("\"id\": \"{plugin_id}\"");
        let after_id = raw.split(&needle).nth(1).unwrap();
        let url = after_id
            .split("\"url\": \"")
            .nth(1)
            .unwrap()
            .split('"')
            .next()
            .unwrap();
        catalog.join(url)
    }

    fn sample_ffi_item(id: &str, title: &str) -> FfiMediaItem {
        FfiMediaItem {
            id: id.into(),
            universe: FfiUniverse::Music,
            kind: FfiMediaKind::Track,
            title: title.into(),
            subtitle: None,
            artists: vec!["Daft Punk".into()],
            album: Some("Discovery".into()),
            album_id: None,
            track_number: Some(1),
            disc_number: Some(1),
            duration_ms: Some(320_000),
            isrc: None,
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
    fn media_identity_survives_import_and_drives_home_picks() {
        let host = VehicouleHost::new().unwrap();
        let mut book = sample_ffi_item("comic", "Sillage");
        book.universe = FfiUniverse::Books;
        assert!(matches!(
            host.upsert_media_item(book.clone()),
            Err(FfiError::InvalidArgument { .. })
        ));
        book.kind = FfiMediaKind::Comic;
        host.upsert_media_item(book.clone()).unwrap();
        host.set_liked(book.id.clone(), true, 10).unwrap();
        let mut series = sample_ffi_item("series", "Collection");
        series.universe = FfiUniverse::Video;
        series.kind = FfiMediaKind::Series;
        host.upsert_media_item(series.clone()).unwrap();
        assert!(
            host.refresh_home(FfiUniverse::Video, None)
                .unwrap()
                .random_pick
                .is_none()
        );
        let mut episode = series.clone();
        episode.kind = FfiMediaKind::Episode;
        assert!(matches!(
            host.upsert_media_item(episode.clone()),
            Err(FfiError::InvalidArgument { .. })
        ));
        episode.id = "episode".into();
        host.upsert_media_item(episode.clone()).unwrap();
        let backup = host.export_backup_json(20).unwrap();
        let restored = VehicouleHost::new().unwrap();
        restored.import_backup_json(backup).unwrap();
        for item in [episode, book] {
            let pick = restored
                .refresh_home(item.universe, None)
                .unwrap()
                .random_pick
                .unwrap();
            assert_eq!(pick.id, item.id);
            assert_eq!(pick.kind, item.kind);
            assert_eq!(pick.liked, item.kind == FfiMediaKind::Comic);
        }
        let incoming = VehicouleHost::new().unwrap();
        incoming
            .upsert_media_item(sample_ffi_item("aaa", "Rollback"))
            .unwrap();
        incoming
            .upsert_media_item(sample_ffi_item("comic", "Collision"))
            .unwrap();
        assert!(matches!(
            restored.import_backup_json(incoming.export_backup_json(30).unwrap()),
            Err(FfiError::BackupFormat { .. })
        ));
        assert!(restored.get_media_item("aaa".into()).unwrap().is_none());
        assert_eq!(
            restored
                .refresh_library(FfiUniverse::Books)
                .unwrap()
                .liked_items[0]
                .title,
            "Sillage"
        );
    }

    struct LibraryObserver(mpsc::Sender<u64>);
    impl SnapshotObserver for LibraryObserver {
        fn on_snapshot_changed(&self, kind: FfiSnapshotKind, version: u64) {
            if matches!(kind, FfiSnapshotKind::Library) {
                let _ = self.0.send(version);
            }
        }
    }

    #[test]
    fn saving_an_existing_liked_search_hit_updates_the_preview() {
        let host = VehicouleHost::new().unwrap();
        let catalog = catalog_dir();
        let plugin = "org.vehicoule.ytm";
        host.activate_signed_plugin(
            &[&std::fs::read(catalog.join("keys.json")).unwrap()],
            &std::fs::read(catalog.join("index.json")).unwrap(),
            catalog_valid_now(&catalog),
            plugin,
            &std::fs::read(catalog_plugin_wasm_path(&catalog, plugin)).unwrap(),
        )
        .unwrap();
        let hit = |title| FfiRemoteSearchHit {
            plugin_id: plugin.into(),
            provider_name: "YouTube Music".into(),
            provider_id: "song".into(),
            item: sample_ffi_item("transient", title),
            preview_url: None,
        };
        let saved = host.save_search_hit(hit("First")).unwrap();
        host.set_liked(saved.id, true, 42).unwrap();
        let (tx, rx) = mpsc::channel();
        host.attach_snapshot_observer(Box::new(LibraryObserver(tx)));
        let edited = host.save_search_hit(hit("Edited")).unwrap();
        let snapshot = host.library_snapshot();
        assert_eq!(snapshot.liked_items, vec![edited]);
        assert_eq!(snapshot.liked_items[0].title, "Edited");
        let deadline = std::time::Instant::now() + Duration::from_secs(3);
        while rx
            .recv_timeout(deadline.saturating_duration_since(std::time::Instant::now()))
            .unwrap()
            < snapshot.version
        {}
    }

    #[test]
    fn deleting_and_restoring_likes_restarts_pagination() {
        let host = VehicouleHost::new().unwrap();
        for index in 0..101 {
            let id = format!("track-{index:03}");
            host.store
                .upsert_media_item(&sample_ffi_item(&id, &id).into())
                .unwrap();
            host.store.set_liked(&MediaId(id), true, 42).unwrap();
        }
        let music = FfiUniverse::Music;
        let backup = host.export_backup_json(50).unwrap();
        let (tx, rx) = mpsc::channel();
        host.attach_snapshot_observer(Box::new(LibraryObserver(tx)));
        let verify = |first: &str, remaining: usize| {
            let snapshot = host.library_snapshot();
            assert_eq!(
                snapshot.liked_items,
                host.list_liked_page(music, 0, 100).unwrap()
            );
            assert_eq!(snapshot.liked_items[0].id, first);
            assert_eq!(
                host.list_liked_page(music, 100, 100).unwrap().len(),
                remaining
            );
            assert_eq!(
                rx.recv_timeout(Duration::from_secs(3)).unwrap(),
                snapshot.version
            );
        };
        host.refresh_library(music).unwrap();
        verify("track-000", 1);
        assert!(host.delete_media_item("track-000".into()).unwrap());
        verify("track-001", 0);
        host.import_backup_json(backup).unwrap();
        verify("track-000", 1);
        let mut edited = sample_ffi_item("track-100", "Edited");
        edited.updated_at_ms = 80;
        host.upsert_media_item(edited).unwrap();
        verify("track-100", 1);
    }

    #[test]
    fn catalog_batches_invalidate_counts_and_refresh_likes_after_partial_failure() {
        let host = VehicouleHost::new().unwrap();
        let initial = host.library_snapshot().version;
        host.finish_catalog_tracks(Ok(((), vec![]))).unwrap();
        assert_eq!(host.library_snapshot().version, initial);

        let track: MediaItem = sample_ffi_item("catalog", "First").into();
        host.store.upsert_media_item(&track).unwrap();
        let before = host.library_snapshot().version;
        host.finish_catalog_tracks(Ok(((), vec![track.clone()])))
            .unwrap();
        assert!(host.library_snapshot().version > before);
        assert_eq!(
            host.music_page(0, 4)
                .unwrap()
                .overview
                .unwrap()
                .saved_tracks,
            1
        );

        host.set_liked("catalog".into(), true, 42).unwrap();
        let other: MediaItem = sample_ffi_item("other", "Other").into();
        host.store.upsert_media_item(&other).unwrap();
        let mut edited = host.store.get_media_item(&track.id).unwrap().unwrap();
        edited.title = "Mixed batch".into();
        host.store.upsert_media_item(&edited).unwrap();
        host.finish_catalog_tracks(Ok(((), vec![other, edited.clone()])))
            .unwrap();
        assert_eq!(host.library_snapshot().liked_items[0].title, "Mixed batch");

        edited.title = "Updated".into();
        host.store.upsert_media_item(&edited).unwrap();
        let error = CoreError::InvalidInput("later track failed".into());
        assert!(host.finish_catalog_tracks::<()>(Err(error)).is_err());
        assert_eq!(host.library_snapshot().liked_items[0].title, "Updated");
    }

    #[test]
    fn music_overview_and_offsets_only_include_music_tracks() {
        let host = VehicouleHost::new().unwrap();
        let empty = host.music_page(0, 4).unwrap();
        assert_eq!(empty.overview.unwrap().saved_tracks, 0);
        assert!(empty.tracks.is_empty());
        let (tx, rx) = mpsc::channel();
        host.attach_snapshot_observer(Box::new(LibraryObserver(tx)));
        host.upsert_media_item(sample_ffi_item("saved", "Saved"))
            .unwrap();
        assert!(rx.recv_timeout(Duration::from_secs(3)).unwrap() > 0);
        for (id, universe, kind) in [
            ("album", FfiUniverse::Music, FfiMediaKind::Album),
            ("other", FfiUniverse::Video, FfiMediaKind::Movie),
        ] {
            let mut item = sample_ffi_item(id, id);
            item.universe = universe;
            item.kind = kind;
            host.upsert_media_item(item).unwrap();
            host.set_liked(id.into(), true, 99).unwrap();
        }
        for index in (0..101).rev() {
            let id = format!("track-{index:03}");
            host.store
                .upsert_media_item(&sample_ffi_item(&id, &id).into())
                .unwrap();
            host.store.set_liked(&MediaId(id), true, 42).unwrap();
        }
        let first = host.music_page(0, 100).unwrap();
        assert_eq!(
            first.overview,
            Some(FfiMusicOverview {
                saved_tracks: 102,
                liked_tracks: 101,
                has_history: false,
                has_albums: false,
                has_artists: false,
            })
        );
        assert_eq!(first.tracks.len(), 100);
        assert_eq!(first.tracks[0].id, "track-000");
        let last = host.music_page(100, 100).unwrap();
        assert!(last.overview.is_none());
        assert_eq!(last.tracks.len(), 1);
        assert_eq!(last.tracks[0].id, "track-100");
        assert!(host.music_page(101, 100).unwrap().tracks.is_empty());
        for limit in [0, 101] {
            assert!(matches!(
                host.music_page(0, limit),
                Err(FfiError::InvalidArgument { .. })
            ));
        }
        host.set_liked("track-000".into(), false, 120).unwrap();
        let refreshed = host.music_page(0, 1).unwrap();
        assert_eq!(refreshed.overview.unwrap().liked_tracks, 100);
        assert_eq!(refreshed.tracks[0].id, "track-001");
    }

    #[test]
    fn music_directories_details_membership_and_destinations_through_host() {
        let dir = TempDirGuard::new("ffi-music-l5");
        let data = dir.path().join("data");
        let cache = dir.path().join("cache");
        let host = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        let import_dir = PathBuf::from(host.audio_import_directory().unwrap());
        std::fs::create_dir_all(&import_dir).unwrap();

        let (tx, rx) = mpsc::channel();
        host.attach_snapshot_observer(Box::new(LibraryObserver(tx)));

        let stage_import = |byte: char, tags: FfiAudioTags| -> String {
            let digest = std::iter::repeat_n(byte, 64).collect::<String>();
            std::fs::write(import_dir.join(&digest), b"audio-fixture").unwrap();
            host.import_audio(digest, tags).unwrap()
        };

        let d2t1 = stage_import(
            'a',
            FfiAudioTags {
                title: "Encore".into(),
                artist: Some("Guest".into()),
                duration_ms: 45_000,
                album: Some("Live".into()),
                album_artist: Some("Ensemble".into()),
                disc_number: Some(2),
                track_number: Some(1),
                embedded_art: None,
            },
        );
        let d1t1 = stage_import(
            'b',
            FfiAudioTags {
                title: "Opening".into(),
                artist: Some("Ensemble".into()),
                duration_ms: 30_000,
                album: Some("Live".into()),
                album_artist: Some("Ensemble".into()),
                disc_number: Some(1),
                track_number: Some(1),
                embedded_art: None,
            },
        );
        let solo = stage_import(
            'c',
            FfiAudioTags {
                title: "Solo".into(),
                artist: Some("Guest".into()),
                duration_ms: 20_000,
                album: None,
                album_artist: None,
                disc_number: None,
                track_number: None,
                embedded_art: None,
            },
        );

        let overview = host.music_page(0, 10).unwrap().overview.unwrap();
        assert_eq!(overview.saved_tracks, 3);
        assert_eq!(overview.liked_tracks, 0);
        assert!(overview.has_albums);
        assert!(overview.has_artists);

        let albums = host.music_directory(false, false, 0, 10).unwrap();
        assert_eq!(albums.len(), 1);
        let album = &albums[0];
        assert_eq!(album.title, "Live");
        assert_eq!(album.artists, ["Ensemble"]);

        let artists = host.music_directory(true, false, 0, 10).unwrap();
        assert_eq!(
            artists.iter().map(|a| a.title.as_str()).collect::<Vec<_>>(),
            vec!["Ensemble", "Guest"]
        );
        let ensemble = &artists[0];
        let guest = &artists[1];

        // Remote album and colliding remote track stay isolated from local directory/detail/membership.
        let mut remote_track: MediaItem = sample_ffi_item("remote-track", "Remote").into();
        remote_track.artists = vec!["Ensemble".into(), "Guest".into()];
        remote_track.album_id = Some(album.id.clone());
        let remote_track = host
            .store
            .ingest_provider_item("remote", "trk-1", true, remote_track)
            .unwrap();
        let mut remote_album: MediaItem = sample_ffi_item("remote-album", "Remote Album").into();
        remote_album.kind = vehicoule_core::MediaKind::Album;
        let remote_album = host
            .store
            .ingest_provider_item("remote", "alb-1", false, remote_album)
            .unwrap();

        assert_eq!(
            host.music_destination(album.id.clone()).unwrap(),
            Some(album.clone())
        );
        assert_eq!(
            host.music_destination(ensemble.id.clone()).unwrap(),
            Some(ensemble.clone())
        );
        assert!(host.music_destination(d1t1.clone()).unwrap().is_none());
        assert!(
            host.music_destination(remote_album.id.0.clone())
                .unwrap()
                .is_none()
        );

        assert_eq!(
            host.music_detail(album.id.clone(), 0, 10)
                .unwrap()
                .iter()
                .map(|t| t.id.as_str())
                .collect::<Vec<_>>(),
            vec![d1t1.as_str(), d2t1.as_str()]
        );
        assert_eq!(
            host.music_detail(ensemble.id.clone(), 0, 10)
                .unwrap()
                .iter()
                .map(|t| t.id.as_str())
                .collect::<Vec<_>>(),
            vec![d1t1.as_str(), d2t1.as_str()]
        );
        assert_eq!(
            host.music_detail(guest.id.clone(), 0, 10)
                .unwrap()
                .iter()
                .map(|t| t.id.as_str())
                .collect::<Vec<_>>(),
            vec![d2t1.as_str(), solo.as_str()]
        );

        assert!(host.music_member(album.id.clone(), d2t1.clone()).unwrap());
        assert!(
            host.music_member(ensemble.id.clone(), d2t1.clone())
                .unwrap()
        );
        assert!(host.music_member(guest.id.clone(), d2t1.clone()).unwrap());
        assert!(
            !host
                .music_member(album.id.clone(), remote_track.id.0.clone())
                .unwrap()
        );
        assert!(
            !host
                .music_member(ensemble.id.clone(), remote_track.id.0.clone())
                .unwrap()
        );
        assert!(
            !host
                .music_member(remote_album.id.0.clone(), d1t1.clone())
                .unwrap()
        );

        // Bounded detail shuffle across validated local album and artist destinations.
        assert_eq!(
            host.shuffle_detail(album.id.clone(), Some(d1t1.clone()))
                .unwrap()
                .unwrap()
                .id,
            d2t1
        );
        assert_eq!(
            host.shuffle_detail(album.id.clone(), Some(d2t1.clone()))
                .unwrap()
                .unwrap()
                .id,
            d1t1
        );
        assert_eq!(
            host.shuffle_detail(ensemble.id.clone(), Some(d1t1.clone()))
                .unwrap()
                .unwrap()
                .id,
            d2t1
        );
        assert_eq!(
            host.shuffle_detail(guest.id.clone(), Some(d2t1.clone()))
                .unwrap()
                .unwrap()
                .id,
            solo
        );
        assert!(
            host.shuffle_detail(remote_album.id.0.clone(), None)
                .unwrap()
                .is_none()
        );
        assert!(host.shuffle_detail(d1t1.clone(), None).unwrap().is_none());
        assert!(
            host.shuffle_detail("missing".into(), None)
                .unwrap()
                .is_none()
        );

        for limit in [0, 101] {
            assert!(matches!(
                host.music_directory(false, false, 0, limit),
                Err(FfiError::InvalidArgument { .. })
            ));
            assert!(matches!(
                host.music_detail(album.id.clone(), 0, limit),
                Err(FfiError::InvalidArgument { .. })
            ));
        }

        // Liking a local album publishes a new Library revision while leaving track-only reads intact.
        let before = host.library_snapshot().version;
        host.set_liked(album.id.clone(), true, 77).unwrap();
        let after = host.library_snapshot().version;
        assert!(after > before);
        let deadline = std::time::Instant::now() + Duration::from_secs(3);
        while rx
            .recv_timeout(deadline.saturating_duration_since(std::time::Instant::now()))
            .unwrap()
            < after
        {}
        assert_eq!(
            host.music_directory(false, true, 0, 10)
                .unwrap()
                .iter()
                .map(|a| a.id.as_str())
                .collect::<Vec<_>>(),
            vec![album.id.as_str()]
        );
        assert!(host.music_directory(true, true, 0, 10).unwrap().is_empty());
        assert!(host.music_page(0, 10).unwrap().tracks.is_empty());
        assert_eq!(
            host.music_page(0, 10)
                .unwrap()
                .overview
                .unwrap()
                .liked_tracks,
            0
        );

        // State persists cleanly across host reopen.
        let reopened = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        assert!(
            reopened
                .music_destination(album.id.clone())
                .unwrap()
                .unwrap()
                .liked
        );
        assert!(
            reopened
                .music_member(ensemble.id.clone(), d2t1.clone())
                .unwrap()
        );
        assert_eq!(
            reopened
                .shuffle_detail(album.id.clone(), Some(d1t1.clone()))
                .unwrap()
                .unwrap()
                .id,
            d2t1
        );
        assert!(reopened.delete_media_item(d2t1).unwrap());
        assert!(
            reopened
                .shuffle_detail(album.id.clone(), Some(d1t1))
                .unwrap()
                .is_none()
        );
    }

    #[test]
    fn music_artist_buckets_and_album_discs_through_host() {
        let dir = TempDirGuard::new("ffi-music-buckets-discs");
        let data = dir.path().join("data");
        let cache = dir.path().join("cache");
        let host = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        let import_dir = PathBuf::from(host.audio_import_directory().unwrap());
        std::fs::create_dir_all(&import_dir).unwrap();

        let mut next_digest = 1u64;
        let mut stage_import = |tags: FfiAudioTags| -> String {
            let digest = format!("{next_digest:064x}");
            next_digest += 1;
            std::fs::write(import_dir.join(&digest), b"audio-fixture").unwrap();
            host.import_audio(digest, tags).unwrap()
        };

        // Empty host returns empty buckets and empty/None disc responses.
        assert!(host.music_artist_index(false).unwrap().is_empty());
        assert!(host.music_artist_index(true).unwrap().is_empty());
        assert!(
            host.music_artist_page("A".into(), false, 0, 10)
                .unwrap()
                .is_empty()
        );

        // Seed >100 disc 1 tracks on one album and >100 'A' artists so disc 2, unnumbered disc 0,
        // deep letter 'Z', accented letters, and '#' sit beyond page 1.
        for idx in 1..=101u32 {
            stage_import(FfiAudioTags {
                title: format!("Movement {idx:03}"),
                artist: Some(format!("Artist {idx:03}")),
                duration_ms: 30_000,
                album: Some("Complete Works".into()),
                album_artist: Some("Orchestra".into()),
                disc_number: Some(1),
                track_number: Some(idx),
                embedded_art: None,
            });
        }
        let d2t1 = stage_import(FfiAudioTags {
            title: "Disc Two Opener".into(),
            artist: Some("Édith Piaf".into()),
            duration_ms: 40_000,
            album: Some("Complete Works".into()),
            album_artist: Some("Orchestra".into()),
            disc_number: Some(2),
            track_number: Some(1),
            embedded_art: None,
        });
        let d2t2 = stage_import(FfiAudioTags {
            title: "Disc Two Closer".into(),
            artist: Some("Željko".into()),
            duration_ms: 42_000,
            album: Some("Complete Works".into()),
            album_artist: Some("Orchestra".into()),
            disc_number: Some(2),
            track_number: Some(2),
            embedded_art: None,
        });
        let un1 = stage_import(FfiAudioTags {
            title: "Bonus A".into(),
            artist: Some("21 Savage".into()),
            duration_ms: 25_000,
            album: Some("Complete Works".into()),
            album_artist: Some("Orchestra".into()),
            disc_number: None,
            track_number: Some(1),
            embedded_art: None,
        });
        let un2 = stage_import(FfiAudioTags {
            title: "Bonus B".into(),
            artist: Some("Œdipus".into()),
            duration_ms: 26_000,
            album: Some("Complete Works".into()),
            album_artist: Some("Orchestra".into()),
            disc_number: Some(0),
            track_number: Some(2),
            embedded_art: None,
        });

        let album = host.music_directory(false, false, 0, 10).unwrap().remove(0);

        // Remote artist/album/track must remain isolated across all 5 endpoints.
        let mut remote_artist: MediaItem = sample_ffi_item("rem-art-q", "Queen").into();
        remote_artist.kind = vehicoule_core::MediaKind::Artist;
        let remote_artist = host
            .store
            .ingest_provider_item("remote", "art-q", false, remote_artist)
            .unwrap();
        host.set_liked(remote_artist.id.0.clone(), true, 1).unwrap();
        let mut remote_album: MediaItem = sample_ffi_item("rem-alb", "Remote Box").into();
        remote_album.kind = vehicoule_core::MediaKind::Album;
        let remote_album = host
            .store
            .ingest_provider_item("remote", "alb-rem", false, remote_album)
            .unwrap();
        let mut remote_d3: MediaItem = sample_ffi_item("rem-trk-d3", "Remote Disc 3").into();
        remote_d3.album_id = Some(album.id.clone());
        remote_d3.disc_number = Some(3);
        remote_d3.track_number = Some(1);
        host.store
            .ingest_provider_item("remote", "trk-d3", true, remote_d3)
            .unwrap();

        // Artist index & bucket pages (all vs favorites).
        assert_eq!(
            host.music_artist_index(false).unwrap(),
            vec!["A", "E", "O", "Z", "#"]
        );
        assert!(host.music_artist_index(true).unwrap().is_empty());

        assert_eq!(
            host.music_artist_page("A".into(), false, 0, 100)
                .unwrap()
                .len(),
            100
        );
        assert_eq!(
            host.music_artist_page("A".into(), false, 100, 100)
                .unwrap()
                .len(),
            1
        );
        let edith = host
            .music_artist_page("E".into(), false, 0, 10)
            .unwrap()
            .remove(0);
        assert_eq!(edith.title, "Édith Piaf");
        let zeljko = host
            .music_artist_page("Z".into(), false, 0, 10)
            .unwrap()
            .remove(0);
        assert_eq!(zeljko.title, "Željko");
        let hash_artist = host
            .music_artist_page("#".into(), false, 0, 10)
            .unwrap()
            .remove(0);
        assert_eq!(hash_artist.title, "21 Savage");

        host.set_liked(zeljko.id.clone(), true, 50).unwrap();
        host.set_liked(hash_artist.id.clone(), true, 51).unwrap();
        assert_eq!(host.music_artist_index(true).unwrap(), vec!["Z", "#"]);
        assert_eq!(
            host.music_artist_page("Z".into(), true, 0, 10)
                .unwrap()
                .into_iter()
                .map(|a| a.id)
                .collect::<Vec<_>>(),
            vec![zeljko.id.clone()]
        );
        assert!(
            host.music_artist_page("E".into(), true, 0, 10)
                .unwrap()
                .is_empty()
        );

        // Multi-disc beyond page 1 + unnumbered 0 last + disc-scoped shuffle.
        assert_eq!(host.music_discs(album.id.clone()).unwrap(), vec![1, 2, 0]);
        assert_eq!(
            host.music_disc_page(album.id.clone(), 1, 0, 100)
                .unwrap()
                .len(),
            100
        );
        assert_eq!(
            host.music_disc_page(album.id.clone(), 1, 100, 100)
                .unwrap()
                .len(),
            1
        );
        assert_eq!(
            host.music_disc_page(album.id.clone(), 2, 0, 10)
                .unwrap()
                .into_iter()
                .map(|t| t.id)
                .collect::<Vec<_>>(),
            vec![d2t1.clone(), d2t2.clone()]
        );
        assert_eq!(
            host.music_disc_page(album.id.clone(), 0, 0, 10)
                .unwrap()
                .into_iter()
                .map(|t| t.id)
                .collect::<Vec<_>>(),
            vec![un1.clone(), un2.clone()]
        );
        assert_eq!(
            host.shuffle_disc(album.id.clone(), 2, Some(d2t1.clone()))
                .unwrap()
                .unwrap()
                .id,
            d2t2
        );
        assert_eq!(
            host.shuffle_disc(album.id.clone(), 0, Some(un1.clone()))
                .unwrap()
                .unwrap()
                .id,
            un2
        );
        assert!(
            host.shuffle_disc(album.id.clone(), 3, None)
                .unwrap()
                .is_none()
        );

        // Artist parent, remote album, track ID, and missing ID yield empty/None for disc APIs.
        for bad_parent in [
            edith.id.clone(),
            remote_album.id.0.clone(),
            d2t1.clone(),
            "missing".to_string(),
        ] {
            assert!(host.music_discs(bad_parent.clone()).unwrap().is_empty());
            assert!(
                host.music_disc_page(bad_parent.clone(), 1, 0, 10)
                    .unwrap()
                    .is_empty()
            );
            assert!(host.shuffle_disc(bad_parent, 1, None).unwrap().is_none());
        }

        // Invalid bucket and page limits map to FfiError::InvalidArgument.
        for bad_bucket in ["", "a", "AB", "É", "1"] {
            assert!(matches!(
                host.music_artist_page(bad_bucket.into(), false, 0, 10),
                Err(FfiError::InvalidArgument { .. })
            ));
        }
        for bad_limit in [0, 101] {
            assert!(matches!(
                host.music_artist_page("A".into(), false, 0, bad_limit),
                Err(FfiError::InvalidArgument { .. })
            ));
            assert!(matches!(
                host.music_disc_page(album.id.clone(), 1, 0, bad_limit),
                Err(FfiError::InvalidArgument { .. })
            ));
        }

        // Persisted title_bucket and disc state survive host reopen.
        let reopened = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        assert_eq!(reopened.music_artist_index(true).unwrap(), vec!["Z", "#"]);
        assert_eq!(
            reopened.music_discs(album.id.clone()).unwrap(),
            vec![1, 2, 0]
        );
        assert_eq!(
            reopened
                .shuffle_disc(album.id, 2, Some(d2t2))
                .unwrap()
                .unwrap()
                .id,
            d2t1
        );
    }

    #[test]
    fn liked_pages_break_timestamp_ties_and_refill_the_preview() {
        let host = VehicouleHost::new().unwrap();
        for index in (0..101).rev() {
            let id = format!("track-{index:03}");
            host.upsert_media_item(sample_ffi_item(&id, &id)).unwrap();
            host.store.set_liked(&MediaId(id), true, 42).unwrap();
        }
        let music = FfiUniverse::Music;
        let preview = host.refresh_library(music).unwrap().liked_items;
        assert_eq!(preview.len(), 100);
        assert_eq!(preview, host.list_liked_page(music, 0, 100).unwrap());
        let last = host.list_liked_page(music, 100, 100).unwrap();
        assert_eq!(last.len(), 1);
        assert_eq!(last[0].id, "track-100");
        assert!(host.list_liked_page(music, 101, 100).unwrap().is_empty());
        for limit in [0, 101] {
            assert!(matches!(
                host.list_liked_page(music, 0, limit),
                Err(FfiError::InvalidArgument { .. })
            ));
        }
        host.set_liked("track-000".into(), false, 50).unwrap();
        let preview = host.library_snapshot().liked_items;
        assert_eq!(preview.len(), 100);
        assert_eq!(preview.first().unwrap().id, "track-001");
        assert_eq!(preview.last().unwrap().id, "track-100");
        assert!(host.list_liked_page(music, 100, 100).unwrap().is_empty());
    }

    #[test]
    fn likes_refresh_the_active_library_and_survive_reopening() {
        let root = TempDirGuard::new("vehicoule-ffi-likes");
        let open = || {
            VehicouleHost::open(
                root.path().join("data").to_str().unwrap().into(),
                root.path().join("cache").to_str().unwrap().into(),
            )
            .unwrap()
        };
        let host = open();
        let item = sample_ffi_item("track", "Saved");
        host.upsert_media_item(item.clone()).unwrap();
        host.store
            .record_play_history(&MediaId(item.id.clone()), 1, 200, false)
            .unwrap();
        let before = host.refresh_library(FfiUniverse::Music).unwrap();
        let (tx, rx) = mpsc::channel();
        host.attach_snapshot_observer(Box::new(LibraryObserver(tx)));
        host.set_liked(item.id.clone(), true, 10).unwrap();
        let liked = host.library_snapshot();
        assert!(liked.version > before.version);
        assert_eq!(
            rx.recv_timeout(Duration::from_secs(3)).unwrap(),
            liked.version
        );
        assert!(liked.recent_history[0].item.liked);
        assert_eq!(liked.liked_items[0].id, item.id);
        assert!(matches!(
            host.set_liked("missing".into(), true, 12),
            Err(FfiError::NotFound { .. })
        ));
        assert_eq!(host.library_snapshot().version, liked.version);
        drop(host);
        let host = open();
        assert_eq!(
            host.refresh_library(FfiUniverse::Music)
                .unwrap()
                .liked_items
                .len(),
            1
        );
        host.set_liked(item.id.clone(), false, 20).unwrap();
        assert!(host.library_snapshot().liked_items.is_empty());
        host.refresh_library(FfiUniverse::Books).unwrap();
        host.set_liked(item.id, true, 30).unwrap();
        let books = host.library_snapshot();
        assert_eq!(books.universe, FfiUniverse::Books);
        assert!(books.liked_items.is_empty());
    }

    #[test]
    fn host_verifies_activates_and_deactivates_real_signed_plugins() {
        let host = VehicouleHost::new().expect("host init");
        assert_eq!(host.plugin_count(), 0);
        assert_eq!(host.version(), env!("CARGO_PKG_VERSION"));

        let catalog = catalog_dir();
        let keys = std::fs::read_to_string(catalog.join("keys.json")).unwrap();
        let index = std::fs::read_to_string(catalog.join("index.json")).unwrap();
        let lrclib_wasm =
            std::fs::read(catalog_plugin_wasm_path(&catalog, "org.vehicoule.lrclib")).unwrap();
        // 2026-12-01T12:00:00Z (within catalog validity 2026-11-26..2026-12-26).
        let now = catalog_valid_now(&catalog);

        let summary = host
            .activate_signed_plugin(
                &[keys.as_bytes()],
                index.as_bytes(),
                now,
                "org.vehicoule.lrclib",
                &lrclib_wasm,
            )
            .expect("lrclib activation");
        assert_eq!(summary.id, "org.vehicoule.lrclib");
        assert_eq!(summary.version, "0.3.0");
        assert_eq!(host.plugin_count(), 1);

        // Tampered bytes must be rejected by vehicoule-trust digest check.
        let mut tampered = lrclib_wasm;
        tampered[0] ^= 0xff;
        let err = host
            .activate_signed_plugin(
                &[keys.as_bytes()],
                index.as_bytes(),
                now,
                "org.vehicoule.lrclib",
                &tampered,
            )
            .unwrap_err();
        assert!(matches!(err, FfiError::BadSignature { .. }));

        // Disallowed host must fail closed via PolicyDenied.
        let denied = host
            .open_plugin_stream(
                "org.vehicoule.lrclib".into(),
                "https://evil.example/track.mp3".into(),
                0,
                None,
                5_000,
            )
            .err()
            .expect("disallowed host rejected");
        assert!(matches!(denied, FfiError::PolicyDenied { .. }));

        host.deactivate_plugin("org.vehicoule.lrclib".into());
        assert_eq!(host.plugin_count(), 0);
    }

    #[test]
    fn open_persists_library_backup_and_scoped_snapshots() {
        let root = TempDirGuard::new("vehicoule-ffi-open");
        let data_dir = root.path().join("data");
        let cache_dir = root.path().join("cache");

        {
            let host = VehicouleHost::open(
                data_dir.to_string_lossy().to_string(),
                cache_dir.to_string_lossy().to_string(),
            )
            .expect("open persistent host");

            let item = sample_ffi_item("track-omt", "One More Time");
            host.upsert_media_item(item).unwrap();
            host.set_liked("track-omt".into(), true, 2_000).unwrap();

            let hits = host
                .search_local("One More".into(), Some(FfiUniverse::Music), None, 10)
                .unwrap();
            assert_eq!(hits.len(), 1);
            assert_eq!(hits[0].id, "track-omt");

            let preview = host.library_snapshot();
            assert_eq!(preview.version, 2);
            assert_eq!(preview.liked_items.len(), 1);
            let lib_snap = host.refresh_library(FfiUniverse::Music).unwrap();
            assert_eq!(lib_snap.liked_items, preview.liked_items);
            assert_eq!(lib_snap.version, preview.version + 1);

            let home_snap = host.refresh_home(FfiUniverse::Music, None).unwrap();
            assert!(home_snap.random_pick.is_some());
            assert_eq!(home_snap.version, 1);

            let backup = host.export_backup_json(3_000).unwrap();
            let stats = host.import_backup_json(backup).unwrap();
            assert_eq!(stats.media_items, 1);
        }

        // Reopen and confirm SQLite data persisted across host restart.
        let reopened = VehicouleHost::open(
            data_dir.to_string_lossy().to_string(),
            cache_dir.to_string_lossy().to_string(),
        )
        .expect("reopen persistent host");
        let loaded = reopened
            .get_media_item("track-omt".into())
            .unwrap()
            .expect("item persisted");
        assert!(loaded.liked);
    }

    #[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
    mod desktop;

    #[test]
    fn repeat_cycles_from_actor_state_and_returns_the_published_mode() {
        let host = VehicouleHost::new().unwrap();
        host.playback_set_repeat_mode(FfiRepeatMode::All).unwrap();
        for expected in [FfiRepeatMode::One, FfiRepeatMode::Off, FfiRepeatMode::All] {
            assert_eq!(host.playback_cycle_repeat().unwrap(), expected);
            assert_eq!(host.player_snapshot().repeat_mode, expected);
        }
    }

    #[test]
    fn suspending_the_platform_player_preserves_the_resume_position() {
        #[derive(Debug, PartialEq)]
        enum Output {
            Load(u64, u64),
            Seek(u64, u64, u64),
            Volume(f32),
        }
        fn receive_load(rx: &mpsc::Receiver<Output>) -> (u64, u64) {
            let Output::Load(id, start) = rx.recv_timeout(Duration::from_secs(3)).unwrap() else {
                panic!("expected load");
            };
            (id, start)
        }
        struct LoadBridge(mpsc::Sender<Output>);
        impl PlatformPlayerBridge for LoadBridge {
            fn on_load(&self, id: u64, _: FfiPlaybackSource, _: bool, position_ms: u64) {
                self.0.send(Output::Load(id, position_ms)).unwrap();
            }
            fn on_play(&self) {}
            fn on_pause(&self) {}
            fn on_stop(&self) {}
            fn on_seek(&self, load_id: u64, seek_id: u64, target: u64) {
                self.0.send(Output::Seek(load_id, seek_id, target)).unwrap();
            }
            fn on_set_volume(&self, volume: f32) {
                self.0.send(Output::Volume(volume)).unwrap();
            }
        }

        let root = TempDirGuard::new("vehicoule-ffi-detach-resume");
        let data = root.path().join("data");
        let cache = root.path().join("cache");
        let host = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        let digest = "a".repeat(64);
        assert!(host.recent_audio_imports().unwrap().is_empty());
        let tags = FfiAudioTags {
            title: "Platform track".into(),
            artist: Some("Guest".into()),
            duration_ms: 60_000,
            album: Some("Live".into()),
            album_artist: Some("Ensemble".into()),
            disc_number: Some(2),
            track_number: Some(3),
            embedded_art: None,
        };
        for invalid in ["../track".to_owned(), digest.clone()] {
            assert!(host.import_audio(invalid, tags.clone()).is_err());
        }
        let directory = PathBuf::from(host.audio_import_directory().unwrap());
        std::fs::create_dir_all(&directory).unwrap();
        let local = directory.join(&digest);
        std::fs::write(&local, b"platform playback fixture").unwrap();
        let import = || host.import_audio(digest.clone(), tags.clone()).unwrap();
        let id = import();
        host.set_liked(id.clone(), true, 42).unwrap();
        assert_eq!(import(), id);
        let track = host.get_media_item(id).unwrap().unwrap();
        assert!(track.liked);

        let (load_tx, load_rx) = mpsc::channel();
        host.attach_player_bridge(Box::new(LoadBridge(load_tx)));
        assert!(
            host.playback_set_queue_for_selection(vec![track.id.clone()], 0, None, None)
                .unwrap()
        );
        let (load_id, start) = receive_load(&load_rx);
        assert_eq!(start, 0);
        // A second initial selection must not replace the first after it has loaded.
        assert!(
            !host
                .playback_set_queue_for_selection(vec![track.id.clone()], 0, None, None)
                .unwrap()
        );
        host.playback_set_volume(0.25).unwrap();
        assert_eq!(
            load_rx.recv_timeout(Duration::from_secs(3)).unwrap(),
            Output::Volume(0.25)
        );
        host.report_playback_loaded(load_id);
        let mut player = host.snapshots.subscribe_player();
        host.report_playback_state(load_id, FfiPlaybackState::Paused);
        let timeout = Duration::from_secs(3);
        host.tokio.block_on(async {
            tokio::time::timeout(
                timeout,
                player.wait_for(|snap| snap.state == vehicoule_core::PlaybackState::Paused),
            )
            .await
            .unwrap()
            .unwrap();
        });

        struct PositionObserver(mpsc::Sender<()>, std::sync::Weak<VehicouleHost>);
        impl SnapshotObserver for PositionObserver {
            fn on_snapshot_changed(&self, kind: FfiSnapshotKind, _: u64) {
                if kind == FfiSnapshotKind::PausedPlayhead
                    && let Some(host) = self.1.upgrade()
                    && host.playhead_snapshot().position_ms == 4_300
                {
                    let _ = self.0.send(());
                }
            }
        }
        let (tx, rx) = mpsc::channel();
        host.attach_snapshot_observer(Box::new(PositionObserver(tx, Arc::downgrade(&host))));
        let version = host.player_snapshot().version;
        host.playback_seek_for_load(load_id + 1, 900).unwrap();
        host.playback_seek_for_load(load_id, 4_500).unwrap();
        let Output::Seek(seek_load_id, seek_id, target) = load_rx.recv_timeout(timeout).unwrap()
        else {
            panic!("expected seek");
        };
        assert_eq!((seek_load_id, target), (load_id, 4_500));
        assert!(seek_id > 0);
        assert_eq!(host.playhead_snapshot().position_ms, 0);
        let sample = FfiPlayheadSnapshot {
            load_id,
            position_ms: 4_300,
            buffered_ms: 8_000,
            duration_ms: track.duration_ms,
            is_playing: false,
            updated_at_ms: 1,
        };
        host.report_playhead(
            FfiPlayheadSnapshot {
                load_id: load_id + 1,
                ..sample
            },
            seek_id,
        );
        assert_eq!(host.playhead_snapshot().position_ms, 0);
        host.report_playhead(sample, seek_id);
        rx.recv_timeout(timeout).unwrap();
        assert_eq!(host.player_snapshot().version, version);
        host.detach_snapshot_observer();

        host.report_playhead(
            FfiPlayheadSnapshot {
                is_playing: true,
                updated_at_ms: 2,
                ..sample
            },
            seek_id,
        );
        host.report_playback_state(load_id, FfiPlaybackState::Playing);
        host.tokio.block_on(async {
            let mut player = host.snapshots.subscribe_player();
            tokio::time::timeout(
                Duration::from_secs(3),
                player
                    .wait_for(|snapshot| snapshot.state == vehicoule_core::PlaybackState::Playing),
            )
            .await
            .unwrap()
            .unwrap();
        });
        let deletion = host.delete_media_item(track.id.clone());
        host.detach_player_bridge();
        host.playback_suspend().unwrap();
        assert!(matches!(deletion, Err(FfiError::InvalidArgument { .. })));
        assert_eq!(host.player_snapshot().state, FfiPlaybackState::Paused);
        assert_eq!(host.playhead_snapshot().position_ms, 4_300);
        assert_eq!(host.playhead_snapshot().load_id, 0);

        // A second host must see the latest checkpoint without needing shutdown of the first.
        let reopened = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        assert_eq!(
            reopened.recent_audio_imports().unwrap(),
            vec![track.id.clone()]
        );
        let restored = &reopened.music_page(0, 4).unwrap().tracks[0];
        assert_eq!(restored.id, track.id);
        assert_eq!(restored.album, tags.album);
        assert_eq!(restored.disc_number, Some(2));
        assert_eq!(restored.track_number, Some(3));
        let album = reopened
            .get_media_item(restored.album_id.clone().unwrap())
            .unwrap()
            .unwrap();
        assert_eq!(album.artists, ["Ensemble"]);
        assert_eq!(reopened.player_snapshot().state, FfiPlaybackState::Paused);
        assert_eq!(
            reopened.player_snapshot().current_item.unwrap().id,
            track.id
        );
        assert_eq!(reopened.playhead_snapshot().position_ms, 4_300);
        assert!(matches!(
            reopened.delete_media_item(track.id.clone()),
            Err(FfiError::InvalidArgument { .. })
        ));
        let mut player = reopened.snapshots.subscribe_player();
        std::fs::remove_file(&local).unwrap();
        // The restored selection has no live load. Reject the old load and
        // a different media ID before accepting resume from its displayed state.
        assert!(
            !reopened
                .playback_toggle_play_pause_for_selection(track.id.clone(), Some(load_id), false)
                .unwrap()
        );
        assert!(
            !reopened
                .playback_toggle_play_pause_for_selection("other".into(), None, false)
                .unwrap()
        );
        assert!(
            reopened
                .playback_toggle_play_pause_for_selection(track.id.clone(), None, false)
                .unwrap()
        );
        reopened.tokio.block_on(async {
            tokio::time::timeout(
                Duration::from_secs(3),
                player.wait_for(|snapshot| snapshot.state == vehicoule_core::PlaybackState::Error),
            )
            .await
            .unwrap()
            .unwrap();
        });
        assert_eq!(
            reopened.player_snapshot().current_item.unwrap().id,
            track.id
        );
        assert_eq!(reopened.playhead_snapshot().position_ms, 4_300);
        reopened.playback_suspend().unwrap();
        assert_eq!(reopened.player_snapshot().state, FfiPlaybackState::Error);
        assert!(reopened.player_snapshot().last_error.is_some());

        // Retry at zero while the source is missing, then restore it and resume from zero.
        let version = reopened.player_snapshot().version;
        reopened.playback_seek(0).unwrap();
        reopened.playback_play().unwrap();
        reopened.tokio.block_on(async {
            tokio::time::timeout(
                Duration::from_secs(3),
                player.wait_for(|snapshot| {
                    snapshot.version > version + 1
                        && snapshot.state == vehicoule_core::PlaybackState::Error
                }),
            )
            .await
            .unwrap()
            .unwrap();
        });
        assert_eq!(reopened.playhead_snapshot().position_ms, 0);
        std::fs::write(&local, b"platform playback fixture").unwrap();
        let (load_tx, load_rx) = mpsc::channel();
        reopened.attach_player_bridge(Box::new(LoadBridge(load_tx)));
        reopened.playback_toggle_play_pause().unwrap();
        let (_, recovered_start) = receive_load(&load_rx);
        assert_eq!(recovered_start, 0);
        drop(reopened);

        // A queued Play can finish resolving after detach and before the service suspends.
        let version = host.player_snapshot().version;
        let mut player = host.snapshots.subscribe_player();
        host.playback_play().unwrap();
        host.tokio.block_on(async {
            tokio::time::timeout(
                Duration::from_secs(3),
                player.wait_for(|snapshot| {
                    snapshot.version > version + 1
                        && snapshot.state == vehicoule_core::PlaybackState::Paused
                }),
            )
            .await
            .expect("detached platform load must return to Paused")
            .unwrap();
        });
        host.playback_suspend().unwrap();
        assert!(host.player_snapshot().last_error.is_none());
        assert_eq!(host.playhead_snapshot().position_ms, 4_300);

        // A new service inherits the previous level before its first load.
        let (load_tx, load_rx) = mpsc::channel();
        host.attach_player_bridge(Box::new(LoadBridge(load_tx)));
        host.playback_play().unwrap();
        assert_eq!(
            load_rx.recv_timeout(Duration::from_secs(3)).unwrap(),
            Output::Volume(0.25)
        );
        assert_eq!(receive_load(&load_rx).1, 4_300);
        host.detach_player_bridge();
        host.playback_suspend().unwrap();

        // A volume command while detached must also precede the next service's first load.
        host.playback_set_volume(0.0).unwrap();
        host.playback_suspend().unwrap();
        assert_eq!(host.player_snapshot().volume, 0.0);
        let (load_tx, load_rx) = mpsc::channel();
        host.attach_player_bridge(Box::new(LoadBridge(load_tx)));
        host.playback_play().unwrap();
        assert_eq!(
            load_rx.recv_timeout(Duration::from_secs(3)).unwrap(),
            Output::Volume(0.0)
        );
        let (resumed_id, resumed_start) = receive_load(&load_rx);
        assert_ne!(resumed_id, load_id);
        assert_eq!(resumed_start, 4_300);

        host.playback_stop().unwrap();
        host.detach_player_bridge();
        host.playback_suspend().unwrap();
        assert_eq!(host.player_snapshot().state, FfiPlaybackState::Idle);
        assert_eq!(host.playhead_snapshot().position_ms, 0);
    }

    #[test]
    fn playback_seek_for_selection_enforces_selection_confirmation_and_wakes_suspended_playhead() {
        #[derive(Debug, PartialEq)]
        enum Output {
            Load(u64, u64),
            Seek(u64, u64, u64),
        }
        fn receive_load(rx: &mpsc::Receiver<Output>) -> (u64, u64) {
            let Output::Load(id, start) = rx.recv_timeout(Duration::from_secs(3)).unwrap() else {
                panic!("expected load");
            };
            (id, start)
        }
        struct Bridge(mpsc::Sender<Output>);
        impl PlatformPlayerBridge for Bridge {
            fn on_load(&self, id: u64, _: FfiPlaybackSource, _: bool, position_ms: u64) {
                self.0.send(Output::Load(id, position_ms)).unwrap();
            }
            fn on_play(&self) {}
            fn on_pause(&self) {}
            fn on_stop(&self) {}
            fn on_seek(&self, load_id: u64, seek_id: u64, target: u64) {
                self.0.send(Output::Seek(load_id, seek_id, target)).unwrap();
            }
            fn on_set_volume(&self, _: f32) {}
        }
        struct PausedPlayheadObserver(mpsc::Sender<u64>, std::sync::Weak<VehicouleHost>);
        impl SnapshotObserver for PausedPlayheadObserver {
            fn on_snapshot_changed(&self, kind: FfiSnapshotKind, _: u64) {
                if kind == FfiSnapshotKind::PausedPlayhead
                    && let Some(host) = self.1.upgrade()
                {
                    let _ = self.0.send(host.playhead_snapshot().position_ms);
                }
            }
        }

        let timeout = Duration::from_secs(3);
        let root = TempDirGuard::new("vehicoule-ffi-seek-for-selection");
        let data = root.path().join("data");
        let cache = root.path().join("cache");
        let host = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        let local = data.join("downloads").join("track.opus");
        std::fs::write(&local, b"platform playback fixture").unwrap();
        let local = std::fs::canonicalize(local).unwrap();
        let track = sample_ffi_item("seek-track", "Seek track");
        host.store
            .ingest_local_file_item(local.to_str().unwrap(), track.clone().into())
            .unwrap();

        let (cmd_tx, cmd_rx) = mpsc::channel();
        host.attach_player_bridge(Box::new(Bridge(cmd_tx)));
        assert!(
            host.playback_set_queue_for_selection(vec![track.id.clone()], 0, None, None)
                .unwrap()
        );
        let (load_id, start) = receive_load(&cmd_rx);
        assert_eq!(start, 0);

        assert!(!host.player_snapshot().seekable);
        // Unconfirmed load must reject selection-guarded seeks.
        assert!(
            !host
                .playback_seek_for_selection(track.id.clone(), Some(load_id), 2_000)
                .unwrap()
        );
        assert!(
            !host
                .playback_seek_for_selection(track.id.clone(), None, 2_000)
                .unwrap()
        );

        // Confirm the load and verify mismatches/None reject while matching load accepts.
        host.report_playback_loaded(load_id);
        let mut player = host.snapshots.subscribe_player();
        host.report_playback_state(load_id, FfiPlaybackState::Paused);
        host.tokio.block_on(async {
            tokio::time::timeout(
                timeout,
                player.wait_for(|snap| snap.state == vehicoule_core::PlaybackState::Paused),
            )
            .await
            .unwrap()
            .unwrap();
        });
        assert!(host.player_snapshot().seekable);
        assert!(
            !host
                .playback_seek_for_selection(track.id.clone(), None, 4_500)
                .unwrap()
        );
        assert!(
            !host
                .playback_seek_for_selection(track.id.clone(), Some(load_id + 1), 4_500)
                .unwrap()
        );
        assert!(
            !host
                .playback_seek_for_selection("other".into(), Some(load_id), 4_500)
                .unwrap()
        );
        assert!(
            host.playback_seek_for_selection(track.id.clone(), Some(load_id), 4_500)
                .unwrap()
        );
        let Output::Seek(seek_load_id, seek_id, target) = cmd_rx.recv_timeout(timeout).unwrap()
        else {
            panic!("expected seek");
        };
        assert_eq!((seek_load_id, target), (load_id, 4_500));
        assert!(seek_id > 0);
        // Accepted means dispatched, not yet rendered by the platform player.
        assert_eq!(host.playhead_snapshot().position_ms, 0);

        // Suspend to Paused with no load; only expected_load_id=None is accepted and wakes observer.
        host.detach_player_bridge();
        host.playback_suspend().unwrap();
        let (paused_tx, paused_rx) = mpsc::channel();
        host.attach_snapshot_observer(Box::new(PausedPlayheadObserver(
            paused_tx,
            Arc::downgrade(&host),
        )));
        assert!(
            !host
                .playback_seek_for_selection(track.id.clone(), Some(load_id), 9_000)
                .unwrap()
        );
        assert!(
            !host
                .playback_seek_for_selection("other".into(), None, 9_000)
                .unwrap()
        );
        assert!(
            host.playback_seek_for_selection(track.id.clone(), None, 9_000)
                .unwrap()
        );
        assert_eq!(paused_rx.recv_timeout(timeout).unwrap(), 9_000);
        assert_eq!(host.playhead_snapshot().position_ms, 9_000);
        assert_eq!(host.playhead_snapshot().load_id, 0);
        host.detach_snapshot_observer();
        host.playback_suspend().unwrap();

        // A reopened host restores the suspended seek position and supports Error-state seeks.
        let reopened = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        assert_eq!(reopened.player_snapshot().state, FfiPlaybackState::Paused);
        assert_eq!(reopened.player_snapshot().load_id, None);
        assert!(reopened.player_snapshot().seekable);
        assert_eq!(reopened.playhead_snapshot().position_ms, 9_000);

        let mut reopened_player = reopened.snapshots.subscribe_player();
        std::fs::remove_file(&local).unwrap();
        assert!(
            reopened
                .playback_toggle_play_pause_for_selection(track.id.clone(), None, false)
                .unwrap()
        );
        reopened.tokio.block_on(async {
            tokio::time::timeout(
                timeout,
                reopened_player.wait_for(|snap| snap.state == vehicoule_core::PlaybackState::Error),
            )
            .await
            .unwrap()
            .unwrap();
        });

        assert!(reopened.player_snapshot().seekable);
        let (err_paused_tx, err_paused_rx) = mpsc::channel();
        reopened.attach_snapshot_observer(Box::new(PausedPlayheadObserver(
            err_paused_tx,
            Arc::downgrade(&reopened),
        )));
        assert!(
            !reopened
                .playback_seek_for_selection(track.id.clone(), Some(load_id), 3_000)
                .unwrap()
        );
        assert!(
            reopened
                .playback_seek_for_selection(track.id.clone(), None, 3_000)
                .unwrap()
        );
        assert_eq!(err_paused_rx.recv_timeout(timeout).unwrap(), 3_000);
        assert_eq!(reopened.playhead_snapshot().position_ms, 3_000);
        reopened.detach_snapshot_observer();

        std::fs::write(&local, b"platform playback fixture").unwrap();
        let (resume_tx, resume_rx) = mpsc::channel();
        reopened.attach_player_bridge(Box::new(Bridge(resume_tx)));
        assert!(
            reopened
                .playback_toggle_play_pause_for_selection(track.id.clone(), None, false)
                .unwrap()
        );
        let (_, resumed_start) = receive_load(&resume_rx);
        assert_eq!(resumed_start, 3_000);
    }

    #[derive(Debug)]
    pub(super) struct DeletionRace {
        checked: mpsc::Sender<()>,
        pub(super) blocked: mpsc::Sender<()>,
        waiting: Mutex<mpsc::Receiver<()>>,
    }

    impl DeletionRace {
        pub(super) fn wait_for_enqueue(&self) {
            self.checked.send(()).unwrap();
            self.waiting
                .lock()
                .unwrap()
                .recv_timeout(Duration::from_secs(3))
                .unwrap();
        }
    }

    #[test]
    fn enqueue_during_deletion_rechecks_the_library_after_commit() {
        let host = VehicouleHost::new().unwrap();
        let track = sample_ffi_item("race", "Race");
        let id = MediaId(track.id.clone());
        host.upsert_media_item(track.clone()).unwrap();

        // Pause after the actor's decision, before the row is removed.
        let (checked, start) = mpsc::channel();
        let (blocked, waiting) = mpsc::channel();
        host.deletion_race
            .set(DeletionRace {
                checked,
                blocked,
                waiting: Mutex::new(waiting),
            })
            .unwrap();
        let (sent, received) = mpsc::channel();
        let other = host.clone();
        let enqueue = std::thread::spawn(move || {
            start.recv_timeout(Duration::from_secs(3)).unwrap();
            let _ = sent.send(other.playback_enqueue_next(track.id));
        });
        assert!(host.delete_media_item(id.0.clone()).unwrap());
        assert!(matches!(
            received.recv_timeout(Duration::from_secs(3)).unwrap(),
            Err(FfiError::NotFound { .. })
        ));
        enqueue.join().unwrap();
        host.playback_suspend().unwrap();
        assert!(host.queue_snapshot().entries.is_empty());
        assert!(host.get_media_item(id.0).unwrap().is_none());
    }

    #[test]
    fn queue_reads_current_library_metadata_and_preserves_requested_order() {
        let host = VehicouleHost::new().unwrap();
        let stale = sample_ffi_item("track-a", "Old title");
        let other = sample_ffi_item("track-b", "Second");
        host.upsert_media_item(stale.clone()).unwrap();
        host.upsert_media_item(other.clone()).unwrap();
        let mut current = stale.clone();
        current.title = "Updated".into();
        current.duration_ms = Some(42_000);
        host.upsert_media_item(current).unwrap();
        host.set_liked(stale.id.clone(), true, 30).unwrap();
        host.playback_set_queue(
            vec![other.id.clone(), stale.id.clone(), other.id.clone()],
            1,
        )
        .unwrap();
        host.playback_enqueue_next(stale.id.clone()).unwrap();
        host.playback_enqueue_end(stale.id).unwrap();
        host.playback_suspend().unwrap();

        let player = host.player_snapshot().current_item.unwrap();
        assert_eq!(player.title, "Updated");
        assert!(player.liked);
        assert_eq!(player.duration_ms, Some(42_000));
        let queue = host.queue_snapshot();
        assert_eq!(queue.current_index, Some(1));
        assert_eq!(
            queue
                .entries
                .iter()
                .map(|row| row.title.as_str())
                .collect::<Vec<_>>(),
            ["Second", "Updated", "Updated", "Second", "Updated"]
        );
        assert_ne!(queue.entries[1].entry_id, queue.entries[2].entry_id);
    }

    #[test]
    fn deletion_requires_removing_every_entry_and_rejects_stale_queue_inputs() {
        let host = VehicouleHost::new().unwrap();
        let track = sample_ffi_item("duplicate", "Duplicate");
        let other = sample_ffi_item("other", "Other");
        host.upsert_media_item(track.clone()).unwrap();
        host.upsert_media_item(other.clone()).unwrap();
        host.playback_set_queue(vec![other.id.clone()], 0).unwrap();
        host.playback_enqueue_end(track.id.clone()).unwrap();
        host.playback_enqueue_end(track.id.clone()).unwrap();

        for _ in 0..2 {
            assert!(matches!(
                host.delete_media_item(track.id.clone()),
                Err(FfiError::InvalidArgument { .. })
            ));
            host.playback_remove_at(1).unwrap();
        }
        assert!(host.delete_media_item(track.id.clone()).unwrap());
        assert!(!host.delete_media_item(track.id.clone()).unwrap());
        let before = host.queue_snapshot();
        assert_eq!(before.current_entry_id, Some(before.entries[0].entry_id));
        for result in [
            host.playback_enqueue_next(track.id.clone()),
            host.playback_enqueue_end(track.id.clone()),
            host.playback_set_queue(vec![other.id.clone(), track.id], 0),
        ] {
            assert!(matches!(result, Err(FfiError::NotFound { .. })));
        }
        host.playback_suspend().unwrap();
        let queue = host.queue_snapshot();
        assert_eq!(queue.entries.len(), 1);
        assert_eq!(queue.entries[0].media_id, other.id);
        assert_eq!(queue.entries, before.entries);
        assert_eq!(queue.current_entry_id, before.current_entry_id);
        assert_eq!(queue.current_index, before.current_index);
    }

    #[test]
    fn open_persists_trust_state_and_rejects_unknown_stream_token() {
        let root = TempDirGuard::new("vehicoule-ffi-trust");
        let data_dir = root.path().join("data");
        let cache_dir = root.path().join("cache");

        let catalog = catalog_dir();
        let keys = std::fs::read_to_string(catalog.join("keys.json")).unwrap();
        let index = std::fs::read_to_string(catalog.join("index.json")).unwrap();
        let lrclib_wasm =
            std::fs::read(catalog_plugin_wasm_path(&catalog, "org.vehicoule.lrclib")).unwrap();
        let now = catalog_valid_now(&catalog);

        {
            let host = VehicouleHost::open(
                data_dir.to_string_lossy().to_string(),
                cache_dir.to_string_lossy().to_string(),
            )
            .expect("open persistent host");
            host.activate_signed_plugin(
                &[keys.as_bytes()],
                index.as_bytes(),
                now,
                "org.vehicoule.lrclib",
                &lrclib_wasm,
            )
            .expect("activate plugin");

            let missing = host
                .open_playback_stream("nonexistent-token".into(), 0, None, 1_000)
                .err()
                .expect("unknown stream token rejected");
            assert!(matches!(missing, FfiError::NotFound { .. }));
        }

        // Verify TrustState file was persisted atomically (zero leftover `.tmp`) and reloads cleanly.
        let trust_files: Vec<String> = std::fs::read_dir(data_dir.join("trust"))
            .unwrap()
            .filter_map(Result::ok)
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        assert!(
            !trust_files.iter().any(|n| n.ends_with(".tmp")),
            "no temporary trust files may remain: {trust_files:?}"
        );
        assert_eq!(
            trust_files
                .iter()
                .filter(|n| n.ends_with(".trust.json"))
                .count(),
            1,
            "expected exactly one persisted trust state file: {trust_files:?}"
        );

        let reopened = VehicouleHost::open(
            data_dir.to_string_lossy().to_string(),
            cache_dir.to_string_lossy().to_string(),
        )
        .expect("reopen persistent host");
        reopened
            .activate_signed_plugin(
                &[keys.as_bytes()],
                index.as_bytes(),
                now,
                "org.vehicoule.lrclib",
                &lrclib_wasm,
            )
            .expect("re-activate with persisted TrustState");
    }

    struct RecordingBridge {
        events_tx: Mutex<mpsc::Sender<&'static str>>,
        host_for_reentrancy: Arc<VehicouleHost>,
    }

    impl PlatformPlayerBridge for RecordingBridge {
        fn on_load(
            &self,
            _load_id: u64,
            _source: FfiPlaybackSource,
            _start_paused: bool,
            _start_position_ms: u64,
        ) {
            let _ = self.events_tx.lock().unwrap().send("load");
        }
        fn on_play(&self) {
            // Re-entering a blocking VehicouleHost method from a bridge callback must not
            // panic Tokio because callbacks run on a dedicated dispatcher thread.
            let _ = self.host_for_reentrancy.refresh_library(FfiUniverse::Music);
            let _ = self.events_tx.lock().unwrap().send("play");
        }
        fn on_pause(&self) {
            let _ = self.events_tx.lock().unwrap().send("pause");
        }
        fn on_stop(&self) {}
        fn on_seek(&self, _load_id: u64, _seek_id: u64, _position_ms: u64) {}
        fn on_set_volume(&self, _volume: f32) {
            let _ = self.events_tx.lock().unwrap().send("volume");
        }
    }

    #[test]
    fn player_bridge_dispatches_off_tokio_in_order_and_playhead_is_decoupled() {
        use vehicoule_core::{PlaybackBackend, PlaybackSource};

        let host = VehicouleHost::new().expect("host init");
        let backend = host.platform_player.as_ref().unwrap();
        let (tx, rx) = mpsc::channel();

        host.attach_player_bridge(Box::new(RecordingBridge {
            events_tx: Mutex::new(tx),
            host_for_reentrancy: Arc::clone(&host),
        }));

        host.playback_set_volume(0.6).unwrap();
        host.playback_play().unwrap();
        host.playback_pause().unwrap();

        let timeout = Duration::from_secs(2);
        let received = vec![
            rx.recv_timeout(timeout).expect("volume callback"),
            rx.recv_timeout(timeout).expect("play callback"),
            rx.recv_timeout(timeout).expect("pause callback"),
        ];
        assert_eq!(received, vec!["volume", "play", "pause"]);

        let home_ver_before = host.home_snapshot().version;
        let lib_ver_before = host.library_snapshot().version;
        let queue_ver_before = host.queue_snapshot().version;

        backend
            .load(
                1,
                PlaybackSource::LocalFile {
                    path: "test.wav".into(),
                    allowed_root: None,
                },
                false,
                0,
            )
            .unwrap();
        let tick = FfiPlayheadSnapshot {
            load_id: 1,
            position_ms: 42_000,
            buffered_ms: 80_000,
            duration_ms: Some(320_000),
            is_playing: true,
            updated_at_ms: 5_000,
        };
        host.report_playhead(tick, 0);
        host.report_playhead(
            FfiPlayheadSnapshot {
                load_id: 2,
                position_ms: 0,
                ..tick
            },
            0,
        );

        let ph = backend.current_playhead();
        assert_eq!(ph.position_ms, 42_000);
        assert!(ph.is_playing);
        assert_eq!(host.playhead_snapshot().position_ms, 0);
        assert_eq!(host.home_snapshot().version, home_ver_before);
        assert_eq!(host.library_snapshot().version, lib_ver_before);
        assert_eq!(host.queue_snapshot().version, queue_ver_before);

        host.detach_player_bridge();
    }

    #[test]
    fn replacing_active_plugin_evicts_cached_stream_urls_and_tokens() {
        use vehicoule_core::contract::Stream;
        use vehicoule_core::{PlaybackBackend, PlaybackSource};

        let host = VehicouleHost::new().expect("host init");
        let backend = host.platform_player.as_ref().unwrap();
        let catalog = catalog_dir();
        let keys = std::fs::read_to_string(catalog.join("keys.json")).unwrap();
        let index = std::fs::read_to_string(catalog.join("index.json")).unwrap();
        let lrclib_wasm =
            std::fs::read(catalog_plugin_wasm_path(&catalog, "org.vehicoule.lrclib")).unwrap();
        let now = catalog_valid_now(&catalog);

        host.activate_signed_plugin(
            &[keys.as_bytes()],
            index.as_bytes(),
            now,
            "org.vehicoule.lrclib",
            &lrclib_wasm,
        )
        .expect("initial activation");

        // Seed both the coordinator's StreamUrlCache and a registered backend stream token.
        let now_ms = 1_796_126_400_000i64;
        let sample_stream = |url: &str| Stream {
            url: url.into(),
            mime: "audio/webm".into(),
            codec: Some("opus".into()),
            bitrate: Some(160_000),
            expires_at: Some(((now_ms / 1_000) + 3_600) as u64),
            content_length: Some(1_024),
            itag: None,
            is_progressive: Some(true),
        };
        host.coordinator.stream_cache().insert(
            "org.vehicoule.lrclib".into(),
            "prov-1".into(),
            vec![sample_stream("https://lrclib.net/stale.opus")],
            now_ms,
            host.plugins.grant_for("org.vehicoule.lrclib").unwrap(),
        );
        host.coordinator.stream_cache().insert(
            "org.vehicoule.other".into(),
            "prov-2".into(),
            vec![sample_stream("https://other.example/keep.opus")],
            now_ms,
            GrantToken::new(),
        );

        let (token_tx, token_rx) = mpsc::channel();
        struct TokenCaptureBridge(Mutex<mpsc::Sender<String>>);
        impl PlatformPlayerBridge for TokenCaptureBridge {
            fn on_load(
                &self,
                _load_id: u64,
                source: FfiPlaybackSource,
                _start_paused: bool,
                _start_position_ms: u64,
            ) {
                if let FfiPlaybackSource::RemoteStream { stream_token, .. } = source {
                    let _ = self.0.lock().unwrap().send(stream_token);
                }
            }
            fn on_play(&self) {}
            fn on_pause(&self) {}
            fn on_stop(&self) {}
            fn on_seek(&self, _load_id: u64, _seek_id: u64, _position_ms: u64) {}
            fn on_set_volume(&self, _volume: f32) {}
        }
        host.attach_player_bridge(Box::new(TokenCaptureBridge(Mutex::new(token_tx))));
        let (egress, grant) = host
            .plugins
            .egress_and_grant_for("org.vehicoule.lrclib")
            .expect("active plugin egress");
        backend
            .load(
                1,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.lrclib".into(),
                    url: "https://lrclib.net/stale.opus".into(),
                    egress,
                    grant,
                    mime: "audio/webm".into(),
                    content_length: Some(1_024),
                },
                false,
                0,
            )
            .expect("register backend stream token");
        let token = token_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("captured stream token");

        assert!(host.coordinator.stream_cache().contains_valid(
            "org.vehicoule.lrclib",
            "prov-1",
            now_ms
        ));
        assert!(backend.resolve_stream_token(&token).is_ok());

        // Re-activating / replacing the plugin must evict its cached stream URLs and tokens.
        host.activate_signed_plugin(
            &[keys.as_bytes()],
            index.as_bytes(),
            now,
            "org.vehicoule.lrclib",
            &lrclib_wasm,
        )
        .expect("replacement activation");

        assert!(
            !host.coordinator.stream_cache().contains_valid(
                "org.vehicoule.lrclib",
                "prov-1",
                now_ms
            ),
            "cached stream URL for replaced plugin must be evicted"
        );
        assert!(
            matches!(
                backend.resolve_stream_token(&token),
                Err(FfiError::NotFound { .. })
            ),
            "registered stream token for replaced plugin must be invalidated"
        );
        assert!(
            host.coordinator
                .stream_cache()
                .contains_valid("org.vehicoule.other", "prov-2", now_ms),
            "unrelated plugin cache entries must remain untouched"
        );

        host.detach_player_bridge();
    }

    #[test]
    fn backend_stream_token_registry_evicts_lru_without_wiping_active_tokens() {
        use vehicoule_core::{PlaybackBackend, PlaybackSource};
        use vehicoule_egress::{EgressClient, HostAllowlist};

        let host = VehicouleHost::new().expect("host init");
        let backend = host.platform_player.as_ref().unwrap();
        let (token_tx, token_rx) = mpsc::channel();
        struct CaptureBridge(Mutex<mpsc::Sender<String>>);
        impl PlatformPlayerBridge for CaptureBridge {
            fn on_load(
                &self,
                _load_id: u64,
                source: FfiPlaybackSource,
                _start_paused: bool,
                _start_position_ms: u64,
            ) {
                if let FfiPlaybackSource::RemoteStream { stream_token, .. } = source {
                    let _ = self.0.lock().unwrap().send(stream_token);
                }
            }
            fn on_play(&self) {}
            fn on_pause(&self) {}
            fn on_stop(&self) {}
            fn on_seek(&self, _load_id: u64, _seek_id: u64, _position_ms: u64) {}
            fn on_set_volume(&self, _volume: f32) {}
        }
        host.attach_player_bridge(Box::new(CaptureBridge(Mutex::new(token_tx))));

        let egress = EgressClient::new(HostAllowlist::parse(&["example.com"]).unwrap()).unwrap();
        let grant = GrantToken::new();

        let mut tokens = Vec::new();
        for i in 1..=40u64 {
            backend
                .load(
                    i,
                    PlaybackSource::RemoteStream {
                        plugin_id: "org.vehicoule.test".into(),
                        url: format!("https://example.com/track-{i}.opus"),
                        egress: egress.clone(),
                        grant: grant.clone(),
                        mime: "audio/webm".into(),
                        content_length: None,
                    },
                    false,
                    0,
                )
                .unwrap();
            let tok = token_rx.recv_timeout(Duration::from_secs(2)).unwrap();
            tokens.push(tok);
            // Touch token 0 right before the cap boundary so LRU keeps it alive!
            if i == 31 {
                assert!(backend.resolve_stream_token(&tokens[0]).is_ok());
            }
        }

        // Token 0 was refreshed via resolve_stream_token, so it MUST still be live!
        assert!(
            backend.resolve_stream_token(&tokens[0]).is_ok(),
            "actively accessed token must survive bounded LRU eviction"
        );
        // The most recent 31 tokens (indices 9..40) must remain live — never wiped by map.clear().
        for (idx, tok) in tokens.iter().enumerate().skip(9) {
            assert!(
                backend.resolve_stream_token(tok).is_ok(),
                "recent token {idx} must remain registered"
            );
        }
        // Unaccessed oldest tokens (indices 1..9) must have been evicted to stay within the 32 cap.
        for (idx, tok) in tokens.iter().enumerate().take(9).skip(1) {
            assert!(
                matches!(
                    backend.resolve_stream_token(tok),
                    Err(FfiError::NotFound { .. })
                ),
                "stale unaccessed token {idx} should have been evicted"
            );
        }

        host.detach_player_bridge();
    }

    #[test]
    fn snapshot_observer_delivers_scoped_updates_off_tokio_and_supports_collections_and_top_played()
    {
        let host = VehicouleHost::new().expect("host init");
        let (tx, rx) = mpsc::channel();

        struct RecordingObserver {
            tx: Mutex<mpsc::Sender<(FfiSnapshotKind, u64)>>,
            host: Arc<VehicouleHost>,
        }
        impl SnapshotObserver for RecordingObserver {
            fn on_snapshot_changed(&self, kind: FfiSnapshotKind, version: u64) {
                // Re-entering host methods from inside observer callback must not panic Tokio.
                let _ = self.host.player_snapshot();
                let _ = self.tx.lock().unwrap().send((kind, version));
            }
        }

        host.attach_snapshot_observer(Box::new(RecordingObserver {
            tx: Mutex::new(tx),
            host: Arc::clone(&host),
        }));

        // Exercise collection rename/remove/delete + refresh_library + refresh_home notifications.
        let track = sample_ffi_item("track-obs", "Observer Song");
        host.upsert_media_item(track.clone()).unwrap();
        host.upsert_collection(FfiCollection {
            id: "col-obs".into(),
            universe: FfiUniverse::Music,
            kind: FfiCollectionKind::Playlist,
            title: "Before".into(),
            description: None,
            artwork_url: None,
            created_at_ms: 100,
            updated_at_ms: 100,
        })
        .unwrap();
        host.add_to_collection("col-obs".into(), track.id.clone(), 110)
            .unwrap();
        assert!(
            host.rename_collection("col-obs".into(), "After".into(), 120)
                .unwrap()
        );
        assert!(
            host.remove_from_collection("col-obs".into(), 0, 130)
                .unwrap()
        );
        assert!(host.collection_items("col-obs".into()).unwrap().is_empty());
        assert!(host.delete_collection("col-obs".into()).unwrap());

        // Top played query returns empty cleanly before plays and ranks after history rows.
        assert!(host.top_played(FfiUniverse::Music, 10).unwrap().is_empty());
        host.store
            .record_play_history(&MediaId(track.id.clone()), 500, 90_000, true)
            .unwrap();
        let top = host.top_played(FfiUniverse::Music, 10).unwrap();
        assert_eq!(top.len(), 1);
        assert_eq!(top[0].item.id, track.id);
        assert_eq!(top[0].play_count, 1);

        // Fetch lyrics with no lyrics plugin active returns typed NoActiveProvider.
        assert!(matches!(
            host.fetch_lyrics(track.id.clone(), None),
            Err(FfiError::NoActiveProvider)
        ));

        host.refresh_home(FfiUniverse::Music, None).unwrap();
        host.refresh_library(FfiUniverse::Music).unwrap();
        host.playback_set_volume(0.5).unwrap();
        host.playback_enqueue_end(track.id).unwrap();

        let mut seen = Vec::new();
        let deadline = std::time::Instant::now() + Duration::from_secs(2);
        while !(seen.contains(&FfiSnapshotKind::Home)
            && seen.contains(&FfiSnapshotKind::Library)
            && seen.contains(&FfiSnapshotKind::Player)
            && seen.contains(&FfiSnapshotKind::Queue))
            && std::time::Instant::now() < deadline
        {
            if let Ok(evt) = rx.recv_timeout(Duration::from_millis(250)) {
                seen.push(evt.0);
            }
        }
        assert!(seen.contains(&FfiSnapshotKind::Home), "seen={seen:?}");
        assert!(seen.contains(&FfiSnapshotKind::Library), "seen={seen:?}");
        assert!(seen.contains(&FfiSnapshotKind::Player), "seen={seen:?}");
        assert!(seen.contains(&FfiSnapshotKind::Queue), "seen={seen:?}");

        host.detach_snapshot_observer();
    }

    #[test]
    fn snapshot_observer_coalesces_bursts_and_survives_observer_panic() {
        use std::sync::Condvar;
        use std::sync::atomic::{AtomicBool, Ordering};

        let host = VehicouleHost::new().expect("host init");
        let gate = Arc::new((Mutex::new((false, false)), Condvar::new()));
        let delivered = Arc::new(Mutex::new(Vec::<u64>::new()));

        struct GatedObserver {
            gate: Arc<(Mutex<(bool, bool)>, Condvar)>,
            delivered: Arc<Mutex<Vec<u64>>>,
            first_seen: AtomicBool,
        }
        impl SnapshotObserver for GatedObserver {
            fn on_snapshot_changed(&self, kind: FfiSnapshotKind, version: u64) {
                if kind != FfiSnapshotKind::Player {
                    return;
                }
                self.delivered.lock().unwrap().push(version);
                if !self.first_seen.swap(true, Ordering::SeqCst) {
                    let (lock, cv) = &*self.gate;
                    let mut st = lock.lock().unwrap();
                    st.0 = true;
                    cv.notify_all();
                    while !st.1 {
                        st = cv.wait(st).unwrap();
                    }
                }
            }
        }

        host.attach_snapshot_observer(Box::new(GatedObserver {
            gate: Arc::clone(&gate),
            delivered: Arc::clone(&delivered),
            first_seen: AtomicBool::new(false),
        }));

        // Trigger the initial player update so the dispatcher blocks inside `on_snapshot_changed`.
        host.snapshots
            .publish_player(vehicoule_core::PlayerSnapshot {
                volume: 0.1,
                ..vehicoule_core::PlayerSnapshot::default()
            });
        {
            let (lock, cv) = &*gate;
            let mut st = lock.lock().unwrap();
            let deadline = std::time::Instant::now() + Duration::from_secs(2);
            while !st.0 {
                let rem = deadline
                    .saturating_duration_since(std::time::Instant::now())
                    .max(Duration::from_millis(1));
                let (guard, timeout) = cv.wait_timeout(st, rem).unwrap();
                st = guard;
                assert!(!timeout.timed_out(), "timed out waiting for first callback");
            }
        }

        // Flood 50 rapid updates while the observer is blocked.
        for i in 1..=50u32 {
            host.snapshots
                .publish_player(vehicoule_core::PlayerSnapshot {
                    volume: (i as f32) / 50.0,
                    ..vehicoule_core::PlayerSnapshot::default()
                });
        }
        let latest_version = host.player_snapshot().version;

        // Allow watcher task a brief moment to push updates into the coalescing mailbox, then release.
        std::thread::sleep(Duration::from_millis(30));
        {
            let (lock, cv) = &*gate;
            let mut st = lock.lock().unwrap();
            st.1 = true;
            cv.notify_all();
        }

        let deadline = std::time::Instant::now() + Duration::from_secs(2);
        loop {
            let cur = delivered.lock().unwrap().clone();
            if cur.last().copied().is_some_and(|v| v >= latest_version) {
                assert!(
                    cur.len() <= 5,
                    "expected burst of 50 updates to coalesce, got {} deliveries: {cur:?}",
                    cur.len()
                );
                break;
            }
            assert!(
                std::time::Instant::now() < deadline,
                "timed out waiting for coalesced latest version >= {latest_version}, saw {cur:?}"
            );
            std::thread::sleep(Duration::from_millis(10));
        }

        // A panicking observer callback must not kill the dispatcher thread.
        struct PanickingObserver;
        impl SnapshotObserver for PanickingObserver {
            fn on_snapshot_changed(&self, _kind: FfiSnapshotKind, _version: u64) {
                panic!("simulated foreign observer panic");
            }
        }
        host.attach_snapshot_observer(Box::new(PanickingObserver));
        host.snapshots
            .publish_player(vehicoule_core::PlayerSnapshot {
                volume: 0.77,
                ..vehicoule_core::PlayerSnapshot::default()
            });
        std::thread::sleep(Duration::from_millis(40));

        // Attaching a healthy observer afterwards must still receive updates cleanly.
        let (tx, rx) = mpsc::channel();
        struct HealthyObserver {
            tx: Mutex<mpsc::Sender<(FfiSnapshotKind, u64)>>,
        }
        impl SnapshotObserver for HealthyObserver {
            fn on_snapshot_changed(&self, kind: FfiSnapshotKind, version: u64) {
                let _ = self.tx.lock().unwrap().send((kind, version));
            }
        }
        host.attach_snapshot_observer(Box::new(HealthyObserver { tx: Mutex::new(tx) }));
        host.snapshots
            .publish_player(vehicoule_core::PlayerSnapshot {
                volume: 0.88,
                ..vehicoule_core::PlayerSnapshot::default()
            });
        let expected_ver = host.player_snapshot().version;
        let deadline = std::time::Instant::now() + Duration::from_secs(2);
        loop {
            let rem = deadline
                .saturating_duration_since(std::time::Instant::now())
                .max(Duration::from_millis(1));
            let (kind, ver) = rx
                .recv_timeout(rem)
                .expect("dispatcher thread must survive earlier observer panic");
            if kind == FfiSnapshotKind::Player && ver >= expected_ver {
                break;
            }
        }
        host.detach_snapshot_observer();
    }

    #[test]
    fn load_without_bridge_has_no_side_effects_and_bridge_dispatcher_survives_panic() {
        use vehicoule_core::{BackendEvent, PlaybackBackend, PlaybackSource};
        use vehicoule_egress::{EgressClient, EgressError, GrantToken, HostAllowlist};

        let host = VehicouleHost::new().expect("host init");
        let backend = host.platform_player.as_ref().unwrap();
        let egress = EgressClient::new(HostAllowlist::parse(&["cdn.example"]).unwrap()).unwrap();
        let grant = GrantToken::new();

        // Loading with no platform bridge attached must fail before mutating playhead state.
        let err = backend
            .load(
                77,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.ytm".into(),
                    url: "https://cdn.example/no-bridge.opus".into(),
                    egress,
                    grant,
                    mime: "audio/webm".into(),
                    content_length: None,
                },
                false,
                12_345,
            )
            .unwrap_err();
        assert!(matches!(err, CoreError::PlatformPlayerUnavailable));
        let ph = backend.current_playhead();
        assert_eq!(ph.load_id, 0);
        assert_eq!(ph.position_ms, 0);

        // `ResponseTooLarge` error must map to typed `EgressError::ResponseTooLarge` (non-retryable).
        let mut events_rx = backend.subscribe_events();
        host.report_playback_error(9, FfiError::ResponseTooLarge { limit: 4096 });
        let evt = events_rx.try_recv().expect("error event emitted");
        assert!(
            matches!(
                evt,
                BackendEvent::Error(
                    9,
                    CoreError::Egress(EgressError::ResponseTooLarge { limit: 4096 })
                )
            ),
            "unexpected event: {evt:?}"
        );

        // A panicking PlatformPlayerBridge callback must not terminate the bridge dispatcher thread.
        struct PanickingBridge;
        impl PlatformPlayerBridge for PanickingBridge {
            fn on_load(&self, _: u64, _: FfiPlaybackSource, _: bool, _: u64) {
                panic!("simulated foreign bridge panic");
            }
            fn on_play(&self) {
                panic!("simulated play panic");
            }
            fn on_pause(&self) {}
            fn on_stop(&self) {}
            fn on_seek(&self, _: u64, _: u64, _: u64) {}
            fn on_set_volume(&self, _: f32) {}
        }
        host.attach_player_bridge(Box::new(PanickingBridge));
        backend.play().unwrap();
        std::thread::sleep(Duration::from_millis(30));

        let (tx, rx) = mpsc::channel();
        struct HealthyBridge {
            tx: Mutex<mpsc::Sender<&'static str>>,
        }
        impl PlatformPlayerBridge for HealthyBridge {
            fn on_load(&self, _: u64, _: FfiPlaybackSource, _: bool, _: u64) {}
            fn on_play(&self) {
                let _ = self.tx.lock().unwrap().send("play");
            }
            fn on_pause(&self) {}
            fn on_stop(&self) {}
            fn on_seek(&self, _: u64, _: u64, _: u64) {}
            fn on_set_volume(&self, _: f32) {}
        }
        host.attach_player_bridge(Box::new(HealthyBridge { tx: Mutex::new(tx) }));
        backend.play().unwrap();
        assert_eq!(
            rx.recv_timeout(Duration::from_secs(2))
                .expect("bridge dispatcher must remain alive after panic"),
            "play"
        );
        host.detach_player_bridge();
    }

    #[test]
    fn host_cancels_an_active_transfer_by_media_id() {
        use vehicoule_egress::{EgressClient, HostAllowlist};

        let host = VehicouleHost::new().unwrap();
        let track = sample_ffi_item("cancel-track", "Blocked download");
        host.upsert_media_item(track.clone()).unwrap();
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        host.tokio.block_on(async {
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let params = DownloadParams {
                download_id: "download-1".into(),
                media_id: MediaId(track.id.clone()),
                plugin_id: "org.vehicoule.test".into(),
                provider_item_id: "provider-1".into(),
                source_url: format!("http://{}/stall", listener.local_addr().unwrap()),
                file_name: "stall.opus".into(),
                expected_identity: None,
            };
            let request = host.downloads.download_stream(params, &egress, GrantToken::new());
            tokio::pin!(request);
            let timeout = Duration::from_secs(3);
            let _connection = tokio::select! {
                result = &mut request => panic!("unexpected early result {result:?}"),
                accepted = tokio::time::timeout(timeout, listener.accept()) => accepted.unwrap().unwrap(),
            };
            assert!(!host.cancel_downloads_for_media("other".into()));
            assert!(host.cancel_downloads_for_media(track.id.clone()));
            let result = tokio::time::timeout(timeout, request).await.unwrap();
            assert!(matches!(result.map_err(FfiError::from), Err(FfiError::Cancelled)));
        });
        assert!(!host.cancel_downloads_for_media(track.id));
        let records = host
            .list_downloads(None, Some(FfiDownloadStatus::Cancelled))
            .unwrap();
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].id, "download-1");
    }

    #[test]
    fn stream_token_distinguishes_revoked_from_not_found_and_cancels_in_flight_streams() {
        use tokio::io::AsyncReadExt;
        use tokio::net::TcpListener;
        use vehicoule_core::{BackendEvent, PlaybackBackend, PlaybackSource};
        use vehicoule_egress::{EgressClient, GrantToken, HostAllowlist};

        let host = VehicouleHost::new().expect("host init");
        let backend = host.platform_player.as_ref().unwrap();
        let (token_tx, token_rx) = mpsc::channel();
        struct CaptureBridge(Mutex<mpsc::Sender<String>>);
        impl PlatformPlayerBridge for CaptureBridge {
            fn on_load(&self, _: u64, source: FfiPlaybackSource, _: bool, _: u64) {
                if let FfiPlaybackSource::RemoteStream { stream_token, .. } = source {
                    let _ = self.0.lock().unwrap().send(stream_token);
                }
            }
            fn on_play(&self) {}
            fn on_pause(&self) {}
            fn on_stop(&self) {}
            fn on_seek(&self, _: u64, _: u64, _: u64) {}
            fn on_set_volume(&self, _: f32) {}
        }
        host.attach_player_bridge(Box::new(CaptureBridge(Mutex::new(token_tx))));

        // 1. Unknown token returns FfiError::NotFound, whereas revoked grant returns FfiError::Revoked.
        assert!(matches!(
            host.open_playback_stream("does-not-exist".into(), 0, None, 5_000),
            Err(FfiError::NotFound { .. })
        ));

        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let retired = GrantToken::new();
        backend
            .load(
                1,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.test".into(),
                    url: "http://127.0.0.1:1/revoked.opus".into(),
                    egress: egress.clone(),
                    grant: retired.clone(),
                    mime: "audio/webm".into(),
                    content_length: None,
                },
                false,
                0,
            )
            .unwrap();
        let revoked_token = token_rx.recv_timeout(Duration::from_secs(2)).unwrap();
        retired.retire();
        assert!(matches!(
            backend.resolve_stream_token(&revoked_token),
            Err(FfiError::Revoked)
        ));
        assert!(matches!(
            host.open_playback_stream(revoked_token, 0, None, 5_000),
            Err(FfiError::Revoked)
        ));

        // 2. Typed non-retryable mappings in report_playback_error for NotFound and NotInstalled.
        let mut events_rx = backend.subscribe_events();
        host.report_playback_error(
            11,
            FfiError::NotFound {
                detail: "token expired".into(),
            },
        );
        assert!(matches!(
            events_rx.try_recv().expect("NotFound event"),
            BackendEvent::Error(11, CoreError::NotFound(_))
        ));
        host.report_playback_error(
            12,
            FfiError::NotInstalled {
                plugin_id: "org.vehicoule.test".into(),
            },
        );
        assert!(matches!(
            events_rx.try_recv().expect("NotInstalled event"),
            BackendEvent::Error(12, CoreError::NoActiveProvider)
        ));

        // 3. Active in-flight open_playback_stream stalled on upstream is cancelled by stop()
        //    and by a superseding load().
        for trigger_load in [false, true] {
            let (addr, accepted_rx, _hold_tx) = host.tokio.block_on(async {
                let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
                let addr = listener.local_addr().unwrap();
                let (accepted_tx, accepted_rx) = tokio::sync::oneshot::channel::<()>();
                let (hold_tx, hold_rx) = tokio::sync::oneshot::channel::<()>();
                tokio::spawn(async move {
                    if let Ok((mut sock, _)) = listener.accept().await {
                        let mut req_buf = [0u8; 512];
                        let _ = sock.read(&mut req_buf).await;
                        let _ = accepted_tx.send(());
                        let _ = hold_rx.await;
                    }
                });
                (addr, accepted_rx, hold_tx)
            });

            backend
                .load(
                    if trigger_load { 21 } else { 20 },
                    PlaybackSource::RemoteStream {
                        plugin_id: "org.vehicoule.test".into(),
                        url: format!("http://{addr}/stall.opus"),
                        egress: egress.clone(),
                        grant: GrantToken::new(),
                        mime: "audio/webm".into(),
                        content_length: None,
                    },
                    false,
                    0,
                )
                .unwrap();
            let stall_token = token_rx.recv_timeout(Duration::from_secs(2)).unwrap();

            let host_bg = Arc::clone(&host);
            let open_thread = std::thread::spawn(move || {
                host_bg.open_playback_stream(stall_token, 0, None, 10_000)
            });

            host.tokio
                .block_on(async { tokio::time::timeout(Duration::from_secs(2), accepted_rx).await })
                .expect("open_playback_stream must connect to stalling server")
                .unwrap();

            if trigger_load {
                backend
                    .load(
                        22,
                        PlaybackSource::RemoteStream {
                            plugin_id: "org.vehicoule.test".into(),
                            url: "http://127.0.0.1:1/next.opus".into(),
                            egress: egress.clone(),
                            grant: GrantToken::new(),
                            mime: "audio/webm".into(),
                            content_length: None,
                        },
                        false,
                        0,
                    )
                    .unwrap();
                let _ = token_rx.recv_timeout(Duration::from_secs(2)).unwrap();
            } else {
                backend.stop().unwrap();
            }

            let open_err = open_thread.join().unwrap().err();
            assert!(
                matches!(open_err, Some(FfiError::Cancelled)),
                "stalled open_playback_stream must be cancelled (trigger_load={trigger_load}), got: {open_err:?}"
            );
        }

        host.detach_player_bridge();
    }

    #[test]
    fn failed_plugin_replacement_preserves_live_grant_and_caches() {
        use vehicoule_core::contract::Stream;

        let host = VehicouleHost::new().expect("host init");
        let catalog = catalog_dir();
        let keys = std::fs::read_to_string(catalog.join("keys.json")).unwrap();
        let index = std::fs::read_to_string(catalog.join("index.json")).unwrap();
        let lrclib_wasm =
            std::fs::read(catalog_plugin_wasm_path(&catalog, "org.vehicoule.lrclib")).unwrap();
        let now = catalog_valid_now(&catalog);

        host.activate_signed_plugin(
            &[keys.as_bytes()],
            index.as_bytes(),
            now,
            "org.vehicoule.lrclib",
            &lrclib_wasm,
        )
        .expect("initial activation");
        let original_grant = host
            .plugins
            .grant_for("org.vehicoule.lrclib")
            .expect("live grant");

        let now_ms = now.unix_timestamp() * 1_000;
        host.coordinator.stream_cache().insert(
            "org.vehicoule.lrclib".into(),
            "prov-live".into(),
            vec![Stream {
                url: "https://example.com/live.opus".into(),
                mime: "audio/webm".into(),
                codec: Some("opus".into()),
                bitrate: Some(128_000),
                expires_at: Some((now_ms / 1_000 + 3_600) as u64),
                content_length: None,
                itag: None,
                is_progressive: Some(true),
            }],
            now_ms,
            original_grant.clone(),
        );

        // Failed replacement (tampered wasm) must leave the live plugin grant and cache untouched.
        let mut tampered = lrclib_wasm.clone();
        tampered[0] ^= 0xFF;
        assert!(matches!(
            host.activate_signed_plugin(
                &[keys.as_bytes()],
                index.as_bytes(),
                now,
                "org.vehicoule.lrclib",
                &tampered,
            ),
            Err(FfiError::BadSignature { .. })
        ));
        assert!(
            !original_grant.is_revoked(),
            "failed replacement must not retire the live plugin grant"
        );
        assert!(
            host.coordinator.stream_cache().contains_valid(
                "org.vehicoule.lrclib",
                "prov-live",
                now_ms
            ),
            "failed replacement must not evict live plugin caches"
        );

        // Successful replacement commits the new slot first (retiring old grant) and then invalidates caches.
        host.activate_signed_plugin(
            &[keys.as_bytes()],
            index.as_bytes(),
            now,
            "org.vehicoule.lrclib",
            &lrclib_wasm,
        )
        .expect("valid replacement");
        assert!(
            original_grant.is_revoked(),
            "successful replacement must retire the superseded grant"
        );
        let replacement_grant = host
            .plugins
            .grant_for("org.vehicoule.lrclib")
            .expect("replacement grant");
        assert!(!replacement_grant.is_revoked());
        assert!(!original_grant.same_activation(&replacement_grant));
        assert!(
            !host.coordinator.stream_cache().contains_valid(
                "org.vehicoule.lrclib",
                "prov-live",
                now_ms
            ),
            "successful replacement must evict stale plugin caches"
        );
    }

    #[test]
    fn invalidate_revoked_plugin_streams_preserves_live_replacement_token() {
        use vehicoule_core::{PlaybackBackend, PlaybackSource};
        use vehicoule_egress::{EgressClient, HostAllowlist};

        let host = VehicouleHost::new().expect("host init");
        let backend = host.platform_player.as_ref().unwrap();
        let (token_tx, token_rx) = mpsc::channel();
        struct CaptureBridge(Mutex<mpsc::Sender<String>>);
        impl PlatformPlayerBridge for CaptureBridge {
            fn on_load(
                &self,
                _load_id: u64,
                source: FfiPlaybackSource,
                _start_paused: bool,
                _start_position_ms: u64,
            ) {
                if let FfiPlaybackSource::RemoteStream { stream_token, .. } = source {
                    let _ = self.0.lock().unwrap().send(stream_token);
                }
            }
            fn on_play(&self) {}
            fn on_pause(&self) {}
            fn on_stop(&self) {}
            fn on_seek(&self, _load_id: u64, _seek_id: u64, _position_ms: u64) {}
            fn on_set_volume(&self, _volume: f32) {}
        }
        host.attach_player_bridge(Box::new(CaptureBridge(Mutex::new(token_tx))));

        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let old_grant = GrantToken::new();
        let new_grant = GrantToken::new();

        backend
            .load(
                1,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.lrclib".into(),
                    url: "https://example.com/old.opus".into(),
                    egress: egress.clone(),
                    grant: old_grant.clone(),
                    mime: "audio/webm".into(),
                    content_length: Some(1024),
                },
                false,
                0,
            )
            .unwrap();
        let old_token = token_rx.recv_timeout(Duration::from_secs(2)).unwrap();

        backend
            .load(
                2,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.lrclib".into(),
                    url: "https://example.com/new.opus".into(),
                    egress,
                    grant: new_grant,
                    mime: "audio/webm".into(),
                    content_length: Some(2048),
                },
                false,
                0,
            )
            .unwrap();
        let new_token = token_rx.recv_timeout(Duration::from_secs(2)).unwrap();

        old_grant.retire();
        backend.invalidate_revoked_plugin_streams("org.vehicoule.lrclib");

        assert!(
            matches!(
                backend.resolve_stream_token(&old_token),
                Err(FfiError::NotFound { .. })
            ),
            "revoked stream token must be evicted"
        );
        assert!(
            backend.resolve_stream_token(&new_token).is_ok(),
            "live replacement stream token must remain resolvable"
        );

        host.detach_player_bridge();
    }

    #[test]
    fn artwork_for_media_resolves_local_cache_updates_accent_and_guards_plugin_fetches() {
        // 4x4 RGB PNG (#2890d8) used to exercise real image decode + OkLab accent extraction.
        const SAMPLE_PNG: &[u8] = &[
            0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48,
            0x44, 0x52, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x04, 0x08, 0x02, 0x00, 0x00,
            0x00, 0x26, 0x93, 0x09, 0x29, 0x00, 0x00, 0x00, 0x11, 0x49, 0x44, 0x41, 0x54, 0x78,
            0x9c, 0x63, 0xd0, 0x98, 0x70, 0x03, 0x8e, 0x18, 0x88, 0xe3, 0x00, 0x00, 0x7f, 0x52,
            0x19, 0x01, 0x07, 0x34, 0xcb, 0x88, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44,
            0xae, 0x42, 0x60, 0x82,
        ];

        let host = VehicouleHost::new().expect("host init");

        // Unknown media ID resolves cleanly to None.
        assert!(
            host.artwork_for_media("missing-id".into())
                .unwrap()
                .is_none()
        );

        // Media item without an artwork URL resolves cleanly to None.
        let bare = sample_ffi_item("track-no-art", "No Art");
        host.upsert_media_item(bare.clone()).unwrap();
        assert!(host.artwork_for_media(bare.id).unwrap().is_none());

        // Local/unattributed artwork misses cleanly before cache seeding, then hits & updates accent.
        let mut local = sample_ffi_item("track-local-art", "Local Art");
        local.artwork_url = Some("local://cover/track-local-art".into());
        host.upsert_media_item(local.clone()).unwrap();
        assert!(host.artwork_for_media(local.id.clone()).unwrap().is_none());

        let mut player_rx = host.snapshots.subscribe_player();
        host.playback_set_queue(vec![local.id.clone()], 0).unwrap();
        host.tokio.block_on(async {
            tokio::time::timeout(
                Duration::from_secs(3),
                player_rx.wait_for(|snapshot| {
                    snapshot
                        .current_item
                        .as_ref()
                        .is_some_and(|item| item.id.0 == local.id)
                }),
            )
            .await
            .expect("current_item must publish after playback_set_queue")
            .unwrap();
        });
        let stored = host
            .artwork
            .store_bytes("local://cover/track-local-art", SAMPLE_PNG)
            .expect("store local artwork");
        let resolved = host
            .artwork_for_media(local.id.clone())
            .unwrap()
            .expect("cached local artwork");
        assert_eq!(resolved.path, stored.path.to_string_lossy());
        assert_eq!(resolved.bytes_len, SAMPLE_PNG.len() as u64);
        assert!(std::path::Path::new(&resolved.path).is_file());
        assert!(!resolved.accent.is_fallback);
        host.tokio.block_on(async {
            tokio::time::timeout(
                Duration::from_secs(3),
                player_rx.wait_for(|snapshot| {
                    !snapshot.accent.is_fallback
                        && snapshot.accent.rgb
                            == [resolved.accent.r, resolved.accent.g, resolved.accent.b]
                }),
            )
            .await
            .expect("player snapshot accent must update from cached artwork")
            .unwrap();
        });
        // Let source resolution finish before checking that repeated cache hits are inert.
        host.tokio.block_on(async {
            tokio::time::timeout(
                Duration::from_secs(3),
                player_rx.wait_for(|snap| snap.state == vehicoule_core::PlaybackState::Error),
            )
            .await
            .unwrap()
            .unwrap();
        });
        let version = host.player_snapshot().version;
        host.artwork_for_media(local.id.clone()).unwrap().unwrap();
        host.tokio.block_on(async {
            tokio::time::timeout(Duration::from_secs(3), host.coordinator.wait_until_ready())
                .await
                .unwrap()
                .unwrap();
        });
        assert_eq!(host.player_snapshot().version, version);

        // Plugin-attributed artwork requires the plugin to be installed/active.
        let mut remote = sample_ffi_item("track-remote-art", "Remote Art");
        remote.artwork_url = Some("https://cdn.example/cover.png".into());
        remote.artwork_plugin_id = Some("org.vehicoule.missing".into());
        host.upsert_media_item(remote.clone()).unwrap();
        assert!(matches!(
            host.artwork_for_media(remote.id),
            Err(FfiError::NotInstalled { plugin_id }) if plugin_id == "org.vehicoule.missing"
        ));
    }

    /// 4x4 RGB PNG (#2890d8) shared by the embedded-art FFI tests.
    const EMBEDDED_SAMPLE_PNG: &[u8] = &[
        0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44,
        0x52, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x04, 0x08, 0x02, 0x00, 0x00, 0x00, 0x26,
        0x93, 0x09, 0x29, 0x00, 0x00, 0x00, 0x11, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9c, 0x63, 0xd0,
        0x98, 0x70, 0x03, 0x8e, 0x18, 0x88, 0xe3, 0x00, 0x00, 0x7f, 0x52, 0x19, 0x01, 0x07, 0x34,
        0xcb, 0x88, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
    ];

    #[test]
    fn embedded_art_import_returns_track_and_album_bytes_via_artwork_bytes_for_media() {
        let dir = TempDirGuard::new("ffi-embedded-art");
        let data = dir.path().join("data");
        let cache = dir.path().join("cache");
        let host = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        let import_dir = PathBuf::from(host.audio_import_directory().unwrap());
        std::fs::create_dir_all(&import_dir).unwrap();

        let digest = "ab".repeat(32);
        std::fs::write(import_dir.join(&digest), b"audio-with-embedded-art").unwrap();

        let track_id = host
            .import_audio(
                digest,
                FfiAudioTags {
                    title: "Embedded Art Track".into(),
                    artist: Some("Band".into()),
                    duration_ms: 60_000,
                    album: Some("Embedded Album".into()),
                    album_artist: Some("Band".into()),
                    disc_number: Some(1),
                    track_number: Some(1),
                    embedded_art: Some(EMBEDDED_SAMPLE_PNG.to_vec()),
                },
            )
            .unwrap();

        // Track artwork resolves to the embedded PNG bytes + accent.
        let track_art = host
            .artwork_bytes_for_media(track_id.clone())
            .unwrap()
            .expect("track must have embedded artwork");
        assert_eq!(track_art.bytes, EMBEDDED_SAMPLE_PNG);
        assert!(!track_art.accent.is_fallback);

        // The linked album received the same cover via first-writer-wins backfill.
        let track = host.get_media_item(track_id.clone()).unwrap().unwrap();
        let album_id = track.album_id.expect("track must link to an album");
        let album_art = host
            .artwork_bytes_for_media(album_id)
            .unwrap()
            .expect("album must have backfilled cover");
        assert_eq!(album_art.bytes, EMBEDDED_SAMPLE_PNG);
        assert!(!album_art.accent.is_fallback);

        // Unknown media ID resolves to None.
        assert!(
            host.artwork_bytes_for_media("missing-id".into())
                .unwrap()
                .is_none()
        );
    }

    #[test]
    fn corrupt_and_oversize_embedded_art_still_imports_cleanly_with_no_artwork() {
        let dir = TempDirGuard::new("ffi-embedded-bad-art");
        let data = dir.path().join("data");
        let cache = dir.path().join("cache");
        let host = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        let import_dir = PathBuf::from(host.audio_import_directory().unwrap());
        std::fs::create_dir_all(&import_dir).unwrap();

        // Corrupt (non-image) embedded art: import succeeds, artwork resolves to None.
        let corrupt_digest = "cd".repeat(32);
        std::fs::write(import_dir.join(&corrupt_digest), b"audio-with-corrupt-art").unwrap();
        let corrupt_id = host
            .import_audio(
                corrupt_digest,
                FfiAudioTags {
                    title: "Corrupt Art Track".into(),
                    artist: Some("Band".into()),
                    duration_ms: 60_000,
                    album: Some("Corrupt Album".into()),
                    album_artist: Some("Band".into()),
                    disc_number: None,
                    track_number: None,
                    embedded_art: Some(b"not-an-image".to_vec()),
                },
            )
            .unwrap();
        assert!(host.artwork_bytes_for_media(corrupt_id).unwrap().is_none());

        // Oversize (> 4 MiB) embedded art: import succeeds, artwork resolves to None.
        let oversize_digest = "ef".repeat(32);
        std::fs::write(
            import_dir.join(&oversize_digest),
            b"audio-with-oversize-art",
        )
        .unwrap();
        let oversize_id = host
            .import_audio(
                oversize_digest,
                FfiAudioTags {
                    title: "Oversize Art Track".into(),
                    artist: Some("Band".into()),
                    duration_ms: 60_000,
                    album: None,
                    album_artist: None,
                    disc_number: None,
                    track_number: None,
                    embedded_art: Some(vec![0xABu8; 4 * 1024 * 1024 + 1]),
                },
            )
            .unwrap();
        assert!(host.artwork_bytes_for_media(oversize_id).unwrap().is_none());

        // Empty embedded art: import succeeds, artwork resolves to None.
        let empty_digest = "01".repeat(32);
        std::fs::write(import_dir.join(&empty_digest), b"audio-with-empty-art").unwrap();
        let empty_id = host
            .import_audio(
                empty_digest,
                FfiAudioTags {
                    title: "Empty Art Track".into(),
                    artist: Some("Band".into()),
                    duration_ms: 60_000,
                    album: None,
                    album_artist: None,
                    disc_number: None,
                    track_number: None,
                    embedded_art: Some(Vec::new()),
                },
            )
            .unwrap();
        assert!(host.artwork_bytes_for_media(empty_id).unwrap().is_none());

        // Deleted disk cache file evicts cleanly and resolves to Ok(None).
        let del_digest = "23".repeat(32);
        std::fs::write(import_dir.join(&del_digest), b"audio-with-deleted-art").unwrap();
        let del_id = host
            .import_audio(
                del_digest,
                FfiAudioTags {
                    title: "Deleted Art Track".into(),
                    artist: Some("Band".into()),
                    duration_ms: 60_000,
                    album: None,
                    album_artist: None,
                    disc_number: None,
                    track_number: None,
                    embedded_art: Some(EMBEDDED_SAMPLE_PNG.to_vec()),
                },
            )
            .unwrap();
        assert!(
            host.artwork_bytes_for_media(del_id.clone())
                .unwrap()
                .is_some()
        );
        let art_cache_dir = cache.join("artwork");
        for entry in std::fs::read_dir(&art_cache_dir).unwrap() {
            let path = entry.unwrap().path();
            if path.is_file() {
                std::fs::remove_file(path).unwrap();
            }
        }
        assert!(host.artwork_bytes_for_media(del_id).unwrap().is_none());

        // Plugin-attributed artwork whose plugin is not installed resolves to Ok(None).
        let remote_id = MediaId("remote-uninstalled-plugin-track".into());
        host.store
            .upsert_media_item(&MediaItem {
                id: remote_id.clone(),
                universe: vehicoule_core::Universe::Music,
                kind: vehicoule_core::MediaKind::Track,
                title: "Remote Track".into(),
                subtitle: None,
                artists: vec!["Remote Band".into()],
                album: None,
                album_id: None,
                disc_number: None,
                track_number: None,
                duration_ms: Some(120_000),
                isrc: None,
                artwork_url: Some("https://cdn.example.invalid/cover.jpg".into()),
                artwork_plugin_id: Some("org.vehicoule.uninstalled".into()),
                explicit: false,
                liked: false,
                liked_at_ms: None,
                created_at_ms: 1_000,
                updated_at_ms: 1_000,
            })
            .unwrap();
        assert!(host.artwork_bytes_for_media(remote_id.0).unwrap().is_none());
    }

    #[test]
    fn artwork_bytes_for_plugin_url_enforces_plugin_egress_and_caches_bytes() {
        let dir = std::env::temp_dir().join(format!("vehicoule-plugin-art-{}", Uuid::new_v4()));
        let data = dir.join("data");
        let cache = dir.join("cache");
        let server = LocalCatalogServer::start(real_catalog_dir());
        let host = VehicouleHost::open(
            data.to_string_lossy().into_owned(),
            cache.to_string_lossy().into_owned(),
        )
        .unwrap();
        configure_test_catalog(&host, server.fetcher());

        // Empty inputs and uninstalled plugins resolve to Ok(None).
        assert!(
            host.artwork_bytes_for_plugin_url(
                "".into(),
                "https://lh3.googleusercontent.com/a".into()
            )
            .unwrap()
            .is_none()
        );
        assert!(
            host.artwork_bytes_for_plugin_url("org.vehicoule.ytm".into(), "   ".into())
                .unwrap()
                .is_none()
        );
        assert!(
            host.artwork_bytes_for_plugin_url(
                "org.vehicoule.ytm".into(),
                "https://lh3.googleusercontent.com/a".into(),
            )
            .unwrap()
            .is_none()
        );

        // Install and activate the pinned plugins from the local test catalog.
        host.complete_first_run(true).unwrap();

        // A host outside YTM's manifest allowlist must fail with PolicyDenied.
        let denied = host.artwork_bytes_for_plugin_url(
            "org.vehicoule.ytm".into(),
            "https://evil.example.invalid/cover.png".into(),
        );
        assert!(
            matches!(denied, Err(FfiError::PolicyDenied { .. })),
            "expected PolicyDenied for non-allowlisted host, got {denied:?}"
        );

        // Disabling the plugin revokes its grant so artwork resolves to Ok(None)
        // without touching egress even for an allowlisted host.
        host.set_plugin_enabled("org.vehicoule.ytm".into(), false)
            .unwrap();
        assert!(
            host.artwork_bytes_for_plugin_url(
                "org.vehicoule.ytm".into(),
                "https://lh3.googleusercontent.com/test-cover=w544-h544-l90-rj".into(),
            )
            .unwrap()
            .is_none()
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn ffi_seek_causal_confirmation_survives_stale_ticks_repeated_seeks_and_zero_duration() {
        #[derive(Debug, PartialEq)]
        enum Cmd {
            Load(u64, u64),
            Seek(u64, u64, u64),
        }
        struct SeekBridge(mpsc::Sender<Cmd>);
        impl PlatformPlayerBridge for SeekBridge {
            fn on_load(&self, id: u64, _: FfiPlaybackSource, _: bool, position_ms: u64) {
                self.0.send(Cmd::Load(id, position_ms)).unwrap();
            }
            fn on_play(&self) {}
            fn on_pause(&self) {}
            fn on_stop(&self) {}
            fn on_seek(&self, load_id: u64, seek_id: u64, position_ms: u64) {
                self.0
                    .send(Cmd::Seek(load_id, seek_id, position_ms))
                    .unwrap();
            }
            fn on_set_volume(&self, _: f32) {}
        }

        let timeout = Duration::from_secs(3);
        let root = TempDirGuard::new("vehicoule-ffi-seek-causal");
        let data = root.path().join("data");
        let cache = root.path().join("cache");
        let host = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        let local = data.join("downloads").join("track.opus");
        std::fs::write(&local, b"causal seek fixture").unwrap();
        let local = std::fs::canonicalize(local).unwrap();
        let mut track = sample_ffi_item("causal-track", "Causal track");
        track.duration_ms = None;
        host.store
            .ingest_local_file_item(local.to_str().unwrap(), track.clone().into())
            .unwrap();

        let (tx, rx) = mpsc::channel();
        host.attach_player_bridge(Box::new(SeekBridge(tx)));
        host.playback_set_queue(vec![track.id.clone()], 0).unwrap();
        let Cmd::Load(load_id, _) = rx.recv_timeout(timeout).unwrap() else {
            panic!("expected load");
        };
        host.report_playback_loaded(load_id);
        let mut player = host.snapshots.subscribe_player();
        host.report_playback_state(load_id, FfiPlaybackState::Paused);
        host.tokio.block_on(async {
            tokio::time::timeout(
                timeout,
                player.wait_for(|snap| snap.state == vehicoule_core::PlaybackState::Paused),
            )
            .await
            .unwrap()
            .unwrap();
        });

        // A zero duration report must be normalized to None and not clamp subsequent seeks to 0.
        host.report_playhead(
            FfiPlayheadSnapshot {
                load_id,
                position_ms: 12_000,
                buffered_ms: 12_000,
                duration_ms: Some(0),
                is_playing: false,
                updated_at_ms: 1,
            },
            0,
        );
        assert_eq!(host.playhead_snapshot().duration_ms, None);

        // Repeated seeks: seek 1 -> 40_000, seek 2 -> 90_000.
        host.playback_seek_for_load(load_id, 40_000).unwrap();
        let Cmd::Seek(l1, seek1, p1) = rx.recv_timeout(timeout).unwrap() else {
            panic!("expected seek 1");
        };
        assert_eq!((l1, p1), (load_id, 40_000));
        host.playback_seek_for_load(load_id, 90_000).unwrap();
        let Cmd::Seek(l2, seek2, p2) = rx.recv_timeout(timeout).unwrap() else {
            panic!("expected seek 2");
        };
        assert_eq!((l2, p2), (load_id, 90_000));
        assert!(seek2 > seek1);

        // Stale pre-seek tick (seek_id=0) and earlier seek confirmation (seek1) must not clear seek2.
        host.report_playhead(
            FfiPlayheadSnapshot {
                load_id,
                position_ms: 12_250,
                buffered_ms: 12_250,
                duration_ms: Some(180_000),
                is_playing: false,
                updated_at_ms: 2,
            },
            0,
        );
        host.report_playhead(
            FfiPlayheadSnapshot {
                load_id,
                position_ms: 40_000,
                buffered_ms: 40_000,
                duration_ms: Some(180_000),
                is_playing: false,
                updated_at_ms: 3,
            },
            seek1,
        );

        // Regressive seek_id (0 after seek1) must be ignored at the FFI backend boundary.
        host.report_playhead(
            FfiPlayheadSnapshot {
                load_id,
                position_ms: 1_000,
                buffered_ms: 1_000,
                duration_ms: Some(180_000),
                is_playing: false,
                updated_at_ms: 4,
            },
            0,
        );
        assert_eq!(host.playhead_snapshot().position_ms, 40_000);

        // Suspending before seek2 confirms must persist seek2's target (90_000 ms), not 40_000 ms.
        host.detach_player_bridge();
        host.playback_suspend().unwrap();
        assert_eq!(host.playhead_snapshot().position_ms, 90_000);
    }

    fn ffi_playlist_edit(action: FfiPlaylistAction) -> FfiPlaylistEdit {
        FfiPlaylistEdit {
            action,
            id: None,
            version: None,
            title: None,
            track_id: None,
            position: None,
            target: None,
        }
    }

    #[test]
    fn ffi_music_playlists_publish_library_notifications_and_enforce_cas() {
        let host = VehicouleHost::new().expect("host init");
        let (tx, rx) = mpsc::channel::<(FfiSnapshotKind, u64)>();

        struct LibraryObserver(Mutex<mpsc::Sender<(FfiSnapshotKind, u64)>>);
        impl SnapshotObserver for LibraryObserver {
            fn on_snapshot_changed(&self, kind: FfiSnapshotKind, version: u64) {
                if kind == FfiSnapshotKind::Library {
                    let _ = self.0.lock().unwrap().send((kind, version));
                }
            }
        }

        host.attach_snapshot_observer(Box::new(LibraryObserver(Mutex::new(tx))));

        let timeout = Duration::from_secs(3);
        let recv_library = |min_ver: u64| -> u64 {
            let deadline = std::time::Instant::now() + timeout;
            loop {
                let remaining = deadline.saturating_duration_since(std::time::Instant::now());
                let (kind, ver) = rx
                    .recv_timeout(remaining)
                    .expect("expected Library snapshot notification");
                assert_eq!(kind, FfiSnapshotKind::Library);
                if ver > min_ver {
                    return ver;
                }
            }
        };

        let t1 = sample_ffi_item("pl-t1", "Alpha");
        let t2 = sample_ffi_item("pl-t2", "Beta");
        let mut movie = sample_ffi_item("pl-mov", "Movie");
        movie.universe = FfiUniverse::Video;
        movie.kind = FfiMediaKind::Movie;
        host.upsert_media_item(t1.clone()).unwrap();
        host.upsert_media_item(t2.clone()).unwrap();
        host.upsert_media_item(movie.clone()).unwrap();
        let mut last_ver = host.library_snapshot().version;
        while rx.try_recv().is_ok() {}

        // Candidates list only saved Music tracks.
        let candidates = host.music_playlist_candidates(0, 10).unwrap();
        assert_eq!(
            candidates.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(),
            vec!["pl-t1", "pl-t2"]
        );

        // 1. Create publishes Library notification and returns created ID.
        let created = host
            .edit_music_playlist(FfiPlaylistEdit {
                title: Some("  Night Drive  ".into()),
                ..ffi_playlist_edit(FfiPlaylistAction::Create)
            })
            .unwrap();
        assert!(!created.stale);
        let pl_id = created.id.expect("created playlist id");
        last_ver = recv_library(last_ver);
        assert!(
            host.library_snapshot()
                .collections
                .iter()
                .any(|c| c.id == pl_id && c.title == "Night Drive")
        );

        // 2. Append t1, t2, t1 (duplicate) and verify notifications + cover_id + count.
        for track_id in [&t1.id, &t2.id, &t1.id] {
            let v = host
                .music_playlist_page(pl_id.clone(), 0, 10)
                .unwrap()
                .unwrap()
                .playlist
                .version;
            let res = host
                .edit_music_playlist(FfiPlaylistEdit {
                    id: Some(pl_id.clone()),
                    version: Some(v),
                    track_id: Some(track_id.clone()),
                    ..ffi_playlist_edit(FfiPlaylistAction::Append)
                })
                .unwrap();
            assert!(!res.stale);
            assert_eq!(res.id.as_deref(), Some(pl_id.as_str()));
            last_ver = recv_library(last_ver);
        }

        let dir = host.music_playlists(0, 10).unwrap();
        assert_eq!(dir.len(), 1);
        assert_eq!(dir[0].id, pl_id);
        assert_eq!(dir[0].count, 3);
        assert_eq!(dir[0].cover_id.as_deref(), Some("pl-t1"));
        assert!(
            host.music_playlist_member(pl_id.clone(), t1.id.clone())
                .unwrap()
        );
        assert_eq!(
            host.shuffle_playlist(pl_id.clone(), Some(t1.id.clone()))
                .unwrap()
                .unwrap()
                .id,
            t2.id
        );

        // 3. Move 1 -> 0 changes cover_id to pl-t2 and publishes Library notification.
        let stale_ver = dir[0].version.clone();
        let moved = host
            .edit_music_playlist(FfiPlaylistEdit {
                id: Some(pl_id.clone()),
                version: Some(stale_ver.clone()),
                position: Some(1),
                target: Some(0),
                ..ffi_playlist_edit(FfiPlaylistAction::Move)
            })
            .unwrap();
        assert!(!moved.stale);
        last_ver = recv_library(last_ver);
        let after_move = host
            .music_playlist_page(pl_id.clone(), 0, 10)
            .unwrap()
            .unwrap();
        assert_eq!(after_move.playlist.cover_id.as_deref(), Some("pl-t2"));
        assert_eq!(
            after_move
                .tracks
                .iter()
                .map(|t| t.id.as_str())
                .collect::<Vec<_>>(),
            vec!["pl-t2", "pl-t1", "pl-t1"]
        );

        // Stale edit and invalid edit must NOT publish a Library notification.
        let stale_res = host
            .edit_music_playlist(FfiPlaylistEdit {
                id: Some(pl_id.clone()),
                version: Some(stale_ver),
                title: Some("Should Fail".into()),
                ..ffi_playlist_edit(FfiPlaylistAction::Rename)
            })
            .unwrap();
        assert!(stale_res.stale);
        assert!(stale_res.id.is_none());
        assert!(
            host.edit_music_playlist(FfiPlaylistEdit {
                id: Some(pl_id.clone()),
                version: Some(after_move.playlist.version.clone()),
                title: Some("   ".into()),
                ..ffi_playlist_edit(FfiPlaylistAction::Rename)
            })
            .is_err()
        );
        assert_eq!(host.library_snapshot().version, last_ver);

        // 4. Rename, Remove, and Delete each publish Library notifications.
        let renamed = host
            .edit_music_playlist(FfiPlaylistEdit {
                id: Some(pl_id.clone()),
                version: Some(after_move.playlist.version),
                title: Some("Late Drive".into()),
                ..ffi_playlist_edit(FfiPlaylistAction::Rename)
            })
            .unwrap();
        assert!(!renamed.stale);
        last_ver = recv_library(last_ver);

        let v = host
            .music_playlist_page(pl_id.clone(), 0, 10)
            .unwrap()
            .unwrap()
            .playlist
            .version;
        let removed = host
            .edit_music_playlist(FfiPlaylistEdit {
                id: Some(pl_id.clone()),
                version: Some(v),
                position: Some(1),
                ..ffi_playlist_edit(FfiPlaylistAction::Remove)
            })
            .unwrap();
        assert!(!removed.stale);
        last_ver = recv_library(last_ver);
        assert!(
            host.music_playlist_member(pl_id.clone(), t1.id.clone())
                .unwrap()
        );

        let v = host
            .music_playlist_page(pl_id.clone(), 0, 10)
            .unwrap()
            .unwrap()
            .playlist
            .version;
        let deleted = host
            .edit_music_playlist(FfiPlaylistEdit {
                id: Some(pl_id.clone()),
                version: Some(v),
                ..ffi_playlist_edit(FfiPlaylistAction::Delete)
            })
            .unwrap();
        assert!(!deleted.stale);
        assert_eq!(deleted.id.as_deref(), Some(pl_id.as_str()));
        let _ = recv_library(last_ver);
        assert!(host.music_playlist_page(pl_id, 0, 10).unwrap().is_none());
    }

    #[test]
    fn ffi_music_playlists_reopen_and_concurrent_stale_race() {
        let root = std::env::temp_dir().join(format!("vehicoule-ffi-pl-{}", Uuid::new_v4()));
        let data_dir = root.join("data");
        let cache_dir = root.join("cache");
        struct DirGuard(PathBuf);
        impl Drop for DirGuard {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }
        let _cleanup = DirGuard(root);

        let host = VehicouleHost::open(
            data_dir.to_string_lossy().into_owned(),
            cache_dir.to_string_lossy().into_owned(),
        )
        .expect("open host");
        let t1 = sample_ffi_item("reopen-t1", "Song One");
        let t2 = sample_ffi_item("reopen-t2", "Song Two");
        host.upsert_media_item(t1.clone()).unwrap();
        host.upsert_media_item(t2.clone()).unwrap();

        let pl_id = host
            .edit_music_playlist(FfiPlaylistEdit {
                title: Some("Persisted".into()),
                ..ffi_playlist_edit(FfiPlaylistAction::Create)
            })
            .unwrap()
            .id
            .unwrap();
        for tid in [&t1.id, &t2.id] {
            let v = host
                .music_playlist_page(pl_id.clone(), 0, 10)
                .unwrap()
                .unwrap()
                .playlist
                .version;
            host.edit_music_playlist(FfiPlaylistEdit {
                id: Some(pl_id.clone()),
                version: Some(v),
                track_id: Some(tid.clone()),
                ..ffi_playlist_edit(FfiPlaylistAction::Append)
            })
            .unwrap();
        }
        let saved_version = host
            .music_playlist_page(pl_id.clone(), 0, 10)
            .unwrap()
            .unwrap()
            .playlist
            .version;
        drop(host);

        // Re-open persistent host and run a synchronized concurrent stale race with saved_version.
        let reopened = VehicouleHost::open(
            data_dir.to_string_lossy().into_owned(),
            cache_dir.to_string_lossy().into_owned(),
        )
        .expect("reopen host");
        let page = reopened
            .music_playlist_page(pl_id.clone(), 0, 10)
            .unwrap()
            .expect("playlist persists across reopen");
        assert_eq!(page.playlist.title, "Persisted");
        assert_eq!(page.playlist.version, saved_version);
        assert_eq!(page.playlist.count, 2);

        let barrier = Arc::new(std::sync::Barrier::new(2));
        let h1 = {
            let host = Arc::clone(&reopened);
            let barrier = Arc::clone(&barrier);
            let id = pl_id.clone();
            let ver = saved_version.clone();
            std::thread::spawn(move || {
                barrier.wait();
                host.edit_music_playlist(FfiPlaylistEdit {
                    id: Some(id),
                    version: Some(ver),
                    title: Some("Thread One".into()),
                    ..ffi_playlist_edit(FfiPlaylistAction::Rename)
                })
                .unwrap()
            })
        };
        let h2 = {
            let host = Arc::clone(&reopened);
            let barrier = Arc::clone(&barrier);
            let id = pl_id.clone();
            let ver = saved_version;
            std::thread::spawn(move || {
                barrier.wait();
                host.edit_music_playlist(FfiPlaylistEdit {
                    id: Some(id),
                    version: Some(ver),
                    position: Some(0),
                    ..ffi_playlist_edit(FfiPlaylistAction::Remove)
                })
                .unwrap()
            })
        };

        let r1 = h1.join().unwrap();
        let r2 = h2.join().unwrap();
        assert_ne!(r1.stale, r2.stale);

        let after = reopened.music_playlist_page(pl_id, 0, 10).unwrap().unwrap();
        if !r1.stale {
            assert_eq!(after.playlist.title, "Thread One");
            assert_eq!(after.playlist.count, 2);
        } else {
            assert_eq!(after.playlist.title, "Persisted");
            assert_eq!(after.playlist.count, 1);
            assert_eq!(after.tracks[0].id, t2.id);
        }
    }

    #[test]
    fn ffi_local_folders_scan_notifications_copy_validation_and_tags() {
        let dir = TempDirGuard::new("ffi-local-folders-l7");
        let data = dir.path().join("data");
        let cache = dir.path().join("cache");
        let host = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        let import_dir = PathBuf::from(host.audio_import_directory().unwrap());
        std::fs::create_dir_all(&import_dir).unwrap();

        let (tx, rx) = mpsc::channel();
        host.attach_snapshot_observer(Box::new(LibraryObserver(tx)));
        let recv_library = |min_ver: u64| -> u64 {
            let deadline = std::time::Instant::now() + Duration::from_secs(3);
            loop {
                let remaining = deadline.saturating_duration_since(std::time::Instant::now());
                let ver = rx
                    .recv_timeout(remaining)
                    .expect("expected Library notification");
                if ver > min_ver {
                    return ver;
                }
            }
        };

        let mut last_ver = host.library_snapshot().version;

        // 1. track_folder emits once on creation, zero times on identical repeat.
        let folder = host
            .track_folder("content://tree/primary:Music".into(), "Music".into())
            .unwrap();
        last_ver = recv_library(last_ver);
        let repeat = host
            .track_folder("content://tree/primary:Music".into(), "Music".into())
            .unwrap();
        assert_eq!(repeat.id, folder.id);
        assert_eq!(host.library_snapshot().version, last_ver);

        // 2. Multi-file scan emits ZERO notifications during begin/touch/import (no per-file storm)
        //    and EXACTLY ONE Library notification on finish_folder_scan.
        let scan1 = host.begin_folder_scan(folder.id.clone()).unwrap();
        let mut digests = Vec::new();
        let mut ids = Vec::new();
        for i in 1..=5u32 {
            let digest = format!("{i:064x}");
            std::fs::write(import_dir.join(&digest), format!("audio-bytes-{i}")).unwrap();
            let track_id = host
                .import_folder_audio(
                    folder.id.clone(),
                    scan1.clone(),
                    format!("doc-{i}"),
                    format!("1000:{i}"),
                    digest.clone(),
                    FfiAudioTags {
                        title: format!("Folder Song {i}"),
                        artist: Some("Folder Artist".into()),
                        duration_ms: 90_000,
                        album: Some("Folder Album".into()),
                        album_artist: Some("Folder Band".into()),
                        disc_number: Some(1),
                        track_number: Some(i),
                        embedded_art: None,
                    },
                )
                .unwrap();
            digests.push(digest);
            ids.push(track_id);
        }
        // Still zero Library notifications before finish_folder_scan!
        assert_eq!(host.library_snapshot().version, last_ver);
        assert!(rx.try_recv().is_err());

        host.finish_folder_scan(folder.id.clone(), scan1.clone(), false, false)
            .unwrap();
        last_ver = recv_library(last_ver);
        assert!(rx.try_recv().is_err());

        // Stale finish_folder_scan is fenced into a no-op with ZERO notifications.
        host.finish_folder_scan(folder.id.clone(), scan1, true, true)
            .unwrap();
        assert_eq!(host.library_snapshot().version, last_ver);
        assert!(rx.try_recv().is_err());

        // Verify folder state, L5 album/artist tags, and track separation.
        let listed = host.local_folders(0, 10).unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].count, 5);
        assert!(!listed[0].revoked && !listed[0].failed);
        assert_eq!(
            host.local_tracks(Some(folder.id.clone()), 0, 10)
                .unwrap()
                .len(),
            5
        );
        assert!(host.local_tracks(None, 0, 10).unwrap().is_empty());
        assert!(
            host.local_track_member(Some(folder.id.clone()), ids[0].clone())
                .unwrap()
        );
        assert!(!host.local_track_member(None, ids[0].clone()).unwrap());

        let albums = host.music_directory(false, false, 0, 10).unwrap();
        assert_eq!(albums.len(), 1);
        assert_eq!(albums[0].title, "Folder Album");
        assert_eq!(
            host.music_detail(albums[0].id.clone(), 0, 10)
                .unwrap()
                .len(),
            5
        );

        // 3. Complete-copy validation on disk:
        //    - doc-1: valid non-empty copy -> touch returns true
        //    - doc-2: truncated to 0 bytes -> touch returns false, import fails
        //    - doc-3: deleted file -> touch returns false, import fails
        //    - doc-4: replaced with symlink -> touch returns false, import fails (unix)
        //    - doc-5: empty stamp -> touch returns false even though copy is intact
        std::fs::write(import_dir.join(&digests[1]), b"").unwrap();
        std::fs::remove_file(import_dir.join(&digests[2])).unwrap();
        #[cfg(unix)]
        {
            let outside = dir.path().join("outside-audio");
            std::fs::write(&outside, b"outside").unwrap();
            std::fs::remove_file(import_dir.join(&digests[3])).unwrap();
            std::os::unix::fs::symlink(&outside, import_dir.join(&digests[3])).unwrap();
        }

        let scan2 = host.begin_folder_scan(folder.id.clone()).unwrap();
        assert!(
            host.touch_folder_document(
                folder.id.clone(),
                scan2.clone(),
                "doc-1".into(),
                "1000:1".into(),
            )
            .unwrap()
        );
        assert!(
            !host
                .touch_folder_document(
                    folder.id.clone(),
                    scan2.clone(),
                    "doc-2".into(),
                    "1000:2".into(),
                )
                .unwrap()
        );
        assert!(
            !host
                .touch_folder_document(
                    folder.id.clone(),
                    scan2.clone(),
                    "doc-3".into(),
                    "1000:3".into(),
                )
                .unwrap()
        );
        #[cfg(unix)]
        assert!(
            !host
                .touch_folder_document(
                    folder.id.clone(),
                    scan2.clone(),
                    "doc-4".into(),
                    "1000:4".into(),
                )
                .unwrap()
        );
        assert!(
            !host
                .touch_folder_document(
                    folder.id.clone(),
                    scan2.clone(),
                    "doc-5".into(),
                    String::new(),
                )
                .unwrap()
        );

        let dummy_tags = FfiAudioTags {
            title: "Retry".into(),
            artist: None,
            duration_ms: 10_000,
            album: None,
            album_artist: None,
            disc_number: None,
            track_number: None,
            embedded_art: None,
        };
        for bad_digest in [
            digests[1].clone(),
            digests[2].clone(),
            format!("{}.part", &digests[0][..59]),
        ] {
            assert!(matches!(
                host.import_folder_audio(
                    folder.id.clone(),
                    scan2.clone(),
                    "doc-bad".into(),
                    "1:1".into(),
                    bad_digest,
                    dummy_tags.clone(),
                ),
                Err(FfiError::InvalidArgument { .. })
            ));
        }
        #[cfg(unix)]
        assert!(matches!(
            host.import_folder_audio(
                folder.id.clone(),
                scan2.clone(),
                "doc-sym".into(),
                "1:1".into(),
                digests[3].clone(),
                dummy_tags.clone(),
            ),
            Err(FfiError::InvalidArgument { .. })
        ));

        // Finish scan2 with failed = true -> keeps all 5 associations intact, emits 1 notification.
        host.finish_folder_scan(folder.id.clone(), scan2, false, true)
            .unwrap();
        last_ver = recv_library(last_ver);
        let after_fail = host.local_folder(folder.id.clone()).unwrap().unwrap();
        assert!(after_fail.failed && !after_fail.revoked);
        assert_eq!(after_fail.count, 5);

        // Like ids[0], update its title via a clean scan, verify LibrarySnapshot refreshes liked preview.
        host.set_liked(ids[0].clone(), true, 2000).unwrap();
        last_ver = recv_library(last_ver);
        let scan3 = host.begin_folder_scan(folder.id.clone()).unwrap();
        host.import_folder_audio(
            folder.id.clone(),
            scan3.clone(),
            "doc-1".into(),
            "2000:1".into(),
            digests[0].clone(),
            FfiAudioTags {
                title: "Folder Song 1 Remastered".into(),
                artist: Some("Folder Artist".into()),
                duration_ms: 90_000,
                album: Some("Folder Album".into()),
                album_artist: Some("Folder Band".into()),
                disc_number: Some(1),
                track_number: Some(1),
                embedded_art: None,
            },
        )
        .unwrap();
        assert_eq!(host.library_snapshot().version, last_ver);
        host.finish_folder_scan(folder.id.clone(), scan3, false, false)
            .unwrap();
        last_ver = recv_library(last_ver);
        assert_eq!(
            host.library_snapshot().liked_items[0].title,
            "Folder Song 1 Remastered"
        );
        // Unseen docs 2..5 were pruned from the folder but retained in None.
        assert_eq!(
            host.local_folder(folder.id.clone()).unwrap().unwrap().count,
            1
        );
        assert_eq!(host.local_tracks(None, 0, 10).unwrap().len(), 4);

        // 4. stop_folder notifies once on stop, zero times on repeat, and keeps ids[0] in None.
        assert!(host.stop_folder(folder.id.clone()).unwrap());
        last_ver = recv_library(last_ver);
        assert!(!host.stop_folder(folder.id.clone()).unwrap());
        assert_eq!(host.library_snapshot().version, last_ver);
        assert!(host.local_track_member(None, ids[0].clone()).unwrap());
        assert_eq!(host.local_tracks(None, 0, 10).unwrap().len(), 5);
    }

    #[test]
    fn ffi_local_folders_reopen_and_concurrent_scan_fencing() {
        let dir = TempDirGuard::new("ffi-local-folders-reopen");
        let data = dir.path().join("data");
        let cache = dir.path().join("cache");

        let host = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        let import_dir = PathBuf::from(host.audio_import_directory().unwrap());
        std::fs::create_dir_all(&import_dir).unwrap();

        let digest_a = format!("{:064x}", 0xau64);
        let digest_b = format!("{:064x}", 0xbu64);
        std::fs::write(import_dir.join(&digest_a), b"track-a").unwrap();
        std::fs::write(import_dir.join(&digest_b), b"track-b").unwrap();

        let folder = host
            .track_folder("content://tree/reopen".into(), "Reopen Folder".into())
            .unwrap();
        let stale_scan = host.begin_folder_scan(folder.id.clone()).unwrap();
        let fresh_scan = host.begin_folder_scan(folder.id.clone()).unwrap();

        let barrier = Arc::new(std::sync::Barrier::new(2));
        let t_stale = {
            let host = Arc::clone(&host);
            let fid = folder.id.clone();
            let scan = stale_scan;
            let digest = digest_a;
            let barrier = Arc::clone(&barrier);
            std::thread::spawn(move || {
                barrier.wait();
                let res = host.import_folder_audio(
                    fid.clone(),
                    scan.clone(),
                    "doc-stale".into(),
                    "1:1".into(),
                    digest,
                    FfiAudioTags {
                        title: "Stale".into(),
                        artist: None,
                        duration_ms: 30_000,
                        album: None,
                        album_artist: None,
                        disc_number: None,
                        track_number: None,
                        embedded_art: None,
                    },
                );
                host.finish_folder_scan(fid, scan, true, false).unwrap();
                res
            })
        };
        let t_fresh = {
            let host = Arc::clone(&host);
            let fid = folder.id.clone();
            let scan = fresh_scan;
            let digest = digest_b;
            let barrier = Arc::clone(&barrier);
            std::thread::spawn(move || {
                barrier.wait();
                let id = host
                    .import_folder_audio(
                        fid.clone(),
                        scan.clone(),
                        "doc-fresh".into(),
                        "2:2".into(),
                        digest,
                        FfiAudioTags {
                            title: "Fresh".into(),
                            artist: Some("Runner".into()),
                            duration_ms: 45_000,
                            album: None,
                            album_artist: None,
                            disc_number: None,
                            track_number: None,
                            embedded_art: None,
                        },
                    )
                    .unwrap();
                host.finish_folder_scan(fid, scan, false, false).unwrap();
                id
            })
        };

        assert!(matches!(t_stale.join().unwrap(), Err(FfiError::Cancelled)));
        let fresh_id = t_fresh.join().unwrap();
        drop(host);

        // Reopen persistent host and confirm exact committed state survived restart.
        let reopened = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        let persisted = reopened.local_folder(folder.id.clone()).unwrap().unwrap();
        assert_eq!(persisted.title, "Reopen Folder");
        assert_eq!(persisted.count, 1);
        assert!(!persisted.revoked && !persisted.failed);
        assert!(
            reopened
                .local_track_member(Some(folder.id.clone()), fresh_id.clone())
                .unwrap()
        );
        assert!(!reopened.local_track_member(None, fresh_id).unwrap());
    }

    #[test]
    fn ffi_offline_downloads_cross_universe_snapshots_and_import_protection() {
        let dir = TempDirGuard::new("ffi-offline-l8");
        let data = dir.path().join("data");
        let cache = dir.path().join("cache");

        let host = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        let downloads_dir = data.join("downloads");
        let import_dir = PathBuf::from(host.audio_import_directory().unwrap());
        std::fs::create_dir_all(&import_dir).unwrap();

        // Pagination bounds validation (`1..=100`).
        for limit in [0, 101] {
            assert!(matches!(
                host.offline_page(false, 0, limit),
                Err(FfiError::InvalidArgument { .. })
            ));
            assert!(matches!(
                host.offline_page(true, 0, limit),
                Err(FfiError::InvalidArgument { .. })
            ));
        }

        let (tx, rx) = mpsc::channel();
        host.attach_snapshot_observer(Box::new(LibraryObserver(tx)));
        let wait_for_version = |target: u64| {
            let deadline = std::time::Instant::now() + Duration::from_secs(3);
            loop {
                let ver = rx
                    .recv_timeout(deadline.saturating_duration_since(std::time::Instant::now()))
                    .expect("expected Library snapshot notification");
                if ver >= target {
                    return ver;
                }
            }
        };

        // Import an audio track into `downloads/imports/`.
        let import_digest = "e".repeat(64);
        let import_path = import_dir.join(&import_digest);
        std::fs::write(&import_path, b"precious-imported-audio").unwrap();
        let imported_id = host
            .import_audio(
                import_digest,
                FfiAudioTags {
                    title: "Imported".into(),
                    artist: Some("Local".into()),
                    duration_ms: 40_000,
                    album: None,
                    album_artist: None,
                    disc_number: None,
                    track_number: None,
                    embedded_art: None,
                },
            )
            .unwrap();

        // Seed Music Track, Music Album, Video Movie, and Books Comic.
        let music_track = sample_ffi_item("l8-track", "Offline Song");
        host.upsert_media_item(music_track.clone()).unwrap();
        host.set_liked("l8-track".into(), true, 100).unwrap();

        let mut music_album = sample_ffi_item("l8-album", "Offline Album");
        music_album.kind = FfiMediaKind::Album;
        host.upsert_media_item(music_album).unwrap();

        let mut video_movie = sample_ffi_item("l8-video", "Offline Movie");
        video_movie.universe = FfiUniverse::Video;
        video_movie.kind = FfiMediaKind::Movie;
        host.upsert_media_item(video_movie).unwrap();

        let mut book_comic = sample_ffi_item("l8-book", "Offline Comic");
        book_comic.universe = FfiUniverse::Books;
        book_comic.kind = FfiMediaKind::Comic;
        host.upsert_media_item(book_comic).unwrap();
        let mut last_ver = wait_for_version(host.library_snapshot().version);

        let seed_dl = |id: &str,
                       media_id: &str,
                       path: &Path,
                       bytes: Option<&[u8]>,
                       status: vehicoule_core::DownloadStatus,
                       updated_at_ms: i64| {
            let len = if let Some(data) = bytes {
                std::fs::write(path, data).unwrap();
                data.len() as u64
            } else {
                0
            };
            host.store
                .upsert_download(&vehicoule_core::DownloadRecord {
                    id: id.into(),
                    media_id: MediaId(media_id.into()),
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: format!("prov-{id}"),
                    source_url: "https://example.invalid/secret".into(),
                    local_path: path.to_string_lossy().to_string(),
                    total_bytes: Some(len.max(64)),
                    downloaded_bytes: len,
                    etag: None,
                    last_modified: None,
                    sha256: None,
                    status,
                    error_code: None,
                    updated_at_ms,
                })
                .unwrap();
        };

        let track_file = downloads_dir.join("l8-track.audio");
        let album_file = downloads_dir.join("l8-album.audio");
        let video_file = downloads_dir.join("l8-video.mp4");
        let book_file = downloads_dir.join("l8-book.cbz");
        let part_file = downloads_dir.join("l8-broken.audio.part");
        let truncated_file = downloads_dir.join("l8-trunc.audio");

        seed_dl(
            "dl-track",
            "l8-track",
            &track_file,
            Some(&[1u8; 256]),
            vehicoule_core::DownloadStatus::Completed,
            400,
        );
        seed_dl(
            "dl-album",
            "l8-album",
            &album_file,
            Some(&[2u8; 128]),
            vehicoule_core::DownloadStatus::Completed,
            300,
        );
        seed_dl(
            "dl-video",
            "l8-video",
            &video_file,
            Some(&[3u8; 512]),
            vehicoule_core::DownloadStatus::Completed,
            200,
        );
        seed_dl(
            "dl-book",
            "l8-book",
            &book_file,
            Some(&[4u8; 384]),
            vehicoule_core::DownloadStatus::Completed,
            100,
        );
        // Broken completed records: `.part`, truncated, and rogue `downloads/imports/` pointer.
        seed_dl(
            "dl-part",
            "l8-track",
            &part_file,
            Some(&[5u8; 64]),
            vehicoule_core::DownloadStatus::Completed,
            500,
        );
        seed_dl(
            "dl-trunc",
            "l8-track",
            &truncated_file,
            Some(&[6u8; 100]),
            vehicoule_core::DownloadStatus::Completed,
            510,
        );
        std::fs::write(&truncated_file, b"short").unwrap();
        seed_dl(
            "dl-import-rogue",
            &imported_id,
            &import_path,
            None,
            vehicoule_core::DownloadStatus::Completed,
            520,
        );

        // Verified copies include all three universes in deterministic order; only Music Track is playable.
        let copies = host.offline_page(false, 0, 10).unwrap();
        assert_eq!(
            copies.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            vec!["dl-track", "dl-album", "dl-video", "dl-book"]
        );
        assert!(copies[0].playable && copies[0].item.universe == FfiUniverse::Music);
        assert!(!copies[1].playable && copies[1].item.kind == FfiMediaKind::Album);
        assert!(!copies[2].playable && copies[2].item.universe == FfiUniverse::Video);
        assert!(!copies[3].playable && copies[3].item.universe == FfiUniverse::Books);
        assert_eq!(copies[0].reclaimable_bytes, 256);

        // `offline_member` returns true ONLY for verified playable Music Track copy.
        assert!(
            host.offline_member("dl-track".into(), "l8-track".into())
                .unwrap()
        );
        assert!(
            !host
                .offline_member("dl-track".into(), "l8-video".into())
                .unwrap()
        );
        assert!(
            !host
                .offline_member("dl-album".into(), "l8-album".into())
                .unwrap()
        );
        assert!(
            !host
                .offline_member("dl-video".into(), "l8-video".into())
                .unwrap()
        );
        assert!(
            !host
                .offline_member("dl-book".into(), "l8-book".into())
                .unwrap()
        );
        assert!(
            !host
                .offline_member("dl-part".into(), "l8-track".into())
                .unwrap()
        );
        assert!(
            !host
                .offline_member("dl-trunc".into(), "l8-track".into())
                .unwrap()
        );
        assert!(
            !host
                .offline_member("dl-import-rogue".into(), imported_id.clone())
                .unwrap()
        );

        // Transfers page contains the 3 broken records; rogue import has reclaimable_bytes == 0.
        let transfers = host.offline_page(true, 0, 10).unwrap();
        assert_eq!(
            transfers.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            vec!["dl-import-rogue", "dl-trunc", "dl-part"]
        );
        assert_eq!(transfers[0].reclaimable_bytes, 0);
        assert!(transfers[0].can_remove);

        // Removing the rogue import download record MUST keep the imported file intact and bump Library version.
        assert!(
            host.manage_download(
                "dl-import-rogue".into(),
                transfers[0].version.clone(),
                FfiOfflineAction::Remove,
            )
            .unwrap()
        );
        let after_rogue = host.library_snapshot().version;
        assert!(after_rogue > last_ver);
        last_ver = wait_for_version(after_rogue);
        assert!(import_path.exists());
        assert_eq!(
            std::fs::read(&import_path).unwrap(),
            b"precious-imported-audio"
        );

        // Stale version MUST be rejected without bumping Library revision.
        assert!(
            !host
                .manage_download(
                    "dl-track".into(),
                    "stale-opaque-version".into(),
                    FfiOfflineAction::Remove,
                )
                .unwrap()
        );
        assert_eq!(host.library_snapshot().version, last_ver);
        assert!(track_file.exists());

        // Valid Remove deletes the offline copy, preserves saved media + like, and bumps Library revision.
        assert!(
            host.manage_download(
                "dl-track".into(),
                copies[0].version.clone(),
                FfiOfflineAction::Remove,
            )
            .unwrap()
        );
        let after_remove = host.library_snapshot().version;
        assert!(after_remove > last_ver);
        last_ver = wait_for_version(after_remove);
        assert!(!track_file.exists());
        let preserved = host.get_media_item("l8-track".into()).unwrap().unwrap();
        assert!(preserved.liked);
        assert!(
            !host
                .offline_member("dl-track".into(), "l8-track".into())
                .unwrap()
        );

        // Activating/deactivating a signed plugin updates `can_retry` and publishes a Library revision.
        let catalog = catalog_dir();
        let wasm_path = catalog_plugin_wasm_path(&catalog, "org.vehicoule.ytm");
        if wasm_path.exists() {
            let saved_dl_id = vehicoule_core::downloads::saved_track_download_id(
                &MediaId("l8-track".into()),
                "org.vehicoule.ytm",
                "ytm-song-1",
            );
            host.store
                .attach_provider_ref(&vehicoule_core::ProviderRef {
                    media_id: MediaId("l8-track".into()),
                    plugin_id: "org.vehicoule.ytm".into(),
                    role: vehicoule_core::RefRole::Playback,
                    provider_item_id: "ytm-song-1".into(),
                    pinned_by_user: false,
                    extra_json: None,
                    updated_at_ms: 900,
                })
                .unwrap();
            let (expected_final, _) = host.downloads.paths_for(
                &saved_dl_id,
                &vehicoule_core::downloads::saved_track_file_name(&saved_dl_id),
            );
            host.store
                .upsert_download(&vehicoule_core::DownloadRecord {
                    id: saved_dl_id.clone(),
                    media_id: MediaId("l8-track".into()),
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: "ytm-song-1".into(),
                    source_url: "https://example.invalid/secret".into(),
                    local_path: expected_final.to_string_lossy().to_string(),
                    total_bytes: Some(128),
                    downloaded_bytes: 0,
                    etag: None,
                    last_modified: None,
                    sha256: None,
                    status: vehicoule_core::DownloadStatus::Failed,
                    error_code: Some("egress_error".into()),
                    updated_at_ms: 900,
                })
                .unwrap();

            let before_activate = host
                .offline_page(true, 0, 10)
                .unwrap()
                .into_iter()
                .find(|e| e.id == saved_dl_id)
                .unwrap();
            assert!(!before_activate.can_retry);

            host.activate_signed_plugin(
                &[&std::fs::read(catalog.join("keys.json")).unwrap()],
                &std::fs::read(catalog.join("index.json")).unwrap(),
                catalog_valid_now(&catalog),
                "org.vehicoule.ytm",
                &std::fs::read(&wasm_path).unwrap(),
            )
            .unwrap();
            let after_act_ver = host.library_snapshot().version;
            assert!(after_act_ver > last_ver);
            last_ver = wait_for_version(after_act_ver);
            let after_activate = host
                .offline_page(true, 0, 10)
                .unwrap()
                .into_iter()
                .find(|e| e.id == saved_dl_id)
                .unwrap();
            assert!(after_activate.can_retry);

            host.deactivate_plugin("org.vehicoule.ytm".into());
            let after_deact_ver = host.library_snapshot().version;
            assert!(after_deact_ver > last_ver);
            last_ver = wait_for_version(after_deact_ver);
            let after_deactivate = host
                .offline_page(true, 0, 10)
                .unwrap()
                .into_iter()
                .find(|e| e.id == saved_dl_id)
                .unwrap();
            assert!(!after_deactivate.can_retry);
        }

        // Verify persisted state across reopen.
        let _ = last_ver;
        drop(host);
        let reopened = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        assert_eq!(
            reopened
                .offline_page(false, 0, 10)
                .unwrap()
                .iter()
                .map(|e| e.id.as_str())
                .collect::<Vec<_>>(),
            vec!["dl-album", "dl-video", "dl-book"]
        );
        assert!(import_path.exists());
    }

    #[test]
    fn ffi_playback_does_not_treat_part_or_truncated_download_as_playable() {
        let dir = TempDirGuard::new("ffi-offline-playback-reject");
        let data = dir.path().join("data");
        let cache = dir.path().join("cache");
        let host = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        let downloads_dir = data.join("downloads");

        let track = sample_ffi_item("bad-dl-track", "Broken Download");
        host.upsert_media_item(track).unwrap();

        let part_path = downloads_dir.join("broken.audio.part");
        std::fs::write(&part_path, b"partial-bytes").unwrap();
        host.store
            .upsert_download(&vehicoule_core::DownloadRecord {
                id: "dl-part-only".into(),
                media_id: MediaId("bad-dl-track".into()),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-bad".into(),
                source_url: "https://example.invalid/audio".into(),
                local_path: part_path.to_string_lossy().to_string(),
                total_bytes: Some(13),
                downloaded_bytes: 13,
                etag: None,
                last_modified: None,
                sha256: None,
                status: vehicoule_core::DownloadStatus::Completed,
                error_code: None,
                updated_at_ms: 100,
            })
            .unwrap();

        host.playback_set_queue(vec!["bad-dl-track".into()], 0)
            .unwrap();
        let deadline = std::time::Instant::now() + Duration::from_secs(3);
        loop {
            let snap = host.player_snapshot();
            if matches!(snap.state, FfiPlaybackState::Error) {
                break;
            }
            assert!(
                !matches!(snap.state, FfiPlaybackState::Playing),
                "broken .part download must never play"
            );
            assert!(
                std::time::Instant::now() < deadline,
                "timed out waiting for playback error; last state: {:?}",
                snap.state
            );
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    #[test]
    fn l8_download_on_change_and_plugin_eligibility_avoid_eager_rereads_and_stay_fresh() {
        let dir = TempDirGuard::new("ffi-l8-lazy-invalidation");
        let data = dir.path().join("data");
        let cache = dir.path().join("cache");
        let host = VehicouleHost::open(
            data.to_str().unwrap().into(),
            cache.to_str().unwrap().into(),
        )
        .unwrap();
        let downloads_dir = data.join("downloads");

        let track = sample_ffi_item("l8-lazy-track", "Original Title");
        host.upsert_media_item(track.clone()).unwrap();
        host.set_liked("l8-lazy-track".into(), true, 100).unwrap();

        let mut book = sample_ffi_item("l8-lazy-book", "Original Book");
        book.universe = FfiUniverse::Books;
        book.kind = FfiMediaKind::Book;
        host.upsert_media_item(book).unwrap();

        let music_file = downloads_dir.join("l8-lazy-music.audio");
        let book_file = downloads_dir.join("l8-lazy-book.cbz");
        std::fs::write(&music_file, [1u8; 64]).unwrap();
        std::fs::write(&book_file, [2u8; 64]).unwrap();

        let seed_dl = |id: &str, media_id: &str, path: &Path, updated_at_ms: i64| {
            host.store
                .upsert_download(&vehicoule_core::DownloadRecord {
                    id: id.into(),
                    media_id: MediaId(media_id.into()),
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: format!("prov-{id}"),
                    source_url: "https://example.invalid/media".into(),
                    local_path: path.to_string_lossy().to_string(),
                    total_bytes: Some(64),
                    downloaded_bytes: 64,
                    etag: None,
                    last_modified: None,
                    sha256: None,
                    status: vehicoule_core::DownloadStatus::Completed,
                    error_code: None,
                    updated_at_ms,
                })
                .unwrap();
        };
        seed_dl("dl-lazy-music", "l8-lazy-track", &music_file, 200);
        seed_dl("dl-lazy-book", "l8-lazy-book", &book_file, 210);

        let initial = host.refresh_library(FfiUniverse::Music).unwrap();
        assert_eq!(initial.universe, FfiUniverse::Music);
        assert_eq!(initial.liked_items.len(), 1);
        assert_eq!(initial.liked_items[0].title, "Original Title");
        assert_eq!(initial.downloads.len(), 1);
        assert_eq!(initial.downloads[0].id, "dl-lazy-music");

        let (obs_tx, obs_rx) = mpsc::channel();
        host.attach_snapshot_observer(Box::new(LibraryObserver(obs_tx)));
        let wait_for_version = |target: u64| -> u64 {
            let deadline = std::time::Instant::now() + Duration::from_secs(3);
            loop {
                let rem = deadline.saturating_duration_since(std::time::Instant::now());
                let v = obs_rx
                    .recv_timeout(rem)
                    .expect("expected Library observer revision");
                if v >= target {
                    return v;
                }
            }
        };

        // Bypass host snapshot refresh to write a marker title directly into SQLite:
        // if `on_change` or plugin eligibility eagerly ran `refresh_active_library`,
        // `liked_items[0].title` would change from "Original Title" to "Direct DB Edit".
        let mut direct_edit = track;
        direct_edit.title = "Direct DB Edit".into();
        direct_edit.liked = true;
        direct_edit.liked_at_ms = Some(100);
        direct_edit.updated_at_ms = 300;
        host.store.upsert_media_item(&direct_edit.into()).unwrap();

        let copies = host.offline_page(false, 0, 10).unwrap();
        let music_copy = copies.iter().find(|e| e.id == "dl-lazy-music").unwrap();
        assert!(
            host.manage_download(
                "dl-lazy-music".into(),
                music_copy.version.clone(),
                FfiOfflineAction::Remove,
            )
            .unwrap()
        );

        // At transition time, revision bumped and observer notified, but raw watch snapshot
        // still holds the pre-transition downloads (zero SQLite read at transition).
        let raw_after_transition = host.snapshots.library_snapshot();
        assert!(raw_after_transition.version > initial.version);
        assert_eq!(raw_after_transition.downloads.len(), 1);
        let observed_after_remove = wait_for_version(raw_after_transition.version);
        assert_eq!(observed_after_remove, raw_after_transition.version);

        // Explicit `host.library_snapshot()` lazily refreshes ONLY downloads for Music,
        // keeps cached likes untouched, and emits no extra revision bump.
        let lazy = host.library_snapshot();
        assert_eq!(lazy.universe, FfiUniverse::Music);
        assert_eq!(lazy.version, observed_after_remove);
        assert_eq!(lazy.liked_items[0].title, "Original Title");
        assert!(lazy.downloads.is_empty());
        assert!(
            obs_rx.recv_timeout(Duration::from_millis(50)).is_err(),
            "lazy library_snapshot must not emit spurious observer notifications"
        );

        // Write a bypassed download row directly to SQLite without invalidation to verify
        // repeat `library_snapshot()` calls and plugin eligibility changes do not reread downloads.
        let ghost_file = downloads_dir.join("l8-ghost.audio");
        std::fs::write(&ghost_file, [3u8; 64]).unwrap();
        seed_dl("dl-ghost", "l8-lazy-track", &ghost_file, 400);
        let repeat = host.library_snapshot();
        assert_eq!(repeat.version, observed_after_remove);
        assert!(repeat.downloads.is_empty());

        let catalog = catalog_dir();
        let wasm_path = catalog_plugin_wasm_path(&catalog, "org.vehicoule.ytm");
        if wasm_path.exists() {
            host.activate_signed_plugin(
                &[&std::fs::read(catalog.join("keys.json")).unwrap()],
                &std::fs::read(catalog.join("index.json")).unwrap(),
                catalog_valid_now(&catalog),
                "org.vehicoule.ytm",
                &std::fs::read(&wasm_path).unwrap(),
            )
            .unwrap();
            let after_act = host.library_snapshot();
            assert!(after_act.version > observed_after_remove);
            assert_eq!(wait_for_version(after_act.version), after_act.version);
            assert_eq!(after_act.liked_items[0].title, "Original Title");
            assert!(after_act.downloads.is_empty());

            host.deactivate_plugin("org.vehicoule.ytm".into());
            let after_deact = host.library_snapshot();
            assert!(after_deact.version > after_act.version);
            assert_eq!(wait_for_version(after_deact.version), after_deact.version);
            assert_eq!(after_deact.liked_items[0].title, "Original Title");
            assert!(after_deact.downloads.is_empty());
        }

        // Switching to Books refreshes full Books snapshot, and Books download removal lazily
        // updates Books downloads without leaking Music downloads.
        let books_snap = host.refresh_library(FfiUniverse::Books).unwrap();
        assert_eq!(books_snap.universe, FfiUniverse::Books);
        assert_eq!(books_snap.downloads.len(), 1);
        assert_eq!(books_snap.downloads[0].id, "dl-lazy-book");

        let book_copy = host
            .offline_page(false, 0, 10)
            .unwrap()
            .into_iter()
            .find(|e| e.id == "dl-lazy-book")
            .unwrap();
        assert!(
            host.manage_download(
                "dl-lazy-book".into(),
                book_copy.version,
                FfiOfflineAction::Remove,
            )
            .unwrap()
        );
        let books_after = host.library_snapshot();
        assert_eq!(books_after.universe, FfiUniverse::Books);
        assert!(books_after.version > books_snap.version);
        assert!(books_after.downloads.is_empty());
        assert_eq!(wait_for_version(books_after.version), books_after.version);
    }

    #[test]
    fn app_settings_persist_across_host_reopen() {
        let dir = std::env::temp_dir().join(format!("vehicoule-ffi-settings-{}", Uuid::new_v4()));
        let data = dir.join("data");
        let cache = dir.join("cache");
        std::fs::create_dir_all(&data).unwrap();
        std::fs::create_dir_all(&cache).unwrap();

        {
            let host = VehicouleHost::open(
                data.to_string_lossy().into_owned(),
                cache.to_string_lossy().into_owned(),
            )
            .unwrap();
            assert_eq!(
                host.app_settings().unwrap(),
                FfiAppSettings {
                    theme: FfiAppTheme::System,
                    language: FfiAppLanguage::System,
                }
            );
            let updated = host
                .set_app_settings(FfiAppSettings {
                    theme: FfiAppTheme::Graphite,
                    language: FfiAppLanguage::Fr,
                })
                .unwrap();
            assert_eq!(updated.theme, FfiAppTheme::Graphite);
            assert_eq!(updated.language, FfiAppLanguage::Fr);
        }

        {
            let reopened = VehicouleHost::open(
                data.to_string_lossy().into_owned(),
                cache.to_string_lossy().into_owned(),
            )
            .unwrap();
            assert_eq!(
                reopened.app_settings().unwrap(),
                FfiAppSettings {
                    theme: FfiAppTheme::Graphite,
                    language: FfiAppLanguage::Fr,
                }
            );
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    struct LocalCatalogServer {
        base_url: String,
        request_count: Arc<std::sync::atomic::AtomicUsize>,
        corrupt_wasm: Arc<std::sync::atomic::AtomicBool>,
        shutdown: Option<tokio::sync::oneshot::Sender<()>>,
        thread: Option<std::thread::JoinHandle<()>>,
    }

    impl LocalCatalogServer {
        fn start(catalog_dir: PathBuf) -> Self {
            use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
            use tokio::io::{AsyncReadExt, AsyncWriteExt};

            let request_count = Arc::new(AtomicUsize::new(0));
            let corrupt_wasm = Arc::new(AtomicBool::new(false));
            let count_bg = Arc::clone(&request_count);
            let corrupt_bg = Arc::clone(&corrupt_wasm);
            let (addr_tx, addr_rx) = std::sync::mpsc::channel();
            let (stop_tx, mut stop_rx) = tokio::sync::oneshot::channel::<()>();

            let thread = std::thread::spawn(move || {
                let rt = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                    .unwrap();
                rt.block_on(async move {
                    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
                    let addr = listener.local_addr().unwrap();
                    addr_tx.send(addr).unwrap();
                    loop {
                        tokio::select! {
                            _ = &mut stop_rx => break,
                            accepted = listener.accept() => {
                                let Ok((mut sock, _)) = accepted else { break };
                                let dir = catalog_dir.clone();
                                let count = Arc::clone(&count_bg);
                                let corrupt = Arc::clone(&corrupt_bg);
                                tokio::spawn(async move {
                                    let mut buf = vec![0u8; 4096];
                                    let n = sock.read(&mut buf).await.unwrap_or(0);
                                    if n == 0 {
                                        return;
                                    }
                                    count.fetch_add(1, Ordering::SeqCst);
                                    let req = String::from_utf8_lossy(&buf[..n]);
                                    let path = req
                                        .lines()
                                        .next()
                                        .and_then(|line| line.split_whitespace().nth(1))
                                        .unwrap_or("/");
                                    let rel = path.trim_start_matches('/');
                                    let file_path = dir.join(rel);
                                    if let Ok(mut body) = std::fs::read(&file_path) {
                                        if rel.ends_with(".wasm") && corrupt.load(Ordering::SeqCst) {
                                            body[0] ^= 0xff;
                                        }
                                        let header = format!(
                                            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                                            body.len()
                                        );
                                        let _ = sock.write_all(header.as_bytes()).await;
                                        let _ = sock.write_all(&body).await;
                                    } else {
                                        let _ = sock
                                            .write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                                            .await;
                                    }
                                });
                            }
                        }
                    }
                });
            });

            let addr = addr_rx.recv().unwrap();
            Self {
                base_url: format!("http://{addr}"),
                request_count,
                corrupt_wasm,
                shutdown: Some(stop_tx),
                thread: Some(thread),
            }
        }

        fn fetcher(&self) -> CatalogFetcher {
            let egress = vehicoule_egress::EgressClient::new_for_loopback_tests(
                vehicoule_egress::HostAllowlist::parse(&["example.com"]).unwrap(),
            );
            CatalogFetcher::with_egress(self.base_url.clone(), egress)
        }

        fn requests(&self) -> usize {
            self.request_count.load(std::sync::atomic::Ordering::SeqCst)
        }

        fn set_corrupt_wasm(&self, corrupt: bool) {
            self.corrupt_wasm
                .store(corrupt, std::sync::atomic::Ordering::SeqCst);
        }

        fn stop(&mut self) {
            if let Some(tx) = self.shutdown.take() {
                let _ = tx.send(());
            }
            if let Some(handle) = self.thread.take() {
                let _ = handle.join();
            }
        }
    }

    impl Drop for LocalCatalogServer {
        fn drop(&mut self) {
            self.stop();
        }
    }

    fn real_catalog_dir() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../vehicoule-plugins/catalog")
    }

    fn configure_test_catalog(host: &VehicouleHost, fetcher: CatalogFetcher) {
        *host.test_catalog_fetcher.lock().unwrap() = Some(fetcher);
        *host.test_clock.lock().unwrap() = Some(catalog_valid_now(&real_catalog_dir()));
    }

    #[test]
    fn first_run_not_now_makes_zero_network_calls_and_persists_across_reopen() {
        let dir = std::env::temp_dir().join(format!("vehicoule-m32-notnow-{}", Uuid::new_v4()));
        let data = dir.join("data");
        let cache = dir.join("cache");
        let server = LocalCatalogServer::start(real_catalog_dir());

        {
            let host = VehicouleHost::open(
                data.to_string_lossy().into_owned(),
                cache.to_string_lossy().into_owned(),
            )
            .unwrap();
            configure_test_catalog(&host, server.fetcher());

            let initial = host.plugin_catalog_state().unwrap();
            assert!(!initial.first_run_complete);
            assert!(initial.plugins.is_empty());
            assert_eq!(initial.pending_update_count, 0);
            assert_eq!(initial.default_catalog_url, DEFAULT_CATALOG_URL);
            assert_eq!(server.requests(), 0);

            let after = host.complete_first_run(false).unwrap();
            assert!(after.first_run_complete);
            assert!(after.plugins.is_empty());
            assert_eq!(server.requests(), 0, "Not now must make zero network calls");
        }

        {
            let reopened = VehicouleHost::open(
                data.to_string_lossy().into_owned(),
                cache.to_string_lossy().into_owned(),
            )
            .unwrap();
            let state = reopened.plugin_catalog_state().unwrap();
            assert!(state.first_run_complete);
            assert!(state.plugins.is_empty());
            assert_eq!(server.requests(), 0);
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn first_run_install_all_persists_reactivates_offline_toggles_uninstalls_and_gcs_orphans() {
        let dir = std::env::temp_dir().join(format!("vehicoule-m32-install-{}", Uuid::new_v4()));
        let data = dir.join("data");
        let cache = dir.join("cache");
        let mut server = LocalCatalogServer::start(real_catalog_dir());

        // 1. First-run "Install all" installs, persists, and activates both real signed plugins.
        {
            let host = VehicouleHost::open(
                data.to_string_lossy().into_owned(),
                cache.to_string_lossy().into_owned(),
            )
            .unwrap();
            configure_test_catalog(&host, server.fetcher());

            let state = host.complete_first_run(true).unwrap();
            assert!(state.first_run_complete);
            assert_eq!(state.catalog_url.as_deref(), Some(DEFAULT_CATALOG_URL));
            assert_eq!(state.plugins.len(), 2);
            assert!(state.plugins.iter().all(|p| p.enabled && p.active));
            assert_eq!(host.plugin_count(), 2);
        }

        // Stop the catalog server completely to prove zero-network offline reactivation.
        server.stop();

        // 2. Cold restart offline: both plugins reactivate automatically after re-verifying signatures & digests.
        {
            let host = VehicouleHost::open(
                data.to_string_lossy().into_owned(),
                cache.to_string_lossy().into_owned(),
            )
            .unwrap();
            assert_eq!(host.plugin_count(), 2);
            let state = host.plugin_catalog_state().unwrap();
            assert!(state.first_run_complete);
            assert_eq!(state.plugins.len(), 2);
            assert!(state.plugins.iter().all(|p| p.enabled && p.active));

            // Disable ytm offline.
            let disabled = host
                .set_plugin_enabled("org.vehicoule.ytm".into(), false)
                .unwrap();
            assert!(!disabled.plugin.enabled);
            assert!(!disabled.plugin.active);
            assert_eq!(host.plugin_count(), 1);
        }

        // 3. Restart offline: lrclib stays active, ytm stays installed & disabled.
        let orphan_wasm = data
            .join("plugins")
            .join(format!("{}.wasm", "0".repeat(64)));
        let orphan_tmp = data.join("plugins").join("stale.tmp");
        std::fs::write(&orphan_wasm, b"orphan").unwrap();
        std::fs::write(&orphan_tmp, b"tmp").unwrap();

        {
            let host = VehicouleHost::open(
                data.to_string_lossy().into_owned(),
                cache.to_string_lossy().into_owned(),
            )
            .unwrap();
            assert_eq!(host.plugin_count(), 1);
            assert!(!orphan_wasm.exists(), "startup GC must remove orphan .wasm");
            assert!(!orphan_tmp.exists(), "startup GC must remove stale .tmp");

            let state = host.plugin_catalog_state().unwrap();
            let ytm = state
                .plugins
                .iter()
                .find(|p| p.id == "org.vehicoule.ytm")
                .unwrap();
            assert!(!ytm.enabled && !ytm.active);

            // Re-enable ytm offline (cryptographic reactivation).
            let reenabled = host
                .set_plugin_enabled("org.vehicoule.ytm".into(), true)
                .unwrap();
            assert!(reenabled.plugin.enabled && reenabled.plugin.active);
            assert_eq!(host.plugin_count(), 2);

            // Uninstall lrclib and verify its `.wasm` file is deleted from disk.
            let lrclib_sha = host
                .store
                .get_installed_plugin("org.vehicoule.lrclib")
                .unwrap()
                .unwrap()
                .sha256;
            let lrclib_wasm_path = data.join("plugins").join(format!("{lrclib_sha}.wasm"));
            assert!(lrclib_wasm_path.exists());

            let after_uninstall = host
                .uninstall_plugin("org.vehicoule.lrclib".into())
                .unwrap();
            assert_eq!(after_uninstall.plugins.len(), 1);
            assert_eq!(host.plugin_count(), 1);
            assert!(
                !lrclib_wasm_path.exists(),
                "uninstall must remove unreferenced .wasm"
            );
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn catalog_source_check_install_update_dismiss_and_offline_safety() {
        let dir = std::env::temp_dir().join(format!("vehicoule-m32-catalog-{}", Uuid::new_v4()));
        let data = dir.join("data");
        let cache = dir.join("cache");
        let mut server = LocalCatalogServer::start(real_catalog_dir());

        {
            let host = VehicouleHost::open(
                data.to_string_lossy().into_owned(),
                cache.to_string_lossy().into_owned(),
            )
            .unwrap();
            configure_test_catalog(&host, server.fetcher());

            // Invalid catalog URLs are rejected with InvalidArgument.
            for bad in [
                "http://example.org/catalog",
                "https://127.0.0.1/catalog",
                "https://example.org/catalog?x=1",
                "https://example.org/catalog#frag",
            ] {
                let err = host.set_catalog_source(Some(bad.into())).unwrap_err();
                assert!(
                    matches!(err, FfiError::InvalidArgument { .. }),
                    "expected InvalidArgument for {bad}, got {err:?}"
                );
            }

            // Valid HTTPS catalog URL normalizes trailing slash and resets on None.
            let custom = host
                .set_catalog_source(Some("https://plugins.example.org/catalog/".into()))
                .unwrap();
            assert_eq!(
                custom.catalog_url.as_deref(),
                Some("https://plugins.example.org/catalog")
            );
            let reset = host.set_catalog_source(None).unwrap();
            assert_eq!(reset.catalog_url, None);

            // Turning the catalog source off MUST fail closed in Rust with zero network calls.
            let denied_check = host.check_catalog_updates().unwrap_err();
            assert!(
                matches!(denied_check, FfiError::PolicyDenied { .. }),
                "expected PolicyDenied when catalog source is off, got {denied_check:?}"
            );
            let denied_install = host
                .install_catalog_plugin("org.vehicoule.lrclib".into())
                .unwrap_err();
            assert!(
                matches!(denied_install, FfiError::PolicyDenied { .. }),
                "expected PolicyDenied for install when catalog source is off, got {denied_install:?}"
            );
            assert_eq!(
                server.requests(),
                0,
                "disabled catalog source must make zero network calls"
            );

            // Opt into the official catalog source before checking/installing.
            let enabled = host
                .set_catalog_source(Some(DEFAULT_CATALOG_URL.into()))
                .unwrap();
            assert_eq!(enabled.catalog_url.as_deref(), Some(DEFAULT_CATALOG_URL));

            // Check catalog before installing anything.
            let check = host.check_catalog_updates().unwrap();
            assert_eq!(check.entries.len(), 2);
            assert_eq!(check.entries[0].id, "org.vehicoule.lrclib");
            assert_eq!(check.entries[1].id, "org.vehicoule.ytm");
            assert!(check.entries.iter().all(|e| e.installed_version.is_none()));

            // Concurrent installs serialize cleanly via plugin_changes mutex.
            let h1 = Arc::clone(&host);
            let h2 = Arc::clone(&host);
            let t1 = std::thread::spawn(move || {
                h1.install_catalog_plugin("org.vehicoule.lrclib".into())
            });
            let t2 =
                std::thread::spawn(move || h2.install_catalog_plugin("org.vehicoule.ytm".into()));
            let r1 = t1.join().unwrap().unwrap();
            let r2 = t2.join().unwrap().unwrap();
            assert!(r1.plugin.active && r2.plugin.active);
            assert_eq!(host.plugin_count(), 2);

            // Pending update badge persists across reopen and clears cleanly on dismiss.
            host.store
                .upsert_pending_plugin_update(&PendingPluginUpdate {
                    plugin_id: "org.vehicoule.lrclib".into(),
                    available_version: "9.9.9".into(),
                    available_sha256: "a".repeat(64),
                    index_revision: 99,
                    detected_at_ms: now_unix_ms(),
                })
                .unwrap();
            let badged = host.plugin_catalog_state().unwrap();
            assert_eq!(badged.pending_update_count, 1);
            assert_eq!(
                badged
                    .plugins
                    .iter()
                    .find(|p| p.id == "org.vehicoule.lrclib")
                    .unwrap()
                    .update_available_version
                    .as_deref(),
                Some("9.9.9")
            );

            // Failed update (tampered wasm) returns BadSignature AND keeps existing slot active!
            server.set_corrupt_wasm(true);
            let update_err = host
                .update_plugin("org.vehicoule.lrclib".into())
                .unwrap_err();
            assert!(
                matches!(update_err, FfiError::BadSignature { .. }),
                "tampered wasm update must fail with BadSignature, got {update_err:?}"
            );
            assert!(
                host.plugins.is_active("org.vehicoule.lrclib"),
                "failed update must preserve previously active slot"
            );
            server.set_corrupt_wasm(false);

            // Dismissing pending update clears badge without network.
            let dismissed = host
                .dismiss_plugin_update("org.vehicoule.lrclib".into())
                .unwrap();
            assert_eq!(dismissed.pending_update_count, 0);

            // Offline error when catalog server is stopped.
            server.stop();
            let offline_err = host.check_catalog_updates().unwrap_err();
            assert!(
                matches!(offline_err, FfiError::Offline { .. }),
                "stopped catalog server must surface Offline, got {offline_err:?}"
            );
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn search_local_filters_by_kind_through_ffi() {
        let host = VehicouleHost::new().unwrap();
        for (id, kind) in [
            ("t-neon", FfiMediaKind::Track),
            ("al-neon", FfiMediaKind::Album),
            ("ar-neon", FfiMediaKind::Artist),
        ] {
            let mut item = sample_ffi_item(id, "Neon Horizon");
            item.kind = kind;
            host.upsert_media_item(item).unwrap();
        }

        // No kind filter: all three match.
        let all = host
            .search_local("Neon".into(), Some(FfiUniverse::Music), None, 10)
            .unwrap();
        assert_eq!(all.len(), 3);

        // Kind filter: only tracks.
        let tracks = host
            .search_local(
                "Neon".into(),
                Some(FfiUniverse::Music),
                Some(FfiMediaKind::Track),
                10,
            )
            .unwrap();
        assert_eq!(tracks.len(), 1);
        assert_eq!(tracks[0].kind, FfiMediaKind::Track);
        assert_eq!(tracks[0].id, "t-neon");

        // Kind filter: only albums.
        let albums = host
            .search_local(
                "Neon".into(),
                Some(FfiUniverse::Music),
                Some(FfiMediaKind::Album),
                10,
            )
            .unwrap();
        assert_eq!(albums.len(), 1);
        assert_eq!(albums[0].kind, FfiMediaKind::Album);

        // Kind filter with no matches.
        let playlists = host
            .search_local(
                "Neon".into(),
                Some(FfiUniverse::Music),
                Some(FfiMediaKind::Playlist),
                10,
            )
            .unwrap();
        assert!(playlists.is_empty());
    }

    #[test]
    fn ffi_search_types_carry_provider_name_and_failed_provider() {
        // Verify the FFI record conversions preserve the new fields.
        let hit = FfiRemoteSearchHit {
            plugin_id: "org.vehicoule.ytm".into(),
            provider_name: "YouTube Music".into(),
            provider_id: "song-1".into(),
            item: sample_ffi_item("transient", "Song"),
            preview_url: None,
        };
        let core_hit: vehicoule_core::RemoteSearchHit = hit.clone().into();
        assert_eq!(core_hit.provider_name, "YouTube Music");
        assert_eq!(core_hit.plugin_id, "org.vehicoule.ytm");
        let round_trip: FfiRemoteSearchHit = core_hit.into();
        assert_eq!(round_trip, hit);

        let failed = FfiFailedProvider {
            plugin_id: "org.vehicoule.broken".into(),
            name: "Broken Provider".into(),
        };
        let core_failed: vehicoule_core::FailedProvider = failed.clone().into();
        assert_eq!(core_failed.plugin_id, "org.vehicoule.broken");
        assert_eq!(core_failed.name, "Broken Provider");

        let lyric = FfiLyricMatch {
            plugin_id: "org.vehicoule.lrclib".into(),
            provider_name: "LRCLIB".into(),
            provider_id: "lrc-1".into(),
            title: "Bohemian Rhapsody".into(),
            artists: vec!["Queen".into()],
            album: Some("A Night at the Opera".into()),
            duration_ms: Some(355_000),
        };
        assert_eq!(lyric.provider_name, "LRCLIB");
    }
}
