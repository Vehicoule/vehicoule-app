//! Thin Tokio ↔ GPUI bridge (`docs/PLAN.md` §5, `docs/NOTES.md`).

use std::future::Future;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use gpui_kit::{App, AppContext, AsyncApp, Context, Entity, Global, Task, WeakEntity};
use tokio::runtime::{Builder, Runtime};
use tokio::sync::{broadcast, watch};
use vehicoule_core::{
    ArtworkCache, BackendEvent, CoordinatorConfig, CoreError, HomeSnapshot, LibrarySnapshot,
    LibraryStore, OfflineProviderGateway, PlaybackBackend, PlaybackCoordinator, PlaybackSource,
    PlayerSnapshot, PlayheadSnapshot, QueueSnapshot, SnapshotHub,
};
use vehicoule_playback_desktop::{MpvConfig, MpvPlaybackBackend};
use vehicoule_plugins_host::{Limits, PluginRuntime};

/// Desktop application host stored as a GPUI [`Global`].
/// [`Drop`] shuts down `coordinator` before tearing down `runtime` so `libmpv` never
/// tears down from a Tokio worker thread or against a closed runtime.
pub struct DesktopHost {
    plugins: Arc<PluginRuntime>,
    library: LibraryStore,
    artwork: Arc<ArtworkCache>,
    snapshots: SnapshotHub,
    coordinator: Option<PlaybackCoordinator>,
    runtime: Option<Runtime>,
}

impl Global for DesktopHost {}

impl Drop for DesktopHost {
    fn drop(&mut self) {
        if let Some(rt) = self.runtime.as_ref()
            && let Some(coord) = self.coordinator.as_ref()
        {
            let _ = rt.block_on(async {
                tokio::time::timeout(Duration::from_millis(500), coord.shutdown()).await
            });
        }
        // Drop coordinator (releasing `MpvPlaybackBackend`) while runtime is still alive.
        drop(self.coordinator.take());
        if let Some(rt) = self.runtime.take() {
            rt.shutdown_timeout(Duration::from_millis(250));
        }
    }
}

impl DesktopHost {
    pub fn open(data_dir: impl AsRef<Path>) -> Result<Self, CoreError> {
        let root = data_dir.as_ref();
        std::fs::create_dir_all(root)?;
        Self::build(
            LibraryStore::open(root.join("library.sqlite"))?,
            root.join("artwork"),
            Some(root.join("trust")),
            true,
        )
    }

    pub fn open_headless(cache_dir: impl AsRef<Path>) -> Result<Self, CoreError> {
        Self::build(
            LibraryStore::open_in_memory()?,
            cache_dir.as_ref().to_path_buf(),
            None,
            false,
        )
    }

    fn build(
        library: LibraryStore,
        artwork_dir: PathBuf,
        trust_dir: Option<PathBuf>,
        try_mpv: bool,
    ) -> Result<Self, CoreError> {
        let runtime = Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("vehicoule-tokio")
            .enable_all()
            .build()
            .map_err(|e| CoreError::Io(format!("tokio runtime init failed: {e}")))?;
        let backend: Arc<dyn PlaybackBackend> = if try_mpv {
            match MpvPlaybackBackend::new(runtime.handle().clone(), MpvConfig::default()) {
                Ok(mpv) => Arc::new(mpv),
                Err(_) => Arc::new(NullBackend::new()),
            }
        } else {
            Arc::new(NullBackend::new())
        };
        let artwork = Arc::new(ArtworkCache::new(artwork_dir, 64 * 1024 * 1024)?);
        let plugins = Arc::new(PluginRuntime::with_trust_dir(Limits::default(), trust_dir));
        let snapshots = SnapshotHub::new();
        let coordinator = {
            let _guard = runtime.enter();
            PlaybackCoordinator::spawn(
                library.clone(),
                Arc::new(OfflineProviderGateway),
                backend,
                snapshots.clone(),
                CoordinatorConfig::default(),
            )
        };
        Ok(Self {
            plugins,
            library,
            artwork,
            snapshots,
            coordinator: Some(coordinator),
            runtime: Some(runtime),
        })
    }

    pub fn library(&self) -> &LibraryStore {
        &self.library
    }
    pub fn artwork(&self) -> &Arc<ArtworkCache> {
        &self.artwork
    }
    pub fn plugins(&self) -> &Arc<PluginRuntime> {
        &self.plugins
    }
    pub fn snapshots(&self) -> &SnapshotHub {
        &self.snapshots
    }
    pub fn coordinator(&self) -> &PlaybackCoordinator {
        self.coordinator.as_ref().expect("host live until Drop")
    }

    /// Spawns a command on Tokio without ever blocking GPUI's foreground thread.
    pub fn spawn_command<F: Future<Output = ()> + Send + 'static>(&self, fut: F) {
        if let Some(rt) = self.runtime.as_ref() {
            rt.spawn(fut);
        }
    }

    /// Creates the 5 leaf GPUI store entities bound to independent `watch` channels.
    pub fn create_stores(&self, cx: &mut App) -> ScopedStores {
        ScopedStores {
            home: cx.new(|cx| HomeStore::new(self.snapshots.subscribe_home(), cx)),
            library: cx.new(|cx| LibraryStoreView::new(self.snapshots.subscribe_library(), cx)),
            player: cx.new(|cx| PlayerStore::new(self.snapshots.subscribe_player(), cx)),
            queue: cx.new(|cx| QueueStore::new(self.snapshots.subscribe_queue(), cx)),
            playhead: cx.new(|cx| PlayheadStore::new(self.coordinator().playhead_watch(), cx)),
        }
    }
}

/// Scoped leaf GPUI store consuming one `watch::Receiver<T>` and notifying only itself.
pub struct ScopedStore<T> {
    snapshot: T,
    _task: Task<()>,
}

impl<T: Clone + Send + Sync + 'static> ScopedStore<T> {
    pub fn new(mut rx: watch::Receiver<T>, cx: &mut Context<Self>) -> Self {
        let snapshot = rx.borrow_and_update().clone();
        let _task = cx.spawn(async move |this: WeakEntity<Self>, cx: &mut AsyncApp| {
            while rx.changed().await.is_ok() {
                let next = rx.borrow_and_update().clone();
                if this
                    .update(cx, |s, cx| {
                        s.snapshot = next;
                        cx.notify();
                    })
                    .is_err()
                {
                    break;
                }
            }
        });
        Self { snapshot, _task }
    }

    pub fn snapshot(&self) -> &T {
        &self.snapshot
    }
}

pub type HomeStore = ScopedStore<HomeSnapshot>;
pub type LibraryStoreView = ScopedStore<LibrarySnapshot>;
pub type PlayerStore = ScopedStore<PlayerSnapshot>;
pub type QueueStore = ScopedStore<QueueSnapshot>;
pub type PlayheadStore = ScopedStore<PlayheadSnapshot>;

#[derive(Clone)]
pub struct ScopedStores {
    pub home: Entity<HomeStore>,
    pub library: Entity<LibraryStoreView>,
    pub player: Entity<PlayerStore>,
    pub queue: Entity<QueueStore>,
    pub playhead: Entity<PlayheadStore>,
}

pub fn default_data_dir() -> PathBuf {
    #[cfg(target_os = "macos")]
    if let Ok(home) = std::env::var("HOME") {
        return PathBuf::from(home).join("Library/Application Support/Vehicoule");
    }
    std::env::var("XDG_DATA_HOME")
        .ok()
        .filter(|v| !v.is_empty())
        .map(|d| PathBuf::from(d).join("vehicoule"))
        .or_else(|| {
            std::env::var("HOME")
                .ok()
                .map(|h| PathBuf::from(h).join(".local/share/vehicoule"))
        })
        .unwrap_or_else(|| std::env::temp_dir().join("vehicoule"))
}

struct NullBackend {
    events: broadcast::Sender<BackendEvent>,
    playhead: watch::Sender<PlayheadSnapshot>,
}

impl NullBackend {
    fn new() -> Self {
        Self {
            events: broadcast::channel(16).0,
            playhead: watch::channel(Default::default()).0,
        }
    }
}

impl PlaybackBackend for NullBackend {
    fn load(&self, _: PlaybackSource) -> Result<(), CoreError> {
        Ok(())
    }
    fn play(&self) -> Result<(), CoreError> {
        Ok(())
    }
    fn pause(&self) -> Result<(), CoreError> {
        Ok(())
    }
    fn stop(&self) -> Result<(), CoreError> {
        self.playhead.send_replace(Default::default());
        Ok(())
    }
    fn seek(&self, ms: u64) -> Result<(), CoreError> {
        self.playhead.send_modify(|p| p.position_ms = ms);
        Ok(())
    }
    fn set_volume(&self, _: f32) -> Result<(), CoreError> {
        Ok(())
    }
    fn subscribe_events(&self) -> broadcast::Receiver<BackendEvent> {
        self.events.subscribe()
    }
    fn playhead_watch(&self) -> watch::Receiver<PlayheadSnapshot> {
        self.playhead.subscribe()
    }
}
