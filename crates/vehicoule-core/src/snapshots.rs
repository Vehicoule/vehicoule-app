//! Scoped view snapshots published on independent `tokio::sync::watch` channels so
//! Desktop and Android views never suffer root-wide invalidation
//! (`docs/PLAN.md` §5).

#[cfg(test)]
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use tokio::sync::watch;
use vehicoule_contract::CatalogShelf;
use vehicoule_egress::{CallCancel, EgressError};

use crate::db::LibraryStore;
use crate::error::CoreError;
use crate::model::{
    AccentSeed, Collection, DownloadRecord, MediaId, MediaItem, PlayHistoryEntry, PlaybackProgress,
    RepeatMode, Universe,
};
use crate::playback::{PlaybackState, PlayheadSnapshot};

const LIKED_PREVIEW_LIMIT: usize = 100;
const MAX_LAZY_DOWNLOAD_ATTEMPTS: usize = 4;

/// A catalog home shelf attributed to its originating catalog plugin so item provider IDs
/// remain unambiguous when multiple catalog plugins are active.
#[derive(Debug, Clone)]
pub struct HomeCatalogShelf {
    pub plugin_id: String,
    pub shelf: CatalogShelf,
}

/// Scoped snapshot for the Home screen.
#[derive(Debug, Clone)]
pub struct HomeSnapshot {
    pub universe: Universe,
    pub resume_items: Vec<(MediaItem, PlaybackProgress)>,
    pub random_pick: Option<MediaItem>,
    pub recent_items: Vec<MediaItem>,
    pub catalog_shelves: Vec<HomeCatalogShelf>,
    pub version: u64,
}

impl Default for HomeSnapshot {
    fn default() -> Self {
        Self {
            universe: Universe::Music,
            resume_items: Vec::new(),
            random_pick: None,
            recent_items: Vec::new(),
            catalog_shelves: Vec::new(),
            version: 0,
        }
    }
}

/// Scoped snapshot for the Library screen.
#[derive(Debug, Clone)]
pub struct LibrarySnapshot {
    pub universe: Universe,
    pub liked_items: Vec<MediaItem>,
    pub collections: Vec<Collection>,
    pub recent_history: Vec<(PlayHistoryEntry, MediaItem)>,
    pub downloads: Vec<DownloadRecord>,
    pub version: u64,
}

impl Default for LibrarySnapshot {
    fn default() -> Self {
        Self {
            universe: Universe::Music,
            liked_items: Vec::new(),
            collections: Vec::new(),
            recent_history: Vec::new(),
            downloads: Vec::new(),
            version: 0,
        }
    }
}

/// Scoped structural snapshot for the Player surface (excludes high-frequency playhead ticks).
#[derive(Debug, Clone)]
pub struct PlayerSnapshot {
    pub current_item: Option<MediaItem>,
    pub load_id: Option<u64>,
    /// Saved playhead while the selected source has no backend sample yet.
    pub resume_position_ms: Option<u64>,
    pub state: PlaybackState,
    /// Whether the next play/pause toggle requests a pause, including during loading.
    pub toggle_will_pause: bool,
    pub seekable: bool,
    pub repeat_mode: RepeatMode,
    pub shuffle: bool,
    pub volume: f32,
    pub accent: AccentSeed,
    pub last_error: Option<CoreError>,
    pub version: u64,
}

impl Default for PlayerSnapshot {
    fn default() -> Self {
        Self {
            current_item: None,
            load_id: None,
            resume_position_ms: None,
            state: PlaybackState::Idle,
            toggle_will_pause: false,
            seekable: false,
            repeat_mode: RepeatMode::Off,
            shuffle: false,
            volume: 1.0,
            accent: AccentSeed::brand_fallback(),
            last_error: None,
            version: 0,
        }
    }
}

impl PlayerSnapshot {
    pub fn scope_playhead(&self, sample: PlayheadSnapshot) -> PlayheadSnapshot {
        if self.load_id != Some(sample.load_id)
            && let Some(position_ms) = self.resume_position_ms
        {
            return PlayheadSnapshot {
                load_id: self.load_id.unwrap_or(0),
                position_ms,
                duration_ms: self.current_item.as_ref().and_then(|item| item.duration_ms),
                ..PlayheadSnapshot::default()
            };
        }
        sample.for_load(self.load_id)
    }
}

/// Compact queue row entry exposed in [`QueueSnapshot`] with a stable per-entry ID.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct QueueEntry {
    pub entry_id: u64,
    pub media_id: MediaId,
    pub title: String,
    pub artists: Vec<String>,
    pub album: Option<String>,
    pub duration_ms: Option<u64>,
    pub artwork_url: Option<String>,
}

impl QueueEntry {
    pub fn from_item(entry_id: u64, item: &MediaItem) -> Self {
        Self {
            entry_id,
            media_id: item.id.clone(),
            title: item.title.clone(),
            artists: item.artists.clone(),
            album: item.album.clone(),
            duration_ms: item.duration_ms,
            artwork_url: item.artwork_url.clone(),
        }
    }
}

/// Scoped snapshot for the Up Next queue drawer/sheet in effective playback order.
#[derive(Debug, Clone, Default)]
pub struct QueueSnapshot {
    pub entries: Vec<QueueEntry>,
    pub current_index: Option<usize>,
    pub current_entry_id: Option<u64>,
    pub pre_resolved_next: bool,
    pub version: u64,
}

/// Owns the 4 independent scoped snapshot channels (Home, Library, Player, Queue).
#[derive(Clone)]
pub struct SnapshotHub {
    inner: Arc<SnapshotHubInner>,
}

struct HomeRefreshState {
    latest_version: u64,
    active_cancel: Option<CallCancel>,
}

struct LazyDownloads {
    universe: Universe,
    generation: u64,
    downloads: Vec<DownloadRecord>,
}

struct DownloadsCache {
    /// Monotonic counter incremented on every lightweight download invalidation.
    generation: u64,
    /// Universe of the `downloads` currently stored inside `library_tx`.
    snapshot_universe: Universe,
    /// Download generation already materialized inside `library_tx.downloads`.
    snapshot_generation: u64,
    /// Lazily reloaded downloads for a newer generation than `snapshot_generation`,
    /// avoiding extra SQLite queries on repeat `library_snapshot_with_store` calls
    /// without mutating `library_tx` or firing spurious watch notifications.
    lazy: Option<LazyDownloads>,
}

#[cfg(test)]
type TestHook = Arc<dyn Fn() + Send + Sync>;

#[cfg(test)]
#[derive(Default)]
struct TestHooks {
    after_lazy_download_read: Option<TestHook>,
    before_library_publish: Option<TestHook>,
}

struct SnapshotHubInner {
    home_tx: watch::Sender<HomeSnapshot>,
    library_tx: watch::Sender<LibrarySnapshot>,
    player_tx: watch::Sender<PlayerSnapshot>,
    queue_tx: watch::Sender<QueueSnapshot>,
    paused_playhead: watch::Sender<u64>,
    home_state: Mutex<HomeRefreshState>,
    library_request: Mutex<u64>,
    library_write: Mutex<()>,
    downloads_cache: Mutex<DownloadsCache>,
    #[cfg(test)]
    full_library_reads: AtomicUsize,
    #[cfg(test)]
    lazy_download_reads: AtomicUsize,
    #[cfg(test)]
    test_hooks: Mutex<TestHooks>,
}

impl SnapshotHub {
    pub fn new() -> Self {
        let (home_tx, _) = watch::channel(HomeSnapshot::default());
        let (library_tx, _) = watch::channel(LibrarySnapshot::default());
        let (player_tx, _) = watch::channel(PlayerSnapshot::default());
        let (queue_tx, _) = watch::channel(QueueSnapshot::default());
        Self {
            inner: Arc::new(SnapshotHubInner {
                home_tx,
                library_tx,
                player_tx,
                queue_tx,
                paused_playhead: watch::channel(0).0,
                home_state: Mutex::new(HomeRefreshState {
                    latest_version: 0,
                    active_cancel: None,
                }),
                library_request: Mutex::new(0),
                library_write: Mutex::new(()),
                downloads_cache: Mutex::new(DownloadsCache {
                    generation: 0,
                    snapshot_universe: Universe::Music,
                    snapshot_generation: 0,
                    lazy: None,
                }),
                #[cfg(test)]
                full_library_reads: AtomicUsize::new(0),
                #[cfg(test)]
                lazy_download_reads: AtomicUsize::new(0),
                #[cfg(test)]
                test_hooks: Mutex::new(TestHooks::default()),
            }),
        }
    }

    pub fn subscribe_home(&self) -> watch::Receiver<HomeSnapshot> {
        self.inner.home_tx.subscribe()
    }

    pub fn subscribe_library(&self) -> watch::Receiver<LibrarySnapshot> {
        self.inner.library_tx.subscribe()
    }

    pub fn subscribe_player(&self) -> watch::Receiver<PlayerSnapshot> {
        self.inner.player_tx.subscribe()
    }

    pub fn subscribe_queue(&self) -> watch::Receiver<QueueSnapshot> {
        self.inner.queue_tx.subscribe()
    }

    /// Signals a confirmed backend sample while paused. Read the load-scoped
    /// playhead on notification, independently of structural snapshots.
    pub fn subscribe_paused_playhead(&self) -> watch::Receiver<u64> {
        self.inner.paused_playhead.subscribe()
    }

    pub(crate) fn notify_paused_playhead(&self) {
        self.inner
            .paused_playhead
            .send_modify(|version| *version = version.wrapping_add(1));
    }

    pub fn home_snapshot(&self) -> HomeSnapshot {
        self.inner.home_tx.borrow().clone()
    }

    pub fn library_snapshot(&self) -> LibrarySnapshot {
        let current = self.inner.library_tx.borrow();
        let cache = self
            .inner
            .downloads_cache
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(lazy) = &cache.lazy
            && lazy.universe == current.universe
            && lazy.generation == cache.generation
        {
            let mut snapshot = current.clone();
            snapshot.downloads = lazy.downloads.clone();
            return snapshot;
        }
        current.clone()
    }

    /// Returns the full [`LibrarySnapshot`] for the current active universe, lazily
    /// reloading only `downloads` from SQLite if a lightweight download invalidation
    /// occurred since the last full refresh or lazy materialization.
    ///
    /// Does not bump `version`, does not fire watch notifications, and bounds retries
    /// under concurrent invalidation storms.
    pub fn library_snapshot_with_store(&self, store: &LibraryStore) -> LibrarySnapshot {
        for attempt in 0..MAX_LAZY_DOWNLOAD_ATTEMPTS {
            let (mut snapshot, target_generation) = {
                let current = self.inner.library_tx.borrow();
                let cache = self
                    .inner
                    .downloads_cache
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                if cache.snapshot_universe == current.universe
                    && cache.snapshot_generation == cache.generation
                {
                    return current.clone();
                }
                if let Some(lazy) = &cache.lazy
                    && lazy.universe == current.universe
                    && lazy.generation == cache.generation
                {
                    let mut snap = current.clone();
                    snap.downloads = lazy.downloads.clone();
                    return snap;
                }
                (current.clone(), cache.generation)
            };

            let fresh_downloads = match self.load_downloads(store, snapshot.universe) {
                Ok(downloads) => downloads,
                Err(error) => {
                    eprintln!("Library downloads reload failed: {error}");
                    return snapshot;
                }
            };

            #[cfg(test)]
            self.run_test_after_lazy_download_read();

            let current = self.inner.library_tx.borrow();
            let mut cache = self
                .inner
                .downloads_cache
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());

            if cache.snapshot_universe == current.universe
                && cache.snapshot_generation == cache.generation
            {
                return current.clone();
            }
            if let Some(lazy) = &cache.lazy
                && lazy.universe == current.universe
                && lazy.generation == cache.generation
            {
                let mut snap = current.clone();
                snap.downloads = lazy.downloads.clone();
                return snap;
            }
            if current.universe == snapshot.universe && cache.generation == target_generation {
                cache.lazy = Some(LazyDownloads {
                    universe: current.universe,
                    generation: target_generation,
                    downloads: fresh_downloads.clone(),
                });
                let mut result = current.clone();
                result.downloads = fresh_downloads;
                return result;
            }
            if attempt + 1 == MAX_LAZY_DOWNLOAD_ATTEMPTS {
                snapshot.downloads = fresh_downloads;
                return snapshot;
            }
        }
        unreachable!("MAX_LAZY_DOWNLOAD_ATTEMPTS is non-zero")
    }

    pub fn player_snapshot(&self) -> PlayerSnapshot {
        self.inner.player_tx.borrow().clone()
    }

    pub fn scope_playhead(&self, sample: PlayheadSnapshot) -> PlayheadSnapshot {
        self.inner.player_tx.borrow().scope_playhead(sample)
    }

    pub fn queue_snapshot(&self) -> QueueSnapshot {
        self.inner.queue_tx.borrow().clone()
    }

    pub fn publish_player(&self, mut snap: PlayerSnapshot) {
        self.inner.player_tx.send_modify(|current| {
            snap.version = current.version + 1;
            *current = snap;
        });
    }

    pub fn publish_queue(&self, mut snap: QueueSnapshot) {
        self.inner.queue_tx.send_modify(|current| {
            snap.version = current.version + 1;
            *current = snap;
        });
    }

    /// Atomically cancels any prior in-flight Home refresh and reserves the next monotonic
    /// generation under a single lock so concurrent callers cannot self-cancel.
    pub(crate) fn begin_home_refresh(&self, cancel: Option<CallCancel>) -> (u64, CallCancel) {
        let mut state = self
            .inner
            .home_state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(prev) = state.active_cancel.take() {
            prev.cancel();
        }
        state.latest_version += 1;
        let version = state.latest_version;
        let token = cancel.unwrap_or_default();
        state.active_cancel = Some(token.clone());
        (version, token)
    }

    /// Cancels any currently in-flight Home refresh without altering the published snapshot.
    pub fn cancel_home_refresh(&self) {
        let mut state = self
            .inner
            .home_state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(prev) = state.active_cancel.take() {
            prev.cancel();
        }
        state.latest_version += 1;
    }

    /// Rebuilds and publishes [`HomeSnapshot`] from SQLite off the async worker thread.
    pub async fn refresh_home(
        &self,
        store: &LibraryStore,
        universe: Universe,
        catalog_shelves: Vec<HomeCatalogShelf>,
    ) -> Result<HomeSnapshot, CoreError> {
        let (version, _) = self.begin_home_refresh(None);
        self.finish_home_refresh(version, store, universe, catalog_shelves)
            .await
    }

    /// Refreshes only the local SQLite sections (`resume_items`, `random_pick`, `recent_items`)
    /// in place when the currently displayed Home snapshot matches `universe`.
    ///
    /// Does not bump or cancel an in-flight remote `refresh_home`, never rolls back shelves
    /// published concurrently, and never clobbers another active universe.
    pub async fn refresh_home_local_sections(
        &self,
        store: &LibraryStore,
        universe: Universe,
    ) -> Result<HomeSnapshot, CoreError> {
        if self.inner.home_tx.borrow().universe != universe {
            return Ok(self.home_snapshot());
        }
        let (resume_items, random_pick, recent_items) =
            load_local_home_sections(store, universe).await?;
        let mut published = None;
        self.inner.home_tx.send_modify(|current| {
            if current.universe == universe {
                current.resume_items = resume_items;
                current.random_pick = random_pick;
                current.recent_items = recent_items;
                current.version += 1;
            }
            published = Some(current.clone());
        });
        Ok(published.unwrap_or_else(|| self.home_snapshot()))
    }

    /// Completes a previously begun Home refresh only if `version` is still the latest request.
    pub(crate) async fn finish_home_refresh(
        &self,
        version: u64,
        store: &LibraryStore,
        universe: Universe,
        catalog_shelves: Vec<HomeCatalogShelf>,
    ) -> Result<HomeSnapshot, CoreError> {
        {
            let state = self
                .inner
                .home_state
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if state.latest_version != version {
                return Err(EgressError::Cancelled.into());
            }
        }
        let (resume_items, random_pick, recent_items) =
            load_local_home_sections(store, universe).await?;

        let mut state = self
            .inner
            .home_state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if state.latest_version != version {
            return Err(EgressError::Cancelled.into());
        }
        state.active_cancel = None;
        let mut published = None;
        self.inner.home_tx.send_modify(|current| {
            let next_ver = current.version.saturating_add(1).max(version);
            *current = HomeSnapshot {
                universe,
                resume_items,
                random_pick,
                recent_items,
                catalog_shelves,
                version: next_ver,
            };
            published = Some(current.clone());
        });
        Ok(published.expect("send_modify ran"))
    }

    /// Serialize the database write and preview publication with full refreshes.
    /// Only another full refresh can supersede a pending universe change.
    pub fn set_liked(
        &self,
        store: &LibraryStore,
        id: &MediaId,
        liked: bool,
        now_ms: i64,
    ) -> Result<(), CoreError> {
        let _write = self
            .inner
            .library_write
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let universe = self.inner.library_tx.borrow().universe;
        let items = store.set_liked_and_list(id, liked, now_ms, universe, LIKED_PREVIEW_LIMIT)?;
        self.inner.library_tx.send_modify(|library| {
            library.liked_items = items;
            library.version += 1;
            for (_, item) in &mut library.recent_history {
                if item.id == *id {
                    item.liked = liked;
                    item.liked_at_ms = liked.then_some(now_ms);
                    item.updated_at_ms = now_ms;
                }
            }
        });
        Ok(())
    }

    /// Rebuilds and publishes [`LibrarySnapshot`] from SQLite off the async worker thread.
    pub async fn refresh_library(
        &self,
        store: &LibraryStore,
        universe: Universe,
    ) -> Result<LibrarySnapshot, CoreError> {
        let request = LibraryRequest::start(&self.inner.library_request);
        let id = request.id;
        let store = store.clone();
        let hub = self.clone();
        tokio::task::spawn_blocking(move || hub.finish_library_refresh(id, &store, universe))
            .await
            .map_err(|e| CoreError::Storage(format!("library refresh task failed: {e}")))?
    }

    /// Notify readers of an unliked track write without materializing collections or downloads.
    pub fn invalidate_music_overview(&self) {
        self.invalidate_library_revision();
    }

    /// Bump the Library snapshot revision without reading SQLite or marking cached downloads
    /// stale. Used when derived eligibility (such as active plugin retry support) changes.
    pub fn invalidate_library_revision(&self) {
        self.inner
            .library_tx
            .send_modify(|current| current.version += 1);
    }

    /// Mark cached Library downloads stale and bump the Library snapshot revision without
    /// reading SQLite or holding any lock during notification. Explicit callers of
    /// [`Self::library_snapshot_with_store`] lazily reload downloads for the active universe.
    pub fn invalidate_library_downloads(&self) {
        {
            let mut cache = self
                .inner
                .downloads_cache
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            cache.generation += 1;
            cache.lazy = None;
        }
        self.inner
            .library_tx
            .send_modify(|current| current.version += 1);
    }

    /// Rebuild the displayed universe after a committed mutation without starting
    /// a navigation request. A pending switch will read the same committed data.
    pub fn refresh_active_library(&self, store: &LibraryStore) {
        let _write = self
            .inner
            .library_write
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let universe = self.inner.library_tx.borrow().universe;
        let generation_before = self.current_downloads_generation();
        match self.read_library(store, universe) {
            Ok(mut snapshot) => {
                let mut snapshot_generation = generation_before;
                let generation_after = self.current_downloads_generation();
                if generation_after != generation_before
                    && let Ok(downloads) = self.load_downloads(store, universe)
                {
                    snapshot.downloads = downloads;
                    snapshot_generation = generation_after;
                }
                self.inner.library_tx.send_modify(|current| {
                    let next_version = current.version + 1;
                    let mut cache = self
                        .inner
                        .downloads_cache
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                    cache.snapshot_universe = universe;
                    cache.snapshot_generation = snapshot_generation;
                    if cache.lazy.as_ref().is_some_and(|lazy| {
                        lazy.universe != universe || lazy.generation <= snapshot_generation
                    }) {
                        cache.lazy = None;
                    }
                    drop(cache);
                    snapshot.version = next_version;
                    *current = snapshot;
                });
            }
            Err(error) => {
                // The mutation already committed. Keep the last readable snapshot
                // and invalidate offsets even if legacy data prevents a reload.
                eprintln!("Library reload after commit failed: {error}");
                self.inner
                    .library_tx
                    .send_modify(|current| current.version += 1);
            }
        }
    }

    fn current_downloads_generation(&self) -> u64 {
        self.inner
            .downloads_cache
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .generation
    }

    fn load_downloads(
        &self,
        store: &LibraryStore,
        universe: Universe,
    ) -> Result<Vec<DownloadRecord>, CoreError> {
        #[cfg(test)]
        self.inner
            .lazy_download_reads
            .fetch_add(1, Ordering::Relaxed);
        store.list_downloads_for_universe(universe, None)
    }

    fn read_library(
        &self,
        store: &LibraryStore,
        universe: Universe,
    ) -> Result<LibrarySnapshot, CoreError> {
        #[cfg(test)]
        self.inner
            .full_library_reads
            .fetch_add(1, Ordering::Relaxed);
        Ok(LibrarySnapshot {
            universe,
            liked_items: store.list_liked(universe, LIKED_PREVIEW_LIMIT)?,
            collections: store.list_collections(universe, None)?,
            recent_history: store.recent_history(universe, 50)?,
            downloads: store.list_downloads_for_universe(universe, None)?,
            version: 0,
        })
    }

    fn finish_library_refresh(
        &self,
        request: u64,
        store: &LibraryStore,
        universe: Universe,
    ) -> Result<LibrarySnapshot, CoreError> {
        // Keep SQLite and the write lock on the blocking thread. Requests can
        // still supersede this one while the queries run.
        let (mut published, downloads_stale) = {
            let _write = self
                .inner
                .library_write
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let generation_before = self.current_downloads_generation();
            let mut snapshot = self.read_library(store, universe)?;
            let mut snapshot_generation = generation_before;
            let generation_after = self.current_downloads_generation();
            if generation_after != generation_before {
                snapshot.downloads = self.load_downloads(store, universe)?;
                snapshot_generation = generation_after;
            }
            #[cfg(test)]
            self.run_test_before_library_publish();
            let latest = self
                .inner
                .library_request
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if *latest != request {
                return Err(EgressError::Cancelled.into());
            }
            let mut published = None;
            let mut downloads_stale = false;
            self.inner.library_tx.send_modify(|current| {
                let next_version = current.version + 1;
                let mut cache = self
                    .inner
                    .downloads_cache
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                cache.snapshot_universe = universe;
                cache.snapshot_generation = snapshot_generation;
                downloads_stale = cache.generation != snapshot_generation;
                if cache.lazy.as_ref().is_some_and(|lazy| {
                    lazy.universe != universe || lazy.generation <= snapshot_generation
                }) {
                    cache.lazy = None;
                }
                drop(cache);
                snapshot.version = next_version;
                *current = snapshot.clone();
                published = Some(snapshot);
            });
            (published.expect("send_modify ran"), downloads_stale)
        };
        if downloads_stale && let Ok(downloads) = self.load_downloads(store, universe) {
            published.downloads = downloads;
        }
        Ok(published)
    }

    #[cfg(test)]
    fn run_test_after_lazy_download_read(&self) {
        let hook = self
            .inner
            .test_hooks
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .after_lazy_download_read
            .clone();
        if let Some(hook) = hook {
            hook();
        }
    }

    #[cfg(test)]
    fn run_test_before_library_publish(&self) {
        let hook = self
            .inner
            .test_hooks
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .before_library_publish
            .clone();
        if let Some(hook) = hook {
            hook();
        }
    }
}

async fn load_local_home_sections(
    store: &LibraryStore,
    universe: Universe,
) -> Result<
    (
        Vec<(MediaItem, PlaybackProgress)>,
        Option<MediaItem>,
        Vec<MediaItem>,
    ),
    CoreError,
> {
    let store = store.clone();
    let (resume_items, random_pick, recent_history) = tokio::task::spawn_blocking(move || {
        let resume = store.recent_progress(universe, 12)?;
        let pick = store.random_pick(universe)?;
        let hist = store.recent_history(universe, 12)?;
        Ok::<_, CoreError>((resume, pick, hist))
    })
    .await
    .map_err(|e| CoreError::Storage(format!("home refresh task failed: {e}")))??;
    let recent_items = recent_history.into_iter().map(|(_, item)| item).collect();
    Ok((resume_items, random_pick, recent_items))
}

// The async caller owns the request. Dropping its future detaches the SQLite
// task, so revoke that task's right to publish under the same lock as publication.
struct LibraryRequest<'a> {
    latest: &'a Mutex<u64>,
    id: u64,
}

impl<'a> LibraryRequest<'a> {
    fn start(latest: &'a Mutex<u64>) -> Self {
        let mut id = latest.lock().unwrap();
        *id += 1;
        Self { latest, id: *id }
    }
}

impl Drop for LibraryRequest<'_> {
    fn drop(&mut self) {
        let mut latest = self.latest.lock().unwrap();
        if *latest == self.id {
            *latest += 1;
        }
    }
}

impl Default for SnapshotHub {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn older_refresh_cannot_publish_after_newer_request_starts() {
        let store = LibraryStore::open_in_memory().unwrap();
        let hub = SnapshotHub::new();
        let older = LibraryRequest::start(&hub.inner.library_request);
        let newer = LibraryRequest::start(&hub.inner.library_request);
        assert!(matches!(
            hub.finish_library_refresh(older.id, &store, Universe::Video),
            Err(CoreError::Egress(EgressError::Cancelled))
        ));
        drop(older);
        hub.finish_library_refresh(newer.id, &store, Universe::Books)
            .unwrap();
        assert_eq!(hub.library_snapshot().universe, Universe::Books);
    }

    #[test]
    fn dropping_the_request_prevents_a_detached_refresh_from_publishing() {
        let store = LibraryStore::open_in_memory().unwrap();
        let hub = SnapshotHub::new();
        let request = LibraryRequest::start(&hub.inner.library_request);
        let id = request.id;
        drop(request);
        assert!(matches!(
            hub.finish_library_refresh(id, &store, Universe::Books),
            Err(CoreError::Egress(EgressError::Cancelled))
        ));
        assert_eq!(hub.library_snapshot().version, 0);
    }

    #[test]
    fn liking_a_book_during_navigation_keeps_the_pending_books_refresh() {
        let store = LibraryStore::open_in_memory().unwrap();
        let book: MediaItem = serde_json::from_value(serde_json::json!({
            "id": "book", "universe": "books", "kind": "book", "title": "Dune",
            "artists": [], "explicit": false, "liked": false, "created_at_ms": 1,
            "updated_at_ms": 1
        }))
        .unwrap();
        store.upsert_media_item(&book).unwrap();
        let hub = SnapshotHub::new();
        let books = LibraryRequest::start(&hub.inner.library_request);
        hub.set_liked(&store, &book.id, true, 10).unwrap();
        hub.refresh_active_library(&store);
        let music = hub.library_snapshot();
        assert_eq!(music.universe, Universe::Music);
        assert!(music.liked_items.is_empty());

        hub.finish_library_refresh(books.id, &store, Universe::Books)
            .unwrap();
        let library = hub.library_snapshot();
        assert_eq!(library.universe, Universe::Books);
        assert!(library.version > music.version);
        assert_eq!(library.liked_items[0].id, book.id);
    }

    fn seed_item(store: &LibraryStore, id: &str, universe: &str, kind: &str, title: &str) {
        let item: MediaItem = serde_json::from_value(serde_json::json!({
            "id": id,
            "universe": universe,
            "kind": kind,
            "title": title,
            "artists": [],
            "explicit": false,
            "liked": false,
            "created_at_ms": 1,
            "updated_at_ms": 1
        }))
        .unwrap();
        store.upsert_media_item(&item).unwrap();
    }

    fn seed_download(
        store: &LibraryStore,
        id: &str,
        media_id: &str,
        status: crate::model::DownloadStatus,
        updated_at_ms: i64,
    ) {
        store
            .upsert_download(&DownloadRecord {
                id: id.into(),
                media_id: MediaId(media_id.into()),
                plugin_id: "org.vehicoule.test".into(),
                provider_item_id: format!("prov-{id}"),
                source_url: "https://example.invalid/media".into(),
                local_path: format!("/tmp/{id}.bin"),
                total_bytes: Some(128),
                downloaded_bytes: 128,
                etag: None,
                last_modified: None,
                sha256: None,
                status,
                error_code: None,
                updated_at_ms,
            })
            .unwrap();
    }

    #[tokio::test]
    async fn download_invalidation_avoids_transition_reads_and_lazily_refreshes_active_universe() {
        let store = LibraryStore::open_in_memory().unwrap();
        seed_item(&store, "track-1", "music", "track", "One More Time");
        seed_item(&store, "book-1", "books", "book", "Dune");
        store
            .set_liked(&MediaId("track-1".into()), true, 10)
            .unwrap();
        seed_download(
            &store,
            "dl-music-1",
            "track-1",
            crate::model::DownloadStatus::Downloading,
            10,
        );
        seed_download(
            &store,
            "dl-book-1",
            "book-1",
            crate::model::DownloadStatus::Completed,
            10,
        );

        let hub = SnapshotHub::new();
        let initial = hub.refresh_library(&store, Universe::Music).await.unwrap();
        assert_eq!(initial.universe, Universe::Music);
        assert_eq!(initial.liked_items.len(), 1);
        assert_eq!(initial.downloads.len(), 1);
        assert_eq!(initial.downloads[0].id, "dl-music-1");
        assert_eq!(hub.inner.full_library_reads.load(Ordering::Relaxed), 1);
        assert_eq!(hub.inner.lazy_download_reads.load(Ordering::Relaxed), 0);

        // Clean fast path performs zero SQLite reads.
        let cached = hub.library_snapshot_with_store(&store);
        assert_eq!(cached.version, initial.version);
        assert_eq!(hub.inner.full_library_reads.load(Ordering::Relaxed), 1);
        assert_eq!(hub.inner.lazy_download_reads.load(Ordering::Relaxed), 0);

        let mut updates = hub.subscribe_library();
        // Simulate multiple transfer transitions without any full-snapshot reader.
        seed_download(
            &store,
            "dl-music-1",
            "track-1",
            crate::model::DownloadStatus::Completed,
            20,
        );
        seed_download(
            &store,
            "dl-music-2",
            "track-1",
            crate::model::DownloadStatus::Queued,
            30,
        );
        for _ in 0..5 {
            hub.invalidate_library_downloads();
        }
        assert_eq!(hub.inner.full_library_reads.load(Ordering::Relaxed), 1);
        assert_eq!(hub.inner.lazy_download_reads.load(Ordering::Relaxed), 0);
        assert!(updates.has_changed().unwrap());
        let observed_version = updates.borrow_and_update().version;
        assert_eq!(observed_version, initial.version + 5);

        // Explicit full snapshot caller lazily loads ONLY Music downloads, preserves likes,
        // and emits no extra watch notification or version bump.
        let fresh = hub.library_snapshot_with_store(&store);
        assert_eq!(fresh.universe, Universe::Music);
        assert_eq!(fresh.version, observed_version);
        assert_eq!(fresh.liked_items.len(), 1);
        assert_eq!(fresh.liked_items[0].id, MediaId("track-1".into()));
        let mut ids: Vec<&str> = fresh.downloads.iter().map(|d| d.id.as_str()).collect();
        ids.sort_unstable();
        assert_eq!(ids, vec!["dl-music-1", "dl-music-2"]);
        assert_eq!(hub.inner.full_library_reads.load(Ordering::Relaxed), 1);
        assert_eq!(hub.inner.lazy_download_reads.load(Ordering::Relaxed), 1);
        assert!(!updates.has_changed().unwrap());

        // Repeat reads reuse the lazy cache with zero SQLite queries.
        let repeat = hub.library_snapshot_with_store(&store);
        assert_eq!(repeat.downloads.len(), 2);
        assert_eq!(hub.inner.lazy_download_reads.load(Ordering::Relaxed), 1);

        // Revision-only invalidation (plugin eligibility) bumps version without dirtying downloads.
        hub.invalidate_library_revision();
        assert!(updates.has_changed().unwrap());
        let after_rev = updates.borrow_and_update().version;
        assert_eq!(after_rev, observed_version + 1);
        let after_rev_snap = hub.library_snapshot_with_store(&store);
        assert_eq!(after_rev_snap.version, after_rev);
        assert_eq!(after_rev_snap.downloads.len(), 2);
        assert_eq!(hub.inner.full_library_reads.load(Ordering::Relaxed), 1);
        assert_eq!(hub.inner.lazy_download_reads.load(Ordering::Relaxed), 1);
    }

    #[tokio::test]
    async fn download_invalidation_preserves_pending_universe_switch() {
        let store = LibraryStore::open_in_memory().unwrap();
        seed_item(&store, "track-1", "music", "track", "Aerodynamic");
        seed_item(&store, "book-1", "books", "book", "Foundation");
        let hub = SnapshotHub::new();
        let music_initial = hub.refresh_library(&store, Universe::Music).await.unwrap();

        let pending_books = LibraryRequest::start(&hub.inner.library_request);
        seed_download(
            &store,
            "dl-music",
            "track-1",
            crate::model::DownloadStatus::Completed,
            10,
        );
        seed_download(
            &store,
            "dl-book",
            "book-1",
            crate::model::DownloadStatus::Completed,
            20,
        );
        hub.invalidate_library_downloads();

        // Active universe is still Music until the pending Books switch finishes.
        let while_pending = hub.library_snapshot_with_store(&store);
        assert_eq!(while_pending.universe, Universe::Music);
        assert!(while_pending.version > music_initial.version);
        assert_eq!(while_pending.downloads.len(), 1);
        assert_eq!(while_pending.downloads[0].id, "dl-music");

        // Completing the pending Books switch must succeed and publish Books downloads.
        let books = hub
            .finish_library_refresh(pending_books.id, &store, Universe::Books)
            .unwrap();
        assert_eq!(books.universe, Universe::Books);
        assert!(books.version > while_pending.version);
        assert_eq!(books.downloads.len(), 1);
        assert_eq!(books.downloads[0].id, "dl-book");

        let reads_before = hub.inner.lazy_download_reads.load(Ordering::Relaxed);
        let after_switch = hub.library_snapshot_with_store(&store);
        assert_eq!(after_switch.universe, Universe::Books);
        assert_eq!(after_switch.downloads[0].id, "dl-book");
        assert_eq!(
            hub.inner.lazy_download_reads.load(Ordering::Relaxed),
            reads_before
        );
    }

    #[test]
    fn concurrent_download_update_during_lazy_read_retries_and_caches_fresh_state() {
        use std::sync::mpsc;
        use std::time::Duration;

        let store = LibraryStore::open_in_memory().unwrap();
        seed_item(&store, "track-1", "music", "track", "Digital Love");
        seed_download(
            &store,
            "dl-1",
            "track-1",
            crate::model::DownloadStatus::Downloading,
            10,
        );
        let hub = SnapshotHub::new();
        hub.invalidate_library_downloads();

        let (entered_tx, entered_rx) = mpsc::channel();
        let (release_tx, release_rx) = mpsc::channel();
        let release_rx = Mutex::new(release_rx);
        let fired = AtomicUsize::new(0);
        hub.inner
            .test_hooks
            .lock()
            .unwrap()
            .after_lazy_download_read = Some(Arc::new(move || {
            if fired.fetch_add(1, Ordering::SeqCst) == 0 {
                entered_tx.send(()).unwrap();
                release_rx
                    .lock()
                    .unwrap()
                    .recv_timeout(Duration::from_secs(3))
                    .expect("release lazy download reader");
            }
        }));

        let hub_bg = hub.clone();
        let store_bg = store.clone();
        let reader = std::thread::spawn(move || hub_bg.library_snapshot_with_store(&store_bg));

        entered_rx
            .recv_timeout(Duration::from_secs(3))
            .expect("reader paused after first download query");

        // Concurrent download commits and invalidates while reader is mid-flight.
        seed_download(
            &store,
            "dl-2",
            "track-1",
            crate::model::DownloadStatus::Completed,
            20,
        );
        hub.invalidate_library_downloads();
        release_tx.send(()).unwrap();

        let snap = reader.join().expect("reader thread joined");
        hub.inner
            .test_hooks
            .lock()
            .unwrap()
            .after_lazy_download_read = None;

        let mut ids: Vec<&str> = snap.downloads.iter().map(|d| d.id.as_str()).collect();
        ids.sort_unstable();
        assert_eq!(ids, vec!["dl-1", "dl-2"]);
        assert_eq!(snap.version, 2);
        assert_eq!(hub.inner.lazy_download_reads.load(Ordering::Relaxed), 2);

        // Subsequent read hits the freshly populated lazy cache with zero SQLite queries.
        let cached = hub.library_snapshot_with_store(&store);
        assert_eq!(cached.downloads.len(), 2);
        assert_eq!(hub.inner.lazy_download_reads.load(Ordering::Relaxed), 2);
    }

    #[test]
    fn concurrent_universe_switch_during_lazy_read_never_mixes_universes() {
        use std::sync::mpsc;
        use std::time::Duration;

        let store = LibraryStore::open_in_memory().unwrap();
        seed_item(&store, "track-1", "music", "track", "Voyager");
        seed_item(&store, "book-1", "books", "book", "Hyperion");
        seed_download(
            &store,
            "dl-music",
            "track-1",
            crate::model::DownloadStatus::Completed,
            10,
        );
        seed_download(
            &store,
            "dl-book",
            "book-1",
            crate::model::DownloadStatus::Completed,
            20,
        );
        let hub = SnapshotHub::new();
        hub.invalidate_library_downloads();

        let (entered_tx, entered_rx) = mpsc::channel();
        let (release_tx, release_rx) = mpsc::channel();
        let release_rx = Mutex::new(release_rx);
        let fired = AtomicUsize::new(0);
        hub.inner
            .test_hooks
            .lock()
            .unwrap()
            .after_lazy_download_read = Some(Arc::new(move || {
            if fired.fetch_add(1, Ordering::SeqCst) == 0 {
                entered_tx.send(()).unwrap();
                release_rx
                    .lock()
                    .unwrap()
                    .recv_timeout(Duration::from_secs(3))
                    .expect("release music lazy reader");
            }
        }));

        let hub_bg = hub.clone();
        let store_bg = store.clone();
        let reader = std::thread::spawn(move || hub_bg.library_snapshot_with_store(&store_bg));

        entered_rx
            .recv_timeout(Duration::from_secs(3))
            .expect("reader paused after reading Music downloads");

        // Switch active universe to Books before the Music lazy reader finishes.
        let request = LibraryRequest::start(&hub.inner.library_request);
        let books = hub
            .finish_library_refresh(request.id, &store, Universe::Books)
            .unwrap();
        release_tx.send(()).unwrap();

        let snap = reader.join().expect("reader thread joined");
        hub.inner
            .test_hooks
            .lock()
            .unwrap()
            .after_lazy_download_read = None;

        assert_eq!(snap.universe, Universe::Books);
        assert_eq!(snap.version, books.version);
        assert_eq!(snap.downloads.len(), 1);
        assert_eq!(snap.downloads[0].id, "dl-book");

        // Lazy cache was not poisoned with Music downloads.
        let after = hub.library_snapshot_with_store(&store);
        assert_eq!(after.universe, Universe::Books);
        assert_eq!(after.downloads.len(), 1);
        assert_eq!(after.downloads[0].id, "dl-book");
    }

    #[test]
    fn concurrent_download_invalidation_before_refresh_publish_keeps_revisions_and_downloads_fresh()
    {
        use std::sync::mpsc;
        use std::time::Duration;

        let store = LibraryStore::open_in_memory().unwrap();
        seed_item(&store, "book-1", "books", "book", "Neuromancer");
        let hub = SnapshotHub::new();

        let (entered_tx, entered_rx) = mpsc::channel();
        let (release_tx, release_rx) = mpsc::channel();
        let release_rx = Mutex::new(release_rx);
        hub.inner.test_hooks.lock().unwrap().before_library_publish = Some(Arc::new(move || {
            entered_tx.send(()).unwrap();
            release_rx
                .lock()
                .unwrap()
                .recv_timeout(Duration::from_secs(3))
                .expect("release finish_library_refresh");
        }));

        let hub_bg = hub.clone();
        let store_bg = store.clone();
        let switcher = std::thread::spawn(move || {
            let req = LibraryRequest::start(&hub_bg.inner.library_request);
            hub_bg
                .finish_library_refresh(req.id, &store_bg, Universe::Books)
                .unwrap()
        });

        entered_rx
            .recv_timeout(Duration::from_secs(3))
            .expect("refresh paused right before publish");

        // Commit a Books download and invalidate while finish_library_refresh is about to publish.
        seed_download(
            &store,
            "dl-book-late",
            "book-1",
            crate::model::DownloadStatus::Completed,
            50,
        );
        hub.invalidate_library_downloads();
        let invalidated_ver = hub.library_snapshot().version;
        release_tx.send(()).unwrap();

        let returned = switcher.join().expect("switcher thread joined");
        hub.inner.test_hooks.lock().unwrap().before_library_publish = None;

        assert_eq!(returned.universe, Universe::Books);
        assert!(returned.version > invalidated_ver);
        assert_eq!(returned.downloads.len(), 1);
        assert_eq!(returned.downloads[0].id, "dl-book-late");

        // Explicit reader also sees the late download because snapshot_generation < generation.
        let read_back = hub.library_snapshot_with_store(&store);
        assert_eq!(read_back.universe, Universe::Books);
        assert_eq!(read_back.version, returned.version);
        assert_eq!(read_back.downloads.len(), 1);
        assert_eq!(read_back.downloads[0].id, "dl-book-late");
    }

    #[test]
    fn continuous_invalidation_storm_keeps_lazy_materialization_bounded() {
        let store = LibraryStore::open_in_memory().unwrap();
        seed_item(&store, "track-1", "music", "track", "Harder Better");
        seed_download(
            &store,
            "dl-storm",
            "track-1",
            crate::model::DownloadStatus::Downloading,
            10,
        );
        let hub = SnapshotHub::new();
        hub.invalidate_library_downloads();

        let hub_hook = hub.clone();
        hub.inner
            .test_hooks
            .lock()
            .unwrap()
            .after_lazy_download_read = Some(Arc::new(move || {
            hub_hook.invalidate_library_downloads();
        }));

        let snap = hub.library_snapshot_with_store(&store);
        hub.inner
            .test_hooks
            .lock()
            .unwrap()
            .after_lazy_download_read = None;

        assert_eq!(snap.universe, Universe::Music);
        assert_eq!(snap.downloads.len(), 1);
        assert_eq!(snap.downloads[0].id, "dl-storm");
        assert_eq!(
            hub.inner.lazy_download_reads.load(Ordering::Relaxed),
            MAX_LAZY_DOWNLOAD_ATTEMPTS
        );

        // Once the storm settles, the uncached stale state refreshes cleanly on the next read.
        seed_download(
            &store,
            "dl-storm",
            "track-1",
            crate::model::DownloadStatus::Completed,
            20,
        );
        let settled = hub.library_snapshot_with_store(&store);
        assert_eq!(
            settled.downloads[0].status,
            crate::model::DownloadStatus::Completed
        );
        assert_eq!(
            hub.inner.lazy_download_reads.load(Ordering::Relaxed),
            MAX_LAZY_DOWNLOAD_ATTEMPTS + 1
        );
    }
}
