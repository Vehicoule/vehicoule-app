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

/// Registry mapping opaque `vehicoule://<token>` URIs to policy-checked stream sources.
pub struct StreamRegistry {
    tokio: tokio::runtime::Handle,
    next_id: AtomicU64,
    sources: Mutex<HashMap<String, PlaybackSource>>,
}

impl StreamRegistry {
    pub fn new(tokio: tokio::runtime::Handle) -> Arc<Self> {
        Arc::new(Self {
            tokio,
            next_id: AtomicU64::new(1),
            sources: Mutex::new(HashMap::new()),
        })
    }

    /// Registers a [`PlaybackSource`] and returns its opaque `vehicoule://<token>` URI.
    pub fn register(&self, source: PlaybackSource) -> String {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let token = format!("stream-{id}");
        let mut map = self
            .sources
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        map.insert(token.clone(), source);
        format!("vehicoule://{token}")
    }

    /// Removes a previously registered URI (e.g. if `loadfile` failed before `open_cb`).
    pub fn remove_uri(&self, uri: &str) {
        if let Some(token) = uri.strip_prefix("vehicoule://") {
            let mut map = self
                .sources
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            map.remove(token);
        }
    }

    fn take_source(&self, uri: &str) -> Option<PlaybackSource> {
        let token = uri.strip_prefix("vehicoule://")?;
        let mut map = self
            .sources
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        map.remove(token)
    }
}

/// Typed internal error for [`VehicouleStream`].
#[derive(Debug, PartialEq, Eq)]
pub enum StreamCbError {
    NotFound,
    Revoked,
    Cancelled,
    IdentityMismatch,
    Unsupported,
    Io(String),
}

impl From<EgressError> for StreamCbError {
    fn from(err: EgressError) -> Self {
        match err {
            EgressError::Revoked => Self::Revoked,
            EgressError::Cancelled => Self::Cancelled,
            EgressError::IdentityMismatch => Self::IdentityMismatch,
            other => Self::Io(other.to_string()),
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
    cancel: CallCancel,
}

impl VehicouleStream {
    /// Opens a registered `vehicoule://<token>` stream from `registry`.
    pub fn open(uri: &str, registry: &StreamRegistry) -> Result<Self, StreamCbError> {
        let source = registry.take_source(uri).ok_or(StreamCbError::NotFound)?;
        let cancel = CallCancel::new();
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
                let stream = registry.tokio.block_on(egress.open_range(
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
                        tokio: registry.tokio.clone(),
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
                    cancel,
                })
            }
        }
    }

    /// Reads bytes into `dst` (returning `0` on EOF).
    /// Always checks revocation before and after reading, zero-filling `dst` on revocation/cancel.
    pub fn read(&mut self, dst: &mut [u8]) -> Result<usize, StreamCbError> {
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
                    pending.fill(0);
                    pending.clear();
                    *pending_offset = 0;
                    dst.fill(0);
                    return Err(StreamCbError::Revoked);
                }

                while *pending_offset >= pending.len() {
                    pending.fill(0);
                    pending.clear();
                    *pending_offset = 0;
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
                    pending.fill(0);
                    pending.clear();
                    *pending_offset = 0;
                    return Err(StreamCbError::Revoked);
                }
                if self.cancel.is_cancelled() {
                    dst[..n].fill(0);
                    pending.fill(0);
                    pending.clear();
                    *pending_offset = 0;
                    return Err(StreamCbError::Cancelled);
                }

                *pending_offset += n;
                if *pending_offset >= pending.len() {
                    pending.fill(0);
                    pending.clear();
                    *pending_offset = 0;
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
    /// `seek(0)` without reopening HTTP). Enforces `ResourceIdentity` on every remote reopen.
    pub fn seek(&mut self, offset: u64) -> Result<u64, StreamCbError> {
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
                    pending.fill(0);
                    pending.clear();
                    *pending_offset = 0;
                    return Err(StreamCbError::Revoked);
                }
                if offset == *pos {
                    return Ok(offset);
                }

                pending.fill(0);
                pending.clear();
                *pending_offset = 0;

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
            Ok(pos) => pos as i64,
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
    async fn stream_cb_seek0_noop_identity_check_and_revocation_zero_fill() {
        let payload = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".to_vec();
        let (url, hits) = spawn_range_server(payload.clone(), vec!["v1", "v1", "v2-spliced"]).await;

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

        let reg_clone = registry.clone();
        let grant_clone = grant.clone();
        tokio::task::spawn_blocking(move || {
            let mut stream = VehicouleStream::open(&uri, &reg_clone).unwrap();
            assert_eq!(stream.size(), Some(payload.len() as u64));
            assert_eq!(hits.load(Ordering::SeqCst), 1);

            // libmpv issues seek(0) right after open: must be a no-op (still 1 HTTP request).
            assert_eq!(stream.seek(0).unwrap(), 0);
            assert_eq!(hits.load(Ordering::SeqCst), 1);

            let mut buf = [0u8; 6];
            assert_eq!(stream.read(&mut buf).unwrap(), 6);
            assert_eq!(&buf, b"012345");

            // Seek to offset 10 with matching ETag "v1" succeeds.
            assert_eq!(stream.seek(10).unwrap(), 10);
            assert_eq!(hits.load(Ordering::SeqCst), 2);
            assert_eq!(stream.read(&mut buf).unwrap(), 6);
            assert_eq!(&buf, b"ABCDEF");

            // Seek to offset 20 when server rotates ETag to "v2-spliced" fails with IdentityMismatch.
            assert_eq!(stream.seek(20), Err(StreamCbError::IdentityMismatch));

            // Revoking the grant immediately blocks reads and zero-fills destination buffer.
            let mut poisoned = [0xAAu8; 6];
            grant_clone.retire();
            assert_eq!(stream.read(&mut poisoned), Err(StreamCbError::Revoked));
            assert_eq!(poisoned, [0u8; 6]);
        })
        .await
        .unwrap();
    }

    #[test]
    fn local_file_outside_allowed_root_is_rejected() {
        let base =
            std::env::temp_dir().join(format!("vehicoule-local-test-{}", std::process::id()));
        let allowed = base.join("allowed");
        let outside = base.join("outside.bin");
        std::fs::create_dir_all(&allowed).unwrap();
        std::fs::write(&outside, b"secret").unwrap();

        let err = validate_local_file(&outside, Some(&allowed)).unwrap_err();
        assert!(err.to_string().contains("outside authorized folder"));

        let inside = allowed.join("ok.bin");
        std::fs::write(&inside, b"ok").unwrap();
        assert!(validate_local_file(&inside, Some(&allowed)).is_ok());

        let _ = std::fs::remove_dir_all(&base);
    }
}
