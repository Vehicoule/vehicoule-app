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
    AccentSeed, Collection, DownloadRecord, MediaId, MediaItem, MediaKind, PlayHistoryEntry,
    PlaybackProgress, RepeatMode, Universe,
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
    home_state: Mutex<HomeRefreshState>,
    library_request: Mutex<u64>,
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
                home_state: Mutex::new(HomeRefreshState {
                    latest_version: 0,
                    active_cancel: None,
                }),
                library_request: Mutex::new(0),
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

    /// Commit the like and its preview together. Keep the active Library universe
    /// and invalidate any older refresh that may have read the previous value.
    pub fn set_liked(
        &self,
        store: &LibraryStore,
        id: &MediaId,
        liked: bool,
        now_ms: i64,
    ) -> Result<(), CoreError> {
        let mut version = self.inner.library_request.lock().unwrap();
        let universe = self.inner.library_tx.borrow().universe;
        let items = store.set_liked_and_list(id, liked, now_ms, universe, LIKED_PREVIEW_LIMIT)?;
        *version += 1;
        self.inner.library_tx.send_modify(|library| {
            library.liked_items = items;
            library.version = *version;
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
        let version = start_request(&self.inner.library_request);
        let store = store.clone();
        let (liked_items, collections, recent_history, downloads) =
            tokio::task::spawn_blocking(move || {
                let liked = store.list_liked(universe, LIKED_PREVIEW_LIMIT)?;
                let cols = store.list_collections(universe, None)?;
                let hist = store.recent_history(universe, 50)?;
                let dls = store.list_downloads_for_universe(universe, None)?;
                Ok::<_, CoreError>((liked, cols, hist, dls))
            })
            .await
            .map_err(|e| CoreError::Storage(format!("library refresh task failed: {e}")))??;

        let snap = LibrarySnapshot {
            universe,
            liked_items,
            collections,
            recent_history,
            downloads,
            version,
        };
        publish_latest(
            &self.inner.library_request,
            &self.inner.library_tx,
            version,
            snap,
        )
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
    let primary_kind = match universe {
        Universe::Music => MediaKind::Track,
        Universe::Video => MediaKind::Movie,
        Universe::Books => MediaKind::Book,
    };
    let (resume_items, random_pick, recent_history) = tokio::task::spawn_blocking(move || {
        let resume = store.recent_progress(universe, 12)?;
        let pick = store.random_pick(universe, primary_kind)?;
        let hist = store.recent_history(universe, 12)?;
        Ok::<_, CoreError>((resume, pick, hist))
    })
    .await
    .map_err(|e| CoreError::Storage(format!("home refresh task failed: {e}")))??;
    let recent_items = recent_history.into_iter().map(|(_, item)| item).collect();
    Ok((resume_items, random_pick, recent_items))
}

fn start_request(request: &Mutex<u64>) -> u64 {
    let mut latest = request.lock().unwrap();
    *latest += 1;
    *latest
}

fn publish_latest<S: Clone>(
    request: &Mutex<u64>,
    tx: &watch::Sender<S>,
    version: u64,
    snapshot: S,
) -> Result<S, CoreError> {
    let latest = request.lock().unwrap();
    if *latest != version {
        return Err(EgressError::Cancelled.into());
    }
    tx.send_replace(snapshot.clone());
    Ok(snapshot)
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
        let request = Mutex::new(0);
        let (tx, rx) = watch::channel(Universe::Music);
        let older = start_request(&request);
        let newer = start_request(&request);
        assert!(matches!(
            publish_latest(&request, &tx, older, Universe::Video),
            Err(CoreError::Egress(EgressError::Cancelled))
        ));
        publish_latest(&request, &tx, newer, Universe::Books).unwrap();
        assert_eq!(*rx.borrow(), Universe::Books);
    }
}
