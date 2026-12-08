//! UniFFI callback bridge connecting `vehicoule_core::PlaybackCoordinator` to a platform
//! player (Android Media3 ExoPlayer + `VehicouleDataSource`).
//!
//! Callbacks are dispatched on a dedicated single-consumer OS thread (never on Tokio worker
//! threads) so FIFO command ordering is preserved and re-entrant `VehicouleHost` calls from
//! Kotlin/Swift cannot panic Tokio's `block_on`. Remote streams are registered under opaque
//! host-minted tokens so raw URLs never cross FFI into platform players (`docs/PLAN.md` §4.4).

use std::collections::HashMap;
use std::sync::{Arc, Mutex, mpsc};
use std::thread::JoinHandle;

use tokio::sync::{broadcast, watch};
use uuid::Uuid;
use vehicoule_core::{
    BackendEvent, CoreError, PlaybackBackend, PlaybackSource, PlaybackState, PlayheadSnapshot,
    SnapshotHub,
};
use vehicoule_egress::{EgressClient, GrantToken};

use crate::types::{FfiPlaybackSource, FfiSnapshotKind};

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

type ObserverEvent = (Arc<dyn SnapshotObserver>, FfiSnapshotKind, u64);

pub struct SnapshotObserverRelay {
    active: Arc<Mutex<Option<Arc<dyn SnapshotObserver>>>>,
    watcher: Mutex<Option<tokio::task::JoinHandle<()>>>,
    tx: mpsc::Sender<Option<ObserverEvent>>,
    dispatcher: Mutex<Option<JoinHandle<()>>>,
}

impl SnapshotObserverRelay {
    pub fn new() -> Self {
        let active: Arc<Mutex<Option<Arc<dyn SnapshotObserver>>>> = Arc::new(Mutex::new(None));
        let active_bg = Arc::clone(&active);
        let (tx, rx) = mpsc::channel::<Option<ObserverEvent>>();
        let dispatcher = std::thread::Builder::new()
            .name("vehicoule-ffi-snapshots".into())
            .spawn(move || {
                while let Ok(Some((observer, kind, version))) = rx.recv() {
                    let still_active = active_bg
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner())
                        .as_ref()
                        .is_some_and(|cur| Arc::ptr_eq(cur, &observer));
                    if still_active {
                        observer.on_snapshot_changed(kind, version);
                    }
                }
            })
            .expect("spawn ffi snapshot observer dispatcher thread");
        Self {
            active,
            watcher: Mutex::new(None),
            tx,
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
        {
            let mut cur = self
                .active
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            *cur = Some(Arc::clone(&obs));
        }

        let mut home_rx = snapshots.subscribe_home();
        let mut library_rx = snapshots.subscribe_library();
        let mut player_rx = snapshots.subscribe_player();
        let mut queue_rx = snapshots.subscribe_queue();
        let tx = self.tx.clone();

        let handle = tokio.spawn(async move {
            loop {
                let evt = tokio::select! {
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
                    res = queue_rx.changed() => {
                        if res.is_err() { break; }
                        (FfiSnapshotKind::Queue, queue_rx.borrow_and_update().version)
                    }
                };
                if tx.send(Some((Arc::clone(&obs), evt.0, evt.1))).is_err() {
                    break;
                }
            }
        });

        let mut slot = self
            .watcher
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(prev) = slot.replace(handle) {
            prev.abort();
        }
    }

    pub fn detach(&self) {
        {
            let mut cur = self
                .active
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            *cur = None;
        }
        if let Some(handle) = self
            .watcher
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take()
        {
            handle.abort();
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
        let _ = self.tx.send(None);
        if let Some(handle) = self
            .dispatcher
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take()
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
    fn on_seek(&self, position_ms: u64);
    fn on_set_volume(&self, volume: f32);
}

enum BridgeCmd {
    Load(u64, FfiPlaybackSource, bool, u64),
    Play,
    Pause,
    Stop,
    Seek(u64),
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
}

#[derive(Default)]
struct StreamTokenRegistry {
    entries: HashMap<String, RegisteredStreamEntry>,
    seq: u64,
}

impl StreamTokenRegistry {
    fn insert(&mut self, token: String, stream: RegisteredRemoteStream) {
        self.entries.retain(|_, e| !e.stream.grant.is_revoked());
        while self.entries.len() >= MAX_REGISTERED_STREAMS {
            let Some(oldest_key) = self
                .entries
                .iter()
                .min_by_key(|(_, e)| e.last_used_seq)
                .map(|(k, _)| k.clone())
            else {
                break;
            };
            self.entries.remove(&oldest_key);
        }
        self.seq = self.seq.wrapping_add(1);
        self.entries.insert(
            token,
            RegisteredStreamEntry {
                stream,
                last_used_seq: self.seq,
            },
        );
    }

    fn resolve(&mut self, token: &str) -> Option<RegisteredRemoteStream> {
        let is_revoked = self.entries.get(token)?.stream.grant.is_revoked();
        if is_revoked {
            self.entries.remove(token);
            return None;
        }
        self.seq = self.seq.wrapping_add(1);
        let seq = self.seq;
        let entry = self.entries.get_mut(token)?;
        entry.last_used_seq = seq;
        Some(entry.stream.clone())
    }

    fn invalidate_plugin(&mut self, plugin_id: &str) {
        self.entries.retain(|_, e| e.stream.plugin_id != plugin_id);
    }
}

/// [`PlaybackBackend`] adapter forwarding coordinator commands to an attached
/// [`PlatformPlayerBridge`] off Tokio worker threads and routing platform events back
/// to `PlaybackCoordinator`.
pub struct FfiPlaybackBackend {
    bridge: Mutex<Option<Arc<dyn PlatformPlayerBridge>>>,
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
            bridge: Mutex::new(None),
            cmd_tx,
            dispatcher: Mutex::new(Some(dispatcher)),
            streams: Mutex::new(StreamTokenRegistry::default()),
            event_tx,
            playhead_tx,
        }
    }

    pub fn attach_bridge(&self, bridge: Box<dyn PlatformPlayerBridge>) {
        let mut guard = self
            .bridge
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        *guard = Some(Arc::from(bridge));
    }

    pub fn detach_bridge(&self) {
        let mut guard = self
            .bridge
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        *guard = None;
    }

    pub fn resolve_stream_token(&self, token: &str) -> Option<RegisteredRemoteStream> {
        self.streams
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .resolve(token)
    }

    pub fn invalidate_plugin_streams(&self, plugin_id: &str) {
        self.streams
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .invalidate_plugin(plugin_id);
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
            if snap.load_id == 0 || current.load_id != snap.load_id || current.ended {
                return false;
            }
            *current = PlayheadSnapshot {
                confirmed: current.confirmed,
                ..snap
            };
            true
        });
    }

    pub fn current_playhead(&self) -> PlayheadSnapshot {
        *self.playhead_tx.borrow()
    }

    fn dispatch(&self, cmd: BridgeCmd) -> Result<(), CoreError> {
        let bridge = self
            .bridge
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(target) = bridge.as_ref() {
            self.cmd_tx
                .send(Some((Arc::clone(target), cmd)))
                .map_err(|_| CoreError::Playback("ffi bridge dispatcher stopped".into()))?;
        } else if matches!(cmd, BridgeCmd::Load(..)) {
            return Err(CoreError::Playback("no platform player attached".into()));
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
        let _ = self.cmd_tx.send(None);
        if let Some(handle) = self
            .dispatcher
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take()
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
            PlaybackSource::LocalFile { path, .. } => FfiPlaybackSource::LocalFile {
                path: path.to_string_lossy().to_string(),
            },
        };
        self.playhead_tx.send_replace(PlayheadSnapshot {
            load_id,
            position_ms: start_position_ms,
            ..PlayheadSnapshot::default()
        });
        self.dispatch(BridgeCmd::Load(
            load_id,
            ffi_source,
            start_paused,
            start_position_ms,
        ))
    }

    fn play(&self) -> Result<(), CoreError> {
        self.dispatch(BridgeCmd::Play)
    }

    fn pause(&self) -> Result<(), CoreError> {
        self.dispatch(BridgeCmd::Pause)
    }

    fn stop(&self) -> Result<(), CoreError> {
        self.playhead_tx.send_replace(PlayheadSnapshot::default());
        self.dispatch(BridgeCmd::Stop)
    }

    fn seek(&self, position_ms: u64) -> Result<(), CoreError> {
        self.dispatch(BridgeCmd::Seek(position_ms))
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
        match cmd {
            BridgeCmd::Load(id, src, start_paused, start_position_ms) => {
                bridge.on_load(id, src, start_paused, start_position_ms)
            }
            BridgeCmd::Play => bridge.on_play(),
            BridgeCmd::Pause => bridge.on_pause(),
            BridgeCmd::Stop => bridge.on_stop(),
            BridgeCmd::Seek(pos) => bridge.on_seek(pos),
            BridgeCmd::SetVolume(vol) => bridge.on_set_volume(vol),
        }
    }
}
