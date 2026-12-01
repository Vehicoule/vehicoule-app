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

struct ActiveDownload {
    cancel: CallCancel,
    final_path: PathBuf,
}

struct ActiveDownloadGuard<'a> {
    active: &'a Mutex<HashMap<String, ActiveDownload>>,
    download_id: String,
}

impl Drop for ActiveDownloadGuard<'_> {
    fn drop(&mut self) {
        let mut map = self
            .active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        map.remove(&self.download_id);
    }
}

/// Manages offline media downloads strictly through `vehicoule-egress::EgressRangeStream`.
pub struct DownloadManager {
    store: LibraryStore,
    downloads_dir: PathBuf,
    active: Mutex<HashMap<String, ActiveDownload>>,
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

    pub(crate) fn paths_for(&self, download_id: &str, file_name: &str) -> (PathBuf, PathBuf) {
        let scoped = scoped_file_name(download_id, file_name);
        let final_path = self.downloads_dir.join(&scoped);
        let part_path = self.downloads_dir.join(format!("{scoped}.part"));
        (final_path, part_path)
    }

    /// Immediately cancels an active download by ID. Returns `true` if one was active.
    pub fn cancel(&self, download_id: &str) -> bool {
        let active = self
            .active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(entry) = active.get(download_id) {
            entry.cancel.cancel();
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
        if params.download_id.trim().is_empty() {
            return Err(CoreError::InvalidInput(
                "download_id must not be empty".into(),
            ));
        }

        let (final_path, part_path) = self.paths_for(&params.download_id, &params.file_name);

        let cancel = CallCancel::new();
        {
            let mut active = self
                .active
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if active.contains_key(&params.download_id)
                || active.values().any(|entry| entry.final_path == final_path)
            {
                return Err(CoreError::InvalidInput(format!(
                    "download already active: {}",
                    params.download_id
                )));
            }
            active.insert(
                params.download_id.clone(),
                ActiveDownload {
                    cancel: cancel.clone(),
                    final_path: final_path.clone(),
                },
            );
        }
        let _active_guard = ActiveDownloadGuard {
            active: &self.active,
            download_id: params.download_id.clone(),
        };

        self.run_download(&params, &final_path, &part_path, egress, grant, cancel)
            .await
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
                grant.clone(),
                cancel.clone(),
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

        if grant.is_revoked() {
            return Err(self.record_egress_failure(&mut record, part_path, EgressError::Revoked));
        }
        if cancel.is_cancelled() {
            return Err(self.record_egress_failure(&mut record, part_path, EgressError::Cancelled));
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
const MAX_DOWNLOAD_ID_PREFIX_LEN: usize = 32;
const MAX_PRESERVED_EXT_LEN: usize = 16;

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
        truncate_preserving_extension(trimmed, MAX_DOWNLOAD_FILE_NAME_LEN)
    }
}

/// Derives a deterministic, collision-resistant filename uniquely scoped by `download_id`
/// while keeping the total length bounded and preserving the original file extension.
fn scoped_file_name(download_id: &str, raw_file_name: &str) -> String {
    let id_digest = hex::encode(Sha256::digest(download_id.as_bytes()));
    let id_hash = &id_digest[..16];
    let safe_id: String = download_id
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '-' | '_') {
                c
            } else {
                '_'
            }
        })
        .collect();
    let trimmed_id: String = safe_id
        .trim_matches('_')
        .chars()
        .take(MAX_DOWNLOAD_ID_PREFIX_LEN)
        .collect();
    let prefix = if trimmed_id.is_empty() {
        format!("{id_hash}_")
    } else {
        format!("{trimmed_id}_{id_hash}_")
    };

    let safe_name = sanitize_file_name(raw_file_name);
    let budget = MAX_DOWNLOAD_FILE_NAME_LEN.saturating_sub(prefix.len());
    let bounded_name = truncate_preserving_extension(&safe_name, budget);
    format!("{prefix}{bounded_name}")
}

fn truncate_preserving_extension(name: &str, max_len: usize) -> String {
    if name.len() <= max_len {
        return name.to_string();
    }
    if let Some(dot_idx) = name.rfind('.')
        && dot_idx > 0
    {
        let ext = &name[dot_idx..];
        if ext.len() <= MAX_PRESERVED_EXT_LEN && ext.len() < max_len {
            let stem_budget = max_len - ext.len();
            let stem = &name[..stem_budget];
            return format!("{stem}{ext}");
        }
    }
    name[..max_len].to_string()
}

fn now_epoch_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use tokio::sync::Notify;
    use uuid::Uuid;
    use vehicoule_egress::HostAllowlist;

    use super::*;
    use crate::model::{MediaItem, MediaKind, Universe};

    struct TempDirGuard(PathBuf);

    impl TempDirGuard {
        fn new(prefix: &str) -> Self {
            Self(std::env::temp_dir().join(format!("{prefix}-{}", Uuid::new_v4())))
        }

        fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for TempDirGuard {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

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
        let dir = TempDirGuard::new("vehicoule-dl-test");
        let mgr = DownloadManager::new(store.clone(), dir.path()).unwrap();
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());

        let payload = b"0123456789abcdef-vehicoule-audio".to_vec();
        let (final_path, part_path) = mgr.paths_for("dl-1", "song.opus");
        // Pre-seed partial file + persisted ResourceIdentity in SQLite to test cross-restart resume.
        std::fs::write(&part_path, &payload[..10]).unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-1".into(),
                media_id: media_id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid1".into(),
                source_url: "http://placeholder".into(),
                local_path: final_path.to_string_lossy().to_string(),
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
        assert!(!part_path.exists());
        assert_eq!(
            store
                .get_download("dl-1")
                .unwrap()
                .unwrap()
                .downloaded_bytes,
            0
        );

        // Re-seed `.part` and instantiate a fresh DownloadManager to verify cross-restart resume.
        std::fs::write(&part_path, &payload[..10]).unwrap();
        let restarted_mgr = DownloadManager::new(store.clone(), dir.path()).unwrap();
        let url = serve_range(payload.clone(), "v1").await;
        let rec = restarted_mgr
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
        assert!(rec.local_path.ends_with(".opus"));

        // Revoked grant fails immediately and leaves no partial file behind.
        let revoked_grant = GrantToken::new();
        revoked_grant.retire();
        let (_, revoked_part) = restarted_mgr.paths_for("dl-2", "revoked.opus");
        let url2 = serve_range(payload, "v1").await;
        let err = restarted_mgr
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
        assert!(!revoked_part.exists());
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
        let overlong = sanitize_file_name(&format!("{}.opus", "a".repeat(300)));
        assert_eq!(overlong.len(), MAX_DOWNLOAD_FILE_NAME_LEN);
        assert!(overlong.ends_with(".opus"));

        // Distinct download_ids that sanitize identically must still produce distinct filenames.
        let scoped_a = scoped_file_name("dl/1", "track.opus");
        let scoped_b = scoped_file_name("dl_1", "track.opus");
        assert_ne!(scoped_a, scoped_b);
        assert!(scoped_a.ends_with(".opus"));
        assert!(scoped_b.ends_with(".opus"));
        assert!(scoped_a.len() <= MAX_DOWNLOAD_FILE_NAME_LEN);
    }

    #[tokio::test]
    async fn concurrent_downloads_with_same_file_name_produce_distinct_intact_files() {
        let store = LibraryStore::open_in_memory().unwrap();
        let media_a = insert_dummy_track(&store);
        let media_b = insert_dummy_track(&store);
        let dir = TempDirGuard::new("vehicoule-dl-concurrent");
        let mgr = Arc::new(DownloadManager::new(store.clone(), dir.path()).unwrap());
        let egress = Arc::new(EgressClient::new_for_loopback_tests(
            HostAllowlist::parse(&["example.com"]).unwrap(),
        ));

        let payload_a = b"ALPHA-AUDIO-STREAM-CONTENT-0000111122223333".to_vec();
        let payload_b = b"BRAVO-AUDIO-STREAM-CONTENT-9999888877776666".to_vec();

        // Synchronize both HTTP servers so both downloads are actively writing `.part` concurrently.
        let both_started = Arc::new(tokio::sync::Barrier::new(2));
        let spawn_coordinated = |payload: Vec<u8>, bar: Arc<tokio::sync::Barrier>| async move {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let addr = listener.local_addr().unwrap();
            tokio::spawn(async move {
                if let Ok((mut sock, _)) = listener.accept().await {
                    let mut req_buf = [0u8; 1024];
                    let _ = sock.read(&mut req_buf).await;
                    let mid = payload.len() / 2;
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n",
                        payload.len()
                    );
                    let _ = sock.write_all(resp.as_bytes()).await;
                    let _ = sock.write_all(&payload[..mid]).await;
                    let _ = sock.flush().await;
                    bar.wait().await;
                    let _ = sock.write_all(&payload[mid..]).await;
                    let _ = sock.shutdown().await;
                }
            });
            format!("http://{addr}/same.opus")
        };

        let url_a = spawn_coordinated(payload_a.clone(), Arc::clone(&both_started)).await;
        let url_b = spawn_coordinated(payload_b.clone(), Arc::clone(&both_started)).await;

        let mgr_a = Arc::clone(&mgr);
        let egress_a = Arc::clone(&egress);
        let task_a = tokio::spawn(async move {
            mgr_a
                .download_stream(
                    DownloadParams {
                        download_id: "dl-alpha".into(),
                        media_id: media_a,
                        plugin_id: "org.vehicoule.ytm".into(),
                        provider_item_id: "vid-a".into(),
                        source_url: url_a,
                        file_name: "track.opus".into(),
                        expected_identity: None,
                    },
                    &egress_a,
                    GrantToken::new(),
                )
                .await
        });

        let mgr_b = Arc::clone(&mgr);
        let egress_b = Arc::clone(&egress);
        let task_b = tokio::spawn(async move {
            mgr_b
                .download_stream(
                    DownloadParams {
                        download_id: "dl-bravo".into(),
                        media_id: media_b,
                        plugin_id: "org.vehicoule.ytm".into(),
                        provider_item_id: "vid-b".into(),
                        source_url: url_b,
                        file_name: "track.opus".into(),
                        expected_identity: None,
                    },
                    &egress_b,
                    GrantToken::new(),
                )
                .await
        });

        let rec_a = task_a.await.unwrap().expect("download A succeeded");
        let rec_b = task_b.await.unwrap().expect("download B succeeded");

        assert_ne!(rec_a.local_path, rec_b.local_path);
        assert!(rec_a.local_path.ends_with(".opus"));
        assert!(rec_b.local_path.ends_with(".opus"));
        assert_eq!(std::fs::read(&rec_a.local_path).unwrap(), payload_a);
        assert_eq!(std::fs::read(&rec_b.local_path).unwrap(), payload_b);
        assert_eq!(
            rec_a.sha256.as_deref(),
            Some(hex::encode(Sha256::digest(&payload_a)).as_str())
        );
        assert_eq!(
            rec_b.sha256.as_deref(),
            Some(hex::encode(Sha256::digest(&payload_b)).as_str())
        );
    }

    #[tokio::test]
    async fn download_cancel_aborts_mid_stream_and_removes_part() {
        let store = LibraryStore::open_in_memory().unwrap();
        let media_id = insert_dummy_track(&store);
        let dir = TempDirGuard::new("vehicoule-dl-cancel");
        let mgr = Arc::new(DownloadManager::new(store.clone(), dir.path()).unwrap());
        let (final_path, part_path) = mgr.paths_for("dl-cancel", "slow.opus");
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
        assert!(!part_path.exists());
        assert!(!final_path.exists());
        let rec = store.get_download("dl-cancel").unwrap().unwrap();
        assert_eq!(rec.status, DownloadStatus::Cancelled);
    }

    #[tokio::test]
    async fn download_restarts_cleanly_when_server_returns_200_instead_of_206() {
        let store = LibraryStore::open_in_memory().unwrap();
        let media_id = insert_dummy_track(&store);
        let dir = TempDirGuard::new("vehicoule-dl-200");
        let mgr = DownloadManager::new(store.clone(), dir.path()).unwrap();
        let (_, part_path) = mgr.paths_for("dl-200", "fresh.opus");
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());

        let payload = b"full-fresh-payload-overwriting-stale-part".to_vec();
        // Pre-seed a `.part` file with stale bytes so client sends `Range: bytes=8-`.
        std::fs::write(&part_path, b"STALEPFX").unwrap();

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
    }
}
