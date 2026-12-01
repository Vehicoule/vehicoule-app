//! UniFFI callback bridge connecting `vehicoule_core::PlaybackCoordinator` to a platform
//! player (Android Media3 ExoPlayer + `VehicouleDataSource`).

use std::sync::{Arc, Mutex};

use tokio::sync::{broadcast, watch};
use vehicoule_core::{
    BackendEvent, CoreError, PlaybackBackend, PlaybackSource, PlaybackState, PlayheadSnapshot,
};

use crate::types::FfiPlaybackSource;

/// Platform player callback interface implemented in Kotlin (Media3) or Swift (AVPlayer).
/// Zero business logic lives on the platform side; it executes commands emitted by
/// `PlaybackCoordinator` and reports transport state & playhead back via `VehicouleHost`.
#[uniffi::export(callback_interface)]
pub trait PlatformPlayerBridge: Send + Sync {
    fn on_load(&self, source: FfiPlaybackSource);
    fn on_play(&self);
    fn on_pause(&self);
    fn on_stop(&self);
    fn on_seek(&self, position_ms: u64);
    fn on_set_volume(&self, volume: f32);
}

/// [`PlaybackBackend`] adapter forwarding coordinator commands to an attached
/// [`PlatformPlayerBridge`] and routing platform events back to `PlaybackCoordinator`.
pub struct FfiPlaybackBackend {
    bridge: Mutex<Option<Arc<dyn PlatformPlayerBridge>>>,
    event_tx: broadcast::Sender<BackendEvent>,
    playhead_tx: watch::Sender<PlayheadSnapshot>,
}

impl FfiPlaybackBackend {
    pub fn new() -> Self {
        let (event_tx, _) = broadcast::channel(64);
        let (playhead_tx, _) = watch::channel(PlayheadSnapshot::default());
        Self {
            bridge: Mutex::new(None),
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

    pub fn emit_state(&self, state: PlaybackState) {
        let _ = self.event_tx.send(BackendEvent::StateChanged(state));
    }

    pub fn emit_ended(&self) {
        let _ = self.event_tx.send(BackendEvent::Ended);
    }

    pub fn emit_error(&self, err: CoreError) {
        let _ = self.event_tx.send(BackendEvent::Error(err));
    }

    pub fn update_playhead(&self, snap: PlayheadSnapshot) {
        self.playhead_tx.send_replace(snap);
    }

    pub fn current_playhead(&self) -> PlayheadSnapshot {
        *self.playhead_tx.borrow()
    }

    fn current_bridge(&self) -> Option<Arc<dyn PlatformPlayerBridge>> {
        self.bridge
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }
}

impl Default for FfiPlaybackBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl PlaybackBackend for FfiPlaybackBackend {
    fn load(&self, source: PlaybackSource) -> Result<(), CoreError> {
        if let Some(bridge) = self.current_bridge() {
            bridge.on_load(source.into());
        }
        Ok(())
    }

    fn play(&self) -> Result<(), CoreError> {
        if let Some(bridge) = self.current_bridge() {
            bridge.on_play();
        }
        Ok(())
    }

    fn pause(&self) -> Result<(), CoreError> {
        if let Some(bridge) = self.current_bridge() {
            bridge.on_pause();
        }
        Ok(())
    }

    fn stop(&self) -> Result<(), CoreError> {
        if let Some(bridge) = self.current_bridge() {
            bridge.on_stop();
        }
        Ok(())
    }

    fn seek(&self, position_ms: u64) -> Result<(), CoreError> {
        if let Some(bridge) = self.current_bridge() {
            bridge.on_seek(position_ms);
        }
        Ok(())
    }

    fn set_volume(&self, volume: f32) -> Result<(), CoreError> {
        if let Some(bridge) = self.current_bridge() {
            bridge.on_set_volume(volume);
        }
        Ok(())
    }

    fn subscribe_events(&self) -> broadcast::Receiver<BackendEvent> {
        self.event_tx.subscribe()
    }

    fn playhead_watch(&self) -> watch::Receiver<PlayheadSnapshot> {
        self.playhead_tx.subscribe()
    }
}
