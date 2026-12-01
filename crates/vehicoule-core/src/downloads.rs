//! Verifiable, resumable, cancellable downloads strictly over `vehicoule-egress`.

use std::collections::HashMap;
use std::fs::{File, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use sha2::{Digest, Sha256};
use vehicoule_egress::{CallCancel, EgressClient, EgressError, GrantToken, ResourceIdentity};

use crate::db::LibraryStore;
use crate::error::CoreError;
use crate::model::{DownloadRecord, DownloadStatus, MediaId};

const CHUNK_READ_TIMEOUT: Duration = Duration::from_secs(20);
const OPEN_TIMEOUT: Duration = Duration::from_secs(15);

/// Input parameters for starting or resuming a download.
#[derive(Debug, Clone)]
pub struct DownloadParams {
    pub download_id: String,
    pub media_id: MediaId,
    pub plugin_id: String,
    pub provider_item_id: String,
    pub source_url: String,
    pub file_name: String,
    pub expected_identity: Option<ResourceIdentity>,
}

/// Manages offline media downloads strictly through `vehicoule-egress::EgressRangeStream`.
pub struct DownloadManager {
    store: LibraryStore,
    downloads_dir: PathBuf,
    active: Mutex<HashMap<String, CallCancel>>,
}

impl DownloadManager {
    pub fn new(store: LibraryStore, downloads_dir: impl AsRef<Path>) -> Result<Self, CoreError> {
        let dir = downloads_dir.as_ref().to_path_buf();
        std::fs::create_dir_all(&dir)?;
        Ok(Self {
            store,
            downloads_dir: dir,
            active: Mutex::new(HashMap::new()),
        })
    }

    /// Immediately cancels an active download by ID. Returns `true` if one was active.
    pub fn cancel(&self, download_id: &str) -> bool {
        let active = self
            .active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(cancel) = active.get(download_id) {
            cancel.cancel();
            true
        } else {
            false
        }
    }

    /// Downloads (or resumes from `.part`) a stream strictly through `egress` with
    /// persisted `ResourceIdentity` verification, incremental SHA-256, and atomic finalization.
    pub async fn download_stream(
        &self,
        params: DownloadParams,
        egress: &EgressClient,
        grant: GrantToken,
    ) -> Result<DownloadRecord, CoreError> {
        let safe_name = sanitize_file_name(&params.file_name);
        let final_path = self.downloads_dir.join(&safe_name);
        let part_path = self.downloads_dir.join(format!("{safe_name}.part"));

        let cancel = CallCancel::new();
        {
            let mut active = self
                .active
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if active.contains_key(&params.download_id) {
                return Err(CoreError::InvalidInput(format!(
                    "download already active: {}",
                    params.download_id
                )));
            }
            active.insert(params.download_id.clone(), cancel.clone());
        }

        let res = self
            .run_download(&params, &final_path, &part_path, egress, grant, cancel)
            .await;

        {
            let mut active = self
                .active
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            active.remove(&params.download_id);
        }
        res
    }

    async fn run_download(
        &self,
        params: &DownloadParams,
        final_path: &Path,
        part_path: &Path,
        egress: &EgressClient,
        grant: GrantToken,
        cancel: CallCancel,
    ) -> Result<DownloadRecord, CoreError> {
        let mut existing_offset = std::fs::metadata(part_path).map(|m| m.len()).unwrap_or(0);
        let prior_record = self.store.get_download(&params.download_id)?;

        // Reuse persisted ResourceIdentity when resuming an existing `.part` file across restarts.
        let expected_identity = params.expected_identity.clone().or_else(|| {
            if existing_offset == 0 {
                return None;
            }
            prior_record.as_ref().and_then(|r| {
                if r.total_bytes.is_some() || r.etag.is_some() || r.last_modified.is_some() {
                    Some(ResourceIdentity {
                        total_len: r.total_bytes,
                        strong_etag: r.etag.clone(),
                        last_modified: r.last_modified.clone(),
                    })
                } else {
                    None
                }
            })
        });

        // If `.part` is already >= expected total_len, discard it to avoid an HTTP 416 loop.
        if let Some(total) = expected_identity.as_ref().and_then(|id| id.total_len)
            && existing_offset >= total
        {
            let _ = std::fs::remove_file(part_path);
            existing_offset = 0;
        }

        let mut record = DownloadRecord {
            id: params.download_id.clone(),
            media_id: params.media_id.clone(),
            plugin_id: params.plugin_id.clone(),
            provider_item_id: params.provider_item_id.clone(),
            source_url: params.source_url.clone(),
            local_path: final_path.to_string_lossy().to_string(),
            total_bytes: expected_identity.as_ref().and_then(|i| i.total_len),
            downloaded_bytes: existing_offset,
            etag: expected_identity
                .as_ref()
                .and_then(|i| i.strong_etag.clone()),
            last_modified: expected_identity
                .as_ref()
                .and_then(|i| i.last_modified.clone()),
            sha256: None,
            status: DownloadStatus::Downloading,
            error_code: None,
            updated_at_ms: now_epoch_ms(),
        };
        self.store.upsert_download(&record)?;

        let mut stream = match egress
            .open_range(
                &params.source_url,
                existing_offset,
                expected_identity.as_ref(),
                OPEN_TIMEOUT,
                grant,
                cancel,
            )
            .await
        {
            Ok(s) => s,
            Err(err) => {
                return Err(self.record_egress_failure(&mut record, part_path, err));
            }
        };

        // If the server returned 200 instead of 206, restart from byte 0 cleanly.
        let resume_from = if stream.status == 206 {
            existing_offset
        } else {
            0
        };
        record.total_bytes = stream.identity.total_len;
        record.etag = stream.identity.strong_etag.clone();
        record.last_modified = stream.identity.last_modified.clone();
        record.downloaded_bytes = resume_from;
        record.updated_at_ms = now_epoch_ms();
        self.store.upsert_download(&record)?;

        let (mut file, mut hasher) = match open_part_and_hash_prefix(part_path, resume_from) {
            Ok(pair) => pair,
            Err(io_err) => return Err(self.record_io_failure(&mut record, part_path, io_err)),
        };

        loop {
            match stream.read_chunk(CHUNK_READ_TIMEOUT).await {
                Ok(Some(chunk)) => {
                    if let Err(io_err) = file.write_all(&chunk) {
                        drop(file);
                        return Err(self.record_io_failure(&mut record, part_path, io_err));
                    }
                    hasher.update(&chunk);
                    record.downloaded_bytes =
                        record.downloaded_bytes.saturating_add(chunk.len() as u64);
                }
                Ok(None) => break,
                Err(err) => {
                    drop(file);
                    return Err(self.record_egress_failure(&mut record, part_path, err));
                }
            }
        }

        if let Err(io_err) = file.sync_all() {
            drop(file);
            return Err(self.record_io_failure(&mut record, part_path, io_err));
        }
        drop(file);

        if let Some(expected_total) = record.total_bytes
            && record.downloaded_bytes != expected_total
        {
            if record.downloaded_bytes > expected_total {
                let _ = std::fs::remove_file(part_path);
                record.downloaded_bytes = 0;
            }
            let err = EgressError::Offline("download size mismatch".into());
            return Err(self.record_egress_failure(&mut record, part_path, err));
        }

        if let Err(io_err) = std::fs::rename(part_path, final_path) {
            return Err(self.record_io_failure(&mut record, part_path, io_err));
        }
        record.sha256 = Some(hex::encode(hasher.finalize()));
        record.status = DownloadStatus::Completed;
        record.error_code = None;
        record.updated_at_ms = now_epoch_ms();
        self.store.upsert_download(&record)?;
        Ok(record)
    }

    fn record_egress_failure(
        &self,
        record: &mut DownloadRecord,
        part_path: &Path,
        err: EgressError,
    ) -> CoreError {
        let (status, code, core_err, delete_part) = match &err {
            EgressError::Cancelled => (
                DownloadStatus::Cancelled,
                "cancelled",
                CoreError::DownloadCancelled,
                true,
            ),
            EgressError::Revoked => (
                DownloadStatus::Cancelled,
                "revoked",
                CoreError::Revoked,
                true,
            ),
            EgressError::IdentityMismatch => (
                DownloadStatus::Failed,
                "identity_mismatch",
                CoreError::Egress(err.clone()),
                true,
            ),
            EgressError::HttpStatus(416) => (
                DownloadStatus::Failed,
                "range_not_satisfiable",
                CoreError::Egress(err.clone()),
                true,
            ),
            _ => (
                DownloadStatus::Failed,
                "egress_error",
                CoreError::Egress(err.clone()),
                false,
            ),
        };
        if delete_part {
            let _ = std::fs::remove_file(part_path);
            record.downloaded_bytes = 0;
        }
        record.status = status;
        record.error_code = Some(code.to_string());
        record.updated_at_ms = now_epoch_ms();
        let _ = self.store.upsert_download(record);
        core_err
    }

    fn record_io_failure(
        &self,
        record: &mut DownloadRecord,
        part_path: &Path,
        io_err: std::io::Error,
    ) -> CoreError {
        let _ = std::fs::remove_file(part_path);
        record.downloaded_bytes = 0;
        record.status = DownloadStatus::Failed;
        record.error_code = Some("io_error".to_string());
        record.updated_at_ms = now_epoch_ms();
        let _ = self.store.upsert_download(record);
        CoreError::from(io_err)
    }
}

fn open_part_and_hash_prefix(
    part_path: &Path,
    resume_from: u64,
) -> Result<(File, Sha256), std::io::Error> {
    let mut hasher = Sha256::new();
    let file = if resume_from > 0 {
        let mut existing = File::open(part_path)?;
        let mut buf = [0u8; 8192];
        loop {
            let n = existing.read(&mut buf)?;
            if n == 0 {
                break;
            }
            hasher.update(&buf[..n]);
        }
        OpenOptions::new().append(true).open(part_path)?
    } else {
        File::create(part_path)?
    };
    Ok((file, hasher))
}

const MAX_DOWNLOAD_FILE_NAME_LEN: usize = 200;

fn sanitize_file_name(raw: &str) -> String {
    let cleaned: String = raw
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_') {
                c
            } else {
                '_'
            }
        })
        .collect();
    let trimmed = cleaned.trim_start_matches(['.', '_']);
    if trimmed.is_empty() {
        "download.bin".to_string()
    } else {
        trimmed.chars().take(MAX_DOWNLOAD_FILE_NAME_LEN).collect()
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
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use vehicoule_egress::HostAllowlist;

    use super::*;
    use crate::model::{MediaItem, MediaKind, Universe};

    fn insert_dummy_track(store: &LibraryStore) -> MediaId {
        let id = MediaId::new();
        store
            .upsert_media_item(&MediaItem {
                id: id.clone(),
                universe: Universe::Music,
                kind: MediaKind::Track,
                title: "Test Track".into(),
                subtitle: None,
                artists: vec!["Artist".into()],
                album: None,
                album_id: None,
                track_number: None,
                disc_number: None,
                duration_ms: Some(10_000),
                isrc: None,
                artwork_url: None,
                artwork_plugin_id: None,
                explicit: false,
                liked: false,
                liked_at_ms: None,
                created_at_ms: 1,
                updated_at_ms: 1,
            })
            .unwrap();
        id
    }

    async fn serve_range(payload: Vec<u8>, etag: &'static str) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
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
        format!("http://{addr}/track.opus")
    }

    #[tokio::test]
    async fn download_resumes_verifies_sha256_persists_identity_and_honors_revocation() {
        let store = LibraryStore::open_in_memory().unwrap();
        let media_id = insert_dummy_track(&store);
        let dir = std::env::temp_dir().join(format!("vehicoule-dl-test-{}", now_epoch_ms()));
        let mgr = DownloadManager::new(store.clone(), &dir).unwrap();
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());

        let payload = b"0123456789abcdef-vehicoule-audio".to_vec();
        // Pre-seed partial file + persisted ResourceIdentity in SQLite to test cross-restart resume.
        std::fs::write(dir.join("song.opus.part"), &payload[..10]).unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-1".into(),
                media_id: media_id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid1".into(),
                source_url: "http://placeholder".into(),
                local_path: dir.join("song.opus").to_string_lossy().to_string(),
                total_bytes: Some(payload.len() as u64),
                downloaded_bytes: 10,
                etag: Some("\"v1\"".into()),
                last_modified: None,
                sha256: None,
                status: DownloadStatus::Failed,
                error_code: None,
                updated_at_ms: 1,
            })
            .unwrap();

        // Mismatched ETag on resume must fail with IdentityMismatch and delete `.part`.
        let bad_url = serve_range(payload.clone(), "v2-different").await;
        let mismatch = mgr
            .download_stream(
                DownloadParams {
                    download_id: "dl-1".into(),
                    media_id: media_id.clone(),
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: "vid1".into(),
                    source_url: bad_url,
                    file_name: "song.opus".into(),
                    expected_identity: None,
                },
                &egress,
                GrantToken::new(),
            )
            .await
            .unwrap_err();
        assert!(matches!(
            mismatch,
            CoreError::Egress(EgressError::IdentityMismatch)
        ));
        assert!(!dir.join("song.opus.part").exists());
        assert_eq!(
            store
                .get_download("dl-1")
                .unwrap()
                .unwrap()
                .downloaded_bytes,
            0
        );

        // Re-seed `.part` with matching ETag -> resumes cleanly and verifies SHA-256.
        std::fs::write(dir.join("song.opus.part"), &payload[..10]).unwrap();
        let url = serve_range(payload.clone(), "v1").await;
        let rec = mgr
            .download_stream(
                DownloadParams {
                    download_id: "dl-1".into(),
                    media_id: media_id.clone(),
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: "vid1".into(),
                    source_url: url,
                    file_name: "song.opus".into(),
                    expected_identity: None,
                },
                &egress,
                GrantToken::new(),
            )
            .await
            .unwrap();

        assert_eq!(rec.status, DownloadStatus::Completed);
        assert_eq!(rec.downloaded_bytes, payload.len() as u64);
        assert_eq!(rec.etag.as_deref(), Some("\"v1\""));
        let expected_sha = hex::encode(Sha256::digest(&payload));
        assert_eq!(rec.sha256.as_deref(), Some(expected_sha.as_str()));
        assert_eq!(std::fs::read(&rec.local_path).unwrap(), payload);

        // Revoked grant fails immediately and leaves no partial file behind.
        let revoked_grant = GrantToken::new();
        revoked_grant.retire();
        let url2 = serve_range(payload, "v1").await;
        let err = mgr
            .download_stream(
                DownloadParams {
                    download_id: "dl-2".into(),
                    media_id,
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: "vid2".into(),
                    source_url: url2,
                    file_name: "revoked.opus".into(),
                    expected_identity: None,
                },
                &egress,
                revoked_grant,
            )
            .await
            .unwrap_err();
        assert!(matches!(err, CoreError::Revoked));
        assert!(!dir.join("revoked.opus.part").exists());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn sanitize_file_name_blocks_traversal_absolute_and_dot_names() {
        for raw in ["../../etc/passwd", "/etc/shadow", "..", ".", "", "a/b\\c"] {
            let safe = sanitize_file_name(raw);
            assert!(!safe.is_empty());
            assert_ne!(safe, ".");
            assert_ne!(safe, "..");
            assert!(!safe.contains('/'));
            assert!(!safe.contains('\\'));
            assert!(
                !safe.starts_with(".."),
                "sanitized name '{safe}' must not start with '..'"
            );
            assert!(safe.len() <= MAX_DOWNLOAD_FILE_NAME_LEN);
        }
        let overlong = sanitize_file_name(&"a".repeat(300));
        assert_eq!(overlong.len(), MAX_DOWNLOAD_FILE_NAME_LEN);
    }

    #[tokio::test]
    async fn download_cancel_aborts_mid_stream_and_removes_part() {
        use std::sync::Arc;
        use tokio::sync::Notify;

        let store = LibraryStore::open_in_memory().unwrap();
        let media_id = insert_dummy_track(&store);
        let dir = std::env::temp_dir().join(format!("vehicoule-dl-cancel-{}", now_epoch_ms()));
        let mgr = Arc::new(DownloadManager::new(store.clone(), &dir).unwrap());
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());

        let first_chunk_sent = Arc::new(Notify::new());
        let release_server = Arc::new(Notify::new());
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let sent_flag = Arc::clone(&first_chunk_sent);
        let release_flag = Arc::clone(&release_server);
        tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut req_buf = [0u8; 1024];
                let _ = sock.read(&mut req_buf).await;
                let resp = "HTTP/1.1 200 OK\r\nContent-Length: 10000\r\n\r\n";
                let _ = sock.write_all(resp.as_bytes()).await;
                let _ = sock.write_all(&[b'a'; 64]).await;
                let _ = sock.flush().await;
                sent_flag.notify_one();
                // Hold the socket open until the client cancels.
                release_flag.notified().await;
            }
        });

        let mgr_task = Arc::clone(&mgr);
        let dl_handle = tokio::spawn(async move {
            mgr_task
                .download_stream(
                    DownloadParams {
                        download_id: "dl-cancel".into(),
                        media_id,
                        plugin_id: "org.vehicoule.ytm".into(),
                        provider_item_id: "vid-cancel".into(),
                        source_url: format!("http://{addr}/slow.opus"),
                        file_name: "slow.opus".into(),
                        expected_identity: None,
                    },
                    &egress,
                    GrantToken::new(),
                )
                .await
        });

        first_chunk_sent.notified().await;
        assert!(mgr.cancel("dl-cancel"));
        release_server.notify_one();

        let err = dl_handle.await.unwrap().unwrap_err();
        assert!(matches!(err, CoreError::DownloadCancelled));
        assert!(!dir.join("slow.opus.part").exists());
        assert!(!dir.join("slow.opus").exists());
        let rec = store.get_download("dl-cancel").unwrap().unwrap();
        assert_eq!(rec.status, DownloadStatus::Cancelled);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn download_restarts_cleanly_when_server_returns_200_instead_of_206() {
        let store = LibraryStore::open_in_memory().unwrap();
        let media_id = insert_dummy_track(&store);
        let dir = std::env::temp_dir().join(format!("vehicoule-dl-200-{}", now_epoch_ms()));
        let mgr = DownloadManager::new(store.clone(), &dir).unwrap();
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());

        let payload = b"full-fresh-payload-overwriting-stale-part".to_vec();
        // Pre-seed a `.part` file with stale bytes so client sends `Range: bytes=8-`.
        std::fs::write(dir.join("fresh.opus.part"), b"STALEPFX").unwrap();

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

        let rec = mgr
            .download_stream(
                DownloadParams {
                    download_id: "dl-200".into(),
                    media_id,
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: "vid-200".into(),
                    source_url: format!("http://{addr}/fresh.opus"),
                    file_name: "fresh.opus".into(),
                    expected_identity: None,
                },
                &egress,
                GrantToken::new(),
            )
            .await
            .unwrap();

        assert_eq!(rec.status, DownloadStatus::Completed);
        assert_eq!(rec.downloaded_bytes, payload.len() as u64);
        let expected_sha = hex::encode(Sha256::digest(&payload));
        assert_eq!(rec.sha256.as_deref(), Some(expected_sha.as_str()));
        assert_eq!(std::fs::read(&rec.local_path).unwrap(), payload);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
