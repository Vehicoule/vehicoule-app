//! Hardened LGPL `libmpv 0.42` backend implementing [`vehicoule_core::PlaybackBackend`].
//!
//! Security invariants (`docs/PLAN.md` §4):
//! - `config=no`, `load-scripts=no`, `access-references=no`, `load-unsafe-playlists=no`,
//!   `sub-auto=no`, `audio-file-auto=no`, `cover-art-auto=no`,
//!   `stream-lavf-o=protocol_whitelist=vehicoule`, `demuxer-lavf-o=protocol_whitelist=vehicoule`.
//! - Every audio stream (remote or authorized local) is fed strictly via `vehicoule://` `mpv_stream_cb`.
//! - Event-driven `mpv_observe_property` updates decoupled `watch::Sender<PlayheadSnapshot>`.

use std::ffi::{CString, c_int, c_void};
use std::ptr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{SystemTime, UNIX_EPOCH};

use tokio::sync::{broadcast, watch};
use vehicoule_core::{
    AudioVerifier, BackendEvent, CoreError, FingerprintConfig, PlaybackBackend, PlaybackSource,
    PlaybackState, PlayheadSnapshot, build_acoustic_audio_verifier,
};

use crate::ffi::{
    MPV_END_FILE_REASON_EOF, MPV_END_FILE_REASON_ERROR, MPV_ERROR_OPTION_NOT_FOUND,
    MPV_ERROR_SUCCESS, MPV_EVENT_COMMAND_REPLY, MPV_EVENT_END_FILE, MPV_EVENT_FILE_LOADED,
    MPV_EVENT_NONE, MPV_EVENT_PLAYBACK_RESTART, MPV_EVENT_PROPERTY_CHANGE, MPV_EVENT_SEEK,
    MPV_EVENT_SHUTDOWN, MPV_EVENT_START_FILE, MPV_FORMAT_DOUBLE, MPV_FORMAT_FLAG, MPV_FORMAT_INT64,
    MPV_FORMAT_STRING, MpvApi, MpvEventEndFile, MpvEventProperty, MpvEventStartFile, MpvHandle,
};
use crate::stream_cb::{StreamOutcome, StreamRegistry, mpv_open_ro_cb};

const PROP_PAUSE: u64 = 1;
const PROP_PAUSED_FOR_CACHE: u64 = 2;
const PROP_TIME_POS: u64 = 3;
const PROP_DURATION: u64 = 4;
const PROP_CACHE_DURATION: u64 = 5;
const PROP_IDLE_ACTIVE: u64 = 6;

#[derive(Clone)]
struct PendingLoad {
    entry_id: i64,
    load_id: u64,
    start_position_ms: u64,
    outcome: Arc<StreamOutcome>,
    seeks: SeekQueue,
}

impl PendingLoad {
    fn reject_seek(
        &mut self,
        events: &broadcast::Sender<BackendEvent>,
        seek_id: u64,
        error: CoreError,
    ) {
        self.seeks.rejected = Some(seek_id);
        let _ = events.send(BackendEvent::SeekRejected {
            load_id: self.load_id,
            seek_id,
            error,
        });
    }

    fn submit_seek(
        &mut self,
        api: &MpvApi,
        handle: SendMpvHandle,
        events: &broadcast::Sender<BackendEvent>,
        id: u64,
        ms: u64,
    ) {
        if let Err(error) = self.seeks.request(api, handle, id, ms) {
            self.reject_seek(events, id, error);
        }
    }
}

// mpv tags command replies, but not SEEK or PLAYBACK_RESTART. Only one
// command may own those events. While busy, keep just the latest request.
#[derive(Clone, Default)]
struct SeekQueue {
    active: Option<(u64, SeekPhase)>,
    queued: Option<(u64, u64)>,
    rejected: Option<u64>,
}

#[derive(Clone, Copy, PartialEq)]
enum SeekPhase {
    AwaitingReply,
    AwaitingSeek,
    Seeking,
}

impl SeekQueue {
    fn request(
        &mut self,
        api: &MpvApi,
        handle: SendMpvHandle,
        id: u64,
        ms: u64,
    ) -> Result<(), CoreError> {
        if self.active.is_some() {
            self.queued = Some((id, ms));
        } else {
            let secs = format!("{:.3}", ms as f64 / 1_000.0);
            run_command_async(api, handle, id, &["seek", &secs, "absolute"])?;
            self.active = Some((id, SeekPhase::AwaitingReply));
        }
        Ok(())
    }

    fn reply(&mut self, id: u64, error: c_int) -> Result<(), CoreError> {
        if self.active == Some((id, SeekPhase::AwaitingReply)) {
            if error < MPV_ERROR_SUCCESS {
                self.active = None;
                return Err(CoreError::Playback(format!(
                    "mpv seek failed with code {error}"
                )));
            }
            self.active = Some((id, SeekPhase::AwaitingSeek));
        }
        Ok(())
    }

    fn started(&mut self) {
        if let Some((id, SeekPhase::AwaitingSeek)) = self.active {
            self.active = Some((id, SeekPhase::Seeking));
        }
    }

    fn finish(&mut self, still_seeking: bool) -> Option<u64> {
        let (id, SeekPhase::Seeking) = self.active? else {
            return None;
        };
        if still_seeking {
            return None;
        }
        self.active = None;
        Some(id)
    }
}

/// Runtime options for [`MpvPlaybackBackend`].
#[derive(Debug, Clone, Copy, Default)]
pub struct MpvConfig {
    /// Uses `ao=null` (headless audio sink, primarily for automated tests).
    pub audio_null: bool,
}

/// Wrapper marking `*mut MpvHandle` sendable across threads.
/// `libmpv` client API (`mpv_command`, `mpv_set_property`, `mpv_wait_event`, `mpv_wakeup`)
/// is thread-safe per `mpv/client.h`.
#[derive(Clone, Copy)]
pub(crate) struct SendMpvHandle(pub(crate) *mut MpvHandle);

// SAFETY: `libmpv` documents that `mpv_handle` functions are thread-safe (except
// `mpv_terminate_destroy`, which is called once in `MpvHandleGuard::drop` after joining
// the event thread).
unsafe impl Send for SendMpvHandle {}
// SAFETY: Same as `Send`.
unsafe impl Sync for SendMpvHandle {}

/// RAII owner of `mpv_handle` ensuring `mpv_terminate_destroy` always runs BEFORE
/// `registry` (stream_cb `user_data`) and `api` (`libloading::Library`) are dropped,
/// even if initialization fails midway.
pub(crate) struct MpvHandleGuard {
    pub(crate) api: Arc<MpvApi>,
    pub(crate) handle: SendMpvHandle,
    pub(crate) registry: Arc<StreamRegistry>,
}

impl Drop for MpvHandleGuard {
    fn drop(&mut self) {
        self.registry.cancel_all();
        // SAFETY: Event thread is already joined (or never spawned). `mpv_terminate_destroy`
        // closes all active `mpv_stream_cb` cookies before returning, so `self.registry` and
        // `self.api` remain valid for every callback until this call returns.
        unsafe { (self.api.terminate_destroy)(self.handle.0) };
    }
}

/// Creates, hardens (`docs/PLAN.md` §4), initializes, and binds a `vehicoule://` `mpv_handle`.
///
/// Shared by both [`MpvPlaybackBackend`] and [`crate::MpvAudioDecoder`] so mandatory §4
/// protocol-whitelist and script-disabling options have a single source of truth.
pub(crate) fn create_hardened_mpv_handle(
    api: Arc<MpvApi>,
    tokio_handle: tokio::runtime::Handle,
    configure_extra: impl FnOnce(&MpvApi, SendMpvHandle) -> Result<(), CoreError>,
) -> Result<MpvHandleGuard, CoreError> {
    // SAFETY: `mpv_create` allocates a new uninitialized `mpv_handle`.
    let raw = unsafe { (api.create)() };
    if raw.is_null() {
        return Err(CoreError::Playback("mpv_create returned null".into()));
    }
    let handle = SendMpvHandle(raw);
    let registry = StreamRegistry::new(tokio_handle);
    let guard = MpvHandleGuard {
        api: Arc::clone(&api),
        handle,
        registry: Arc::clone(&registry),
    };

    // Mandatory security & audio-only hardening BEFORE `mpv_initialize` (`docs/PLAN.md` §4).
    set_required_option(&api, handle, "config", "no")?;
    set_required_option(&api, handle, "load-scripts", "no")?;
    set_required_option(&api, handle, "osd-level", "0")?;
    set_required_option(&api, handle, "terminal", "no")?;
    set_required_option(&api, handle, "vo", "null")?;
    set_required_option(&api, handle, "vid", "no")?;
    set_required_option(&api, handle, "access-references", "no")?;
    set_required_option(&api, handle, "load-unsafe-playlists", "no")?;
    set_required_option(&api, handle, "sub-auto", "no")?;
    set_required_option(&api, handle, "audio-file-auto", "no")?;
    set_required_option(&api, handle, "cover-art-auto", "no")?;
    set_required_option(
        &api,
        handle,
        "stream-lavf-o",
        "protocol_whitelist=vehicoule",
    )?;
    set_required_option(
        &api,
        handle,
        "demuxer-lavf-o",
        "protocol_whitelist=vehicoule",
    )?;
    // Best-effort options (compiled out in LGPL builds with Lua/ytdl/OSC disabled).
    set_optional_option(&api, handle, "osc", "no")?;
    set_optional_option(&api, handle, "ytdl", "no")?;

    configure_extra(&api, handle)?;

    // SAFETY: `handle.0` is a valid uninitialized `mpv_handle`.
    let rc = unsafe { (api.initialize)(handle.0) };
    if rc < MPV_ERROR_SUCCESS {
        return Err(CoreError::Playback(format!(
            "mpv_initialize failed with code {rc}"
        )));
    }

    let proto = CString::new("vehicoule").expect("static cstr");
    let reg_ptr = Arc::as_ptr(&registry) as *mut c_void;
    // SAFETY: `guard` holds `registry` alive until after `mpv_terminate_destroy` completes.
    let rc = unsafe { (api.stream_cb_add_ro)(handle.0, proto.as_ptr(), reg_ptr, mpv_open_ro_cb) };
    if rc < MPV_ERROR_SUCCESS {
        return Err(CoreError::Playback(format!(
            "mpv_stream_cb_add_ro failed with code {rc}"
        )));
    }

    Ok(guard)
}

/// Desktop `libmpv 0.42` playback backend.
pub struct MpvPlaybackBackend {
    // Field drop order is significant: `event_thread` is joined in `Drop::drop` BEFORE
    // `guard` drops and calls `mpv_terminate_destroy`.
    shutdown: Arc<AtomicBool>,
    event_thread: Mutex<Option<JoinHandle<()>>>,
    events_tx: broadcast::Sender<BackendEvent>,
    playhead_tx: watch::Sender<PlayheadSnapshot>,
    playlist_load: Arc<Mutex<Option<PendingLoad>>>,
    guard: MpvHandleGuard,
}

impl MpvPlaybackBackend {
    /// Opens the hardened player and shares its libmpv API with the acoustic verifier.
    pub fn with_audio_verifier(
        runtime: tokio::runtime::Handle,
        config: MpvConfig,
    ) -> Result<(Self, AudioVerifier), CoreError> {
        let backend = Self::new(runtime.clone(), config)?;
        let decoder = Arc::new(crate::MpvAudioDecoder::from_api(backend.api(), runtime));
        let verifier = build_acoustic_audio_verifier(decoder, FingerprintConfig::default());
        Ok((backend, verifier))
    }

    /// Initializes a hardened LGPL `libmpv 0.42` instance bound to `tokio_handle`.
    pub fn new(tokio_handle: tokio::runtime::Handle, config: MpvConfig) -> Result<Self, CoreError> {
        let api = MpvApi::load()?;
        let guard = create_hardened_mpv_handle(Arc::clone(&api), tokio_handle, |api, handle| {
            if config.audio_null {
                set_required_option(api, handle, "ao", "null")?;
            }
            Ok(())
        })?;
        let handle = guard.handle;

        // Observe playback properties event-driven (zero polling).
        observe_prop(&api, handle, PROP_PAUSE, "pause", MPV_FORMAT_FLAG)?;
        observe_prop(
            &api,
            handle,
            PROP_PAUSED_FOR_CACHE,
            "paused-for-cache",
            MPV_FORMAT_FLAG,
        )?;
        observe_prop(
            &api,
            handle,
            PROP_IDLE_ACTIVE,
            "idle-active",
            MPV_FORMAT_FLAG,
        )?;
        observe_prop(&api, handle, PROP_TIME_POS, "time-pos", MPV_FORMAT_DOUBLE)?;
        observe_prop(&api, handle, PROP_DURATION, "duration", MPV_FORMAT_DOUBLE)?;
        observe_prop(
            &api,
            handle,
            PROP_CACHE_DURATION,
            "demuxer-cache-duration",
            MPV_FORMAT_DOUBLE,
        )?;

        let (events_tx, _) = broadcast::channel(64);
        let (playhead_tx, _) = watch::channel(PlayheadSnapshot::default());
        let shutdown = Arc::new(AtomicBool::new(false));
        let playlist_load = Arc::new(Mutex::new(None));

        let api_bg = api.clone();
        let events_bg = events_tx.clone();
        let playhead_bg = playhead_tx.clone();
        let shutdown_bg = shutdown.clone();
        let playlist_load_bg = playlist_load.clone();
        let event_thread = thread::Builder::new()
            .name("vehicoule-mpv-events".into())
            .spawn(move || {
                run_event_loop(
                    api_bg,
                    handle,
                    events_bg,
                    playhead_bg,
                    shutdown_bg,
                    playlist_load_bg,
                );
            })
            .map_err(|e| CoreError::Playback(format!("failed to spawn mpv event thread: {e}")))?;

        Ok(Self {
            shutdown,
            event_thread: Mutex::new(Some(event_thread)),
            events_tx,
            playhead_tx,
            playlist_load,
            guard,
        })
    }

    /// Returns the shared dynamically loaded LGPL `libmpv` API handle.
    pub fn api(&self) -> Arc<MpvApi> {
        Arc::clone(&self.guard.api)
    }

    /// Loads a URI strictly validated to use the custom `vehicoule://` protocol.
    #[cfg(test)]
    fn load_uri_raw(
        &self,
        uri: &str,
        load_id: u64,
        start_paused: bool,
        start_position_ms: u64,
        outcome: Arc<StreamOutcome>,
    ) -> Result<(), CoreError> {
        let mut current = self
            .playlist_load
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        self.load_uri_raw_locked(
            &mut current,
            uri,
            load_id,
            start_paused,
            start_position_ms,
            outcome,
        )
    }

    fn load_uri_raw_locked(
        &self,
        current: &mut Option<PendingLoad>,
        uri: &str,
        load_id: u64,
        start_paused: bool,
        start_position_ms: u64,
        outcome: Arc<StreamOutcome>,
    ) -> Result<(), CoreError> {
        if !uri.starts_with("vehicoule://") {
            return Err(CoreError::Playback(
                "disallowed protocol: only vehicoule:// URIs are permitted".into(),
            ));
        }
        self.load_playlist_entry_locked(
            current,
            uri,
            load_id,
            start_paused,
            start_position_ms,
            outcome,
        )
    }

    #[cfg(test)]
    fn load_playlist_entry(
        &self,
        uri: &str,
        load_id: u64,
        start_paused: bool,
        start_position_ms: u64,
        outcome: Arc<StreamOutcome>,
    ) -> Result<(), CoreError> {
        let mut current = self
            .playlist_load
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        self.load_playlist_entry_locked(
            &mut current,
            uri,
            load_id,
            start_paused,
            start_position_ms,
            outcome,
        )
    }

    fn load_playlist_entry_locked(
        &self,
        current: &mut Option<PendingLoad>,
        uri: &str,
        load_id: u64,
        start_paused: bool,
        start_position_ms: u64,
        outcome: Arc<StreamOutcome>,
    ) -> Result<(), CoreError> {
        set_flag_property(&self.guard.api, self.guard.handle, "pause", start_paused)?;
        let start_val = if start_position_ms > 0 {
            format!("+{:.3}", start_position_ms as f64 / 1_000.0)
        } else {
            "none".to_string()
        };
        set_string_property(&self.guard.api, self.guard.handle, "start", &start_val)?;
        run_command(
            &self.guard.api,
            self.guard.handle,
            &["loadfile", uri, "replace"],
        )?;
        let mut entry_id = 0i64;
        // SAFETY: the live mpv handle accepts an i64 output slot for MPV_FORMAT_INT64.
        let result = unsafe {
            (self.guard.api.get_property)(
                self.guard.handle.0,
                c"playlist/0/id".as_ptr(),
                MPV_FORMAT_INT64,
                (&mut entry_id as *mut i64).cast(),
            )
        };
        if result < MPV_ERROR_SUCCESS {
            return Err(CoreError::Playback(format!(
                "mpv playlist entry unavailable: {result}"
            )));
        }
        *current = Some(PendingLoad {
            entry_id,
            load_id,
            start_position_ms,
            outcome,
            seeks: SeekQueue::default(),
        });
        Ok(())
    }
}

impl PlaybackBackend for MpvPlaybackBackend {
    fn load(
        &self,
        load_id: u64,
        source: PlaybackSource,
        start_paused: bool,
        start_position_ms: u64,
    ) -> Result<(), CoreError> {
        // Serialize registry replacement with mpv's loadfile + playlist/0/id update so two
        // concurrent `load()` / `stop()` calls cannot invert registration and loadfile order.
        let mut current = self
            .playlist_load
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let (uri, outcome) = self.guard.registry.register_replacing_with_outcome(source);
        if let Err(err) = self.load_uri_raw_locked(
            &mut current,
            &uri,
            load_id,
            start_paused,
            start_position_ms,
            outcome,
        ) {
            self.guard.registry.remove_uri(&uri);
            return Err(err);
        }
        Ok(())
    }

    fn play(&self) -> Result<(), CoreError> {
        set_flag_property(&self.guard.api, self.guard.handle, "pause", false)
    }

    fn pause(&self) -> Result<(), CoreError> {
        set_flag_property(&self.guard.api, self.guard.handle, "pause", true)
    }

    fn stop(&self) -> Result<(), CoreError> {
        let mut current = self
            .playlist_load
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        self.guard.registry.cancel_in_flight();
        *current = None;
        run_command(&self.guard.api, self.guard.handle, &["stop"])
    }

    fn seek(&self, load_id: u64, seek_id: u64, position_ms: u64) -> Result<(), CoreError> {
        let mut current = self.playlist_load.lock().unwrap_or_else(|e| e.into_inner());
        let Some(load) = current.as_mut().filter(|load| load.load_id == load_id) else {
            return Ok(());
        };
        load.submit_seek(
            &self.guard.api,
            self.guard.handle,
            &self.events_tx,
            seek_id,
            position_ms,
        );
        Ok(())
    }

    fn seek_was_rejected(&self, load_id: u64, seek_id: u64) -> bool {
        self.playlist_load
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
            .is_some_and(|load| load.load_id == load_id && load.seeks.rejected == Some(seek_id))
    }

    fn set_volume(&self, volume: f32) -> Result<(), CoreError> {
        let pct = f64::from(volume.clamp(0.0, 1.0)) * 100.0;
        set_double_property(&self.guard.api, self.guard.handle, "volume", pct)
    }

    fn subscribe_events(&self) -> broadcast::Receiver<BackendEvent> {
        self.events_tx.subscribe()
    }

    fn playhead_watch(&self) -> watch::Receiver<PlayheadSnapshot> {
        self.playhead_tx.subscribe()
    }
}

impl Drop for MpvPlaybackBackend {
    fn drop(&mut self) {
        self.shutdown.store(true, Ordering::Release);
        self.guard.registry.cancel_all();
        let _ = run_command(&self.guard.api, self.guard.handle, &["quit"]);
        // SAFETY: `mpv_wakeup` is thread-safe and interrupts `mpv_wait_event`.
        unsafe { (self.guard.api.wakeup)(self.guard.handle.0) };

        if let Some(join) = self
            .event_thread
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take()
        {
            let _ = join.join();
        }
        // `self.guard` drops next, invoking `mpv_terminate_destroy` while `registry` & `api` are live.
    }
}

fn emit_transport_state(
    paused: bool,
    buffering: bool,
    playhead: &mut PlayheadSnapshot,
    playhead_tx: &watch::Sender<PlayheadSnapshot>,
    events_tx: &broadcast::Sender<BackendEvent>,
) {
    let state = if buffering {
        PlaybackState::Buffering
    } else if paused {
        PlaybackState::Paused
    } else {
        PlaybackState::Playing
    };
    playhead.is_playing = state == PlaybackState::Playing;
    playhead.updated_at_ms = now_epoch_ms();
    playhead_tx.send_replace(*playhead);
    let _ = events_tx.send(BackendEvent::StateChanged(playhead.load_id, state));
}

fn run_event_loop(
    api: Arc<MpvApi>,
    handle: SendMpvHandle,
    events_tx: broadcast::Sender<BackendEvent>,
    playhead_tx: watch::Sender<PlayheadSnapshot>,
    shutdown: Arc<AtomicBool>,
    playlist_load: Arc<Mutex<Option<PendingLoad>>>,
) {
    let mut playhead = PlayheadSnapshot::default();
    let mut paused = false;
    let mut buffering = false;
    let mut file_loaded = false;
    let mut active_entry: Option<(i64, u64, Arc<StreamOutcome>)> = None;

    while !shutdown.load(Ordering::Acquire) {
        // SAFETY: `handle.0` is live until `Drop` joins this thread.
        let evt_ptr = unsafe { (api.wait_event)(handle.0, 0.25) };
        if evt_ptr.is_null() {
            continue;
        }
        // SAFETY: `evt_ptr` is owned by libmpv until the next `mpv_wait_event` call.
        let evt = unsafe { &*evt_ptr };
        match evt.event_id {
            MPV_EVENT_NONE => continue,
            MPV_EVENT_SHUTDOWN => break,
            MPV_EVENT_START_FILE => {
                file_loaded = false;
                if evt.data.is_null() {
                    continue;
                }
                // SAFETY: for MPV_EVENT_START_FILE, mpv supplies a live MpvEventStartFile.
                let start = unsafe { &*evt.data.cast::<MpvEventStartFile>() };
                let registered = playlist_load
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .clone();
                let matched =
                    registered.filter(|pending| pending.entry_id == start.playlist_entry_id);
                let (load_id, start_position_ms) = if let Some(pending) = matched {
                    let load_id = pending.load_id;
                    let start_ms = pending.start_position_ms;
                    active_entry = Some((pending.entry_id, load_id, pending.outcome));
                    (load_id, start_ms)
                } else {
                    active_entry = None;
                    (0, 0)
                };
                playhead = PlayheadSnapshot {
                    load_id,
                    position_ms: start_position_ms,
                    buffered_ms: 0,
                    duration_ms: None,
                    is_playing: false,
                    updated_at_ms: now_epoch_ms(),
                    ..PlayheadSnapshot::default()
                };
                playhead_tx.send_replace(playhead);
                let _ = events_tx.send(BackendEvent::StateChanged(load_id, PlaybackState::Loading));
            }
            MPV_EVENT_FILE_LOADED => {
                if active_entry.is_none() {
                    continue;
                }
                file_loaded = true;
                paused = read_flag_property(&api, handle, c"pause").unwrap_or(paused);
                buffering =
                    read_flag_property(&api, handle, c"paused-for-cache").unwrap_or(buffering);
                if let Some(secs) = read_double_property(&api, handle, c"time-pos")
                    && secs.is_finite()
                    && secs >= 0.0
                {
                    playhead.position_ms = (secs * 1_000.0) as u64;
                }
                if let Some(secs) = read_double_property(&api, handle, c"duration")
                    && secs.is_finite()
                    && secs > 0.0
                {
                    playhead.duration_ms = Some((secs * 1_000.0) as u64);
                }
                playhead.confirmed = true;
                playhead_tx.send_replace(playhead);
                let _ = events_tx.send(BackendEvent::Loaded(playhead.load_id));
                emit_transport_state(paused, buffering, &mut playhead, &playhead_tx, &events_tx);
            }
            MPV_EVENT_COMMAND_REPLY | MPV_EVENT_SEEK | MPV_EVENT_PLAYBACK_RESTART
                if file_loaded =>
            {
                let mut current = playlist_load.lock().unwrap_or_else(|e| e.into_inner());
                let Some(load) = current
                    .as_mut()
                    .filter(|load| load.load_id == playhead.load_id)
                else {
                    continue;
                };
                if load.outcome.terminal_error().is_some() {
                    // END_FILE owns the terminal source error and its retry/resume policy.
                    continue;
                }
                match evt.event_id {
                    MPV_EVENT_COMMAND_REPLY => {
                        let Err(error) = load.seeks.reply(evt.reply_userdata, evt.error) else {
                            continue;
                        };
                        load.reject_seek(&events_tx, evt.reply_userdata, error);
                    }
                    MPV_EVENT_SEEK => {
                        load.seeks.started();
                        continue;
                    }
                    _ => {
                        if load.seeks.active.is_none() {
                            continue;
                        }
                        let Some(id) = load
                            .seeks
                            .finish(read_flag_property(&api, handle, c"seeking").unwrap_or(false))
                        else {
                            continue;
                        };
                        if let Some(secs) = read_double_property(&api, handle, c"time-pos")
                            && secs.is_finite()
                            && secs >= 0.0
                        {
                            playhead.position_ms = (secs * 1_000.0) as u64;
                            playhead.seek_id = id;
                            playhead.updated_at_ms = now_epoch_ms();
                            playhead_tx.send_replace(playhead);
                        } else {
                            load.reject_seek(
                                &events_tx,
                                id,
                                CoreError::Playback("missing position after seek".into()),
                            );
                        }
                    }
                }
                // A failed request releases its slot just like a completed one. The newest
                // queued seek belongs to a different request and must still be submitted.
                if let Some((next, ms)) = load.seeks.queued.take() {
                    load.submit_seek(&api, handle, &events_tx, next, ms);
                }
            }
            MPV_EVENT_END_FILE => {
                if !evt.data.is_null() {
                    // SAFETY: For `MPV_EVENT_END_FILE`, `evt.data` points to `MpvEventEndFile`.
                    let end = unsafe { &*(evt.data as *const MpvEventEndFile) };
                    let Some((entry, load_id, outcome)) = active_entry.clone() else {
                        continue;
                    };
                    if entry != end.playlist_entry_id {
                        continue;
                    }
                    active_entry = None;
                    file_loaded = false;
                    let terminal_err = matches!(
                        end.reason,
                        MPV_END_FILE_REASON_EOF | MPV_END_FILE_REASON_ERROR
                    )
                    .then(|| outcome.terminal_error())
                    .flatten();
                    playhead.is_playing = false;
                    playhead.ended =
                        end.reason == MPV_END_FILE_REASON_EOF && terminal_err.is_none();
                    playhead.updated_at_ms = now_epoch_ms();
                    playhead_tx.send_replace(playhead);
                    if let Some(err) = terminal_err {
                        let _ = events_tx.send(BackendEvent::Error(load_id, err));
                    } else {
                        match end.reason {
                            MPV_END_FILE_REASON_EOF => {
                                let _ = events_tx.send(BackendEvent::Ended(load_id));
                            }
                            MPV_END_FILE_REASON_ERROR => {
                                let _ = events_tx.send(BackendEvent::Error(
                                    load_id,
                                    CoreError::Playback(format!(
                                        "mpv end-file error code {}",
                                        end.error
                                    )),
                                ));
                            }
                            _ => {}
                        }
                    }
                }
            }
            MPV_EVENT_PROPERTY_CHANGE => {
                if evt.data.is_null() {
                    continue;
                }
                // SAFETY: For `MPV_EVENT_PROPERTY_CHANGE`, `evt.data` points to `MpvEventProperty`.
                let prop = unsafe { &*(evt.data as *const MpvEventProperty) };
                if prop.data.is_null() {
                    continue;
                }
                match evt.reply_userdata {
                    PROP_IDLE_ACTIVE if prop.format == MPV_FORMAT_FLAG => {
                        // SAFETY: `MPV_FORMAT_FLAG` stores a `c_int`.
                        let idle = unsafe { *(prop.data as *const c_int) } != 0;
                        if idle {
                            file_loaded = false;
                            playhead.is_playing = false;
                            playhead.updated_at_ms = now_epoch_ms();
                            playhead_tx.send_replace(playhead);
                        }
                    }
                    PROP_PAUSE if prop.format == MPV_FORMAT_FLAG => {
                        // SAFETY: `MPV_FORMAT_FLAG` stores a `c_int` (0 or 1).
                        paused = unsafe { *(prop.data as *const c_int) } != 0;
                        if file_loaded {
                            emit_transport_state(
                                paused,
                                buffering,
                                &mut playhead,
                                &playhead_tx,
                                &events_tx,
                            );
                        }
                    }
                    PROP_PAUSED_FOR_CACHE if prop.format == MPV_FORMAT_FLAG => {
                        // SAFETY: `MPV_FORMAT_FLAG` stores a `c_int`.
                        buffering = unsafe { *(prop.data as *const c_int) } != 0;
                        if file_loaded {
                            emit_transport_state(
                                paused,
                                buffering,
                                &mut playhead,
                                &playhead_tx,
                                &events_tx,
                            );
                        }
                    }
                    PROP_TIME_POS if prop.format == MPV_FORMAT_DOUBLE && file_loaded => {
                        // SAFETY: `MPV_FORMAT_DOUBLE` stores an `f64`.
                        let secs = unsafe { *(prop.data as *const f64) };
                        if secs.is_finite() && secs >= 0.0 {
                            playhead.position_ms = (secs * 1_000.0) as u64;
                            playhead.updated_at_ms = now_epoch_ms();
                            playhead_tx.send_replace(playhead);
                        }
                    }
                    PROP_DURATION if prop.format == MPV_FORMAT_DOUBLE && file_loaded => {
                        // SAFETY: `MPV_FORMAT_DOUBLE` stores an `f64`.
                        let secs = unsafe { *(prop.data as *const f64) };
                        if secs.is_finite() && secs > 0.0 {
                            playhead.duration_ms = Some((secs * 1_000.0) as u64);
                            playhead.updated_at_ms = now_epoch_ms();
                            playhead_tx.send_replace(playhead);
                        }
                    }
                    PROP_CACHE_DURATION if prop.format == MPV_FORMAT_DOUBLE && file_loaded => {
                        // SAFETY: `MPV_FORMAT_DOUBLE` stores an `f64`.
                        let secs = unsafe { *(prop.data as *const f64) };
                        if secs.is_finite() && secs >= 0.0 {
                            playhead.buffered_ms =
                                playhead.position_ms.saturating_add((secs * 1_000.0) as u64);
                            playhead.updated_at_ms = now_epoch_ms();
                            playhead_tx.send_replace(playhead);
                        }
                    }
                    _ => {}
                }
            }
            _ => {}
        }
    }
}

fn read_flag_property(api: &MpvApi, handle: SendMpvHandle, name: &std::ffi::CStr) -> Option<bool> {
    let mut flag = 0 as c_int;
    // SAFETY: the live mpv handle accepts a c_int output slot for MPV_FORMAT_FLAG.
    let result = unsafe {
        (api.get_property)(
            handle.0,
            name.as_ptr(),
            MPV_FORMAT_FLAG,
            (&mut flag as *mut c_int).cast(),
        )
    };
    (result >= MPV_ERROR_SUCCESS).then_some(flag != 0)
}

fn read_double_property(api: &MpvApi, handle: SendMpvHandle, name: &std::ffi::CStr) -> Option<f64> {
    let mut value = 0.0f64;
    // SAFETY: the live mpv handle accepts an f64 output slot for MPV_FORMAT_DOUBLE.
    let result = unsafe {
        (api.get_property)(
            handle.0,
            name.as_ptr(),
            MPV_FORMAT_DOUBLE,
            (&mut value as *mut f64).cast(),
        )
    };
    (result >= MPV_ERROR_SUCCESS).then_some(value)
}

pub(crate) fn set_required_option(
    api: &MpvApi,
    handle: SendMpvHandle,
    name: &str,
    value: &str,
) -> Result<(), CoreError> {
    let c_name = CString::new(name).map_err(|_| CoreError::InvalidInput(name.into()))?;
    let c_val = CString::new(value).map_err(|_| CoreError::InvalidInput(value.into()))?;
    // SAFETY: `handle.0` is valid and both strings are NUL-terminated.
    let rc = unsafe { (api.set_option_string)(handle.0, c_name.as_ptr(), c_val.as_ptr()) };
    if rc < MPV_ERROR_SUCCESS {
        return Err(CoreError::Playback(format!(
            "mpv_set_option_string({name}={value}) failed with code {rc}"
        )));
    }
    Ok(())
}

pub(crate) fn set_optional_option(
    api: &MpvApi,
    handle: SendMpvHandle,
    name: &str,
    value: &str,
) -> Result<(), CoreError> {
    let c_name = CString::new(name).map_err(|_| CoreError::InvalidInput(name.into()))?;
    let c_val = CString::new(value).map_err(|_| CoreError::InvalidInput(value.into()))?;
    // SAFETY: `handle.0` is valid and both strings are NUL-terminated.
    let rc = unsafe { (api.set_option_string)(handle.0, c_name.as_ptr(), c_val.as_ptr()) };
    if rc < MPV_ERROR_SUCCESS && rc != MPV_ERROR_OPTION_NOT_FOUND {
        return Err(CoreError::Playback(format!(
            "mpv_set_option_string({name}={value}) failed with code {rc}"
        )));
    }
    Ok(())
}

fn observe_prop(
    api: &MpvApi,
    handle: SendMpvHandle,
    id: u64,
    name: &str,
    format: c_int,
) -> Result<(), CoreError> {
    let c_name = CString::new(name).map_err(|_| CoreError::InvalidInput(name.into()))?;
    // SAFETY: `handle.0` is initialized and `c_name` is NUL-terminated.
    let rc = unsafe { (api.observe_property)(handle.0, id, c_name.as_ptr(), format) };
    if rc < MPV_ERROR_SUCCESS {
        return Err(CoreError::Playback(format!(
            "mpv_observe_property({name}) failed with code {rc}"
        )));
    }
    Ok(())
}

pub(crate) fn run_command(
    api: &MpvApi,
    handle: SendMpvHandle,
    args: &[&str],
) -> Result<(), CoreError> {
    let c_args: Vec<CString> = args
        .iter()
        .map(|s| CString::new(*s).map_err(|_| CoreError::InvalidInput((*s).into())))
        .collect::<Result<_, _>>()?;
    let mut ptrs: Vec<*const std::ffi::c_char> = c_args.iter().map(|s| s.as_ptr()).collect();
    ptrs.push(ptr::null());
    // SAFETY: `ptrs` is a NULL-terminated array of valid NUL-terminated C strings.
    let rc = unsafe { (api.command)(handle.0, ptrs.as_mut_ptr()) };
    if rc < MPV_ERROR_SUCCESS {
        return Err(CoreError::Playback(format!(
            "mpv_command({args:?}) failed with code {rc}"
        )));
    }
    Ok(())
}

fn run_command_async(
    api: &MpvApi,
    handle: SendMpvHandle,
    reply_userdata: u64,
    args: &[&str],
) -> Result<(), CoreError> {
    let c_args: Vec<CString> = args
        .iter()
        .map(|s| CString::new(*s).map_err(|_| CoreError::InvalidInput((*s).into())))
        .collect::<Result<_, _>>()?;
    let mut ptrs: Vec<*const std::ffi::c_char> = c_args.iter().map(|s| s.as_ptr()).collect();
    ptrs.push(ptr::null());
    // SAFETY: `ptrs` is a NULL-terminated array of valid NUL-terminated C strings copied by mpv before returning.
    let rc = unsafe { (api.command_async)(handle.0, reply_userdata, ptrs.as_mut_ptr()) };
    if rc < MPV_ERROR_SUCCESS {
        return Err(CoreError::Playback(format!(
            "mpv_command_async({args:?}) failed with code {rc}"
        )));
    }
    Ok(())
}

fn set_string_property(
    api: &MpvApi,
    handle: SendMpvHandle,
    name: &str,
    val: &str,
) -> Result<(), CoreError> {
    let c_name = CString::new(name).map_err(|_| CoreError::InvalidInput(name.into()))?;
    let c_val = CString::new(val).map_err(|_| CoreError::InvalidInput(val.into()))?;
    let mut ptr = c_val.as_ptr();
    // SAFETY: `MPV_FORMAT_STRING` expects a pointer to `*const c_char` pointing to a
    // NUL-terminated UTF-8 string valid for the duration of `mpv_set_property`.
    let rc = unsafe {
        (api.set_property)(
            handle.0,
            c_name.as_ptr(),
            MPV_FORMAT_STRING,
            (&mut ptr as *mut *const std::ffi::c_char).cast::<c_void>(),
        )
    };
    if rc < MPV_ERROR_SUCCESS {
        return Err(CoreError::Playback(format!(
            "mpv_set_property({name}={val}) failed with code {rc}"
        )));
    }
    Ok(())
}

fn set_flag_property(
    api: &MpvApi,
    handle: SendMpvHandle,
    name: &str,
    val: bool,
) -> Result<(), CoreError> {
    let c_name = CString::new(name).map_err(|_| CoreError::InvalidInput(name.into()))?;
    let mut flag: c_int = c_int::from(val);
    // SAFETY: `MPV_FORMAT_FLAG` expects a pointer to `c_int`.
    let rc = unsafe {
        (api.set_property)(
            handle.0,
            c_name.as_ptr(),
            MPV_FORMAT_FLAG,
            (&mut flag as *mut c_int).cast::<c_void>(),
        )
    };
    if rc < MPV_ERROR_SUCCESS {
        return Err(CoreError::Playback(format!(
            "mpv_set_property({name}) failed with code {rc}"
        )));
    }
    Ok(())
}

fn set_double_property(
    api: &MpvApi,
    handle: SendMpvHandle,
    name: &str,
    mut val: f64,
) -> Result<(), CoreError> {
    let c_name = CString::new(name).map_err(|_| CoreError::InvalidInput(name.into()))?;
    // SAFETY: `MPV_FORMAT_DOUBLE` expects a pointer to `f64`.
    let rc = unsafe {
        (api.set_property)(
            handle.0,
            c_name.as_ptr(),
            MPV_FORMAT_DOUBLE,
            (&mut val as *mut f64).cast::<c_void>(),
        )
    };
    if rc < MPV_ERROR_SUCCESS {
        return Err(CoreError::Playback(format!(
            "mpv_set_property({name}) failed with code {rc}"
        )));
    }
    Ok(())
}

fn now_epoch_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
pub(crate) mod tests {
    use std::time::Duration;

    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use vehicoule_egress::{EgressClient, GrantToken, HostAllowlist};

    use super::*;

    pub(crate) fn encode_pcm16_wav(samples: &[i16], sr: u32, channels: u16) -> Vec<u8> {
        let data_len = (samples.len() * usize::from(channels) * 2) as u32;
        let mut out = Vec::with_capacity(44 + data_len as usize);
        out.extend_from_slice(b"RIFF");
        out.extend_from_slice(&(36 + data_len).to_le_bytes());
        out.extend_from_slice(b"WAVEfmt ");
        out.extend_from_slice(&16u32.to_le_bytes());
        out.extend_from_slice(&1u16.to_le_bytes());
        out.extend_from_slice(&channels.to_le_bytes());
        out.extend_from_slice(&sr.to_le_bytes());
        out.extend_from_slice(&(sr * u32::from(channels) * 2).to_le_bytes());
        out.extend_from_slice(&(channels * 2).to_le_bytes());
        out.extend_from_slice(&16u16.to_le_bytes());
        out.extend_from_slice(b"data");
        out.extend_from_slice(&data_len.to_le_bytes());
        for &s in samples {
            for _ in 0..channels {
                out.extend_from_slice(&s.to_le_bytes());
            }
        }
        out
    }

    /// Generates a valid 0.25s 16-bit mono 8 kHz PCM WAV in memory.
    fn synthetic_wav_250ms() -> Vec<u8> {
        let samples: Vec<i16> = (0..2_000)
            .map(|i| if (i / 10) % 2 == 0 { 1200 } else { -1200 })
            .collect();
        encode_pcm16_wav(&samples, 8_000, 1)
    }

    pub(crate) async fn spawn_wav_server(payload: Vec<u8>) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            for _ in 0..8 {
                let Ok((mut sock, _)) = listener.accept().await else {
                    break;
                };
                let mut req_buf = [0u8; 2048];
                let n = sock.read(&mut req_buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&req_buf[..n]);
                let start: usize = req
                    .lines()
                    .find_map(|l| {
                        l.to_ascii_lowercase()
                            .strip_prefix("range: bytes=")
                            .map(str::to_string)
                    })
                    .and_then(|v| v.split('-').next()?.parse::<usize>().ok())
                    .unwrap_or(0);
                let slice = &payload[start.min(payload.len())..];
                let end = payload.len().saturating_sub(1);
                let resp = format!(
                    "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {start}-{end}/{}\r\nETag: \"wav1\"\r\nContent-Length: {}\r\n\r\n",
                    payload.len(),
                    slice.len()
                );
                let _ = sock.write_all(resp.as_bytes()).await;
                let _ = sock.write_all(slice).await;
                let _ = sock.shutdown().await;
            }
        });
        format!("http://{addr}/tone.wav")
    }

    pub(crate) fn live_libmpv_required(lgpl_dir: Option<&str>, require_env: Option<&str>) -> bool {
        lgpl_dir.is_some_and(|v| !v.is_empty())
            || matches!(require_env, Some("1") | Some("true") | Some("TRUE"))
    }

    fn init_live_mpv() -> Option<MpvPlaybackBackend> {
        match MpvPlaybackBackend::new(
            tokio::runtime::Handle::current(),
            MpvConfig { audio_null: true },
        ) {
            Ok(b) => Some(b),
            Err(err) => {
                if live_libmpv_required(
                    std::env::var("LIBMPV_LGPL_DIR").ok().as_deref(),
                    std::env::var("VEHICOULE_REQUIRE_LIVE_LIBMPV")
                        .ok()
                        .as_deref(),
                ) {
                    panic!(
                        "live libmpv is required (LIBMPV_LGPL_DIR or VEHICOULE_REQUIRE_LIVE_LIBMPV) but libmpv failed to init: {err}"
                    );
                }
                eprintln!("skipping live libmpv test (no libmpv on host): {err}");
                None
            }
        }
    }

    #[test]
    fn live_libmpv_required_honors_ci_and_lgpl_env_flags() {
        assert!(!live_libmpv_required(None, None));
        assert!(!live_libmpv_required(Some(""), Some("0")));
        assert!(live_libmpv_required(Some("/nix/store/libmpv/lib"), None));
        assert!(live_libmpv_required(None, Some("1")));
        assert!(live_libmpv_required(None, Some("true")));
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_blocks_raw_http_and_file_uris() {
        let Some(backend) = init_live_mpv() else {
            return;
        };
        let mut events = backend.subscribe_events();

        // Rust boundary rejects file:// and http:// URIs before reaching libmpv.
        assert!(
            backend
                .load_uri_raw(
                    "file:///etc/hosts",
                    1,
                    false,
                    0,
                    Arc::new(StreamOutcome::default())
                )
                .is_err()
        );
        assert!(
            backend
                .load_uri_raw(
                    "http://127.0.0.1/tone.wav",
                    1,
                    false,
                    0,
                    Arc::new(StreamOutcome::default())
                )
                .is_err()
        );

        // Even bypassing load_uri_raw, libmpv itself blocks raw http:// via protocol_whitelist=vehicoule.
        let wav = synthetic_wav_250ms();
        let url = spawn_wav_server(wav).await;
        backend
            .load_playlist_entry(&url, 1, false, 0, Arc::new(StreamOutcome::default()))
            .unwrap();
        let blocked = tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                match events.recv().await {
                    Ok(BackendEvent::Error(1, _)) => return true,
                    Ok(_) => continue,
                    Err(_) => return false,
                }
            }
        })
        .await
        .expect("timed out waiting for raw http:// rejection");
        assert!(blocked, "raw http:// must fail inside libmpv");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_plays_wav_via_vehicoule_stream_cb_and_observes_events() {
        let Some(backend) = init_live_mpv() else {
            return;
        };
        let mut events = backend.subscribe_events();
        let mut playhead = backend.playhead_watch();

        let wav = synthetic_wav_250ms();
        let url = spawn_wav_server(wav.clone()).await;
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        backend
            .load(
                1,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.ytm".into(),
                    url,
                    egress,
                    grant: GrantToken::new(),
                    mime: "audio/wav".into(),
                    content_length: Some(wav.len() as u64),
                },
                true,
                0,
            )
            .unwrap();

        // A 250 ms clip can reach EOF before a busy event thread reads the
        // duration. Hold playback until libmpv has supplied the metadata.
        let loaded = *tokio::time::timeout(
            Duration::from_secs(5),
            playhead.wait_for(|sample| {
                sample.load_id == 1 && sample.confirmed && sample.duration_ms.is_some()
            }),
        )
        .await
        .expect("timed out waiting for the WAV duration")
        .expect("playhead closed before load");
        assert!(!loaded.is_playing);
        assert!(loaded.duration_ms.unwrap() >= 200);
        backend.play().unwrap();

        let mut saw_playing = false;
        let mut saw_ended = false;
        let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
        while tokio::time::Instant::now() < deadline && !saw_ended {
            match tokio::time::timeout(Duration::from_millis(500), events.recv()).await {
                Ok(Ok(BackendEvent::StateChanged(1, PlaybackState::Playing))) => saw_playing = true,
                Ok(Ok(BackendEvent::Ended(1))) => saw_ended = true,
                Ok(Ok(BackendEvent::Error(_, e))) => panic!("unexpected mpv error: {e}"),
                _ => {}
            }
        }
        assert!(saw_playing, "expected Playing state from libmpv");
        assert!(saw_ended, "expected Ended (EOF) event from libmpv");
        assert_eq!(playhead.borrow().duration_ms, loaded.duration_ms);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_revoked_grant_stops_playback_cleanly() {
        let Some(backend) = init_live_mpv() else {
            return;
        };
        let mut events = backend.subscribe_events();
        let wav = synthetic_wav_250ms();
        let retired = GrantToken::new();
        retired.retire();
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        backend
            .load(
                1,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.ytm".into(),
                    url: spawn_wav_server(wav.clone()).await,
                    egress,
                    grant: retired,
                    mime: "audio/wav".into(),
                    content_length: Some(wav.len() as u64),
                },
                false,
                0,
            )
            .unwrap();

        let revoked_err = tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                match events.recv().await {
                    Ok(BackendEvent::Error(1, err)) => return Some(err),
                    Ok(BackendEvent::Ended(1)) => panic!("revoked stream must not emit Ended"),
                    Ok(_) => continue,
                    Err(_) => return None,
                }
            }
        })
        .await
        .expect("timed out waiting for revoked stream error");
        assert!(
            matches!(revoked_err, Some(CoreError::Revoked)),
            "retired grant must surface typed CoreError::Revoked, got {revoked_err:?}"
        );
        assert!(
            !backend.playhead_watch().borrow().ended,
            "revoked stream must not mark playhead.ended"
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_surfaces_policy_denied_and_cancels_stalled_open_on_stop() {
        let Some(backend) = init_live_mpv() else {
            return;
        };
        let mut events = backend.subscribe_events();

        // 1. Policy-denied URL (non-loopback client rejecting unallowlisted host) must surface
        //    typed `CoreError::Egress(EgressError::PolicyDenied(_))`, not generic `Playback`.
        let strict_egress =
            EgressClient::new(HostAllowlist::parse(&["allowed.example"]).unwrap()).unwrap();
        backend
            .load(
                1,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.ytm".into(),
                    url: "https://blocked.example/audio.wav".into(),
                    egress: strict_egress,
                    grant: GrantToken::new(),
                    mime: "audio/wav".into(),
                    content_length: None,
                },
                false,
                0,
            )
            .unwrap();
        let policy_err = tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                match events.recv().await {
                    Ok(BackendEvent::Error(1, err)) => return err,
                    Ok(BackendEvent::Ended(1)) => {
                        panic!("policy-denied stream must not emit Ended")
                    }
                    Ok(_) => continue,
                    Err(e) => panic!("event channel closed: {e}"),
                }
            }
        })
        .await
        .expect("timed out waiting for policy-denied error");
        assert!(
            matches!(
                policy_err,
                CoreError::Egress(vehicoule_egress::EgressError::PolicyDenied(_))
            ),
            "expected typed PolicyDenied error, got {policy_err:?}"
        );

        // 2. A stalled open_range inside libmpv must be cancelled promptly by stop() without
        //    waiting for the 15s HTTP open timeout, and a subsequent load must succeed cleanly.
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let stall_addr = listener.local_addr().unwrap();
        let (accepted_tx, accepted_rx) = tokio::sync::oneshot::channel::<()>();
        let (_hold_tx, hold_rx) = tokio::sync::oneshot::channel::<()>();
        tokio::spawn(async move {
            if let Ok((_sock, _)) = listener.accept().await {
                let _ = accepted_tx.send(());
                let _ = hold_rx.await;
            }
        });

        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        backend
            .load(
                2,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.ytm".into(),
                    url: format!("http://{stall_addr}/stalled.wav"),
                    egress: egress.clone(),
                    grant: GrantToken::new(),
                    mime: "audio/wav".into(),
                    content_length: None,
                },
                false,
                0,
            )
            .unwrap();

        tokio::time::timeout(Duration::from_secs(2), accepted_rx)
            .await
            .expect("libmpv must dial the stalled loopback server")
            .unwrap();

        backend.stop().unwrap();

        // Loading a valid track immediately after stop() must succeed promptly (<< 15s open timeout).
        let wav = synthetic_wav_250ms();
        let ok_url = spawn_wav_server(wav.clone()).await;
        backend
            .load(
                3,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.ytm".into(),
                    url: ok_url,
                    egress,
                    grant: GrantToken::new(),
                    mime: "audio/wav".into(),
                    content_length: Some(wav.len() as u64),
                },
                true,
                0,
            )
            .unwrap();
        tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                match events.recv().await {
                    Ok(BackendEvent::Loaded(3)) => break,
                    Ok(BackendEvent::Error(3, err)) => {
                        panic!("subsequent load after stop() failed: {err}")
                    }
                    Ok(_) => continue,
                    Err(e) => panic!("event channel closed: {e}"),
                }
            }
        })
        .await
        .expect("stop() must cancel stalled open promptly so subsequent load completes fast");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_honors_start_position_ms_and_resets_for_subsequent_loads() {
        let Some(backend) = init_live_mpv() else {
            return;
        };
        let mut events = backend.subscribe_events();
        let playhead = backend.playhead_watch();

        // 2-second 8 kHz mono PCM WAV so starting at 1_200 ms is unambiguous.
        let samples: Vec<i16> = (0..16_000)
            .map(|i| if (i / 10) % 2 == 0 { 1200 } else { -1200 })
            .collect();
        let wav = encode_pcm16_wav(&samples, 8_000, 1);
        let url = spawn_wav_server(wav.clone()).await;
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());

        backend
            .load(
                1,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.ytm".into(),
                    url: url.clone(),
                    egress: egress.clone(),
                    grant: GrantToken::new(),
                    mime: "audio/wav".into(),
                    content_length: Some(wav.len() as u64),
                },
                true,
                1_200,
            )
            .unwrap();

        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                match events.recv().await {
                    Ok(BackendEvent::StateChanged(1, PlaybackState::Paused)) => break,
                    Ok(BackendEvent::Error(1, e)) => panic!("unexpected mpv error: {e}"),
                    _ => {}
                }
            }
        })
        .await
        .expect("timed out waiting for paused load at start_position_ms");

        let pos = playhead.borrow().position_ms;
        let mpv_time_pos =
            read_double_property(&backend.guard.api, backend.guard.handle, c"time-pos")
                .expect("libmpv must report live time-pos after file load");
        assert!(
            pos >= 1_000 && mpv_time_pos >= 1.0,
            "expected libmpv to start near 1200 ms, observed playhead={pos} ms, mpv time-pos={mpv_time_pos:.3} s"
        );

        // Subsequent load with start_position_ms = 0 must reset `start` back to the beginning.
        backend
            .load(
                2,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.ytm".into(),
                    url,
                    egress,
                    grant: GrantToken::new(),
                    mime: "audio/wav".into(),
                    content_length: Some(wav.len() as u64),
                },
                true,
                0,
            )
            .unwrap();

        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                match events.recv().await {
                    Ok(BackendEvent::StateChanged(2, PlaybackState::Paused)) => break,
                    Ok(BackendEvent::Error(2, e)) => panic!("unexpected mpv error: {e}"),
                    _ => {}
                }
            }
        })
        .await
        .expect("timed out waiting for second paused load at 0 ms");

        let reset_pos = playhead.borrow().position_ms;
        let mpv_reset_pos =
            read_double_property(&backend.guard.api, backend.guard.handle, c"time-pos")
                .expect("libmpv must report live time-pos after second file load");
        assert!(
            reset_pos < 500 && mpv_reset_pos < 0.5,
            "expected subsequent load with start_position_ms=0 to start near 0 ms, got playhead={reset_pos} ms, mpv time-pos={mpv_reset_pos:.3} s"
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_pre_load_failure_preserves_start_position_without_confirming() {
        let Some(backend) = init_live_mpv() else {
            return;
        };
        let mut events = backend.subscribe_events();
        let playhead = backend.playhead_watch();

        let samples: Vec<i16> = (0..8_000)
            .map(|i| if (i / 10) % 2 == 0 { 1000 } else { -1000 })
            .collect();
        let wav = encode_pcm16_wav(&samples, 8_000, 1);
        let ok_url = spawn_wav_server(wav.clone()).await;
        let corrupt_url = spawn_wav_server(b"not-a-valid-audio-stream".to_vec()).await;
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());

        // 1. Load a valid track at 0 ms so libmpv has an active demuxer/time-pos property.
        backend
            .load(
                1,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.ytm".into(),
                    url: ok_url,
                    egress: egress.clone(),
                    grant: GrantToken::new(),
                    mime: "audio/wav".into(),
                    content_length: Some(wav.len() as u64),
                },
                true,
                0,
            )
            .unwrap();
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                match events.recv().await {
                    Ok(BackendEvent::Loaded(1)) => break,
                    Ok(BackendEvent::Error(1, e)) => panic!("unexpected error on load 1: {e}"),
                    _ => {}
                }
            }
        })
        .await
        .expect("timed out waiting for initial wav load");

        // 2. Load a corrupt stream with non-zero start_position_ms: failure before
        // MPV_EVENT_FILE_LOADED must NOT clobber start_position_ms or mark confirmed.
        backend
            .load(
                2,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.ytm".into(),
                    url: corrupt_url,
                    egress,
                    grant: GrantToken::new(),
                    mime: "audio/wav".into(),
                    content_length: Some(24),
                },
                false,
                34_500,
            )
            .unwrap();
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                match events.recv().await {
                    Ok(BackendEvent::Error(2, _)) => break,
                    Ok(BackendEvent::Loaded(2)) => panic!("corrupt stream must not confirm load"),
                    _ => {}
                }
            }
        })
        .await
        .expect("timed out waiting for corrupt stream error");

        let snap = *playhead.borrow();
        assert_eq!(snap.load_id, 2);
        assert!(!snap.confirmed);
        assert_eq!(snap.position_ms, 34_500);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_confirms_seek_id_for_paused_repeated_and_zero_seeks() {
        let Some(backend) = init_live_mpv() else {
            return;
        };
        let mut events = backend.subscribe_events();
        let mut playhead = backend.playhead_watch();

        // 4-second 8 kHz mono PCM WAV.
        let samples: Vec<i16> = (0..32_000)
            .map(|i| if (i / 10) % 2 == 0 { 1200 } else { -1200 })
            .collect();
        let wav = encode_pcm16_wav(&samples, 8_000, 1);
        let url = spawn_wav_server(wav.clone()).await;
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());

        backend
            .load(
                1,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.ytm".into(),
                    url,
                    egress,
                    grant: GrantToken::new(),
                    mime: "audio/wav".into(),
                    content_length: Some(wav.len() as u64),
                },
                true,
                0,
            )
            .unwrap();

        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                match events.recv().await {
                    Ok(BackendEvent::StateChanged(1, PlaybackState::Paused)) => break,
                    Ok(BackendEvent::Error(1, e)) => panic!("unexpected mpv error: {e}"),
                    _ => {}
                }
            }
        })
        .await
        .expect("timed out waiting for paused load");
        assert_eq!(playhead.borrow().seek_id, 0);

        // Stale load_id seek must be ignored.
        backend.seek(99, 10, 2_500).unwrap();

        // Repeated seeks: seek 1 -> 1_000 ms, seek 2 -> 2_500 ms.
        backend.seek(1, 1, 1_000).unwrap();
        backend.play().unwrap();
        backend.seek(1, 2, 2_500).unwrap();
        backend.pause().unwrap();
        let confirmed = *tokio::time::timeout(
            Duration::from_secs(5),
            playhead.wait_for(|sample| sample.load_id == 1 && sample.seek_id == 2),
        )
        .await
        .expect("timed out waiting for seek 2 confirmation")
        .expect("playhead watch closed");
        assert!(
            confirmed.position_ms >= 2_000 && confirmed.position_ms <= 3_000,
            "expected position near 2500 ms after seek 2, got {} ms",
            confirmed.position_ms
        );

        // Seek back to 0 must also confirm causally.
        backend.seek(1, 3, 0).unwrap();
        let restarted = *tokio::time::timeout(
            Duration::from_secs(5),
            playhead.wait_for(|sample| sample.load_id == 1 && sample.seek_id == 3),
        )
        .await
        .expect("timed out waiting for seek 3 (zero) confirmation")
        .expect("playhead watch closed");
        assert!(
            restarted.position_ms < 500,
            "expected position near 0 ms after restart seek, got {} ms",
            restarted.position_ms
        );

        // Same-position seek to 0 ms while already at 0 ms must still confirm causally.
        backend.seek(1, 4, 0).unwrap();
        let same_pos = *tokio::time::timeout(
            Duration::from_secs(5),
            playhead.wait_for(|sample| sample.load_id == 1 && sample.seek_id == 4),
        )
        .await
        .expect("timed out waiting for seek 4 (same-position zero) confirmation")
        .expect("playhead watch closed");
        assert!(same_pos.position_ms < 500);
    }

    #[test]
    fn only_a_completed_seek_owns_the_restart() {
        let mut seeks = SeekQueue {
            active: Some((7, SeekPhase::AwaitingReply)),
            queued: Some((9, 3000)),
            ..SeekQueue::default()
        };
        seeks.reply(6, MPV_ERROR_SUCCESS).unwrap();
        seeks.started();
        assert_eq!(seeks.finish(false), None);
        seeks.reply(7, MPV_ERROR_SUCCESS).unwrap();
        assert_eq!(seeks.finish(false), None);
        seeks.started();
        assert_eq!(seeks.finish(true), None);
        assert_eq!(seeks.finish(false), Some(7));
        assert_eq!(seeks.finish(false), None);
        assert_eq!(seeks.queued, Some((9, 3000)));
        seeks.active = Some((8, SeekPhase::AwaitingReply));
        assert!(seeks.reply(8, -1).is_err());
        assert!(seeks.active.is_none());
        assert_eq!(seeks.queued, Some((9, 3000)));
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_rejected_reply_does_not_end_the_load_or_drop_the_newer_seek() {
        struct TestWav(std::path::PathBuf);
        impl Drop for TestWav {
            fn drop(&mut self) {
                let _ = std::fs::remove_file(self.0.join("test.wav"));
                let _ = std::fs::remove_dir(&self.0);
            }
        }
        let dir = std::env::temp_dir().join(format!("vehicoule-seek-{}", std::process::id()));
        std::fs::create_dir(&dir).unwrap();
        let fixture = TestWav(dir);
        let Some(backend) = init_live_mpv() else {
            return;
        };
        let mut events = backend.subscribe_events();
        let mut playhead = backend.playhead_watch();
        let path = fixture.0.join("test.wav");
        std::fs::write(&path, encode_pcm16_wav(&vec![0; 160_000], 8_000, 1)).unwrap();
        backend
            .load(
                1,
                PlaybackSource::LocalFile {
                    path,
                    allowed_root: Some(fixture.0.clone()),
                },
                false,
                0,
            )
            .unwrap();

        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                match events.recv().await.unwrap() {
                    BackendEvent::StateChanged(1, PlaybackState::Playing) => break,
                    BackendEvent::Error(1, e) => panic!("unexpected local load error: {e}"),
                    _ => {}
                }
            }
        })
        .await
        .expect("timed out waiting for local playback");
        // Inject a tagged negative COMMAND_REPLY without failing the source. An unknown
        // property produces a real asynchronous mpv error, not a naturally failed WAV seek.
        {
            let mut current = backend.playlist_load.lock().unwrap();
            current.as_mut().unwrap().seeks.active = Some((1, SeekPhase::AwaitingReply));
        }
        backend.seek(1, 2, 8_000).unwrap();
        run_command_async(
            &backend.guard.api,
            backend.guard.handle,
            1,
            &["set", "vehicoule-test-unknown-property", "0"],
        )
        .unwrap();
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                match events.recv().await.unwrap() {
                    BackendEvent::SeekRejected {
                        load_id: 1,
                        seek_id: 1,
                        ..
                    } => break,
                    BackendEvent::StateChanged(1, _) => {}
                    other => panic!("expected only a request rejection: {other:?}"),
                }
            }
            assert!(backend.seek_was_rejected(1, 1));
            assert!(!backend.seek_was_rejected(1, 2));
            assert!(!backend.seek_was_rejected(2, 1));
            let sample = *playhead.wait_for(|p| p.seek_id == 2).await.unwrap();
            assert_eq!(sample.load_id, 1);
            assert!(sample.confirmed && !sample.ended && sample.is_playing);
            assert!(sample.position_ms.abs_diff(8_000) < 1_000);

            backend.pause().unwrap();
            loop {
                match events.recv().await.unwrap() {
                    BackendEvent::StateChanged(1, PlaybackState::Paused) => break,
                    BackendEvent::StateChanged(1, _) => {}
                    other => panic!("expected working transport on the same load: {other:?}"),
                }
            }
        })
        .await
        .expect("timed out waiting for rejection, replacement seek or pause");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_failed_seek_leaves_seek_id_unconfirmed_across_state_only_error_reports() {
        let Some(backend) = init_live_mpv() else {
            return;
        };
        let mut events = backend.subscribe_events();
        let playhead = backend.playhead_watch();

        // 20-second 8 kHz mono PCM WAV (320 KB) so seeking near the end requires a fresh HTTP range.
        let samples: Vec<i16> = (0..160_000)
            .map(|i| if (i / 10) % 2 == 0 { 1000 } else { -1000 })
            .collect();
        let wav = encode_pcm16_wav(&samples, 8_000, 1);

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let payload = wav.clone();
        tokio::spawn(async move {
            for _ in 0..8 {
                let Ok((mut sock, _)) = listener.accept().await else {
                    break;
                };
                let mut req_buf = [0u8; 2048];
                let n = sock.read(&mut req_buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&req_buf[..n]);
                let start: usize = req
                    .lines()
                    .find_map(|l| {
                        l.to_ascii_lowercase()
                            .strip_prefix("range: bytes=")
                            .map(str::to_string)
                    })
                    .and_then(|v| v.split('-').next()?.parse::<usize>().ok())
                    .unwrap_or(0);
                if start >= 32 * 1024 {
                    let end_excl = (start + 4 * 1024).min(payload.len());
                    let slice = &payload[start..end_excl];
                    let end_incl = end_excl.saturating_sub(1);
                    let resp = format!(
                        "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {start}-{end_incl}/{}\r\nETag: \"wav-changed\"\r\nContent-Length: {}\r\n\r\n",
                        payload.len(),
                        slice.len()
                    );
                    let _ = sock.write_all(resp.as_bytes()).await;
                    let _ = sock.write_all(slice).await;
                    let _ = sock.shutdown().await;
                    continue;
                }
                // Serve a short 4 KiB (~250 ms) chunk so a far seek forces a range reopen
                // and resuming playback reaches end-of-stream promptly.
                let end_excl = (start + 4 * 1024).min(payload.len());
                let slice = &payload[start..end_excl];
                let end_incl = end_excl.saturating_sub(1);
                let resp = format!(
                    "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {start}-{end_incl}/{}\r\nETag: \"wav-expire\"\r\nContent-Length: {}\r\n\r\n",
                    payload.len(),
                    slice.len()
                );
                let _ = sock.write_all(resp.as_bytes()).await;
                let _ = sock.write_all(slice).await;
                let _ = sock.shutdown().await;
            }
        });
        let url = format!("http://{addr}/expiring.wav");
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());

        backend
            .load(
                1,
                PlaybackSource::RemoteStream {
                    plugin_id: "org.vehicoule.ytm".into(),
                    url,
                    egress,
                    grant: GrantToken::new(),
                    mime: "audio/wav".into(),
                    content_length: Some(wav.len() as u64),
                },
                true,
                0,
            )
            .unwrap();

        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                match events.recv().await {
                    Ok(BackendEvent::StateChanged(1, PlaybackState::Paused)) => break,
                    Ok(BackendEvent::Error(1, e)) => panic!("unexpected initial mpv error: {e}"),
                    _ => {}
                }
            }
        })
        .await
        .expect("timed out waiting for initial paused load");

        // Seek far into the stream (> 32 KiB offset) where the server returns a mismatched ETag,
        // then resume playback so mpv emits state-only playhead updates before terminal Error.
        backend.seek(1, 1, 15_000).unwrap();
        backend.play().unwrap();
        let err = tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                match events.recv().await {
                    Ok(BackendEvent::Error(1, err)) => return err,
                    Ok(_) => {}
                    Err(e) => panic!("event channel closed: {e}"),
                }
            }
        })
        .await
        .expect("timed out waiting for mpv error on failed seek range");
        assert!(
            matches!(
                err,
                CoreError::Egress(vehicoule_egress::EgressError::IdentityMismatch)
            ),
            "expected IdentityMismatch from failed range seek, got {err:?}"
        );

        let snap = *playhead.borrow();
        assert_eq!(snap.load_id, 1);
        assert_eq!(
            snap.seek_id, 0,
            "failed seek before playback restart must not confirm seek_id despite state-only updates"
        );
    }
}
