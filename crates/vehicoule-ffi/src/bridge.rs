//! UniFFI callback bridge connecting `vehicoule_core::PlaybackCoordinator` to a platform
//! player (Android Media3 ExoPlayer + `VehicouleDataSource`).
//!
//! Callbacks are dispatched on a dedicated single-consumer OS thread (never on Tokio worker
//! threads) so FIFO command ordering is preserved and re-entrant `VehicouleHost` calls from
//! Kotlin/Swift cannot panic Tokio's `block_on`. Remote streams are registered under opaque
//! host-minted tokens so raw URLs never cross FFI into platform players (`docs/PLAN.md` §4.4).

use std::collections::HashMap;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::{Arc, Condvar, Mutex, mpsc};
use std::thread::JoinHandle;

use tokio::sync::{broadcast, watch};
use uuid::Uuid;
use vehicoule_core::{
    BackendEvent, CoreError, PlaybackBackend, PlaybackSource, PlaybackState, PlayheadSnapshot,
    SnapshotHub,
};
use vehicoule_egress::{CallCancel, EgressClient, GrantToken};

use crate::types::{FfiError, FfiPlaybackSource, FfiSnapshotKind};

const MAX_REGISTERED_STREAMS: usize = 32;

/// Reactive observer callback implemented by native mobile/desktop shells (CMP / Kotlin / Swift)
/// so views can react to scoped snapshot updates without polling.
///
/// Dispatched on a dedicated off-Tokio OS thread (separate from [`PlatformPlayerBridge`]) so
/// UI observer callbacks never stall audio transport commands and can safely re-enter host getters.
#[uniffi::export(callback_interface)]
pub trait SnapshotObserver: Send + Sync {
    fn on_snapshot_changed(&self, kind: FfiSnapshotKind, version: u64);
}

const SNAPSHOT_KINDS: [FfiSnapshotKind; 5] = [
    FfiSnapshotKind::Home,
    FfiSnapshotKind::Library,
    FfiSnapshotKind::Player,
    FfiSnapshotKind::Queue,
    FfiSnapshotKind::PausedPlayhead,
];

fn snapshot_kind_index(kind: FfiSnapshotKind) -> usize {
    match kind {
        FfiSnapshotKind::Home => 0,
        FfiSnapshotKind::Library => 1,
        FfiSnapshotKind::Player => 2,
        FfiSnapshotKind::Queue => 3,
        FfiSnapshotKind::PausedPlayhead => 4,
    }
}

#[derive(Default)]
struct ObserverMailbox {
    generation: u64,
    active: Option<Arc<dyn SnapshotObserver>>,
    pending: [Option<u64>; SNAPSHOT_KINDS.len()],
    shutdown: bool,
}

pub struct SnapshotObserverRelay {
    mailbox: Arc<(Mutex<ObserverMailbox>, Condvar)>,
    watcher: Mutex<Option<tokio::task::JoinHandle<()>>>,
    dispatcher: Mutex<Option<JoinHandle<()>>>,
}

impl SnapshotObserverRelay {
    pub fn new() -> Self {
        let mailbox = Arc::new((Mutex::new(ObserverMailbox::default()), Condvar::new()));
        let mailbox_bg = Arc::clone(&mailbox);
        let dispatcher = std::thread::Builder::new()
            .name("vehicoule-ffi-snapshots".into())
            .spawn(move || run_observer_dispatcher(mailbox_bg))
            .expect("spawn ffi snapshot observer dispatcher thread");
        Self {
            mailbox,
            watcher: Mutex::new(None),
            dispatcher: Mutex::new(Some(dispatcher)),
        }
    }

    pub fn attach(
        &self,
        snapshots: &SnapshotHub,
        tokio: &tokio::runtime::Handle,
        observer: Box<dyn SnapshotObserver>,
    ) {
        let obs: Arc<dyn SnapshotObserver> = Arc::from(observer);
        let (_previous_observer, _previous_watcher) = {
            // Serialize attach/detach under `watcher` so concurrent callers cannot race and leave
            // a stale Tokio watcher paired with a newer observer.
            let mut slot = self
                .watcher
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let (generation, previous_observer) = {
                let (lock, _) = &*self.mailbox;
                let mut st = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
                st.generation = st.generation.wrapping_add(1);
                let prev = st.active.replace(obs);
                st.pending = [None; SNAPSHOT_KINDS.len()];
                (st.generation, prev)
            };

            let mut home_rx = snapshots.subscribe_home();
            let mut library_rx = snapshots.subscribe_library();
            let mut player_rx = snapshots.subscribe_player();
            let mut queue_rx = snapshots.subscribe_queue();
            let mut paused_rx = snapshots.subscribe_paused_playhead();
            let mailbox = Arc::clone(&self.mailbox);

            let handle = tokio.spawn(async move {
                loop {
                    let (kind, version) = tokio::select! {
                        res = home_rx.changed() => {
                            if res.is_err() { break; }
                            (FfiSnapshotKind::Home, home_rx.borrow_and_update().version)
                        }
                        res = library_rx.changed() => {
                            if res.is_err() { break; }
                            (FfiSnapshotKind::Library, library_rx.borrow_and_update().version)
                        }
                        res = player_rx.changed() => {
                            if res.is_err() { break; }
                            (FfiSnapshotKind::Player, player_rx.borrow_and_update().version)
                        }
                        res = paused_rx.changed() => {
                            if res.is_err() { break; }
                            (FfiSnapshotKind::PausedPlayhead, *paused_rx.borrow_and_update())
                        }
                        res = queue_rx.changed() => {
                            if res.is_err() { break; }
                            (FfiSnapshotKind::Queue, queue_rx.borrow_and_update().version)
                        }
                    };
                    let (lock, cv) = &*mailbox;
                    let mut st = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
                    if st.shutdown || st.generation != generation || st.active.is_none() {
                        break;
                    }
                    st.pending[snapshot_kind_index(kind)] = Some(version);
                    cv.notify_one();
                }
            });

            let previous_watcher = slot.replace(handle);
            if let Some(prev) = previous_watcher.as_ref() {
                prev.abort();
            }
            (previous_observer, previous_watcher)
        };
    }

    pub fn detach(&self) {
        let _previous_observer = {
            let mut slot = self
                .watcher
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if let Some(handle) = slot.take() {
                handle.abort();
            }
            let (lock, _) = &*self.mailbox;
            let mut st = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
            st.generation = st.generation.wrapping_add(1);
            st.pending = [None; SNAPSHOT_KINDS.len()];
            st.active.take()
        };
    }
}

fn run_observer_dispatcher(mailbox: Arc<(Mutex<ObserverMailbox>, Condvar)>) {
    let (lock, cv) = &*mailbox;
    loop {
        let next = {
            let mut st = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
            loop {
                if st.shutdown {
                    return;
                }
                if st.pending.iter().any(Option::is_some)
                    && let Some(observer) = st.active.as_ref().map(Arc::clone)
                {
                    let mut batch: Vec<(FfiSnapshotKind, u64)> = Vec::new();
                    for (idx, kind) in SNAPSHOT_KINDS.into_iter().enumerate() {
                        if let Some(version) = st.pending[idx].take() {
                            batch.push((kind, version));
                        }
                    }
                    break (st.generation, observer, batch);
                }
                st = cv.wait(st).unwrap_or_else(|poisoned| poisoned.into_inner());
            }
        };

        let (generation, observer, batch) = next;
        for (kind, version) in batch {
            let still_active = {
                let st = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
                !st.shutdown
                    && st.generation == generation
                    && st
                        .active
                        .as_ref()
                        .is_some_and(|cur| Arc::ptr_eq(cur, &observer))
            };
            if !still_active {
                break;
            }
            let _ = catch_unwind(AssertUnwindSafe(|| {
                observer.on_snapshot_changed(kind, version);
            }));
        }
    }
}

impl Default for SnapshotObserverRelay {
    fn default() -> Self {
        Self::new()
    }
}

impl Drop for SnapshotObserverRelay {
    fn drop(&mut self) {
        self.detach();
        {
            let (lock, cv) = &*self.mailbox;
            let mut st = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
            st.shutdown = true;
            cv.notify_all();
        }
        if let Some(handle) = self
            .dispatcher
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take()
            && handle.thread().id() != std::thread::current().id()
        {
            let _ = handle.join();
        }
    }
}

/// Platform player callback interface implemented in Kotlin (Media3) or Swift (AVPlayer).
/// Zero business logic lives on the platform side; it executes commands emitted by
/// `PlaybackCoordinator` and reports transport state & playhead back via `VehicouleHost`.
#[uniffi::export(callback_interface)]
pub trait PlatformPlayerBridge: Send + Sync {
    fn on_load(
        &self,
        load_id: u64,
        source: FfiPlaybackSource,
        start_paused: bool,
        start_position_ms: u64,
    );
    fn on_play(&self);
    fn on_pause(&self);
    fn on_stop(&self);
    fn on_seek(&self, load_id: u64, seek_id: u64, position_ms: u64);
    fn on_set_volume(&self, volume: f32);
}

enum BridgeCmd {
    Load(u64, FfiPlaybackSource, bool, u64),
    Play,
    Pause,
    Stop,
    Seek(u64, u64, u64),
    SetVolume(f32),
}

type BridgeCall = (Arc<dyn PlatformPlayerBridge>, BridgeCmd);

#[derive(Clone)]
pub struct RegisteredRemoteStream {
    pub plugin_id: String,
    pub url: String,
    pub egress: EgressClient,
    pub grant: GrantToken,
}

struct RegisteredStreamEntry {
    stream: RegisteredRemoteStream,
    last_used_seq: u64,
    active_cancels: Vec<CallCancel>,
}

impl RegisteredStreamEntry {
    fn cancel_active(&mut self) {
        for cancel in self.active_cancels.drain(..) {
            cancel.cancel();
        }
    }
}

#[derive(Default)]
struct StreamTokenRegistry {
    entries: HashMap<String, RegisteredStreamEntry>,
    active_token: Option<String>,
    seq: u64,
}

impl StreamTokenRegistry {
    fn cancel_all_active(&mut self) {
        for entry in self.entries.values_mut() {
            entry.cancel_active();
        }
    }

    fn insert(&mut self, token: String, stream: RegisteredRemoteStream) {
        // Supersede any in-flight open/read from earlier playback loads immediately so
        // Media3's loader thread is never stalled behind an old track on skip.
        self.cancel_all_active();
        self.entries.retain(|_, e| !e.stream.grant.is_revoked());
        if let Some(active) = &self.active_token
            && !self.entries.contains_key(active)
        {
            self.active_token = None;
        }
        while self.entries.len() >= MAX_REGISTERED_STREAMS {
            let Some(oldest_key) = self
                .entries
                .iter()
                .filter(|(k, _)| self.active_token.as_deref() != Some(k.as_str()))
                .min_by_key(|(_, e)| e.last_used_seq)
                .map(|(k, _)| k.clone())
            else {
                break;
            };
            if let Some(mut evicted) = self.entries.remove(&oldest_key) {
                evicted.cancel_active();
            }
        }
        self.seq = self.seq.wrapping_add(1);
        self.active_token = Some(token.clone());
        self.entries.insert(
            token,
            RegisteredStreamEntry {
                stream,
                last_used_seq: self.seq,
                active_cancels: Vec::new(),
            },
        );
    }

    fn clear_active(&mut self) {
        self.cancel_all_active();
        self.active_token = None;
    }

    fn resolve_with_cancel(
        &mut self,
        token: &str,
    ) -> Result<(RegisteredRemoteStream, CallCancel), FfiError> {
        let Some(entry) = self.entries.get_mut(token) else {
            return Err(FfiError::NotFound {
                detail: format!("unknown stream token: {token}"),
            });
        };
        if entry.stream.grant.is_revoked() {
            entry.cancel_active();
            if self.active_token.as_deref() == Some(token) {
                self.active_token = None;
            }
            return Err(FfiError::Revoked);
        }
        self.seq = self.seq.wrapping_add(1);
        let seq = self.seq;
        entry.last_used_seq = seq;
        entry.active_cancels.retain(|c| !c.is_cancelled());
        let cancel = CallCancel::new();
        entry.active_cancels.push(cancel.clone());
        Ok((entry.stream.clone(), cancel))
    }

    fn invalidate_plugin(&mut self, plugin_id: &str) {
        self.entries.retain(|_, e| {
            if e.stream.plugin_id == plugin_id {
                e.cancel_active();
                false
            } else {
                true
            }
        });
        if let Some(active) = &self.active_token
            && !self.entries.contains_key(active)
        {
            self.active_token = None;
        }
    }

    fn invalidate_revoked_plugin(&mut self, plugin_id: &str) {
        self.entries.retain(|_, e| {
            if e.stream.plugin_id == plugin_id && e.stream.grant.is_revoked() {
                e.cancel_active();
                false
            } else {
                true
            }
        });
        if let Some(active) = &self.active_token
            && !self.entries.contains_key(active)
        {
            self.active_token = None;
        }
    }
}

#[derive(Default)]
struct PlatformOutput {
    target: Option<Arc<dyn PlatformPlayerBridge>>,
    // The host can outlive several platform players, including while muted.
    last_volume: Option<f32>,
}

/// [`PlaybackBackend`] adapter forwarding coordinator commands to an attached
/// [`PlatformPlayerBridge`] off Tokio worker threads and routing platform events back
/// to `PlaybackCoordinator`.
pub struct FfiPlaybackBackend {
    output: Mutex<PlatformOutput>,
    cmd_tx: mpsc::Sender<Option<BridgeCall>>,
    dispatcher: Mutex<Option<JoinHandle<()>>>,
    streams: Mutex<StreamTokenRegistry>,
    event_tx: broadcast::Sender<BackendEvent>,
    playhead_tx: watch::Sender<PlayheadSnapshot>,
}

impl FfiPlaybackBackend {
    pub fn new() -> Self {
        let (cmd_tx, cmd_rx) = mpsc::channel();
        let dispatcher = std::thread::Builder::new()
            .name("vehicoule-ffi-bridge".into())
            .spawn(move || run_bridge_dispatcher(cmd_rx))
            .expect("spawn ffi bridge dispatcher thread");

        let (event_tx, _) = broadcast::channel(64);
        let (playhead_tx, _) = watch::channel(PlayheadSnapshot::default());
        Self {
            output: Mutex::default(),
            cmd_tx,
            dispatcher: Mutex::new(Some(dispatcher)),
            streams: Mutex::new(StreamTokenRegistry::default()),
            event_tx,
            playhead_tx,
        }
    }

    pub fn attach_bridge(&self, bridge: Box<dyn PlatformPlayerBridge>) {
        let target: Arc<dyn PlatformPlayerBridge> = Arc::from(bridge);
        let mut output = self.output.lock().unwrap_or_else(|e| e.into_inner());
        // Queue the restore under the same lock as load and volume changes. Only the
        // dispatcher invokes the platform, and the previous target drops outside the lock.
        if let Some(volume) = output.last_volume {
            let _ = self
                .cmd_tx
                .send(Some((target.clone(), BridgeCmd::SetVolume(volume))));
        }
        let previous = output.target.replace(target);
        drop(output);
        drop(previous);
    }

    pub fn detach_bridge(&self) {
        let mut output = self.output.lock().unwrap_or_else(|e| e.into_inner());
        let previous = output.target.take();
        self.streams
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clear_active();
        drop(output);
        drop(previous);
    }

    pub fn resolve_stream_token(
        &self,
        token: &str,
    ) -> Result<(RegisteredRemoteStream, CallCancel), FfiError> {
        self.streams
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .resolve_with_cancel(token)
    }

    pub fn invalidate_plugin_streams(&self, plugin_id: &str) {
        self.streams
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .invalidate_plugin(plugin_id);
    }

    pub fn invalidate_revoked_plugin_streams(&self, plugin_id: &str) {
        self.streams
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .invalidate_revoked_plugin(plugin_id);
    }

    pub fn emit_loaded(&self, load_id: u64) {
        self.playhead_tx.send_if_modified(|playhead| {
            if playhead.load_id != load_id || load_id == 0 {
                return false;
            }
            playhead.confirmed = true;
            true
        });
        let _ = self.event_tx.send(BackendEvent::Loaded(load_id));
    }

    pub fn emit_state(&self, load_id: u64, state: PlaybackState) {
        let _ = self
            .event_tx
            .send(BackendEvent::StateChanged(load_id, state));
    }

    pub fn emit_ended(&self, load_id: u64) {
        self.playhead_tx.send_if_modified(|playhead| {
            if playhead.load_id != load_id || load_id == 0 {
                return false;
            }
            playhead.ended = true;
            playhead.is_playing = false;
            true
        });
        let _ = self.event_tx.send(BackendEvent::Ended(load_id));
    }

    pub fn emit_error(&self, load_id: u64, err: CoreError) {
        let _ = self.event_tx.send(BackendEvent::Error(load_id, err));
    }

    pub fn update_playhead(&self, snap: PlayheadSnapshot) {
        self.playhead_tx.send_if_modified(|current| {
            if snap.load_id == 0
                || current.load_id != snap.load_id
                || current.ended
                || snap.seek_id < current.seek_id
            {
                return false;
            }
            *current = PlayheadSnapshot {
                confirmed: current.confirmed,
                duration_ms: snap.duration_ms.filter(|&d| d > 0),
                ..snap
            };
            true
        });
    }

    #[cfg(test)]
    pub fn current_playhead(&self) -> PlayheadSnapshot {
        *self.playhead_tx.borrow()
    }

    fn dispatch(&self, cmd: BridgeCmd) -> Result<(), CoreError> {
        let mut output = self.output.lock().unwrap_or_else(|e| e.into_inner());
        if let BridgeCmd::SetVolume(volume) = cmd {
            output.last_volume = Some(volume);
        }
        if let Some(target) = &output.target {
            self.cmd_tx
                .send(Some((Arc::clone(target), cmd)))
                .map_err(|_| CoreError::Playback("ffi bridge dispatcher stopped".into()))?;
        }
        Ok(())
    }
}

impl Default for FfiPlaybackBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl Drop for FfiPlaybackBackend {
    fn drop(&mut self) {
        self.streams
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clear_active();
        let _ = self.cmd_tx.send(None);
        if let Some(handle) = self
            .dispatcher
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take()
            && handle.thread().id() != std::thread::current().id()
        {
            let _ = handle.join();
        }
    }
}

impl PlaybackBackend for FfiPlaybackBackend {
    fn load(
        &self,
        load_id: u64,
        source: PlaybackSource,
        start_paused: bool,
        start_position_ms: u64,
    ) -> Result<(), CoreError> {
        // Verify a platform player bridge is attached BEFORE mutating stream registry or playhead.
        let output = self.output.lock().unwrap_or_else(|e| e.into_inner());
        let target = output
            .target
            .as_ref()
            .cloned()
            .ok_or(CoreError::PlatformPlayerUnavailable)?;
        let ffi_source = match source {
            PlaybackSource::RemoteStream {
                plugin_id,
                url,
                egress,
                grant,
                mime,
                content_length,
            } => {
                let token = Uuid::new_v4().to_string();
                self.streams
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .insert(
                        token.clone(),
                        RegisteredRemoteStream {
                            plugin_id: plugin_id.clone(),
                            url,
                            egress,
                            grant,
                        },
                    );
                FfiPlaybackSource::RemoteStream {
                    stream_token: token,
                    plugin_id,
                    mime,
                    content_length,
                }
            }
            PlaybackSource::LocalFile { path, .. } => {
                self.streams
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .clear_active();
                FfiPlaybackSource::LocalFile {
                    path: path.to_string_lossy().to_string(),
                }
            }
        };
        self.playhead_tx.send_replace(PlayheadSnapshot {
            load_id,
            position_ms: start_position_ms,
            ..PlayheadSnapshot::default()
        });
        let result = self
            .cmd_tx
            .send(Some((
                target,
                BridgeCmd::Load(load_id, ffi_source, start_paused, start_position_ms),
            )))
            .map_err(|_| CoreError::Playback("ffi bridge dispatcher stopped".into()));
        drop(output);
        result
    }

    fn play(&self) -> Result<(), CoreError> {
        self.dispatch(BridgeCmd::Play)
    }

    fn pause(&self) -> Result<(), CoreError> {
        self.dispatch(BridgeCmd::Pause)
    }

    fn stop(&self) -> Result<(), CoreError> {
        self.streams
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clear_active();
        self.playhead_tx.send_replace(PlayheadSnapshot::default());
        self.dispatch(BridgeCmd::Stop)
    }

    fn seek(&self, load_id: u64, seek_id: u64, position_ms: u64) -> Result<(), CoreError> {
        self.dispatch(BridgeCmd::Seek(load_id, seek_id, position_ms))
    }

    fn set_volume(&self, volume: f32) -> Result<(), CoreError> {
        self.dispatch(BridgeCmd::SetVolume(volume))
    }

    fn subscribe_events(&self) -> broadcast::Receiver<BackendEvent> {
        self.event_tx.subscribe()
    }

    fn playhead_watch(&self) -> watch::Receiver<PlayheadSnapshot> {
        self.playhead_tx.subscribe()
    }
}

fn run_bridge_dispatcher(rx: mpsc::Receiver<Option<BridgeCall>>) {
    while let Ok(Some((bridge, cmd))) = rx.recv() {
        let _ = catch_unwind(AssertUnwindSafe(|| match cmd {
            BridgeCmd::Load(id, src, start_paused, start_position_ms) => {
                bridge.on_load(id, src, start_paused, start_position_ms)
            }
            BridgeCmd::Play => bridge.on_play(),
            BridgeCmd::Pause => bridge.on_pause(),
            BridgeCmd::Stop => bridge.on_stop(),
            BridgeCmd::Seek(load_id, seek_id, pos) => bridge.on_seek(load_id, seek_id, pos),
            BridgeCmd::SetVolume(vol) => bridge.on_set_volume(vol),
        }));
    }
}
