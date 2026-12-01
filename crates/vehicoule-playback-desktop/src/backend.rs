//! Hardened LGPL `libmpv 0.42` backend implementing [`vehicoule_core::PlaybackBackend`].
//!
//! Security invariants (`docs/PLAN.md` §4):
//! - `config=no`, `load-scripts=no`, `ytdl=no`, `access-references=no`, `protocol_whitelist=vehicoule`.
//! - Every audio stream (remote or authorized local) is fed strictly via `mpv_stream_cb`.
//! - Event-driven `mpv_observe_property` updates decoupled `watch::Sender<PlayheadSnapshot>`.

use std::ffi::{CStr, CString, c_int, c_void};
use std::ptr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{SystemTime, UNIX_EPOCH};

use tokio::sync::{broadcast, watch};
use vehicoule_core::{
    BackendEvent, CoreError, PlaybackBackend, PlaybackSource, PlaybackState, PlayheadSnapshot,
};

use crate::ffi::{
    MPV_END_FILE_REASON_EOF, MPV_END_FILE_REASON_ERROR, MPV_ERROR_OPTION_NOT_FOUND,
    MPV_ERROR_SUCCESS, MPV_EVENT_END_FILE, MPV_EVENT_FILE_LOADED, MPV_EVENT_NONE,
    MPV_EVENT_PROPERTY_CHANGE, MPV_EVENT_SHUTDOWN, MPV_EVENT_START_FILE, MPV_FORMAT_DOUBLE,
    MPV_FORMAT_FLAG, MpvApi, MpvEventEndFile, MpvEventProperty, MpvHandle,
};
use crate::stream_cb::{StreamRegistry, mpv_open_ro_cb};

const PROP_PAUSE: u64 = 1;
const PROP_PAUSED_FOR_CACHE: u64 = 2;
const PROP_TIME_POS: u64 = 3;
const PROP_DURATION: u64 = 4;
const PROP_CACHE_DURATION: u64 = 5;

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
struct SendMpvHandle(*mut MpvHandle);

// SAFETY: `libmpv` documents that `mpv_handle` functions are thread-safe (except
// `mpv_terminate_destroy`, which is called once in `Drop` after joining the event thread).
unsafe impl Send for SendMpvHandle {}
// SAFETY: Same as `Send`.
unsafe impl Sync for SendMpvHandle {}

/// Desktop `libmpv 0.42` playback backend.
pub struct MpvPlaybackBackend {
    api: Arc<MpvApi>,
    handle: SendMpvHandle,
    registry: Arc<StreamRegistry>,
    events_tx: broadcast::Sender<BackendEvent>,
    playhead_tx: watch::Sender<PlayheadSnapshot>,
    shutdown: Arc<AtomicBool>,
    event_thread: Mutex<Option<JoinHandle<()>>>,
}

impl MpvPlaybackBackend {
    /// Initializes a hardened LGPL `libmpv 0.42` instance bound to `tokio_handle`.
    pub fn new(tokio_handle: tokio::runtime::Handle, config: MpvConfig) -> Result<Self, CoreError> {
        let api = MpvApi::load()?;

        // SAFETY: `mpv_create` allocates a new uninitialized `mpv_handle`.
        let raw = unsafe { (api.create)() };
        if raw.is_null() {
            return Err(CoreError::Playback("mpv_create returned null".into()));
        }
        let handle = SendMpvHandle(raw);

        let setup_res = (|| -> Result<(), CoreError> {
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
            if config.audio_null {
                set_required_option(&api, handle, "ao", "null")?;
            }
            // Best-effort options (compiled out in LGPL builds with Lua/ytdl/OSC disabled).
            set_optional_option(&api, handle, "osc", "no")?;
            set_optional_option(&api, handle, "ytdl", "no")?;

            // SAFETY: `handle` is a valid uninitialized `mpv_handle`.
            let rc = unsafe { (api.initialize)(handle.0) };
            if rc < MPV_ERROR_SUCCESS {
                return Err(CoreError::Playback(format!(
                    "mpv_initialize failed with code {rc}"
                )));
            }
            Ok(())
        })();

        if let Err(err) = setup_res {
            // SAFETY: Destroy the handle on failed initialization to prevent leaks.
            unsafe { (api.terminate_destroy)(handle.0) };
            return Err(err);
        }

        let registry = StreamRegistry::new(tokio_handle);
        let proto = CString::new("vehicoule").expect("static cstr");
        let reg_ptr = Arc::as_ptr(&registry) as *mut c_void;
        // SAFETY: `registry` is stored inside `MpvPlaybackBackend` and dropped ONLY AFTER
        // `mpv_terminate_destroy` completes in `Drop`.
        let rc =
            unsafe { (api.stream_cb_add_ro)(handle.0, proto.as_ptr(), reg_ptr, mpv_open_ro_cb) };
        if rc < MPV_ERROR_SUCCESS {
            // SAFETY: Clean up handle if registering the custom protocol fails.
            unsafe { (api.terminate_destroy)(handle.0) };
            return Err(CoreError::Playback(format!(
                "mpv_stream_cb_add_ro failed with code {rc}"
            )));
        }

        // Observe playback properties event-driven (zero polling).
        observe_prop(&api, handle, PROP_PAUSE, "pause", MPV_FORMAT_FLAG)?;
        observe_prop(
            &api,
            handle,
            PROP_PAUSED_FOR_CACHE,
            "paused-for-cache",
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

        let api_bg = api.clone();
        let events_bg = events_tx.clone();
        let playhead_bg = playhead_tx.clone();
        let shutdown_bg = shutdown.clone();
        let event_thread = thread::Builder::new()
            .name("vehicoule-mpv-events".into())
            .spawn(move || {
                run_event_loop(api_bg, handle, events_bg, playhead_bg, shutdown_bg);
            })
            .map_err(|e| CoreError::Playback(format!("failed to spawn mpv event thread: {e}")))?;

        Ok(Self {
            api,
            handle,
            registry,
            events_tx,
            playhead_tx,
            shutdown,
            event_thread: Mutex::new(Some(event_thread)),
        })
    }

    /// Directly issues `loadfile <uri> replace` (internal helper; also used in security tests
    /// to verify `protocol_whitelist=vehicoule` blocks raw `http://` and `file://` URLs).
    fn load_uri_raw(&self, uri: &str) -> Result<(), CoreError> {
        run_command(&self.api, self.handle, &["loadfile", uri, "replace"])
    }
}

impl PlaybackBackend for MpvPlaybackBackend {
    fn load(&self, source: PlaybackSource) -> Result<(), CoreError> {
        let uri = self.registry.register(source);
        // Ensure playback starts unpaused when loading a new track.
        let _ = set_flag_property(&self.api, self.handle, "pause", false);
        if let Err(err) = self.load_uri_raw(&uri) {
            self.registry.remove_uri(&uri);
            return Err(err);
        }
        Ok(())
    }

    fn play(&self) -> Result<(), CoreError> {
        set_flag_property(&self.api, self.handle, "pause", false)
    }

    fn pause(&self) -> Result<(), CoreError> {
        set_flag_property(&self.api, self.handle, "pause", true)
    }

    fn stop(&self) -> Result<(), CoreError> {
        run_command(&self.api, self.handle, &["stop"])
    }

    fn seek(&self, position_ms: u64) -> Result<(), CoreError> {
        let secs = format!("{:.3}", position_ms as f64 / 1_000.0);
        run_command(&self.api, self.handle, &["seek", &secs, "absolute"])
    }

    fn set_volume(&self, volume: f32) -> Result<(), CoreError> {
        let pct = f64::from(volume.clamp(0.0, 1.0)) * 100.0;
        set_double_property(&self.api, self.handle, "volume", pct)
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
        let _ = run_command(&self.api, self.handle, &["quit"]);
        // SAFETY: `mpv_wakeup` is thread-safe and interrupts `mpv_wait_event`.
        unsafe { (self.api.wakeup)(self.handle.0) };

        if let Some(join) = self
            .event_thread
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take()
        {
            let _ = join.join();
        }
        // SAFETY: Event thread has exited; `mpv_terminate_destroy` closes all active
        // `mpv_stream_cb` cookies before returning, so `self.registry` and `self.api`
        // remain alive until every callback has finished.
        unsafe { (self.api.terminate_destroy)(self.handle.0) };
    }
}

fn run_event_loop(
    api: Arc<MpvApi>,
    handle: SendMpvHandle,
    events_tx: broadcast::Sender<BackendEvent>,
    playhead_tx: watch::Sender<PlayheadSnapshot>,
    shutdown: Arc<AtomicBool>,
) {
    let mut playhead = PlayheadSnapshot::default();
    let mut paused = false;
    let mut buffering = false;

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
                playhead = PlayheadSnapshot {
                    position_ms: 0,
                    buffered_ms: 0,
                    duration_ms: None,
                    is_playing: false,
                    updated_at_ms: now_epoch_ms(),
                };
                let _ = playhead_tx.send(playhead);
                let _ = events_tx.send(BackendEvent::StateChanged(PlaybackState::Loading));
            }
            MPV_EVENT_FILE_LOADED => {
                let state = if paused {
                    PlaybackState::Paused
                } else {
                    PlaybackState::Playing
                };
                playhead.is_playing = state == PlaybackState::Playing;
                playhead.updated_at_ms = now_epoch_ms();
                let _ = playhead_tx.send(playhead);
                let _ = events_tx.send(BackendEvent::StateChanged(state));
            }
            MPV_EVENT_END_FILE => {
                if !evt.data.is_null() {
                    // SAFETY: For `MPV_EVENT_END_FILE`, `evt.data` points to `MpvEventEndFile`.
                    let end = unsafe { &*(evt.data as *const MpvEventEndFile) };
                    playhead.is_playing = false;
                    playhead.updated_at_ms = now_epoch_ms();
                    let _ = playhead_tx.send(playhead);
                    match end.reason {
                        MPV_END_FILE_REASON_EOF => {
                            let _ = events_tx.send(BackendEvent::Ended);
                        }
                        MPV_END_FILE_REASON_ERROR => {
                            let _ = events_tx.send(BackendEvent::Error(CoreError::Playback(
                                format!("mpv end-file error code {}", end.error),
                            )));
                        }
                        _ => {}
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
                    PROP_PAUSE if prop.format == MPV_FORMAT_FLAG => {
                        // SAFETY: `MPV_FORMAT_FLAG` stores a `c_int` (0 or 1).
                        paused = unsafe { *(prop.data as *const c_int) } != 0;
                        let state = if buffering {
                            PlaybackState::Buffering
                        } else if paused {
                            PlaybackState::Paused
                        } else {
                            PlaybackState::Playing
                        };
                        playhead.is_playing = state == PlaybackState::Playing;
                        playhead.updated_at_ms = now_epoch_ms();
                        let _ = playhead_tx.send(playhead);
                        let _ = events_tx.send(BackendEvent::StateChanged(state));
                    }
                    PROP_PAUSED_FOR_CACHE if prop.format == MPV_FORMAT_FLAG => {
                        // SAFETY: `MPV_FORMAT_FLAG` stores a `c_int`.
                        buffering = unsafe { *(prop.data as *const c_int) } != 0;
                        let state = if buffering {
                            PlaybackState::Buffering
                        } else if paused {
                            PlaybackState::Paused
                        } else {
                            PlaybackState::Playing
                        };
                        let _ = events_tx.send(BackendEvent::StateChanged(state));
                    }
                    PROP_TIME_POS if prop.format == MPV_FORMAT_DOUBLE => {
                        // SAFETY: `MPV_FORMAT_DOUBLE` stores an `f64`.
                        let secs = unsafe { *(prop.data as *const f64) };
                        if secs.is_finite() && secs >= 0.0 {
                            playhead.position_ms = (secs * 1_000.0) as u64;
                            playhead.updated_at_ms = now_epoch_ms();
                            let _ = playhead_tx.send(playhead);
                        }
                    }
                    PROP_DURATION if prop.format == MPV_FORMAT_DOUBLE => {
                        // SAFETY: `MPV_FORMAT_DOUBLE` stores an `f64`.
                        let secs = unsafe { *(prop.data as *const f64) };
                        if secs.is_finite() && secs >= 0.0 {
                            playhead.duration_ms = Some((secs * 1_000.0) as u64);
                            playhead.updated_at_ms = now_epoch_ms();
                            let _ = playhead_tx.send(playhead);
                        }
                    }
                    PROP_CACHE_DURATION if prop.format == MPV_FORMAT_DOUBLE => {
                        // SAFETY: `MPV_FORMAT_DOUBLE` stores an `f64`.
                        let secs = unsafe { *(prop.data as *const f64) };
                        if secs.is_finite() && secs >= 0.0 {
                            playhead.buffered_ms =
                                playhead.position_ms.saturating_add((secs * 1_000.0) as u64);
                            playhead.updated_at_ms = now_epoch_ms();
                            let _ = playhead_tx.send(playhead);
                        }
                    }
                    _ => {
                        if !prop.name.is_null() {
                            // SAFETY: Diagnostic ignore for unobserved property names.
                            let _ = unsafe { CStr::from_ptr(prop.name) };
                        }
                    }
                }
            }
            _ => {}
        }
    }
}

fn set_required_option(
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

fn set_optional_option(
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

fn run_command(api: &MpvApi, handle: SendMpvHandle, args: &[&str]) -> Result<(), CoreError> {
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
mod tests {
    use std::time::Duration;

    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use vehicoule_egress::{EgressClient, GrantToken, HostAllowlist};

    use super::*;

    /// Generates a valid 0.25s 16-bit mono 8 kHz PCM WAV in memory.
    fn synthetic_wav_250ms() -> Vec<u8> {
        let sample_rate: u32 = 8_000;
        let num_samples: u32 = sample_rate / 4;
        let data_len = num_samples * 2;
        let mut out = Vec::with_capacity(44 + data_len as usize);
        out.extend_from_slice(b"RIFF");
        out.extend_from_slice(&(36 + data_len).to_le_bytes());
        out.extend_from_slice(b"WAVE");
        out.extend_from_slice(b"fmt ");
        out.extend_from_slice(&16u32.to_le_bytes());
        out.extend_from_slice(&1u16.to_le_bytes()); // PCM
        out.extend_from_slice(&1u16.to_le_bytes()); // mono
        out.extend_from_slice(&sample_rate.to_le_bytes());
        out.extend_from_slice(&(sample_rate * 2).to_le_bytes());
        out.extend_from_slice(&2u16.to_le_bytes());
        out.extend_from_slice(&16u16.to_le_bytes());
        out.extend_from_slice(b"data");
        out.extend_from_slice(&data_len.to_le_bytes());
        for i in 0..num_samples {
            let sample = if (i / 10) % 2 == 0 { 1200i16 } else { -1200i16 };
            out.extend_from_slice(&sample.to_le_bytes());
        }
        out
    }

    async fn spawn_wav_server(payload: Vec<u8>) -> String {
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

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_enforces_protocol_whitelist_and_plays_via_egress_stream_cb() {
        let backend = match MpvPlaybackBackend::new(
            tokio::runtime::Handle::current(),
            MpvConfig { audio_null: true },
        ) {
            Ok(b) => b,
            Err(err) => {
                // On CI runners without libmpv installed (ubuntu-latest), skip cleanly.
                if std::env::var("LIBMPV_LGPL_DIR").is_ok() {
                    panic!("LIBMPV_LGPL_DIR is set but libmpv failed to init: {err}");
                }
                eprintln!("skipping live libmpv test (no libmpv on host): {err}");
                return;
            }
        };

        let mut events = backend.subscribe_events();
        let playhead = backend.playhead_watch();

        // 1. Raw http:// URL must be blocked by protocol_whitelist=vehicoule.
        let wav = synthetic_wav_250ms();
        let url = spawn_wav_server(wav.clone()).await;
        backend.load_uri_raw(&url).unwrap();
        let blocked_evt = tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                match events.recv().await {
                    Ok(BackendEvent::Error(_)) => return true,
                    Ok(_) => continue,
                    Err(_) => return false,
                }
            }
        })
        .await
        .expect("timed out waiting for raw http:// rejection");
        assert!(
            blocked_evt,
            "raw http:// must fail under protocol_whitelist=vehicoule"
        );

        // 2. Playing via PlaybackSource::RemoteStream (vehicoule:// + EgressRangeStream) succeeds!
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        backend
            .load(PlaybackSource::RemoteStream {
                plugin_id: "org.vehicoule.ytm".into(),
                url,
                egress,
                grant: GrantToken::new(),
                mime: "audio/wav".into(),
                content_length: Some(wav.len() as u64),
            })
            .unwrap();

        let mut saw_playing = false;
        let mut saw_ended = false;
        let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
        while tokio::time::Instant::now() < deadline && !saw_ended {
            match tokio::time::timeout(Duration::from_millis(500), events.recv()).await {
                Ok(Ok(BackendEvent::StateChanged(PlaybackState::Playing))) => saw_playing = true,
                Ok(Ok(BackendEvent::Ended)) => saw_ended = true,
                Ok(Ok(BackendEvent::Error(e))) => panic!("unexpected mpv error: {e}"),
                _ => {}
            }
        }
        assert!(saw_playing, "expected Playing state from libmpv");
        assert!(saw_ended, "expected Ended (EOF) event from libmpv");
        assert!(
            playhead.borrow().duration_ms.unwrap_or(0) >= 200,
            "expected observed duration >= 200ms, got {:?}",
            playhead.borrow().duration_ms
        );

        // 3. Loading a stream with a retired GrantToken fails cleanly with BackendEvent::Error.
        let retired = GrantToken::new();
        retired.retire();
        let egress2 =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        backend
            .load(PlaybackSource::RemoteStream {
                plugin_id: "org.vehicoule.ytm".into(),
                url: spawn_wav_server(wav.clone()).await,
                egress: egress2,
                grant: retired,
                mime: "audio/wav".into(),
                content_length: Some(wav.len() as u64),
            })
            .unwrap();
        let revoked_err = tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                match events.recv().await {
                    Ok(BackendEvent::Error(_)) => return true,
                    Ok(_) => continue,
                    Err(_) => return false,
                }
            }
        })
        .await
        .expect("timed out waiting for revoked stream error");
        assert!(revoked_err, "retired grant must fail in mpv_stream_cb");
    }
}
