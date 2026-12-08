//! Custom `vehicoule://` protocol for `libmpv` (`mpv_stream_cb_add_ro`) backed strictly
//! by `vehicoule-egress::EgressRangeStream` (remote) or authorized local files.
//!
//! Enforces `docs/PLAN.md` §4:
//! - Zero raw sockets or `file://` URLs opened by `libmpv`.
//! - Pins `ResourceIdentity` on initial open and verifies it on every seek reopen.
//! - Zero-fills output buffers on grant revocation or cancellation.

use std::collections::HashMap;
use std::ffi::{CStr, c_char, c_int, c_void};
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use vehicoule_core::{CoreError, PlaybackSource};
use vehicoule_egress::{
    CallCancel, EgressClient, EgressError, EgressRangeStream, GrantToken, ResourceIdentity,
};

use crate::ffi::{
    MPV_ERROR_GENERIC, MPV_ERROR_LOADING_FAILED, MPV_ERROR_SUCCESS, MPV_ERROR_UNSUPPORTED,
    MpvStreamCbInfo,
};

const STREAM_OPEN_TIMEOUT: Duration = Duration::from_secs(15);
const STREAM_READ_TIMEOUT: Duration = Duration::from_secs(20);

/// Shared terminal error channel connecting one registered `vehicoule://` source to its
/// `MpvPlaybackBackend` load so `libmpv` integer error codes or FFmpeg EOF truncation never
/// erase security/policy errors (`Revoked`, `IdentityMismatch`, `PolicyDenied`, etc.).
#[derive(Debug, Default)]
pub(crate) struct StreamOutcome {
    grant: Option<GrantToken>,
    failure: Mutex<Option<CoreError>>,
}

impl StreamOutcome {
    pub(crate) fn for_source(source: &PlaybackSource) -> Arc<Self> {
        let grant = match source {
            PlaybackSource::RemoteStream { grant, .. } => Some(grant.clone()),
            PlaybackSource::LocalFile { .. } => None,
        };
        Arc::new(Self {
            grant,
            failure: Mutex::new(None),
        })
    }

    pub(crate) fn record_error(&self, err: &StreamCbError) {
        let Some(core_err) = err.to_terminal_core_error() else {
            return;
        };
        let mut slot = self
            .failure
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if slot.is_none() || matches!(core_err, CoreError::Revoked) {
            *slot = Some(core_err);
        }
    }

    pub(crate) fn terminal_error(&self) -> Option<CoreError> {
        if self.grant.as_ref().is_some_and(GrantToken::is_revoked) {
            return Some(CoreError::Revoked);
        }
        self.failure
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }
}

struct RegisteredSource {
    source: PlaybackSource,
    outcome: Arc<StreamOutcome>,
}

struct RegistryState {
    sources: HashMap<String, RegisteredSource>,
    in_flight_cancels: Vec<CallCancel>,
    cancelled: bool,
}

/// Registry mapping opaque `vehicoule://<token>` URIs to policy-checked stream sources.
pub struct StreamRegistry {
    tokio: tokio::runtime::Handle,
    next_id: AtomicU64,
    state: Mutex<RegistryState>,
}

impl StreamRegistry {
    pub fn new(tokio: tokio::runtime::Handle) -> Arc<Self> {
        Arc::new(Self {
            tokio,
            next_id: AtomicU64::new(1),
            state: Mutex::new(RegistryState {
                sources: HashMap::new(),
                in_flight_cancels: Vec::new(),
                cancelled: false,
            }),
        })
    }

    /// Registers a [`PlaybackSource`] and returns its opaque `vehicoule://<token>` URI.
    pub fn register(&self, source: PlaybackSource) -> String {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let token = format!("stream-{id}");
        let outcome = StreamOutcome::for_source(&source);
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if !state.cancelled {
            state
                .sources
                .insert(token.clone(), RegisteredSource { source, outcome });
        }
        format!("vehicoule://{token}")
    }

    /// Replaces any previously un-opened URI tokens and cancels superseded in-flight opens/reads
    /// so rapid `load()` calls never leak entries or block behind a stalled `mpv_open_ro_cb`.
    pub fn register_replacing(&self, source: PlaybackSource) -> String {
        self.register_replacing_with_outcome(source).0
    }

    pub(crate) fn register_replacing_with_outcome(
        &self,
        source: PlaybackSource,
    ) -> (String, Arc<StreamOutcome>) {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let token = format!("stream-{id}");
        let outcome = StreamOutcome::for_source(&source);
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        state.sources.clear();
        for c in state.in_flight_cancels.drain(..) {
            c.cancel();
        }
        if !state.cancelled {
            state.sources.insert(
                token.clone(),
                RegisteredSource {
                    source,
                    outcome: Arc::clone(&outcome),
                },
            );
        }
        (format!("vehicoule://{token}"), outcome)
    }

    /// Clears pending sources and cancels all currently in-flight opens/reads without
    /// permanently closing the registry (used by `MpvPlaybackBackend::stop()`).
    pub fn cancel_in_flight(&self) {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        state.sources.clear();
        for c in state.in_flight_cancels.drain(..) {
            c.cancel();
        }
    }

    /// Removes a previously registered URI (e.g. if `loadfile` failed before `open_cb`).
    pub fn remove_uri(&self, uri: &str) {
        if let Some(token) = uri.strip_prefix("vehicoule://") {
            let mut state = self
                .state
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            state.sources.remove(token);
        }
    }

    /// Atomically marks the registry cancelled, clears pending sources, and cancels all
    /// in-flight opens and active stream reads (called during `Drop` or cancellation).
    pub fn cancel_all(&self) {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        state.cancelled = true;
        state.sources.clear();
        for c in state.in_flight_cancels.drain(..) {
            c.cancel();
        }
    }

    fn take_source_and_track_cancel(
        &self,
        uri: &str,
    ) -> Result<(PlaybackSource, Arc<StreamOutcome>, CallCancel), StreamCbError> {
        let token = uri
            .strip_prefix("vehicoule://")
            .ok_or(StreamCbError::NotFound)?;
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if state.cancelled {
            return Err(StreamCbError::Cancelled);
        }
        let reg = state.sources.remove(token).ok_or(StreamCbError::NotFound)?;
        let cancel = CallCancel::new();
        state.in_flight_cancels.retain(|c| !c.is_cancelled());
        state.in_flight_cancels.push(cancel.clone());
        Ok((reg.source, reg.outcome, cancel))
    }
}

/// Typed internal error for [`VehicouleStream`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StreamCbError {
    NotFound,
    Revoked,
    Cancelled,
    IdentityMismatch,
    Egress(EgressError),
    Unsupported,
    Io(String),
}

impl StreamCbError {
    pub(crate) fn to_terminal_core_error(&self) -> Option<CoreError> {
        match self {
            Self::Revoked => Some(CoreError::Revoked),
            Self::IdentityMismatch => Some(CoreError::Egress(EgressError::IdentityMismatch)),
            Self::Egress(err) => match err {
                EgressError::Revoked => Some(CoreError::Revoked),
                EgressError::PolicyDenied(_)
                | EgressError::TooManyRedirects
                | EgressError::ResponseTooLarge { .. }
                | EgressError::IdentityMismatch => Some(CoreError::Egress(err.clone())),
                _ => None,
            },
            Self::NotFound | Self::Cancelled | Self::Unsupported | Self::Io(_) => None,
        }
    }
}

impl From<EgressError> for StreamCbError {
    fn from(err: EgressError) -> Self {
        match err {
            EgressError::Revoked => Self::Revoked,
            EgressError::Cancelled => Self::Cancelled,
            EgressError::IdentityMismatch => Self::IdentityMismatch,
            other => Self::Egress(other),
        }
    }
}

enum StreamInner {
    Remote {
        tokio: tokio::runtime::Handle,
        url: String,
        egress: EgressClient,
        grant: GrantToken,
        stream: Box<EgressRangeStream>,
        pinned_identity: ResourceIdentity,
        pending: Vec<u8>,
        pending_offset: usize,
        pos: u64,
        total_len: Option<u64>,
    },
    Local {
        file: File,
        pos: u64,
        total_len: u64,
    },
}

/// Active stream backing one `mpv_stream_cb` cookie.
pub struct VehicouleStream {
    inner: StreamInner,
    outcome: Arc<StreamOutcome>,
    cancel: CallCancel,
}

impl VehicouleStream {
    /// Opens a registered `vehicoule://<token>` stream from `registry`.
    pub fn open(uri: &str, registry: &StreamRegistry) -> Result<Self, StreamCbError> {
        let (source, outcome, cancel) = registry.take_source_and_track_cancel(uri)?;
        let res = Self::open_registered(source, Arc::clone(&outcome), cancel, &registry.tokio);
        if let Err(ref err) = res {
            outcome.record_error(err);
        }
        res
    }

    fn open_registered(
        source: PlaybackSource,
        outcome: Arc<StreamOutcome>,
        cancel: CallCancel,
        tokio: &tokio::runtime::Handle,
    ) -> Result<Self, StreamCbError> {
        match source {
            PlaybackSource::RemoteStream {
                url,
                egress,
                grant,
                content_length,
                ..
            } => {
                if grant.is_revoked() {
                    return Err(StreamCbError::Revoked);
                }
                let stream = tokio.block_on(egress.open_range(
                    &url,
                    0,
                    None,
                    STREAM_OPEN_TIMEOUT,
                    grant.clone(),
                    cancel.clone(),
                ))?;
                let pinned_identity = stream.identity.clone();
                let total_len = pinned_identity.total_len.or(content_length);
                Ok(Self {
                    inner: StreamInner::Remote {
                        tokio: tokio.clone(),
                        url,
                        egress,
                        grant,
                        stream: Box::new(stream),
                        pinned_identity,
                        pending: Vec::new(),
                        pending_offset: 0,
                        pos: 0,
                        total_len,
                    },
                    outcome,
                    cancel,
                })
            }
            PlaybackSource::LocalFile { path, allowed_root } => {
                let canonical = validate_local_file(&path, allowed_root.as_deref())
                    .map_err(|e| StreamCbError::Io(e.to_string()))?;
                let file = File::open(&canonical).map_err(|e| StreamCbError::Io(e.to_string()))?;
                let total_len = file
                    .metadata()
                    .map_err(|e| StreamCbError::Io(e.to_string()))?
                    .len();
                Ok(Self {
                    inner: StreamInner::Local {
                        file,
                        pos: 0,
                        total_len,
                    },
                    outcome,
                    cancel,
                })
            }
        }
    }

    /// Reads bytes into `dst` (returning `0` on EOF).
    /// Always checks revocation before and after reading, zero-filling `dst` on revocation/cancel.
    pub fn read(&mut self, dst: &mut [u8]) -> Result<usize, StreamCbError> {
        let res = self.read_inner(dst);
        if let Err(ref err) = res {
            self.outcome.record_error(err);
        }
        res
    }

    fn read_inner(&mut self, dst: &mut [u8]) -> Result<usize, StreamCbError> {
        if dst.is_empty() {
            return Ok(0);
        }
        if self.cancel.is_cancelled() {
            dst.fill(0);
            return Err(StreamCbError::Cancelled);
        }

        match &mut self.inner {
            StreamInner::Remote {
                tokio,
                grant,
                stream,
                pending,
                pending_offset,
                pos,
                ..
            } => {
                if grant.is_revoked() {
                    zero_and_clear(pending, pending_offset);
                    dst.fill(0);
                    return Err(StreamCbError::Revoked);
                }

                while *pending_offset >= pending.len() {
                    zero_and_clear(pending, pending_offset);
                    match tokio.block_on(stream.read_chunk(STREAM_READ_TIMEOUT)) {
                        Ok(Some(chunk)) => {
                            if !chunk.is_empty() {
                                *pending = chunk;
                            }
                        }
                        Ok(None) => {
                            if grant.is_revoked() {
                                dst.fill(0);
                                return Err(StreamCbError::Revoked);
                            }
                            return Ok(0);
                        }
                        Err(err) => {
                            dst.fill(0);
                            return Err(StreamCbError::from(err));
                        }
                    }
                }

                let available = pending.len() - *pending_offset;
                let n = available.min(dst.len());
                dst[..n].copy_from_slice(&pending[*pending_offset..*pending_offset + n]);

                // Post-read revocation/cancellation check + mandatory zero-fill (`docs/PLAN.md` §4).
                if grant.is_revoked() {
                    dst[..n].fill(0);
                    zero_and_clear(pending, pending_offset);
                    return Err(StreamCbError::Revoked);
                }
                if self.cancel.is_cancelled() {
                    dst[..n].fill(0);
                    zero_and_clear(pending, pending_offset);
                    return Err(StreamCbError::Cancelled);
                }

                *pending_offset += n;
                if *pending_offset >= pending.len() {
                    zero_and_clear(pending, pending_offset);
                }
                *pos = pos.saturating_add(n as u64);
                Ok(n)
            }
            StreamInner::Local { file, pos, .. } => {
                let n = file
                    .read(dst)
                    .map_err(|e| StreamCbError::Io(e.to_string()))?;
                if self.cancel.is_cancelled() {
                    dst[..n].fill(0);
                    return Err(StreamCbError::Cancelled);
                }
                *pos = pos.saturating_add(n as u64);
                Ok(n)
            }
        }
    }

    /// Seeks to `offset`. Fast no-op when `offset == current_pos` (handles libmpv's initial
    /// `seek(0)` without reopening HTTP). Enforces `ResourceIdentity` on every remote reopen
    /// and preserves buffered state if the seek fails.
    pub fn seek(&mut self, offset: u64) -> Result<u64, StreamCbError> {
        let res = self.seek_inner(offset);
        if let Err(ref err) = res {
            self.outcome.record_error(err);
        }
        res
    }

    fn seek_inner(&mut self, offset: u64) -> Result<u64, StreamCbError> {
        if self.cancel.is_cancelled() {
            return Err(StreamCbError::Cancelled);
        }

        match &mut self.inner {
            StreamInner::Remote {
                tokio,
                url,
                egress,
                grant,
                stream,
                pinned_identity,
                pending,
                pending_offset,
                pos,
                ..
            } => {
                if grant.is_revoked() {
                    zero_and_clear(pending, pending_offset);
                    return Err(StreamCbError::Revoked);
                }
                if offset == *pos {
                    return Ok(offset);
                }

                let reopened = tokio.block_on(egress.open_range(
                    url,
                    offset,
                    Some(pinned_identity),
                    STREAM_OPEN_TIMEOUT,
                    grant.clone(),
                    self.cancel.clone(),
                ))?;
                // Server must honor Range (206) for non-zero seeks.
                if offset > 0 && reopened.status != 206 {
                    return Err(StreamCbError::Unsupported);
                }
                // Only discard buffered bytes once the new stream is validated.
                zero_and_clear(pending, pending_offset);
                **stream = reopened;
                *pos = offset;
                Ok(offset)
            }
            StreamInner::Local { file, pos, .. } => {
                if offset == *pos {
                    return Ok(offset);
                }
                let new_pos = file
                    .seek(SeekFrom::Start(offset))
                    .map_err(|e| StreamCbError::Io(e.to_string()))?;
                *pos = new_pos;
                Ok(new_pos)
            }
        }
    }

    /// Returns total stream length in bytes if known.
    pub fn size(&self) -> Option<u64> {
        match &self.inner {
            StreamInner::Remote { total_len, .. } => *total_len,
            StreamInner::Local { total_len, .. } => Some(*total_len),
        }
    }

    /// Lock-free cancellation invoked by libmpv's `cancel_fn` from another thread.
    pub fn cancel(&self) {
        self.cancel.cancel();
    }
}

fn zero_and_clear(pending: &mut Vec<u8>, offset: &mut usize) {
    pending.fill(0);
    pending.clear();
    *offset = 0;
}

fn validate_local_file(
    path: &std::path::Path,
    allowed_root: Option<&std::path::Path>,
) -> Result<PathBuf, CoreError> {
    let canonical = std::fs::canonicalize(path)
        .map_err(|e| CoreError::Playback(format!("local file canonicalize failed: {e}")))?;
    if !canonical.is_file() {
        return Err(CoreError::Playback(
            "local path is not a regular file".into(),
        ));
    }
    if let Some(root) = allowed_root {
        let canonical_root = std::fs::canonicalize(root)
            .map_err(|e| CoreError::Playback(format!("allowed root canonicalize failed: {e}")))?;
        if !canonical.starts_with(&canonical_root) {
            return Err(CoreError::Playback(
                "local file outside authorized folder".into(),
            ));
        }
    }
    Ok(canonical)
}

/// Per-stream cookie passed to libmpv callbacks. Holds `cancel` outside the stream mutex
/// so `mpv_cancel_cb` never blocks on an in-flight `read_cb` / `seek_cb`.
struct StreamCookie {
    cancel: CallCancel,
    stream: Mutex<VehicouleStream>,
}

/// `mpv_stream_cb_open_ro_fn` trampoline.
///
/// # Safety
/// `user_data` must be a valid `*const StreamRegistry` kept alive until `mpv_terminate_destroy`
/// returns. `uri` must be a valid NUL-terminated C string and `info` a valid writable pointer.
pub unsafe extern "C" fn mpv_open_ro_cb(
    user_data: *mut c_void,
    uri: *mut c_char,
    info: *mut MpvStreamCbInfo,
) -> c_int {
    let res = catch_unwind(AssertUnwindSafe(|| {
        if user_data.is_null() || uri.is_null() || info.is_null() {
            return MPV_ERROR_LOADING_FAILED;
        }
        // SAFETY: Caller guarantees `user_data` points to `StreamRegistry` and `uri` is NUL-terminated.
        let registry = unsafe { &*(user_data as *const StreamRegistry) };
        let Ok(uri_str) = (unsafe { CStr::from_ptr(uri) }).to_str() else {
            return MPV_ERROR_LOADING_FAILED;
        };
        let Ok(stream) = VehicouleStream::open(uri_str, registry) else {
            return MPV_ERROR_LOADING_FAILED;
        };
        let cookie = Box::new(StreamCookie {
            cancel: stream.cancel.clone(),
            stream: Mutex::new(stream),
        });
        // SAFETY: `info` is valid for writes during `open_ro_cb` per `mpv/stream_cb.h`.
        unsafe {
            (*info).cookie = Box::into_raw(cookie) as *mut c_void;
            (*info).read_fn = Some(mpv_read_cb);
            (*info).seek_fn = Some(mpv_seek_cb);
            (*info).size_fn = Some(mpv_size_cb);
            (*info).close_fn = Some(mpv_close_cb);
            (*info).cancel_fn = Some(mpv_cancel_cb);
        }
        MPV_ERROR_SUCCESS
    }));
    res.unwrap_or(MPV_ERROR_LOADING_FAILED)
}

unsafe extern "C" fn mpv_read_cb(cookie: *mut c_void, buf: *mut c_char, nbytes: u64) -> i64 {
    let res = catch_unwind(AssertUnwindSafe(|| {
        if cookie.is_null() || buf.is_null() {
            return -1;
        }
        let len = (nbytes as usize).min(isize::MAX as usize);
        // SAFETY: `cookie` was allocated by `Box::into_raw` in `mpv_open_ro_cb` and stays alive
        // until `mpv_close_cb`. `buf` is valid for `len` writable bytes per `mpv/stream_cb.h`.
        let handle = unsafe { &*(cookie as *const StreamCookie) };
        let dst = unsafe { std::slice::from_raw_parts_mut(buf as *mut u8, len) };
        let mut guard = handle
            .stream
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        match guard.read(dst) {
            Ok(n) => n as i64,
            Err(_) => {
                dst.fill(0);
                -1
            }
        }
    }));
    res.unwrap_or(-1)
}

unsafe extern "C" fn mpv_seek_cb(cookie: *mut c_void, offset: i64) -> i64 {
    let res = catch_unwind(AssertUnwindSafe(|| {
        if cookie.is_null() || offset < 0 {
            return i64::from(MPV_ERROR_GENERIC);
        }
        // SAFETY: `cookie` is a live `StreamCookie` until `mpv_close_cb`.
        let handle = unsafe { &*(cookie as *const StreamCookie) };
        let mut guard = handle
            .stream
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        match guard.seek(offset as u64) {
            Ok(pos) => i64::try_from(pos).unwrap_or(i64::from(MPV_ERROR_GENERIC)),
            Err(StreamCbError::Unsupported) => i64::from(MPV_ERROR_UNSUPPORTED),
            Err(_) => i64::from(MPV_ERROR_GENERIC),
        }
    }));
    res.unwrap_or(i64::from(MPV_ERROR_GENERIC))
}

unsafe extern "C" fn mpv_size_cb(cookie: *mut c_void) -> i64 {
    let res = catch_unwind(AssertUnwindSafe(|| {
        if cookie.is_null() {
            return i64::from(MPV_ERROR_UNSUPPORTED);
        }
        // SAFETY: `cookie` is a live `StreamCookie` until `mpv_close_cb`.
        let handle = unsafe { &*(cookie as *const StreamCookie) };
        let guard = handle
            .stream
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        guard
            .size()
            .and_then(|s| i64::try_from(s).ok())
            .unwrap_or(i64::from(MPV_ERROR_UNSUPPORTED))
    }));
    res.unwrap_or(i64::from(MPV_ERROR_UNSUPPORTED))
}

unsafe extern "C" fn mpv_cancel_cb(cookie: *mut c_void) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if cookie.is_null() {
            return;
        }
        // SAFETY: `cookie` is live until `mpv_close_cb`; `cancel` is lock-free atomic.
        let handle = unsafe { &*(cookie as *const StreamCookie) };
        handle.cancel.cancel();
    }));
}

unsafe extern "C" fn mpv_close_cb(cookie: *mut c_void) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if cookie.is_null() {
            return;
        }
        // SAFETY: Reclaims the `Box<StreamCookie>` allocated in `mpv_open_ro_cb`.
        let boxed = unsafe { Box::from_raw(cookie as *mut StreamCookie) };
        boxed.cancel.cancel();
        drop(boxed);
    }));
}

#[cfg(test)]
mod tests {
    use std::ffi::CString;
    use std::sync::atomic::{AtomicUsize, Ordering};

    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use vehicoule_egress::HostAllowlist;

    use super::*;

    async fn spawn_range_server(
        payload: Vec<u8>,
        etags: Vec<&'static str>,
    ) -> (String, Arc<AtomicUsize>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_bg = hits.clone();
        tokio::spawn(async move {
            for etag in etags {
                let Ok((mut sock, _)) = listener.accept().await else {
                    break;
                };
                hits_bg.fetch_add(1, Ordering::SeqCst);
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
                    "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {start}-{end}/{}\r\nETag: \"{etag}\"\r\nContent-Length: {}\r\n\r\n",
                    payload.len(),
                    slice.len()
                );
                let _ = sock.write_all(resp.as_bytes()).await;
                let _ = sock.write_all(slice).await;
                let _ = sock.shutdown().await;
            }
        });
        (format!("http://{addr}/stream.wav"), hits)
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn remote_stream_initial_seek0_is_noop() {
        let payload = b"0123456789ABCDEF".to_vec();
        let (url, hits) = spawn_range_server(payload.clone(), vec!["v1"]).await;
        let registry = StreamRegistry::new(tokio::runtime::Handle::current());
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let uri = registry.register(PlaybackSource::RemoteStream {
            plugin_id: "org.vehicoule.ytm".into(),
            url,
            egress,
            grant: GrantToken::new(),
            mime: "audio/wav".into(),
            content_length: Some(payload.len() as u64),
        });

        let reg = registry.clone();
        tokio::task::spawn_blocking(move || {
            let mut stream = VehicouleStream::open(&uri, &reg).unwrap();
            assert_eq!(stream.size(), Some(payload.len() as u64));
            assert_eq!(hits.load(Ordering::SeqCst), 1);
            assert_eq!(stream.seek(0).unwrap(), 0);
            assert_eq!(
                hits.load(Ordering::SeqCst),
                1,
                "seek(0) after open must not reopen HTTP"
            );
        })
        .await
        .unwrap();
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn remote_stream_seek_enforces_resource_identity_and_preserves_state_on_failure() {
        let payload = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".to_vec();
        let (url, hits) = spawn_range_server(payload.clone(), vec!["v1", "v1", "v2-spliced"]).await;
        let registry = StreamRegistry::new(tokio::runtime::Handle::current());
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let uri = registry.register(PlaybackSource::RemoteStream {
            plugin_id: "org.vehicoule.ytm".into(),
            url,
            egress,
            grant: GrantToken::new(),
            mime: "audio/wav".into(),
            content_length: Some(payload.len() as u64),
        });

        let reg = registry.clone();
        tokio::task::spawn_blocking(move || {
            let mut stream = VehicouleStream::open(&uri, &reg).unwrap();
            let mut buf = [0u8; 6];
            assert_eq!(stream.read(&mut buf).unwrap(), 6);
            assert_eq!(&buf, b"012345");

            // Seek to offset 10 with matching ETag succeeds.
            assert_eq!(stream.seek(10).unwrap(), 10);
            assert_eq!(hits.load(Ordering::SeqCst), 2);
            assert_eq!(stream.read(&mut buf).unwrap(), 6);
            assert_eq!(&buf, b"ABCDEF");

            // Seek to offset 20 when ETag rotates fails with IdentityMismatch AND preserves buffered state.
            assert_eq!(stream.seek(20), Err(StreamCbError::IdentityMismatch));
            assert_eq!(stream.read(&mut buf).unwrap(), 6);
            assert_eq!(&buf, b"GHIJKL");
        })
        .await
        .unwrap();
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn remote_stream_cancel_cb_aborts_blocked_read_via_call_cancel() {
        // Server accepts the Range request, sends headers, then stalls before sending body bytes.
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (stalled_tx, stalled_rx) = tokio::sync::oneshot::channel::<()>();
        let (release_tx, release_rx) = tokio::sync::oneshot::channel::<()>();
        tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut req_buf = [0u8; 1024];
                let _ = sock.read(&mut req_buf).await;
                let resp = "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-99/100\r\nContent-Length: 100\r\n\r\n";
                let _ = sock.write_all(resp.as_bytes()).await;
                let _ = stalled_tx.send(());
                let _ = release_rx.await;
            }
        });

        let registry = StreamRegistry::new(tokio::runtime::Handle::current());
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let uri = registry.register(PlaybackSource::RemoteStream {
            plugin_id: "org.vehicoule.ytm".into(),
            url: format!("http://{addr}/stalled.wav"),
            egress,
            grant: GrantToken::new(),
            mime: "audio/wav".into(),
            content_length: Some(100),
        });

        let reg_open = registry.clone();
        let (cookie_addr, read_fn, cancel_fn, close_fn) = tokio::task::spawn_blocking(move || {
            let c_uri = CString::new(uri).unwrap();
            let mut info = MpvStreamCbInfo {
                cookie: std::ptr::null_mut(),
                read_fn: None,
                seek_fn: None,
                size_fn: None,
                close_fn: None,
                cancel_fn: None,
            };
            let reg_ptr = Arc::as_ptr(&reg_open) as *mut c_void;
            // SAFETY: Runs off Tokio worker thread (matching libmpv's demuxer thread).
            let rc = unsafe { mpv_open_ro_cb(reg_ptr, c_uri.as_ptr() as *mut c_char, &mut info) };
            assert_eq!(rc, MPV_ERROR_SUCCESS);
            (
                info.cookie as usize,
                info.read_fn.unwrap(),
                info.cancel_fn.unwrap(),
                info.close_fn.unwrap(),
            )
        })
        .await
        .unwrap();

        tokio::time::timeout(Duration::from_secs(2), stalled_rx)
            .await
            .expect("mock server must stall after sending headers")
            .unwrap();

        let (read_entered_tx, read_entered_rx) = tokio::sync::oneshot::channel::<()>();
        let read_task = tokio::task::spawn_blocking(move || {
            let mut out = [0x77u8; 16];
            let _ = read_entered_tx.send(());
            // SAFETY: Valid cookie and writable buffer.
            let n = unsafe {
                read_fn(
                    cookie_addr as *mut c_void,
                    out.as_mut_ptr() as *mut c_char,
                    16,
                )
            };
            (n, out)
        });

        tokio::time::timeout(Duration::from_secs(2), read_entered_rx)
            .await
            .expect("blocking reader task must start")
            .unwrap();
        // Wait until `mpv_read_cb` has acquired the stream mutex and entered the blocked read.
        tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                // SAFETY: `cookie_addr` points to a live `StreamCookie` until `close_fn` below.
                let locked_by_reader = matches!(
                    unsafe { &*(cookie_addr as *const StreamCookie) }
                        .stream
                        .try_lock(),
                    Err(std::sync::TryLockError::WouldBlock)
                );
                if locked_by_reader {
                    break;
                }
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("read_cb must acquire stream lock and block on stalled body");

        // Invoke cancel_fn from another thread while read_cb is blocked on network I/O.
        // SAFETY: `cancel_fn` is lock-free and safe to call concurrently with `read_fn`.
        unsafe { cancel_fn(cookie_addr as *mut c_void) };

        let (n, out) = tokio::time::timeout(Duration::from_secs(2), read_task)
            .await
            .expect("cancel_fn must unblock read_cb immediately")
            .unwrap();
        assert_eq!(n, -1);
        assert_eq!(out, [0u8; 16], "cancelled C buffer must be zero-filled");

        // SAFETY: Close cookie after read_task has completed.
        unsafe { close_fn(cookie_addr as *mut c_void) };
        let _ = release_tx.send(());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn remote_stream_grant_revocation_zero_fills_c_buffer() {
        let payload = b"SECRET_AUDIO_BYTES_123456".to_vec();
        let (url, _) = spawn_range_server(payload.clone(), vec!["v1"]).await;
        let registry = StreamRegistry::new(tokio::runtime::Handle::current());
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let grant = GrantToken::new();
        let uri = registry.register(PlaybackSource::RemoteStream {
            plugin_id: "org.vehicoule.ytm".into(),
            url,
            egress,
            grant: grant.clone(),
            mime: "audio/wav".into(),
            content_length: Some(payload.len() as u64),
        });

        let reg_open = registry.clone();
        tokio::task::spawn_blocking(move || {
            let c_uri = CString::new(uri).unwrap();
            let mut info = MpvStreamCbInfo {
                cookie: std::ptr::null_mut(),
                read_fn: None,
                seek_fn: None,
                size_fn: None,
                close_fn: None,
                cancel_fn: None,
            };
            let reg_ptr = Arc::as_ptr(&reg_open) as *mut c_void;
            // SAFETY: Valid registry pointer and writable `MpvStreamCbInfo`, off Tokio worker.
            let rc = unsafe { mpv_open_ro_cb(reg_ptr, c_uri.as_ptr() as *mut c_char, &mut info) };
            assert_eq!(rc, MPV_ERROR_SUCCESS);
            let cookie_addr = info.cookie as usize;
            let read_fn = info.read_fn.unwrap();
            let close_fn = info.close_fn.unwrap();

            let mut buf = [0xAAu8; 8];
            // SAFETY: Valid cookie and buffer.
            let first = unsafe {
                read_fn(
                    cookie_addr as *mut c_void,
                    buf.as_mut_ptr() as *mut c_char,
                    8,
                )
            };
            assert_eq!(first, 8);
            assert_eq!(&buf, b"SECRET_A");

            // Retire grant mid-stream -> subsequent C read returns -1 and zero-fills `buf`.
            grant.retire();
            buf.fill(0xCC);
            // SAFETY: Valid cookie and buffer.
            let after = unsafe {
                read_fn(
                    cookie_addr as *mut c_void,
                    buf.as_mut_ptr() as *mut c_char,
                    8,
                )
            };
            assert_eq!(after, -1);
            assert_eq!(buf, [0u8; 8]);

            // SAFETY: Reclaim cookie.
            unsafe { close_fn(cookie_addr as *mut c_void) };
        })
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn local_file_allows_authorized_file_and_rejects_unregistered_file_uri_traversal_and_symlink_escape()
     {
        let base =
            std::env::temp_dir().join(format!("vehicoule-local-allowlist-{}", std::process::id()));
        let allowed = base.join("downloads");
        let outside = base.join("outside.wav");
        let inside = allowed.join("ok.wav");
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(&allowed).unwrap();
        std::fs::write(&outside, b"secret").unwrap();
        std::fs::write(&inside, b"authorized-audio").unwrap();

        let registry = StreamRegistry::new(tokio::runtime::Handle::current());

        // 1. Authorized downloaded file inside `allowed` succeeds through `vehicoule://`.
        let ok_uri = registry.register(PlaybackSource::LocalFile {
            path: inside.clone(),
            allowed_root: Some(allowed.clone()),
        });
        let mut ok_stream = VehicouleStream::open(&ok_uri, &registry).unwrap();
        let mut out = [0u8; 16];
        assert_eq!(ok_stream.read(&mut out).unwrap(), 16);
        assert_eq!(&out, b"authorized-audio");

        // 2. `file://` URI and unregistered `vehicoule://` token are rejected.
        assert_eq!(
            VehicouleStream::open(&format!("file://{}", inside.display()), &registry).err(),
            Some(StreamCbError::NotFound)
        );
        assert_eq!(
            VehicouleStream::open("vehicoule://unregistered-token", &registry).err(),
            Some(StreamCbError::NotFound)
        );

        // 3. `../` path traversal escaping `allowed` is rejected.
        let traversal = allowed.join("..").join("outside.wav");
        let trav_uri = registry.register(PlaybackSource::LocalFile {
            path: traversal,
            allowed_root: Some(allowed.clone()),
        });
        assert!(matches!(
            VehicouleStream::open(&trav_uri, &registry),
            Err(StreamCbError::Io(_))
        ));

        // 4. Symlink inside `allowed` pointing outside `allowed` is rejected after canonicalization.
        #[cfg(unix)]
        {
            let link_path = allowed.join("escape.wav");
            std::os::unix::fs::symlink(&outside, &link_path).unwrap();
            let link_uri = registry.register(PlaybackSource::LocalFile {
                path: link_path,
                allowed_root: Some(allowed.clone()),
            });
            assert!(matches!(
                VehicouleStream::open(&link_uri, &registry),
                Err(StreamCbError::Io(_))
            ));
        }

        let _ = std::fs::remove_dir_all(&base);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn cancel_in_flight_aborts_stalled_open_without_poisoning_registry() {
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

        let registry = StreamRegistry::new(tokio::runtime::Handle::current());
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let (uri, outcome) =
            registry.register_replacing_with_outcome(PlaybackSource::RemoteStream {
                plugin_id: "org.vehicoule.ytm".into(),
                url: format!("http://{stall_addr}/stall.wav"),
                egress: egress.clone(),
                grant: GrantToken::new(),
                mime: "audio/wav".into(),
                content_length: None,
            });

        let reg_open = registry.clone();
        let open_task = tokio::task::spawn_blocking(move || VehicouleStream::open(&uri, &reg_open));

        tokio::time::timeout(Duration::from_secs(2), accepted_rx)
            .await
            .expect("open must connect to stalled server")
            .unwrap();

        registry.cancel_in_flight();

        let open_err = tokio::time::timeout(Duration::from_secs(2), open_task)
            .await
            .expect("cancel_in_flight must abort stalled open immediately")
            .unwrap()
            .err();
        assert_eq!(open_err, Some(StreamCbError::Cancelled));
        assert!(
            outcome.terminal_error().is_none(),
            "intentional cancel_in_flight should not record a terminal security error"
        );

        // Registry must still accept new registrations and open cleanly afterwards.
        let payload = b"REUSABLE_STREAM".to_vec();
        let (ok_url, _) = spawn_range_server(payload.clone(), vec!["ok"]).await;
        let next_uri = registry.register_replacing(PlaybackSource::RemoteStream {
            plugin_id: "org.vehicoule.ytm".into(),
            url: ok_url,
            egress,
            grant: GrantToken::new(),
            mime: "audio/wav".into(),
            content_length: Some(payload.len() as u64),
        });
        let reg_next = registry.clone();
        let read_bytes = tokio::task::spawn_blocking(move || {
            let mut stream = VehicouleStream::open(&next_uri, &reg_next).unwrap();
            let mut buf = vec![0u8; payload.len()];
            let n = stream.read(&mut buf).unwrap();
            buf.truncate(n);
            buf
        })
        .await
        .unwrap();
        assert_eq!(read_bytes, b"REUSABLE_STREAM");
    }
}
