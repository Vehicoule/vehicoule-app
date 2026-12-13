//! Verifiable, resumable, cancellable downloads strictly over `vehicoule-egress`.

use std::collections::HashMap;
use std::fs::{File, OpenOptions};
use std::io::{ErrorKind, Read, Seek, SeekFrom, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use sha2::{Digest, Sha256};
use tokio::sync::mpsc;
use vehicoule_contract::{ResolveInput, Stream};
use vehicoule_egress::{CallCancel, EgressClient, EgressError, GrantToken, ResourceIdentity};

use crate::db::LibraryStore;
use crate::error::CoreError;
use crate::gateway::ProviderGateway;
use crate::model::{DownloadRecord, DownloadStatus, MediaId, RefRole};

const CHUNK_READ_TIMEOUT: Duration = Duration::from_secs(20);
const OPEN_TIMEOUT: Duration = Duration::from_secs(15);
const CORRUPTED_FINAL_FILE_ERROR_CODE: &str = "corrupted_final_file";
const WRITER_CHANNEL_CAPACITY: usize = 8;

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
    media_id: MediaId,
    cancel: Option<CallCancel>,
    final_path: PathBuf,
}

struct ActiveDownloadGuard {
    active: Arc<Mutex<HashMap<String, ActiveDownload>>>,
    download_id: String,
}

struct DownloadExecution {
    grant: GrantToken,
    cancel: CallCancel,
    active_guard: Arc<ActiveDownloadGuard>,
    finished: bool,
}

impl DownloadExecution {
    fn ensure_active(&self) -> Result<(), CoreError> {
        if self.grant.is_revoked() {
            return Err(CoreError::Revoked);
        }
        if self.cancel.is_cancelled() {
            return Err(CoreError::DownloadCancelled);
        }
        Ok(())
    }
}

impl Drop for DownloadExecution {
    fn drop(&mut self) {
        if !self.finished {
            self.cancel.cancel();
        }
    }
}

impl ActiveDownloadGuard {
    /// Close cancellation under the same lock used by both cancel APIs. Keep
    /// ownership of the path until the final SQLite write has completed.
    fn begin_commit(&self, grant: &GrantToken) -> Result<(), EgressError> {
        let mut active = self.active.lock().unwrap_or_else(|e| e.into_inner());
        let entry = active
            .get_mut(&self.download_id)
            .expect("guard owns reservation");
        if grant.is_revoked() {
            return Err(EgressError::Revoked);
        }
        let cancel = entry.cancel.take().expect("transfer can commit once");
        if cancel.is_cancelled() {
            return Err(EgressError::Cancelled);
        }
        Ok(())
    }
}

impl Drop for ActiveDownloadGuard {
    fn drop(&mut self) {
        let mut map = self
            .active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        map.remove(&self.download_id);
    }
}

fn reserve_active(
    active: &Arc<Mutex<HashMap<String, ActiveDownload>>>,
    download_id: &str,
    media_id: &MediaId,
    final_path: &Path,
    cancel: Option<CallCancel>,
) -> Option<ActiveDownloadGuard> {
    let mut map = active
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if map.contains_key(download_id) || map.values().any(|entry| entry.final_path == final_path) {
        return None;
    }
    map.insert(
        download_id.to_string(),
        ActiveDownload {
            media_id: media_id.clone(),
            cancel,
            final_path: final_path.to_path_buf(),
        },
    );
    Some(ActiveDownloadGuard {
        active: Arc::clone(active),
        download_id: download_id.to_string(),
    })
}

enum StartCheck {
    AlreadyCompleted(DownloadRecord),
    Ready(Option<DownloadRecord>),
}

enum WriterCommand {
    Chunk(Vec<u8>),
    Finish,
}

enum WriterOutcome {
    Finished { written_bytes: u64, digest: String },
    Aborted { written_bytes: u64 },
}

enum FinalizeError {
    Core(CoreError),
    Io(std::io::Error),
    Egress(EgressError),
}

/// Manages offline media downloads strictly through `vehicoule-egress::EgressRangeStream`.
pub struct DownloadManager {
    store: LibraryStore,
    downloads_dir: PathBuf,
    canonical_downloads_dir: PathBuf,
    #[cfg(test)]
    before_commit: Option<Arc<dyn Fn() + Send + Sync>>,
    active: Arc<Mutex<HashMap<String, ActiveDownload>>>,
}

impl DownloadManager {
    pub fn new(store: LibraryStore, downloads_dir: impl AsRef<Path>) -> Result<Self, CoreError> {
        let dir = downloads_dir.as_ref().to_path_buf();
        std::fs::create_dir_all(&dir)?;
        let canonical_downloads_dir = std::fs::canonicalize(&dir)?;
        let manager = Self {
            store,
            downloads_dir: dir,
            canonical_downloads_dir,
            #[cfg(test)]
            before_commit: None,
            active: Arc::new(Mutex::new(HashMap::new())),
        };
        manager.remove_pending_download_files(&[])?;
        manager.recover_interrupted_finalizations()?;
        Ok(manager)
    }

    /// Scans incomplete download records and recovers any whose `.part` file was already atomically
    /// renamed to its final path before a crash/kill prevented committing `Completed` to SQLite.
    ///
    /// Integrity is verified before promoting a record to [`DownloadStatus::Completed`]; truncated,
    /// corrupted, symlinked, or untrusted final files are removed and marked [`DownloadStatus::Failed`].
    /// Calling this method repeatedly is idempotent. Returns the number of recovered downloads.
    pub fn recover_interrupted_finalizations(&self) -> Result<usize, CoreError> {
        let records = self.store.list_incomplete_downloads()?;
        let mut recovered = 0usize;
        for record in &records {
            if try_recover_record_blocking(
                &self.store,
                &self.downloads_dir,
                &self.active,
                record,
                &self.canonical_downloads_dir,
                None,
            )?
            .is_some()
            {
                recovered += 1;
            }
        }
        Ok(recovered)
    }

    pub(crate) fn paths_for(&self, download_id: &str, file_name: &str) -> (PathBuf, PathBuf) {
        let scoped = scoped_file_name(download_id, file_name);
        let final_path = self.downloads_dir.join(&scoped);
        let part_path = self.downloads_dir.join(format!("{scoped}.part"));
        (final_path, part_path)
    }

    fn canonical_final_path_for(&self, download_id: &str, file_name: &str) -> PathBuf {
        let scoped = scoped_file_name(download_id, file_name);
        self.canonical_downloads_dir.join(scoped)
    }

    /// A completed row may outlive its file. Probe only the selected item's managed files.
    pub fn has_download(&self, media_id: &MediaId) -> Result<bool, CoreError> {
        let records = self.store.completed_downloads_for_media(media_id)?;
        Ok(records.iter().any(|record| {
            validated_paths_in_dir(
                &self.downloads_dir,
                &self.canonical_downloads_dir,
                &record.local_path,
            )
            .and_then(|(path, _)| std::fs::symlink_metadata(path).ok())
            .is_some_and(|meta| meta.is_file() && meta.len() == record.downloaded_bytes)
        }))
    }

    /// Returns true if cancellation was requested before the final commit.
    pub fn cancel(&self, download_id: &str) -> bool {
        let active = self
            .active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(cancel) = active
            .get(download_id)
            .and_then(|entry| entry.cancel.as_ref())
        {
            cancel.cancel();
            true
        } else {
            false
        }
    }

    /// Cancel all transfers for this media, including saved tracks still resolving a URL.
    pub fn cancel_downloads_for_media(&self, media_id: &MediaId) -> bool {
        let active = self.active.lock().unwrap_or_else(|e| e.into_inner());
        let mut found = false;
        for entry in active.values() {
            if &entry.media_id == media_id
                && let Some(cancel) = &entry.cancel
            {
                cancel.cancel();
                found = true;
            }
        }
        found
    }

    /// Delete library state and its downloaded files while excluding new downloads for this item.
    pub fn delete_media_item(&self, media_id: &MediaId) -> Result<bool, CoreError> {
        let active = self
            .active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if active.values().any(|entry| &entry.media_id == media_id) {
            return Err(CoreError::InvalidInput(
                "cannot delete media while it is downloading".into(),
            ));
        }
        let deleted = self.store.delete_media_item(media_id)?;
        let active_paths: Vec<PathBuf> = active
            .values()
            .map(|entry| entry.final_path.clone())
            .collect();
        self.remove_pending_download_files(&active_paths)?;
        drop(active);
        Ok(deleted)
    }

    fn remove_pending_download_files(&self, active_paths: &[PathBuf]) -> Result<(), CoreError> {
        for path in self.store.pending_download_removals()? {
            let validated =
                validated_paths_in_dir(&self.downloads_dir, &self.canonical_downloads_dir, &path);
            if let Some((ref final_path, _)) = validated
                && active_paths.iter().any(|active| active == final_path)
            {
                continue;
            }
            let result = self.store.finish_download_removal(
                &path,
                |other| {
                    validated.as_ref().is_some_and(|(final_path, _)| {
                        Path::new(other).file_name() == final_path.file_name()
                            && validated_paths_in_dir(
                                &self.downloads_dir,
                                &self.canonical_downloads_dir,
                                other,
                            )
                            .is_some_and(|(other_final, _)| other_final == *final_path)
                    })
                },
                || {
                    if let Some((final_path, part_path)) = &validated {
                        for file in [final_path, part_path] {
                            if let Err(error) = std::fs::remove_file(file)
                                && error.kind() != ErrorKind::NotFound
                            {
                                return Err(error.into());
                            }
                        }
                    }
                    Ok(())
                },
            );
            if let Err(error) = result {
                eprintln!("Download removal will be retried: {error}");
            }
        }
        Ok(())
    }

    /// Downloads a saved track directly from its attached playback provider. The provider
    /// resolves the URL and the same activation must still authorize the byte stream.
    pub async fn download_saved_track(
        &self,
        media_id: MediaId,
        gateway: &dyn ProviderGateway,
    ) -> Result<DownloadRecord, CoreError> {
        let store = self.store.clone();
        let lookup_id = media_id.clone();
        let refs = tokio::task::spawn_blocking(move || store.refs_for_media(&lookup_id))
            .await
            .map_err(|e| CoreError::Storage(format!("download ref lookup failed: {e}")))??;
        let (reference, (egress, grant)) = refs
            .into_iter()
            .filter(|reference| reference.role == RefRole::Playback)
            .find_map(|reference| {
                let access = gateway.egress_for(&reference.plugin_id)?;
                Some((reference, access))
            })
            .ok_or(CoreError::NoActiveProvider)?;
        let mut digest = Sha256::new();
        for field in [
            &media_id.0,
            &reference.plugin_id,
            &reference.provider_item_id,
        ] {
            digest.update((field.len() as u64).to_le_bytes());
            digest.update(field.as_bytes());
        }
        let download_id = hex::encode(digest.finalize());
        let file_name = format!("{download_id}.audio");
        let execution = self.reserve_download(&download_id, &media_id, &file_name, grant)?;
        let cancel = &execution.cancel;
        let streams = tokio::select! {
            biased;
            _ = execution.grant.revoked() => return Err(CoreError::Revoked),
            _ = cancel.cancelled() => return Err(CoreError::DownloadCancelled),
            result = gateway.resolve(
                &reference.plugin_id,
                ResolveInput {
                    provider_id: reference.provider_item_id.clone(),
                    preferred_client: None,
                },
                cancel.clone(),
            ) => result,
        };
        // A provider can finish in the same poll as a cancellation or revocation.
        execution.ensure_active()?;
        let streams = streams?;
        let stream = pick_download_stream(streams.streams, now_epoch_ms()).ok_or_else(|| {
            CoreError::Playback("provider returned no downloadable audio stream".into())
        })?;
        self.download_reserved(
            DownloadParams {
                file_name,
                download_id,
                media_id,
                plugin_id: reference.plugin_id,
                provider_item_id: reference.provider_item_id,
                source_url: stream.url,
                expected_identity: None,
            },
            &egress,
            execution,
        )
        .await
    }

    /// Downloads (or resumes from `.part`) a stream strictly through `egress` with
    /// persisted `ResourceIdentity` verification, incremental SHA-256, and atomic finalization.
    pub async fn download_stream(
        &self,
        params: DownloadParams,
        egress: &EgressClient,
        grant: GrantToken,
    ) -> Result<DownloadRecord, CoreError> {
        let execution = self.reserve_download(
            &params.download_id,
            &params.media_id,
            &params.file_name,
            grant,
        )?;
        self.download_reserved(params, egress, execution).await
    }

    fn reserve_download(
        &self,
        id: &str,
        media_id: &MediaId,
        file_name: &str,
        grant: GrantToken,
    ) -> Result<DownloadExecution, CoreError> {
        if id.trim().is_empty() {
            return Err(CoreError::InvalidInput(
                "download_id must not be empty".into(),
            ));
        }
        let cancel = CallCancel::new();
        let guard = reserve_active(
            &self.active,
            id,
            media_id,
            &self.canonical_final_path_for(id, file_name),
            Some(cancel.clone()),
        )
        .ok_or_else(|| CoreError::InvalidInput(format!("download already active: {id}")))?;
        Ok(DownloadExecution {
            grant,
            cancel,
            active_guard: Arc::new(guard),
            finished: false,
        })
    }

    async fn download_reserved(
        &self,
        params: DownloadParams,
        egress: &EgressClient,
        mut execution: DownloadExecution,
    ) -> Result<DownloadRecord, CoreError> {
        execution.ensure_active()?;
        let (final_path, part_path) = self.paths_for(&params.download_id, &params.file_name);
        let store = self.store.clone();
        let downloads_dir = self.downloads_dir.clone();
        let canonical_downloads_dir = self.canonical_downloads_dir.clone();
        let active = Arc::clone(&self.active);
        let check_params = params.clone();
        let check_final = final_path.clone();
        let check_guard = Arc::clone(&execution.active_guard);
        let start_check = tokio::task::spawn_blocking(move || -> Result<StartCheck, CoreError> {
            let _guard = check_guard;
            let prior_record = store.get_download(&check_params.download_id)?;
            if let Some(record) = &prior_record
                && (record.media_id != check_params.media_id
                    || record.plugin_id != check_params.plugin_id
                    || record.provider_item_id != check_params.provider_item_id
                    || Path::new(&record.local_path) != check_final)
            {
                return Err(CoreError::InvalidInput(
                    "download ID belongs to another media, source or destination".into(),
                ));
            }

            if let Some(record) = &prior_record
                && record.status == DownloadStatus::Completed
                && std::fs::symlink_metadata(&check_final)
                    .is_ok_and(|meta| meta.is_file() && meta.len() == record.downloaded_bytes)
                && let Some(expected_sha) = &record.sha256
                && sha256_file_streaming(&check_final).is_ok_and(|(sha, len)| {
                    sha.eq_ignore_ascii_case(expected_sha) && len == record.downloaded_bytes
                })
            {
                return Ok(StartCheck::AlreadyCompleted(record.clone()));
            }

            if let Some(recovered) = recover_interrupted_for_media_blocking(
                &store,
                &downloads_dir,
                &canonical_downloads_dir,
                &active,
                &check_params.media_id,
                Some(&check_params.download_id),
            )? && Path::new(&recovered.local_path).file_name() == check_final.file_name()
            {
                return Ok(StartCheck::AlreadyCompleted(recovered));
            }

            Ok(StartCheck::Ready(prior_record))
        })
        .await
        .map_err(|e| CoreError::Storage(format!("download preflight task failed: {e}")))??;

        execution.ensure_active()?;
        let prior_record = match start_check {
            StartCheck::AlreadyCompleted(record) => {
                execution.finished = true;
                return Ok(record);
            }
            StartCheck::Ready(prior) => prior,
        };

        let result = self
            .run_download(
                &params,
                prior_record.as_ref(),
                (&final_path, &part_path),
                egress,
                &execution,
            )
            .await;
        if result.is_ok() {
            execution.finished = true;
        }
        result
    }

    async fn run_download(
        &self,
        params: &DownloadParams,
        prior_record: Option<&DownloadRecord>,
        (final_path, part_path): (&Path, &Path),
        egress: &EgressClient,
        DownloadExecution {
            grant,
            cancel,
            active_guard,
            ..
        }: &DownloadExecution,
    ) -> Result<DownloadRecord, CoreError> {
        let stat_part = part_path.to_path_buf();
        let stat_guard = Arc::clone(active_guard);
        let part_len = tokio::task::spawn_blocking(move || {
            let _guard = stat_guard;
            match std::fs::symlink_metadata(&stat_part) {
                Ok(meta) if meta.is_file() => Ok(meta.len()),
                Ok(_) => Err(CoreError::InvalidInput(
                    "partial download is not a file".into(),
                )),
                Err(error) if error.kind() == ErrorKind::NotFound => Ok(0),
                Err(error) => Err(error.into()),
            }
        })
        .await
        .map_err(|e| CoreError::Storage(format!("download stat task failed: {e}")))??;

        // Only the validator recorded for the partial file can authorize appending to it.
        let resume_identity = prior_record
            .filter(|record| {
                part_len > 0
                    && record.source_url == params.source_url
                    && record.etag.is_some()
                    && record.total_bytes.is_none_or(|total| part_len < total)
            })
            .map(|record| ResourceIdentity {
                total_len: record.total_bytes,
                strong_etag: record.etag.clone(),
                last_modified: record.last_modified.clone(),
            });
        let existing_offset = if resume_identity.is_some() {
            part_len
        } else {
            0
        };
        let expected_identity = resume_identity
            .as_ref()
            .or(params.expected_identity.as_ref());

        let mut record = DownloadRecord {
            id: params.download_id.clone(),
            media_id: params.media_id.clone(),
            plugin_id: params.plugin_id.clone(),
            provider_item_id: params.provider_item_id.clone(),
            source_url: params.source_url.clone(),
            local_path: final_path.to_string_lossy().to_string(),
            total_bytes: resume_identity.as_ref().and_then(|i| i.total_len),
            downloaded_bytes: existing_offset,
            etag: resume_identity.as_ref().and_then(|i| i.strong_etag.clone()),
            last_modified: resume_identity
                .as_ref()
                .and_then(|i| i.last_modified.clone()),
            sha256: None,
            status: DownloadStatus::Downloading,
            error_code: None,
            updated_at_ms: now_epoch_ms(),
        };
        self.upsert_download_async(&record, active_guard).await?;

        let mut stream = match egress
            .open_range(
                &params.source_url,
                existing_offset,
                expected_identity,
                OPEN_TIMEOUT,
                grant.clone(),
                cancel.clone(),
            )
            .await
        {
            Ok(s) => s,
            Err(err) => {
                return Err(self
                    .record_egress_failure_async(&mut record, part_path, err, active_guard)
                    .await);
            }
        };

        // If the server returned 200 instead of 206, restart from byte 0 cleanly.
        let resume_from = if stream.status == 206 {
            existing_offset
        } else {
            0
        };
        if (resume_from > 0 && stream.final_url != params.source_url)
            || params
                .expected_identity
                .as_ref()
                .is_some_and(|expected| !expected.matches(&stream.identity))
        {
            return Err(self
                .record_egress_failure_async(
                    &mut record,
                    part_path,
                    EgressError::IdentityMismatch,
                    active_guard,
                )
                .await);
        }
        record.source_url.clone_from(&stream.final_url);
        record.total_bytes = stream.identity.total_len;
        record.etag = stream.identity.strong_etag.clone();
        record.last_modified = stream.identity.last_modified.clone();
        record.downloaded_bytes = resume_from;
        record.updated_at_ms = now_epoch_ms();

        // Open `.part` on a blocking thread, verify/hash any resumed prefix on the same file
        // descriptor, and publish the updated validator only after truncating/verifying `.part`.
        let open_part = part_path.to_path_buf();
        let store = self.store.clone();
        let record_for_upsert = record.clone();
        let open_guard = Arc::clone(active_guard);
        let open_grant = grant.clone();
        let open_cancel = cancel.clone();
        let open_res = tokio::task::spawn_blocking(move || {
            let _guard = open_guard;
            if open_grant.is_revoked() {
                return Err(FinalizeError::Egress(EgressError::Revoked));
            }
            if open_cancel.is_cancelled() {
                return Err(FinalizeError::Egress(EgressError::Cancelled));
            }
            let pair =
                open_part_and_hash_prefix(&open_part, resume_from).map_err(FinalizeError::Io)?;
            store
                .upsert_download(&record_for_upsert)
                .map_err(FinalizeError::Core)?;
            Ok(pair)
        })
        .await
        .map_err(|e| CoreError::Storage(format!("download open task failed: {e}")))?;

        let (file, hasher) = match open_res {
            Ok(pair) => pair,
            Err(FinalizeError::Io(io_err)) => {
                return Err(self
                    .record_io_failure_async(&mut record, part_path, io_err, active_guard)
                    .await);
            }
            Err(FinalizeError::Egress(err)) => {
                return Err(self
                    .record_egress_failure_async(&mut record, part_path, err, active_guard)
                    .await);
            }
            Err(FinalizeError::Core(err)) => return Err(err),
        };

        // Stream chunk writes, SHA-256 updates, and `sync_all` on a dedicated blocking task
        // fed by a bounded channel so Tokio worker threads never block on disk I/O.
        let (writer_tx, mut writer_rx) = mpsc::channel::<WriterCommand>(WRITER_CHANNEL_CAPACITY);
        let writer_guard = Arc::clone(active_guard);
        let writer_cancel = cancel.clone();
        let writer_grant = grant.clone();
        let writer_task = tokio::task::spawn_blocking(move || {
            let _guard = writer_guard;
            let mut file = file;
            let mut hasher = hasher;
            let mut written_bytes = resume_from;
            while let Some(cmd) = writer_rx.blocking_recv() {
                if writer_cancel.is_cancelled() || writer_grant.is_revoked() {
                    drop(file);
                    return Ok(WriterOutcome::Aborted { written_bytes });
                }
                match cmd {
                    WriterCommand::Chunk(chunk) => {
                        file.write_all(&chunk)?;
                        hasher.update(&chunk);
                        written_bytes = written_bytes.saturating_add(chunk.len() as u64);
                    }
                    WriterCommand::Finish => {
                        file.sync_all()?;
                        drop(file);
                        let digest = hex::encode(hasher.finalize());
                        return Ok::<WriterOutcome, std::io::Error>(WriterOutcome::Finished {
                            written_bytes,
                            digest,
                        });
                    }
                }
            }
            drop(file);
            Ok(WriterOutcome::Aborted { written_bytes })
        });

        let mut egress_err = None;
        loop {
            match stream.read_chunk(CHUNK_READ_TIMEOUT).await {
                Ok(Some(chunk)) => {
                    if writer_tx.send(WriterCommand::Chunk(chunk)).await.is_err() {
                        break;
                    }
                }
                Ok(None) => {
                    let _ = writer_tx.send(WriterCommand::Finish).await;
                    break;
                }
                Err(err) => {
                    egress_err = Some(err);
                    break;
                }
            }
        }
        drop(writer_tx);

        let writer_res = writer_task
            .await
            .map_err(|e| std::io::Error::other(format!("download writer task failed: {e}")))
            .and_then(|res| res);

        if let Some(err) = egress_err {
            if let Ok(
                WriterOutcome::Aborted { written_bytes }
                | WriterOutcome::Finished { written_bytes, .. },
            ) = writer_res
            {
                record.downloaded_bytes = written_bytes;
            }
            return Err(self
                .record_egress_failure_async(&mut record, part_path, err, active_guard)
                .await);
        }

        let (written_bytes, digest) = match writer_res {
            Ok(WriterOutcome::Finished {
                written_bytes,
                digest,
            }) => (written_bytes, digest),
            Ok(WriterOutcome::Aborted { written_bytes }) => {
                record.downloaded_bytes = written_bytes;
                if grant.is_revoked() {
                    return Err(self
                        .record_egress_failure_async(
                            &mut record,
                            part_path,
                            EgressError::Revoked,
                            active_guard,
                        )
                        .await);
                }
                if cancel.is_cancelled() {
                    return Err(self
                        .record_egress_failure_async(
                            &mut record,
                            part_path,
                            EgressError::Cancelled,
                            active_guard,
                        )
                        .await);
                }
                return Err(self
                    .record_io_failure_async(
                        &mut record,
                        part_path,
                        std::io::Error::other("download writer exited unexpectedly"),
                        active_guard,
                    )
                    .await);
            }
            Err(io_err) => {
                return Err(self
                    .record_io_failure_async(&mut record, part_path, io_err, active_guard)
                    .await);
            }
        };
        record.downloaded_bytes = written_bytes;

        if let Some(expected_total) = record.total_bytes
            && record.downloaded_bytes != expected_total
        {
            if record.downloaded_bytes > expected_total {
                let remove_path = part_path.to_path_buf();
                let remove_guard = Arc::clone(active_guard);
                let _ = tokio::task::spawn_blocking(move || {
                    let _guard = remove_guard;
                    std::fs::remove_file(&remove_path)
                })
                .await;
                record.downloaded_bytes = 0;
            }
            let err = EgressError::Offline("download size mismatch".into());
            return Err(self
                .record_egress_failure_async(&mut record, part_path, err, active_guard)
                .await);
        }

        if grant.is_revoked() {
            return Err(self
                .record_egress_failure_async(
                    &mut record,
                    part_path,
                    EgressError::Revoked,
                    active_guard,
                )
                .await);
        }
        if cancel.is_cancelled() {
            return Err(self
                .record_egress_failure_async(
                    &mut record,
                    part_path,
                    EgressError::Cancelled,
                    active_guard,
                )
                .await);
        }

        // Persist integrity metadata before atomic rename so a crash between `rename` and the
        // `Completed` commit can be verified and recovered offline without re-downloading.
        let store = self.store.clone();
        let downloads_dir = self.downloads_dir.clone();
        let part_buf = part_path.to_path_buf();
        let final_buf = final_path.to_path_buf();
        let mut finalize_record = record.clone();
        let finalize_guard = Arc::clone(active_guard);
        let finalize_grant = grant.clone();
        let finalize_cancel = cancel.clone();
        #[cfg(test)]
        let before_commit = self.before_commit.clone();
        let finalize_res = tokio::task::spawn_blocking(move || {
            if finalize_grant.is_revoked() {
                return Err(FinalizeError::Egress(EgressError::Revoked));
            }
            if finalize_cancel.is_cancelled() {
                return Err(FinalizeError::Egress(EgressError::Cancelled));
            }
            finalize_record.sha256 = Some(digest);
            finalize_record.updated_at_ms = now_epoch_ms();
            store
                .upsert_download(&finalize_record)
                .map_err(FinalizeError::Core)?;

            #[cfg(test)]
            if let Some(hook) = before_commit {
                hook();
            }
            finalize_guard
                .begin_commit(&finalize_grant)
                .map_err(FinalizeError::Egress)?;
            std::fs::rename(&part_buf, &final_buf).map_err(FinalizeError::Io)?;
            let _ = File::open(&downloads_dir).and_then(|dir| dir.sync_all());

            finalize_record.status = DownloadStatus::Completed;
            finalize_record.error_code = None;
            finalize_record.updated_at_ms = now_epoch_ms();
            store
                .upsert_download(&finalize_record)
                .map_err(FinalizeError::Core)?;
            Ok(finalize_record)
        })
        .await
        .map_err(|e| CoreError::Storage(format!("download finalize task failed: {e}")))?;

        match finalize_res {
            Ok(completed) => Ok(completed),
            Err(FinalizeError::Io(io_err)) => Err(self
                .record_io_failure_async(&mut record, part_path, io_err, active_guard)
                .await),
            Err(FinalizeError::Egress(err)) => Err(self
                .record_egress_failure_async(&mut record, part_path, err, active_guard)
                .await),
            Err(FinalizeError::Core(err)) => Err(err),
        }
    }

    async fn upsert_download_async(
        &self,
        record: &DownloadRecord,
        active_guard: &Arc<ActiveDownloadGuard>,
    ) -> Result<(), CoreError> {
        let store = self.store.clone();
        let record = record.clone();
        let guard = Arc::clone(active_guard);
        tokio::task::spawn_blocking(move || {
            let _guard = guard;
            store.upsert_download(&record)
        })
        .await
        .map_err(|e| CoreError::Storage(format!("download upsert task failed: {e}")))?
    }

    async fn record_egress_failure_async(
        &self,
        record: &mut DownloadRecord,
        part_path: &Path,
        err: EgressError,
        active_guard: &Arc<ActiveDownloadGuard>,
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
            record.downloaded_bytes = 0;
            record.sha256 = None;
        }
        record.status = status;
        record.error_code = Some(code.to_string());
        record.updated_at_ms = now_epoch_ms();

        let store = self.store.clone();
        let part_buf = part_path.to_path_buf();
        let record_clone = record.clone();
        let guard = Arc::clone(active_guard);
        let _ = tokio::task::spawn_blocking(move || {
            let _guard = guard;
            if delete_part {
                let _ = std::fs::remove_file(&part_buf);
            }
            let _ = store.upsert_download(&record_clone);
        })
        .await;
        core_err
    }

    async fn record_io_failure_async(
        &self,
        record: &mut DownloadRecord,
        part_path: &Path,
        io_err: std::io::Error,
        active_guard: &Arc<ActiveDownloadGuard>,
    ) -> CoreError {
        record.downloaded_bytes = 0;
        record.sha256 = None;
        record.status = DownloadStatus::Failed;
        record.error_code = Some("io_error".to_string());
        record.updated_at_ms = now_epoch_ms();

        let store = self.store.clone();
        let part_buf = part_path.to_path_buf();
        let record_clone = record.clone();
        let guard = Arc::clone(active_guard);
        let _ = tokio::task::spawn_blocking(move || {
            let _guard = guard;
            let _ = std::fs::remove_file(&part_buf);
            let _ = store.upsert_download(&record_clone);
        })
        .await;
        CoreError::from(io_err)
    }
}

fn validated_paths_in_dir(
    downloads_dir: &Path,
    canonical_dir: &Path,
    raw_local_path: &str,
) -> Option<(PathBuf, PathBuf)> {
    if raw_local_path.is_empty()
        || raw_local_path.ends_with('/')
        || raw_local_path.ends_with('\\')
        || raw_local_path.ends_with("/.")
        || raw_local_path.ends_with("\\.")
        || raw_local_path.ends_with("/..")
        || raw_local_path.ends_with("\\..")
    {
        return None;
    }
    let raw = Path::new(raw_local_path);
    let Component::Normal(file_name) = raw.components().next_back()? else {
        return None;
    };
    if raw.file_name() != Some(file_name) {
        return None;
    }
    let parent = raw.parent()?;
    let parent_matches = if parent == downloads_dir || parent == canonical_dir {
        true
    } else if parent
        .components()
        .any(|c| matches!(c, Component::ParentDir))
    {
        false
    } else {
        std::fs::canonicalize(parent).ok().as_deref() == Some(canonical_dir)
    };
    if !parent_matches {
        return None;
    }

    let final_path = canonical_dir.join(file_name);
    let mut part_name = file_name.to_os_string();
    part_name.push(".part");
    let part_path = canonical_dir.join(part_name);
    Some((final_path, part_path))
}

fn recover_interrupted_for_media_blocking(
    store: &LibraryStore,
    downloads_dir: &Path,
    canonical_dir: &Path,
    active: &Arc<Mutex<HashMap<String, ActiveDownload>>>,
    media_id: &MediaId,
    owned_download_id: Option<&str>,
) -> Result<Option<DownloadRecord>, CoreError> {
    let records = store.downloads_for_media(media_id)?;
    let mut recovered_owned = None;
    for record in &records {
        if let Some(updated) = try_recover_record_blocking(
            store,
            downloads_dir,
            active,
            record,
            canonical_dir,
            owned_download_id,
        )? && Some(updated.id.as_str()) == owned_download_id
        {
            recovered_owned = Some(updated);
        }
    }
    Ok(recovered_owned)
}

fn try_recover_record_blocking(
    store: &LibraryStore,
    downloads_dir: &Path,
    active: &Arc<Mutex<HashMap<String, ActiveDownload>>>,
    record: &DownloadRecord,
    canonical_dir: &Path,
    owned_download_id: Option<&str>,
) -> Result<Option<DownloadRecord>, CoreError> {
    if matches!(
        record.status,
        DownloadStatus::Completed | DownloadStatus::Cancelled
    ) {
        return Ok(None);
    }

    let Some((final_path, part_path)) =
        validated_paths_in_dir(downloads_dir, canonical_dir, &record.local_path)
    else {
        return Ok(None);
    };

    // Atomically reserve this download ID + destination path so concurrent `download_stream`
    // or `delete_media_item` calls cannot race with recovery inspection or cleanup.
    let _recovery_guard = if Some(record.id.as_str()) == owned_download_id {
        None
    } else {
        let Some(guard) = reserve_active(active, &record.id, &record.media_id, &final_path, None)
        else {
            return Ok(None);
        };
        Some(guard)
    };

    // Re-read the authoritative SQLite row under the reservation guard in case another
    // caller completed, cancelled, or deleted the record just before reservation.
    let Some(record) = store.get_download(&record.id)? else {
        return Ok(None);
    };
    if matches!(
        record.status,
        DownloadStatus::Completed | DownloadStatus::Cancelled
    ) {
        return Ok(None);
    }
    let Some((fresh_final, fresh_part)) =
        validated_paths_in_dir(downloads_dir, canonical_dir, &record.local_path)
    else {
        return Ok(None);
    };
    if fresh_final != final_path || fresh_part != part_path {
        return Ok(None);
    }

    // If `.part` still exists, the atomic rename has not completed.
    match std::fs::symlink_metadata(&part_path) {
        Ok(_) => return Ok(None),
        Err(err) if err.kind() == ErrorKind::NotFound => {}
        Err(err) => return Err(CoreError::from(err)),
    }

    // Inspect `final_path` via `symlink_metadata` so symlinks are never followed.
    let meta = match std::fs::symlink_metadata(&final_path) {
        Ok(meta) => meta,
        Err(err) if err.kind() == ErrorKind::NotFound => {
            return Ok(None);
        }
        Err(err) => return Err(CoreError::from(err)),
    };

    if !meta.file_type().is_file() {
        if meta.file_type().is_symlink() {
            let _ = std::fs::remove_file(&final_path);
        }
        mark_corrupted_final(store, &record)?;
        return Ok(None);
    }

    let len = meta.len();
    let size_ok = if len == 0 {
        false
    } else if let Some(expected) = record.total_bytes {
        len == expected
    } else if record.downloaded_bytes > 0 {
        len == record.downloaded_bytes
    } else {
        record.sha256.is_some()
    };

    if !size_ok {
        let _ = std::fs::remove_file(&final_path);
        mark_corrupted_final(store, &record)?;
        return Ok(None);
    }

    let (computed_sha, streamed_len) = match sha256_file_streaming(&final_path) {
        Ok(pair) => pair,
        Err(err) if err.kind() == ErrorKind::NotFound => {
            return Ok(None);
        }
        Err(err) => return Err(CoreError::from(err)),
    };

    let hash_ok = match &record.sha256 {
        Some(expected_sha) => computed_sha.eq_ignore_ascii_case(expected_sha),
        None => true,
    };

    if streamed_len != len || !hash_ok {
        let _ = std::fs::remove_file(&final_path);
        mark_corrupted_final(store, &record)?;
        return Ok(None);
    }

    let mut updated = record;
    updated.status = DownloadStatus::Completed;
    updated.downloaded_bytes = len;
    updated.sha256 = Some(computed_sha);
    updated.error_code = None;
    updated.updated_at_ms = now_epoch_ms();
    store.upsert_download(&updated)?;
    Ok(Some(updated))
}

fn mark_corrupted_final(store: &LibraryStore, record: &DownloadRecord) -> Result<(), CoreError> {
    let mut failed = record.clone();
    failed.status = DownloadStatus::Failed;
    failed.error_code = Some(CORRUPTED_FINAL_FILE_ERROR_CODE.to_string());
    failed.downloaded_bytes = 0;
    failed.sha256 = None;
    failed.updated_at_ms = now_epoch_ms();
    store.upsert_download(&failed)?;
    Ok(())
}

fn sha256_file_streaming(path: &Path) -> std::io::Result<(String, u64)> {
    let mut file = File::open(path)?;
    if !file.metadata()?.file_type().is_file() {
        return Err(std::io::Error::new(
            ErrorKind::InvalidInput,
            "target is not a regular file",
        ));
    }
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 16 * 1024];
    let mut total_read = 0u64;
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
        total_read = total_read.saturating_add(n as u64);
    }
    Ok((hex::encode(hasher.finalize()), total_read))
}

fn open_part_and_hash_prefix(
    part_path: &Path,
    resume_from: u64,
) -> Result<(File, Sha256), std::io::Error> {
    let mut hasher = Sha256::new();
    let file = if resume_from > 0 {
        let link_meta = std::fs::symlink_metadata(part_path)?;
        if !link_meta.file_type().is_file() {
            return Err(std::io::Error::new(
                ErrorKind::InvalidInput,
                "partial download is not a regular file",
            ));
        }
        let mut file = OpenOptions::new().read(true).write(true).open(part_path)?;
        let meta = file.metadata()?;
        if !meta.file_type().is_file() {
            return Err(std::io::Error::new(
                ErrorKind::InvalidInput,
                "partial download is not a regular file",
            ));
        }
        if meta.len() != resume_from {
            return Err(std::io::Error::new(
                ErrorKind::InvalidData,
                format!(
                    "partial download length mismatch: expected {resume_from} bytes, found {}",
                    meta.len()
                ),
            ));
        }
        let mut buf = [0u8; 8192];
        let mut bytes_read = 0u64;
        loop {
            let n = file.read(&mut buf)?;
            if n == 0 {
                break;
            }
            hasher.update(&buf[..n]);
            bytes_read = bytes_read.saturating_add(n as u64);
        }
        if bytes_read != resume_from || file.metadata()?.len() != resume_from {
            return Err(std::io::Error::new(
                ErrorKind::InvalidData,
                format!(
                    "partial download changed during prefix hash: expected {resume_from} bytes, read {bytes_read}"
                ),
            ));
        }
        file.seek(SeekFrom::Start(resume_from))?;
        file
    } else {
        match std::fs::symlink_metadata(part_path) {
            Ok(meta) if !meta.file_type().is_file() => {
                return Err(std::io::Error::new(
                    ErrorKind::InvalidInput,
                    "partial download path is not a regular file",
                ));
            }
            Ok(_) => {}
            Err(err) if err.kind() == ErrorKind::NotFound => {}
            Err(err) => return Err(err),
        }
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

fn pick_download_stream(streams: Vec<Stream>, now_ms: i64) -> Option<Stream> {
    let audio = streams
        .into_iter()
        .filter(|stream| stream.is_progressive == Some(true) && stream.mime.starts_with("audio/"));
    crate::playback::resolver::pick_best_stream(audio, now_ms)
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

    #[test]
    fn download_ranks_only_unexpired_progressive_audio_with_urls() {
        let valid = Stream {
            url: "https://example.com/audio".into(),
            mime: "audio/webm".into(),
            codec: None,
            bitrate: Some(64_000),
            expires_at: Some(1_800_000_000_001),
            content_length: None,
            itag: None,
            is_progressive: Some(true),
        };
        let high = Stream {
            bitrate: Some(160_000),
            ..valid.clone()
        };
        let mut streams = vec![
            Stream {
                expires_at: Some(1_800_000_000),
                ..high.clone()
            },
            Stream {
                mime: "video/webm".into(),
                ..high.clone()
            },
            Stream {
                is_progressive: Some(false),
                ..high.clone()
            },
            Stream {
                url: String::new(),
                ..high
            },
        ];
        assert!(pick_download_stream(streams.clone(), 1_800_000_000_000).is_none());
        streams.push(valid);
        assert_eq!(
            pick_download_stream(streams, 1_800_000_000_000)
                .unwrap()
                .bitrate,
            Some(64_000)
        );
    }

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
    async fn download_id_cannot_be_rebound_to_another_media() {
        let store = LibraryStore::open_in_memory().unwrap();
        let first = insert_dummy_track(&store);
        let second = insert_dummy_track(&store);
        let dir = TempDirGuard::new("vehicoule-dl-owner");
        let manager = DownloadManager::new(store.clone(), dir.path()).unwrap();
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let bytes = b"first media".to_vec();
        let params = DownloadParams {
            download_id: "download".into(),
            media_id: first.clone(),
            plugin_id: "org.vehicoule.ytm".into(),
            provider_item_id: "item".into(),
            source_url: serve_range(bytes.clone(), "v1").await,
            file_name: "track.opus".into(),
            expected_identity: None,
        };
        let completed = manager
            .download_stream(params.clone(), &egress, GrantToken::new())
            .await
            .unwrap();
        let result = manager
            .download_stream(
                DownloadParams {
                    media_id: second,
                    ..params
                },
                &egress,
                GrantToken::new(),
            )
            .await;
        assert!(matches!(result, Err(CoreError::InvalidInput(_))));
        assert_eq!(
            store.get_download("download").unwrap().unwrap().media_id,
            first
        );
        assert_eq!(std::fs::read(&completed.local_path).unwrap(), bytes);
        assert!(manager.has_download(&first).unwrap());
        std::fs::write(&completed.local_path, b"short").unwrap();
        assert!(!manager.has_download(&first).unwrap());
        std::fs::remove_file(&completed.local_path).unwrap();
        assert!(!manager.has_download(&first).unwrap());
    }

    #[tokio::test]
    async fn pending_download_removal_is_completed_after_reopen() {
        let dir = TempDirGuard::new("vehicoule-dl-delete");
        let database = dir.path().join("library.sqlite");
        let downloads = dir.path().join("downloads");
        let store = LibraryStore::open(&database).unwrap();
        let media_id = insert_dummy_track(&store);
        let manager = DownloadManager::new(store.clone(), &downloads).unwrap();
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let bytes = b"offline media";
        let completed = manager
            .download_stream(
                DownloadParams {
                    download_id: "download".into(),
                    media_id: media_id.clone(),
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: "item".into(),
                    source_url: serve_range(bytes.to_vec(), "v1").await,
                    file_name: "track.opus".into(),
                    expected_identity: None,
                },
                &egress,
                GrantToken::new(),
            )
            .await
            .unwrap();
        // Simulate exit after the delete transaction and before filesystem cleanup.
        assert!(store.delete_media_item(&media_id).unwrap());
        assert!(Path::new(&completed.local_path).exists());
        drop(manager);
        drop(store);

        let reopened = LibraryStore::open(database).unwrap();
        let _manager = DownloadManager::new(reopened.clone(), downloads).unwrap();
        assert!(!Path::new(&completed.local_path).exists());
        assert!(reopened.pending_download_removals().unwrap().is_empty());
    }

    #[tokio::test]
    async fn partial_bytes_without_a_validator_are_replaced() {
        let store = LibraryStore::open_in_memory().unwrap();
        let media_id = insert_dummy_track(&store);
        let dir = TempDirGuard::new("vehicoule-dl-unverified");
        let manager = DownloadManager::new(store, dir.path()).unwrap();
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let (_, part_path) = manager.paths_for("download", "track.opus");
        std::fs::write(&part_path, b"wrong").unwrap();
        let bytes = b"verified new media".to_vec();
        let completed = manager
            .download_stream(
                DownloadParams {
                    download_id: "download".into(),
                    media_id,
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: "item".into(),
                    source_url: serve_range(bytes.clone(), "v2").await,
                    file_name: "track.opus".into(),
                    expected_identity: None,
                },
                &egress,
                GrantToken::new(),
            )
            .await
            .unwrap();
        assert_eq!(std::fs::read(completed.local_path).unwrap(), bytes);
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
        let bad_url = serve_range(payload.clone(), "v2-different").await;
        // Pre-seed partial file + persisted ResourceIdentity in SQLite to test cross-restart resume.
        std::fs::write(&part_path, &payload[..10]).unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-1".into(),
                media_id: media_id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid1".into(),
                source_url: bad_url.clone(),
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
        let url = serve_range(payload.clone(), "v1").await;
        let mut fixture = store.get_download("dl-1").unwrap().unwrap();
        fixture.source_url.clone_from(&url);
        store.upsert_download(&fixture).unwrap();
        let restarted_mgr = DownloadManager::new(store.clone(), dir.path()).unwrap();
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

    #[test]
    fn commit_rejects_late_cancellation_but_keeps_path_reserved() {
        let store = LibraryStore::open_in_memory().unwrap();
        let media_id = insert_dummy_track(&store);
        let dir = TempDirGuard::new("vehicoule-dl-committing");
        let manager = DownloadManager::new(store, dir.path()).unwrap();
        let reserve = || manager.reserve_download("dl", &media_id, "song", GrantToken::new());
        let execution = reserve().unwrap();
        execution
            .active_guard
            .begin_commit(&execution.grant)
            .unwrap();
        assert!(!manager.cancel("dl"));
        assert!(!manager.cancel_downloads_for_media(&media_id));
        assert!(reserve().is_err());
        drop(execution);
        assert!(reserve().is_ok());
    }

    #[tokio::test]
    async fn cancellation_after_integrity_write_prevents_rename() {
        let store = LibraryStore::open_in_memory().unwrap();
        let media_id = insert_dummy_track(&store);
        let dir = TempDirGuard::new("vehicoule-dl-commit");
        let mut manager = DownloadManager::new(store.clone(), dir.path()).unwrap();
        let (final_path, part_path) = manager.paths_for("download", "track.opus");
        let (ready, mut waiting) = mpsc::channel(1);
        let (release, resume) = std::sync::mpsc::channel();
        let resume = Mutex::new(resume);
        let timeout = Duration::from_secs(5);
        manager.before_commit = Some(Arc::new(move || {
            ready.blocking_send(()).unwrap();
            resume.lock().unwrap().recv_timeout(timeout).unwrap();
        }));
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let params = DownloadParams {
            download_id: "download".into(),
            media_id: media_id.clone(),
            plugin_id: "provider".into(),
            provider_item_id: "item".into(),
            source_url: serve_range(b"media".to_vec(), "v1").await,
            file_name: "track.opus".into(),
            expected_identity: None,
        };
        let cancel = async {
            waiting.recv().await.unwrap();
            assert!(
                store
                    .get_download("download")
                    .unwrap()
                    .unwrap()
                    .sha256
                    .is_some()
            );
            assert!(manager.cancel_downloads_for_media(&media_id));
            release.send(()).unwrap();
        };
        let transfer = manager.download_stream(params, &egress, GrantToken::new());
        let (result, ()) = tokio::time::timeout(timeout, async { tokio::join!(transfer, cancel) })
            .await
            .unwrap();
        assert!(matches!(result, Err(CoreError::DownloadCancelled)));
        assert!(!part_path.exists() && !final_path.exists());
        assert_eq!(
            store.get_download("download").unwrap().unwrap().status,
            DownloadStatus::Cancelled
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

    struct OfflineEmptyGateway;

    impl crate::gateway::ProviderGateway for OfflineEmptyGateway {
        fn active_providers(&self) -> Vec<crate::gateway::ProviderDescriptor> {
            Vec::new()
        }

        fn search<'a>(
            &'a self,
            _: &'a str,
            _: vehicoule_contract::SearchInput,
            _: CallCancel,
        ) -> crate::gateway::BoxFuture<'a, Result<vehicoule_contract::SearchOutput, CoreError>>
        {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn catalog_home<'a>(
            &'a self,
            _: &'a str,
            _: vehicoule_contract::CatalogHomeInput,
            _: CallCancel,
        ) -> crate::gateway::BoxFuture<'a, Result<vehicoule_contract::CatalogHomeOutput, CoreError>>
        {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn catalog_album<'a>(
            &'a self,
            _: &'a str,
            _: vehicoule_contract::CatalogAlbumInput,
            _: CallCancel,
        ) -> crate::gateway::BoxFuture<'a, Result<vehicoule_contract::CatalogAlbumOutput, CoreError>>
        {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn catalog_artist<'a>(
            &'a self,
            _: &'a str,
            _: vehicoule_contract::CatalogArtistInput,
            _: CallCancel,
        ) -> crate::gateway::BoxFuture<'a, Result<vehicoule_contract::CatalogArtistOutput, CoreError>>
        {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn catalog_playlist<'a>(
            &'a self,
            _: &'a str,
            _: vehicoule_contract::CatalogPlaylistInput,
            _: CallCancel,
        ) -> crate::gateway::BoxFuture<
            'a,
            Result<vehicoule_contract::CatalogPlaylistOutput, CoreError>,
        > {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn candidates<'a>(
            &'a self,
            _: &'a str,
            _: vehicoule_contract::CandidatesInput,
            _: CallCancel,
        ) -> crate::gateway::BoxFuture<'a, Result<vehicoule_contract::CandidatesOutput, CoreError>>
        {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn resolve<'a>(
            &'a self,
            _: &'a str,
            _: vehicoule_contract::ResolveInput,
            _: CallCancel,
        ) -> crate::gateway::BoxFuture<'a, Result<vehicoule_contract::ResolveOutput, CoreError>>
        {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn lyrics<'a>(
            &'a self,
            _: &'a str,
            _: vehicoule_contract::LyricsInput,
            _: CallCancel,
        ) -> crate::gateway::BoxFuture<'a, Result<vehicoule_contract::LyricsOutput, CoreError>>
        {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn lyrics_search<'a>(
            &'a self,
            _: &'a str,
            _: vehicoule_contract::LyricsSearchInput,
            _: CallCancel,
        ) -> crate::gateway::BoxFuture<'a, Result<vehicoule_contract::LyricsSearchOutput, CoreError>>
        {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn egress_for(&self, _: &str) -> Option<(EgressClient, GrantToken)> {
            None
        }
    }

    struct OfflineRecordingBackend {
        loaded_local_files: Mutex<Vec<(PathBuf, Option<PathBuf>)>>,
        events_tx: tokio::sync::broadcast::Sender<crate::playback::BackendEvent>,
        playhead_tx: tokio::sync::watch::Sender<crate::playback::PlayheadSnapshot>,
    }

    impl OfflineRecordingBackend {
        fn new() -> Self {
            let (events_tx, _) = tokio::sync::broadcast::channel(16);
            let (playhead_tx, _) =
                tokio::sync::watch::channel(crate::playback::PlayheadSnapshot::default());
            Self {
                loaded_local_files: Mutex::new(Vec::new()),
                events_tx,
                playhead_tx,
            }
        }
    }

    impl crate::playback::PlaybackBackend for OfflineRecordingBackend {
        fn load(
            &self,
            load_id: u64,
            source: crate::playback::PlaybackSource,
            _start_paused: bool,
            _start_position_ms: u64,
        ) -> Result<(), CoreError> {
            if let crate::playback::PlaybackSource::LocalFile { path, allowed_root } = source {
                self.loaded_local_files
                    .lock()
                    .unwrap()
                    .push((path, allowed_root));
            }
            let _ = self
                .events_tx
                .send(crate::playback::BackendEvent::Loaded(load_id));
            let _ = self
                .events_tx
                .send(crate::playback::BackendEvent::StateChanged(
                    load_id,
                    crate::playback::PlaybackState::Playing,
                ));
            Ok(())
        }

        fn play(&self) -> Result<(), CoreError> {
            Ok(())
        }

        fn pause(&self) -> Result<(), CoreError> {
            Ok(())
        }

        fn stop(&self) -> Result<(), CoreError> {
            Ok(())
        }

        fn seek(&self, _position_ms: u64) -> Result<(), CoreError> {
            Ok(())
        }

        fn set_volume(&self, _volume: f32) -> Result<(), CoreError> {
            Ok(())
        }

        fn subscribe_events(
            &self,
        ) -> tokio::sync::broadcast::Receiver<crate::playback::BackendEvent> {
            self.events_tx.subscribe()
        }

        fn playhead_watch(
            &self,
        ) -> tokio::sync::watch::Receiver<crate::playback::PlayheadSnapshot> {
            self.playhead_tx.subscribe()
        }
    }

    async fn wait_player_state<F>(
        rx: &mut tokio::sync::watch::Receiver<crate::snapshots::PlayerSnapshot>,
        mut pred: F,
    ) -> crate::snapshots::PlayerSnapshot
    where
        F: FnMut(&crate::snapshots::PlayerSnapshot) -> bool,
    {
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                {
                    let cur = rx.borrow();
                    if pred(&cur) {
                        return cur.clone();
                    }
                }
                rx.changed().await.expect("player watch channel open");
            }
        })
        .await
        .expect("timed out waiting for player snapshot")
    }

    #[tokio::test]
    async fn crash_after_rename_recovers_on_reopen_and_plays_offline_without_providers() {
        let root = TempDirGuard::new("vehicoule-dl-crash-recover");
        let db_path = root.path().join("library.sqlite");
        let downloads_dir = root.path().join("downloads");
        std::fs::create_dir_all(&downloads_dir).unwrap();

        let payload = b"CRASH-SAFE-FINALIZED-OFFLINE-OPUS-BYTES-0123456789".to_vec();
        let expected_sha = hex::encode(Sha256::digest(&payload));

        // Phase 1: simulate a process crash right after `rename(part_path, final_path)` while
        // SQLite holds the pre-rename `Downloading` row with persisted `sha256` and byte count.
        let (media_id, final_path) = {
            let store = LibraryStore::open(&db_path).unwrap();
            let media_id = insert_dummy_track(&store);
            let mgr = DownloadManager::new(store.clone(), &downloads_dir).unwrap();
            let (final_path, part_path) = mgr.paths_for("dl-crash-1", "album-track.opus");

            std::fs::write(&part_path, &payload).unwrap();
            store
                .upsert_download(&DownloadRecord {
                    id: "dl-crash-1".into(),
                    media_id: media_id.clone(),
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: "vid-crash-1".into(),
                    source_url: "https://example.invalid/album-track.opus".into(),
                    local_path: final_path.to_string_lossy().to_string(),
                    total_bytes: Some(payload.len() as u64),
                    downloaded_bytes: payload.len() as u64,
                    etag: Some("\"etag-crash\"".into()),
                    last_modified: None,
                    sha256: Some(expected_sha.clone()),
                    status: DownloadStatus::Downloading,
                    error_code: None,
                    updated_at_ms: 100,
                })
                .unwrap();

            std::fs::rename(&part_path, &final_path).unwrap();
            // Simulated crash before the `Completed` SQLite upsert.
            assert!(!part_path.exists());
            assert!(final_path.exists());
            (media_id, final_path)
        };

        // Phase 2: reopen store & DownloadManager with zero network/providers.
        let reopened_store = LibraryStore::open(&db_path).unwrap();
        let _reopened_mgr = DownloadManager::new(reopened_store.clone(), &downloads_dir).unwrap();

        let recovered = reopened_store.get_download("dl-crash-1").unwrap().unwrap();
        assert_eq!(recovered.status, DownloadStatus::Completed);
        assert_eq!(recovered.downloaded_bytes, payload.len() as u64);
        assert_eq!(recovered.sha256.as_deref(), Some(expected_sha.as_str()));
        assert_eq!(recovered.error_code, None);

        // Phase 3: verify offline playback resolves and plays the recovered local file without any provider.
        let item = reopened_store.get_media_item(&media_id).unwrap().unwrap();
        let backend = Arc::new(OfflineRecordingBackend::new());
        let hub = crate::snapshots::SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();
        let coord = crate::playback::PlaybackCoordinator::spawn(
            reopened_store,
            Arc::new(OfflineEmptyGateway),
            backend.clone(),
            hub,
            crate::playback::CoordinatorConfig {
                allowed_local_roots: vec![downloads_dir.clone()],
                ..crate::playback::CoordinatorConfig::default()
            },
        );

        coord.set_queue(vec![item], 0).await.unwrap();
        wait_player_state(&mut player_rx, |s| {
            s.state == crate::playback::PlaybackState::Playing
        })
        .await;

        let loaded = backend.loaded_local_files.lock().unwrap().clone();
        assert_eq!(loaded.len(), 1);
        assert_eq!(loaded[0].0, std::fs::canonicalize(&final_path).unwrap());
        assert_eq!(loaded[0].1.as_deref(), Some(downloads_dir.as_path()));
        coord.shutdown().await.unwrap();
    }

    #[test]
    fn legacy_m1_record_without_sha256_recovers_and_backfills_digest() {
        let store = LibraryStore::open_in_memory().unwrap();
        let media_id = insert_dummy_track(&store);
        let dir = TempDirGuard::new("vehicoule-dl-legacy-m1");
        std::fs::create_dir_all(dir.path()).unwrap();

        let payload = b"LEGACY-M1-AUDIO-PAYLOAD-WITHOUT-PRE-PERSISTED-SHA".to_vec();
        let expected_sha = hex::encode(Sha256::digest(&payload));

        let initial_mgr = DownloadManager::new(store.clone(), dir.path()).unwrap();
        let (final_path, _part_path) = initial_mgr.paths_for("dl-legacy-1", "legacy.opus");
        std::fs::write(&final_path, &payload).unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-legacy-1".into(),
                media_id: media_id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-legacy".into(),
                source_url: "https://example.invalid/legacy.opus".into(),
                local_path: final_path.to_string_lossy().to_string(),
                total_bytes: Some(payload.len() as u64),
                downloaded_bytes: 0,
                etag: None,
                last_modified: None,
                sha256: None,
                status: DownloadStatus::Downloading,
                error_code: None,
                updated_at_ms: 42,
            })
            .unwrap();

        let _reopened = DownloadManager::new(store.clone(), dir.path()).unwrap();
        let recovered = store.get_download("dl-legacy-1").unwrap().unwrap();
        assert_eq!(recovered.status, DownloadStatus::Completed);
        assert_eq!(recovered.downloaded_bytes, payload.len() as u64);
        assert_eq!(recovered.sha256.as_deref(), Some(expected_sha.as_str()));
        assert_eq!(recovered.error_code, None);
        assert_eq!(
            store
                .completed_downloads_for_media(&media_id)
                .unwrap()
                .len(),
            1
        );
    }

    #[test]
    fn recovery_is_idempotent_across_repeated_invocations() {
        let store = LibraryStore::open_in_memory().unwrap();
        let media_id = insert_dummy_track(&store);
        let dir = TempDirGuard::new("vehicoule-dl-idempotent");
        let mgr = DownloadManager::new(store.clone(), dir.path()).unwrap();

        let payload = b"IDEMPOTENT-RECOVERY-PAYLOAD-BYTES".to_vec();
        let expected_sha = hex::encode(Sha256::digest(&payload));
        let (final_path, _) = mgr.paths_for("dl-idem", "idem.opus");
        std::fs::write(&final_path, &payload).unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-idem".into(),
                media_id,
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-idem".into(),
                source_url: "https://example.invalid/idem.opus".into(),
                local_path: final_path.to_string_lossy().to_string(),
                total_bytes: Some(payload.len() as u64),
                downloaded_bytes: payload.len() as u64,
                etag: None,
                last_modified: None,
                sha256: Some(expected_sha.clone()),
                status: DownloadStatus::Downloading,
                error_code: None,
                updated_at_ms: 10,
            })
            .unwrap();

        assert_eq!(mgr.recover_interrupted_finalizations().unwrap(), 1);
        let after_first = store.get_download("dl-idem").unwrap().unwrap();
        assert_eq!(after_first.status, DownloadStatus::Completed);
        assert_eq!(after_first.sha256.as_deref(), Some(expected_sha.as_str()));

        assert_eq!(mgr.recover_interrupted_finalizations().unwrap(), 0);
        assert_eq!(mgr.recover_interrupted_finalizations().unwrap(), 0);
        let after_repeat = store.get_download("dl-idem").unwrap().unwrap();
        assert_eq!(after_repeat, after_first);
        assert_eq!(std::fs::read(&final_path).unwrap(), payload);
    }

    #[tokio::test]
    async fn truncated_corrupted_and_untrusted_final_files_are_excluded_and_removed() {
        let store = LibraryStore::open_in_memory().unwrap();
        let dir = TempDirGuard::new("vehicoule-dl-corrupted");
        let mgr = DownloadManager::new(store.clone(), dir.path()).unwrap();

        let valid_payload = b"EXPECTED-FULL-AUDIO-PAYLOAD-1234567890".to_vec();
        let valid_sha = hex::encode(Sha256::digest(&valid_payload));

        // 1. Truncated final file (`len < total_bytes`).
        let media_trunc = insert_dummy_track(&store);
        let (trunc_path, _) = mgr.paths_for("dl-trunc", "trunc.opus");
        std::fs::write(&trunc_path, &valid_payload[..10]).unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-trunc".into(),
                media_id: media_trunc.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-trunc".into(),
                source_url: "https://example.invalid/trunc.opus".into(),
                local_path: trunc_path.to_string_lossy().to_string(),
                total_bytes: Some(valid_payload.len() as u64),
                downloaded_bytes: valid_payload.len() as u64,
                etag: None,
                last_modified: None,
                sha256: Some(valid_sha.clone()),
                status: DownloadStatus::Downloading,
                error_code: None,
                updated_at_ms: 1,
            })
            .unwrap();

        // 2. Same-size byte-corrupted final file (`sha256` mismatch).
        let media_corrupt = insert_dummy_track(&store);
        let (corrupt_path, _) = mgr.paths_for("dl-corrupt", "corrupt.opus");
        let mut flipped = valid_payload.clone();
        flipped[0] ^= 0xFF;
        std::fs::write(&corrupt_path, &flipped).unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-corrupt".into(),
                media_id: media_corrupt.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-corrupt".into(),
                source_url: "https://example.invalid/corrupt.opus".into(),
                local_path: corrupt_path.to_string_lossy().to_string(),
                total_bytes: Some(valid_payload.len() as u64),
                downloaded_bytes: valid_payload.len() as u64,
                etag: None,
                last_modified: None,
                sha256: Some(valid_sha),
                status: DownloadStatus::Downloading,
                error_code: None,
                updated_at_ms: 1,
            })
            .unwrap();

        // 3. Zero-progress legacy record with stray final file (no size and no sha256).
        let media_stray = insert_dummy_track(&store);
        let (stray_path, _) = mgr.paths_for("dl-stray", "stray.opus");
        std::fs::write(&stray_path, b"stray-untrusted-bytes").unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-stray".into(),
                media_id: media_stray.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-stray".into(),
                source_url: "https://example.invalid/stray.opus".into(),
                local_path: stray_path.to_string_lossy().to_string(),
                total_bytes: None,
                downloaded_bytes: 0,
                etag: None,
                last_modified: None,
                sha256: None,
                status: DownloadStatus::Downloading,
                error_code: None,
                updated_at_ms: 1,
            })
            .unwrap();

        assert_eq!(mgr.recover_interrupted_finalizations().unwrap(), 0);
        // Repeated recovery remains idempotent after cleanup.
        assert_eq!(mgr.recover_interrupted_finalizations().unwrap(), 0);

        for (dl_id, path, media_id) in [
            ("dl-trunc", &trunc_path, &media_trunc),
            ("dl-corrupt", &corrupt_path, &media_corrupt),
            ("dl-stray", &stray_path, &media_stray),
        ] {
            assert!(!path.exists(), "bad file {dl_id} must be removed");
            let rec = store.get_download(dl_id).unwrap().unwrap();
            assert_eq!(rec.status, DownloadStatus::Failed);
            assert_eq!(
                rec.error_code.as_deref(),
                Some(CORRUPTED_FINAL_FILE_ERROR_CODE)
            );
            assert_eq!(rec.downloaded_bytes, 0);
            assert_eq!(rec.sha256, None);
            assert!(
                store
                    .completed_downloads_for_media(media_id)
                    .unwrap()
                    .is_empty()
            );
        }

        // Verify offline playback rejects the corrupted/truncated items instead of playing them.
        for media_id in [media_trunc, media_corrupt] {
            let item = store.get_media_item(&media_id).unwrap().unwrap();
            let backend = Arc::new(OfflineRecordingBackend::new());
            let hub = crate::snapshots::SnapshotHub::new();
            let mut player_rx = hub.subscribe_player();
            let coord = crate::playback::PlaybackCoordinator::spawn(
                store.clone(),
                Arc::new(OfflineEmptyGateway),
                backend.clone(),
                hub,
                crate::playback::CoordinatorConfig {
                    allowed_local_roots: vec![dir.path().to_path_buf()],
                    ..crate::playback::CoordinatorConfig::default()
                },
            );
            coord.set_queue(vec![item], 0).await.unwrap();
            let err_snap = wait_player_state(&mut player_rx, |s| {
                s.state == crate::playback::PlaybackState::Error
            })
            .await;
            assert!(matches!(
                err_snap.last_error,
                Some(CoreError::NoActiveProvider)
            ));
            assert!(backend.loaded_local_files.lock().unwrap().is_empty());
            coord.shutdown().await.unwrap();
        }
    }

    #[test]
    fn recovery_refuses_symlinks_and_path_traversal_outside_downloads_dir() {
        let root = TempDirGuard::new("vehicoule-dl-escape-recover");
        let downloads_dir = root.path().join("downloads");
        let outside_dir = root.path().join("outside");
        std::fs::create_dir_all(&downloads_dir).unwrap();
        std::fs::create_dir_all(&outside_dir).unwrap();

        let outside_file = outside_dir.join("secret.opus");
        let secret_bytes = b"OUTSIDE-SECRET-FILE-MUST-NOT-BE-TOUCHED".to_vec();
        let secret_sha = hex::encode(Sha256::digest(&secret_bytes));
        std::fs::write(&outside_file, &secret_bytes).unwrap();

        let store = LibraryStore::open_in_memory().unwrap();
        let mgr = DownloadManager::new(store.clone(), &downloads_dir).unwrap();

        // 1. Path traversal attempting to escape `downloads_dir`.
        let media_trav = insert_dummy_track(&store);
        let traversal_path = downloads_dir.join("..").join("outside").join("secret.opus");
        store
            .upsert_download(&DownloadRecord {
                id: "dl-trav".into(),
                media_id: media_trav,
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-trav".into(),
                source_url: "https://example.invalid/secret.opus".into(),
                local_path: traversal_path.to_string_lossy().to_string(),
                total_bytes: Some(secret_bytes.len() as u64),
                downloaded_bytes: secret_bytes.len() as u64,
                etag: None,
                last_modified: None,
                sha256: Some(secret_sha.clone()),
                status: DownloadStatus::Downloading,
                error_code: None,
                updated_at_ms: 1,
            })
            .unwrap();

        // 2. Symlink inside `downloads_dir` pointing outside.
        #[cfg(unix)]
        let symlink_path = {
            let media_sym = insert_dummy_track(&store);
            let (sym_path, _) = mgr.paths_for("dl-sym", "link.opus");
            std::os::unix::fs::symlink(&outside_file, &sym_path).unwrap();
            store
                .upsert_download(&DownloadRecord {
                    id: "dl-sym".into(),
                    media_id: media_sym,
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: "vid-sym".into(),
                    source_url: "https://example.invalid/link.opus".into(),
                    local_path: sym_path.to_string_lossy().to_string(),
                    total_bytes: Some(secret_bytes.len() as u64),
                    downloaded_bytes: secret_bytes.len() as u64,
                    etag: None,
                    last_modified: None,
                    sha256: Some(secret_sha),
                    status: DownloadStatus::Downloading,
                    error_code: None,
                    updated_at_ms: 1,
                })
                .unwrap();
            sym_path
        };

        assert_eq!(mgr.recover_interrupted_finalizations().unwrap(), 0);
        assert_eq!(
            store.get_download("dl-trav").unwrap().unwrap().status,
            DownloadStatus::Downloading
        );
        #[cfg(unix)]
        {
            assert!(
                std::fs::symlink_metadata(&symlink_path).is_err(),
                "symlink entry inside downloads_dir should be removed"
            );
            let sym_rec = store.get_download("dl-sym").unwrap().unwrap();
            assert_eq!(sym_rec.status, DownloadStatus::Failed);
            assert_eq!(
                sym_rec.error_code.as_deref(),
                Some(CORRUPTED_FINAL_FILE_ERROR_CODE)
            );
        }
        // Outside target must remain completely untouched.
        assert_eq!(std::fs::read(&outside_file).unwrap(), secret_bytes);
    }

    #[tokio::test]
    async fn download_stream_recovers_interrupted_finalization_without_network() {
        let store = LibraryStore::open_in_memory().unwrap();
        let media_id = insert_dummy_track(&store);
        let dir = TempDirGuard::new("vehicoule-dl-resume-recover");
        let mgr = DownloadManager::new(store.clone(), dir.path()).unwrap();

        let payload = b"ALREADY-RENAMED-BEFORE-SQLITE-COMMIT".to_vec();
        let expected_sha = hex::encode(Sha256::digest(&payload));
        let (final_path, _) = mgr.paths_for("dl-resume-recover", "track.opus");
        std::fs::write(&final_path, &payload).unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-resume-recover".into(),
                media_id: media_id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-rr".into(),
                source_url: "http://127.0.0.1:1/unreachable.opus".into(),
                local_path: final_path.to_string_lossy().to_string(),
                total_bytes: Some(payload.len() as u64),
                downloaded_bytes: payload.len() as u64,
                etag: None,
                last_modified: None,
                sha256: Some(expected_sha.clone()),
                status: DownloadStatus::Downloading,
                error_code: None,
                updated_at_ms: 1,
            })
            .unwrap();

        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let rec = mgr
            .download_stream(
                DownloadParams {
                    download_id: "dl-resume-recover".into(),
                    media_id,
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: "vid-rr".into(),
                    source_url: "http://127.0.0.1:1/unreachable.opus".into(),
                    file_name: "track.opus".into(),
                    expected_identity: None,
                },
                &egress,
                GrantToken::new(),
            )
            .await
            .expect("should recover already-renamed file without touching network");

        assert_eq!(rec.status, DownloadStatus::Completed);
        assert_eq!(rec.downloaded_bytes, payload.len() as u64);
        assert_eq!(rec.sha256.as_deref(), Some(expected_sha.as_str()));
    }

    #[test]
    fn open_part_and_hash_prefix_rejects_mismatched_length_and_seeks_to_resume_offset() {
        let dir = TempDirGuard::new("vehicoule-dl-prefix-check");
        std::fs::create_dir_all(dir.path()).unwrap();
        let part_path = dir.path().join("track.opus.part");
        let prefix = b"0123456789";
        std::fs::write(&part_path, prefix).unwrap();

        // Matching length succeeds, hashes exact prefix, and positions the single handle at offset.
        let (mut file, hasher) = open_part_and_hash_prefix(&part_path, prefix.len() as u64)
            .expect("matching prefix must succeed");
        assert_eq!(
            hex::encode(hasher.finalize()),
            hex::encode(Sha256::digest(prefix))
        );
        assert_eq!(file.stream_position().unwrap(), prefix.len() as u64);

        // Truncated or grown `.part` relative to requested resume offset must fail closed.
        let err_short = open_part_and_hash_prefix(&part_path, (prefix.len() + 4) as u64)
            .expect_err("truncated .part must fail");
        assert_eq!(err_short.kind(), ErrorKind::InvalidData);

        let err_long = open_part_and_hash_prefix(&part_path, (prefix.len() - 2) as u64)
            .expect_err("extended .part must fail");
        assert_eq!(err_long.kind(), ErrorKind::InvalidData);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 1)]
    async fn download_manager_offloads_io_and_serializes_recovery_against_active_downloads() {
        let store = LibraryStore::open_in_memory().unwrap();
        let media_id = insert_dummy_track(&store);
        let dir = TempDirGuard::new("vehicoule-dl-async-offload");
        let mgr = Arc::new(DownloadManager::new(store.clone(), dir.path()).unwrap());

        // Seed an active reservation for `dl-race` while a corrupted final file exists on disk:
        // recovery must skip the reserved record instead of deleting/mutating an active download.
        let (final_path, _) = mgr.paths_for("dl-race", "race.opus");
        let canonical_final = mgr.canonical_final_path_for("dl-race", "race.opus");
        std::fs::write(&final_path, b"in-flight-or-corrupt").unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-race".into(),
                media_id: media_id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-race".into(),
                source_url: "http://127.0.0.1:1/race.opus".into(),
                local_path: final_path.to_string_lossy().to_string(),
                total_bytes: Some(20),
                downloaded_bytes: 20,
                etag: None,
                last_modified: None,
                sha256: Some(
                    "0000000000000000000000000000000000000000000000000000000000000000".into(),
                ),
                status: DownloadStatus::Downloading,
                error_code: None,
                updated_at_ms: 1,
            })
            .unwrap();
        {
            let _guard = reserve_active(
                &mgr.active,
                "dl-race",
                &media_id,
                &canonical_final,
                Some(CallCancel::new()),
            )
            .expect("reserve active slot");
            assert_eq!(mgr.recover_interrupted_finalizations().unwrap(), 0);
            assert!(
                final_path.exists(),
                "recovery must not touch a download reserved in active map"
            );
            assert_eq!(
                store.get_download("dl-race").unwrap().unwrap().status,
                DownloadStatus::Downloading
            );
        }

        // Now run a real streaming download over loopback while concurrently ticking an async
        // heartbeat task on the 1-worker runtime to verify bounded writer offloading keeps the
        // worker responsive.
        let payload: Vec<u8> = (0..(128 * 1024)).map(|i| (i % 251) as u8).collect();
        let expected_sha = hex::encode(Sha256::digest(&payload));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server_payload = payload.clone();
        tokio::spawn(async move {
            use tokio::io::{AsyncReadExt, AsyncWriteExt};
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut req_buf = [0u8; 1024];
                let _ = sock.read(&mut req_buf).await;
                let header = format!(
                    "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-{}/{}\r\nETag: \"stream-1\"\r\nContent-Length: {}\r\n\r\n",
                    server_payload.len() - 1,
                    server_payload.len(),
                    server_payload.len()
                );
                let _ = sock.write_all(header.as_bytes()).await;
                for chunk in server_payload.chunks(8192) {
                    let _ = sock.write_all(chunk).await;
                    tokio::task::yield_now().await;
                }
                let _ = sock.shutdown().await;
            }
        });

        let heartbeat_stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let heartbeat_ticks = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let hb_stop = Arc::clone(&heartbeat_stop);
        let hb_ticks = Arc::clone(&heartbeat_ticks);
        let heartbeat = tokio::spawn(async move {
            while !hb_stop.load(std::sync::atomic::Ordering::Acquire) {
                hb_ticks.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                tokio::task::yield_now().await;
            }
        });

        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let dl_media = insert_dummy_track(&store);
        let rec = mgr
            .download_stream(
                DownloadParams {
                    download_id: "dl-stream-offload".into(),
                    media_id: dl_media,
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: "vid-stream".into(),
                    source_url: format!("http://{addr}/audio.opus"),
                    file_name: "stream.opus".into(),
                    expected_identity: None,
                },
                &egress,
                GrantToken::new(),
            )
            .await
            .expect("streaming download must succeed");

        heartbeat_stop.store(true, std::sync::atomic::Ordering::Release);
        heartbeat.await.unwrap();
        assert!(
            heartbeat_ticks.load(std::sync::atomic::Ordering::Relaxed) > 0,
            "async heartbeat must progress concurrently while download streams"
        );
        assert_eq!(rec.status, DownloadStatus::Completed);
        assert_eq!(rec.downloaded_bytes, payload.len() as u64);
        assert_eq!(rec.sha256.as_deref(), Some(expected_sha.as_str()));
        assert_eq!(std::fs::read(&rec.local_path).unwrap(), payload);
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn canonical_active_path_blocks_cross_id_recovery_and_pending_removal_via_symlink_dir() {
        use std::os::unix::fs::symlink;

        let store = LibraryStore::open_in_memory().unwrap();
        let media_active = insert_dummy_track(&store);
        let media_stale = insert_dummy_track(&store);
        let media_deleted = insert_dummy_track(&store);

        let root = TempDirGuard::new("vehicoule-dl-canonical-active");
        let real_dir = root.path().join("real");
        let link_dir = root.path().join("link");
        std::fs::create_dir_all(&real_dir).unwrap();
        symlink(&real_dir, &link_dir).unwrap();

        let mgr = DownloadManager::new(store.clone(), &link_dir).unwrap();

        // Reserve an active download via its canonical destination path.
        let (active_final, active_part) = mgr.paths_for("dl-live", "shared.opus");
        let canonical_final = mgr.canonical_final_path_for("dl-live", "shared.opus");
        std::fs::write(&active_final, b"active-final").unwrap();
        std::fs::write(&active_part, b"active-part").unwrap();

        // Seed a distinct download_id pointing to the exact same file via the non-canonical symlink path.
        store
            .upsert_download(&DownloadRecord {
                id: "dl-stale-alias".into(),
                media_id: media_stale.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-alias".into(),
                source_url: "http://127.0.0.1:1/shared.opus".into(),
                local_path: active_final.to_string_lossy().to_string(),
                total_bytes: Some(999),
                downloaded_bytes: 999,
                etag: None,
                last_modified: None,
                sha256: Some(
                    "1111111111111111111111111111111111111111111111111111111111111111".into(),
                ),
                status: DownloadStatus::Downloading,
                error_code: None,
                updated_at_ms: 1,
            })
            .unwrap();
        // Deleting `media_stale` queues `active_final` into `pending_download_removals`.
        assert!(store.delete_media_item(&media_stale).unwrap());
        assert_eq!(store.pending_download_removals().unwrap().len(), 1);

        // Also seed a second distinct incomplete record pointing at the same file via its
        // canonical path (different SQLite string from the symlinked pending removal entry).
        let media_other_rec = insert_dummy_track(&store);
        store
            .upsert_download(&DownloadRecord {
                id: "dl-other-id".into(),
                media_id: media_other_rec,
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-other".into(),
                source_url: "http://127.0.0.1:1/other.opus".into(),
                local_path: canonical_final.to_string_lossy().to_string(),
                total_bytes: Some(12),
                downloaded_bytes: 12,
                etag: None,
                last_modified: None,
                sha256: Some(
                    "2222222222222222222222222222222222222222222222222222222222222222".into(),
                ),
                status: DownloadStatus::Downloading,
                error_code: None,
                updated_at_ms: 1,
            })
            .unwrap();

        let guard = reserve_active(
            &mgr.active,
            "dl-live",
            &media_active,
            &canonical_final,
            Some(CallCancel::new()),
        )
        .expect("reserve canonical final path");

        // Deleting an unrelated media item triggers pending removal sweeps, which must skip
        // any path colliding with an active download's canonical destination.
        assert!(mgr.delete_media_item(&media_deleted).unwrap());
        assert!(
            active_final.exists() && active_part.exists(),
            "pending removal sweep must not delete files owned by an active download"
        );

        // Recovery of a different download_id sharing the canonical final path must also skip.
        assert_eq!(mgr.recover_interrupted_finalizations().unwrap(), 0);
        assert!(
            active_final.exists(),
            "cross-ID recovery must detect canonical path collision and skip"
        );

        // The pending path still uses the symlink spelling. Once the other download owns
        // the canonical path, a sweep must discard the obsolete removal and keep the file.
        let mut completed = store.get_download("dl-other-id").unwrap().unwrap();
        completed.status = DownloadStatus::Completed;
        store.upsert_download(&completed).unwrap();
        drop(guard);
        assert!(mgr.delete_media_item(&insert_dummy_track(&store)).unwrap());
        assert_eq!(std::fs::read(&active_final).unwrap(), b"active-final");
        assert!(store.pending_download_removals().unwrap().is_empty());

        assert!(mgr.delete_media_item(&completed.media_id).unwrap());
        assert!(!active_final.exists());
        assert!(!active_part.exists());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn dropping_download_stream_cancels_egress_and_aborts_writer_promptly() {
        let store = LibraryStore::open_in_memory().unwrap();
        let media_id = insert_dummy_track(&store);
        let dir = TempDirGuard::new("vehicoule-dl-drop-cancel");
        let mgr = Arc::new(DownloadManager::new(store, dir.path()).unwrap());
        let (_, part_path) = mgr.paths_for("dl-drop-cancel", "slow.opus");

        let (hold_tx, hold_rx) = tokio::sync::oneshot::channel::<()>();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            use tokio::io::{AsyncReadExt, AsyncWriteExt};
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut req_buf = [0u8; 1024];
                let _ = sock.read(&mut req_buf).await;
                let header = "HTTP/1.1 200 OK\r\nContent-Length: 65536\r\nETag: \"drop-1\"\r\n\r\n";
                let _ = sock.write_all(header.as_bytes()).await;
                let _ = sock.write_all(&[0xABu8; 4096]).await;
                let _ = sock.flush().await;
                let _ = hold_rx.await;
            }
        });

        let egress = Arc::new(EgressClient::new_for_loopback_tests(
            HostAllowlist::parse(&["example.com"]).unwrap(),
        ));
        let mgr_task = Arc::clone(&mgr);
        let egress_task = Arc::clone(&egress);
        let media_task = media_id.clone();
        let handle = tokio::spawn(async move {
            mgr_task
                .download_stream(
                    DownloadParams {
                        download_id: "dl-drop-cancel".into(),
                        media_id: media_task,
                        plugin_id: "org.vehicoule.ytm".into(),
                        provider_item_id: "vid-drop".into(),
                        source_url: format!("http://{addr}/slow.opus"),
                        file_name: "slow.opus".into(),
                        expected_identity: None,
                    },
                    &egress_task,
                    GrantToken::new(),
                )
                .await
        });

        // The server holds the response open. A nonempty partial file proves the
        // writer is running and has processed a chunk before the abort.
        let timeout = Duration::from_secs(5);
        tokio::time::timeout(timeout, async {
            while !std::fs::metadata(&part_path).is_ok_and(|metadata| metadata.len() > 0) {
                assert!(
                    !handle.is_finished(),
                    "download finished before writing a chunk"
                );
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("writer must write a chunk before the response closes");
        let cancel_handle = mgr.active.lock().unwrap()["dl-drop-cancel"]
            .cancel
            .clone()
            .unwrap();

        handle.abort();
        let join_error = tokio::time::timeout(timeout, handle)
            .await
            .expect("download task must exit after abort")
            .expect_err("download task must be aborted");
        assert!(join_error.is_cancelled());

        assert!(
            cancel_handle.is_cancelled(),
            "dropping download_stream must signal cancellation immediately"
        );
        tokio::time::timeout(timeout, async {
            while mgr.active.lock().unwrap().contains_key("dl-drop-cancel") {
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("active reservation must clear once the writer exits");
        drop(hold_tx);
    }
}
