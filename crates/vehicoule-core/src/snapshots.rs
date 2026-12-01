//! Scoped view snapshots published on independent `tokio::sync::watch` channels so
//! Desktop GPUI views and Android Compose screens never suffer root-wide invalidation
//! (`docs/PLAN.md` §5).

use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use tokio::sync::watch;
use vehicoule_contract::CatalogShelf;

use crate::db::LibraryStore;
use crate::error::CoreError;
use crate::model::{
    AccentSeed, Collection, DownloadRecord, MediaId, MediaItem, MediaKind, PlayHistoryEntry,
    PlaybackProgress, RepeatMode, Universe,
};
use crate::playback::PlaybackState;

/// Scoped snapshot for the Home screen.
#[derive(Debug, Clone)]
pub struct HomeSnapshot {
    pub universe: Universe,
    pub resume_items: Vec<(MediaItem, PlaybackProgress)>,
    pub random_pick: Option<MediaItem>,
    pub recent_items: Vec<MediaItem>,
    pub catalog_shelves: Vec<CatalogShelf>,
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

/// Compact queue row entry exposed in [`QueueSnapshot`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct QueueEntry {
    pub media_id: MediaId,
    pub title: String,
    pub artists: Vec<String>,
    pub album: Option<String>,
    pub duration_ms: Option<u64>,
    pub artwork_url: Option<String>,
}

impl From<&MediaItem> for QueueEntry {
    fn from(item: &MediaItem) -> Self {
        Self {
            media_id: item.id.clone(),
            title: item.title.clone(),
            artists: item.artists.clone(),
            album: item.album.clone(),
            duration_ms: item.duration_ms,
            artwork_url: item.artwork_url.clone(),
        }
    }
}

/// Scoped snapshot for the Up Next queue drawer/sheet.
#[derive(Debug, Clone, Default)]
pub struct QueueSnapshot {
    pub entries: Vec<QueueEntry>,
    pub current_index: Option<usize>,
    pub pre_resolved_next: bool,
    pub version: u64,
}

/// Owns the 4 independent scoped snapshot channels (Home, Library, Player, Queue).
#[derive(Clone)]
pub struct SnapshotHub {
    inner: Arc<SnapshotHubInner>,
}

struct SnapshotHubInner {
    home_tx: watch::Sender<HomeSnapshot>,
    library_tx: watch::Sender<LibrarySnapshot>,
    player_tx: watch::Sender<PlayerSnapshot>,
    queue_tx: watch::Sender<QueueSnapshot>,
    home_ver: AtomicU64,
    library_ver: AtomicU64,
    player_ver: AtomicU64,
    queue_ver: AtomicU64,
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
                home_ver: AtomicU64::new(0),
                library_ver: AtomicU64::new(0),
                player_ver: AtomicU64::new(0),
                queue_ver: AtomicU64::new(0),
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

    pub fn queue_snapshot(&self) -> QueueSnapshot {
        self.inner.queue_tx.borrow().clone()
    }

    pub fn publish_player(&self, mut snap: PlayerSnapshot) {
        snap.version = self.inner.player_ver.fetch_add(1, Ordering::AcqRel) + 1;
        self.inner.player_tx.send_replace(snap);
    }

    pub fn publish_queue(&self, mut snap: QueueSnapshot) {
        snap.version = self.inner.queue_ver.fetch_add(1, Ordering::AcqRel) + 1;
        self.inner.queue_tx.send_replace(snap);
    }

    /// Rebuilds and publishes [`HomeSnapshot`] from SQLite off the async worker thread.
    pub async fn refresh_home(
        &self,
        store: &LibraryStore,
        universe: Universe,
        catalog_shelves: Vec<CatalogShelf>,
    ) -> Result<HomeSnapshot, CoreError> {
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
        let version = self.inner.home_ver.fetch_add(1, Ordering::AcqRel) + 1;
        let snap = HomeSnapshot {
            universe,
            resume_items,
            random_pick,
            recent_items,
            catalog_shelves,
            version,
        };
        self.inner.home_tx.send_replace(snap.clone());
        Ok(snap)
    }

    /// Rebuilds and publishes [`LibrarySnapshot`] from SQLite off the async worker thread.
    pub async fn refresh_library(
        &self,
        store: &LibraryStore,
        universe: Universe,
    ) -> Result<LibrarySnapshot, CoreError> {
        let store = store.clone();
        let (liked_items, collections, recent_history, downloads) =
            tokio::task::spawn_blocking(move || {
                let liked = store.list_liked(universe, 100)?;
                let cols = store.list_collections(universe, None)?;
                let hist = store.recent_history(universe, 50)?;
                let dls = store.list_downloads_for_universe(universe, None)?;
                Ok::<_, CoreError>((liked, cols, hist, dls))
            })
            .await
            .map_err(|e| CoreError::Storage(format!("library refresh task failed: {e}")))??;

        let version = self.inner.library_ver.fetch_add(1, Ordering::AcqRel) + 1;
        let snap = LibrarySnapshot {
            universe,
            liked_items,
            collections,
            recent_history,
            downloads,
            version,
        };
        self.inner.library_tx.send_replace(snap.clone());
        Ok(snap)
    }
}

impl Default for SnapshotHub {
    fn default() -> Self {
        Self::new()
    }
}
