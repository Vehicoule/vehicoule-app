//! Scoped view snapshots published on independent `tokio::sync::watch` channels so
//! Desktop and Android views never suffer root-wide invalidation
//! (`docs/PLAN.md` §5).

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

struct SnapshotHubInner {
    home_tx: watch::Sender<HomeSnapshot>,
    library_tx: watch::Sender<LibrarySnapshot>,
    player_tx: watch::Sender<PlayerSnapshot>,
    queue_tx: watch::Sender<QueueSnapshot>,
    paused_playhead: watch::Sender<u64>,
    home_state: Mutex<HomeRefreshState>,
    library_request: Mutex<u64>,
    library_write: Mutex<()>,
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
        self.inner.library_tx.borrow().clone()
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
        let _write = self.inner.library_write.lock().unwrap();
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
        let _write = self.inner.library_write.lock().unwrap();
        self.inner
            .library_tx
            .send_modify(|current| current.version += 1);
    }

    /// Rebuild the displayed universe after a committed mutation without starting
    /// a navigation request. A pending switch will read the same committed data.
    pub fn refresh_active_library(&self, store: &LibraryStore) {
        let _write = self.inner.library_write.lock().unwrap();
        let universe = self.inner.library_tx.borrow().universe;
        match self.read_library(store, universe) {
            Ok(snapshot) => {
                self.inner.library_tx.send_replace(snapshot);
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

    fn read_library(
        &self,
        store: &LibraryStore,
        universe: Universe,
    ) -> Result<LibrarySnapshot, CoreError> {
        Ok(LibrarySnapshot {
            universe,
            liked_items: store.list_liked(universe, LIKED_PREVIEW_LIMIT)?,
            collections: store.list_collections(universe, None)?,
            recent_history: store.recent_history(universe, 50)?,
            downloads: store.list_downloads_for_universe(universe, None)?,
            version: self.inner.library_tx.borrow().version + 1,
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
        let _write = self.inner.library_write.lock().unwrap();
        let snapshot = self.read_library(store, universe)?;
        let latest = self.inner.library_request.lock().unwrap();
        if *latest != request {
            return Err(EgressError::Cancelled.into());
        }
        self.inner.library_tx.send_replace(snapshot.clone());
        Ok(snapshot)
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
}
