//! Non-blocking async [`PlaybackCoordinator`] actor, minimal [`PlaybackBackend`] platform
//! boundary, [`StreamUrlCache`] respecting `expiresAt`, early debounced pre-resolve, and
//! decoupled playhead clock (`docs/PLAN.md` §5).

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use tokio::sync::{broadcast, mpsc, watch};
use tokio::task::JoinHandle;
use vehicoule_contract::{CandidatesInput, ResolveInput, Stream};
use vehicoule_egress::{CallCancel, EgressClient, GrantToken};

use crate::db::LibraryStore;
use crate::error::CoreError;
use crate::gateway::ProviderGateway;
use crate::matcher::{MatchDecision, MatchTarget, rank_candidates};
use crate::model::{
    AccentSeed, MediaItem, PlaybackProgress, ProviderRef, RefRole, RepeatMode, Universe,
};
use crate::snapshots::{PlayerSnapshot, QueueEntry, QueueSnapshot, SnapshotHub};

const DEFAULT_PRE_RESOLVE_DEBOUNCE: Duration = Duration::from_millis(1_200);
const EXPIRY_SAFETY_MARGIN_MS: i64 = 60_000;
const DEFAULT_STREAM_TTL_MS: i64 = 15 * 60 * 1_000;

/// Policy-enforced playback input handed to a [`PlaybackBackend`].
/// Players never receive raw unguarded URLs (`docs/PLAN.md` §4).
#[derive(Clone)]
pub enum PlaybackSource {
    RemoteStream {
        plugin_id: String,
        url: String,
        egress: EgressClient,
        grant: GrantToken,
        mime: String,
        content_length: Option<u64>,
    },
    LocalFile {
        path: PathBuf,
        allowed_root: Option<PathBuf>,
    },
}

/// High-level player transport state published in [`PlayerSnapshot`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PlaybackState {
    Idle,
    Loading,
    Buffering,
    Playing,
    Paused,
    Error(String),
}

/// High-frequency playhead tick published strictly on its own decoupled `watch` channel.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct PlayheadSnapshot {
    pub position_ms: u64,
    pub buffered_ms: u64,
    pub duration_ms: Option<u64>,
    pub is_playing: bool,
    pub updated_at_ms: i64,
}

/// Event emitted by a [`PlaybackBackend`] back to [`PlaybackCoordinator`].
#[derive(Debug, Clone)]
pub enum BackendEvent {
    StateChanged(PlaybackState),
    Ended,
    Error(CoreError),
}

/// Minimal platform player boundary implemented by Desktop `libmpv`, Android Media3, and tests.
pub trait PlaybackBackend: Send + Sync {
    fn load(&self, source: PlaybackSource) -> Result<(), CoreError>;
    fn play(&self) -> Result<(), CoreError>;
    fn pause(&self) -> Result<(), CoreError>;
    fn stop(&self) -> Result<(), CoreError>;
    fn seek(&self, position_ms: u64) -> Result<(), CoreError>;
    fn set_volume(&self, volume: f32) -> Result<(), CoreError>;
    fn subscribe_events(&self) -> broadcast::Receiver<BackendEvent>;
    fn playhead_watch(&self) -> watch::Receiver<PlayheadSnapshot>;
}

#[derive(Debug, Clone)]
struct CachedStreamEntry {
    streams: Vec<Stream>,
    expires_at_ms: i64,
}

/// Thread-safe stream URL cache honoring `Stream.expires_at` with a safety margin.
#[derive(Clone, Default)]
pub struct StreamUrlCache {
    inner: Arc<Mutex<HashMap<(String, String), CachedStreamEntry>>>,
}

impl StreamUrlCache {
    pub fn new() -> Self {
        Self::default()
    }

    /// Inserts resolved streams for `(plugin_id, provider_id)`.
    pub fn insert(
        &self,
        plugin_id: String,
        provider_id: String,
        streams: Vec<Stream>,
        now_ms: i64,
    ) {
        let expires_at_ms = streams
            .iter()
            .filter_map(|s| s.expires_at)
            .map(normalize_epoch_ms)
            .min()
            .unwrap_or(now_ms.saturating_add(DEFAULT_STREAM_TTL_MS));
        let mut map = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        map.insert(
            (plugin_id, provider_id),
            CachedStreamEntry {
                streams,
                expires_at_ms,
            },
        );
    }

    /// Returns the best non-expired [`Stream`] if cached with at least `EXPIRY_SAFETY_MARGIN_MS`
    /// remaining before `expiresAt`.
    pub fn get_valid(&self, plugin_id: &str, provider_id: &str, now_ms: i64) -> Option<Stream> {
        let mut map = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let key = (plugin_id.to_string(), provider_id.to_string());
        let entry = map.get(&key)?;
        if now_ms.saturating_add(EXPIRY_SAFETY_MARGIN_MS) >= entry.expires_at_ms {
            map.remove(&key);
            return None;
        }
        pick_best_stream(&entry.streams).cloned()
    }

    /// Returns `true` if a non-expired stream is currently cached for `(plugin_id, provider_id)`.
    pub fn contains_valid(&self, plugin_id: &str, provider_id: &str, now_ms: i64) -> bool {
        self.get_valid(plugin_id, provider_id, now_ms).is_some()
    }

    /// Evicts a single cached stream entry (e.g. after HTTP 403/410 playback error).
    pub fn invalidate_item(&self, plugin_id: &str, provider_id: &str) {
        let mut map = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        map.remove(&(plugin_id.to_string(), provider_id.to_string()));
    }

    /// Evicts all cached stream entries belonging to a deactivated plugin.
    pub fn invalidate_plugin(&self, plugin_id: &str) {
        let mut map = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        map.retain(|(pid, _), _| pid != plugin_id);
    }
}

/// Configuration for [`PlaybackCoordinator`].
#[derive(Debug, Clone, Copy)]
pub struct CoordinatorConfig {
    pub pre_resolve_debounce: Duration,
}

impl Default for CoordinatorConfig {
    fn default() -> Self {
        Self {
            pre_resolve_debounce: DEFAULT_PRE_RESOLVE_DEBOUNCE,
        }
    }
}

enum PlaybackCommand {
    SetQueue {
        items: Vec<MediaItem>,
        start_index: usize,
    },
    EnqueueNext(MediaItem),
    EnqueueEnd(MediaItem),
    RemoveAt(usize),
    MoveItem {
        from: usize,
        to: usize,
    },
    ClearQueue,
    Play,
    Pause,
    TogglePlayPause,
    Stop,
    Next,
    Previous,
    JumpTo(usize),
    Seek(u64),
    SetVolume(f32),
    SetRepeatMode(RepeatMode),
    ToggleShuffle,
    InvalidatePlugin(String),
    SetCurrentAccent(AccentSeed),
    Shutdown,
}

enum PersistOp {
    Progress(PlaybackProgress),
    History {
        media_id: crate::model::MediaId,
        started_at_ms: i64,
        played_ms: u64,
        completed: bool,
    },
    AttachPlaybackRef(ProviderRef),
}

enum ResolvedTarget {
    LocalFile(PathBuf),
    Remote {
        plugin_id: String,
        provider_id: String,
        stream: Stream,
    },
}

/// Non-blocking playback coordinator actor handle.
#[derive(Clone)]
pub struct PlaybackCoordinator {
    tx: mpsc::Sender<PlaybackCommand>,
    backend: Arc<dyn PlaybackBackend>,
    snapshots: SnapshotHub,
    stream_cache: StreamUrlCache,
}

impl PlaybackCoordinator {
    /// Spawns the playback coordinator actor and its dedicated non-blocking SQLite writer.
    pub fn spawn(
        store: LibraryStore,
        gateway: Arc<dyn ProviderGateway>,
        backend: Arc<dyn PlaybackBackend>,
        snapshots: SnapshotHub,
        config: CoordinatorConfig,
    ) -> Self {
        let (tx, rx) = mpsc::channel(64);
        let (persist_tx, persist_rx) = mpsc::channel(128);
        let stream_cache = StreamUrlCache::new();

        spawn_persistence_worker(store.clone(), persist_rx);

        let actor = CoordinatorActor {
            store,
            gateway,
            backend: backend.clone(),
            snapshots: snapshots.clone(),
            stream_cache: stream_cache.clone(),
            persist_tx,
            config,
            queue: Vec::new(),
            current_index: None,
            state: PlaybackState::Idle,
            repeat_mode: RepeatMode::Off,
            shuffle: false,
            volume: 1.0,
            accent: AccentSeed::brand_fallback(),
            last_error: None,
            current_started_at_ms: None,
            active_remote: None,
            retried_current_stream: false,
            active_load_cancel: None,
            pre_resolve_task: None,
            pre_resolve_cancel: None,
            pre_resolved_next: false,
        };

        tokio::spawn(actor.run(rx));

        Self {
            tx,
            backend,
            snapshots,
            stream_cache,
        }
    }

    pub fn snapshots(&self) -> &SnapshotHub {
        &self.snapshots
    }

    pub fn stream_cache(&self) -> &StreamUrlCache {
        &self.stream_cache
    }

    /// Decoupled playhead clock (`watch` channel) — never invalidates structural snapshots.
    pub fn playhead_watch(&self) -> watch::Receiver<PlayheadSnapshot> {
        self.backend.playhead_watch()
    }

    pub async fn set_queue(
        &self,
        items: Vec<MediaItem>,
        start_index: usize,
    ) -> Result<(), CoreError> {
        self.send(PlaybackCommand::SetQueue { items, start_index })
            .await
    }

    pub async fn enqueue_next(&self, item: MediaItem) -> Result<(), CoreError> {
        self.send(PlaybackCommand::EnqueueNext(item)).await
    }

    pub async fn enqueue_end(&self, item: MediaItem) -> Result<(), CoreError> {
        self.send(PlaybackCommand::EnqueueEnd(item)).await
    }

    pub async fn remove_at(&self, index: usize) -> Result<(), CoreError> {
        self.send(PlaybackCommand::RemoveAt(index)).await
    }

    pub async fn move_item(&self, from: usize, to: usize) -> Result<(), CoreError> {
        self.send(PlaybackCommand::MoveItem { from, to }).await
    }

    pub async fn clear_queue(&self) -> Result<(), CoreError> {
        self.send(PlaybackCommand::ClearQueue).await
    }

    pub async fn play(&self) -> Result<(), CoreError> {
        self.send(PlaybackCommand::Play).await
    }

    pub async fn pause(&self) -> Result<(), CoreError> {
        self.send(PlaybackCommand::Pause).await
    }

    pub async fn toggle_play_pause(&self) -> Result<(), CoreError> {
        self.send(PlaybackCommand::TogglePlayPause).await
    }

    pub async fn stop(&self) -> Result<(), CoreError> {
        self.send(PlaybackCommand::Stop).await
    }

    pub async fn next(&self) -> Result<(), CoreError> {
        self.send(PlaybackCommand::Next).await
    }

    pub async fn previous(&self) -> Result<(), CoreError> {
        self.send(PlaybackCommand::Previous).await
    }

    pub async fn jump_to(&self, index: usize) -> Result<(), CoreError> {
        self.send(PlaybackCommand::JumpTo(index)).await
    }

    pub async fn seek(&self, position_ms: u64) -> Result<(), CoreError> {
        self.send(PlaybackCommand::Seek(position_ms)).await
    }

    pub async fn set_volume(&self, volume: f32) -> Result<(), CoreError> {
        self.send(PlaybackCommand::SetVolume(volume)).await
    }

    pub async fn set_repeat_mode(&self, mode: RepeatMode) -> Result<(), CoreError> {
        self.send(PlaybackCommand::SetRepeatMode(mode)).await
    }

    pub async fn toggle_shuffle(&self) -> Result<(), CoreError> {
        self.send(PlaybackCommand::ToggleShuffle).await
    }

    pub async fn invalidate_plugin(&self, plugin_id: String) -> Result<(), CoreError> {
        self.send(PlaybackCommand::InvalidatePlugin(plugin_id))
            .await
    }

    pub async fn set_current_accent(&self, accent: AccentSeed) -> Result<(), CoreError> {
        self.send(PlaybackCommand::SetCurrentAccent(accent)).await
    }

    pub async fn shutdown(&self) {
        let _ = self.tx.send(PlaybackCommand::Shutdown).await;
    }

    async fn send(&self, cmd: PlaybackCommand) -> Result<(), CoreError> {
        self.tx
            .send(cmd)
            .await
            .map_err(|_| CoreError::Playback("playback coordinator stopped".into()))
    }
}

struct CoordinatorActor {
    store: LibraryStore,
    gateway: Arc<dyn ProviderGateway>,
    backend: Arc<dyn PlaybackBackend>,
    snapshots: SnapshotHub,
    stream_cache: StreamUrlCache,
    persist_tx: mpsc::Sender<PersistOp>,
    config: CoordinatorConfig,

    queue: Vec<MediaItem>,
    current_index: Option<usize>,
    state: PlaybackState,
    repeat_mode: RepeatMode,
    shuffle: bool,
    volume: f32,
    accent: AccentSeed,
    last_error: Option<CoreError>,
    current_started_at_ms: Option<i64>,
    active_remote: Option<(String, String)>,
    retried_current_stream: bool,

    active_load_cancel: Option<CallCancel>,
    pre_resolve_task: Option<JoinHandle<()>>,
    pre_resolve_cancel: Option<CallCancel>,
    pre_resolved_next: bool,
}

impl CoordinatorActor {
    async fn run(mut self, mut rx: mpsc::Receiver<PlaybackCommand>) {
        let mut backend_events = self.backend.subscribe_events();
        let (pre_done_tx, mut pre_done_rx) = mpsc::channel::<usize>(8);

        self.publish_all();

        loop {
            tokio::select! {
                cmd = rx.recv() => {
                    let Some(cmd) = cmd else { break };
                    if matches!(cmd, PlaybackCommand::Shutdown) {
                        self.cancel_pre_resolve();
                        let _ = self.backend.stop();
                        break;
                    }
                    self.handle_command(cmd, &pre_done_tx).await;
                }
                evt = backend_events.recv() => {
                    match evt {
                        Ok(event) => self.handle_backend_event(event, &pre_done_tx).await,
                        Err(broadcast::error::RecvError::Lagged(_)) => {}
                        Err(broadcast::error::RecvError::Closed) => break,
                    }
                }
                Some(resolved_idx) = pre_done_rx.recv() => {
                    if self.next_queue_index() == Some(resolved_idx) {
                        self.pre_resolved_next = true;
                        self.publish_queue();
                    }
                }
            }
        }
    }

    async fn handle_command(&mut self, cmd: PlaybackCommand, pre_done_tx: &mpsc::Sender<usize>) {
        match cmd {
            PlaybackCommand::SetQueue { items, start_index } => {
                self.flush_current_progress(false);
                self.cancel_pre_resolve();
                self.queue = items;
                if self.queue.is_empty() {
                    self.current_index = None;
                    self.state = PlaybackState::Idle;
                    let _ = self.backend.stop();
                    self.publish_all();
                } else {
                    let idx = start_index.min(self.queue.len() - 1);
                    self.load_index(idx, false).await;
                }
            }
            PlaybackCommand::EnqueueNext(item) => {
                let insert_pos = self
                    .current_index
                    .map_or(0, |i| (i + 1).min(self.queue.len()));
                self.queue.insert(insert_pos, item);
                self.pre_resolved_next = false;
                self.publish_queue();
                if self.state == PlaybackState::Playing {
                    self.schedule_pre_resolve(pre_done_tx);
                }
            }
            PlaybackCommand::EnqueueEnd(item) => {
                self.queue.push(item);
                self.publish_queue();
                if self.state == PlaybackState::Playing && !self.pre_resolved_next {
                    self.schedule_pre_resolve(pre_done_tx);
                }
            }
            PlaybackCommand::RemoveAt(index) => {
                if index >= self.queue.len() {
                    return;
                }
                self.queue.remove(index);
                match self.current_index {
                    Some(cur) if index < cur => self.current_index = Some(cur - 1),
                    Some(cur) if index == cur => {
                        self.cancel_pre_resolve();
                        if self.queue.is_empty() {
                            self.current_index = None;
                            self.state = PlaybackState::Idle;
                            let _ = self.backend.stop();
                        } else {
                            let next = cur.min(self.queue.len() - 1);
                            self.load_index(next, false).await;
                            return;
                        }
                    }
                    _ => {}
                }
                self.pre_resolved_next = false;
                self.publish_all();
            }
            PlaybackCommand::MoveItem { from, to } => {
                if from >= self.queue.len() || to >= self.queue.len() || from == to {
                    return;
                }
                let item = self.queue.remove(from);
                self.queue.insert(to, item);
                if let Some(cur) = self.current_index {
                    self.current_index = Some(if cur == from {
                        to
                    } else if from < cur && to >= cur {
                        cur - 1
                    } else if from > cur && to <= cur {
                        cur + 1
                    } else {
                        cur
                    });
                }
                self.pre_resolved_next = false;
                self.publish_queue();
                if self.state == PlaybackState::Playing {
                    self.schedule_pre_resolve(pre_done_tx);
                }
            }
            PlaybackCommand::ClearQueue => {
                self.flush_current_progress(false);
                self.cancel_pre_resolve();
                self.queue.clear();
                self.current_index = None;
                self.active_remote = None;
                self.state = PlaybackState::Idle;
                self.last_error = None;
                let _ = self.backend.stop();
                self.publish_all();
            }
            PlaybackCommand::Play => {
                if self.current_index.is_none() && !self.queue.is_empty() {
                    self.load_index(0, false).await;
                } else if let Err(err) = self.backend.play() {
                    self.set_error(err);
                }
            }
            PlaybackCommand::Pause => {
                self.flush_current_progress(false);
                if let Err(err) = self.backend.pause() {
                    self.set_error(err);
                }
            }
            PlaybackCommand::TogglePlayPause => {
                if self.state == PlaybackState::Playing {
                    self.flush_current_progress(false);
                    if let Err(err) = self.backend.pause() {
                        self.set_error(err);
                    }
                } else if self.current_index.is_some() {
                    if let Err(err) = self.backend.play() {
                        self.set_error(err);
                    }
                } else if !self.queue.is_empty() {
                    self.load_index(0, false).await;
                }
            }
            PlaybackCommand::Stop => {
                self.flush_current_progress(false);
                self.cancel_pre_resolve();
                self.state = PlaybackState::Idle;
                let _ = self.backend.stop();
                self.publish_player();
            }
            PlaybackCommand::Next => {
                self.flush_current_progress(false);
                self.cancel_pre_resolve();
                if let Some(next_idx) = self.next_queue_index() {
                    self.load_index(next_idx, false).await;
                } else {
                    self.state = PlaybackState::Idle;
                    let _ = self.backend.stop();
                    self.publish_player();
                }
            }
            PlaybackCommand::Previous => {
                self.flush_current_progress(false);
                self.cancel_pre_resolve();
                let pos = self.backend.playhead_watch().borrow().position_ms;
                if pos > 3_000 {
                    let _ = self.backend.seek(0);
                    return;
                }
                if let Some(cur) = self.current_index {
                    if cur > 0 {
                        self.load_index(cur - 1, false).await;
                    } else if self.repeat_mode == RepeatMode::All && !self.queue.is_empty() {
                        self.load_index(self.queue.len() - 1, false).await;
                    } else {
                        let _ = self.backend.seek(0);
                    }
                }
            }
            PlaybackCommand::JumpTo(idx) => {
                if idx < self.queue.len() {
                    self.flush_current_progress(false);
                    self.cancel_pre_resolve();
                    self.load_index(idx, false).await;
                }
            }
            PlaybackCommand::Seek(position_ms) => {
                if let Err(err) = self.backend.seek(position_ms) {
                    self.set_error(err);
                }
            }
            PlaybackCommand::SetVolume(vol) => {
                self.volume = vol.clamp(0.0, 1.0);
                if let Err(err) = self.backend.set_volume(self.volume) {
                    self.set_error(err);
                } else {
                    self.publish_player();
                }
            }
            PlaybackCommand::SetRepeatMode(mode) => {
                self.repeat_mode = mode;
                self.pre_resolved_next = false;
                self.publish_all();
                if self.state == PlaybackState::Playing {
                    self.schedule_pre_resolve(pre_done_tx);
                }
            }
            PlaybackCommand::ToggleShuffle => {
                self.shuffle = !self.shuffle;
                self.pre_resolved_next = false;
                self.publish_all();
                if self.state == PlaybackState::Playing {
                    self.schedule_pre_resolve(pre_done_tx);
                }
            }
            PlaybackCommand::InvalidatePlugin(plugin_id) => {
                self.stream_cache.invalidate_plugin(&plugin_id);
                if self
                    .active_remote
                    .as_ref()
                    .is_some_and(|(pid, _)| pid == &plugin_id)
                {
                    self.cancel_pre_resolve();
                    self.state = PlaybackState::Idle;
                    let _ = self.backend.stop();
                    self.publish_all();
                }
            }
            PlaybackCommand::SetCurrentAccent(accent) => {
                self.accent = accent;
                self.publish_player();
            }
            PlaybackCommand::Shutdown => {}
        }
    }

    async fn handle_backend_event(
        &mut self,
        event: BackendEvent,
        pre_done_tx: &mpsc::Sender<usize>,
    ) {
        match event {
            BackendEvent::StateChanged(new_state) => {
                let entered_playing =
                    new_state == PlaybackState::Playing && self.state != PlaybackState::Playing;
                self.state = new_state;
                if entered_playing {
                    self.last_error = None;
                    self.schedule_pre_resolve(pre_done_tx);
                }
                self.publish_player();
            }
            BackendEvent::Ended => {
                self.flush_current_progress(true);
                self.cancel_pre_resolve();
                if self.repeat_mode == RepeatMode::One
                    && let Some(cur) = self.current_index
                {
                    self.load_index(cur, false).await;
                } else if let Some(next_idx) = self.next_queue_index() {
                    self.load_index(next_idx, false).await;
                } else {
                    self.state = PlaybackState::Idle;
                    self.publish_player();
                }
            }
            BackendEvent::Error(err) => {
                // Single automatic refresh retry if a cached stream URL expired or failed.
                if !self.retried_current_stream
                    && let (Some(cur), Some((pid, prov_id))) =
                        (self.current_index, self.active_remote.clone())
                {
                    self.stream_cache.invalidate_item(&pid, &prov_id);
                    self.retried_current_stream = true;
                    self.load_index(cur, true).await;
                    return;
                }
                self.set_error(err);
            }
        }
    }

    async fn load_index(&mut self, index: usize, is_retry: bool) {
        if let Some(prev) = self.active_load_cancel.take() {
            prev.cancel();
        }
        self.cancel_pre_resolve();
        self.current_index = Some(index);
        self.state = PlaybackState::Loading;
        self.last_error = None;
        self.current_started_at_ms = Some(now_epoch_ms());
        self.retried_current_stream = is_retry;
        self.publish_all();

        let Some(item) = self.queue.get(index).cloned() else {
            return;
        };
        let cancel = CallCancel::new();
        self.active_load_cancel = Some(cancel.clone());

        let resolved = resolve_item(
            &self.store,
            &self.gateway,
            &self.stream_cache,
            &self.persist_tx,
            &item,
            cancel,
        )
        .await;

        let source = match resolved {
            Ok(ResolvedTarget::LocalFile(path)) => {
                self.active_remote = None;
                PlaybackSource::LocalFile {
                    path,
                    allowed_root: None,
                }
            }
            Ok(ResolvedTarget::Remote {
                plugin_id,
                provider_id,
                stream,
            }) => {
                let Some((egress, grant)) = self.gateway.egress_for(&plugin_id) else {
                    self.set_error(CoreError::NoActiveProvider);
                    return;
                };
                self.active_remote = Some((plugin_id.clone(), provider_id));
                PlaybackSource::RemoteStream {
                    plugin_id,
                    url: stream.url,
                    egress,
                    grant,
                    mime: stream.mime,
                    content_length: stream.content_length,
                }
            }
            Err(err) => {
                self.set_error(err);
                return;
            }
        };

        if let Err(err) = self.backend.load(source) {
            self.set_error(err);
        }
    }

    fn schedule_pre_resolve(&mut self, pre_done_tx: &mpsc::Sender<usize>) {
        self.cancel_pre_resolve();
        let Some(next_idx) = self.next_queue_index() else {
            return;
        };
        if Some(next_idx) == self.current_index {
            return;
        }
        let Some(next_item) = self.queue.get(next_idx).cloned() else {
            return;
        };

        let cancel = CallCancel::new();
        self.pre_resolve_cancel = Some(cancel.clone());

        let debounce = self.config.pre_resolve_debounce;
        let store = self.store.clone();
        let gateway = self.gateway.clone();
        let stream_cache = self.stream_cache.clone();
        let persist_tx = self.persist_tx.clone();
        let done_tx = pre_done_tx.clone();

        self.pre_resolve_task = Some(tokio::spawn(async move {
            tokio::select! {
                _ = cancel.cancelled() => return,
                _ = tokio::time::sleep(debounce) => {}
            }
            if cancel.is_cancelled() {
                return;
            }
            if resolve_item(
                &store,
                &gateway,
                &stream_cache,
                &persist_tx,
                &next_item,
                cancel,
            )
            .await
            .is_ok()
            {
                let _ = done_tx.try_send(next_idx);
            }
        }));
    }

    fn cancel_pre_resolve(&mut self) {
        if let Some(cancel) = self.pre_resolve_cancel.take() {
            cancel.cancel();
        }
        if let Some(handle) = self.pre_resolve_task.take() {
            handle.abort();
        }
        self.pre_resolved_next = false;
    }

    fn next_queue_index(&self) -> Option<usize> {
        let cur = self.current_index?;
        if self.queue.is_empty() {
            return None;
        }
        if cur + 1 < self.queue.len() {
            Some(cur + 1)
        } else if self.repeat_mode == RepeatMode::All {
            Some(0)
        } else {
            None
        }
    }

    fn flush_current_progress(&self, completed: bool) {
        let Some(cur_idx) = self.current_index else {
            return;
        };
        let Some(item) = self.queue.get(cur_idx) else {
            return;
        };
        let ph = *self.backend.playhead_watch().borrow();
        let now_ms = now_epoch_ms();
        let _ = self
            .persist_tx
            .try_send(PersistOp::Progress(PlaybackProgress {
                media_id: item.id.clone(),
                position_ms: ph.position_ms,
                duration_ms: ph.duration_ms.or(item.duration_ms),
                completed,
                updated_at_ms: now_ms,
            }));
        if let Some(started_at_ms) = self.current_started_at_ms
            && (ph.position_ms > 0 || completed)
        {
            let _ = self.persist_tx.try_send(PersistOp::History {
                media_id: item.id.clone(),
                started_at_ms,
                played_ms: ph.position_ms,
                completed,
            });
        }
    }

    fn set_error(&mut self, err: CoreError) {
        self.state = PlaybackState::Error(err.to_string());
        self.last_error = Some(err);
        self.publish_player();
    }

    fn publish_all(&self) {
        self.publish_player();
        self.publish_queue();
    }

    fn publish_player(&self) {
        let current_item = self.current_index.and_then(|i| self.queue.get(i)).cloned();
        self.snapshots.publish_player(PlayerSnapshot {
            current_item,
            state: self.state.clone(),
            repeat_mode: self.repeat_mode,
            shuffle: self.shuffle,
            volume: self.volume,
            accent: self.accent,
            last_error: self.last_error.clone(),
            version: 0,
        });
    }

    fn publish_queue(&self) {
        self.snapshots.publish_queue(QueueSnapshot {
            entries: self.queue.iter().map(QueueEntry::from).collect(),
            current_index: self.current_index,
            pre_resolved_next: self.pre_resolved_next,
            version: 0,
        });
    }
}

async fn resolve_item(
    store: &LibraryStore,
    gateway: &Arc<dyn ProviderGateway>,
    stream_cache: &StreamUrlCache,
    persist_tx: &mpsc::Sender<PersistOp>,
    item: &MediaItem,
    cancel: CallCancel,
) -> Result<ResolvedTarget, CoreError> {
    // 1. Load attached provider refs off the async worker thread.
    let store_clone = store.clone();
    let media_id = item.id.clone();
    let refs = tokio::task::spawn_blocking(move || store_clone.refs_for_media(&media_id))
        .await
        .map_err(|e| CoreError::Storage(format!("refs lookup panicked: {e}")))??;

    // 2. Local file fast path (works completely offline).
    if let Some(local_ref) = refs.iter().find(|r| r.role == RefRole::LocalFile) {
        let path = PathBuf::from(&local_ref.provider_item_id);
        if path.is_file() {
            return Ok(ResolvedTarget::LocalFile(path));
        }
    }

    // 3. Direct Playback ref fast path (zero matching when catalog plugin also resolves streams).
    let active = gateway.active_providers();
    let active_playback = |pid: &str| {
        active
            .iter()
            .any(|p| p.id == pid && p.has_capability("resolve-stream"))
    };
    if let Some(pb_ref) = refs
        .iter()
        .find(|r| r.role == RefRole::Playback && active_playback(&r.plugin_id))
    {
        return resolve_with_cache(
            gateway,
            stream_cache,
            &pb_ref.plugin_id,
            &pb_ref.provider_item_id,
            cancel,
        )
        .await;
    }

    // 4. Multi-source / fallback matching via active `candidates` + `resolve-stream` plugin.
    let provider = active
        .into_iter()
        .find(|p| {
            p.supports_universe(Universe::Music)
                && p.has_capability("candidates")
                && p.has_capability("resolve-stream")
        })
        .ok_or(CoreError::NoActiveProvider)?;

    let pinned_override = refs
        .iter()
        .find(|r| r.role == RefRole::Playback && r.pinned_by_user && r.plugin_id == provider.id)
        .map(|r| r.provider_item_id.as_str());

    let cand_out = gateway
        .candidates(
            &provider.id,
            CandidatesInput {
                title: item.title.clone(),
                artists: item.artists.clone(),
                album: item.album.clone(),
                duration_ms: item.duration_ms,
                isrc: item.isrc.clone(),
                verification_only: false,
                limit: 10,
            },
            cancel.clone(),
        )
        .await?;

    let target = MatchTarget {
        title: item.title.clone(),
        artists: item.artists.clone(),
        album: item.album.clone(),
        duration_ms: item.duration_ms,
        isrc: item.isrc.clone(),
        explicit: Some(item.explicit),
    };
    let outcome = rank_candidates(&target, &cand_out.candidates, pinned_override);
    let MatchDecision::AutoAccept {
        candidate_index, ..
    } = outcome.decision
    else {
        return Err(CoreError::NoMatch);
    };
    let chosen_id = cand_out.candidates[candidate_index].provider_id.clone();

    // Persist matched Playback ref asynchronously so future plays skip matching.
    let _ = persist_tx.try_send(PersistOp::AttachPlaybackRef(ProviderRef {
        media_id: item.id.clone(),
        plugin_id: provider.id.clone(),
        role: RefRole::Playback,
        provider_item_id: chosen_id.clone(),
        pinned_by_user: false,
        extra_json: None,
        updated_at_ms: now_epoch_ms(),
    }));

    resolve_with_cache(gateway, stream_cache, &provider.id, &chosen_id, cancel).await
}

async fn resolve_with_cache(
    gateway: &Arc<dyn ProviderGateway>,
    stream_cache: &StreamUrlCache,
    plugin_id: &str,
    provider_id: &str,
    cancel: CallCancel,
) -> Result<ResolvedTarget, CoreError> {
    let now_ms = now_epoch_ms();
    if let Some(stream) = stream_cache.get_valid(plugin_id, provider_id, now_ms) {
        return Ok(ResolvedTarget::Remote {
            plugin_id: plugin_id.to_string(),
            provider_id: provider_id.to_string(),
            stream,
        });
    }

    let resolved = gateway
        .resolve(
            plugin_id,
            ResolveInput {
                provider_id: provider_id.to_string(),
                preferred_client: None,
            },
            cancel,
        )
        .await?;
    let best = pick_best_stream(&resolved.streams)
        .cloned()
        .ok_or_else(|| CoreError::Playback("provider returned no playable streams".into()))?;
    stream_cache.insert(
        plugin_id.to_string(),
        provider_id.to_string(),
        resolved.streams,
        now_epoch_ms(),
    );

    Ok(ResolvedTarget::Remote {
        plugin_id: plugin_id.to_string(),
        provider_id: provider_id.to_string(),
        stream: best,
    })
}

fn spawn_persistence_worker(store: LibraryStore, mut rx: mpsc::Receiver<PersistOp>) {
    tokio::spawn(async move {
        while let Some(first) = rx.recv().await {
            let mut batch = vec![first];
            while let Ok(more) = rx.try_recv() {
                batch.push(more);
            }
            let store_clone = store.clone();
            let _ = tokio::task::spawn_blocking(move || {
                // Coalesce repeated progress writes per MediaId inside the batch.
                let mut latest_progress: HashMap<String, PlaybackProgress> = HashMap::new();
                for op in batch {
                    match op {
                        PersistOp::Progress(p) => {
                            latest_progress.insert(p.media_id.0.clone(), p);
                        }
                        PersistOp::History {
                            media_id,
                            started_at_ms,
                            played_ms,
                            completed,
                        } => {
                            let _ = store_clone.record_play_history(
                                &media_id,
                                started_at_ms,
                                played_ms,
                                completed,
                            );
                        }
                        PersistOp::AttachPlaybackRef(pref) => {
                            let _ = store_clone.attach_provider_ref(&pref);
                        }
                    }
                }
                for prog in latest_progress.into_values() {
                    let _ = store_clone.upsert_progress(&prog);
                }
            })
            .await;
        }
    });
}

fn pick_best_stream(streams: &[Stream]) -> Option<&Stream> {
    streams
        .iter()
        .filter(|s| !s.url.is_empty())
        .max_by_key(|s| s.bitrate.unwrap_or(0))
}

fn normalize_epoch_ms(raw: u64) -> i64 {
    if raw < 10_000_000_000 {
        (raw as i64).saturating_mul(1_000)
    } else {
        raw as i64
    }
}

fn now_epoch_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use vehicoule_contract::{
        CandidatesOutput, CatalogAlbumInput, CatalogAlbumOutput, CatalogArtistInput,
        CatalogArtistOutput, CatalogHomeInput, CatalogHomeOutput, CatalogPlaylistInput,
        CatalogPlaylistOutput, EditionHints, LyricsInput, LyricsOutput, LyricsSearchInput,
        LyricsSearchOutput, ResolveOutput, SearchInput, SearchOutput, TrackCandidate,
    };
    use vehicoule_egress::HostAllowlist;

    use super::*;
    use crate::gateway::{BoxFuture, ProviderDescriptor};
    use crate::model::{MediaId, MediaKind};

    struct FakeBackend {
        events_tx: broadcast::Sender<BackendEvent>,
        playhead_tx: watch::Sender<PlayheadSnapshot>,
        loaded_urls: Mutex<Vec<String>>,
    }

    impl FakeBackend {
        fn new() -> Self {
            let (events_tx, _) = broadcast::channel(32);
            let (playhead_tx, _) = watch::channel(PlayheadSnapshot::default());
            Self {
                events_tx,
                playhead_tx,
                loaded_urls: Mutex::new(Vec::new()),
            }
        }

        fn emit_playhead(&self, position_ms: u64) {
            let _ = self.playhead_tx.send(PlayheadSnapshot {
                position_ms,
                buffered_ms: position_ms + 5_000,
                duration_ms: Some(180_000),
                is_playing: true,
                updated_at_ms: now_epoch_ms(),
            });
        }

        fn emit_ended(&self) {
            let _ = self.events_tx.send(BackendEvent::Ended);
        }
    }

    impl PlaybackBackend for FakeBackend {
        fn load(&self, source: PlaybackSource) -> Result<(), CoreError> {
            if let PlaybackSource::RemoteStream { url, .. } = source {
                self.loaded_urls.lock().unwrap().push(url);
            }
            let _ = self
                .events_tx
                .send(BackendEvent::StateChanged(PlaybackState::Playing));
            Ok(())
        }

        fn play(&self) -> Result<(), CoreError> {
            let _ = self
                .events_tx
                .send(BackendEvent::StateChanged(PlaybackState::Playing));
            Ok(())
        }

        fn pause(&self) -> Result<(), CoreError> {
            let _ = self
                .events_tx
                .send(BackendEvent::StateChanged(PlaybackState::Paused));
            Ok(())
        }

        fn stop(&self) -> Result<(), CoreError> {
            let _ = self
                .events_tx
                .send(BackendEvent::StateChanged(PlaybackState::Idle));
            Ok(())
        }

        fn seek(&self, position_ms: u64) -> Result<(), CoreError> {
            self.emit_playhead(position_ms);
            Ok(())
        }

        fn set_volume(&self, _volume: f32) -> Result<(), CoreError> {
            Ok(())
        }

        fn subscribe_events(&self) -> broadcast::Receiver<BackendEvent> {
            self.events_tx.subscribe()
        }

        fn playhead_watch(&self) -> watch::Receiver<PlayheadSnapshot> {
            self.playhead_tx.subscribe()
        }
    }

    struct MockGateway {
        egress: EgressClient,
        grant: GrantToken,
        resolve_calls: Mutex<Vec<String>>,
        candidate_calls: AtomicUsize,
    }

    impl MockGateway {
        fn new() -> Self {
            Self {
                egress: EgressClient::new(HostAllowlist::parse(&["example.com"]).unwrap()).unwrap(),
                grant: GrantToken::new(),
                resolve_calls: Mutex::new(Vec::new()),
                candidate_calls: AtomicUsize::new(0),
            }
        }
    }

    impl ProviderGateway for MockGateway {
        fn active_providers(&self) -> Vec<ProviderDescriptor> {
            vec![ProviderDescriptor {
                id: "org.vehicoule.ytm".into(),
                name: "YTM".into(),
                version: "0.4.0".into(),
                universes: vec![Universe::Music],
                capabilities: vec![
                    "catalog".into(),
                    "candidates".into(),
                    "resolve-stream".into(),
                ],
            }]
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
            _: &'a str,
            _: CatalogHomeInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogHomeOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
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
            self.candidate_calls.fetch_add(1, Ordering::SeqCst);
            Box::pin(async move {
                Ok(CandidatesOutput {
                    candidates: vec![TrackCandidate {
                        provider_id: format!("matched-{}", input.title),
                        title: input.title,
                        artists: input.artists,
                        album: input.album,
                        duration_ms: input.duration_ms,
                        isrc: input.isrc,
                        artwork_url: None,
                        edition_hints: EditionHints::default(),
                    }],
                })
            })
        }

        fn resolve<'a>(
            &'a self,
            _: &'a str,
            input: ResolveInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<ResolveOutput, CoreError>> {
            self.resolve_calls
                .lock()
                .unwrap()
                .push(input.provider_id.clone());
            Box::pin(async move {
                Ok(ResolveOutput {
                    provider_id: input.provider_id.clone(),
                    streams: vec![Stream {
                        url: format!("https://example.com/{}.opus", input.provider_id),
                        mime: "audio/webm".into(),
                        codec: Some("opus".into()),
                        bitrate: Some(160_000),
                        expires_at: Some((now_epoch_ms() / 1_000 + 3_600) as u64),
                        content_length: Some(1_000_000),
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
            Some((self.egress.clone(), self.grant.clone()))
        }
    }

    fn make_track(store: &LibraryStore, title: &str, playback_id: Option<&str>) -> MediaItem {
        let item = MediaItem {
            id: MediaId::new(),
            universe: Universe::Music,
            kind: MediaKind::Track,
            title: title.into(),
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
        store.upsert_media_item(&item).unwrap();
        if let Some(pid) = playback_id {
            store
                .attach_provider_ref(&ProviderRef {
                    media_id: item.id.clone(),
                    plugin_id: "org.vehicoule.ytm".into(),
                    role: RefRole::Playback,
                    provider_item_id: pid.into(),
                    pinned_by_user: false,
                    extra_json: None,
                    updated_at_ms: 1,
                })
                .unwrap();
        }
        item
    }

    #[test]
    fn stream_url_cache_honors_expiry_margin_and_plugin_invalidation() {
        let cache = StreamUrlCache::new();
        let now_ms = 1_700_000_000_000;
        let stream = Stream {
            url: "https://example.com/a.opus".into(),
            mime: "audio/webm".into(),
            codec: Some("opus".into()),
            bitrate: Some(128_000),
            expires_at: Some(((now_ms + 120_000) / 1_000) as u64),
            content_length: None,
            itag: None,
            is_progressive: Some(true),
        };
        cache.insert("p1".into(), "id1".into(), vec![stream], now_ms);
        assert!(cache.get_valid("p1", "id1", now_ms + 30_000).is_some());
        // Within 60s safety margin -> treated as expired.
        assert!(cache.get_valid("p1", "id1", now_ms + 70_000).is_none());

        cache.insert(
            "p2".into(),
            "id2".into(),
            vec![Stream {
                url: "https://example.com/b.opus".into(),
                mime: "audio/webm".into(),
                codec: None,
                bitrate: None,
                expires_at: None,
                content_length: None,
                itag: None,
                is_progressive: None,
            }],
            now_ms,
        );
        cache.invalidate_plugin("p2");
        assert!(!cache.contains_valid("p2", "id2", now_ms));
    }

    #[tokio::test]
    async fn coordinator_early_pre_resolve_rapid_skip_cancel_and_decoupled_playhead() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = make_track(&store, "One More Time", Some("vid-1"));
        let t2 = make_track(&store, "Aerodynamic", Some("vid-2"));
        let t3 = make_track(&store, "Digital Love", None); // exercises matcher fallback

        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();

        let coord = PlaybackCoordinator::spawn(
            store.clone(),
            gateway.clone(),
            backend.clone(),
            hub.clone(),
            CoordinatorConfig {
                pre_resolve_debounce: Duration::from_millis(60),
            },
        );

        let mut player_rx = hub.subscribe_player();
        let mut queue_rx = hub.subscribe_queue();
        let playhead_rx = coord.playhead_watch();

        // Start queue at track 1, then immediately skip before 60ms debounce fires!
        coord.set_queue(vec![t1, t2, t3], 0).await.unwrap();
        tokio::time::sleep(Duration::from_millis(15)).await;
        coord.next().await.unwrap(); // skips to t2; cancels t2 pre-resolve from t1

        // Wait for t2 to play AND for the 60ms debounce to pre-resolve t3 (via matcher fallback).
        tokio::time::sleep(Duration::from_millis(150)).await;

        assert!(queue_rx.borrow_and_update().pre_resolved_next);
        assert!(
            coord.stream_cache().contains_valid(
                "org.vehicoule.ytm",
                "matched-Digital Love",
                now_epoch_ms()
            ),
            "track 3 should have been pre-resolved into StreamUrlCache"
        );
        assert_eq!(gateway.candidate_calls.load(Ordering::SeqCst), 1);

        // Decoupled playhead ticks MUST NOT bump PlayerSnapshot.version.
        let ver_before = player_rx.borrow_and_update().version;
        backend.emit_playhead(42_000);
        tokio::time::sleep(Duration::from_millis(20)).await;
        assert_eq!(playhead_rx.borrow().position_ms, 42_000);
        assert_eq!(player_rx.borrow().version, ver_before);

        // Track 2 ends -> advances to pre-resolved track 3 using StreamUrlCache (no extra resolve).
        let resolves_before = gateway.resolve_calls.lock().unwrap().len();
        backend.emit_ended();
        tokio::time::sleep(Duration::from_millis(80)).await;
        assert_eq!(
            gateway.resolve_calls.lock().unwrap().len(),
            resolves_before,
            "advancing to pre-resolved track 3 must hit StreamUrlCache"
        );

        // Non-blocking persistence wrote progress & history to SQLite.
        let hist = store.recent_history(Universe::Music, 10).unwrap();
        assert!(!hist.is_empty());

        coord.shutdown().await;
    }
}
