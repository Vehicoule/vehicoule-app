//! Non-blocking [`PlaybackCoordinator`] actor, command/backend event orchestration,
//! load-generation fencing, and dedicated off-loop SQLite persistence worker.

use std::collections::HashMap;
use std::sync::Arc;

use tokio::sync::{broadcast, mpsc, oneshot, watch};
use tokio::task::JoinHandle;
use vehicoule_egress::{CallCancel, GrantToken};

use super::preload::{PreResolveCompletion, PreResolver};
use super::queue::{PlaybackQueue, RemoveOutcome};
use super::resolver::{ResolveContext, ResolvedTarget, StreamUrlCache, resolve_item};
use super::{
    BackendEvent, CoordinatorConfig, PlaybackBackend, PlaybackState, PlayheadSnapshot, now_epoch_ms,
};
use crate::db::LibraryStore;
use crate::error::CoreError;
use crate::gateway::ProviderGateway;
use crate::model::{
    AccentSeed, MediaId, MediaItem, PlaybackProgress, ProviderRef, RepeatMode, SessionQueue,
};
use crate::snapshots::{PlayerSnapshot, SnapshotHub};

pub(super) enum PlaybackCommand {
    Ready(oneshot::Sender<()>),
    SetQueue {
        items: Vec<MediaItem>,
        start_index: usize,
    },
    SetQueueForSelection {
        items: Vec<MediaItem>,
        start_index: usize,
        expected_media_id: Option<MediaId>,
        expected_load_id: Option<u64>,
        ack: oneshot::Sender<bool>,
    },
    EnqueueNext(MediaItem),
    EnqueueEnd(MediaItem),
    RemoveAt(usize),
    RemoveEntry(u64),
    MoveItem {
        from: usize,
        to: usize,
    },
    MoveEntry {
        entry_id: u64,
        to: usize,
    },
    ClearQueue,
    PrepareMediaDeletion {
        media_id: MediaId,
        ack: oneshot::Sender<Result<(), CoreError>>,
    },
    Play,
    Pause,
    TogglePlayPause,
    TogglePlayPauseForSelection {
        expected_media_id: MediaId,
        expected_load_id: Option<u64>,
        expected_will_pause: bool,
        ack: oneshot::Sender<bool>,
    },
    Stop,
    Suspend(oneshot::Sender<Result<(), CoreError>>),
    Next,
    Previous,
    JumpTo(usize),
    JumpToEntry(u64),
    Seek {
        position_ms: u64,
        load_id: Option<u64>,
    },
    SeekForSelection {
        expected_media_id: MediaId,
        expected_load_id: Option<u64>,
        position_ms: u64,
        ack: oneshot::Sender<bool>,
    },
    SetVolume(f32),
    SetRepeatMode(RepeatMode),
    CycleRepeat(oneshot::Sender<RepeatMode>),
    ToggleShuffle,
    InvalidatePlugin {
        plugin_id: String,
        ack: oneshot::Sender<()>,
    },
    InvalidateRevokedPlugin {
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

pub(super) enum PersistOp {
    Playback {
        progress: PlaybackProgress,
        history_started_at_ms: Option<i64>,
    },
    AttachPlaybackRef(Box<ProviderRef>, vehicoule_egress::GrantToken),
    Fence(oneshot::Sender<Result<(), CoreError>>),
}

#[derive(Clone)]
struct SessionCheckpoint {
    queue: Arc<SessionQueue>,
    position_ms: u64,
}

struct PendingLoad {
    generation: u64,
    plugin_epoch: u64,
    cancel: CallCancel,
    task: JoinHandle<()>,
}

#[derive(Clone, Copy)]
struct SeekCheckpoint {
    seek_id: u64,
    target_ms: u64,
}

struct LoadedTrack {
    load_id: u64,
    confirmed: bool,
    start_position_ms: u64,
    matched_ref: Option<(Box<ProviderRef>, vehicoule_egress::GrantToken)>,
    media_id: MediaId,
    duration_ms: Option<u64>,
    started_at_ms: i64,
    history_recorded: bool,
    seek_checkpoint: Option<SeekCheckpoint>,
}

fn positive_duration_ms(observed: Option<u64>, metadata: Option<u64>) -> Option<u64> {
    observed
        .filter(|&d| d > 0)
        .or_else(|| metadata.filter(|&d| d > 0))
}

impl LoadedTrack {
    // Bridge dispatch can return before the backend reports a playhead causally after the seek.
    // Keep an admitted target until that seek is confirmed or explicitly rejected.
    fn checkpoint_sample(&self, backend: &dyn PlaybackBackend) -> PlayheadSnapshot {
        let mut sample = *backend.playhead_watch().borrow();
        let Some(checkpoint) = self.seek_checkpoint else {
            return sample;
        };
        if sample.load_id == self.load_id
            && !sample.ended
            && sample.seek_id < checkpoint.seek_id
            && !backend.seek_was_rejected(self.load_id, checkpoint.seek_id)
        {
            let duration_ms = positive_duration_ms(sample.duration_ms, self.duration_ms);
            sample.position_ms =
                duration_ms.map_or(checkpoint.target_ms, |d| d.min(checkpoint.target_ms));
        }
        sample
    }

    fn error_resume_position_ms(&self, sample: PlayheadSnapshot) -> u64 {
        if sample.load_id == self.load_id
            && (self.confirmed || sample.confirmed || sample.position_ms > 0)
        {
            sample.position_ms
        } else {
            self.start_position_ms
        }
    }
}

pub(super) struct LoadCompletion {
    pub(super) generation: u64,
    pub(super) media_id: MediaId,
    pub(super) duration_ms: Option<u64>,
    pub(super) start_position_ms: u64,
    pub(super) result: Result<ResolvedTarget, CoreError>,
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
    /// Open a host session with the restored queue and player snapshots ready to read.
    pub async fn start(
        store: LibraryStore,
        gateway: Arc<dyn ProviderGateway>,
        backend: Arc<dyn PlaybackBackend>,
        config: CoordinatorConfig,
    ) -> Result<Self, CoreError> {
        let playback = Self::spawn(store, gateway, backend, SnapshotHub::new(), config);
        playback.wait_until_ready().await?;
        Ok(playback)
    }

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

        let actor = CoordinatorActor::new(
            store,
            gateway,
            backend.clone(),
            snapshots.clone(),
            stream_cache.clone(),
            persist_tx,
            config,
        );

        spawn_persistence_worker(
            actor.store.clone(),
            snapshots.clone(),
            persist_rx,
            actor.session_tx.subscribe(),
        );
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

    /// Waits for the initial Player and Queue snapshots, including any restored session.
    pub async fn wait_until_ready(&self) -> Result<(), CoreError> {
        let (ack, done) = oneshot::channel();
        self.send(PlaybackCommand::Ready(ack)).await?;
        done.await
            .map_err(|_| CoreError::Playback("playback coordinator stopped".into()))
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

    /// Replaces the queue only if the actor still displays `expected_media_id` and
    /// `expected_load_id` when the command executes. Returns `true` when applied.
    pub async fn set_queue_for_selection(
        &self,
        items: Vec<MediaItem>,
        start_index: usize,
        expected_media_id: Option<MediaId>,
        expected_load_id: Option<u64>,
    ) -> Result<bool, CoreError> {
        let (ack, done) = oneshot::channel();
        self.send(PlaybackCommand::SetQueueForSelection {
            items,
            start_index,
            expected_media_id,
            expected_load_id,
            ack,
        })
        .await?;
        done.await
            .map_err(|_| CoreError::Playback("playback coordinator stopped".into()))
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

    pub async fn remove_entry(&self, entry_id: u64) -> Result<(), CoreError> {
        self.send(PlaybackCommand::RemoveEntry(entry_id)).await
    }

    pub async fn move_item(&self, from: usize, to: usize) -> Result<(), CoreError> {
        self.send(PlaybackCommand::MoveItem { from, to }).await
    }

    pub async fn move_entry(&self, entry_id: u64, to: usize) -> Result<(), CoreError> {
        self.send(PlaybackCommand::MoveEntry { entry_id, to }).await
    }

    pub async fn clear_queue(&self) -> Result<(), CoreError> {
        self.send(PlaybackCommand::ClearQueue).await
    }

    /// Reject queued items and wait for writes from previously removed entries.
    /// The caller must exclude new queue admissions until deletion finishes.
    pub async fn prepare_media_deletion(&self, media_id: MediaId) -> Result<(), CoreError> {
        let (ack, done) = oneshot::channel();
        self.send(PlaybackCommand::PrepareMediaDeletion { media_id, ack })
            .await?;
        done.await
            .map_err(|_| CoreError::Storage("playback deletion check interrupted".into()))?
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

    /// Toggles playback only if the actor still displays `expected_media_id`, `expected_load_id`,
    /// and toggle direction `expected_will_pause` when the command executes. Returns `true` when
    /// applied.
    pub async fn toggle_play_pause_for_selection(
        &self,
        expected_media_id: MediaId,
        expected_load_id: Option<u64>,
        expected_will_pause: bool,
    ) -> Result<bool, CoreError> {
        let (ack, done) = oneshot::channel();
        self.send(PlaybackCommand::TogglePlayPauseForSelection {
            expected_media_id,
            expected_load_id,
            expected_will_pause,
            ack,
        })
        .await?;
        done.await
            .map_err(|_| CoreError::Playback("playback coordinator stopped".into()))
    }

    pub async fn stop(&self) -> Result<(), CoreError> {
        self.send(PlaybackCommand::Stop).await
    }

    /// Releases the transport while keeping the selection and its position ready to resume.
    pub async fn suspend(&self) -> Result<(), CoreError> {
        let (ack, done) = oneshot::channel();
        self.send(PlaybackCommand::Suspend(ack)).await?;
        done.await
            .map_err(|_| CoreError::Playback("playback coordinator stopped".into()))?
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

    pub async fn jump_to_entry(&self, entry_id: u64) -> Result<(), CoreError> {
        self.send(PlaybackCommand::JumpToEntry(entry_id)).await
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

    /// Seeks only if the actor still displays `expected_media_id` and `expected_load_id` when the
    /// command executes, allowing a confirmed load or a suspended `Paused`/`Error` selection with
    /// no load. Returns `true` when the command was accepted, not when the backend has rendered it.
    pub async fn seek_for_selection(
        &self,
        expected_media_id: MediaId,
        expected_load_id: Option<u64>,
        position_ms: u64,
    ) -> Result<bool, CoreError> {
        let (ack, done) = oneshot::channel();
        self.send(PlaybackCommand::SeekForSelection {
            expected_media_id,
            expected_load_id,
            position_ms,
            ack,
        })
        .await?;
        done.await
            .map_err(|_| CoreError::Playback("playback coordinator stopped".into()))
    }

    pub async fn set_volume(&self, volume: f32) -> Result<(), CoreError> {
        self.send(PlaybackCommand::SetVolume(volume)).await
    }

    /// Advance the actor's current mode and acknowledge the published change.
    pub async fn cycle_repeat(&self) -> Result<RepeatMode, CoreError> {
        let (ack, done) = oneshot::channel();
        self.send(PlaybackCommand::CycleRepeat(ack)).await?;
        done.await
            .map_err(|_| CoreError::Playback("playback coordinator stopped".into()))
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

    /// Evicts cached streams and stops active playback for `plugin_id` only when backed by a
    /// revoked grant, preserving streams and in-flight loads created by a newly committed
    /// replacement activation.
    pub async fn invalidate_revoked_plugin(&self, plugin_id: String) -> Result<(), CoreError> {
        self.stream_cache.invalidate_revoked_plugin(&plugin_id);
        let (ack, ack_rx) = oneshot::channel();
        self.send(PlaybackCommand::InvalidateRevokedPlugin { plugin_id, ack })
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
    pub(super) async fn flush_persistence(&self) {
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

#[derive(Clone)]
struct ActiveRemote {
    plugin_id: String,
    provider_id: String,
    grant: GrantToken,
}

pub(super) struct CoordinatorActor {
    store: LibraryStore,
    gateway: Arc<dyn ProviderGateway>,
    backend: Arc<dyn PlaybackBackend>,
    backend_events: broadcast::Receiver<BackendEvent>,
    snapshots: SnapshotHub,
    stream_cache: StreamUrlCache,
    persist_tx: mpsc::Sender<PersistOp>,
    config: CoordinatorConfig,

    queue: PlaybackQueue,
    preload: PreResolver,
    loaded_track: Option<LoadedTrack>,
    state: PlaybackState,
    volume: f32,
    accent: AccentSeed,
    last_error: Option<CoreError>,
    wants_pause: bool,
    active_remote: Option<ActiveRemote>,
    retried_current_stream: bool,
    resume_position_ms: Option<u64>,
    last_persisted_position: Option<(u64, u64)>,
    session_checkpoint: SessionCheckpoint,
    session_queue_revision: u64,
    session_tx: watch::Sender<Option<SessionCheckpoint>>,

    load_gen: u64,
    seek_gen: u64,
    pending_load: Option<PendingLoad>,
    plugin_epoch: u64,
    invalidated_plugin_epochs: HashMap<String, u64>,
}

impl CoordinatorActor {
    pub(super) fn new(
        store: LibraryStore,
        gateway: Arc<dyn ProviderGateway>,
        backend: Arc<dyn PlaybackBackend>,
        snapshots: SnapshotHub,
        stream_cache: StreamUrlCache,
        persist_tx: mpsc::Sender<PersistOp>,
        config: CoordinatorConfig,
    ) -> Self {
        let backend_events = backend.subscribe_events();
        let queue = PlaybackQueue::new();
        let (session_tx, _) = watch::channel(None);
        Self {
            store,
            gateway,
            backend,
            backend_events,
            snapshots,
            stream_cache,
            persist_tx,
            config,
            session_checkpoint: SessionCheckpoint {
                queue: Arc::new(queue.session_queue()),
                position_ms: 0,
            },
            session_queue_revision: queue.revision(),
            session_tx,
            queue,
            preload: PreResolver::new(),
            loaded_track: None,
            state: PlaybackState::Idle,
            volume: 1.0,
            accent: AccentSeed::brand_fallback(),
            last_error: None,
            wants_pause: false,
            active_remote: None,
            retried_current_stream: false,
            resume_position_ms: None,
            last_persisted_position: None,
            load_gen: 0,
            seek_gen: 0,
            pending_load: None,
            plugin_epoch: 0,
            invalidated_plugin_epochs: HashMap::new(),
        }
    }

    #[cfg(test)]
    pub(super) fn pre_resolve_generation(&self) -> u64 {
        self.preload.generation()
    }

    async fn run(mut self, mut rx: mpsc::Receiver<PlaybackCommand>) {
        let (load_done_tx, mut load_done_rx) = mpsc::channel::<LoadCompletion>(16);
        let (pre_done_tx, mut pre_done_rx) = mpsc::channel::<PreResolveCompletion>(8);
        let mut playhead_updates = self.backend.playhead_watch();

        let persist_enabled = !self.config.progress_persist_interval.is_zero();
        let mut progress_tick = tokio::time::interval(
            self.config
                .progress_persist_interval
                .max(std::time::Duration::from_millis(1)),
        );
        progress_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        progress_tick.tick().await;

        self.restore_session().await;
        self.publish_all();

        let shutdown_ack = loop {
            tokio::select! {
                biased;
                cmd = rx.recv() => {
                    let Some(cmd) = cmd else { break None };
                    match cmd {
                        PlaybackCommand::Ready(ack) => { let _ = ack.send(()); }
                        PlaybackCommand::Shutdown(ack) => break Some(ack),
                        PlaybackCommand::Suspend(ack) => {
                            self.suspend_transport().await;
                            self.checkpoint_session();
                            let _ = ack.send(self.flush_persistence().await);
                        }
                        cmd => {
                            self.handle_command(cmd, &load_done_tx, &pre_done_tx).await;
                            self.checkpoint_session();
                        }
                    }
                }
                Some(done) = load_done_rx.recv() => {
                    self.handle_load_completion(done);
                    self.checkpoint_session();
                }
                evt = self.backend_events.recv() => {
                    match evt {
                        Ok(event) => {
                            self.handle_backend_event(event, &load_done_tx, &pre_done_tx).await;
                            self.checkpoint_session();
                        }
                        Err(broadcast::error::RecvError::Lagged(_)) => {}
                        Err(broadcast::error::RecvError::Closed) => break None,
                    }
                }
                Some(completion) = pre_done_rx.recv() => {
                    self.handle_pre_resolve_completion(completion);
                }
                Ok(()) = playhead_updates.changed(), if matches!(self.state, PlaybackState::Paused | PlaybackState::Buffering)
                    && self.loaded_track.is_some() => {
                    let sample = *playhead_updates.borrow_and_update();
                    if sample.confirmed && !sample.ended && !sample.is_playing
                        && self.loaded_track.as_ref().is_some_and(|track| {
                            track.load_id == sample.load_id
                                && track
                                    .seek_checkpoint
                                    .is_none_or(|checkpoint| sample.seek_id >= checkpoint.seek_id)
                        })
                    {
                        self.snapshots.notify_paused_playhead();
                    }
                    self.checkpoint_session();
                }
                _ = progress_tick.tick(), if persist_enabled && self.state == PlaybackState::Playing => {
                    self.flush_periodic_progress();
                    self.checkpoint_session();
                }
            }
        };

        self.cancel_active_load();
        self.preload.cancel();
        self.flush_current_progress(false, true).await;
        self.checkpoint_session();
        let _ = self.backend.stop();
        let result = self.flush_persistence().await;

        // Drop the actor (and its `Arc<dyn PlaybackBackend>`) on a blocking thread so native
        // backend teardown (e.g. `mpv_terminate_destroy`) finishes cleanly while Tokio workers
        // remain alive, before acknowledging shutdown to the caller.
        let _ = tokio::task::spawn_blocking(move || drop(self)).await;
        if let Some(ack) = shutdown_ack {
            let _ = ack.send(result);
        }
    }

    async fn flush_persistence(&self) -> Result<(), CoreError> {
        let (ack, done) = oneshot::channel();
        self.persist_tx
            .send(PersistOp::Fence(ack))
            .await
            .map_err(|_| CoreError::Storage("playback writer stopped".into()))?;
        done.await
            .map_err(|_| CoreError::Storage("playback writer stopped".into()))?
    }

    async fn restore_session(&mut self) {
        let store = self.store.clone();
        let restored = tokio::task::spawn_blocking(move || {
            let Some(session) = store.load_playback_session()? else {
                return Ok::<_, CoreError>(None);
            };
            let queue = PlaybackQueue::restore(&session.queue, |id| {
                session.items.get(id).cloned().flatten()
            });
            let position_ms = queue.current_index().map_or(0, |_| session.position_ms);
            let checkpoint = SessionCheckpoint {
                queue: Arc::new(queue.session_queue()),
                position_ms,
            };
            Ok(Some((checkpoint, queue)))
        })
        .await;
        match restored {
            Ok(Ok(Some((checkpoint, queue)))) => {
                if queue.current_index().is_some() {
                    self.resume_position_ms = Some(checkpoint.position_ms);
                    self.wants_pause = true;
                    self.state = PlaybackState::Paused;
                }
                self.session_checkpoint = checkpoint;
                self.session_queue_revision = queue.revision();
                self.queue = queue;
            }
            Ok(Ok(None)) => {}
            Ok(Err(error)) => eprintln!("Could not restore playback session: {error}"),
            Err(error) => eprintln!("Playback session restore task failed: {error}"),
        }
    }

    fn session_position_ms(&self) -> u64 {
        if let Some(track) = &self.loaded_track {
            let sample = track.checkpoint_sample(self.backend.as_ref());
            if sample.load_id == track.load_id && (sample.confirmed || track.confirmed) {
                if sample.ended { 0 } else { sample.position_ms }
            } else {
                track.start_position_ms
            }
        } else {
            self.resume_position_ms.unwrap_or(0)
        }
    }

    fn checkpoint_session(&mut self) {
        let position_ms = self.session_position_ms();
        let revision = self.queue.revision();
        if revision != self.session_queue_revision {
            self.session_checkpoint.queue = Arc::new(self.queue.session_queue());
            self.session_queue_revision = revision;
        } else if position_ms == self.session_checkpoint.position_ms {
            return;
        }
        self.session_checkpoint.position_ms = position_ms;
        self.session_tx
            .send_replace(Some(self.session_checkpoint.clone()));
    }

    pub(super) fn handle_pre_resolve_completion(&mut self, completion: PreResolveCompletion) {
        if self.state != PlaybackState::Playing {
            return;
        }
        let expected_next = self
            .queue
            .next_index()
            .and_then(|i| self.queue.get(i))
            .map(|m| &m.id);
        if self.preload.mark_completed(completion, expected_next) {
            self.publish_queue();
        }
    }

    pub(super) async fn handle_command(
        &mut self,
        cmd: PlaybackCommand,
        load_done_tx: &mpsc::Sender<LoadCompletion>,
        pre_done_tx: &mpsc::Sender<PreResolveCompletion>,
    ) {
        match cmd {
            PlaybackCommand::SetQueue { items, start_index } => {
                self.apply_set_queue(items, start_index, load_done_tx).await;
            }
            PlaybackCommand::SetQueueForSelection {
                items,
                start_index,
                expected_media_id,
                expected_load_id,
                ack,
            } => {
                let matched = self.matches_selection(expected_media_id.as_ref(), expected_load_id);
                if matched {
                    self.apply_set_queue(items, start_index, load_done_tx).await;
                }
                let _ = ack.send(matched);
            }
            PlaybackCommand::EnqueueNext(item) => {
                self.queue.enqueue_next(item);
                self.preload.cancel();
                self.publish_queue();
                if self.state == PlaybackState::Playing {
                    self.schedule_pre_resolve(pre_done_tx);
                }
            }
            PlaybackCommand::EnqueueEnd(item) => {
                let next_before = self
                    .queue
                    .next_index()
                    .and_then(|i| self.queue.entry_id_at(i));
                self.queue.enqueue_end(item);
                let next_after = self
                    .queue
                    .next_index()
                    .and_then(|i| self.queue.entry_id_at(i));
                if next_before != next_after {
                    self.preload.cancel();
                }
                self.publish_queue();
                if self.state == PlaybackState::Playing && !self.preload.is_pre_resolved() {
                    self.schedule_pre_resolve(pre_done_tx);
                }
            }
            PlaybackCommand::RemoveAt(index) => {
                let outcome = self.queue.remove_at(index);
                self.handle_remove_outcome(outcome, load_done_tx, pre_done_tx)
                    .await;
            }
            PlaybackCommand::RemoveEntry(entry_id) => {
                let outcome = self.queue.remove_entry(entry_id);
                self.handle_remove_outcome(outcome, load_done_tx, pre_done_tx)
                    .await;
            }
            PlaybackCommand::MoveItem { from, to } => {
                if !self.queue.move_item(from, to) {
                    return;
                }
                self.preload.cancel();
                self.publish_queue();
                if self.state == PlaybackState::Playing {
                    self.schedule_pre_resolve(pre_done_tx);
                }
            }
            PlaybackCommand::MoveEntry { entry_id, to } => {
                if !self.queue.move_entry(entry_id, to) {
                    return;
                }
                self.preload.cancel();
                self.publish_queue();
                if self.state == PlaybackState::Playing {
                    self.schedule_pre_resolve(pre_done_tx);
                }
            }
            PlaybackCommand::PrepareMediaDeletion { media_id, ack } => {
                if self.queue.contains_media(&media_id) {
                    let _ = ack.send(Err(CoreError::InvalidInput(
                        "cannot delete media while it is queued".into(),
                    )));
                } else {
                    // Forward the acknowledgement so the actor can keep processing transport events.
                    let _ = self.persist_tx.send(PersistOp::Fence(ack)).await;
                }
            }
            PlaybackCommand::ClearQueue => {
                self.queue.clear();
                self.accent = AccentSeed::brand_fallback();
                self.stop_transport(PlaybackState::Idle, None).await;
            }
            PlaybackCommand::Play => self.play(load_done_tx).await,
            PlaybackCommand::Pause => self.pause().await,
            PlaybackCommand::TogglePlayPause => {
                self.apply_toggle_play_pause(load_done_tx).await;
            }
            PlaybackCommand::TogglePlayPauseForSelection {
                expected_media_id,
                expected_load_id,
                expected_will_pause,
                ack,
            } => {
                let matched = self.matches_selection(Some(&expected_media_id), expected_load_id)
                    && self.toggle_will_pause() == expected_will_pause;
                if matched {
                    self.apply_toggle_play_pause(load_done_tx).await;
                }
                let _ = ack.send(matched);
            }
            PlaybackCommand::Stop => {
                self.stop_transport(PlaybackState::Idle, None).await;
            }
            PlaybackCommand::Next => {
                if let Some(next) = self.queue.next_index() {
                    self.switch_track(next, load_done_tx).await;
                } else {
                    self.stop_transport(PlaybackState::Idle, None).await;
                }
            }
            PlaybackCommand::Previous => {
                if self.state == PlaybackState::Paused
                    && self.loaded_track.is_none()
                    && self
                        .resume_position_ms
                        .is_some_and(|position| position > 3_000)
                {
                    self.apply_seek(0).await;
                    return;
                }
                let confirmed = self.loaded_track.as_ref().and_then(|track| {
                    let ph = track
                        .checkpoint_sample(self.backend.as_ref())
                        .for_load(Some(track.load_id));
                    (track.confirmed || ph.confirmed).then_some(ph)
                });
                if self.pending_load.is_none()
                    && let Some(ph) = confirmed
                    && ph.position_ms > 3_000
                {
                    // EOF blocks a restart seek, not navigation to a different entry below.
                    if !ph.ended {
                        self.apply_seek(0).await;
                    }
                    return;
                }
                let restart_unconfirmed = confirmed.is_none()
                    && (self.pending_load.is_some() || self.loaded_track.is_some());
                let target_index = self
                    .queue
                    .prev_index()
                    .or_else(|| self.queue.current_index().filter(|_| restart_unconfirmed));
                if let Some(index) = target_index {
                    self.switch_track(index, load_done_tx).await;
                } else if confirmed.is_some_and(|ph| !ph.ended)
                    || (self.loaded_track.is_none()
                        && self.state == PlaybackState::Paused
                        && self.resume_position_ms.is_some())
                {
                    self.apply_seek(0).await;
                }
            }
            PlaybackCommand::JumpTo(idx) => {
                if idx < self.queue.len() {
                    self.switch_track(idx, load_done_tx).await;
                }
            }
            PlaybackCommand::JumpToEntry(entry_id) => {
                if let Some(idx) = self.queue.position_of(entry_id) {
                    self.switch_track(idx, load_done_tx).await;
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
                if self.can_seek() {
                    self.apply_seek(position_ms).await;
                }
            }
            PlaybackCommand::SeekForSelection {
                expected_media_id,
                expected_load_id,
                position_ms,
                ack,
            } => {
                let accepted = self.matches_selection(Some(&expected_media_id), expected_load_id)
                    && self.can_seek();
                if accepted {
                    self.apply_seek(position_ms).await;
                }
                let _ = ack.send(accepted);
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
                self.queue.set_repeat_mode(mode);
                self.publish_order_change(pre_done_tx);
            }
            PlaybackCommand::CycleRepeat(ack) => {
                let mode = match self.queue.repeat_mode() {
                    RepeatMode::Off => RepeatMode::All,
                    RepeatMode::All => RepeatMode::One,
                    RepeatMode::One => RepeatMode::Off,
                };
                self.queue.set_repeat_mode(mode);
                self.publish_order_change(pre_done_tx);
                let _ = ack.send(mode);
            }
            PlaybackCommand::ToggleShuffle => {
                self.queue.toggle_shuffle();
                self.publish_order_change(pre_done_tx);
            }
            PlaybackCommand::InvalidatePlugin { plugin_id, ack } => {
                self.stream_cache.invalidate_plugin(&plugin_id);
                self.plugin_epoch = self.plugin_epoch.wrapping_add(1);
                self.invalidated_plugin_epochs
                    .insert(plugin_id.clone(), self.plugin_epoch);
                if self
                    .active_remote
                    .as_ref()
                    .is_some_and(|remote| remote.plugin_id == plugin_id)
                {
                    self.stop_transport(PlaybackState::Idle, None).await;
                } else {
                    self.preload.cancel();
                    self.publish_queue();
                }
                let _ = ack.send(());
            }
            PlaybackCommand::InvalidateRevokedPlugin { plugin_id, ack } => {
                self.stream_cache.invalidate_revoked_plugin(&plugin_id);
                if self.active_remote.as_ref().is_some_and(|remote| {
                    remote.plugin_id == plugin_id && remote.grant.is_revoked()
                }) {
                    self.stop_transport(PlaybackState::Idle, None).await;
                } else if self.preload.has_revoked_resolution() {
                    self.preload.cancel();
                    self.publish_queue();
                }
                let _ = ack.send(());
            }
            PlaybackCommand::SetCurrentAccent { media_id, accent } => {
                if self.accent != accent
                    && self
                        .queue
                        .current_item()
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
            PlaybackCommand::Ready(_)
            | PlaybackCommand::Suspend(_)
            | PlaybackCommand::Shutdown(_) => {}
        }
    }

    fn active_load_id(&self) -> Option<u64> {
        self.pending_load
            .as_ref()
            .map(|load| load.generation)
            .or_else(|| self.loaded_track.as_ref().map(|track| track.load_id))
    }

    fn matches_selection(
        &self,
        expected_media_id: Option<&MediaId>,
        expected_load_id: Option<u64>,
    ) -> bool {
        self.queue.current_item().map(|item| &item.id) == expected_media_id
            && self.active_load_id() == expected_load_id
    }

    async fn apply_set_queue(
        &mut self,
        items: Vec<MediaItem>,
        start_index: usize,
        load_done_tx: &mpsc::Sender<LoadCompletion>,
    ) {
        self.wants_pause = false;
        self.accent = AccentSeed::brand_fallback();
        match self.queue.replace(items, start_index) {
            None => self.stop_transport(PlaybackState::Idle, None).await,
            Some(idx) => self.switch_track(idx, load_done_tx).await,
        }
    }

    async fn apply_toggle_play_pause(&mut self, load_done_tx: &mpsc::Sender<LoadCompletion>) {
        if self.toggle_will_pause() {
            self.pause().await;
        } else if !self.queue.is_empty() {
            self.play(load_done_tx).await;
        }
    }

    fn is_suspended_seekable(&self) -> bool {
        self.pending_load.is_none()
            && self.loaded_track.is_none()
            && self.queue.current_index().is_some()
            && matches!(self.state, PlaybackState::Paused | PlaybackState::Error)
    }

    fn can_seek(&self) -> bool {
        let Some(track) = &self.loaded_track else {
            return self.is_suspended_seekable();
        };
        // StateChanged latches confirmation from either Loaded or the matching playhead.
        if self.pending_load.is_some()
            || !track.confirmed
            || !matches!(
                self.state,
                PlaybackState::Playing | PlaybackState::Paused | PlaybackState::Buffering
            )
        {
            return false;
        }
        // A command can overtake Ended. Only the matching load's terminal sample vetoes it.
        let sample = *self.backend.playhead_watch().borrow();
        sample.load_id != track.load_id || !sample.ended
    }

    async fn apply_seek(&mut self, position_ms: u64) {
        if self.is_suspended_seekable() {
            self.resume_position_ms = Some(position_ms);
            self.publish_player();
            self.snapshots.notify_paused_playhead();
            return;
        }
        let Some(load_id) = self.loaded_track.as_ref().map(|track| track.load_id) else {
            return;
        };
        self.seek_gen = self.seek_gen.wrapping_add(1).max(1);
        let seek_id = self.seek_gen;
        if let Err(err) = self.backend.seek(load_id, seek_id, position_ms) {
            self.fail_loaded_with_error(err).await;
        } else {
            if let Some(track) = &mut self.loaded_track {
                track.seek_checkpoint = Some(SeekCheckpoint {
                    seek_id,
                    target_ms: position_ms,
                });
            }
            self.flush_current_progress(false, false).await;
        }
    }

    fn toggle_will_pause(&self) -> bool {
        // While resolving, loading, awaiting confirmation or buffering, only our intent is authoritative.
        if self.pending_load.is_some()
            || matches!(
                self.state,
                PlaybackState::Loading | PlaybackState::Buffering
            )
            || self
                .loaded_track
                .as_ref()
                .is_some_and(|track| !track.confirmed)
        {
            !self.wants_pause
        } else {
            self.state == PlaybackState::Playing
        }
    }

    fn set_pause_intent(&mut self, wants_pause: bool) {
        let previous = self.toggle_will_pause();
        self.wants_pause = wants_pause;
        if previous != self.toggle_will_pause() {
            self.publish_player();
        }
    }

    async fn play(&mut self, load_done_tx: &mpsc::Sender<LoadCompletion>) {
        self.set_pause_intent(false);
        if self.pending_load.is_some() {
            return;
        }
        if self.queue.current_index().is_none() && !self.queue.is_empty() {
            self.start_load_index(0, false, 0, load_done_tx);
        } else if (matches!(self.state, PlaybackState::Idle | PlaybackState::Error)
            || self.loaded_track.is_none())
            && let Some(idx) = self.queue.current_index()
        {
            self.start_load_index(
                idx,
                false,
                self.resume_position_ms.unwrap_or(0),
                load_done_tx,
            );
        } else if let Err(err) = self.backend.play() {
            self.fail_loaded_with_error(err).await;
        }
    }

    async fn pause(&mut self) {
        self.set_pause_intent(true);
        if self.pending_load.is_some()
            || (self.state == PlaybackState::Paused && self.loaded_track.is_none())
        {
            return;
        }
        self.flush_current_progress(false, false).await;
        if let Err(err) = self.backend.pause() {
            self.fail_loaded_with_error(err).await;
        }
    }

    /// Explicit selection changes must silence the old source before resolving the next one.
    /// Preloading, automatic retries and natural end-of-track use separate paths.
    async fn switch_track(&mut self, index: usize, load_done_tx: &mpsc::Sender<LoadCompletion>) {
        if self.loaded_track.is_some() {
            self.flush_current_progress(false, true).await;
            if let Err(error) = self.backend.stop() {
                // Do not start a second source if the old transport failed to stop.
                let _ = self.backend.pause();
                self.preload.cancel();
                self.loaded_track = None;
                self.active_remote = None;
                self.resume_position_ms = None;
                self.accent = AccentSeed::brand_fallback();
                self.queue.set_current_index(Some(index));
                self.set_error(error);
                self.publish_queue();
                return;
            }
        }
        self.start_load_index(index, false, 0, load_done_tx);
    }

    async fn suspend_transport(&mut self) {
        let state = match self.state {
            PlaybackState::Idle | PlaybackState::Error => self.state,
            _ => PlaybackState::Paused,
        };
        let position = self
            .queue
            .current_index()
            .filter(|_| state != PlaybackState::Idle)
            .map(|_| self.session_position_ms());
        self.stop_transport(state, position).await;
    }

    async fn stop_transport(&mut self, state: PlaybackState, resume_position_ms: Option<u64>) {
        self.flush_current_progress(false, true).await;
        self.cancel_active_load();
        self.preload.cancel();
        self.loaded_track = None;
        self.active_remote = None;
        self.resume_position_ms = resume_position_ms;
        self.wants_pause = state == PlaybackState::Paused;
        self.state = state;
        if state != PlaybackState::Error {
            self.last_error = None;
        }
        let _ = self.backend.stop();
        self.publish_all();
    }

    async fn handle_remove_outcome(
        &mut self,
        outcome: RemoveOutcome,
        load_done_tx: &mpsc::Sender<LoadCompletion>,
        pre_done_tx: &mpsc::Sender<PreResolveCompletion>,
    ) {
        match outcome {
            RemoveOutcome::OutOfBounds => {}
            RemoveOutcome::UnchangedCurrent => {
                self.preload.cancel();
                self.publish_all();
                if self.state == PlaybackState::Playing {
                    self.schedule_pre_resolve(pre_done_tx);
                }
            }
            RemoveOutcome::CurrentRemovedEmpty => {
                self.accent = AccentSeed::brand_fallback();
                self.stop_transport(PlaybackState::Idle, None).await;
            }
            RemoveOutcome::CurrentRemovedLoadNext(next) => {
                self.accent = AccentSeed::brand_fallback();
                self.switch_track(next, load_done_tx).await;
            }
        }
    }

    pub(super) fn handle_load_completion(&mut self, done: LoadCompletion) {
        let Some(pending) = self
            .pending_load
            .take_if(|load| load.generation == done.generation)
        else {
            // A superseded result may already have reached the channel before cancellation.
            return;
        };

        let (source, matched_ref) = match done.result {
            Ok(target @ ResolvedTarget::LocalFile { .. }) => {
                self.active_remote = None;
                (target.into_playback_source(), None)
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
                    > pending.plugin_epoch
                {
                    self.loaded_track = None;
                    self.active_remote = None;
                    self.resume_position_ms = None;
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
                self.active_remote = Some(ActiveRemote {
                    plugin_id: plugin_id.clone(),
                    provider_id: provider_id.clone(),
                    grant: grant.clone(),
                });
                let matched_ref = matched_ref.map(|reference| (reference, grant.clone()));
                let source = ResolvedTarget::Remote {
                    plugin_id,
                    provider_id,
                    stream,
                    egress,
                    grant,
                    matched_ref: None,
                }
                .into_playback_source();
                (source, matched_ref)
            }
            Err(err) => {
                self.loaded_track = None;
                self.active_remote = None;
                let _ = self.backend.stop();
                self.set_error(err);
                return;
            }
        };

        if let Err(err) = self.backend.load(
            done.generation,
            source,
            self.wants_pause,
            done.start_position_ms,
        ) {
            self.loaded_track = None;
            self.active_remote = None;
            if matches!(err, CoreError::PlatformPlayerUnavailable) {
                // The platform service may have detached while resolution was in flight.
                self.wants_pause = true;
                self.state = PlaybackState::Paused;
                self.publish_player();
            } else {
                self.set_error(err);
            }
            return;
        }

        self.resume_position_ms = None;
        self.loaded_track = Some(LoadedTrack {
            load_id: done.generation,
            confirmed: false,
            start_position_ms: done.start_position_ms,
            matched_ref,
            media_id: done.media_id,
            duration_ms: done.duration_ms,
            started_at_ms: now_epoch_ms(),
            history_recorded: false,
            seek_checkpoint: None,
        });
    }

    async fn handle_backend_event(
        &mut self,
        event: BackendEvent,
        load_done_tx: &mpsc::Sender<LoadCompletion>,
        pre_done_tx: &mpsc::Sender<PreResolveCompletion>,
    ) {
        let Some(track_load_id) = self.loaded_track.as_ref().map(|track| track.load_id) else {
            return;
        };
        if self.pending_load.is_some() || event.load_id() != track_load_id {
            return;
        }
        // If the active remote activation grant was retired, never treat a backend EOF/error
        // as normal completion or a retryable playback error.
        if self
            .active_remote
            .as_ref()
            .is_some_and(|remote| remote.grant.is_revoked())
        {
            self.preload.cancel();
            let _ = self.backend.stop();
            self.fail_loaded_with_error(CoreError::Revoked).await;
            return;
        }
        let previous_toggle = self.toggle_will_pause();
        let Some(track) = self.loaded_track.as_mut() else {
            return;
        };
        let playhead = track.checkpoint_sample(self.backend.as_ref());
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
            BackendEvent::SeekRejected { seek_id, .. } => {
                if track
                    .seek_checkpoint
                    .is_some_and(|pending| pending.seek_id == seek_id)
                {
                    // This is not a source failure. Undo the provisional target, keep the
                    // transport and any newer request, and wake paused clients to resample.
                    track.seek_checkpoint = None;
                    self.flush_current_progress(false, false).await;
                    if matches!(self.state, PlaybackState::Paused | PlaybackState::Buffering) {
                        self.snapshots.notify_paused_playhead();
                    }
                }
            }
            BackendEvent::Loaded(_) => {
                if previous_toggle != self.toggle_will_pause() {
                    self.publish_player();
                }
            }
            BackendEvent::StateChanged(_, new_state) => {
                if !track.confirmed && new_state != PlaybackState::Loading {
                    return;
                }
                let entered_playing =
                    new_state == PlaybackState::Playing && self.state != PlaybackState::Playing;
                self.state = new_state;
                if entered_playing {
                    self.last_error = None;
                    self.resume_position_ms = None;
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
                self.resume_position_ms = None;
                self.preload.cancel();
                if self.queue.repeat_mode() == RepeatMode::One
                    && let Some(cur) = self.queue.current_index()
                {
                    self.start_load_index(cur, false, 0, load_done_tx);
                } else if let Some(next_idx) = self.queue.next_index() {
                    self.start_load_index(next_idx, false, 0, load_done_tx);
                } else {
                    self.active_remote = None;
                    self.state = PlaybackState::Idle;
                    self.publish_player();
                }
            }
            BackendEvent::Error(_, err) => {
                let resume_pos = track.error_resume_position_ms(playhead);
                // Single automatic refresh retry if a cached stream URL expired or failed
                // transiently (e.g. HTTP 403/410), preserving the reached playback position.
                // Never retry non-retryable security/policy errors (`Revoked`, `PolicyDenied`).
                if self.state != PlaybackState::Idle
                    && !self.retried_current_stream
                    && is_retryable_playback_error(&err)
                    && let (Some(cur), Some(remote)) =
                        (self.queue.current_index(), self.active_remote.clone())
                {
                    self.stream_cache
                        .invalidate_item(&remote.plugin_id, &remote.provider_id);
                    self.retried_current_stream = true;
                    self.start_load_index(cur, true, resume_pos, load_done_tx);
                    return;
                }
                self.flush_current_progress(false, false).await;
                self.resume_position_ms = (resume_pos > 0).then_some(resume_pos);
                self.loaded_track = None;
                self.active_remote = None;
                self.set_error(err);
            }
        }
    }

    /// Starts resolving and loading `index` asynchronously without blocking the actor loop.
    fn start_load_index(
        &mut self,
        index: usize,
        is_retry: bool,
        start_position_ms: u64,
        load_done_tx: &mpsc::Sender<LoadCompletion>,
    ) {
        let Some(item) = self.queue.get(index).cloned() else {
            return;
        };
        if self.queue.current_index() != Some(index) {
            self.accent = AccentSeed::brand_fallback();
        }
        self.cancel_active_load();
        self.preload.cancel();
        self.load_gen = self.load_gen.wrapping_add(1).max(1);
        let generation = self.load_gen;
        self.resume_position_ms = Some(start_position_ms);
        self.loaded_track = None;
        self.active_remote = None;
        self.last_persisted_position = None;
        self.queue.set_current_index(Some(index));
        self.state = PlaybackState::Loading;
        self.last_error = None;
        self.retried_current_stream = is_retry;

        let task_cancel = CallCancel::new();
        let cancel = task_cancel.clone();
        let ctx = self.resolve_context();
        let done_tx = load_done_tx.clone();
        let task = tokio::spawn(async move {
            let media_id = item.id.clone();
            let duration_ms = item.duration_ms;
            let result = resolve_item(&ctx, &item, cancel).await;
            let _ = done_tx
                .send(LoadCompletion {
                    generation,
                    media_id,
                    duration_ms,
                    start_position_ms,
                    result,
                })
                .await;
        });
        self.pending_load = Some(PendingLoad {
            generation,
            plugin_epoch: self.plugin_epoch,
            cancel: task_cancel,
            task,
        });
        self.publish_all();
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
        if let Some(load) = self.pending_load.take() {
            load.cancel.cancel();
            load.task.abort();
        }
    }

    fn publish_order_change(&mut self, pre_done_tx: &mpsc::Sender<PreResolveCompletion>) {
        self.preload.cancel();
        self.publish_all();
        if self.state == PlaybackState::Playing {
            self.schedule_pre_resolve(pre_done_tx);
        }
    }

    fn schedule_pre_resolve(&mut self, pre_done_tx: &mpsc::Sender<PreResolveCompletion>) {
        self.preload.cancel();
        let Some(next_idx) = self.queue.next_index() else {
            return;
        };
        if Some(next_idx) == self.queue.current_index() {
            return;
        }
        let Some(next_item) = self.queue.get(next_idx).cloned() else {
            return;
        };

        self.preload.schedule(
            next_item,
            self.config.pre_resolve_debounce,
            self.resolve_context(),
            pre_done_tx.clone(),
        );
    }

    fn flush_periodic_progress(&mut self) {
        let Some(loaded) = self.loaded_track.as_ref() else {
            return;
        };
        let ph = loaded.checkpoint_sample(self.backend.as_ref());
        if ph.load_id != loaded.load_id
            || !(loaded.confirmed || ph.confirmed)
            || ph.position_ms == 0
        {
            return;
        }
        if self.last_persisted_position == Some((loaded.load_id, ph.position_ms)) {
            return;
        }
        let update = PersistOp::Playback {
            progress: PlaybackProgress {
                media_id: loaded.media_id.clone(),
                position_ms: ph.position_ms,
                duration_ms: positive_duration_ms(ph.duration_ms, loaded.duration_ms),
                completed: ph.ended,
                updated_at_ms: now_epoch_ms(),
            },
            history_started_at_ms: None,
        };
        if self.persist_tx.try_send(update).is_ok() {
            self.last_persisted_position = Some((loaded.load_id, ph.position_ms));
        }
    }

    async fn flush_current_progress(&mut self, completed: bool, record_history: bool) {
        let Some(loaded) = self.loaded_track.as_mut() else {
            return;
        };
        let ph = loaded.checkpoint_sample(self.backend.as_ref());
        if ph.load_id != loaded.load_id || !(loaded.confirmed || ph.confirmed) {
            return;
        }
        let completed = completed || ph.ended;
        let history_started_at_ms =
            (record_history && !loaded.history_recorded && (ph.position_ms > 0 || completed))
                .then_some(loaded.started_at_ms);
        let load_id = loaded.load_id;
        let position_ms = ph.position_ms;
        let update = PersistOp::Playback {
            progress: PlaybackProgress {
                media_id: loaded.media_id.clone(),
                position_ms,
                duration_ms: positive_duration_ms(ph.duration_ms, loaded.duration_ms),
                completed,
                updated_at_ms: now_epoch_ms(),
            },
            history_started_at_ms,
        };
        if record_history {
            // Only wait for a queue slot. SQLite runs on the persistence worker.
            if self.persist_tx.send(update).await.is_ok() {
                if history_started_at_ms.is_some() {
                    loaded.history_recorded = true;
                }
                self.last_persisted_position = Some((load_id, position_ms));
            }
        } else if self.persist_tx.try_send(update).is_ok() {
            self.last_persisted_position = Some((load_id, position_ms));
        }
    }

    async fn fail_loaded_with_error(&mut self, err: CoreError) {
        self.flush_current_progress(false, false).await;
        if let Some(track) = &self.loaded_track {
            let sample = track.checkpoint_sample(self.backend.as_ref());
            let pos = track.error_resume_position_ms(sample);
            self.resume_position_ms = (pos > 0).then_some(pos);
        }
        self.loaded_track = None;
        self.active_remote = None;
        self.set_error(err);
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
        let current_item = self.queue.current_item().cloned();
        self.snapshots.publish_player(PlayerSnapshot {
            current_item,
            load_id: self.active_load_id(),
            resume_position_ms: if self.loaded_track.is_none() {
                self.resume_position_ms
            } else {
                None
            },
            state: self.state,
            toggle_will_pause: self.toggle_will_pause(),
            seekable: self.can_seek(),
            repeat_mode: self.queue.repeat_mode(),
            shuffle: self.queue.shuffle(),
            volume: self.volume,
            accent: self.accent,
            last_error: self.last_error.clone(),
            version: 0,
        });
    }

    fn publish_queue(&self) {
        self.snapshots
            .publish_queue(self.queue.to_snapshot(self.preload.is_pre_resolved()));
    }
}

fn is_retryable_playback_error(err: &CoreError) -> bool {
    match err {
        CoreError::Revoked
        | CoreError::PlatformPlayerUnavailable
        | CoreError::NoActiveProvider
        | CoreError::NoMatch
        | CoreError::MatchNeedsReview
        | CoreError::InvalidInput(_)
        | CoreError::NotFound(_)
        | CoreError::BackupFormat(_)
        | CoreError::Storage(_)
        | CoreError::DownloadCancelled => false,
        CoreError::Egress(egress) => !matches!(
            egress,
            vehicoule_egress::EgressError::Revoked
                | vehicoule_egress::EgressError::PolicyDenied(_)
                | vehicoule_egress::EgressError::TooManyRedirects
                | vehicoule_egress::EgressError::Cancelled
                | vehicoule_egress::EgressError::ResponseTooLarge { .. }
                | vehicoule_egress::EgressError::IdentityMismatch
        ),
        CoreError::Playback(_) | CoreError::Io(_) | CoreError::Provider(_) => true,
    }
}

struct WrittenSession {
    checkpoint: SessionCheckpoint,
    queue_json: String,
}

fn write_session_checkpoint(
    store: &LibraryStore,
    checkpoint: SessionCheckpoint,
    written: &mut Option<WrittenSession>,
) -> Result<(), CoreError> {
    if let Some(previous) = written
        && Arc::ptr_eq(&previous.checkpoint.queue, &checkpoint.queue)
    {
        if previous.checkpoint.position_ms != checkpoint.position_ms {
            if !store.update_session_position(&previous.queue_json, checkpoint.position_ms)? {
                // Another host changed the row. Commit the position together with its own queue.
                store.save_playback_session(&previous.queue_json, checkpoint.position_ms)?;
            }
            previous.checkpoint.position_ms = checkpoint.position_ms;
        }
    } else {
        let queue_json = serde_json::to_string(&*checkpoint.queue).map_err(|error| {
            CoreError::Storage(format!("cannot serialize playback session: {error}"))
        })?;
        store.save_playback_session(&queue_json, checkpoint.position_ms)?;
        *written = Some(WrittenSession {
            checkpoint,
            queue_json,
        });
    }
    Ok(())
}

fn spawn_persistence_worker(
    store: LibraryStore,
    snapshots: SnapshotHub,
    mut rx: mpsc::Receiver<PersistOp>,
    mut sessions: watch::Receiver<Option<SessionCheckpoint>>,
) {
    tokio::spawn(async move {
        let mut first_error = None;
        let mut written_session = None;
        let mut batch = Vec::new();
        loop {
            tokio::select! {
                biased;
                count = rx.recv_many(&mut batch, 128) => if count == 0 { break; },
                Ok(()) = sessions.changed() => {}
            }
            // Read after receiving a batch so each fence includes the latest checkpoint published
            // before the fence was sent. The watch coalesces updates while the database is busy.
            let checkpoint = sessions.borrow_and_update().clone();
            let store_clone = store.clone();
            let writes = std::mem::take(&mut batch);
            let hub = snapshots.clone();
            (first_error, written_session) = tokio::task::spawn_blocking(move || {
                if let Some(checkpoint) = checkpoint
                    && let Err(error) =
                        write_session_checkpoint(&store_clone, checkpoint, &mut written_session)
                {
                    first_error.get_or_insert(error);
                }
                // Publish a burst of committed listens once, before acknowledging any fence.
                let mut history_changed = false;
                for op in writes {
                    let result = match op {
                        PersistOp::Playback {
                            progress,
                            history_started_at_ms,
                        } => {
                            let result =
                                store_clone.persist_playback(&progress, history_started_at_ms);
                            history_changed |= history_started_at_ms.is_some() && result.is_ok();
                            result
                        }
                        PersistOp::AttachPlaybackRef(pref, grant) if !grant.is_revoked() => {
                            store_clone.attach_provider_ref(&pref)
                        }
                        PersistOp::AttachPlaybackRef(..) => Ok(()),
                        PersistOp::Fence(ack) => {
                            if std::mem::take(&mut history_changed) {
                                hub.refresh_active_library(&store_clone);
                            }
                            let _ = ack.send(first_error.take().map_or(Ok(()), Err));
                            continue;
                        }
                    };
                    if let Err(error) = result {
                        first_error.get_or_insert(error);
                    }
                }
                if history_changed {
                    hub.refresh_active_library(&store_clone);
                }
                (first_error, written_session)
            })
            .await
            .unwrap_or_else(|error| {
                (
                    Some(CoreError::Storage(format!(
                        "playback writer failed: {error}"
                    ))),
                    None,
                )
            });
        }
    });
}

#[cfg(test)]
mod session_tests {
    use super::*;
    use crate::model::SessionQueueEntry;

    #[test]
    fn duration_prefers_a_positive_backend_report_then_positive_metadata() {
        assert_eq!(positive_duration_ms(Some(12), Some(20)), Some(12));
        assert_eq!(positive_duration_ms(Some(0), Some(20)), Some(20));
        assert_eq!(positive_duration_ms(None, Some(20)), Some(20));
        assert_eq!(positive_duration_ms(Some(0), Some(0)), None);
        assert_eq!(positive_duration_ms(None, None), None);
    }

    async fn fence(operations: &mpsc::Sender<PersistOp>) {
        let (ack, done) = oneshot::channel();
        operations.send(PersistOp::Fence(ack)).await.unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(3), done)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
    }

    #[tokio::test]
    async fn history_batch_publishes_once_before_fence() {
        let store = LibraryStore::open_in_memory().unwrap();
        let track = crate::playback::tests::make_track(&store, "History", None);
        let hub = SnapshotHub::new();
        let (_sessions, checkpoint_rx) = watch::channel(None);
        let (operations, operations_rx) = mpsc::channel(8);
        for started in 1..=3 {
            operations
                .try_send(PersistOp::Playback {
                    progress: PlaybackProgress {
                        media_id: track.id.clone(),
                        position_ms: 100,
                        duration_ms: None,
                        completed: false,
                        updated_at_ms: started + 100,
                    },
                    history_started_at_ms: Some(started),
                })
                .unwrap();
        }
        spawn_persistence_worker(store, hub.clone(), operations_rx, checkpoint_rx);
        fence(&operations).await;
        let snapshot = hub.library_snapshot();
        assert_eq!(snapshot.version, 1);
        assert_eq!(snapshot.recent_history.len(), 3);
    }

    #[tokio::test]
    async fn session_fence_publishes_the_latest_matching_queue_and_position() {
        let store = LibraryStore::open_in_memory().unwrap();
        let queue = Arc::new(SessionQueue {
            entries: vec![SessionQueueEntry {
                entry_id: 1,
                media_id: MediaId::new(),
            }],
            current_entry_id: Some(1),
            next_entry_id: 1,
            ..PlaybackQueue::new().session_queue()
        });
        let (sessions, checkpoint_rx) = watch::channel(None);
        let (operations, operations_rx) = mpsc::channel(8);
        let publish = |position_ms| {
            sessions.send_replace(Some(SessionCheckpoint {
                queue: queue.clone(),
                position_ms,
            }));
        };
        // Several positions arrive before the writer starts consuming the watch value.
        publish(1_000);
        publish(2_000);
        spawn_persistence_worker(
            store.clone(),
            SnapshotHub::new(),
            operations_rx,
            checkpoint_rx,
        );
        fence(&operations).await;
        let saved = store.load_playback_session().unwrap().unwrap();
        assert_eq!(saved.queue, *queue);
        assert_eq!(saved.position_ms, 2_000);

        publish(3_000);
        fence(&operations).await;
        let saved = store.load_playback_session().unwrap().unwrap();
        assert_eq!(saved.queue, *queue);
        assert_eq!(saved.position_ms, 3_000);

        let competing_queue = SessionQueue {
            repeat_mode: RepeatMode::All,
            ..(*queue).clone()
        };
        store
            .save_playback_session(&serde_json::to_string(&competing_queue).unwrap(), 9_000)
            .unwrap();
        publish(4_000);
        fence(&operations).await;
        let saved = store.load_playback_session().unwrap().unwrap();
        assert_eq!(saved.queue, *queue);
        assert_eq!(saved.position_ms, 4_000);
    }
}
