//! Non-blocking async [`PlaybackCoordinator`] actor, minimal [`PlaybackBackend`] platform
//! boundary, [`StreamUrlCache`] respecting `expiresAt`, early debounced pre-resolve, and
//! decoupled playhead clock (`docs/PLAN.md` §5).

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use tokio::sync::{broadcast, mpsc, oneshot, watch};
use tokio::task::JoinHandle;
use uuid::Uuid;
use vehicoule_contract::{CandidatesInput, ResolveInput, Stream, TrackCandidate};
use vehicoule_egress::{CallCancel, EgressClient, EgressError, GrantToken};

use crate::db::LibraryStore;
use crate::error::CoreError;
use crate::gateway::{BoxFuture, ProviderGateway};
use crate::matcher::{
    AudioVerificationOutcome, MatchDecision, MatchTarget, apply_audio_verification, rank_candidates,
};
use crate::model::{
    AccentSeed, MediaId, MediaItem, PlaybackProgress, ProviderRef, RefRole, RepeatMode,
};
use crate::snapshots::{PlayerSnapshot, QueueEntry, QueueSnapshot, SnapshotHub};

const DEFAULT_PRE_RESOLVE_DEBOUNCE: Duration = Duration::from_millis(1_200);
const EXPIRY_SAFETY_MARGIN_MS: i64 = 60_000;
const DEFAULT_STREAM_TTL_MS: i64 = 15 * 60 * 1_000;
const MAX_CACHED_STREAMS: usize = 256;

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
/// Typed error details live solely in [`PlayerSnapshot::last_error`] (never UI prose).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PlaybackState {
    Idle,
    Loading,
    Buffering,
    Playing,
    Paused,
    Error,
}

/// High-frequency playhead tick published strictly on its own decoupled `watch` channel.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct PlayheadSnapshot {
    pub load_id: u64,
    pub confirmed: bool,
    pub ended: bool,
    pub position_ms: u64,
    pub buffered_ms: u64,
    pub duration_ms: Option<u64>,
    pub is_playing: bool,
    pub updated_at_ms: i64,
}

impl PlayheadSnapshot {
    pub fn for_load(self, load_id: Option<u64>) -> Self {
        if load_id == Some(self.load_id) {
            self
        } else {
            Self {
                load_id: load_id.unwrap_or(0),
                ..Self::default()
            }
        }
    }
}

/// Event emitted by a [`PlaybackBackend`] back to [`PlaybackCoordinator`].
#[derive(Debug, Clone)]
pub enum BackendEvent {
    Loaded(u64),
    StateChanged(u64, PlaybackState),
    Ended(u64),
    Error(u64, CoreError),
}

impl BackendEvent {
    fn load_id(&self) -> u64 {
        match self {
            Self::Loaded(id) | Self::StateChanged(id, _) | Self::Ended(id) | Self::Error(id, _) => {
                *id
            }
        }
    }
}

/// Minimal platform player boundary implemented by Desktop `libmpv`, Android Media3, and tests.
pub trait PlaybackBackend: Send + Sync {
    fn load(
        &self,
        load_id: u64,
        source: PlaybackSource,
        start_paused: bool,
    ) -> Result<(), CoreError>;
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
    stream: Stream,
    grant: GrantToken,
    expires_at_ms: i64,
    cached_at_ms: i64,
}

/// Bounded thread-safe stream URL cache honoring `Stream.expires_at` with a 60 s safety margin.
#[derive(Clone, Default)]
pub struct StreamUrlCache {
    inner: Arc<Mutex<HashMap<(String, String), CachedStreamEntry>>>,
}

impl StreamUrlCache {
    pub fn new() -> Self {
        Self::default()
    }

    /// Inserts the best playable stream for `(plugin_id, provider_id)`, computing expiry from
    /// that selected stream and pruning expired or excess entries.
    pub fn insert(
        &self,
        plugin_id: String,
        provider_id: String,
        streams: Vec<Stream>,
        now_ms: i64,
        grant: GrantToken,
    ) {
        let Some(best) = pick_best_stream(&streams).cloned() else {
            return;
        };
        let expires_at_ms = best
            .expires_at
            .map(normalize_epoch_ms)
            .unwrap_or(now_ms.saturating_add(DEFAULT_STREAM_TTL_MS));
        let mut map = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if grant.is_revoked() {
            return;
        }
        map.retain(|_, v| {
            !v.grant.is_revoked()
                && now_ms.saturating_add(EXPIRY_SAFETY_MARGIN_MS) < v.expires_at_ms
        });
        if map.len() >= MAX_CACHED_STREAMS
            && let Some(oldest_key) = map
                .iter()
                .min_by_key(|(_, v)| v.cached_at_ms)
                .map(|(k, _)| k.clone())
        {
            map.remove(&oldest_key);
        }
        map.insert(
            (plugin_id, provider_id),
            CachedStreamEntry {
                stream: best,
                grant,
                expires_at_ms,
                cached_at_ms: now_ms,
            },
        );
    }

    /// Returns the cached [`Stream`] if it has at least `EXPIRY_SAFETY_MARGIN_MS` remaining.
    fn get_valid_entry(
        &self,
        plugin_id: &str,
        provider_id: &str,
        now_ms: i64,
    ) -> Option<CachedStreamEntry> {
        let mut map = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let key = (plugin_id.to_string(), provider_id.to_string());
        let entry = map.get(&key)?;
        if entry.grant.is_revoked()
            || now_ms.saturating_add(EXPIRY_SAFETY_MARGIN_MS) >= entry.expires_at_ms
        {
            map.remove(&key);
            return None;
        }
        Some(entry.clone())
    }

    pub fn get_valid(&self, plugin_id: &str, provider_id: &str, now_ms: i64) -> Option<Stream> {
        self.get_valid_entry(plugin_id, provider_id, now_ms)
            .map(|entry| entry.stream)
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

type AudioVerifierFn = dyn Fn(&MediaItem, &TrackCandidate) -> BoxFuture<'static, AudioVerificationOutcome>
    + Send
    + Sync;

/// Optional acoustic verification hook invoked only when the deterministic matcher returns
/// [`MatchDecision::NeedsAudioVerification`].
///
/// When unset (`None`), verification resolves as [`AudioVerificationOutcome::Unavailable`],
/// which maps via [`apply_audio_verification`] to [`MatchDecision::NeedsReview`] and surfaces
/// [`CoreError::MatchNeedsReview`] without auto-playing an unverified candidate.
#[derive(Clone)]
pub struct AudioVerifier(Arc<AudioVerifierFn>);

impl AudioVerifier {
    pub fn new<F>(f: F) -> Self
    where
        F: Fn(&MediaItem, &TrackCandidate) -> BoxFuture<'static, AudioVerificationOutcome>
            + Send
            + Sync
            + 'static,
    {
        Self(Arc::new(f))
    }

    pub fn verify(
        &self,
        item: &MediaItem,
        candidate: &TrackCandidate,
    ) -> BoxFuture<'static, AudioVerificationOutcome> {
        (self.0)(item, candidate)
    }
}

impl std::fmt::Debug for AudioVerifier {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("AudioVerifier(..)")
    }
}

/// Configuration for [`PlaybackCoordinator`].
#[derive(Debug, Clone)]
pub struct CoordinatorConfig {
    pub pre_resolve_debounce: Duration,
    /// Authorized local directories (downloads + watched folders). Local files outside these
    /// roots (or when this list is empty) are refused fail-closed before reaching the backend.
    pub allowed_local_roots: Vec<PathBuf>,
    /// Optional verifier for [`MatchDecision::NeedsAudioVerification`]. Defaults to `None`
    /// (`AudioVerificationOutcome::Unavailable`, which surfaces [`CoreError::MatchNeedsReview`]).
    pub audio_verifier: Option<AudioVerifier>,
}

impl Default for CoordinatorConfig {
    fn default() -> Self {
        Self {
            pre_resolve_debounce: DEFAULT_PRE_RESOLVE_DEBOUNCE,
            allowed_local_roots: Vec::new(),
            audio_verifier: None,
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
    Seek {
        position_ms: u64,
        load_id: Option<u64>,
    },
    SetVolume(f32),
    SetRepeatMode(RepeatMode),
    ToggleShuffle,
    InvalidatePlugin {
        plugin_id: String,
        ack: oneshot::Sender<()>,
    },
    SetCurrentAccent {
        media_id: MediaId,
        accent: AccentSeed,
    },
    #[cfg(test)]
    FlushPersistence(oneshot::Sender<Result<(), CoreError>>),
    Shutdown(oneshot::Sender<Result<(), CoreError>>),
}

enum PersistOp {
    Playback {
        progress: PlaybackProgress,
        history_started_at_ms: Option<i64>,
    },
    AttachPlaybackRef(Box<ProviderRef>, GrantToken),
    Fence(oneshot::Sender<Result<(), CoreError>>),
}

enum ResolvedTarget {
    LocalFile {
        path: PathBuf,
        allowed_root: Option<PathBuf>,
    },
    Remote {
        plugin_id: String,
        provider_id: String,
        stream: Stream,
        egress: EgressClient,
        grant: GrantToken,
        matched_ref: Option<Box<ProviderRef>>,
    },
}

struct LoadedTrack {
    load_id: u64,
    confirmed: bool,
    matched_ref: Option<(Box<ProviderRef>, GrantToken)>,
    media_id: MediaId,
    duration_ms: Option<u64>,
    started_at_ms: i64,
    history_recorded: bool,
}

struct LoadCompletion {
    generation: u64,
    media_id: MediaId,
    duration_ms: Option<u64>,
    result: Result<ResolvedTarget, CoreError>,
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
            backend_events: backend.subscribe_events(),
            snapshots: snapshots.clone(),
            stream_cache: stream_cache.clone(),
            persist_tx,
            config,
            queue: Vec::new(),
            shuffle_order: Vec::new(),
            current_index: None,
            loaded_track: None,
            state: PlaybackState::Idle,
            repeat_mode: RepeatMode::Off,
            shuffle: false,
            volume: 1.0,
            accent: AccentSeed::brand_fallback(),
            last_error: None,
            wants_pause: false,
            active_remote: None,
            retried_current_stream: false,
            load_gen: 0,
            load_in_flight: false,
            active_load_cancel: None,
            active_load_task: None,
            pre_resolve_gen: 0,
            pre_resolve_task: None,
            pre_resolve_cancel: None,
            pre_resolved_next: false,
            plugin_epoch: 0,
            load_started_plugin_epoch: 0,
            invalidated_plugin_epochs: HashMap::new(),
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
        self.send(PlaybackCommand::Seek {
            position_ms,
            load_id: None,
        })
        .await
    }

    pub async fn seek_for_load(&self, load_id: u64, position_ms: u64) -> Result<(), CoreError> {
        self.send(PlaybackCommand::Seek {
            position_ms,
            load_id: Some(load_id),
        })
        .await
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
        self.stream_cache.invalidate_plugin(&plugin_id);
        let (ack, ack_rx) = oneshot::channel();
        self.send(PlaybackCommand::InvalidatePlugin { plugin_id, ack })
            .await?;
        let _ = ack_rx.await;
        Ok(())
    }

    pub async fn set_current_accent(
        &self,
        media_id: MediaId,
        accent: AccentSeed,
    ) -> Result<(), CoreError> {
        self.send(PlaybackCommand::SetCurrentAccent { media_id, accent })
            .await
    }

    #[cfg(test)]
    async fn flush_persistence(&self) {
        let (tx, rx) = oneshot::channel();
        if self
            .send(PlaybackCommand::FlushPersistence(tx))
            .await
            .is_ok()
        {
            rx.await.unwrap().unwrap();
        }
    }

    pub async fn shutdown(&self) -> Result<(), CoreError> {
        let (ack_tx, ack_rx) = oneshot::channel();
        self.send(PlaybackCommand::Shutdown(ack_tx)).await?;
        ack_rx
            .await
            .map_err(|_| CoreError::Playback("playback shutdown interrupted".into()))?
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
    backend_events: broadcast::Receiver<BackendEvent>,
    snapshots: SnapshotHub,
    stream_cache: StreamUrlCache,
    persist_tx: mpsc::Sender<PersistOp>,
    config: CoordinatorConfig,

    queue: Vec<MediaItem>,
    shuffle_order: Vec<usize>,
    current_index: Option<usize>,
    loaded_track: Option<LoadedTrack>,
    state: PlaybackState,
    repeat_mode: RepeatMode,
    shuffle: bool,
    volume: f32,
    accent: AccentSeed,
    last_error: Option<CoreError>,
    wants_pause: bool,
    active_remote: Option<(String, String)>,
    retried_current_stream: bool,

    load_gen: u64,
    load_in_flight: bool,
    active_load_cancel: Option<CallCancel>,
    active_load_task: Option<JoinHandle<()>>,
    pre_resolve_gen: u64,
    pre_resolve_task: Option<JoinHandle<()>>,
    pre_resolve_cancel: Option<CallCancel>,
    pre_resolved_next: bool,
    plugin_epoch: u64,
    load_started_plugin_epoch: u64,
    invalidated_plugin_epochs: HashMap<String, u64>,
}

impl CoordinatorActor {
    async fn run(mut self, mut rx: mpsc::Receiver<PlaybackCommand>) {
        let (load_done_tx, mut load_done_rx) = mpsc::channel::<LoadCompletion>(16);
        let (pre_done_tx, mut pre_done_rx) = mpsc::channel::<(u64, MediaId)>(8);

        self.publish_all();

        let shutdown_ack = loop {
            tokio::select! {
                biased;
                cmd = rx.recv() => {
                    let Some(cmd) = cmd else { break None };
                    if let PlaybackCommand::Shutdown(ack) = cmd {
                        break Some(ack);
                    }
                    self.handle_command(cmd, &load_done_tx, &pre_done_tx).await;
                }
                Some(done) = load_done_rx.recv() => {
                    self.handle_load_completion(done);
                }
                evt = self.backend_events.recv() => {
                    match evt {
                        Ok(event) => self.handle_backend_event(event, &load_done_tx, &pre_done_tx).await,
                        Err(broadcast::error::RecvError::Lagged(_)) => {}
                        Err(broadcast::error::RecvError::Closed) => break None,
                    }
                }
                Some((pre_gen, resolved_media_id)) = pre_done_rx.recv() => {
                    self.handle_pre_resolve_completion(pre_gen, resolved_media_id);
                }
            }
        };

        self.cancel_active_load();
        self.cancel_pre_resolve();
        self.flush_current_progress(false, true).await;
        let _ = self.backend.stop();
        let (fence_tx, fence_rx) = oneshot::channel();
        let result = if self
            .persist_tx
            .send(PersistOp::Fence(fence_tx))
            .await
            .is_ok()
        {
            fence_rx
                .await
                .unwrap_or_else(|_| Err(CoreError::Storage("playback writer stopped".into())))
        } else {
            Err(CoreError::Storage("playback writer stopped".into()))
        };

        // Drop the actor (and its `Arc<dyn PlaybackBackend>`) on a blocking thread so native
        // backend teardown (e.g. `mpv_terminate_destroy`) finishes cleanly while Tokio workers
        // remain alive, before acknowledging shutdown to the caller.
        let _ = tokio::task::spawn_blocking(move || drop(self)).await;
        if let Some(ack) = shutdown_ack {
            let _ = ack.send(result);
        }
    }

    fn handle_pre_resolve_completion(&mut self, pre_gen: u64, resolved_media_id: MediaId) {
        if pre_gen != self.pre_resolve_gen || self.state != PlaybackState::Playing {
            return;
        }
        let next_id = self
            .next_queue_index()
            .and_then(|i| self.queue.get(i))
            .map(|m| &m.id);
        if next_id == Some(&resolved_media_id) {
            self.pre_resolved_next = true;
            self.publish_queue();
        }
    }

    async fn handle_command(
        &mut self,
        cmd: PlaybackCommand,
        load_done_tx: &mpsc::Sender<LoadCompletion>,
        pre_done_tx: &mpsc::Sender<(u64, MediaId)>,
    ) {
        match cmd {
            PlaybackCommand::SetQueue { items, start_index } => {
                self.flush_current_progress(false, true).await;
                self.cancel_pre_resolve();
                self.wants_pause = false;
                self.queue = items;
                self.accent = AccentSeed::brand_fallback();
                if self.queue.is_empty() {
                    self.cancel_active_load();
                    self.shuffle_order.clear();
                    self.current_index = None;
                    self.loaded_track = None;
                    self.active_remote = None;
                    self.state = PlaybackState::Idle;
                    let _ = self.backend.stop();
                    self.publish_all();
                } else {
                    let idx = start_index.min(self.queue.len() - 1);
                    self.rebuild_shuffle_order(Some(idx));
                    self.start_load_index(idx, false, load_done_tx);
                }
            }
            PlaybackCommand::EnqueueNext(item) => {
                let insert_pos = self
                    .current_index
                    .map_or(0, |i| (i + 1).min(self.queue.len()));
                self.queue.insert(insert_pos, item);
                self.rebuild_shuffle_order(self.current_index);
                self.pre_resolved_next = false;
                self.publish_queue();
                if self.state == PlaybackState::Playing {
                    self.schedule_pre_resolve(pre_done_tx);
                }
            }
            PlaybackCommand::EnqueueEnd(item) => {
                self.queue.push(item);
                self.rebuild_shuffle_order(self.current_index);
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
                        self.flush_current_progress(false, true).await;
                        self.loaded_track = None;
                        self.accent = AccentSeed::brand_fallback();
                        self.cancel_pre_resolve();
                        if self.queue.is_empty() {
                            self.cancel_active_load();
                            self.shuffle_order.clear();
                            self.current_index = None;
                            self.active_remote = None;
                            self.state = PlaybackState::Idle;
                            let _ = self.backend.stop();
                        } else {
                            let next = cur.min(self.queue.len() - 1);
                            self.rebuild_shuffle_order(Some(next));
                            self.start_load_index(next, false, load_done_tx);
                            return;
                        }
                    }
                    _ => {}
                }
                self.rebuild_shuffle_order(self.current_index);
                self.cancel_pre_resolve();
                self.publish_all();
                if self.state == PlaybackState::Playing {
                    self.schedule_pre_resolve(pre_done_tx);
                }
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
                self.rebuild_shuffle_order(self.current_index);
                self.pre_resolved_next = false;
                self.publish_queue();
                if self.state == PlaybackState::Playing {
                    self.schedule_pre_resolve(pre_done_tx);
                }
            }
            PlaybackCommand::ClearQueue => {
                self.flush_current_progress(false, true).await;
                self.cancel_active_load();
                self.cancel_pre_resolve();
                self.queue.clear();
                self.shuffle_order.clear();
                self.current_index = None;
                self.loaded_track = None;
                self.accent = AccentSeed::brand_fallback();
                self.active_remote = None;
                self.state = PlaybackState::Idle;
                self.last_error = None;
                let _ = self.backend.stop();
                self.publish_all();
            }
            PlaybackCommand::Play => {
                self.wants_pause = false;
                if self.current_index.is_none() && !self.queue.is_empty() {
                    self.rebuild_shuffle_order(Some(0));
                    self.start_load_index(0, false, load_done_tx);
                } else if self.state == PlaybackState::Idle
                    && let Some(idx) = self.current_index
                {
                    self.start_load_index(idx, false, load_done_tx);
                } else if !self.load_in_flight
                    && let Err(err) = self.backend.play()
                {
                    self.set_error(err);
                }
            }
            PlaybackCommand::Pause => {
                self.wants_pause = true;
                // Save resume progress only; do not duplicate play_history rows on pause.
                self.flush_current_progress(false, false).await;
                if let Err(err) = self.backend.pause() {
                    self.set_error(err);
                }
            }
            PlaybackCommand::TogglePlayPause => {
                if self.load_in_flight
                    || self
                        .loaded_track
                        .as_ref()
                        .is_some_and(|track| !track.confirmed)
                {
                    self.wants_pause = !self.wants_pause;
                    if self
                        .loaded_track
                        .as_ref()
                        .is_some_and(|track| !track.confirmed)
                    {
                        let result = if self.wants_pause {
                            self.backend.pause()
                        } else {
                            self.backend.play()
                        };
                        if let Err(error) = result {
                            self.set_error(error);
                        }
                    }
                    return;
                }
                if self.state == PlaybackState::Playing {
                    self.wants_pause = true;
                    self.flush_current_progress(false, false).await;
                    if let Err(err) = self.backend.pause() {
                        self.set_error(err);
                    }
                } else if self.state == PlaybackState::Idle
                    && let Some(idx) = self.current_index
                {
                    self.wants_pause = false;
                    self.start_load_index(idx, false, load_done_tx);
                } else if self.current_index.is_some() {
                    self.wants_pause = false;
                    if !self.load_in_flight
                        && let Err(err) = self.backend.play()
                    {
                        self.set_error(err);
                    }
                } else if !self.queue.is_empty() {
                    self.wants_pause = false;
                    self.rebuild_shuffle_order(Some(0));
                    self.start_load_index(0, false, load_done_tx);
                }
            }
            PlaybackCommand::Stop => {
                self.wants_pause = false;
                self.flush_current_progress(false, true).await;
                self.cancel_active_load();
                self.cancel_pre_resolve();
                self.loaded_track = None;
                self.active_remote = None;
                self.state = PlaybackState::Idle;
                self.last_error = None;
                let _ = self.backend.stop();
                self.publish_player();
            }
            PlaybackCommand::Next => {
                self.flush_current_progress(false, true).await;
                self.cancel_pre_resolve();
                if let Some(next_idx) = self.next_queue_index() {
                    self.start_load_index(next_idx, false, load_done_tx);
                } else {
                    self.cancel_active_load();
                    self.loaded_track = None;
                    self.active_remote = None;
                    self.state = PlaybackState::Idle;
                    let _ = self.backend.stop();
                    self.publish_player();
                }
            }
            PlaybackCommand::Previous => {
                let pos = self.backend.playhead_watch().borrow().position_ms;
                if self.loaded_track.is_some() && pos > 3_000 {
                    // Restart current track without discarding pre-resolved next track.
                    self.flush_current_progress(false, false).await;
                    let _ = self.backend.seek(0);
                    return;
                }
                if let Some(prev_idx) = self.prev_queue_index() {
                    self.flush_current_progress(false, true).await;
                    self.cancel_pre_resolve();
                    self.start_load_index(prev_idx, false, load_done_tx);
                } else if self.loaded_track.is_some() {
                    self.flush_current_progress(false, false).await;
                    let _ = self.backend.seek(0);
                }
            }
            PlaybackCommand::JumpTo(idx) => {
                if idx < self.queue.len() {
                    self.flush_current_progress(false, true).await;
                    self.cancel_pre_resolve();
                    self.start_load_index(idx, false, load_done_tx);
                }
            }
            PlaybackCommand::Seek {
                position_ms,
                load_id,
            } => {
                if let Some(load_id) = load_id
                    && !self
                        .loaded_track
                        .as_ref()
                        .is_some_and(|track| track.load_id == load_id)
                {
                    return;
                }
                if self.load_in_flight {
                    return;
                }
                if let Err(err) = self.backend.seek(position_ms) {
                    self.set_error(err);
                } else {
                    self.flush_current_progress(false, false).await;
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
                if self.shuffle {
                    self.rebuild_shuffle_order(self.current_index);
                } else {
                    self.shuffle_order.clear();
                }
                self.pre_resolved_next = false;
                self.publish_all();
                if self.state == PlaybackState::Playing {
                    self.schedule_pre_resolve(pre_done_tx);
                }
            }
            PlaybackCommand::InvalidatePlugin { plugin_id, ack } => {
                self.stream_cache.invalidate_plugin(&plugin_id);
                self.plugin_epoch = self.plugin_epoch.wrapping_add(1);
                self.invalidated_plugin_epochs
                    .insert(plugin_id.clone(), self.plugin_epoch);
                self.cancel_pre_resolve();
                if self
                    .active_remote
                    .as_ref()
                    .is_some_and(|(pid, _)| pid == &plugin_id)
                {
                    self.flush_current_progress(false, true).await;
                    self.cancel_active_load();
                    self.loaded_track = None;
                    self.active_remote = None;
                    self.state = PlaybackState::Idle;
                    let _ = self.backend.stop();
                    self.publish_all();
                } else {
                    self.publish_queue();
                }
                let _ = ack.send(());
            }
            PlaybackCommand::SetCurrentAccent { media_id, accent } => {
                if self
                    .current_index
                    .and_then(|index| self.queue.get(index))
                    .is_some_and(|item| item.id == media_id)
                {
                    self.accent = accent;
                    self.publish_player();
                }
            }
            #[cfg(test)]
            PlaybackCommand::FlushPersistence(ack) => {
                let _ = self.persist_tx.send(PersistOp::Fence(ack)).await;
            }
            PlaybackCommand::Shutdown(_) => {}
        }
    }

    fn handle_load_completion(&mut self, done: LoadCompletion) {
        if done.generation != self.load_gen {
            // Stale resolution superseded by a rapid skip / stop / clear.
            return;
        }
        self.load_in_flight = false;
        self.active_load_task = None;

        let (source, matched_ref) = match done.result {
            Ok(ResolvedTarget::LocalFile { path, allowed_root }) => {
                self.active_remote = None;
                (PlaybackSource::LocalFile { path, allowed_root }, None)
            }
            Ok(ResolvedTarget::Remote {
                plugin_id,
                provider_id,
                stream,
                egress,
                grant,
                matched_ref,
            }) => {
                // Reject any completion whose plugin was invalidated/replaced while resolving.
                if self
                    .invalidated_plugin_epochs
                    .get(&plugin_id)
                    .copied()
                    .unwrap_or(0)
                    > self.load_started_plugin_epoch
                {
                    self.loaded_track = None;
                    self.active_remote = None;
                    self.state = PlaybackState::Idle;
                    let _ = self.backend.stop();
                    self.publish_player();
                    return;
                }
                if grant.is_revoked() {
                    self.loaded_track = None;
                    self.active_remote = None;
                    let _ = self.backend.stop();
                    self.set_error(CoreError::Revoked);
                    return;
                }
                self.active_remote = Some((plugin_id.clone(), provider_id));
                let matched_ref = matched_ref.map(|reference| (reference, grant.clone()));
                (
                    PlaybackSource::RemoteStream {
                        plugin_id,
                        url: stream.url,
                        egress,
                        grant,
                        mime: stream.mime,
                        content_length: stream.content_length,
                    },
                    matched_ref,
                )
            }
            Err(err) => {
                self.loaded_track = None;
                self.active_remote = None;
                let _ = self.backend.stop();
                self.set_error(err);
                return;
            }
        };

        if let Err(err) = self.backend.load(done.generation, source, self.wants_pause) {
            self.loaded_track = None;
            self.active_remote = None;
            self.set_error(err);
            return;
        }

        self.loaded_track = Some(LoadedTrack {
            load_id: done.generation,
            confirmed: false,
            matched_ref,
            media_id: done.media_id,
            duration_ms: done.duration_ms,
            started_at_ms: now_epoch_ms(),
            history_recorded: false,
        });
    }

    async fn handle_backend_event(
        &mut self,
        event: BackendEvent,
        load_done_tx: &mpsc::Sender<LoadCompletion>,
        pre_done_tx: &mpsc::Sender<(u64, MediaId)>,
    ) {
        let Some(track) = self.loaded_track.as_mut() else {
            return;
        };
        if self.load_in_flight || event.load_id() != track.load_id {
            return;
        }
        let playhead = *self.backend.playhead_watch().borrow();
        track.confirmed |= playhead.load_id == track.load_id && playhead.confirmed;
        track.confirmed |= matches!(event, BackendEvent::Loaded(_));
        if track.confirmed
            && let Some((reference, grant)) = track.matched_ref.take()
        {
            let _ = self
                .persist_tx
                .try_send(PersistOp::AttachPlaybackRef(reference, grant));
        }
        match event {
            BackendEvent::Loaded(_) => {}
            BackendEvent::StateChanged(_, new_state) => {
                if !track.confirmed && new_state != PlaybackState::Loading {
                    return;
                }
                let entered_playing =
                    new_state == PlaybackState::Playing && self.state != PlaybackState::Playing;
                self.state = new_state;
                if entered_playing {
                    self.last_error = None;
                    self.schedule_pre_resolve(pre_done_tx);
                }
                self.publish_player();
            }
            BackendEvent::Ended(_) => {
                if !track.confirmed || self.state == PlaybackState::Idle {
                    return;
                }
                self.flush_current_progress(true, true).await;
                self.loaded_track = None;
                self.cancel_pre_resolve();
                if self.repeat_mode == RepeatMode::One
                    && let Some(cur) = self.current_index
                {
                    self.start_load_index(cur, false, load_done_tx);
                } else if let Some(next_idx) = self.next_queue_index() {
                    self.start_load_index(next_idx, false, load_done_tx);
                } else {
                    self.active_remote = None;
                    self.state = PlaybackState::Idle;
                    self.publish_player();
                }
            }
            BackendEvent::Error(_, err) => {
                // Single automatic refresh retry if a cached stream URL expired or failed (e.g. 403/410).
                if self.state != PlaybackState::Idle
                    && !self.retried_current_stream
                    && let (Some(cur), Some((pid, prov_id))) =
                        (self.current_index, self.active_remote.clone())
                {
                    self.stream_cache.invalidate_item(&pid, &prov_id);
                    self.retried_current_stream = true;
                    self.start_load_index(cur, true, load_done_tx);
                    return;
                }
                self.loaded_track = None;
                self.set_error(err);
            }
        }
    }

    /// Starts resolving and loading `index` asynchronously without blocking the actor loop.
    fn start_load_index(
        &mut self,
        index: usize,
        is_retry: bool,
        load_done_tx: &mpsc::Sender<LoadCompletion>,
    ) {
        if self.current_index != Some(index) {
            self.accent = AccentSeed::brand_fallback();
        }
        self.cancel_active_load();
        self.cancel_pre_resolve();
        self.load_gen = self.load_gen.wrapping_add(1);
        let generation = self.load_gen;
        self.load_in_flight = true;
        self.load_started_plugin_epoch = self.plugin_epoch;
        self.loaded_track = None;
        self.active_remote = None;
        self.current_index = Some(index);
        self.state = PlaybackState::Loading;
        self.last_error = None;
        self.retried_current_stream = is_retry;
        self.publish_all();

        let Some(item) = self.queue.get(index).cloned() else {
            self.load_in_flight = false;
            return;
        };
        let cancel = CallCancel::new();
        self.active_load_cancel = Some(cancel.clone());

        let ctx = self.resolve_context();
        let done_tx = load_done_tx.clone();

        self.active_load_task = Some(tokio::spawn(async move {
            let media_id = item.id.clone();
            let duration_ms = item.duration_ms;
            let result = resolve_item(&ctx, &item, cancel).await;
            let _ = done_tx
                .send(LoadCompletion {
                    generation,
                    media_id,
                    duration_ms,
                    result,
                })
                .await;
        }));
    }

    fn resolve_context(&self) -> ResolveContext {
        ResolveContext {
            store: self.store.clone(),
            gateway: self.gateway.clone(),
            stream_cache: self.stream_cache.clone(),
            allowed_local_roots: self.config.allowed_local_roots.clone(),
            audio_verifier: self.config.audio_verifier.clone(),
        }
    }

    fn cancel_active_load(&mut self) {
        // Bump generation so any `LoadCompletion` already queued in `load_done_rx` before
        // `Stop` / `ClearQueue` / `SetQueue` / `InvalidatePlugin` is guaranteed rejected.
        self.load_gen = self.load_gen.wrapping_add(1);
        self.load_in_flight = false;
        if let Some(cancel) = self.active_load_cancel.take() {
            cancel.cancel();
        }
        if let Some(handle) = self.active_load_task.take() {
            handle.abort();
        }
    }

    fn schedule_pre_resolve(&mut self, pre_done_tx: &mpsc::Sender<(u64, MediaId)>) {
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

        self.pre_resolve_gen = self.pre_resolve_gen.wrapping_add(1);
        let pre_gen = self.pre_resolve_gen;
        let cancel = CallCancel::new();
        self.pre_resolve_cancel = Some(cancel.clone());

        let debounce = self.config.pre_resolve_debounce;
        let ctx = self.resolve_context();
        let done_tx = pre_done_tx.clone();

        self.pre_resolve_task = Some(tokio::spawn(async move {
            tokio::select! {
                _ = cancel.cancelled() => return,
                _ = tokio::time::sleep(debounce) => {}
            }
            if cancel.is_cancelled() {
                return;
            }
            if resolve_item(&ctx, &next_item, cancel).await.is_ok() {
                let _ = done_tx.try_send((pre_gen, next_item.id));
            }
        }));
    }

    fn cancel_pre_resolve(&mut self) {
        self.pre_resolve_gen = self.pre_resolve_gen.wrapping_add(1);
        if let Some(cancel) = self.pre_resolve_cancel.take() {
            cancel.cancel();
        }
        if let Some(handle) = self.pre_resolve_task.take() {
            handle.abort();
        }
        self.pre_resolved_next = false;
    }

    fn rebuild_shuffle_order(&mut self, anchor: Option<usize>) {
        if !self.shuffle {
            self.shuffle_order.clear();
            return;
        }
        let len = self.queue.len();
        let mut rest: Vec<usize> = (0..len).filter(|&i| Some(i) != anchor).collect();
        // Fisher-Yates shuffle using UUIDv4 OS entropy.
        for i in (1..rest.len()).rev() {
            let bytes = *Uuid::new_v4().as_bytes();
            let rnd = u64::from_le_bytes(bytes[..8].try_into().unwrap()) as usize;
            rest.swap(i, rnd % (i + 1));
        }
        self.shuffle_order.clear();
        if let Some(a) = anchor
            && a < len
        {
            self.shuffle_order.push(a);
        }
        self.shuffle_order.extend(rest);
    }

    fn next_queue_index(&self) -> Option<usize> {
        let cur = self.current_index?;
        if self.queue.is_empty() {
            return None;
        }
        if self.shuffle && self.shuffle_order.len() == self.queue.len() {
            let pos = self.shuffle_order.iter().position(|&i| i == cur)?;
            if pos + 1 < self.shuffle_order.len() {
                return Some(self.shuffle_order[pos + 1]);
            }
            return if self.repeat_mode == RepeatMode::All {
                self.shuffle_order.first().copied()
            } else {
                None
            };
        }
        if cur + 1 < self.queue.len() {
            Some(cur + 1)
        } else if self.repeat_mode == RepeatMode::All {
            Some(0)
        } else {
            None
        }
    }

    fn prev_queue_index(&self) -> Option<usize> {
        let cur = self.current_index?;
        if self.queue.is_empty() {
            return None;
        }
        if self.shuffle && self.shuffle_order.len() == self.queue.len() {
            let pos = self.shuffle_order.iter().position(|&i| i == cur)?;
            if pos > 0 {
                return Some(self.shuffle_order[pos - 1]);
            }
            return if self.repeat_mode == RepeatMode::All {
                self.shuffle_order.last().copied()
            } else {
                None
            };
        }
        if cur > 0 {
            Some(cur - 1)
        } else if self.repeat_mode == RepeatMode::All {
            Some(self.queue.len() - 1)
        } else {
            None
        }
    }

    async fn flush_current_progress(&mut self, completed: bool, record_history: bool) {
        let Some(loaded) = self.loaded_track.as_mut() else {
            return;
        };
        let ph = *self.backend.playhead_watch().borrow();
        if ph.load_id != loaded.load_id || !(loaded.confirmed || ph.confirmed) {
            return;
        }
        let completed = completed || ph.ended;
        let history_started_at_ms =
            (record_history && !loaded.history_recorded && (ph.position_ms > 0 || completed))
                .then_some(loaded.started_at_ms);
        let update = PersistOp::Playback {
            progress: PlaybackProgress {
                media_id: loaded.media_id.clone(),
                position_ms: ph.position_ms,
                duration_ms: ph.duration_ms.or(loaded.duration_ms),
                completed,
                updated_at_ms: now_epoch_ms(),
            },
            history_started_at_ms,
        };
        if record_history {
            // Only wait for a queue slot. SQLite runs on the persistence worker.
            if self.persist_tx.send(update).await.is_ok() && history_started_at_ms.is_some() {
                loaded.history_recorded = true;
            }
        } else {
            let _ = self.persist_tx.try_send(update);
        }
    }

    fn set_error(&mut self, err: CoreError) {
        self.state = PlaybackState::Error;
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
            load_id: if self.load_in_flight {
                Some(self.load_gen)
            } else {
                self.loaded_track.as_ref().map(|track| track.load_id)
            },
            state: self.state,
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

fn resolve_authorized_local_path(
    path: &Path,
    roots: &[PathBuf],
) -> Option<Result<(PathBuf, Option<PathBuf>), CoreError>> {
    let canon = std::fs::canonicalize(path).ok()?;
    if !canon.is_file() {
        return None;
    }
    if let Some(matching_root) = roots.iter().find(|r| {
        std::fs::canonicalize(r)
            .map(|cr| canon.starts_with(&cr))
            .unwrap_or(false)
    }) {
        Some(Ok((canon, Some(matching_root.clone()))))
    } else {
        Some(Err(CoreError::Playback(
            "local file outside authorized roots".into(),
        )))
    }
}

struct ResolveContext {
    store: LibraryStore,
    gateway: Arc<dyn ProviderGateway>,
    stream_cache: StreamUrlCache,
    allowed_local_roots: Vec<PathBuf>,
    audio_verifier: Option<AudioVerifier>,
}

async fn resolve_item(
    ctx: &ResolveContext,
    item: &MediaItem,
    cancel: CallCancel,
) -> Result<ResolvedTarget, CoreError> {
    // 1. Load attached provider refs + completed offline downloads and probe local files off the
    // async worker thread. Uses `downloads` directly as single source of truth for offline files.
    let store_clone = ctx.store.clone();
    let media_id = item.id.clone();
    let roots = ctx.allowed_local_roots.clone();
    let (refs, local_match) = tokio::task::spawn_blocking(move || -> Result<_, CoreError> {
        let refs = store_clone.refs_for_media(&media_id)?;
        let downloads = store_clone.completed_downloads_for_media(&media_id)?;

        let mut local_found: Option<Result<(PathBuf, Option<PathBuf>), CoreError>> = None;
        for dl in &downloads {
            let path = PathBuf::from(&dl.local_path);
            if let Some(res) = resolve_authorized_local_path(&path, &roots) {
                local_found = Some(res);
                break;
            }
        }
        if local_found.is_none() {
            for local_ref in refs.iter().filter(|r| r.role == RefRole::LocalFile) {
                let path = PathBuf::from(&local_ref.provider_item_id);
                if let Some(res) = resolve_authorized_local_path(&path, &roots) {
                    local_found = Some(res);
                    break;
                }
            }
        }
        Ok((refs, local_found))
    })
    .await
    .map_err(|e| CoreError::Storage(format!("refs lookup panicked: {e}")))??;

    // 2. Local file fast path (works completely offline).
    if let Some(local_res) = local_match {
        let (path, allowed_root) = local_res?;
        return Ok(ResolvedTarget::LocalFile { path, allowed_root });
    }

    // 3. Direct Playback ref fast path (zero matching when catalog plugin also resolves streams).
    let active = ctx.gateway.active_providers();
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
            &ctx.gateway,
            &ctx.stream_cache,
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
            p.supports_universe(item.universe)
                && p.has_capability("candidates")
                && p.has_capability("resolve-stream")
        })
        .ok_or(CoreError::NoActiveProvider)?;

    let pinned_override = refs
        .iter()
        .find(|r| r.role == RefRole::Playback && r.pinned_by_user && r.plugin_id == provider.id)
        .map(|r| r.provider_item_id.as_str());

    let (_, candidate_grant) = ctx
        .gateway
        .egress_for(&provider.id)
        .ok_or(CoreError::NoActiveProvider)?;
    let cand_out = ctx
        .gateway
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
    let final_decision = match &outcome.decision {
        MatchDecision::NeedsAudioVerification {
            candidate_index, ..
        } => {
            if cancel.is_cancelled() {
                return Err(CoreError::Egress(EgressError::Cancelled));
            }
            let verdict = match &ctx.audio_verifier {
                Some(verifier) => {
                    let cand = &cand_out.candidates[*candidate_index];
                    tokio::select! {
                        _ = cancel.cancelled() => return Err(CoreError::Egress(EgressError::Cancelled)),
                        verdict = verifier.verify(item, cand) => verdict,
                    }
                }
                None => AudioVerificationOutcome::Unavailable,
            };
            apply_audio_verification(&outcome, verdict)
        }
        other => other.clone(),
    };

    let chosen_id = match final_decision {
        MatchDecision::AutoAccept {
            candidate_index, ..
        } => cand_out.candidates[candidate_index].provider_id.clone(),
        MatchDecision::NeedsReview { .. } | MatchDecision::NeedsAudioVerification { .. } => {
            return Err(CoreError::MatchNeedsReview);
        }
        MatchDecision::NoMatch => return Err(CoreError::NoMatch),
    };

    let mut resolved = resolve_with_cache(
        &ctx.gateway,
        &ctx.stream_cache,
        &provider.id,
        &chosen_id,
        cancel,
    )
    .await?;

    if let ResolvedTarget::Remote {
        grant, matched_ref, ..
    } = &mut resolved
    {
        if candidate_grant.is_revoked() || !candidate_grant.same_activation(grant) {
            return Err(CoreError::Revoked);
        }
        *matched_ref = Some(Box::new(ProviderRef {
            media_id: item.id.clone(),
            plugin_id: provider.id.clone(),
            role: RefRole::Playback,
            provider_item_id: chosen_id,
            pinned_by_user: false,
            extra_json: None,
            updated_at_ms: now_epoch_ms(),
        }));
    }

    Ok(resolved)
}

async fn resolve_with_cache(
    gateway: &Arc<dyn ProviderGateway>,
    stream_cache: &StreamUrlCache,
    plugin_id: &str,
    provider_id: &str,
    cancel: CallCancel,
) -> Result<ResolvedTarget, CoreError> {
    let (egress, grant) = gateway
        .egress_for(plugin_id)
        .ok_or(CoreError::NoActiveProvider)?;
    let now_ms = now_epoch_ms();
    if let Some(cached) = stream_cache.get_valid_entry(plugin_id, provider_id, now_ms)
        && cached.grant.same_activation(&grant)
    {
        return Ok(ResolvedTarget::Remote {
            plugin_id: plugin_id.to_string(),
            provider_id: provider_id.to_string(),
            stream: cached.stream,
            egress,
            grant,
            matched_ref: None,
        });
    }

    let resolved = gateway
        .resolve(
            plugin_id,
            ResolveInput {
                provider_id: provider_id.to_string(),
                preferred_client: None,
            },
            cancel.clone(),
        )
        .await?;
    if cancel.is_cancelled() {
        return Err(CoreError::Egress(EgressError::Cancelled));
    }
    if grant.is_revoked() {
        return Err(CoreError::Revoked);
    }
    let best = pick_best_stream(&resolved.streams)
        .cloned()
        .ok_or_else(|| CoreError::Playback("provider returned no playable streams".into()))?;
    stream_cache.insert(
        plugin_id.to_string(),
        provider_id.to_string(),
        resolved.streams,
        now_epoch_ms(),
        grant.clone(),
    );

    Ok(ResolvedTarget::Remote {
        plugin_id: plugin_id.to_string(),
        provider_id: provider_id.to_string(),
        stream: best,
        egress,
        grant,
        matched_ref: None,
    })
}

fn spawn_persistence_worker(store: LibraryStore, mut rx: mpsc::Receiver<PersistOp>) {
    tokio::spawn(async move {
        let mut first_error = None;
        let mut batch = Vec::new();
        while rx.recv_many(&mut batch, 128).await != 0 {
            let store_clone = store.clone();
            let writes = std::mem::take(&mut batch);
            first_error = tokio::task::spawn_blocking(move || {
                for op in writes {
                    let result = match op {
                        PersistOp::Playback {
                            progress,
                            history_started_at_ms,
                        } => store_clone.persist_playback(&progress, history_started_at_ms),
                        PersistOp::AttachPlaybackRef(pref, grant) if !grant.is_revoked() => {
                            store_clone.attach_provider_ref(&pref)
                        }
                        PersistOp::AttachPlaybackRef(..) => Ok(()),
                        PersistOp::Fence(ack) => {
                            let _ = ack.send(first_error.take().map_or(Ok(()), Err));
                            continue;
                        }
                    };
                    if let Err(error) = result {
                        first_error.get_or_insert(error);
                    }
                }
                first_error
            })
            .await
            .unwrap_or_else(|error| {
                Some(CoreError::Storage(format!(
                    "playback writer failed: {error}"
                )))
            });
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
    use crate::model::{MediaKind, Universe};

    const TEST_TIMEOUT: Duration = Duration::from_secs(3);

    async fn wait_watch<T: Clone>(rx: &mut watch::Receiver<T>, pred: impl FnMut(&T) -> bool) -> T {
        tokio::time::timeout(TEST_TIMEOUT, rx.wait_for(pred))
            .await
            .expect("timed out waiting for watch condition")
            .expect("watch channel closed")
            .clone()
    }

    struct FakeBackend {
        events_tx: broadcast::Sender<BackendEvent>,
        playhead_tx: watch::Sender<PlayheadSnapshot>,
        loaded_urls: Mutex<Vec<String>>,
        loaded_local_files: Mutex<Vec<(PathBuf, Option<PathBuf>)>>,
        load_count_tx: watch::Sender<usize>,
        fail_loads: AtomicUsize,
    }

    impl FakeBackend {
        fn new() -> Self {
            let (events_tx, _) = broadcast::channel(32);
            let (playhead_tx, _) = watch::channel(PlayheadSnapshot::default());
            let (load_count_tx, _) = watch::channel(0);
            Self {
                events_tx,
                playhead_tx,
                loaded_urls: Mutex::new(Vec::new()),
                loaded_local_files: Mutex::new(Vec::new()),
                load_count_tx,
                fail_loads: AtomicUsize::new(0),
            }
        }

        fn load_count_watch(&self) -> watch::Receiver<usize> {
            self.load_count_tx.subscribe()
        }

        fn emit_playhead(&self, position_ms: u64) {
            self.playhead_tx.send_modify(|current| {
                *current = PlayheadSnapshot {
                    position_ms,
                    buffered_ms: position_ms + 5_000,
                    duration_ms: Some(180_000),
                    is_playing: true,
                    updated_at_ms: now_epoch_ms(),
                    ..*current
                }
            });
        }

        fn emit_ended(&self) {
            self.playhead_tx.send_modify(|current| current.ended = true);
            let _ = self
                .events_tx
                .send(BackendEvent::Ended(self.playhead_tx.borrow().load_id));
        }

        fn emit_error(&self, msg: &str) {
            let _ = self.events_tx.send(BackendEvent::Error(
                self.playhead_tx.borrow().load_id,
                CoreError::Playback(msg.into()),
            ));
        }
    }

    impl PlaybackBackend for FakeBackend {
        fn load(
            &self,
            load_id: u64,
            source: PlaybackSource,
            start_paused: bool,
        ) -> Result<(), CoreError> {
            match source {
                PlaybackSource::RemoteStream { url, .. } => {
                    self.loaded_urls.lock().unwrap().push(url);
                }
                PlaybackSource::LocalFile { path, allowed_root } => {
                    self.loaded_local_files
                        .lock()
                        .unwrap()
                        .push((path, allowed_root));
                }
            }
            self.playhead_tx.send_replace(PlayheadSnapshot {
                load_id,
                ..PlayheadSnapshot::default()
            });
            self.load_count_tx.send_modify(|n| *n += 1);
            if self.fail_loads.load(Ordering::SeqCst) > 0 {
                self.fail_loads.fetch_sub(1, Ordering::SeqCst);
                let _ = self.events_tx.send(BackendEvent::Error(
                    load_id,
                    CoreError::Playback("HTTP 403".into()),
                ));
                return Ok(());
            }
            let _ = self.events_tx.send(BackendEvent::Loaded(load_id));
            self.playhead_tx
                .send_modify(|playhead| playhead.confirmed = true);
            let state = if start_paused {
                PlaybackState::Paused
            } else {
                PlaybackState::Playing
            };
            let _ = self
                .events_tx
                .send(BackendEvent::StateChanged(load_id, state));
            Ok(())
        }

        fn play(&self) -> Result<(), CoreError> {
            let _ = self.events_tx.send(BackendEvent::StateChanged(
                self.playhead_tx.borrow().load_id,
                PlaybackState::Playing,
            ));
            Ok(())
        }

        fn pause(&self) -> Result<(), CoreError> {
            let _ = self.events_tx.send(BackendEvent::StateChanged(
                self.playhead_tx.borrow().load_id,
                PlaybackState::Paused,
            ));
            Ok(())
        }

        fn stop(&self) -> Result<(), CoreError> {
            let _ = self.events_tx.send(BackendEvent::StateChanged(
                self.playhead_tx.borrow().load_id,
                PlaybackState::Idle,
            ));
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

    type ResolveGate = (watch::Sender<bool>, Arc<tokio::sync::Notify>);

    struct MockGateway {
        egress: EgressClient,
        stream_origin: String,
        grant: GrantToken,
        resolve_calls: Mutex<Vec<String>>,
        candidate_calls: AtomicUsize,
        blocked_resolves: Mutex<HashMap<String, ResolveGate>>,
        custom_candidates: Mutex<Option<Vec<TrackCandidate>>>,
    }

    impl MockGateway {
        fn new() -> Self {
            Self {
                egress: EgressClient::new(HostAllowlist::parse(&["example.com"]).unwrap()).unwrap(),
                stream_origin: "https://example.com".into(),
                grant: GrantToken::new(),
                resolve_calls: Mutex::new(Vec::new()),
                candidate_calls: AtomicUsize::new(0),
                blocked_resolves: Mutex::new(HashMap::new()),
                custom_candidates: Mutex::new(None),
            }
        }

        fn set_candidates(&self, candidates: Vec<TrackCandidate>) {
            *self.custom_candidates.lock().unwrap() = Some(candidates);
        }

        fn block_resolve(
            &self,
            provider_id: &str,
        ) -> (watch::Receiver<bool>, Arc<tokio::sync::Notify>) {
            let (started_tx, started_rx) = watch::channel(false);
            let release = Arc::new(tokio::sync::Notify::new());
            self.blocked_resolves
                .lock()
                .unwrap()
                .insert(provider_id.into(), (started_tx, release.clone()));
            (started_rx, release)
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
            let custom = self.custom_candidates.lock().unwrap().clone();
            Box::pin(async move {
                let candidates = custom.unwrap_or_else(|| {
                    vec![TrackCandidate {
                        provider_id: format!("matched-{}", input.title),
                        title: input.title,
                        artists: input.artists,
                        album: input.album,
                        duration_ms: input.duration_ms,
                        isrc: input.isrc,
                        artwork_url: None,
                        edition_hints: EditionHints::default(),
                    }]
                });
                Ok(CandidatesOutput { candidates })
            })
        }

        fn resolve<'a>(
            &'a self,
            _: &'a str,
            input: ResolveInput,
            cancel: CallCancel,
        ) -> BoxFuture<'a, Result<ResolveOutput, CoreError>> {
            self.resolve_calls
                .lock()
                .unwrap()
                .push(input.provider_id.clone());
            let gate = self
                .blocked_resolves
                .lock()
                .unwrap()
                .get(&input.provider_id)
                .map(|(tx, notify)| (tx.clone(), notify.clone()));
            Box::pin(async move {
                if let Some((started_tx, release)) = gate {
                    let _ = started_tx.send(true);
                    tokio::select! {
                        _ = cancel.cancelled() => {
                            return Err(CoreError::Egress(EgressError::Cancelled));
                        }
                        _ = release.notified() => {}
                    }
                }
                Ok(ResolveOutput {
                    provider_id: input.provider_id.clone(),
                    streams: vec![Stream {
                        url: format!("{}/{}.opus", self.stream_origin, input.provider_id),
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
    fn stream_url_cache_respects_expiry_margin() {
        let cache = StreamUrlCache::new();
        let now_ms = 1_700_000_000_000;
        let low = Stream {
            url: "https://example.com/low.opus".into(),
            mime: "audio/webm".into(),
            codec: Some("opus".into()),
            bitrate: Some(64_000),
            expires_at: Some(((now_ms + 30_000) / 1_000) as u64), // already inside margin
            content_length: None,
            itag: None,
            is_progressive: Some(true),
        };
        let high = Stream {
            url: "https://example.com/high.opus".into(),
            mime: "audio/webm".into(),
            codec: Some("opus".into()),
            bitrate: Some(160_000),
            expires_at: Some(((now_ms + 120_000) / 1_000) as u64),
            content_length: None,
            itag: None,
            is_progressive: Some(true),
        };
        // Expiry must follow the selected best stream (high), not the unused low-bitrate stream.
        cache.insert(
            "p1".into(),
            "id1".into(),
            vec![low, high],
            now_ms,
            GrantToken::new(),
        );
        let hit = cache
            .get_valid("p1", "id1", now_ms + 30_000)
            .expect("high-bitrate stream still outside 60s safety margin");
        assert_eq!(hit.url, "https://example.com/high.opus");
        // Inside 60s safety margin -> treated as expired and evicted.
        assert!(cache.get_valid("p1", "id1", now_ms + 70_000).is_none());
    }

    #[test]
    fn stream_url_cache_invalidates_plugin_entries() {
        let cache = StreamUrlCache::new();
        let now_ms = 1_700_000_000_000;
        let stream = |url: &str| Stream {
            url: url.into(),
            mime: "audio/webm".into(),
            codec: None,
            bitrate: Some(128_000),
            expires_at: None,
            content_length: None,
            itag: None,
            is_progressive: None,
        };
        cache.insert(
            "p1".into(),
            "a".into(),
            vec![stream("https://example.com/a")],
            now_ms,
            GrantToken::new(),
        );
        cache.insert(
            "p2".into(),
            "b".into(),
            vec![stream("https://example.com/b")],
            now_ms,
            GrantToken::new(),
        );
        cache.invalidate_plugin("p1");
        assert!(!cache.contains_valid("p1", "a", now_ms));
        assert!(cache.contains_valid("p2", "b", now_ms));
    }

    #[tokio::test]
    async fn coordinator_retries_once_on_stream_error_without_looping() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = make_track(&store, "One More Time", Some("vid-1"));
        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        backend.fail_loads.store(5, Ordering::SeqCst);
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();

        let coord = PlaybackCoordinator::spawn(
            store,
            gateway.clone(),
            backend.clone(),
            hub.clone(),
            CoordinatorConfig::default(),
        );
        coord.set_queue(vec![t1], 0).await.unwrap();
        let snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;

        // Initial resolve + exactly 1 refresh retry = 2 resolve calls (never an infinite loop).
        assert_eq!(gateway.resolve_calls.lock().unwrap().len(), 2);
        assert_eq!(snap.state, PlaybackState::Error);
        assert!(snap.last_error.is_some());
        coord.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn coordinator_zero_matching_fast_path_skips_candidates() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = make_track(&store, "Aerodynamic", Some("direct-vid"));
        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();

        let coord = PlaybackCoordinator::spawn(
            store,
            gateway.clone(),
            backend.clone(),
            hub,
            CoordinatorConfig::default(),
        );
        coord.set_queue(vec![t1], 0).await.unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;

        assert_eq!(gateway.candidate_calls.load(Ordering::SeqCst), 0);
        assert_eq!(
            gateway.resolve_calls.lock().unwrap().as_slice(),
            &["direct-vid"]
        );
        coord.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn coordinator_matcher_fallback_and_pinned_override() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t_fallback = make_track(&store, "Digital Love", None);
        let t_pinned = make_track(&store, "Harder Better", None);
        store
            .set_playback_override(&t_pinned.id, "org.vehicoule.ytm", "pinned-vid", 2)
            .unwrap();

        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();
        let coord = PlaybackCoordinator::spawn(
            store,
            gateway.clone(),
            backend.clone(),
            hub,
            CoordinatorConfig {
                pre_resolve_debounce: Duration::from_secs(60),
                ..CoordinatorConfig::default()
            },
        );

        coord
            .set_queue(vec![t_fallback, t_pinned], 0)
            .await
            .unwrap();
        wait_watch(&mut player_rx, |s| {
            s.state == PlaybackState::Playing
                && s.current_item
                    .as_ref()
                    .is_some_and(|i| i.title == "Digital Love")
        })
        .await;
        assert_eq!(gateway.candidate_calls.load(Ordering::SeqCst), 1);
        assert_eq!(
            gateway.resolve_calls.lock().unwrap().as_slice(),
            &["matched-Digital Love"]
        );

        // Next track has user-pinned override -> resolves directly with 0 extra candidates calls.
        coord.next().await.unwrap();
        wait_watch(&mut player_rx, |s| {
            s.state == PlaybackState::Playing
                && s.current_item
                    .as_ref()
                    .is_some_and(|i| i.title == "Harder Better")
        })
        .await;
        assert_eq!(gateway.candidate_calls.load(Ordering::SeqCst), 1);
        assert_eq!(
            gateway
                .resolve_calls
                .lock()
                .unwrap()
                .last()
                .map(String::as_str),
            Some("pinned-vid")
        );
        coord.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn coordinator_queue_ops_repeat_and_shuffle() {
        let store = LibraryStore::open_in_memory().unwrap();
        let tracks: Vec<MediaItem> = (0..6)
            .map(|i| make_track(&store, &format!("Track {i}"), Some(&format!("vid-{i}"))))
            .collect();
        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();
        let mut queue_rx = hub.subscribe_queue();
        let mut loads_rx = backend.load_count_watch();

        let coord = PlaybackCoordinator::spawn(
            store,
            gateway,
            backend.clone(),
            hub.clone(),
            CoordinatorConfig {
                pre_resolve_debounce: Duration::from_secs(60),
                ..CoordinatorConfig::default()
            },
        );
        coord.set_queue(tracks.clone(), 0).await.unwrap();
        wait_watch(&mut loads_rx, |&n| n >= 1).await;
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;

        // RepeatMode::One repeats current index on Ended.
        coord.set_repeat_mode(RepeatMode::One).await.unwrap();
        wait_watch(&mut player_rx, |s| s.repeat_mode == RepeatMode::One).await;
        let loads_before = *loads_rx.borrow();
        backend.emit_ended();
        wait_watch(&mut loads_rx, |&n| n > loads_before).await;
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
        assert_eq!(hub.queue_snapshot().current_index, Some(0));

        // RepeatMode::All wraps around from last track to index 0.
        coord.set_repeat_mode(RepeatMode::All).await.unwrap();
        let loads_before = *loads_rx.borrow();
        coord.jump_to(5).await.unwrap();
        wait_watch(&mut loads_rx, |&n| n > loads_before).await;
        wait_watch(&mut queue_rx, |q| q.current_index == Some(5)).await;
        let loads_before = *loads_rx.borrow();
        coord.next().await.unwrap();
        wait_watch(&mut loads_rx, |&n| n > loads_before).await;
        wait_watch(&mut queue_rx, |q| q.current_index == Some(0)).await;
        assert_eq!(hub.queue_snapshot().current_index, Some(0));

        // Shuffle visits all 6 tracks without repeating before wrapping.
        coord.toggle_shuffle().await.unwrap();
        wait_watch(&mut player_rx, |s| s.shuffle).await;
        let mut visited = vec![0usize];
        for _ in 0..5 {
            let loads_before = *loads_rx.borrow();
            coord.next().await.unwrap();
            wait_watch(&mut loads_rx, |&n| n > loads_before).await;
            visited.push(hub.queue_snapshot().current_index.unwrap());
        }
        let mut sorted = visited.clone();
        sorted.sort_unstable();
        sorted.dedup();
        assert_eq!(
            sorted.len(),
            6,
            "shuffle must visit every track once per cycle"
        );
        coord.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn coordinator_decoupled_playhead_does_not_bump_structural_snapshots() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = make_track(&store, "Voyager", Some("vid-v"));
        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();

        let coord = PlaybackCoordinator::spawn(
            store,
            gateway,
            backend.clone(),
            hub.clone(),
            CoordinatorConfig::default(),
        );
        coord.set_queue(vec![t1], 0).await.unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;

        let p_ver = hub.player_snapshot().version;
        let q_ver = hub.queue_snapshot().version;
        let h_ver = hub.home_snapshot().version;
        let l_ver = hub.library_snapshot().version;

        let mut playhead_rx = coord.playhead_watch();
        backend.emit_playhead(12_345);
        backend.emit_playhead(23_456);
        wait_watch(&mut playhead_rx, |ph| ph.position_ms == 23_456).await;
        tokio::task::yield_now().await;

        assert_eq!(coord.playhead_watch().borrow().position_ms, 23_456);
        assert_eq!(hub.player_snapshot().version, p_ver);
        assert_eq!(hub.queue_snapshot().version, q_ver);
        assert_eq!(hub.home_snapshot().version, h_ver);
        assert_eq!(hub.library_snapshot().version, l_ver);
        coord.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn coordinator_early_pre_resolve_and_rapid_skip_cancellation() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = make_track(&store, "T1", Some("vid-1"));
        let t2 = make_track(&store, "T2", Some("vid-2"));
        let t3 = make_track(&store, "T3", Some("vid-3"));
        let t4 = make_track(&store, "T4", Some("vid-4"));

        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();
        let mut queue_rx = hub.subscribe_queue();

        let coord = PlaybackCoordinator::spawn(
            store,
            gateway.clone(),
            backend.clone(),
            hub.clone(),
            CoordinatorConfig {
                pre_resolve_debounce: Duration::from_millis(80),
                ..CoordinatorConfig::default()
            },
        );

        // Start on T1, rapidly skip past T2 to T3 before debounce fires.
        coord.set_queue(vec![t1, t2, t3, t4], 0).await.unwrap();
        wait_watch(&mut player_rx, |s| {
            s.state == PlaybackState::Playing
                && s.current_item.as_ref().is_some_and(|i| i.title == "T1")
        })
        .await;
        coord.jump_to(2).await.unwrap();

        // Wait deterministically for T3's pre-resolve (T4) to finish; T2 was never resolved!
        wait_watch(&mut queue_rx, |q| {
            q.current_index == Some(2) && q.pre_resolved_next
        })
        .await;

        assert!(hub.queue_snapshot().pre_resolved_next);
        assert!(
            coord
                .stream_cache()
                .contains_valid("org.vehicoule.ytm", "vid-4", now_epoch_ms())
        );
        assert!(
            !gateway
                .resolve_calls
                .lock()
                .unwrap()
                .iter()
                .any(|id| id == "vid-2"),
            "rapid skip must cancel pending pre-resolve for skipped track T2"
        );

        // Advancing to T4 hits StreamUrlCache without an extra resolve call.
        let resolves_before = gateway.resolve_calls.lock().unwrap().len();
        backend.emit_ended();
        wait_watch(&mut player_rx, |s| {
            s.state == PlaybackState::Playing
                && s.current_item.as_ref().is_some_and(|i| i.title == "T4")
        })
        .await;
        assert_eq!(gateway.resolve_calls.lock().unwrap().len(), resolves_before);
        coord.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn coordinator_persists_coalesced_progress_and_history_off_command_loop() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = make_track(&store, "Veridis Quo", Some("vid-vq"));
        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();

        let coord = PlaybackCoordinator::spawn(
            store.clone(),
            gateway,
            backend.clone(),
            hub,
            CoordinatorConfig::default(),
        );
        coord.set_queue(vec![t1.clone()], 0).await.unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;

        // Multiple pauses save progress without duplicating play_history rows.
        backend.emit_playhead(15_000);
        coord.pause().await.unwrap();
        backend.emit_playhead(30_000);
        coord.pause().await.unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Paused).await;
        coord.flush_persistence().await;

        let prog = store.recent_progress(Universe::Music, 5).unwrap();
        assert_eq!(prog.len(), 1);
        assert_eq!(prog[0].1.position_ms, 30_000);
        assert!(store.recent_history(Universe::Music, 5).unwrap().is_empty());

        // Ending the track records exactly one completed history entry.
        backend.emit_ended();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Idle).await;
        coord.flush_persistence().await;
        let hist = store.recent_history(Universe::Music, 5).unwrap();
        assert_eq!(hist.len(), 1);
        assert!(hist[0].0.completed);
        assert_eq!(hist[0].1.id, t1.id);

        // Backend error after track ended is ignored or cleanly handled on stop.
        backend.emit_error("late noise");
        coord.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn shutdown_waits_for_the_last_confirmed_play() {
        let store = LibraryStore::open_in_memory().unwrap();
        let track = make_track(&store, "Track A", Some("vid-final"));
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player = hub.subscribe_player();
        let coord = PlaybackCoordinator::spawn(
            store.clone(),
            Arc::new(MockGateway::new()),
            backend.clone(),
            hub,
            CoordinatorConfig::default(),
        );
        coord.set_queue(vec![track.clone()], 0).await.unwrap();
        wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
        backend.emit_playhead(15_000);
        tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
            .await
            .unwrap()
            .unwrap();

        assert_eq!(
            store.recent_progress(Universe::Music, 1).unwrap()[0]
                .1
                .position_ms,
            15_000
        );
        assert_eq!(
            store.recent_history(Universe::Music, 1).unwrap()[0]
                .0
                .media_id,
            track.id
        );
    }

    #[tokio::test]
    async fn ended_event_from_the_previous_load_cannot_advance_current_playback() {
        let store = LibraryStore::open_in_memory().unwrap();
        let a = make_track(&store, "Track A", Some("vid-older"));
        let b = make_track(&store, "Track B", Some("vid-current"));
        let c = make_track(&store, "Track C", Some("vid-next"));
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player = hub.subscribe_player();
        let coord = PlaybackCoordinator::spawn(
            store,
            Arc::new(MockGateway::new()),
            backend.clone(),
            hub,
            CoordinatorConfig::default(),
        );
        coord.set_queue(vec![a, b.clone(), c], 0).await.unwrap();
        wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
        let earlier = backend.playhead_tx.borrow().load_id;
        coord.next().await.unwrap();
        wait_watch(&mut player, |s| {
            s.state == PlaybackState::Playing
                && s.current_item.as_ref().is_some_and(|item| item.id == b.id)
        })
        .await;
        let current = backend.playhead_tx.borrow().load_id;
        backend
            .events_tx
            .send(BackendEvent::Ended(earlier))
            .unwrap();
        backend
            .events_tx
            .send(BackendEvent::StateChanged(current, PlaybackState::Paused))
            .unwrap();
        let snapshot = wait_watch(&mut player, |s| s.state == PlaybackState::Paused).await;
        assert_eq!(snapshot.current_item.unwrap().id, b.id);
        coord.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn stop_and_clear_queue_reject_in_flight_load_completions() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = make_track(&store, "Instant Crush", Some("vid-ic"));
        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let (persist_tx, _persist_rx) = mpsc::channel(16);
        let (load_done_tx, mut load_done_rx) = mpsc::channel(16);
        let (pre_done_tx, _pre_done_rx) = mpsc::channel(8);

        let mut actor = CoordinatorActor {
            store,
            gateway,
            backend: backend.clone(),
            backend_events: backend.subscribe_events(),
            snapshots: hub.clone(),
            stream_cache: StreamUrlCache::new(),
            persist_tx,
            config: CoordinatorConfig::default(),
            queue: Vec::new(),
            shuffle_order: Vec::new(),
            current_index: None,
            loaded_track: None,
            state: PlaybackState::Idle,
            repeat_mode: RepeatMode::Off,
            shuffle: false,
            volume: 1.0,
            accent: AccentSeed::brand_fallback(),
            last_error: None,
            wants_pause: false,
            active_remote: None,
            retried_current_stream: false,
            load_gen: 0,
            load_in_flight: false,
            active_load_cancel: None,
            active_load_task: None,
            pre_resolve_gen: 0,
            pre_resolve_task: None,
            pre_resolve_cancel: None,
            pre_resolved_next: false,
            plugin_epoch: 0,
            load_started_plugin_epoch: 0,
            invalidated_plugin_epochs: HashMap::new(),
        };

        // Case 1: resolution finishes and queues `LoadCompletion` right before `Stop`.
        actor
            .handle_command(
                PlaybackCommand::SetQueue {
                    items: vec![t1.clone()],
                    start_index: 0,
                },
                &load_done_tx,
                &pre_done_tx,
            )
            .await;
        let done_before_stop = tokio::time::timeout(TEST_TIMEOUT, load_done_rx.recv())
            .await
            .expect("resolve completed")
            .expect("load_done open");
        assert!(done_before_stop.result.is_ok());

        actor
            .handle_command(PlaybackCommand::Stop, &load_done_tx, &pre_done_tx)
            .await;
        actor.handle_load_completion(done_before_stop);

        assert!(
            backend.loaded_urls.lock().unwrap().is_empty(),
            "stale completion after Stop must never call backend.load()"
        );
        assert_eq!(hub.player_snapshot().state, PlaybackState::Idle);

        // Case 2: resolution finishes and queues `LoadCompletion` right before `ClearQueue`.
        actor
            .handle_command(
                PlaybackCommand::SetQueue {
                    items: vec![t1],
                    start_index: 0,
                },
                &load_done_tx,
                &pre_done_tx,
            )
            .await;
        let done_before_clear = tokio::time::timeout(TEST_TIMEOUT, load_done_rx.recv())
            .await
            .expect("resolve completed")
            .expect("load_done open");
        assert!(done_before_clear.result.is_ok());

        actor
            .handle_command(PlaybackCommand::ClearQueue, &load_done_tx, &pre_done_tx)
            .await;
        actor.handle_load_completion(done_before_clear);

        assert!(
            backend.loaded_urls.lock().unwrap().is_empty(),
            "stale completion after ClearQueue must never call backend.load()"
        );
        assert_eq!(hub.player_snapshot().state, PlaybackState::Idle);
        assert!(hub.queue_snapshot().entries.is_empty());
    }

    struct EmptyGateway;

    impl ProviderGateway for EmptyGateway {
        fn active_providers(&self) -> Vec<ProviderDescriptor> {
            Vec::new()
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
            _: CandidatesInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<CandidatesOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }
        fn resolve<'a>(
            &'a self,
            _: &'a str,
            _: ResolveInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<ResolveOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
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
            None
        }
    }

    #[tokio::test]
    async fn downloaded_track_plays_offline_without_active_providers() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        use crate::downloads::DownloadManager;
        use crate::model::DownloadStatus;

        struct TempDirGuard(PathBuf);
        impl Drop for TempDirGuard {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }

        let root = TempDirGuard(
            std::env::temp_dir().join(format!("vehicoule-offline-play-{}", Uuid::new_v4())),
        );
        let downloads_dir = root.0.join("downloads");

        std::fs::create_dir_all(&root.0).unwrap();
        let database = root.0.join("library.sqlite");
        let store = LibraryStore::open(&database).unwrap();
        let track = make_track(&store, "Offline Opus", Some("vid-offline"));
        let mgr = DownloadManager::new(store.clone(), &downloads_dir).unwrap();

        let payload = b"OFFLINE-PLAYABLE-AUDIO-PAYLOAD".to_vec();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let body = payload.clone();
        tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut req_buf = [0u8; 1024];
                let _ = sock.read(&mut req_buf).await;
                let resp = format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n", body.len());
                let _ = sock.write_all(resp.as_bytes()).await;
                let _ = sock.write_all(&body).await;
                let _ = sock.shutdown().await;
            }
        });

        let mut gateway = MockGateway::new();
        gateway.egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        gateway.stream_origin = format!("http://{addr}");
        let record = mgr
            .download_saved_track(track.id.clone(), &gateway)
            .await
            .expect("download completes");
        assert_eq!(record.status, DownloadStatus::Completed);
        assert_eq!(*gateway.resolve_calls.lock().unwrap(), ["vid-offline"]);
        // The one-shot server is gone. Retrying must leave the completed artifact playable.
        let again = mgr
            .download_saved_track(track.id.clone(), &gateway)
            .await
            .unwrap();
        assert_eq!(again, record);
        drop(mgr);
        drop(store);
        let store = LibraryStore::open(&database).unwrap();

        // Zero active remote providers: PlaybackCoordinator must play the completed download.
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();
        let coord = PlaybackCoordinator::spawn(
            store.clone(),
            Arc::new(EmptyGateway),
            backend.clone(),
            hub.clone(),
            CoordinatorConfig {
                allowed_local_roots: vec![downloads_dir.clone()],
                ..CoordinatorConfig::default()
            },
        );

        coord.set_queue(vec![track], 0).await.unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;

        let loaded = backend.loaded_local_files.lock().unwrap().clone();
        assert_eq!(loaded.len(), 1);
        assert_eq!(
            loaded[0].0,
            std::fs::canonicalize(&record.local_path).unwrap()
        );
        assert_eq!(loaded[0].1.as_deref(), Some(downloads_dir.as_path()));
        coord.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn completed_download_outside_authorized_roots_is_rejected() {
        use crate::model::{DownloadRecord, DownloadStatus};

        struct TempDirGuard(PathBuf);
        impl Drop for TempDirGuard {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }

        let root = TempDirGuard(
            std::env::temp_dir().join(format!("vehicoule-offline-escape-{}", Uuid::new_v4())),
        );
        let downloads_dir = root.0.join("downloads");
        let outside_dir = root.0.join("outside");
        std::fs::create_dir_all(&downloads_dir).unwrap();
        std::fs::create_dir_all(&outside_dir).unwrap();

        let store = LibraryStore::open_in_memory().unwrap();
        let rogue_track = make_track(&store, "Rogue Path", None);
        let outside_file = outside_dir.join("escape.opus");
        std::fs::write(&outside_file, b"rogue").unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-rogue".into(),
                media_id: rogue_track.id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-rogue".into(),
                source_url: "https://example.invalid/escape.opus".into(),
                local_path: outside_file.to_string_lossy().to_string(),
                total_bytes: Some(5),
                downloaded_bytes: 5,
                etag: None,
                last_modified: None,
                sha256: None,
                status: DownloadStatus::Completed,
                error_code: None,
                updated_at_ms: 9_999,
            })
            .unwrap();

        // Both a mismatched root and empty `allowed_local_roots` must fail closed.
        for roots in [vec![downloads_dir], Vec::new()] {
            let backend = Arc::new(FakeBackend::new());
            let hub = SnapshotHub::new();
            let mut player_rx = hub.subscribe_player();
            let coord = PlaybackCoordinator::spawn(
                store.clone(),
                Arc::new(EmptyGateway),
                backend.clone(),
                hub,
                CoordinatorConfig {
                    allowed_local_roots: roots,
                    ..CoordinatorConfig::default()
                },
            );
            coord.set_queue(vec![rogue_track.clone()], 0).await.unwrap();
            let err_snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
            assert!(matches!(err_snap.last_error, Some(CoreError::Playback(_))));
            assert!(backend.loaded_local_files.lock().unwrap().is_empty());
            coord.shutdown().await.unwrap();
        }
    }

    #[tokio::test]
    async fn invalidate_plugin_rejects_in_flight_load_and_stale_pre_resolve() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = make_track(&store, "Track One", Some("vid-1"));
        let t2 = make_track(&store, "Track Two", Some("vid-2"));
        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let (persist_tx, _persist_rx) = mpsc::channel(16);
        let (load_done_tx, mut load_done_rx) = mpsc::channel(16);
        let (pre_done_tx, _pre_done_rx) = mpsc::channel(8);

        let mut actor = CoordinatorActor {
            store,
            gateway,
            backend: backend.clone(),
            backend_events: backend.subscribe_events(),
            snapshots: hub.clone(),
            stream_cache: StreamUrlCache::new(),
            persist_tx,
            config: CoordinatorConfig::default(),
            queue: Vec::new(),
            shuffle_order: Vec::new(),
            current_index: None,
            loaded_track: None,
            state: PlaybackState::Idle,
            repeat_mode: RepeatMode::Off,
            shuffle: false,
            volume: 1.0,
            accent: AccentSeed::brand_fallback(),
            last_error: None,
            wants_pause: false,
            active_remote: None,
            retried_current_stream: false,
            load_gen: 0,
            load_in_flight: false,
            active_load_cancel: None,
            active_load_task: None,
            pre_resolve_gen: 0,
            pre_resolve_task: None,
            pre_resolve_cancel: None,
            pre_resolved_next: false,
            plugin_epoch: 0,
            load_started_plugin_epoch: 0,
            invalidated_plugin_epochs: HashMap::new(),
        };

        // Start loading T1 from `org.vehicoule.ytm` (`active_remote` is still None while loading).
        actor
            .handle_command(
                PlaybackCommand::SetQueue {
                    items: vec![t1, t2.clone()],
                    start_index: 0,
                },
                &load_done_tx,
                &pre_done_tx,
            )
            .await;
        let in_flight_done = tokio::time::timeout(TEST_TIMEOUT, load_done_rx.recv())
            .await
            .expect("resolve completed")
            .expect("load_done open");
        let stale_pre_gen = actor.pre_resolve_gen;

        // Invalidate `org.vehicoule.ytm` before the in-flight completion is delivered.
        let (ack_tx, ack_rx) = oneshot::channel();
        actor
            .handle_command(
                PlaybackCommand::InvalidatePlugin {
                    plugin_id: "org.vehicoule.ytm".into(),
                    ack: ack_tx,
                },
                &load_done_tx,
                &pre_done_tx,
            )
            .await;
        ack_rx.await.unwrap();

        // Delivering the in-flight completion must be rejected and never call backend.load().
        actor.handle_load_completion(in_flight_done);
        assert!(backend.loaded_urls.lock().unwrap().is_empty());
        assert_eq!(hub.player_snapshot().state, PlaybackState::Idle);

        // Delivering a stale pre-resolve completion from before invalidation must be ignored.
        actor.handle_pre_resolve_completion(stale_pre_gen, t2.id);
        assert!(!hub.queue_snapshot().pre_resolved_next);
    }

    #[tokio::test]
    async fn late_backend_error_after_stop_does_not_restart_playback() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = make_track(&store, "Around The World", Some("vid-atw"));
        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();

        let coord = PlaybackCoordinator::spawn(
            store,
            gateway.clone(),
            backend.clone(),
            hub,
            CoordinatorConfig {
                pre_resolve_debounce: Duration::from_secs(60),
                ..CoordinatorConfig::default()
            },
        );
        coord.set_queue(vec![t1], 0).await.unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
        assert_eq!(gateway.resolve_calls.lock().unwrap().len(), 1);

        coord.stop().await.unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Idle).await;

        // A late backend error after Stop must never trigger the auto-retry branch.
        backend.emit_error("late disconnect");
        tokio::time::timeout(TEST_TIMEOUT, async {
            while !backend.events_tx.is_empty() {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        coord.set_volume(0.8).await.unwrap();
        assert_eq!(
            wait_watch(&mut player_rx, |s| (s.volume - 0.8).abs() < 1e-6)
                .await
                .state,
            PlaybackState::Idle
        );
        assert_eq!(
            gateway.resolve_calls.lock().unwrap().len(),
            1,
            "late error after Stop must not re-resolve or restart playback"
        );
        coord.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn late_backend_ended_after_stop_does_not_restart_playback() {
        let store = LibraryStore::open_in_memory().unwrap();
        let t1 = make_track(&store, "Track One", Some("vid-end-1"));
        let t2 = make_track(&store, "Track Two", Some("vid-end-2"));
        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();

        let coord = PlaybackCoordinator::spawn(
            store,
            gateway.clone(),
            backend.clone(),
            hub.clone(),
            CoordinatorConfig {
                pre_resolve_debounce: Duration::from_secs(60),
                ..CoordinatorConfig::default()
            },
        );
        coord.set_queue(vec![t1, t2], 0).await.unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
        coord.set_repeat_mode(RepeatMode::One).await.unwrap();
        wait_watch(&mut player_rx, |s| s.repeat_mode == RepeatMode::One).await;

        coord.stop().await.unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Idle).await;
        let resolves_before = gateway.resolve_calls.lock().unwrap().len();
        let loads_before = backend.loaded_urls.lock().unwrap().len();

        // Queued pre-stop StateChanged + Ended events arriving after Stop must neither flip
        // state back to Playing nor repeat/advance playback.
        let _ = backend.events_tx.send(BackendEvent::StateChanged(
            backend.playhead_tx.borrow().load_id,
            PlaybackState::Playing,
        ));
        backend.emit_ended();
        // Flush actor loop with a state-change barrier so queued events are fully processed.
        coord.set_volume(0.8).await.unwrap();
        wait_watch(&mut player_rx, |s| (s.volume - 0.8).abs() < 1e-6).await;

        assert_eq!(hub.player_snapshot().state, PlaybackState::Idle);
        assert_eq!(
            gateway.resolve_calls.lock().unwrap().len(),
            resolves_before,
            "late Ended after Stop must not trigger resolution"
        );
        assert_eq!(
            backend.loaded_urls.lock().unwrap().len(),
            loads_before,
            "late Ended after Stop must not load audio"
        );
        coord.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn stalled_switch_then_stop_attributes_progress_and_history_only_to_loaded_track() {
        let store = LibraryStore::open_in_memory().unwrap();
        let track_a = make_track(&store, "Track A", Some("vid-stalled-a"));
        let track_b = make_track(&store, "Track B", Some("vid-stalled-b"));

        let gateway = Arc::new(MockGateway::new());
        let (mut b_started_rx, _b_release) = gateway.block_resolve("vid-stalled-b");
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();

        let coord = PlaybackCoordinator::spawn(
            store.clone(),
            gateway.clone(),
            backend.clone(),
            hub,
            CoordinatorConfig {
                pre_resolve_debounce: Duration::from_secs(60),
                ..CoordinatorConfig::default()
            },
        );

        coord
            .set_queue(vec![track_a.clone(), track_b.clone()], 0)
            .await
            .unwrap();
        wait_watch(&mut player_rx, |s| {
            s.state == PlaybackState::Playing
                && s.current_item.as_ref().is_some_and(|i| i.id == track_a.id)
        })
        .await;

        // Track A advances to 42 s, then we switch to track B whose resolution is blocked.
        backend.emit_playhead(42_000);
        coord.next().await.unwrap();
        wait_watch(&mut player_rx, |s| {
            s.state == PlaybackState::Loading
                && s.current_item.as_ref().is_some_and(|i| i.id == track_b.id)
        })
        .await;
        wait_watch(&mut b_started_rx, |&started| started).await;

        // Playhead still reflects A's 42 s when Stop arrives before B confirms load.
        assert_eq!(coord.playhead_watch().borrow().position_ms, 42_000);
        coord.stop().await.unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Idle).await;
        coord.flush_persistence().await;

        let progress = store.recent_progress(Universe::Music, 10).unwrap();
        assert_eq!(
            progress.len(),
            1,
            "only confirmed track A may have progress"
        );
        assert_eq!(progress[0].0.id, track_a.id);
        assert_eq!(progress[0].1.position_ms, 42_000);
        assert!(!progress[0].1.completed);
        assert!(
            progress.iter().all(|(item, _)| item.id != track_b.id),
            "unloaded track B must have zero progress rows"
        );

        let history = store.recent_history(Universe::Music, 10).unwrap();
        assert_eq!(history.len(), 1, "only confirmed track A may have history");
        assert_eq!(history[0].0.media_id, track_a.id);
        assert_eq!(history[0].0.played_ms, 42_000);
        assert!(!history[0].0.completed);
        assert!(
            history
                .iter()
                .all(|(entry, _)| entry.media_id != track_b.id),
            "unloaded track B must have zero history rows"
        );

        coord.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn rapid_skips_before_confirmation_skip_stalled_track_progress_and_history() {
        let store = LibraryStore::open_in_memory().unwrap();
        let track_a = make_track(&store, "Track A", Some("vid-skip-a"));
        let track_b = make_track(&store, "Track B", Some("vid-skip-b"));
        let track_c = make_track(&store, "Track C", Some("vid-skip-c"));

        let gateway = Arc::new(MockGateway::new());
        let (mut b_started_rx, _b_release) = gateway.block_resolve("vid-skip-b");
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();

        let coord = PlaybackCoordinator::spawn(
            store.clone(),
            gateway.clone(),
            backend.clone(),
            hub,
            CoordinatorConfig {
                pre_resolve_debounce: Duration::from_secs(60),
                ..CoordinatorConfig::default()
            },
        );

        coord
            .set_queue(vec![track_a.clone(), track_b.clone(), track_c.clone()], 0)
            .await
            .unwrap();
        wait_watch(&mut player_rx, |s| {
            s.state == PlaybackState::Playing
                && s.current_item.as_ref().is_some_and(|i| i.id == track_a.id)
        })
        .await;

        // Play A to 15 s -> skip to stalled B -> immediately skip to C.
        backend.emit_playhead(15_000);
        coord.next().await.unwrap();
        wait_watch(&mut b_started_rx, |&started| started).await;
        wait_watch(&mut player_rx, |s| {
            s.state == PlaybackState::Loading
                && s.current_item.as_ref().is_some_and(|i| i.id == track_b.id)
        })
        .await;

        coord.next().await.unwrap();
        wait_watch(&mut player_rx, |s| {
            s.state == PlaybackState::Playing
                && s.current_item.as_ref().is_some_and(|i| i.id == track_c.id)
        })
        .await;

        // Play C to 20 s -> Stop.
        backend.emit_playhead(20_000);
        coord.stop().await.unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Idle).await;
        coord.flush_persistence().await;

        let progress = store.recent_progress(Universe::Music, 10).unwrap();
        assert_eq!(progress.len(), 2, "only A and C may have progress rows");
        let prog_a = progress
            .iter()
            .find(|(item, _)| item.id == track_a.id)
            .expect("track A progress present");
        let prog_c = progress
            .iter()
            .find(|(item, _)| item.id == track_c.id)
            .expect("track C progress present");
        assert_eq!(prog_a.1.position_ms, 15_000);
        assert_eq!(prog_c.1.position_ms, 20_000);
        assert!(
            progress.iter().all(|(item, _)| item.id != track_b.id),
            "skipped unloaded track B must have zero progress rows"
        );

        let history = store.recent_history(Universe::Music, 10).unwrap();
        assert_eq!(history.len(), 2, "only A and C may have history rows");
        let hist_a: Vec<_> = history
            .iter()
            .filter(|(e, _)| e.media_id == track_a.id)
            .collect();
        let hist_b: Vec<_> = history
            .iter()
            .filter(|(e, _)| e.media_id == track_b.id)
            .collect();
        let hist_c: Vec<_> = history
            .iter()
            .filter(|(e, _)| e.media_id == track_c.id)
            .collect();
        assert_eq!(hist_a.len(), 1);
        assert_eq!(hist_a[0].0.played_ms, 15_000);
        assert!(hist_b.is_empty(), "track B must have zero history rows");
        assert_eq!(hist_c.len(), 1);
        assert_eq!(hist_c[0].0.played_ms, 20_000);

        coord.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn ended_track_marks_completed_without_attributing_elapsed_position_to_unloaded_next() {
        let store = LibraryStore::open_in_memory().unwrap();
        let track_a = make_track(&store, "Track A", Some("vid-eof-a"));
        let track_b = make_track(&store, "Track B", Some("vid-eof-b"));

        let gateway = Arc::new(MockGateway::new());
        let (mut b_started_rx, b_release) = gateway.block_resolve("vid-eof-b");
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();

        let coord = PlaybackCoordinator::spawn(
            store.clone(),
            gateway.clone(),
            backend.clone(),
            hub,
            CoordinatorConfig {
                pre_resolve_debounce: Duration::from_secs(60),
                ..CoordinatorConfig::default()
            },
        );

        coord
            .set_queue(vec![track_a.clone(), track_b.clone()], 0)
            .await
            .unwrap();
        wait_watch(&mut player_rx, |s| {
            s.state == PlaybackState::Playing
                && s.current_item.as_ref().is_some_and(|i| i.id == track_a.id)
        })
        .await;

        // Track A plays to completion and auto-advances to track B (which is blocked resolving).
        backend.emit_playhead(180_000);
        backend.emit_ended();
        wait_watch(&mut player_rx, |s| {
            s.state == PlaybackState::Loading
                && s.current_item.as_ref().is_some_and(|i| i.id == track_b.id)
        })
        .await;
        wait_watch(&mut b_started_rx, |&started| started).await;

        // While B is still resolving and playhead still holds A's 180 s, neither Pause nor a
        // duplicate Ended event may attribute A's position to B.
        coord.pause().await.unwrap();
        backend.emit_ended();
        coord.flush_persistence().await;

        let progress_before_b = store.recent_progress(Universe::Music, 10).unwrap();
        assert_eq!(progress_before_b.len(), 1);
        assert_eq!(progress_before_b[0].0.id, track_a.id);
        assert_eq!(progress_before_b[0].1.position_ms, 180_000);
        assert!(progress_before_b[0].1.completed);
        assert!(
            progress_before_b
                .iter()
                .all(|(item, _)| item.id != track_b.id),
            "track B must not inherit A's elapsed position before B confirms load"
        );

        let history_before_b = store.recent_history(Universe::Music, 10).unwrap();
        assert_eq!(history_before_b.len(), 1);
        assert_eq!(history_before_b[0].0.media_id, track_a.id);
        assert_eq!(history_before_b[0].0.played_ms, 180_000);
        assert!(history_before_b[0].0.completed);

        // The pause requested while B was resolving must carry through to its new load.
        backend.emit_playhead(0);
        b_release.notify_waiters();
        wait_watch(&mut player_rx, |s| {
            s.state == PlaybackState::Paused
                && s.current_item.as_ref().is_some_and(|i| i.id == track_b.id)
        })
        .await;

        backend.emit_playhead(5_000);
        coord.stop().await.unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Idle).await;
        coord.flush_persistence().await;

        let progress_after_b = store.recent_progress(Universe::Music, 10).unwrap();
        assert_eq!(progress_after_b.len(), 2);
        let prog_a = progress_after_b
            .iter()
            .find(|(item, _)| item.id == track_a.id)
            .expect("track A progress present");
        let prog_b = progress_after_b
            .iter()
            .find(|(item, _)| item.id == track_b.id)
            .expect("track B progress present");
        assert_eq!(prog_a.1.position_ms, 180_000);
        assert!(prog_a.1.completed);
        assert_eq!(prog_b.1.position_ms, 5_000);
        assert!(!prog_b.1.completed);

        let history_after_b = store.recent_history(Universe::Music, 10).unwrap();
        assert_eq!(history_after_b.len(), 2);
        let hist_b = history_after_b
            .iter()
            .find(|(e, _)| e.media_id == track_b.id)
            .expect("track B history present");
        assert_eq!(hist_b.0.played_ms, 5_000);
        assert!(!hist_b.0.completed);

        coord.shutdown().await.unwrap();
    }

    fn verification_required_candidate(provider_id: &str, item: &MediaItem) -> TrackCandidate {
        let mut hints = EditionHints::default();
        hints.labels.push("requires_audio_verification".into());
        TrackCandidate {
            provider_id: provider_id.into(),
            title: item.title.clone(),
            artists: item.artists.clone(),
            album: item.album.clone(),
            duration_ms: item.duration_ms,
            isrc: item.isrc.clone(),
            artwork_url: None,
            edition_hints: hints,
        }
    }

    fn safe_candidate(provider_id: &str, item: &MediaItem) -> TrackCandidate {
        TrackCandidate {
            provider_id: provider_id.into(),
            title: item.title.clone(),
            artists: item.artists.clone(),
            album: item.album.clone(),
            duration_ms: item.duration_ms,
            isrc: item.isrc.clone(),
            artwork_url: None,
            edition_hints: EditionHints::default(),
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn matcher_needs_audio_verification_matched_plays_and_attaches_ref() {
        let store = LibraryStore::open_in_memory().unwrap();
        let hub = SnapshotHub::new();
        let backend = Arc::new(FakeBackend::new());
        let gateway = Arc::new(MockGateway::new());

        let track = make_track(&store, "Midnight City", None);
        gateway.set_candidates(vec![verification_required_candidate("verif-ok", &track)]);

        let seen_ids = Arc::new(Mutex::new(Vec::new()));
        let seen_clone = Arc::clone(&seen_ids);
        let cfg = CoordinatorConfig {
            audio_verifier: Some(AudioVerifier::new(move |_item, cand| {
                seen_clone.lock().unwrap().push(cand.provider_id.clone());
                Box::pin(async { AudioVerificationOutcome::Matched })
            })),
            ..CoordinatorConfig::default()
        };

        let coord = PlaybackCoordinator::spawn(
            store.clone(),
            gateway.clone(),
            backend.clone(),
            hub.clone(),
            cfg,
        );
        let mut player_rx = hub.subscribe_player();
        coord.set_queue(vec![track.clone()], 0).await.unwrap();

        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
        coord.flush_persistence().await;

        assert_eq!(*seen_ids.lock().unwrap(), vec!["verif-ok".to_string()]);
        assert_eq!(*gateway.resolve_calls.lock().unwrap(), vec!["verif-ok"]);
        assert_eq!(*backend.load_count_watch().borrow(), 1);
        let refs = store.refs_for_media(&track.id).unwrap();
        assert!(
            refs.iter()
                .any(|r| r.role == RefRole::Playback && r.provider_item_id == "verif-ok")
        );

        coord.shutdown().await.unwrap();
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn matcher_needs_audio_verification_rejected_uses_safe_fallback_only() {
        let store = LibraryStore::open_in_memory().unwrap();
        let hub = SnapshotHub::new();
        let backend = Arc::new(FakeBackend::new());
        let gateway = Arc::new(MockGateway::new());

        let track = make_track(&store, "Genesis", None);
        // Top candidate requires verification (higher score via ISRC), second is a safe auto-accept fallback.
        let mut risky = verification_required_candidate("risky-vid", &track);
        risky.isrc = Some("FRZ010700010".into());
        let mut item_with_isrc = track.clone();
        item_with_isrc.isrc = Some("FRZ010700010".into());
        store.upsert_media_item(&item_with_isrc).unwrap();
        let mut fallback = safe_candidate("safe-fallback", &item_with_isrc);
        fallback.isrc = None;
        gateway.set_candidates(vec![risky, fallback]);

        let cfg = CoordinatorConfig {
            audio_verifier: Some(AudioVerifier::new(|_, _| {
                Box::pin(async { AudioVerificationOutcome::Rejected })
            })),
            ..CoordinatorConfig::default()
        };

        let coord = PlaybackCoordinator::spawn(
            store.clone(),
            gateway.clone(),
            backend.clone(),
            hub.clone(),
            cfg,
        );
        let mut player_rx = hub.subscribe_player();
        coord
            .set_queue(vec![item_with_isrc.clone()], 0)
            .await
            .unwrap();

        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
        coord.flush_persistence().await;

        assert_eq!(
            *gateway.resolve_calls.lock().unwrap(),
            vec!["safe-fallback"]
        );
        assert_eq!(*backend.load_count_watch().borrow(), 1);
        let refs = store.refs_for_media(&item_with_isrc.id).unwrap();
        assert!(
            refs.iter()
                .any(|r| r.role == RefRole::Playback && r.provider_item_id == "safe-fallback")
        );

        coord.shutdown().await.unwrap();
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn matcher_needs_audio_verification_rejected_without_fallback_returns_no_match() {
        let store = LibraryStore::open_in_memory().unwrap();
        let hub = SnapshotHub::new();
        let backend = Arc::new(FakeBackend::new());
        let gateway = Arc::new(MockGateway::new());

        let track = make_track(&store, "Strobe", None);
        gateway.set_candidates(vec![verification_required_candidate("risky-only", &track)]);

        let cfg = CoordinatorConfig {
            audio_verifier: Some(AudioVerifier::new(|_, _| {
                Box::pin(async { AudioVerificationOutcome::Rejected })
            })),
            ..CoordinatorConfig::default()
        };

        let coord = PlaybackCoordinator::spawn(
            store.clone(),
            gateway.clone(),
            backend.clone(),
            hub.clone(),
            cfg,
        );
        let mut player_rx = hub.subscribe_player();
        coord.set_queue(vec![track.clone()], 0).await.unwrap();

        let snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
        assert!(matches!(snap.last_error, Some(CoreError::NoMatch)));
        coord.flush_persistence().await;

        assert!(gateway.resolve_calls.lock().unwrap().is_empty());
        assert_eq!(*backend.load_count_watch().borrow(), 0);
        assert!(store.refs_for_media(&track.id).unwrap().is_empty());

        coord.shutdown().await.unwrap();
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn matcher_needs_audio_verification_unavailable_surfaces_needs_review_and_never_plays() {
        for explicit_verifier in [false, true] {
            let store = LibraryStore::open_in_memory().unwrap();
            let hub = SnapshotHub::new();
            let backend = Arc::new(FakeBackend::new());
            let gateway = Arc::new(MockGateway::new());

            let track = make_track(&store, "Intro", None);
            gateway.set_candidates(vec![verification_required_candidate("unverified", &track)]);

            let cfg = CoordinatorConfig {
                audio_verifier: explicit_verifier.then(|| {
                    AudioVerifier::new(|_, _| {
                        Box::pin(async { AudioVerificationOutcome::Unavailable })
                    })
                }),
                ..CoordinatorConfig::default()
            };

            let coord = PlaybackCoordinator::spawn(
                store.clone(),
                gateway.clone(),
                backend.clone(),
                hub.clone(),
                cfg,
            );
            let mut player_rx = hub.subscribe_player();
            coord.set_queue(vec![track.clone()], 0).await.unwrap();

            let snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
            assert!(
                matches!(snap.last_error, Some(CoreError::MatchNeedsReview)),
                "explicit_verifier={explicit_verifier}: expected MatchNeedsReview, got {:?}",
                snap.last_error
            );
            coord.flush_persistence().await;

            assert!(gateway.resolve_calls.lock().unwrap().is_empty());
            assert_eq!(*backend.load_count_watch().borrow(), 0);
            assert!(store.refs_for_media(&track.id).unwrap().is_empty());

            coord.shutdown().await.unwrap();
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn matcher_direct_needs_review_surfaces_match_needs_review_without_playback() {
        let store = LibraryStore::open_in_memory().unwrap();
        let hub = SnapshotHub::new();
        let backend = Arc::new(FakeBackend::new());
        let gateway = Arc::new(MockGateway::new());

        let mut track = make_track(&store, "Midnight City", None);
        track.duration_ms = Some(243_000);
        store.upsert_media_item(&track).unwrap();
        // Ambiguous score in [0.56, 0.78): partial title + artist match, missing duration/album.
        let mut review_cand = safe_candidate("ambiguous-vid", &track);
        review_cand.title = "Midnight City Extended Cut".into();
        review_cand.duration_ms = Some(218_000);
        review_cand.album = None;
        let outcome = rank_candidates(
            &MatchTarget {
                title: track.title.clone(),
                artists: track.artists.clone(),
                album: track.album.clone(),
                duration_ms: track.duration_ms,
                isrc: track.isrc.clone(),
                explicit: Some(track.explicit),
            },
            std::slice::from_ref(&review_cand),
            None,
        );
        assert!(
            matches!(outcome.decision, MatchDecision::NeedsReview { .. }),
            "fixture must produce NeedsReview, got {:?}",
            outcome.decision
        );
        gateway.set_candidates(vec![review_cand]);

        let coord = PlaybackCoordinator::spawn(
            store.clone(),
            gateway.clone(),
            backend.clone(),
            hub.clone(),
            CoordinatorConfig::default(),
        );
        let mut player_rx = hub.subscribe_player();
        coord.set_queue(vec![track.clone()], 0).await.unwrap();

        let snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
        assert!(matches!(snap.last_error, Some(CoreError::MatchNeedsReview)));
        coord.flush_persistence().await;

        assert!(gateway.resolve_calls.lock().unwrap().is_empty());
        assert_eq!(*backend.load_count_watch().borrow(), 0);
        assert!(store.refs_for_media(&track.id).unwrap().is_empty());

        coord.shutdown().await.unwrap();
    }
}
