//! Verifiable, resumable, cancellable downloads strictly over `vehicoule-egress`.

use std::collections::HashMap;
use std::ffi::OsString;
use std::fs::{File, Metadata, OpenOptions};
use std::io::{ErrorKind, Read, Seek, SeekFrom, Write};
#[cfg(unix)]
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use sha2::{Digest, Sha256};
use tokio::sync::mpsc;
use vehicoule_contract::{ResolveInput, Stream};
use vehicoule_egress::{CallCancel, EgressClient, EgressError, GrantToken, ResourceIdentity};

use crate::db::{DownloadTx, LibraryStore};
use crate::error::CoreError;
use crate::gateway::{ProviderDescriptor, ProviderGateway};
use crate::model::{
    DownloadRecord, DownloadStatus, MediaId, MediaItem, MediaKind, ProviderRef, RefRole, Universe,
};

const CHUNK_READ_TIMEOUT: Duration = Duration::from_secs(20);
const OPEN_TIMEOUT: Duration = Duration::from_secs(15);
const CORRUPTED_FINAL_FILE_ERROR_CODE: &str = "corrupted_final_file";
const WRITER_CHANNEL_CAPACITY: usize = 8;
const OFFLINE_SCAN_BATCH_SIZE: u32 = 64;
const OFFLINE_VERSION_DOMAIN: &str = "vehicoule-offline-v1";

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

/// User-triggered management action on an offline transfer or verified copy.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OfflineAction {
    Cancel,
    Retry,
    Remove,
}

/// Verified offline transfer or copy exposed by [`DownloadManager::offline_page`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OfflineEntry {
    pub id: String,
    pub version: String,
    pub item: MediaItem,
    pub status: DownloadStatus,
    pub downloaded_bytes: u64,
    pub total_bytes: Option<u64>,
    pub reclaimable_bytes: u64,
    pub playable: bool,
    pub can_cancel: bool,
    pub can_retry: bool,
    pub can_remove: bool,
}

/// Reserved retry handle returned by [`DownloadManager::manage_download`] when `Retry` succeeds.
/// Pass to [`DownloadManager::run_reserved_retry`] on the host async runtime.
pub struct ReservedSavedTrackRetry {
    download_id: String,
    media_id: MediaId,
    plugin_id: String,
    provider_item_id: String,
    file_name: String,
    egress: EgressClient,
    execution: DownloadExecution,
    prior_record: DownloadRecord,
}

impl std::fmt::Debug for ReservedSavedTrackRetry {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ReservedSavedTrackRetry")
            .field("download_id", &self.download_id)
            .field("media_id", &self.media_id)
            .finish_non_exhaustive()
    }
}

/// Result of [`DownloadManager::manage_download`].
#[derive(Debug)]
pub enum OfflineActionOutcome {
    /// Action rejected because the entry is missing, stale (`version` mismatch), or ineligible.
    Rejected,
    /// `Cancel` or `Remove` completed atomically.
    Applied,
    /// `Retry` validated, marked `Queued`, and reserved an active slot for async execution.
    RetryReserved(Box<ReservedSavedTrackRetry>),
}

#[cfg(unix)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
struct FileIdentity {
    dev: u64,
    ino: u64,
}

#[cfg(not(unix))]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct FileIdentity;

#[cfg(unix)]
fn file_identity_from_meta(meta: &Metadata) -> FileIdentity {
    FileIdentity {
        dev: meta.dev(),
        ino: meta.ino(),
    }
}

#[cfg(not(unix))]
fn file_identity_from_meta(_meta: &Metadata) -> FileIdentity {
    FileIdentity
}

struct ActiveDownload {
    media_id: MediaId,
    plugin_id: String,
    provider_item_id: String,
    cancel: Option<CallCancel>,
    final_path: PathBuf,
    part_path: PathBuf,
    attempt_id: u64,
}

#[derive(Clone)]
struct ActiveDownloadSnapshot {
    media_id: MediaId,
    plugin_id: String,
    provider_item_id: String,
    can_cancel: bool,
    final_path: PathBuf,
    part_path: PathBuf,
    attempt_id: u64,
}

trait ActiveDownloadView {
    fn media_id(&self) -> &MediaId;
    fn plugin_id(&self) -> &str;
    fn provider_item_id(&self) -> &str;
    fn final_path(&self) -> &Path;
    fn part_path(&self) -> &Path;
    fn attempt_id(&self) -> u64;
    fn can_cancel(&self) -> bool;
}

impl ActiveDownload {
    fn can_cancel(&self) -> bool {
        self.cancel
            .as_ref()
            .is_some_and(|cancel| !cancel.is_cancelled())
    }

    fn snapshot(&self) -> ActiveDownloadSnapshot {
        ActiveDownloadSnapshot {
            media_id: self.media_id.clone(),
            plugin_id: self.plugin_id.clone(),
            provider_item_id: self.provider_item_id.clone(),
            can_cancel: self.can_cancel(),
            final_path: self.final_path.clone(),
            part_path: self.part_path.clone(),
            attempt_id: self.attempt_id,
        }
    }
}

impl ActiveDownloadView for ActiveDownload {
    fn media_id(&self) -> &MediaId {
        &self.media_id
    }

    fn plugin_id(&self) -> &str {
        &self.plugin_id
    }

    fn provider_item_id(&self) -> &str {
        &self.provider_item_id
    }

    fn final_path(&self) -> &Path {
        &self.final_path
    }

    fn part_path(&self) -> &Path {
        &self.part_path
    }

    fn attempt_id(&self) -> u64 {
        self.attempt_id
    }

    fn can_cancel(&self) -> bool {
        ActiveDownload::can_cancel(self)
    }
}

impl ActiveDownloadView for ActiveDownloadSnapshot {
    fn media_id(&self) -> &MediaId {
        &self.media_id
    }

    fn plugin_id(&self) -> &str {
        &self.plugin_id
    }

    fn provider_item_id(&self) -> &str {
        &self.provider_item_id
    }

    fn final_path(&self) -> &Path {
        &self.final_path
    }

    fn part_path(&self) -> &Path {
        &self.part_path
    }

    fn attempt_id(&self) -> u64 {
        self.attempt_id
    }

    fn can_cancel(&self) -> bool {
        self.can_cancel
    }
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

fn part_path_for(final_path: &Path) -> PathBuf {
    let mut os = OsString::from(final_path.as_os_str());
    os.push(".part");
    PathBuf::from(os)
}

fn paths_collide(a_final: &Path, a_part: &Path, b_final: &Path, b_part: &Path) -> bool {
    a_final == b_final || a_final == b_part || a_part == b_final || a_part == b_part
}

#[allow(clippy::too_many_arguments)]
fn reserve_active_locked(
    map: &mut HashMap<String, ActiveDownload>,
    active: &Arc<Mutex<HashMap<String, ActiveDownload>>>,
    next_attempt: &AtomicU64,
    download_id: &str,
    media_id: &MediaId,
    plugin_id: &str,
    provider_item_id: &str,
    final_path: &Path,
    cancel: Option<CallCancel>,
) -> Option<ActiveDownloadGuard> {
    let part_path = part_path_for(final_path);
    if map.contains_key(download_id)
        || map
            .values()
            .any(|entry| paths_collide(&entry.final_path, &entry.part_path, final_path, &part_path))
    {
        return None;
    }
    let attempt_id = next_attempt.fetch_add(1, Ordering::Relaxed) + 1;
    map.insert(
        download_id.to_string(),
        ActiveDownload {
            media_id: media_id.clone(),
            plugin_id: plugin_id.to_string(),
            provider_item_id: provider_item_id.to_string(),
            cancel,
            final_path: final_path.to_path_buf(),
            part_path,
            attempt_id,
        },
    );
    Some(ActiveDownloadGuard {
        active: Arc::clone(active),
        download_id: download_id.to_string(),
    })
}

#[allow(clippy::too_many_arguments)]
fn reserve_active(
    reservation_gate: &Mutex<()>,
    active: &Arc<Mutex<HashMap<String, ActiveDownload>>>,
    next_attempt: &AtomicU64,
    download_id: &str,
    media_id: &MediaId,
    plugin_id: &str,
    provider_item_id: &str,
    final_path: &Path,
    cancel: Option<CallCancel>,
) -> Option<ActiveDownloadGuard> {
    let _gate = reservation_gate
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let mut map = active
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    reserve_active_locked(
        &mut map,
        active,
        next_attempt,
        download_id,
        media_id,
        plugin_id,
        provider_item_id,
        final_path,
        cancel,
    )
}

fn snapshot_active_map(
    active: &Mutex<HashMap<String, ActiveDownload>>,
) -> HashMap<String, ActiveDownloadSnapshot> {
    let active = active
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if active.is_empty() {
        return HashMap::new();
    }
    active
        .iter()
        .map(|(id, entry)| (id.clone(), entry.snapshot()))
        .collect()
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
#[derive(Clone)]
pub struct DownloadManager {
    store: LibraryStore,
    downloads_dir: PathBuf,
    canonical_downloads_dir: PathBuf,
    #[cfg(test)]
    before_commit: Option<Arc<dyn Fn() + Send + Sync>>,
    #[cfg(test)]
    during_offline_page_scan: Option<Arc<dyn Fn() + Send + Sync>>,
    /// Serializes destructive DB/file operations against new active reservations (including
    /// recovery) so `active` stays a short leaf lock and never blocks `Cancel` or `begin_commit`
    /// behind SQLite waits. Lock order: `reservation_gate` -> SQLite -> `active`.
    reservation_gate: Arc<Mutex<()>>,
    active: Arc<Mutex<HashMap<String, ActiveDownload>>>,
    next_attempt: Arc<AtomicU64>,
    on_change: Option<Arc<dyn Fn() + Send + Sync>>,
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
            #[cfg(test)]
            during_offline_page_scan: None,
            reservation_gate: Arc::new(Mutex::new(())),
            active: Arc::new(Mutex::new(HashMap::new())),
            next_attempt: Arc::new(AtomicU64::new(0)),
            on_change: None,
        };
        {
            let gate = manager
                .reservation_gate
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            manager.remove_pending_download_files(&gate)?;
        }
        manager.recover_interrupted_finalizations()?;
        Ok(manager)
    }

    /// Registers a callback invoked off-lock whenever download state changes.
    pub fn with_on_change(mut self, on_change: Arc<dyn Fn() + Send + Sync>) -> Self {
        self.on_change = Some(on_change);
        self
    }

    fn snapshot_active(&self) -> HashMap<String, ActiveDownloadSnapshot> {
        snapshot_active_map(&self.active)
    }

    fn is_active(&self, download_id: &str) -> bool {
        let active = self
            .active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        active.contains_key(download_id)
    }

    fn is_media_active(&self, media_id: &MediaId) -> bool {
        let active = self
            .active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        active.values().any(|entry| &entry.media_id == media_id)
    }

    fn notify_changed(&self) {
        if let Some(callback) = &self.on_change {
            callback();
        }
    }

    async fn notify_changed_async(&self) {
        if let Some(callback) = self.on_change.clone() {
            let _ = tokio::task::spawn_blocking(move || callback()).await;
        }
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
                &self.reservation_gate,
                &self.active,
                &self.next_attempt,
                record,
                &self.canonical_downloads_dir,
                None,
            )?
            .is_some()
            {
                recovered += 1;
            }
        }
        if recovered > 0 {
            self.notify_changed();
        }
        Ok(recovered)
    }

    pub fn paths_for(&self, download_id: &str, file_name: &str) -> (PathBuf, PathBuf) {
        let scoped = scoped_file_name(download_id, file_name);
        let final_path = self.downloads_dir.join(&scoped);
        let part_path = self.downloads_dir.join(format!("{scoped}.part"));
        (final_path, part_path)
    }

    fn canonical_final_path_for(&self, download_id: &str, file_name: &str) -> PathBuf {
        let scoped = scoped_file_name(download_id, file_name);
        self.canonical_downloads_dir.join(scoped)
    }

    /// Returns true if cancellation was requested before the final commit.
    pub fn cancel(&self, download_id: &str) -> bool {
        let cancelled = {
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
        };
        if cancelled {
            self.notify_changed();
        }
        cancelled
    }

    /// Cancel all transfers for this media, including saved tracks still resolving a URL.
    pub fn cancel_downloads_for_media(&self, media_id: &MediaId) -> bool {
        let found = {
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
        };
        if found {
            self.notify_changed();
        }
        found
    }

    /// Cancels all active transfers without notifying snapshot observers (used on host shutdown).
    pub fn cancel_all(&self) {
        let active = self.active.lock().unwrap_or_else(|e| e.into_inner());
        for entry in active.values() {
            if let Some(cancel) = &entry.cancel {
                cancel.cancel();
            }
        }
    }

    /// Delete library state and its downloaded files while excluding new downloads for this item.
    pub fn delete_media_item(&self, media_id: &MediaId) -> Result<bool, CoreError> {
        let gate = self
            .reservation_gate
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if self.is_media_active(media_id) {
            return Err(CoreError::InvalidInput(
                "cannot delete media while it is downloading".into(),
            ));
        }
        let deleted = self.store.delete_media_item(media_id)?;
        self.remove_pending_download_files(&gate)?;
        Ok(deleted)
    }

    /// Lists bounded, deterministic pages (`1..=100`) across all universes.
    ///
    /// - `transfers = true`: active transfers (including pre-DB resolution), non-completed rows
    ///   (including interrupted transfers), and completed rows whose final file is missing/invalid
    ///   or currently active.
    /// - `transfers = false`: ONLY inactive `Completed` rows backed by a verified non-empty
    ///   regular final file directly inside `downloads_dir` (never `.part`, symlinks, or imports).
    pub fn offline_page(
        &self,
        transfers: bool,
        offset: u32,
        limit: u32,
        gateway: &dyn ProviderGateway,
    ) -> Result<Vec<OfflineEntry>, CoreError> {
        if !(1..=100).contains(&limit) {
            return Err(CoreError::InvalidInput(
                "offline page size must be between 1 and 100".into(),
            ));
        }
        let providers = gateway.active_providers();
        self.store.with_download_read_tx(|tx| {
            // Wait for pending retry transactions to commit or roll back before
            // sampling reservations. Release the active lock before scanning files.
            let active = self.snapshot_active();
            if !transfers {
                let mut selected: Vec<(DownloadRecord, MediaItem, u64)> =
                    Vec::with_capacity(limit as usize);
                let mut cursor: Option<(i64, String)> = None;
                let mut remaining_skip = u64::from(offset);
                loop {
                    let batch = tx.batch_completed_downloads_with_item(
                        cursor.as_ref().map(|(ts, id)| (*ts, id.as_str())),
                        OFFLINE_SCAN_BATCH_SIZE,
                    )?;
                    if batch.is_empty() {
                        break;
                    }
                    let batch_len = batch.len();
                    if let Some((last_rec, _)) = batch.last() {
                        cursor = Some((last_rec.updated_at_ms, last_rec.id.clone()));
                    }
                    for (record, item) in batch {
                        if active.contains_key(&record.id) {
                            continue;
                        }
                        let Some(verified_len) = verify_completed_copy(
                            &self.downloads_dir,
                            &self.canonical_downloads_dir,
                            &record,
                        ) else {
                            continue;
                        };
                        if remaining_skip > 0 {
                            remaining_skip -= 1;
                            continue;
                        }
                        selected.push((record, item, verified_len));
                        if selected.len() == limit as usize {
                            break;
                        }
                    }
                    if selected.len() == limit as usize
                        || batch_len < OFFLINE_SCAN_BATCH_SIZE as usize
                    {
                        break;
                    }
                }
                #[cfg(test)]
                if let Some(hook) = &self.during_offline_page_scan {
                    hook();
                }
                let record_refs: Vec<&DownloadRecord> =
                    selected.iter().map(|(record, _, _)| record).collect();
                let reclaimable =
                    self.compute_reclaimable_bytes_batch(tx, &active, &record_refs)?;
                let results = selected
                    .into_iter()
                    .zip(reclaimable)
                    .map(|((record, item, verified_len), reclaimable_bytes)| {
                        build_verified_copy_entry_with_reclaimable(
                            &record,
                            item,
                            verified_len,
                            reclaimable_bytes,
                        )
                    })
                    .collect();
                return Ok(results);
            }

            enum TransferRow {
                Ready(Box<OfflineEntry>),
                InactiveDb(Box<(DownloadRecord, MediaItem)>),
            }

            let mut staged: Vec<TransferRow> = Vec::with_capacity(limit as usize);
            let mut remaining_skip = u64::from(offset);

            // Section 1: pre-DB active transfers (resolving / before first SQLite write).
            let mut pre_db_ids: Vec<(u64, &str)> = active
                .iter()
                .map(|(id, entry)| (entry.attempt_id, id.as_str()))
                .collect();
            pre_db_ids.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(b.1)));
            for (_, id) in pre_db_ids {
                if tx.download_exists(id)? {
                    continue;
                }
                let active_entry = &active[id];
                let Some(item) = tx.get_media_item(&active_entry.media_id)? else {
                    continue;
                };
                if remaining_skip > 0 {
                    remaining_skip -= 1;
                    continue;
                }
                staged.push(TransferRow::Ready(Box::new(build_pre_db_active_entry(
                    id,
                    active_entry,
                    item,
                ))));
                if staged.len() == limit as usize {
                    break;
                }
            }

            // Section 2: non-completed DB rows in deterministic order.
            if staged.len() < limit as usize {
                let non_completed_count = tx.count_non_completed_downloads_with_item()?;
                if remaining_skip >= non_completed_count {
                    remaining_skip -= non_completed_count;
                } else {
                    let need = limit - staged.len() as u32;
                    let rows = tx.page_non_completed_downloads_with_item(remaining_skip, need)?;
                    remaining_skip = 0;
                    for (record, item) in rows {
                        if let Some(active_entry) = active.get(&record.id) {
                            staged.push(TransferRow::Ready(Box::new(
                                build_active_db_transfer_entry(&record, active_entry, item),
                            )));
                        } else {
                            staged.push(TransferRow::InactiveDb(Box::new((record, item))));
                        }
                        if staged.len() == limit as usize {
                            break;
                        }
                    }
                }
            }

            // Section 3: active or unverified `Completed` DB rows streamed in bounded batches.
            if staged.len() < limit as usize {
                let mut cursor: Option<(i64, String)> = None;
                loop {
                    let batch = tx.batch_completed_downloads_with_item(
                        cursor.as_ref().map(|(ts, id)| (*ts, id.as_str())),
                        OFFLINE_SCAN_BATCH_SIZE,
                    )?;
                    if batch.is_empty() {
                        break;
                    }
                    let batch_len = batch.len();
                    if let Some((last_rec, _)) = batch.last() {
                        cursor = Some((last_rec.updated_at_ms, last_rec.id.clone()));
                    }
                    for (record, item) in batch {
                        let active_entry = active.get(&record.id);
                        if active_entry.is_none()
                            && verify_completed_copy(
                                &self.downloads_dir,
                                &self.canonical_downloads_dir,
                                &record,
                            )
                            .is_some()
                        {
                            continue;
                        }
                        if remaining_skip > 0 {
                            remaining_skip -= 1;
                            continue;
                        }
                        if let Some(active_entry) = active_entry {
                            staged.push(TransferRow::Ready(Box::new(
                                build_active_db_transfer_entry(&record, active_entry, item),
                            )));
                        } else {
                            staged.push(TransferRow::InactiveDb(Box::new((record, item))));
                        }
                        if staged.len() == limit as usize {
                            break;
                        }
                    }
                    if staged.len() == limit as usize
                        || batch_len < OFFLINE_SCAN_BATCH_SIZE as usize
                    {
                        break;
                    }
                }
            }

            #[cfg(test)]
            if let Some(hook) = &self.during_offline_page_scan {
                hook();
            }
            let inactive_records: Vec<&DownloadRecord> = staged
                .iter()
                .filter_map(|row| match row {
                    TransferRow::InactiveDb(pair) => Some(&pair.0),
                    TransferRow::Ready(_) => None,
                })
                .collect();
            let mut reclaimable_iter = self
                .compute_reclaimable_bytes_batch(tx, &active, &inactive_records)?
                .into_iter();
            let mut results = Vec::with_capacity(staged.len());
            for row in staged {
                match row {
                    TransferRow::Ready(entry) => results.push(*entry),
                    TransferRow::InactiveDb(pair) => {
                        let (record, item) = *pair;
                        let reclaimable_bytes = reclaimable_iter.next().unwrap_or(0);
                        results.push(self.build_inactive_transfer_entry(
                            tx,
                            &active,
                            &record,
                            item,
                            reclaimable_bytes,
                            &providers,
                            gateway,
                        )?);
                    }
                }
            }

            Ok(results)
        })
    }

    /// Returns `true` iff `download_id` is an inactive, verified offline copy of playable
    /// Music track `media_id`.
    pub fn offline_member(&self, download_id: &str, media_id: &MediaId) -> Result<bool, CoreError> {
        if self.is_active(download_id) {
            return Ok(false);
        }
        let verified = self.store.with_download_read_tx(|tx| {
            let Some((record, item)) = tx.get_download_with_item(download_id)? else {
                return Ok(false);
            };
            if record.media_id != *media_id
                || item.universe != Universe::Music
                || item.kind != MediaKind::Track
            {
                return Ok(false);
            }
            Ok(
                verify_completed_copy(&self.downloads_dir, &self.canonical_downloads_dir, &record)
                    .is_some(),
            )
        })?;
        Ok(verified && !self.is_active(download_id))
    }

    /// Executes a version-checked `Cancel`, `Retry`, or `Remove` action on an offline download.
    /// Rejects stale versions, active removals, ineligible retries, and race transitions.
    pub fn manage_download(
        &self,
        download_id: &str,
        expected_version: &str,
        action: OfflineAction,
        gateway: &dyn ProviderGateway,
    ) -> Result<OfflineActionOutcome, CoreError> {
        if download_id.trim().is_empty() || expected_version.is_empty() {
            return Ok(OfflineActionOutcome::Rejected);
        }

        match action {
            OfflineAction::Cancel => {
                // Active entry versions depend solely on live active metadata, attempt ID,
                // and cancellability, so validate and signal cancellation under the short
                // active lock without waiting on SQLite.
                let cancelled = {
                    let active = self
                        .active
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                    let Some(entry) = active.get(download_id) else {
                        return Ok(OfflineActionOutcome::Rejected);
                    };
                    let Some(cancel) = entry
                        .cancel
                        .as_ref()
                        .filter(|cancel| !cancel.is_cancelled())
                    else {
                        return Ok(OfflineActionOutcome::Rejected);
                    };
                    let live_version = compute_active_version(download_id, entry, true);
                    if live_version != expected_version {
                        return Ok(OfflineActionOutcome::Rejected);
                    }
                    cancel.cancel();
                    true
                };
                if cancelled {
                    self.notify_changed();
                    Ok(OfflineActionOutcome::Applied)
                } else {
                    Ok(OfflineActionOutcome::Rejected)
                }
            }
            OfflineAction::Remove => {
                let providers = gateway.active_providers();
                let removed = {
                    let gate = self
                        .reservation_gate
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                    if self.is_active(download_id) {
                        return Ok(OfflineActionOutcome::Rejected);
                    }
                    let deleted = self.store.with_download_write_tx(|tx| {
                        let active = self.snapshot_active();
                        if active.contains_key(download_id) {
                            return Ok(false);
                        }
                        let Some((record, item)) = tx.get_download_with_item(download_id)? else {
                            return Ok(false);
                        };
                        let entry = self.build_entry_for_db_record(
                            tx, &active, &record, item, &providers, gateway,
                        )?;
                        if entry.version != expected_version || !entry.can_remove {
                            return Ok(false);
                        }
                        tx.queue_and_delete_download(&record.id, &record.local_path)
                    })?;
                    if deleted {
                        self.remove_pending_download_files(&gate)?;
                    }
                    deleted
                };
                if removed {
                    self.notify_changed();
                    Ok(OfflineActionOutcome::Applied)
                } else {
                    Ok(OfflineActionOutcome::Rejected)
                }
            }
            OfflineAction::Retry => {
                let providers = gateway.active_providers();
                let reserved = {
                    let _gate = self
                        .reservation_gate
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                    if self.is_active(download_id) {
                        return Ok(OfflineActionOutcome::Rejected);
                    }
                    let prepared = self.store.with_download_write_tx(|tx| {
                        let active = self.snapshot_active();
                        if active.contains_key(download_id) {
                            return Ok(None);
                        }
                        let Some((record, item)) = tx.get_download_with_item(download_id)? else {
                            return Ok(None);
                        };
                        let entry = self.build_entry_for_db_record(
                            tx,
                            &active,
                            &record,
                            item.clone(),
                            &providers,
                            gateway,
                        )?;
                        if entry.version != expected_version || !entry.can_retry {
                            return Ok(None);
                        }
                        let Some((reference, (egress, grant), file_name, canonical_final)) = self
                            .retry_access_for_record(
                            tx, &active, &record, &item, &providers, gateway,
                        )?
                        else {
                            return Ok(None);
                        };
                        let mut queued = record.clone();
                        queued.status = DownloadStatus::Queued;
                        queued.error_code = None;
                        queued.updated_at_ms = now_epoch_ms();
                        tx.upsert_download(&queued)?;
                        let cancel = CallCancel::new();
                        let guard = {
                            let mut live_active = self
                                .active
                                .lock()
                                .unwrap_or_else(|poisoned| poisoned.into_inner());
                            reserve_active_locked(
                                &mut live_active,
                                &self.active,
                                &self.next_attempt,
                                &queued.id,
                                &queued.media_id,
                                &reference.plugin_id,
                                &reference.provider_item_id,
                                &canonical_final,
                                Some(cancel.clone()),
                            )
                            .ok_or_else(|| {
                                CoreError::Storage(
                                    "active retry reservation unexpectedly collided".into(),
                                )
                            })?
                        };
                        Ok(Some(ReservedSavedTrackRetry {
                            download_id: queued.id.clone(),
                            media_id: queued.media_id.clone(),
                            plugin_id: reference.plugin_id,
                            provider_item_id: reference.provider_item_id,
                            file_name,
                            egress,
                            execution: DownloadExecution {
                                grant,
                                cancel,
                                active_guard: Arc::new(guard),
                                finished: false,
                            },
                            prior_record: queued,
                        }))
                    })?;
                    let Some(reserved) = prepared else {
                        return Ok(OfflineActionOutcome::Rejected);
                    };
                    reserved
                };
                self.notify_changed();
                Ok(OfflineActionOutcome::RetryReserved(Box::new(reserved)))
            }
        }
    }

    /// Executes a retry previously validated and reserved by [`Self::manage_download`].
    pub async fn run_reserved_retry(
        &self,
        reserved: Box<ReservedSavedTrackRetry>,
        gateway: &dyn ProviderGateway,
    ) -> Result<DownloadRecord, CoreError> {
        let ReservedSavedTrackRetry {
            download_id,
            media_id,
            plugin_id,
            provider_item_id,
            file_name,
            egress,
            execution,
            mut prior_record,
        } = *reserved;
        let (_, part_path) = self.paths_for(&download_id, &file_name);
        let stream =
            match resolve_saved_track_stream(gateway, &plugin_id, &provider_item_id, &execution)
                .await
            {
                Ok(stream) => stream,
                Err(err) => {
                    self.record_resolve_failure_async(
                        &mut prior_record,
                        &part_path,
                        &err,
                        &execution.active_guard,
                    )
                    .await;
                    drop(execution);
                    self.notify_changed_async().await;
                    return Err(err);
                }
            };
        self.download_reserved(
            DownloadParams {
                file_name,
                download_id,
                media_id,
                plugin_id,
                provider_item_id,
                source_url: stream.url,
                expected_identity: None,
            },
            &egress,
            execution,
        )
        .await
    }

    fn build_entry_for_db_record<A: ActiveDownloadView>(
        &self,
        tx: &DownloadTx<'_>,
        active: &HashMap<String, A>,
        record: &DownloadRecord,
        item: MediaItem,
        providers: &[ProviderDescriptor],
        gateway: &dyn ProviderGateway,
    ) -> Result<OfflineEntry, CoreError> {
        if !active.contains_key(&record.id)
            && let Some(verified_len) =
                verify_completed_copy(&self.downloads_dir, &self.canonical_downloads_dir, record)
        {
            return self.build_verified_copy_entry(tx, active, record, item, verified_len);
        }
        self.build_transfer_db_entry(tx, active, record, item, providers, gateway)
    }

    fn build_verified_copy_entry<A: ActiveDownloadView>(
        &self,
        tx: &DownloadTx<'_>,
        active: &HashMap<String, A>,
        record: &DownloadRecord,
        item: MediaItem,
        verified_len: u64,
    ) -> Result<OfflineEntry, CoreError> {
        let reclaimable_bytes = self.compute_reclaimable_bytes(tx, active, record)?;
        Ok(build_verified_copy_entry_with_reclaimable(
            record,
            item,
            verified_len,
            reclaimable_bytes,
        ))
    }

    fn build_transfer_db_entry<A: ActiveDownloadView>(
        &self,
        tx: &DownloadTx<'_>,
        active: &HashMap<String, A>,
        record: &DownloadRecord,
        item: MediaItem,
        providers: &[ProviderDescriptor],
        gateway: &dyn ProviderGateway,
    ) -> Result<OfflineEntry, CoreError> {
        if let Some(active_entry) = active.get(&record.id) {
            return Ok(build_active_db_transfer_entry(record, active_entry, item));
        }
        let reclaimable_bytes = self.compute_reclaimable_bytes(tx, active, record)?;
        self.build_inactive_transfer_entry(
            tx,
            active,
            record,
            item,
            reclaimable_bytes,
            providers,
            gateway,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn build_inactive_transfer_entry<A: ActiveDownloadView>(
        &self,
        tx: &DownloadTx<'_>,
        active: &HashMap<String, A>,
        record: &DownloadRecord,
        item: MediaItem,
        reclaimable_bytes: u64,
        providers: &[ProviderDescriptor],
        gateway: &dyn ProviderGateway,
    ) -> Result<OfflineEntry, CoreError> {
        let effective_status = if record.status == DownloadStatus::Completed {
            DownloadStatus::Failed
        } else {
            record.status
        };
        let downloaded_bytes = if record.status == DownloadStatus::Completed {
            validated_paths_in_dir(
                &self.downloads_dir,
                &self.canonical_downloads_dir,
                &record.local_path,
            )
            .map(|(_, part_path)| regular_file_len(&part_path))
            .unwrap_or(0)
        } else {
            record.downloaded_bytes
        };
        let can_retry = self
            .retry_access_for_record(tx, active, record, &item, providers, gateway)?
            .is_some();
        let version = compute_inactive_version(
            record,
            effective_status,
            downloaded_bytes,
            record.total_bytes,
            reclaimable_bytes,
            false,
            can_retry,
            true,
        );
        Ok(OfflineEntry {
            id: record.id.clone(),
            version,
            item,
            status: effective_status,
            downloaded_bytes,
            total_bytes: record.total_bytes,
            reclaimable_bytes,
            playable: false,
            can_cancel: false,
            can_retry,
            can_remove: true,
        })
    }

    #[allow(clippy::type_complexity)]
    fn retry_access_for_record<A: ActiveDownloadView>(
        &self,
        tx: &DownloadTx<'_>,
        active: &HashMap<String, A>,
        record: &DownloadRecord,
        item: &MediaItem,
        providers: &[ProviderDescriptor],
        gateway: &dyn ProviderGateway,
    ) -> Result<Option<(ProviderRef, (EgressClient, GrantToken), String, PathBuf)>, CoreError> {
        if item.universe != Universe::Music || item.kind != MediaKind::Track {
            return Ok(None);
        }
        if tx.is_pending_removal(&record.local_path)? {
            return Ok(None);
        }
        let expected_id = saved_track_download_id(
            &record.media_id,
            &record.plugin_id,
            &record.provider_item_id,
        );
        if record.id != expected_id {
            return Ok(None);
        }
        let file_name = saved_track_file_name(&record.id);
        let (expected_final, _) = self.paths_for(&record.id, &file_name);
        if Path::new(&record.local_path) != expected_final {
            return Ok(None);
        }
        let canonical_final = self.canonical_final_path_for(&record.id, &file_name);
        let canonical_part = part_path_for(&canonical_final);
        if active.values().any(|entry| {
            paths_collide(
                entry.final_path(),
                entry.part_path(),
                &canonical_final,
                &canonical_part,
            )
        }) {
            return Ok(None);
        }
        let refs = tx.refs_for_media(&record.media_id)?;
        let Some((reference, access)) = select_saved_track_ref(&refs, providers, gateway) else {
            return Ok(None);
        };
        if reference.plugin_id != record.plugin_id
            || reference.provider_item_id != record.provider_item_id
        {
            return Ok(None);
        }
        Ok(Some((reference, access, file_name, canonical_final)))
    }

    fn compute_reclaimable_bytes<A: ActiveDownloadView>(
        &self,
        tx: &DownloadTx<'_>,
        active: &HashMap<String, A>,
        record: &DownloadRecord,
    ) -> Result<u64, CoreError> {
        Ok(self
            .compute_reclaimable_bytes_batch(tx, active, &[record])?
            .into_iter()
            .next()
            .unwrap_or(0))
    }

    /// Computes reclaimable bytes for a bounded batch (`<= 100`) of inactive download records
    /// using at most one streaming scan over `downloads` and `provider_refs (role = 'local_file')`.
    /// Memory is strictly bounded by the batch size (`<= 200` candidate slots).
    fn compute_reclaimable_bytes_batch<A: ActiveDownloadView>(
        &self,
        tx: &DownloadTx<'_>,
        active: &HashMap<String, A>,
        records: &[&DownloadRecord],
    ) -> Result<Vec<u64>, CoreError> {
        if records.is_empty() {
            return Ok(Vec::new());
        }

        struct CandidateSlot<'a> {
            row_idx: usize,
            record_id: &'a str,
            len: u64,
            aliased: bool,
        }

        let mut slots: Vec<CandidateSlot<'_>> = Vec::with_capacity(records.len() * 2);
        let mut by_path: HashMap<PathBuf, Vec<usize>> = HashMap::with_capacity(records.len() * 2);
        #[cfg(unix)]
        let mut by_identity: HashMap<FileIdentity, Vec<usize>> =
            HashMap::with_capacity(records.len() * 2);

        for (row_idx, record) in records.iter().enumerate() {
            let Some((final_path, part_path)) = validated_paths_in_dir(
                &self.downloads_dir,
                &self.canonical_downloads_dir,
                &record.local_path,
            ) else {
                continue;
            };
            #[cfg(unix)]
            let mut counted_final_identity: Option<FileIdentity> = None;

            for (idx, candidate_path) in [final_path, part_path].into_iter().enumerate() {
                #[cfg(not(unix))]
                let _ = idx;
                let Ok(meta) = std::fs::symlink_metadata(&candidate_path) else {
                    continue;
                };
                if !meta.file_type().is_file() {
                    continue;
                }
                let identity = file_identity_from_meta(&meta);
                #[cfg(unix)]
                {
                    if idx == 1 && counted_final_identity == Some(identity) {
                        continue;
                    }
                    if idx == 0 {
                        counted_final_identity = Some(identity);
                    }
                }

                let aliased_by_active = active.iter().any(|(other_id, entry)| {
                    other_id != &record.id
                        && (entry.final_path() == candidate_path
                            || entry.part_path() == candidate_path
                            || path_aliases_candidate(
                                entry.final_path(),
                                &candidate_path,
                                Some(identity),
                            )
                            || path_aliases_candidate(
                                entry.part_path(),
                                &candidate_path,
                                Some(identity),
                            ))
                });
                if aliased_by_active {
                    continue;
                }

                let slot_idx = slots.len();
                slots.push(CandidateSlot {
                    row_idx,
                    record_id: &record.id,
                    len: meta.len(),
                    aliased: false,
                });
                by_path.entry(candidate_path).or_default().push(slot_idx);
                #[cfg(unix)]
                by_identity.entry(identity).or_default().push(slot_idx);
            }
        }

        let mut unaliased_remaining = slots.len();
        if unaliased_remaining == 0 {
            return Ok(vec![0; records.len()]);
        }

        let mark_indices = |slots: &mut [CandidateSlot<'_>],
                            unaliased_remaining: &mut usize,
                            indices: &[usize],
                            exclude_id: Option<&str>| {
            for &slot_idx in indices {
                let slot = &mut slots[slot_idx];
                if !slot.aliased && Some(slot.record_id) != exclude_id {
                    slot.aliased = true;
                    *unaliased_remaining -= 1;
                }
            }
        };

        let check_path = |slots: &mut [CandidateSlot<'_>],
                          unaliased_remaining: &mut usize,
                          path: &Path,
                          exclude_id: Option<&str>| {
            if let Some(indices) = by_path.get(path) {
                mark_indices(slots, unaliased_remaining, indices, exclude_id);
            }
            if *unaliased_remaining == 0 {
                return;
            }
            #[cfg(unix)]
            if let Ok(meta) = std::fs::metadata(path)
                && let Some(indices) = by_identity.get(&file_identity_from_meta(&meta))
            {
                mark_indices(slots, unaliased_remaining, indices, exclude_id);
            }
            #[cfg(not(unix))]
            if let Ok(canon) = std::fs::canonicalize(path)
                && let Some(indices) = by_path.get(&canon)
            {
                mark_indices(slots, unaliased_remaining, indices, exclude_id);
            }
        };

        tx.scan_download_paths(|other_id, other_raw_path| {
            if let Some((other_final, other_part)) = validated_paths_in_dir(
                &self.downloads_dir,
                &self.canonical_downloads_dir,
                other_raw_path,
            ) {
                check_path(
                    &mut slots,
                    &mut unaliased_remaining,
                    &other_final,
                    Some(other_id),
                );
                if unaliased_remaining == 0 {
                    return true;
                }
                check_path(
                    &mut slots,
                    &mut unaliased_remaining,
                    &other_part,
                    Some(other_id),
                );
            } else {
                check_path(
                    &mut slots,
                    &mut unaliased_remaining,
                    Path::new(other_raw_path),
                    Some(other_id),
                );
            }
            unaliased_remaining == 0
        })?;

        if unaliased_remaining > 0 {
            tx.scan_local_file_ref_paths(|ref_raw_path| {
                #[cfg(not(unix))]
                if let Some((ref_final, _)) = validated_paths_in_dir(
                    &self.downloads_dir,
                    &self.canonical_downloads_dir,
                    ref_raw_path,
                ) && let Some(indices) = by_path.get(&ref_final)
                {
                    mark_indices(&mut slots, &mut unaliased_remaining, indices, None);
                    if unaliased_remaining == 0 {
                        return true;
                    }
                }
                check_path(
                    &mut slots,
                    &mut unaliased_remaining,
                    Path::new(ref_raw_path),
                    None,
                );
                unaliased_remaining == 0
            })?;
        }

        let mut totals = vec![0u64; records.len()];
        for slot in slots {
            if !slot.aliased {
                totals[slot.row_idx] = totals[slot.row_idx].saturating_add(slot.len);
            }
        }
        Ok(totals)
    }

    fn remove_pending_download_files(
        &self,
        _gate: &std::sync::MutexGuard<'_, ()>,
    ) -> Result<(), CoreError> {
        for path in self.store.pending_download_removals()? {
            let validated =
                validated_paths_in_dir(&self.downloads_dir, &self.canonical_downloads_dir, &path);
            let active = self.snapshot_active();
            if let Some((ref final_path, ref part_path)) = validated
                && is_active_collision(&active, final_path, part_path)
            {
                continue;
            }
            let result = self.store.finish_download_removal(&path, |tx| {
                if let Some((ref final_path, ref part_path)) = validated {
                    for candidate in [final_path, part_path] {
                        let meta = match std::fs::symlink_metadata(candidate) {
                            Ok(meta) => meta,
                            Err(error) if error.kind() == ErrorKind::NotFound => continue,
                            Err(error) => return Err(error.into()),
                        };
                        // Never follow or unlink symlinks, directories, or import subtrees.
                        if !meta.file_type().is_file() {
                            continue;
                        }
                        let identity = file_identity_from_meta(&meta);
                        if is_candidate_file_aliased(
                            tx,
                            &active,
                            &self.downloads_dir,
                            &self.canonical_downloads_dir,
                            None,
                            candidate,
                            Some(identity),
                        )? {
                            continue;
                        }
                        if let Err(error) = std::fs::remove_file(candidate)
                            && error.kind() != ErrorKind::NotFound
                        {
                            return Err(error.into());
                        }
                    }
                }
                Ok(())
            });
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
        let (item, refs) = tokio::task::spawn_blocking(move || {
            let item = store.get_media_item(&lookup_id)?;
            let refs = store.refs_for_media(&lookup_id)?;
            Ok::<_, CoreError>((item, refs))
        })
        .await
        .map_err(|e| CoreError::Storage(format!("download ref lookup failed: {e}")))??;
        let item = item.ok_or_else(|| CoreError::NotFound(media_id.0.clone()))?;
        if item.universe != Universe::Music || item.kind != MediaKind::Track {
            return Err(CoreError::InvalidInput(
                "only Music tracks support saved track downloads".into(),
            ));
        }
        let providers = gateway.active_providers();
        let (reference, (egress, grant)) = select_saved_track_ref(&refs, &providers, gateway)
            .ok_or(CoreError::NoActiveProvider)?;
        let download_id =
            saved_track_download_id(&media_id, &reference.plugin_id, &reference.provider_item_id);
        let file_name = saved_track_file_name(&download_id);
        let execution = self.reserve_download(
            &download_id,
            &media_id,
            &reference.plugin_id,
            &reference.provider_item_id,
            &file_name,
            grant,
        )?;
        self.notify_changed_async().await;
        let stream = match resolve_saved_track_stream(
            gateway,
            &reference.plugin_id,
            &reference.provider_item_id,
            &execution,
        )
        .await
        {
            Ok(stream) => stream,
            Err(err) => {
                drop(execution);
                self.notify_changed_async().await;
                return Err(err);
            }
        };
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
            &params.plugin_id,
            &params.provider_item_id,
            &params.file_name,
            grant,
        )?;
        self.notify_changed_async().await;
        self.download_reserved(params, egress, execution).await
    }

    fn reserve_download(
        &self,
        id: &str,
        media_id: &MediaId,
        plugin_id: &str,
        provider_item_id: &str,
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
            &self.reservation_gate,
            &self.active,
            &self.next_attempt,
            id,
            media_id,
            plugin_id,
            provider_item_id,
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
        let result = self
            .download_reserved_inner(params, egress, &mut execution)
            .await;
        // Drop the active reservation BEFORE publishing Library changes so observers see the
        // settled inactive state immediately.
        drop(execution);
        self.notify_changed_async().await;
        result
    }

    async fn download_reserved_inner(
        &self,
        params: DownloadParams,
        egress: &EgressClient,
        execution: &mut DownloadExecution,
    ) -> Result<DownloadRecord, CoreError> {
        execution.ensure_active()?;
        let (final_path, part_path) = self.paths_for(&params.download_id, &params.file_name);
        let store = self.store.clone();
        let downloads_dir = self.downloads_dir.clone();
        let canonical_downloads_dir = self.canonical_downloads_dir.clone();
        let reservation_gate = Arc::clone(&self.reservation_gate);
        let active = Arc::clone(&self.active);
        let next_attempt = Arc::clone(&self.next_attempt);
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
                && std::fs::symlink_metadata(&check_final).is_ok_and(|meta| {
                    meta.file_type().is_file() && meta.len() == record.downloaded_bytes
                })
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
                &reservation_gate,
                &active,
                &next_attempt,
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
                execution,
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
                Ok(meta) if meta.file_type().is_file() => Ok(meta.len()),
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
        self.notify_changed_async().await;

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
        self.notify_changed_async().await;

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
        drop(stream);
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

    async fn record_resolve_failure_async(
        &self,
        record: &mut DownloadRecord,
        part_path: &Path,
        err: &CoreError,
        active_guard: &Arc<ActiveDownloadGuard>,
    ) {
        let (status, code, delete_part) = match err {
            CoreError::DownloadCancelled => (DownloadStatus::Cancelled, "cancelled", true),
            CoreError::Revoked => (DownloadStatus::Cancelled, "revoked", true),
            CoreError::Playback(_) => (DownloadStatus::Failed, "no_stream", false),
            CoreError::Provider(_) | CoreError::NoActiveProvider => {
                (DownloadStatus::Failed, "provider_error", false)
            }
            _ => (DownloadStatus::Failed, "resolve_failed", false),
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

pub fn saved_track_download_id(
    media_id: &MediaId,
    plugin_id: &str,
    provider_item_id: &str,
) -> String {
    let mut digest = Sha256::new();
    for field in [&media_id.0, plugin_id, provider_item_id] {
        digest.update((field.len() as u64).to_le_bytes());
        digest.update(field.as_bytes());
    }
    hex::encode(digest.finalize())
}

pub fn saved_track_file_name(download_id: &str) -> String {
    format!("{download_id}.audio")
}

fn provider_can_resolve_music(providers: &[ProviderDescriptor], plugin_id: &str) -> bool {
    providers.iter().any(|provider| {
        provider.id == plugin_id
            && provider.has_capability("resolve-stream")
            && provider.supports_universe(Universe::Music)
    })
}

fn select_saved_track_ref(
    refs: &[ProviderRef],
    providers: &[ProviderDescriptor],
    gateway: &dyn ProviderGateway,
) -> Option<(ProviderRef, (EgressClient, GrantToken))> {
    refs.iter()
        .filter(|reference| reference.role == RefRole::Playback)
        .find_map(|reference| {
            if !provider_can_resolve_music(providers, &reference.plugin_id) {
                return None;
            }
            let access = gateway.egress_for(&reference.plugin_id)?;
            if access.1.is_revoked() {
                return None;
            }
            Some((reference.clone(), access))
        })
}

async fn resolve_saved_track_stream(
    gateway: &dyn ProviderGateway,
    plugin_id: &str,
    provider_item_id: &str,
    execution: &DownloadExecution,
) -> Result<Stream, CoreError> {
    let cancel = &execution.cancel;
    let streams = tokio::select! {
        biased;
        _ = execution.grant.revoked() => return Err(CoreError::Revoked),
        _ = cancel.cancelled() => return Err(CoreError::DownloadCancelled),
        result = gateway.resolve(
            plugin_id,
            ResolveInput {
                provider_id: provider_item_id.to_string(),
                preferred_client: None,
            },
            cancel.clone(),
        ) => result,
    };
    // A provider can finish in the same poll as a cancellation or revocation.
    execution.ensure_active()?;
    let streams = streams?;
    pick_download_stream(streams.streams, now_epoch_ms())
        .ok_or_else(|| CoreError::Playback("provider returned no downloadable audio stream".into()))
}

fn build_pre_db_active_entry(
    download_id: &str,
    active_entry: &impl ActiveDownloadView,
    item: MediaItem,
) -> OfflineEntry {
    let can_cancel = active_entry.can_cancel();
    let downloaded_bytes = regular_file_len(active_entry.part_path());
    let version = compute_active_version(download_id, active_entry, can_cancel);
    OfflineEntry {
        id: download_id.to_string(),
        version,
        item,
        status: DownloadStatus::Queued,
        downloaded_bytes,
        total_bytes: None,
        reclaimable_bytes: 0,
        playable: false,
        can_cancel,
        can_retry: false,
        can_remove: false,
    }
}

fn build_verified_copy_entry_with_reclaimable(
    record: &DownloadRecord,
    item: MediaItem,
    verified_len: u64,
    reclaimable_bytes: u64,
) -> OfflineEntry {
    let playable = item.universe == Universe::Music && item.kind == MediaKind::Track;
    let version = compute_inactive_version(
        record,
        DownloadStatus::Completed,
        verified_len,
        record.total_bytes,
        reclaimable_bytes,
        playable,
        false,
        true,
    );
    OfflineEntry {
        id: record.id.clone(),
        version,
        item,
        status: DownloadStatus::Completed,
        downloaded_bytes: verified_len,
        total_bytes: record.total_bytes,
        reclaimable_bytes,
        playable,
        can_cancel: false,
        can_retry: false,
        can_remove: true,
    }
}

fn build_active_db_transfer_entry(
    record: &DownloadRecord,
    active_entry: &impl ActiveDownloadView,
    item: MediaItem,
) -> OfflineEntry {
    let status = match record.status {
        DownloadStatus::Queued => DownloadStatus::Queued,
        _ => DownloadStatus::Downloading,
    };
    let live_part_len = regular_file_len(active_entry.part_path());
    let downloaded_bytes = record.downloaded_bytes.max(live_part_len);
    let can_cancel = active_entry.can_cancel();
    let version = compute_active_version(&record.id, active_entry, can_cancel);
    OfflineEntry {
        id: record.id.clone(),
        version,
        item,
        status,
        downloaded_bytes,
        total_bytes: record.total_bytes,
        reclaimable_bytes: 0,
        playable: false,
        can_cancel,
        can_retry: false,
        can_remove: false,
    }
}

fn hash_str(hasher: &mut Sha256, value: &str) {
    hasher.update((value.len() as u64).to_le_bytes());
    hasher.update(value.as_bytes());
}

fn hash_opt_str(hasher: &mut Sha256, value: Option<&str>) {
    match value {
        Some(v) => {
            hasher.update([1u8]);
            hash_str(hasher, v);
        }
        None => hasher.update([0u8]),
    }
}

fn hash_opt_u64(hasher: &mut Sha256, value: Option<u64>) {
    match value {
        Some(v) => {
            hasher.update([1u8]);
            hasher.update(v.to_le_bytes());
        }
        None => hasher.update([0u8]),
    }
}

fn compute_active_version(
    download_id: &str,
    active_entry: &impl ActiveDownloadView,
    can_cancel: bool,
) -> String {
    let mut hasher = Sha256::new();
    hash_str(&mut hasher, OFFLINE_VERSION_DOMAIN);
    hash_str(&mut hasher, "active");
    hash_str(&mut hasher, download_id);
    hash_str(&mut hasher, &active_entry.media_id().0);
    hash_str(&mut hasher, active_entry.plugin_id());
    hash_str(&mut hasher, active_entry.provider_item_id());
    hasher.update(active_entry.attempt_id().to_le_bytes());
    hasher.update([u8::from(can_cancel)]);
    hex::encode(hasher.finalize())
}

#[allow(clippy::too_many_arguments)]
fn compute_inactive_version(
    record: &DownloadRecord,
    effective_status: DownloadStatus,
    downloaded_bytes: u64,
    total_bytes: Option<u64>,
    reclaimable_bytes: u64,
    playable: bool,
    can_retry: bool,
    can_remove: bool,
) -> String {
    let mut hasher = Sha256::new();
    hash_str(&mut hasher, OFFLINE_VERSION_DOMAIN);
    hash_str(&mut hasher, "inactive");
    hash_str(&mut hasher, &record.id);
    hash_str(&mut hasher, &record.media_id.0);
    hash_str(&mut hasher, &record.plugin_id);
    hash_str(&mut hasher, &record.provider_item_id);
    hash_str(&mut hasher, effective_status.as_str());
    hash_str(&mut hasher, record.status.as_str());
    hasher.update(record.updated_at_ms.to_le_bytes());
    hasher.update(downloaded_bytes.to_le_bytes());
    hash_opt_u64(&mut hasher, total_bytes);
    hasher.update(reclaimable_bytes.to_le_bytes());
    hasher.update([
        u8::from(playable),
        u8::from(can_retry),
        u8::from(can_remove),
    ]);
    hash_opt_str(&mut hasher, record.sha256.as_deref());
    hash_opt_str(&mut hasher, record.error_code.as_deref());
    hex::encode(hasher.finalize())
}

pub(crate) fn is_part_file_name(path: &Path) -> bool {
    path.file_name()
        .is_some_and(|name| name.as_encoded_bytes().ends_with(b".part"))
}

fn regular_file_len(path: &Path) -> u64 {
    std::fs::symlink_metadata(path)
        .ok()
        .filter(|meta| meta.file_type().is_file())
        .map_or(0, |meta| meta.len())
}

/// Verifies that a `Completed` download record has a real, non-empty regular final file directly
/// inside `downloads_dir` (never `.part`, symlinks, directories, or `downloads/imports/`), with
/// size matching the committed download metadata.
fn verify_completed_copy(
    downloads_dir: &Path,
    canonical_dir: &Path,
    record: &DownloadRecord,
) -> Option<u64> {
    if record.status != DownloadStatus::Completed || record.downloaded_bytes == 0 {
        return None;
    }
    let (final_path, _) = validated_paths_in_dir(downloads_dir, canonical_dir, &record.local_path)?;
    if is_part_file_name(&final_path) {
        return None;
    }
    let meta = std::fs::symlink_metadata(&final_path).ok()?;
    if !meta.file_type().is_file() {
        return None;
    }
    let len = meta.len();
    if len == 0 || len != record.downloaded_bytes {
        return None;
    }
    if let Some(expected_total) = record.total_bytes
        && len != expected_total
    {
        return None;
    }
    Some(len)
}

fn path_aliases_candidate(
    other: &Path,
    candidate_path: &Path,
    candidate_identity: Option<FileIdentity>,
) -> bool {
    if other == candidate_path {
        return true;
    }
    #[cfg(unix)]
    if let Some(target_id) = candidate_identity {
        return std::fs::metadata(other)
            .ok()
            .is_some_and(|meta| file_identity_from_meta(&meta) == target_id);
    }
    #[cfg(not(unix))]
    let _ = candidate_identity;
    std::fs::canonicalize(other)
        .ok()
        .is_some_and(|canon| canon == candidate_path)
}

fn is_active_collision<A: ActiveDownloadView>(
    active: &HashMap<String, A>,
    final_path: &Path,
    part_path: &Path,
) -> bool {
    let final_id = std::fs::symlink_metadata(final_path)
        .ok()
        .filter(|m| m.file_type().is_file())
        .map(|m| file_identity_from_meta(&m));
    let part_id = std::fs::symlink_metadata(part_path)
        .ok()
        .filter(|m| m.file_type().is_file())
        .map(|m| file_identity_from_meta(&m));
    active.values().any(|entry| {
        paths_collide(entry.final_path(), entry.part_path(), final_path, part_path)
            || path_aliases_candidate(entry.final_path(), final_path, final_id)
            || path_aliases_candidate(entry.part_path(), final_path, final_id)
            || path_aliases_candidate(entry.final_path(), part_path, part_id)
            || path_aliases_candidate(entry.part_path(), part_path, part_id)
    })
}

fn is_candidate_file_aliased<A: ActiveDownloadView>(
    tx: &DownloadTx<'_>,
    active: &HashMap<String, A>,
    downloads_dir: &Path,
    canonical_dir: &Path,
    exclude_download_id: Option<&str>,
    candidate_path: &Path,
    candidate_identity: Option<FileIdentity>,
) -> Result<bool, CoreError> {
    for (other_id, entry) in active {
        if Some(other_id.as_str()) == exclude_download_id {
            continue;
        }
        if entry.final_path() == candidate_path
            || entry.part_path() == candidate_path
            || path_aliases_candidate(entry.final_path(), candidate_path, candidate_identity)
            || path_aliases_candidate(entry.part_path(), candidate_path, candidate_identity)
        {
            return Ok(true);
        }
    }

    let mut aliased = false;
    tx.scan_download_paths(|other_id, other_raw_path| {
        if Some(other_id) == exclude_download_id {
            return false;
        }
        if let Some((other_final, other_part)) =
            validated_paths_in_dir(downloads_dir, canonical_dir, other_raw_path)
            && (other_final == candidate_path
                || other_part == candidate_path
                || path_aliases_candidate(&other_final, candidate_path, candidate_identity)
                || path_aliases_candidate(&other_part, candidate_path, candidate_identity))
        {
            aliased = true;
            return true;
        }
        if path_aliases_candidate(
            Path::new(other_raw_path),
            candidate_path,
            candidate_identity,
        ) {
            aliased = true;
            return true;
        }
        false
    })?;
    if aliased {
        return Ok(true);
    }

    tx.scan_local_file_ref_paths(|ref_raw_path| {
        if let Some((ref_final, _)) =
            validated_paths_in_dir(downloads_dir, canonical_dir, ref_raw_path)
            && ref_final == candidate_path
        {
            aliased = true;
            return true;
        }
        if path_aliases_candidate(Path::new(ref_raw_path), candidate_path, candidate_identity) {
            aliased = true;
            return true;
        }
        false
    })?;
    Ok(aliased)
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
    if raw.file_name() != Some(file_name) || file_name == "imports" {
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
    let part_path = part_path_for(&final_path);
    Some((final_path, part_path))
}

#[allow(clippy::too_many_arguments)]
fn recover_interrupted_for_media_blocking(
    store: &LibraryStore,
    downloads_dir: &Path,
    canonical_dir: &Path,
    reservation_gate: &Mutex<()>,
    active: &Arc<Mutex<HashMap<String, ActiveDownload>>>,
    next_attempt: &AtomicU64,
    media_id: &MediaId,
    owned_download_id: Option<&str>,
) -> Result<Option<DownloadRecord>, CoreError> {
    let records = store.downloads_for_media(media_id)?;
    let mut recovered_owned = None;
    for record in &records {
        if let Some(updated) = try_recover_record_blocking(
            store,
            downloads_dir,
            reservation_gate,
            active,
            next_attempt,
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

#[allow(clippy::too_many_arguments)]
fn remove_unaliased_corrupted_final(
    store: &LibraryStore,
    reservation_gate: &Mutex<()>,
    active: &Arc<Mutex<HashMap<String, ActiveDownload>>>,
    downloads_dir: &Path,
    canonical_dir: &Path,
    record_id: &str,
    final_path: &Path,
    identity: Option<FileIdentity>,
) -> Result<(), CoreError> {
    let _gate = reservation_gate
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let aliased = store.with_download_read_tx(|tx| {
        let active_snapshot = snapshot_active_map(active);
        is_candidate_file_aliased(
            tx,
            &active_snapshot,
            downloads_dir,
            canonical_dir,
            Some(record_id),
            final_path,
            identity,
        )
    })?;
    if !aliased {
        let _ = std::fs::remove_file(final_path);
    }
    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn try_recover_record_blocking(
    store: &LibraryStore,
    downloads_dir: &Path,
    reservation_gate: &Mutex<()>,
    active: &Arc<Mutex<HashMap<String, ActiveDownload>>>,
    next_attempt: &AtomicU64,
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
    if is_part_file_name(&final_path) {
        return Ok(None);
    }

    // Atomically reserve this download ID + destination path so concurrent `download_stream`
    // or `delete_media_item` calls cannot race with recovery inspection or cleanup.
    let _recovery_guard = if Some(record.id.as_str()) == owned_download_id {
        None
    } else {
        let Some(guard) = reserve_active(
            reservation_gate,
            active,
            next_attempt,
            &record.id,
            &record.media_id,
            &record.plugin_id,
            &record.provider_item_id,
            &final_path,
            None,
        ) else {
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
    if fresh_final != final_path || fresh_part != part_path || is_part_file_name(&fresh_final) {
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
            remove_unaliased_corrupted_final(
                store,
                reservation_gate,
                active,
                downloads_dir,
                canonical_dir,
                &record.id,
                &final_path,
                None,
            )?;
        }
        mark_corrupted_final(store, &record)?;
        return Ok(None);
    }

    let identity = Some(file_identity_from_meta(&meta));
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
        remove_unaliased_corrupted_final(
            store,
            reservation_gate,
            active,
            downloads_dir,
            canonical_dir,
            &record.id,
            &final_path,
            identity,
        )?;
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
        remove_unaliased_corrupted_final(
            store,
            reservation_gate,
            active,
            downloads_dir,
            canonical_dir,
            &record.id,
            &final_path,
            identity,
        )?;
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
        assert_eq!(std::fs::read(completed.local_path).unwrap(), bytes);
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
        let reserve = || {
            manager.reserve_download(
                "dl",
                &media_id,
                "org.vehicoule.ytm",
                "vid-dl",
                "song",
                GrantToken::new(),
            )
        };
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

        fn seek(&self, _load_id: u64, _seek_id: u64, _position_ms: u64) -> Result<(), CoreError> {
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
                &mgr.reservation_gate,
                &mgr.active,
                &mgr.next_attempt,
                "dl-race",
                &media_id,
                "org.vehicoule.ytm",
                "vid-race",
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
            &mgr.reservation_gate,
            &mgr.active,
            &mgr.next_attempt,
            "dl-live",
            &media_active,
            "org.vehicoule.ytm",
            "vid-live",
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

    struct OfflineTestGateway {
        providers: Mutex<Vec<ProviderDescriptor>>,
        grants: Mutex<HashMap<String, (EgressClient, GrantToken)>>,
        resolve_mode: Mutex<ResolveMode>,
        resolve_calls: Mutex<Vec<(String, String)>>,
    }

    #[derive(Clone)]
    enum ResolveMode {
        StreamUrl(String),
        EmptyStreams,
        Error(String),
        Block {
            started: Arc<Notify>,
            release: Arc<Notify>,
            then_url: Option<String>,
        },
    }

    impl OfflineTestGateway {
        fn empty() -> Self {
            Self {
                providers: Mutex::new(Vec::new()),
                grants: Mutex::new(HashMap::new()),
                resolve_mode: Mutex::new(ResolveMode::EmptyStreams),
                resolve_calls: Mutex::new(Vec::new()),
            }
        }

        fn with_music_provider(plugin_id: &str, stream_url: impl Into<String>) -> Self {
            let gw = Self::empty();
            gw.add_provider(
                ProviderDescriptor {
                    id: plugin_id.into(),
                    name: "Test Provider".into(),
                    version: "1.0.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["resolve-stream".into()],
                },
                EgressClient::new_for_loopback_tests(
                    HostAllowlist::parse(&["example.com"]).unwrap(),
                ),
                GrantToken::new(),
            );
            *gw.resolve_mode.lock().unwrap() = ResolveMode::StreamUrl(stream_url.into());
            gw
        }

        fn add_provider(
            &self,
            descriptor: ProviderDescriptor,
            egress: EgressClient,
            grant: GrantToken,
        ) {
            let id = descriptor.id.clone();
            self.providers.lock().unwrap().push(descriptor);
            self.grants.lock().unwrap().insert(id, (egress, grant));
        }

        fn deactivate(&self, plugin_id: &str) {
            self.providers
                .lock()
                .unwrap()
                .retain(|provider| provider.id != plugin_id);
            if let Some((_, grant)) = self.grants.lock().unwrap().remove(plugin_id) {
                grant.retire();
            }
        }
    }

    impl ProviderGateway for OfflineTestGateway {
        fn active_providers(&self) -> Vec<ProviderDescriptor> {
            self.providers.lock().unwrap().clone()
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
            plugin_id: &'a str,
            input: ResolveInput,
            cancel: CallCancel,
        ) -> crate::gateway::BoxFuture<'a, Result<vehicoule_contract::ResolveOutput, CoreError>>
        {
            let provider_id = input.provider_id;
            self.resolve_calls
                .lock()
                .unwrap()
                .push((plugin_id.to_string(), provider_id.clone()));
            let mode = self.resolve_mode.lock().unwrap().clone();
            Box::pin(async move {
                match mode {
                    ResolveMode::StreamUrl(url) => Ok(vehicoule_contract::ResolveOutput {
                        provider_id,
                        streams: vec![Stream {
                            url,
                            mime: "audio/webm".into(),
                            codec: Some("opus".into()),
                            bitrate: Some(128_000),
                            expires_at: None,
                            content_length: None,
                            itag: None,
                            is_progressive: Some(true),
                        }],
                        client_used: None,
                    }),
                    ResolveMode::EmptyStreams => Ok(vehicoule_contract::ResolveOutput {
                        provider_id,
                        streams: Vec::new(),
                        client_used: None,
                    }),
                    ResolveMode::Error(msg) => Err(CoreError::Storage(msg)),
                    ResolveMode::Block {
                        started,
                        release,
                        then_url,
                    } => {
                        started.notify_waiters();
                        tokio::select! {
                            biased;
                            _ = cancel.cancelled() => Err(CoreError::DownloadCancelled),
                            _ = release.notified() => {
                                match then_url {
                                    Some(url) => Ok(vehicoule_contract::ResolveOutput {
                                        provider_id,
                                        streams: vec![Stream {
                                            url,
                                            mime: "audio/webm".into(),
                                            codec: Some("opus".into()),
                                            bitrate: Some(128_000),
                                            expires_at: None,
                                            content_length: None,
                                            itag: None,
                                            is_progressive: Some(true),
                                        }],
                                        client_used: None,
                                    }),
                                    None => Ok(vehicoule_contract::ResolveOutput {
                                        provider_id,
                                        streams: Vec::new(),
                                        client_used: None,
                                    }),
                                }
                            }
                        }
                    }
                }
            })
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

        fn egress_for(&self, plugin_id: &str) -> Option<(EgressClient, GrantToken)> {
            self.grants.lock().unwrap().get(plugin_id).cloned()
        }
    }

    fn insert_media(
        store: &LibraryStore,
        id: &str,
        universe: Universe,
        kind: MediaKind,
        title: &str,
    ) -> MediaId {
        let media_id = MediaId(id.to_string());
        store
            .upsert_media_item(&MediaItem {
                id: media_id.clone(),
                universe,
                kind,
                title: title.to_string(),
                subtitle: None,
                artists: vec!["Creator".into()],
                album: None,
                album_id: None,
                track_number: None,
                disc_number: None,
                duration_ms: Some(180_000),
                isrc: None,
                artwork_url: None,
                artwork_plugin_id: None,
                explicit: false,
                liked: false,
                liked_at_ms: None,
                created_at_ms: 1_000,
                updated_at_ms: 1_000,
            })
            .unwrap();
        media_id
    }

    #[allow(clippy::too_many_arguments)]
    fn seed_download_file(
        store: &LibraryStore,
        mgr: &DownloadManager,
        download_id: &str,
        media_id: &MediaId,
        file_name: &str,
        bytes: Option<&[u8]>,
        status: DownloadStatus,
        updated_at_ms: i64,
    ) -> PathBuf {
        let (final_path, _) = mgr.paths_for(download_id, file_name);
        let len = if let Some(data) = bytes {
            std::fs::write(&final_path, data).unwrap();
            data.len() as u64
        } else {
            0
        };
        let sha = bytes.map(|data| hex::encode(Sha256::digest(data)));
        store
            .upsert_download(&DownloadRecord {
                id: download_id.to_string(),
                media_id: media_id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: format!("prov-{download_id}"),
                source_url: format!("https://secret.example.invalid/token/{download_id}"),
                local_path: final_path.to_string_lossy().to_string(),
                total_bytes: if len > 0 { Some(len) } else { Some(128) },
                downloaded_bytes: if status == DownloadStatus::Completed && len == 0 {
                    128
                } else {
                    len
                },
                etag: Some(format!("\"etag-{download_id}\"")),
                last_modified: None,
                sha256: sha,
                status,
                error_code: None,
                updated_at_ms,
            })
            .unwrap();
        final_path
    }

    #[test]
    fn offline_cross_universe_isolation_and_playback_membership() {
        let store = LibraryStore::open_in_memory().unwrap();
        let dir = TempDirGuard::new("vehicoule-l8-universes");
        let mgr = DownloadManager::new(store.clone(), dir.path()).unwrap();
        let gw = OfflineTestGateway::empty();

        let music_track = insert_media(
            &store,
            "m-track",
            Universe::Music,
            MediaKind::Track,
            "Music Track",
        );
        let music_album = insert_media(
            &store,
            "m-album",
            Universe::Music,
            MediaKind::Album,
            "Music Album",
        );
        let video_movie = insert_media(
            &store,
            "v-movie",
            Universe::Video,
            MediaKind::Movie,
            "Video Movie",
        );
        let book_item = insert_media(
            &store,
            "b-book",
            Universe::Books,
            MediaKind::Book,
            "Offline Book",
        );

        let payload = vec![0x42u8; 256];
        seed_download_file(
            &store,
            &mgr,
            "dl-music-track",
            &music_track,
            "track.audio",
            Some(&payload),
            DownloadStatus::Completed,
            400,
        );
        seed_download_file(
            &store,
            &mgr,
            "dl-music-album",
            &music_album,
            "album.bin",
            Some(&payload),
            DownloadStatus::Completed,
            300,
        );
        seed_download_file(
            &store,
            &mgr,
            "dl-video",
            &video_movie,
            "movie.mp4",
            Some(&payload),
            DownloadStatus::Completed,
            200,
        );
        seed_download_file(
            &store,
            &mgr,
            "dl-book",
            &book_item,
            "book.epub",
            Some(&payload),
            DownloadStatus::Completed,
            100,
        );

        let copies = mgr.offline_page(false, 0, 10, &gw).unwrap();
        assert_eq!(copies.len(), 4);
        assert_eq!(
            copies.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            vec!["dl-music-track", "dl-music-album", "dl-video", "dl-book"]
        );

        // Only completed Music track is playable and an offline_member.
        assert!(copies[0].playable);
        assert!(!copies[1].playable);
        assert!(!copies[2].playable);
        assert!(!copies[3].playable);

        assert!(mgr.offline_member("dl-music-track", &music_track).unwrap());
        assert!(!mgr.offline_member("dl-music-track", &video_movie).unwrap());
        assert!(!mgr.offline_member("dl-music-album", &music_album).unwrap());
        assert!(!mgr.offline_member("dl-video", &video_movie).unwrap());
        assert!(!mgr.offline_member("dl-book", &book_item).unwrap());
        assert!(!mgr.offline_member("missing", &music_track).unwrap());

        // Version tokens must be opaque 64-char hex digests leaking no URLs or paths.
        for entry in &copies {
            assert_eq!(entry.version.len(), 64);
            assert!(
                entry
                    .version
                    .bytes()
                    .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
            );
            assert!(!entry.version.contains("secret"));
            assert_eq!(entry.reclaimable_bytes, 256);
            assert!(entry.can_remove);
            assert!(!entry.can_cancel);
            assert!(!entry.can_retry);
        }

        // Active download of a completed Music track is excluded from copies and offline_member.
        let canonical = mgr.canonical_final_path_for("dl-music-track", "track.audio");
        let _active_guard = reserve_active(
            &mgr.reservation_gate,
            &mgr.active,
            &mgr.next_attempt,
            "dl-music-track",
            &music_track,
            "org.vehicoule.ytm",
            "prov-dl-music-track",
            &canonical,
            Some(CallCancel::new()),
        )
        .unwrap();
        assert!(!mgr.offline_member("dl-music-track", &music_track).unwrap());
        assert_eq!(mgr.offline_page(false, 0, 10, &gw).unwrap().len(), 3);
        let transfers = mgr.offline_page(true, 0, 10, &gw).unwrap();
        assert_eq!(transfers.len(), 1);
        assert_eq!(transfers[0].id, "dl-music-track");
        assert!(!transfers[0].playable);
        assert!(transfers[0].can_cancel);
        assert!(!transfers[0].can_remove);
        assert_eq!(transfers[0].reclaimable_bytes, 0);
    }

    #[test]
    fn offline_pagination_bounds_deterministic_order_and_strict_partitioning() {
        let store = LibraryStore::open_in_memory().unwrap();
        let dir = TempDirGuard::new("vehicoule-l8-pages");
        let mgr = DownloadManager::new(store.clone(), dir.path()).unwrap();
        let gw = OfflineTestGateway::empty();

        assert!(matches!(
            mgr.offline_page(false, 0, 0, &gw),
            Err(CoreError::InvalidInput(_))
        ));
        assert!(matches!(
            mgr.offline_page(true, 0, 101, &gw),
            Err(CoreError::InvalidInput(_))
        ));

        let payload = vec![0x11u8; 64];
        let mut expected_copies = Vec::new();
        let mut expected_non_completed = Vec::new();
        let mut expected_broken_completed = Vec::new();

        for i in 0..145usize {
            let (universe, kind) = match i % 3 {
                0 => (Universe::Music, MediaKind::Track),
                1 => (Universe::Video, MediaKind::Episode),
                _ => (Universe::Books, MediaKind::Chapter),
            };
            let mid = insert_media(&store, &format!("media-{i:03}"), universe, kind, "Item");
            let did = format!("dl-{i:03}");
            let ts = 10_000 - (i as i64 / 2); // Intentional timestamp ties to test ID tiebreak.
            match i % 5 {
                0 | 1 => {
                    seed_download_file(
                        &store,
                        &mgr,
                        &did,
                        &mid,
                        "copy.bin",
                        Some(&payload),
                        DownloadStatus::Completed,
                        ts,
                    );
                    expected_copies.push((ts, did));
                }
                2 => {
                    // Missing final file on a Completed row -> transfers section 3 as Failed.
                    seed_download_file(
                        &store,
                        &mgr,
                        &did,
                        &mid,
                        "missing.bin",
                        None,
                        DownloadStatus::Completed,
                        ts,
                    );
                    expected_broken_completed.push((ts, did));
                }
                3 => {
                    // Interrupted Downloading row -> transfers section 2.
                    seed_download_file(
                        &store,
                        &mgr,
                        &did,
                        &mid,
                        "interrupted.bin",
                        None,
                        DownloadStatus::Downloading,
                        ts,
                    );
                    expected_non_completed.push((ts, did));
                }
                _ => {
                    // Failed row -> transfers section 2.
                    seed_download_file(
                        &store,
                        &mgr,
                        &did,
                        &mid,
                        "failed.bin",
                        None,
                        DownloadStatus::Failed,
                        ts,
                    );
                    expected_non_completed.push((ts, did));
                }
            }
        }

        // Also reserve a pre-DB active transfer -> appears first in transfers section 1.
        let pre_db_media = insert_media(
            &store,
            "media-predb",
            Universe::Music,
            MediaKind::Track,
            "Resolving",
        );
        let pre_db_canon = mgr.canonical_final_path_for("dl-predb", "dl-predb.audio");
        let _pre_db_guard = reserve_active(
            &mgr.reservation_gate,
            &mgr.active,
            &mgr.next_attempt,
            "dl-predb",
            &pre_db_media,
            "org.vehicoule.ytm",
            "prov-predb",
            &pre_db_canon,
            Some(CallCancel::new()),
        )
        .unwrap();

        let sort_desc_ts_asc_id = |list: &mut Vec<(i64, String)>| {
            list.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
        };
        sort_desc_ts_asc_id(&mut expected_copies);
        sort_desc_ts_asc_id(&mut expected_non_completed);
        sort_desc_ts_asc_id(&mut expected_broken_completed);

        // Page through verified copies across batch boundaries (> 64 rows).
        let mut all_copies = Vec::new();
        let mut offset = 0u32;
        loop {
            let page = mgr.offline_page(false, offset, 17, &gw).unwrap();
            if page.is_empty() {
                break;
            }
            offset += page.len() as u32;
            all_copies.extend(page);
        }
        assert_eq!(
            all_copies.iter().map(|e| e.id.clone()).collect::<Vec<_>>(),
            expected_copies
                .iter()
                .map(|(_, id)| id.clone())
                .collect::<Vec<_>>()
        );

        // Page through transfers across all 3 sections.
        let mut all_transfers = Vec::new();
        let mut t_offset = 0u32;
        loop {
            let page = mgr.offline_page(true, t_offset, 19, &gw).unwrap();
            if page.is_empty() {
                break;
            }
            t_offset += page.len() as u32;
            all_transfers.extend(page);
        }
        let mut expected_transfers = vec!["dl-predb".to_string()];
        expected_transfers.extend(expected_non_completed.into_iter().map(|(_, id)| id));
        expected_transfers.extend(expected_broken_completed.into_iter().map(|(_, id)| id));
        assert_eq!(
            all_transfers
                .iter()
                .map(|e| e.id.clone())
                .collect::<Vec<_>>(),
            expected_transfers
        );
        assert_eq!(all_transfers[0].status, DownloadStatus::Queued);
        assert!(all_transfers[0].can_cancel);
        assert!(!all_transfers[0].can_remove);
    }

    #[test]
    fn offline_rejects_missing_partial_empty_symlink_dir_and_import_files_as_copies() {
        let store = LibraryStore::open_in_memory().unwrap();
        let dir = TempDirGuard::new("vehicoule-l8-invalid-files");
        let mgr = DownloadManager::new(store.clone(), dir.path()).unwrap();
        let gw = OfflineTestGateway::empty();

        let imports_dir = mgr.canonical_downloads_dir.join("imports");
        std::fs::create_dir_all(&imports_dir).unwrap();
        let import_file = imports_dir.join(format!("{:064x}", 1u64));
        std::fs::write(&import_file, b"precious-user-import").unwrap();

        let outside_dir = TempDirGuard::new("vehicoule-l8-outside");
        std::fs::create_dir_all(outside_dir.path()).unwrap();
        let outside_secret = outside_dir.path().join("secret.audio");
        std::fs::write(&outside_secret, b"outside-secret-payload").unwrap();

        let make_completed = |id: &str, path: PathBuf, size: u64, ts: i64| -> MediaId {
            let mid = insert_media(
                &store,
                &format!("m-{id}"),
                Universe::Music,
                MediaKind::Track,
                id,
            );
            store
                .upsert_download(&DownloadRecord {
                    id: id.into(),
                    media_id: mid.clone(),
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: format!("p-{id}"),
                    source_url: "https://example.invalid/x".into(),
                    local_path: path.to_string_lossy().to_string(),
                    total_bytes: Some(size),
                    downloaded_bytes: size,
                    etag: None,
                    last_modified: None,
                    sha256: None,
                    status: DownloadStatus::Completed,
                    error_code: None,
                    updated_at_ms: ts,
                })
                .unwrap();
            mid
        };

        // 1. Missing file
        let m_missing = make_completed(
            "dl-missing",
            mgr.paths_for("dl-missing", "gone.audio").0,
            100,
            700,
        );
        // 2. Truncated file (50 bytes on disk vs 100 expected)
        let trunc_path = mgr.paths_for("dl-trunc", "trunc.audio").0;
        std::fs::write(&trunc_path, vec![1u8; 50]).unwrap();
        let m_trunc = make_completed("dl-trunc", trunc_path.clone(), 100, 600);
        // 3. 0-byte file
        let empty_path = mgr.paths_for("dl-empty", "empty.audio").0;
        std::fs::write(&empty_path, b"").unwrap();
        let m_empty = make_completed("dl-empty", empty_path, 0, 500);
        // 4. `.part` file marked Completed
        let part_only = mgr.downloads_dir.join("rogue.audio.part");
        std::fs::write(&part_only, b"partial-data-bytes").unwrap();
        let m_part = make_completed("dl-part", part_only.clone(), 18, 400);
        // 5. Directory
        let dir_path = mgr.downloads_dir.join("fake-dir");
        std::fs::create_dir_all(&dir_path).unwrap();
        let m_dir = make_completed("dl-dir", dir_path.clone(), 10, 300);
        // 6. Import file inside `downloads/imports/`
        let m_import = make_completed("dl-import", import_file.clone(), 20, 200);
        // 7. `downloads/imports` directory itself
        let m_imports_root = make_completed("dl-imports-root", imports_dir.clone(), 20, 150);
        // 8. Symlink inside `downloads_dir` pointing outside (Unix)
        #[cfg(unix)]
        let (sym_path, m_sym) = {
            let sp = mgr.downloads_dir.join("sneaky-symlink.audio");
            std::os::unix::fs::symlink(&outside_secret, &sp).unwrap();
            let mid = make_completed(
                "dl-sym",
                sp.clone(),
                std::fs::metadata(&outside_secret).unwrap().len(),
                100,
            );
            (sp, mid)
        };

        // ZERO verified copies!
        assert!(mgr.offline_page(false, 0, 20, &gw).unwrap().is_empty());
        for (did, mid) in [
            ("dl-missing", &m_missing),
            ("dl-trunc", &m_trunc),
            ("dl-empty", &m_empty),
            ("dl-part", &m_part),
            ("dl-dir", &m_dir),
            ("dl-import", &m_import),
            ("dl-imports-root", &m_imports_root),
        ] {
            assert!(
                !mgr.offline_member(did, mid).unwrap(),
                "{did} must not be playable"
            );
        }
        #[cfg(unix)]
        assert!(!mgr.offline_member("dl-sym", &m_sym).unwrap());

        let transfers = mgr.offline_page(true, 0, 20, &gw).unwrap();
        let by_id: HashMap<&str, &OfflineEntry> =
            transfers.iter().map(|e| (e.id.as_str(), e)).collect();

        assert_eq!(by_id["dl-missing"].status, DownloadStatus::Failed);
        assert_eq!(by_id["dl-missing"].reclaimable_bytes, 0);
        assert_eq!(by_id["dl-trunc"].status, DownloadStatus::Failed);
        assert_eq!(by_id["dl-trunc"].reclaimable_bytes, 50);
        assert_eq!(by_id["dl-empty"].reclaimable_bytes, 0);
        assert_eq!(by_id["dl-part"].status, DownloadStatus::Failed);
        assert_eq!(by_id["dl-part"].reclaimable_bytes, 18);
        assert_eq!(by_id["dl-dir"].reclaimable_bytes, 0);
        assert_eq!(by_id["dl-import"].reclaimable_bytes, 0);
        assert_eq!(by_id["dl-imports-root"].reclaimable_bytes, 0);
        #[cfg(unix)]
        assert_eq!(by_id["dl-sym"].reclaimable_bytes, 0);

        // Removing import, imports-root, dir, and symlink records must NEVER delete imports or symlink targets.
        for target_id in ["dl-import", "dl-imports-root", "dl-dir"] {
            assert!(matches!(
                mgr.manage_download(
                    target_id,
                    &by_id[target_id].version,
                    OfflineAction::Remove,
                    &gw
                )
                .unwrap(),
                OfflineActionOutcome::Applied
            ));
        }
        #[cfg(unix)]
        {
            assert!(matches!(
                mgr.manage_download(
                    "dl-sym",
                    &by_id["dl-sym"].version,
                    OfflineAction::Remove,
                    &gw
                )
                .unwrap(),
                OfflineActionOutcome::Applied
            ));
            assert_eq!(
                std::fs::read(&outside_secret).unwrap(),
                b"outside-secret-payload"
            );
            assert!(std::fs::symlink_metadata(&sym_path).is_ok());
        }
        assert_eq!(
            std::fs::read(&import_file).unwrap(),
            b"precious-user-import"
        );
        assert!(dir_path.is_dir());

        // Removing unaliased truncated and `.part` records reclaims their files cleanly.
        assert!(matches!(
            mgr.manage_download(
                "dl-trunc",
                &by_id["dl-trunc"].version,
                OfflineAction::Remove,
                &gw
            )
            .unwrap(),
            OfflineActionOutcome::Applied
        ));
        assert!(!trunc_path.exists());
        assert!(matches!(
            mgr.manage_download(
                "dl-part",
                &by_id["dl-part"].version,
                OfflineAction::Remove,
                &gw
            )
            .unwrap(),
            OfflineActionOutcome::Applied
        ));
        assert!(!part_only.exists());
    }

    #[test]
    fn offline_alias_protections_and_stale_confirmation_rejection() {
        let store = LibraryStore::open_in_memory().unwrap();
        let root = TempDirGuard::new("vehicoule-l8-aliases");
        let real_dir = root.path().join("real");
        std::fs::create_dir_all(&real_dir).unwrap();
        #[cfg(unix)]
        let link_dir = {
            let ld = root.path().join("link");
            std::os::unix::fs::symlink(&real_dir, &ld).unwrap();
            ld
        };
        #[cfg(not(unix))]
        let link_dir = real_dir.clone();

        let mgr = DownloadManager::new(store.clone(), &link_dir).unwrap();
        let gw = OfflineTestGateway::empty();

        // 1. Two downloads sharing the same canonical file via different path spellings.
        let m1 = insert_media(&store, "m1", Universe::Music, MediaKind::Track, "One");
        let m2 = insert_media(&store, "m2", Universe::Music, MediaKind::Track, "Two");
        let shared_real = real_dir.join("shared.audio");
        let shared_link = link_dir.join("shared.audio");
        std::fs::write(&shared_real, b"shared-audio-bytes").unwrap();
        for (did, mid, path, ts) in [
            ("dl-a1", &m1, &shared_real, 200),
            ("dl-a2", &m2, &shared_link, 100),
        ] {
            store
                .upsert_download(&DownloadRecord {
                    id: did.into(),
                    media_id: mid.clone(),
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: did.into(),
                    source_url: "https://example.invalid/shared".into(),
                    local_path: path.to_string_lossy().to_string(),
                    total_bytes: Some(18),
                    downloaded_bytes: 18,
                    etag: None,
                    last_modified: None,
                    sha256: None,
                    status: DownloadStatus::Completed,
                    error_code: None,
                    updated_at_ms: ts,
                })
                .unwrap();
        }
        let copies = mgr.offline_page(false, 0, 10, &gw).unwrap();
        assert_eq!(copies.len(), 2);
        assert_eq!(copies[0].reclaimable_bytes, 0);
        assert_eq!(copies[1].reclaimable_bytes, 0);
        let stale_v2 = copies[1].version.clone();

        // Remove first alias: record deleted, file preserved!
        assert!(matches!(
            mgr.manage_download("dl-a1", &copies[0].version, OfflineAction::Remove, &gw)
                .unwrap(),
            OfflineActionOutcome::Applied
        ));
        assert!(shared_real.exists());

        // Second alias now has reclaimable_bytes = 18 -> stale 0-byte version MUST be rejected!
        assert!(matches!(
            mgr.manage_download("dl-a2", &stale_v2, OfflineAction::Remove, &gw)
                .unwrap(),
            OfflineActionOutcome::Rejected
        ));
        assert!(shared_real.exists());
        let fresh = mgr.offline_page(false, 0, 10, &gw).unwrap();
        assert_eq!(fresh.len(), 1);
        assert_eq!(fresh[0].reclaimable_bytes, 18);
        assert_ne!(fresh[0].version, stale_v2);
        assert!(matches!(
            mgr.manage_download("dl-a2", &fresh[0].version, OfflineAction::Remove, &gw)
                .unwrap(),
            OfflineActionOutcome::Applied
        ));
        assert!(!shared_real.exists());

        // 2. Part-path aliases in BOTH directions (`foo` + `foo.part` vs `foo.part`).
        let m_base = insert_media(&store, "m-base", Universe::Music, MediaKind::Track, "Base");
        let m_part = insert_media(&store, "m-part", Universe::Music, MediaKind::Track, "Part");
        let foo_final = real_dir.join("overlap.audio");
        let foo_part = real_dir.join("overlap.audio.part");
        std::fs::write(&foo_final, vec![0xAAu8; 30]).unwrap();
        std::fs::write(&foo_part, vec![0xBBu8; 40]).unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-base".into(),
                media_id: m_base,
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "p-base".into(),
                source_url: "https://example.invalid/base".into(),
                local_path: foo_final.to_string_lossy().to_string(),
                total_bytes: Some(30),
                downloaded_bytes: 30,
                etag: None,
                last_modified: None,
                sha256: None,
                status: DownloadStatus::Completed,
                error_code: None,
                updated_at_ms: 400,
            })
            .unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-part-owner".into(),
                media_id: m_part,
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "p-part".into(),
                source_url: "https://example.invalid/part".into(),
                local_path: foo_part.to_string_lossy().to_string(),
                total_bytes: Some(40),
                downloaded_bytes: 40,
                etag: None,
                last_modified: None,
                sha256: None,
                status: DownloadStatus::Failed,
                error_code: None,
                updated_at_ms: 300,
            })
            .unwrap();

        let base_entry = mgr.offline_page(false, 0, 10, &gw).unwrap().remove(0);
        let part_entry = mgr.offline_page(true, 0, 10, &gw).unwrap().remove(0);
        // `dl-base` can reclaim `foo_final` (30) but NOT `foo_part` (aliased by `dl-part-owner`).
        assert_eq!(base_entry.reclaimable_bytes, 30);
        // `dl-part-owner` cannot reclaim `foo_part` (aliased by `dl-base`'s `.part` path).
        assert_eq!(part_entry.reclaimable_bytes, 0);

        // Removing `dl-base` deletes `foo_final` and preserves `foo_part`.
        assert!(matches!(
            mgr.manage_download("dl-base", &base_entry.version, OfflineAction::Remove, &gw)
                .unwrap(),
            OfflineActionOutcome::Applied
        ));
        assert!(!foo_final.exists());
        assert!(foo_part.exists());

        // Now `dl-part-owner` sees 40 reclaimable bytes and rejects stale 0-byte version!
        assert!(matches!(
            mgr.manage_download(
                "dl-part-owner",
                &part_entry.version,
                OfflineAction::Remove,
                &gw
            )
            .unwrap(),
            OfflineActionOutcome::Rejected
        ));
        let refreshed_part = mgr.offline_page(true, 0, 10, &gw).unwrap().remove(0);
        assert_eq!(refreshed_part.reclaimable_bytes, 40);
        assert!(matches!(
            mgr.manage_download(
                "dl-part-owner",
                &refreshed_part.version,
                OfflineAction::Remove,
                &gw
            )
            .unwrap(),
            OfflineActionOutcome::Applied
        ));
        assert!(!foo_part.exists());

        // 3. `provider_refs(role = 'local_file')` direct, symlink, and hardlink protections.
        let m_ref = insert_media(&store, "m-ref", Universe::Music, MediaKind::Track, "Ref");
        let m_dl_direct = insert_media(
            &store,
            "m-dl-direct",
            Universe::Music,
            MediaKind::Track,
            "D",
        );
        let direct_file = real_dir.join("local-ref-shared.audio");
        std::fs::write(&direct_file, vec![0xCCu8; 55]).unwrap();
        store
            .attach_provider_ref(&ProviderRef {
                media_id: m_ref.clone(),
                plugin_id: "local".into(),
                role: RefRole::LocalFile,
                provider_item_id: direct_file.to_string_lossy().to_string(),
                pinned_by_user: true,
                extra_json: None,
                updated_at_ms: 100,
            })
            .unwrap();
        store
            .upsert_download(&DownloadRecord {
                id: "dl-direct-ref".into(),
                media_id: m_dl_direct,
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "p-direct".into(),
                source_url: "https://example.invalid/direct".into(),
                local_path: direct_file.to_string_lossy().to_string(),
                total_bytes: Some(55),
                downloaded_bytes: 55,
                etag: None,
                last_modified: None,
                sha256: None,
                status: DownloadStatus::Completed,
                error_code: None,
                updated_at_ms: 500,
            })
            .unwrap();

        let direct_entry = mgr.offline_page(false, 0, 10, &gw).unwrap().remove(0);
        assert_eq!(direct_entry.reclaimable_bytes, 0);
        assert!(matches!(
            mgr.manage_download(
                "dl-direct-ref",
                &direct_entry.version,
                OfflineAction::Remove,
                &gw
            )
            .unwrap(),
            OfflineActionOutcome::Applied
        ));
        assert!(
            direct_file.exists(),
            "local_file ref target must survive download removal"
        );

        #[cfg(unix)]
        {
            let imports_dir = real_dir.join("imports");
            std::fs::create_dir_all(&imports_dir).unwrap();
            let import_copy = imports_dir.join(format!("{:064x}", 99u64));
            std::fs::write(&import_copy, vec![0xDDu8; 77]).unwrap();
            let hardlinked_dl = real_dir.join("hardlinked.audio");
            std::fs::hard_link(&import_copy, &hardlinked_dl).unwrap();
            let m_hl_ref =
                insert_media(&store, "m-hl-ref", Universe::Music, MediaKind::Track, "HL");
            store
                .attach_provider_ref(&ProviderRef {
                    media_id: m_hl_ref,
                    plugin_id: "local".into(),
                    role: RefRole::LocalFile,
                    provider_item_id: import_copy.to_string_lossy().to_string(),
                    pinned_by_user: true,
                    extra_json: None,
                    updated_at_ms: 100,
                })
                .unwrap();
            let m_hl_dl =
                insert_media(&store, "m-hl-dl", Universe::Music, MediaKind::Track, "HLDL");
            store
                .upsert_download(&DownloadRecord {
                    id: "dl-hardlink".into(),
                    media_id: m_hl_dl,
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: "p-hl".into(),
                    source_url: "https://example.invalid/hl".into(),
                    local_path: hardlinked_dl.to_string_lossy().to_string(),
                    total_bytes: Some(77),
                    downloaded_bytes: 77,
                    etag: None,
                    last_modified: None,
                    sha256: None,
                    status: DownloadStatus::Completed,
                    error_code: None,
                    updated_at_ms: 600,
                })
                .unwrap();

            let hl_entry = mgr.offline_page(false, 0, 10, &gw).unwrap().remove(0);
            assert_eq!(hl_entry.reclaimable_bytes, 0);
            assert!(matches!(
                mgr.manage_download("dl-hardlink", &hl_entry.version, OfflineAction::Remove, &gw)
                    .unwrap(),
                OfflineActionOutcome::Applied
            ));
            assert!(hardlinked_dl.exists());
            assert!(import_copy.exists());

            // Symlink `local_file` ref pointing at download file must also protect it.
            let target_dl = real_dir.join("symref-target.audio");
            std::fs::write(&target_dl, vec![0xEEu8; 66]).unwrap();
            let sym_ref = root.path().join("ref-symlink.audio");
            std::os::unix::fs::symlink(&target_dl, &sym_ref).unwrap();
            let m_sr = insert_media(&store, "m-sr", Universe::Music, MediaKind::Track, "SR");
            store
                .attach_provider_ref(&ProviderRef {
                    media_id: m_sr,
                    plugin_id: "local".into(),
                    role: RefRole::LocalFile,
                    provider_item_id: sym_ref.to_string_lossy().to_string(),
                    pinned_by_user: true,
                    extra_json: None,
                    updated_at_ms: 100,
                })
                .unwrap();
            let m_sr_dl =
                insert_media(&store, "m-sr-dl", Universe::Music, MediaKind::Track, "SRDL");
            store
                .upsert_download(&DownloadRecord {
                    id: "dl-symref".into(),
                    media_id: m_sr_dl,
                    plugin_id: "org.vehicoule.ytm".into(),
                    provider_item_id: "p-sr".into(),
                    source_url: "https://example.invalid/sr".into(),
                    local_path: target_dl.to_string_lossy().to_string(),
                    total_bytes: Some(66),
                    downloaded_bytes: 66,
                    etag: None,
                    last_modified: None,
                    sha256: None,
                    status: DownloadStatus::Completed,
                    error_code: None,
                    updated_at_ms: 700,
                })
                .unwrap();
            let sr_entry = mgr.offline_page(false, 0, 10, &gw).unwrap().remove(0);
            assert_eq!(sr_entry.reclaimable_bytes, 0);
            assert!(matches!(
                mgr.manage_download("dl-symref", &sr_entry.version, OfflineAction::Remove, &gw)
                    .unwrap(),
                OfflineActionOutcome::Applied
            ));
            assert!(target_dl.exists());
        }
    }

    #[test]
    fn offline_remove_preserves_saved_media_likes_playlists_history_and_recovers_pending() {
        let dir = TempDirGuard::new("vehicoule-l8-preserve-recover");
        let db_path = dir.path().join("library.sqlite");
        let downloads_dir = dir.path().join("downloads");
        let store = LibraryStore::open(&db_path).unwrap();
        let mgr = DownloadManager::new(store.clone(), &downloads_dir).unwrap();
        let gw = OfflineTestGateway::empty();

        let track = insert_media(
            &store,
            "m-keep",
            Universe::Music,
            MediaKind::Track,
            "Keep Me",
        );
        store.set_liked(&track, true, 500).unwrap();
        let playlist = crate::model::Collection {
            id: "pl-keep".into(),
            universe: Universe::Music,
            kind: crate::model::CollectionKind::Playlist,
            title: "My Playlist".into(),
            description: None,
            artwork_url: None,
            created_at_ms: 100,
            updated_at_ms: 100,
        };
        store.upsert_collection(&playlist).unwrap();
        store.add_to_collection(&playlist.id, &track, 0).unwrap();
        store
            .record_play_history(&track, 300, 60_000, true)
            .unwrap();
        store
            .upsert_progress(&crate::model::PlaybackProgress {
                media_id: track.clone(),
                position_ms: 42_000,
                duration_ms: Some(180_000),
                completed: false,
                updated_at_ms: 400,
            })
            .unwrap();
        store
            .attach_provider_ref(&ProviderRef {
                media_id: track.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                role: RefRole::Playback,
                provider_item_id: "vid-keep".into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 100,
            })
            .unwrap();

        let final_path = seed_download_file(
            &store,
            &mgr,
            "dl-keep",
            &track,
            "keep.audio",
            Some(&vec![0x77u8; 512]),
            DownloadStatus::Completed,
            600,
        );
        let entry = mgr.offline_page(false, 0, 10, &gw).unwrap().remove(0);
        assert_eq!(entry.reclaimable_bytes, 512);
        assert!(matches!(
            mgr.manage_download("dl-keep", &entry.version, OfflineAction::Remove, &gw)
                .unwrap(),
            OfflineActionOutcome::Applied
        ));

        assert!(!final_path.exists());
        assert!(store.get_download("dl-keep").unwrap().is_none());
        let saved = store.get_media_item(&track).unwrap().unwrap();
        assert!(saved.liked);
        assert_eq!(store.collection_items(&playlist.id).unwrap().len(), 1);
        assert_eq!(store.recent_history(Universe::Music, 10).unwrap().len(), 1);
        assert_eq!(
            store.recent_progress(Universe::Music, 10).unwrap()[0]
                .1
                .position_ms,
            42_000
        );
        assert_eq!(store.refs_for_media(&track).unwrap().len(), 1);

        // Simulate crash with un-swept pending removals (one unaliased, one aliased by local_file).
        let unaliased_orphan = downloads_dir.join("orphan-after-crash.audio");
        let aliased_orphan = downloads_dir.join("aliased-after-crash.audio");
        std::fs::write(&unaliased_orphan, b"orphan-bytes").unwrap();
        std::fs::write(&aliased_orphan, b"protected-bytes").unwrap();
        store
            .attach_provider_ref(&ProviderRef {
                media_id: track.clone(),
                plugin_id: "local".into(),
                role: RefRole::LocalFile,
                provider_item_id: aliased_orphan.to_string_lossy().to_string(),
                pinned_by_user: true,
                extra_json: None,
                updated_at_ms: 700,
            })
            .unwrap();
        store
            .with_download_write_tx(|tx| {
                tx.queue_and_delete_download("nonexistent-1", unaliased_orphan.to_str().unwrap())?;
                tx.queue_and_delete_download("nonexistent-2", aliased_orphan.to_str().unwrap())?;
                Ok(())
            })
            .unwrap();
        drop(mgr);
        drop(store);

        let reopened_store = LibraryStore::open(&db_path).unwrap();
        let _reopened_mgr = DownloadManager::new(reopened_store.clone(), &downloads_dir).unwrap();
        assert!(!unaliased_orphan.exists());
        assert!(aliased_orphan.exists());
        assert!(
            reopened_store
                .pending_download_removals()
                .unwrap()
                .is_empty()
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn offline_ongoing_transfer_live_bytes_cancel_and_finalization_race() {
        let store = LibraryStore::open_in_memory().unwrap();
        let dir = TempDirGuard::new("vehicoule-l8-race");
        let changes = Arc::new(AtomicU64::new(0));
        let changes_cb = Arc::clone(&changes);
        let mgr = Arc::new(
            DownloadManager::new(store.clone(), dir.path())
                .unwrap()
                .with_on_change(Arc::new(move || {
                    changes_cb.fetch_add(1, Ordering::SeqCst);
                })),
        );
        let gw = OfflineTestGateway::empty();
        let media_id = insert_media(
            &store,
            "m-stream",
            Universe::Music,
            MediaKind::Track,
            "Live",
        );

        // Part 1: Live transfer with growing `.part` accepts Cancel using version captured earlier.
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let send_more = Arc::new(Notify::new());
        let send_more_srv = Arc::clone(&send_more);
        let hold_open = Arc::new(Notify::new());
        let hold_open_srv = Arc::clone(&hold_open);
        tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut req = [0u8; 512];
                let _ = sock.read(&mut req).await;
                let header = "HTTP/1.1 200 OK\r\nContent-Length: 32768\r\nETag: \"live-1\"\r\n\r\n";
                let _ = sock.write_all(header.as_bytes()).await;
                let _ = sock.write_all(&[0x1Au8; 4096]).await;
                let _ = sock.flush().await;
                send_more_srv.notified().await;
                let _ = sock.write_all(&[0x2Bu8; 4096]).await;
                let _ = sock.flush().await;
                hold_open_srv.notified().await;
            }
        });

        let egress = Arc::new(EgressClient::new_for_loopback_tests(
            HostAllowlist::parse(&["example.com"]).unwrap(),
        ));
        let (_, part_path) = mgr.paths_for("dl-live-cancel", "live.audio");
        let mgr_task = Arc::clone(&mgr);
        let egress_task = Arc::clone(&egress);
        let media_task = media_id.clone();
        let dl_handle = tokio::spawn(async move {
            mgr_task
                .download_stream(
                    DownloadParams {
                        download_id: "dl-live-cancel".into(),
                        media_id: media_task,
                        plugin_id: "org.vehicoule.ytm".into(),
                        provider_item_id: "vid-live".into(),
                        source_url: format!("http://{addr}/live.audio"),
                        file_name: "live.audio".into(),
                        expected_identity: None,
                    },
                    &egress_task,
                    GrantToken::new(),
                )
                .await
        });

        let timeout = Duration::from_secs(5);
        tokio::time::timeout(timeout, async {
            while regular_file_len(&part_path) < 4096 {
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("first chunk written");

        assert!(mgr.offline_page(false, 0, 10, &gw).unwrap().is_empty());
        let first_snapshot = mgr.offline_page(true, 0, 10, &gw).unwrap().remove(0);
        assert_eq!(first_snapshot.status, DownloadStatus::Downloading);
        assert!(first_snapshot.downloaded_bytes >= 4096);
        assert_eq!(first_snapshot.total_bytes, Some(32_768));
        assert_eq!(first_snapshot.reclaimable_bytes, 0);
        assert!(first_snapshot.can_cancel);
        assert!(!first_snapshot.can_remove);
        assert!(!first_snapshot.can_retry);
        assert!(!first_snapshot.playable);

        // Removing an active download MUST be rejected.
        assert!(matches!(
            mgr.manage_download(
                "dl-live-cancel",
                &first_snapshot.version,
                OfflineAction::Remove,
                &gw
            )
            .unwrap(),
            OfflineActionOutcome::Rejected
        ));

        // Grow `.part` to 8192 bytes, then cancel using `first_snapshot.version` -> MUST succeed!
        send_more.notify_one();
        tokio::time::timeout(timeout, async {
            while regular_file_len(&part_path) < 8192 {
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("second chunk written");

        assert!(matches!(
            mgr.manage_download(
                "dl-live-cancel",
                &first_snapshot.version,
                OfflineAction::Cancel,
                &gw
            )
            .unwrap(),
            OfflineActionOutcome::Applied
        ));
        // Duplicate cancel with same version MUST be rejected!
        assert!(matches!(
            mgr.manage_download(
                "dl-live-cancel",
                &first_snapshot.version,
                OfflineAction::Cancel,
                &gw
            )
            .unwrap(),
            OfflineActionOutcome::Rejected
        ));
        hold_open.notify_one();
        assert!(matches!(
            tokio::time::timeout(timeout, dl_handle)
                .await
                .unwrap()
                .unwrap(),
            Err(CoreError::DownloadCancelled)
        ));

        // Part 2: Finalization race using `before_commit` hook rejects Remove and late Cancel.
        let entered_hook = Arc::new(std::sync::Barrier::new(2));
        let release_hook = Arc::new(std::sync::Barrier::new(2));
        let entered_clone = Arc::clone(&entered_hook);
        let release_clone = Arc::clone(&release_hook);
        let mut mgr_race = DownloadManager::new(store.clone(), dir.path()).unwrap();
        mgr_race.before_commit = Some(Arc::new(move || {
            entered_clone.wait();
            release_clone.wait();
        }));
        let mgr_race = Arc::new(mgr_race);

        let listener2 = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr2 = listener2.local_addr().unwrap();
        tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener2.accept().await {
                let mut req = [0u8; 512];
                let _ = sock.read(&mut req).await;
                let body = vec![0x5Au8; 1024];
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nETag: \"fin-1\"\r\n\r\n",
                    body.len()
                );
                let _ = sock.write_all(header.as_bytes()).await;
                let _ = sock.write_all(&body).await;
                let _ = sock.shutdown().await;
            }
        });

        let mgr_race_task = Arc::clone(&mgr_race);
        let egress_task2 = Arc::clone(&egress);
        let media_race = insert_media(&store, "m-race", Universe::Music, MediaKind::Track, "Race");
        let media_race_task = media_race.clone();
        let fin_handle = tokio::spawn(async move {
            mgr_race_task
                .download_stream(
                    DownloadParams {
                        download_id: "dl-fin-race".into(),
                        media_id: media_race_task,
                        plugin_id: "org.vehicoule.ytm".into(),
                        provider_item_id: "vid-fin".into(),
                        source_url: format!("http://{addr2}/fin.audio"),
                        file_name: "fin.audio".into(),
                        expected_identity: None,
                    },
                    &egress_task2,
                    GrantToken::new(),
                )
                .await
        });

        // Wait until worker is paused right before `begin_commit`.
        tokio::task::spawn_blocking(move || entered_hook.wait())
            .await
            .unwrap();
        let pre_commit_entry = mgr_race
            .offline_page(true, 0, 10, &gw)
            .unwrap()
            .into_iter()
            .find(|e| e.id == "dl-fin-race")
            .unwrap();
        assert!(!pre_commit_entry.can_remove);
        assert!(matches!(
            mgr_race
                .manage_download(
                    "dl-fin-race",
                    &pre_commit_entry.version,
                    OfflineAction::Remove,
                    &gw
                )
                .unwrap(),
            OfflineActionOutcome::Rejected
        ));

        // Release commit and wait for completion.
        tokio::task::spawn_blocking(move || release_hook.wait())
            .await
            .unwrap();
        let completed = tokio::time::timeout(timeout, fin_handle)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        assert_eq!(completed.status, DownloadStatus::Completed);

        // Stale Cancel and stale Remove using pre-commit version MUST both be rejected!
        assert!(matches!(
            mgr_race
                .manage_download(
                    "dl-fin-race",
                    &pre_commit_entry.version,
                    OfflineAction::Cancel,
                    &gw
                )
                .unwrap(),
            OfflineActionOutcome::Rejected
        ));
        assert!(matches!(
            mgr_race
                .manage_download(
                    "dl-fin-race",
                    &pre_commit_entry.version,
                    OfflineAction::Remove,
                    &gw
                )
                .unwrap(),
            OfflineActionOutcome::Rejected
        ));
        assert!(mgr_race.offline_member("dl-fin-race", &media_race).unwrap());
        let final_entry = mgr_race
            .offline_page(false, 0, 10, &gw)
            .unwrap()
            .into_iter()
            .find(|e| e.id == "dl-fin-race")
            .unwrap();
        assert_eq!(final_entry.reclaimable_bytes, 1024);
        assert!(final_entry.playable);
        assert!(changes.load(Ordering::SeqCst) > 0);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn offline_retry_eligibility_and_saved_track_pipeline() {
        let store = LibraryStore::open_in_memory().unwrap();
        let dir = TempDirGuard::new("vehicoule-l8-retry");
        let active_at_notify = Arc::new(Mutex::new(Vec::<bool>::new()));
        let mgr_raw = DownloadManager::new(store.clone(), dir.path()).unwrap();
        let active_map_ref = Arc::clone(&mgr_raw.active);
        let active_at_notify_cb = Arc::clone(&active_at_notify);
        let mgr = mgr_raw.with_on_change(Arc::new(move || {
            let is_active = !active_map_ref.lock().unwrap().is_empty();
            active_at_notify_cb.lock().unwrap().push(is_active);
        }));

        // Start a one-shot loopback server for the final successful retry.
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let body = b"retried-saved-track-audio-payload".to_vec();
        let body_srv = body.clone();
        tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut req = [0u8; 512];
                let _ = sock.read(&mut req).await;
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nETag: \"retry-1\"\r\n\r\n",
                    body_srv.len()
                );
                let _ = sock.write_all(header.as_bytes()).await;
                let _ = sock.write_all(&body_srv).await;
                let _ = sock.shutdown().await;
            }
        });
        let stream_url = format!("http://{addr}/retry.audio");

        let track = insert_media(
            &store,
            "m-retry",
            Universe::Music,
            MediaKind::Track,
            "Retry",
        );
        store
            .attach_provider_ref(&ProviderRef {
                media_id: track.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                role: RefRole::Playback,
                provider_item_id: "vid-retry".into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 100,
            })
            .unwrap();
        let dl_id = saved_track_download_id(&track, "org.vehicoule.ytm", "vid-retry");
        let (expected_final, _) = mgr.paths_for(&dl_id, &saved_track_file_name(&dl_id));
        store
            .upsert_download(&DownloadRecord {
                id: dl_id.clone(),
                media_id: track.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-retry".into(),
                source_url: "https://example.invalid/old".into(),
                local_path: expected_final.to_string_lossy().to_string(),
                total_bytes: Some(body.len() as u64),
                downloaded_bytes: 0,
                etag: None,
                last_modified: None,
                sha256: None,
                status: DownloadStatus::Failed,
                error_code: Some("egress_error".into()),
                updated_at_ms: 500,
            })
            .unwrap();

        // Also seed ineligible rows: custom ID, Video, and custom local_path.
        let m_video = insert_media(&store, "m-vid", Universe::Video, MediaKind::Movie, "Vid");
        let vid_id = saved_track_download_id(&m_video, "org.vehicoule.ytm", "vid-movie");
        let (vid_final, _) = mgr.paths_for(&vid_id, &saved_track_file_name(&vid_id));
        store
            .upsert_download(&DownloadRecord {
                id: vid_id.clone(),
                media_id: m_video,
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-movie".into(),
                source_url: "https://example.invalid/vid".into(),
                local_path: vid_final.to_string_lossy().to_string(),
                total_bytes: Some(100),
                downloaded_bytes: 0,
                etag: None,
                last_modified: None,
                sha256: None,
                status: DownloadStatus::Failed,
                error_code: None,
                updated_at_ms: 400,
            })
            .unwrap();
        let m_custom = insert_media(&store, "m-custom", Universe::Music, MediaKind::Track, "C");
        seed_download_file(
            &store,
            &mgr,
            "custom-non-saved-id",
            &m_custom,
            "custom.audio",
            None,
            DownloadStatus::Failed,
            300,
        );

        // 1. Inactive provider -> can_retry is false.
        let empty_gw = OfflineTestGateway::empty();
        let entry_no_prov = mgr
            .offline_page(true, 0, 10, &empty_gw)
            .unwrap()
            .into_iter()
            .find(|e| e.id == dl_id)
            .unwrap();
        assert!(!entry_no_prov.can_retry);
        assert!(matches!(
            mgr.manage_download(
                &dl_id,
                &entry_no_prov.version,
                OfflineAction::Retry,
                &empty_gw
            )
            .unwrap(),
            OfflineActionOutcome::Rejected
        ));

        // 2. Provider lacking `resolve-stream` -> can_retry is false.
        let catalog_only_gw = OfflineTestGateway::empty();
        catalog_only_gw.add_provider(
            ProviderDescriptor {
                id: "org.vehicoule.ytm".into(),
                name: "Catalog Only".into(),
                version: "1.0.0".into(),
                universes: vec![Universe::Music],
                capabilities: vec!["catalog".into()],
            },
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap()),
            GrantToken::new(),
        );
        let entry_cat_only = mgr
            .offline_page(true, 0, 10, &catalog_only_gw)
            .unwrap()
            .into_iter()
            .find(|e| e.id == dl_id)
            .unwrap();
        assert!(!entry_cat_only.can_retry);

        // 3. Valid active provider -> ONLY `dl_id` has `can_retry == true` (not video, not custom).
        let gw = OfflineTestGateway::with_music_provider("org.vehicoule.ytm", &stream_url);
        let transfers = mgr.offline_page(true, 0, 10, &gw).unwrap();
        let by_id: HashMap<&str, &OfflineEntry> =
            transfers.iter().map(|e| (e.id.as_str(), e)).collect();
        assert!(by_id[dl_id.as_str()].can_retry);
        assert!(!by_id[vid_id.as_str()].can_retry);
        assert!(!by_id["custom-non-saved-id"].can_retry);

        // 4. Pinned different playback ref -> primary ref no longer matches -> can_retry is false.
        gw.add_provider(
            ProviderDescriptor {
                id: "org.vehicoule.alt".into(),
                name: "Alt".into(),
                version: "1.0.0".into(),
                universes: vec![Universe::Music],
                capabilities: vec!["resolve-stream".into()],
            },
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap()),
            GrantToken::new(),
        );
        store
            .set_playback_override(&track, "org.vehicoule.alt", "alt-id", 600)
            .unwrap();
        let entry_overridden = mgr
            .offline_page(true, 0, 10, &gw)
            .unwrap()
            .into_iter()
            .find(|e| e.id == dl_id)
            .unwrap();
        assert!(!entry_overridden.can_retry);
        // Restore pin to original provider ref.
        store
            .set_playback_override(&track, "org.vehicoule.ytm", "vid-retry", 700)
            .unwrap();

        // 5. Resolve failure transitions cleanly from `Queued` -> `Failed` (never stuck in Queued).
        *gw.resolve_mode.lock().unwrap() = ResolveMode::EmptyStreams;
        let entry_ready = mgr
            .offline_page(true, 0, 10, &gw)
            .unwrap()
            .into_iter()
            .find(|e| e.id == dl_id)
            .unwrap();
        assert!(entry_ready.can_retry);
        let reserved = match mgr
            .manage_download(&dl_id, &entry_ready.version, OfflineAction::Retry, &gw)
            .unwrap()
        {
            OfflineActionOutcome::RetryReserved(r) => r,
            other => panic!("expected RetryReserved, got {other:?}"),
        };
        assert_eq!(
            store.get_download(&dl_id).unwrap().unwrap().status,
            DownloadStatus::Queued
        );
        assert!(mgr.run_reserved_retry(reserved, &gw).await.is_err());
        let after_fail = store.get_download(&dl_id).unwrap().unwrap();
        assert_eq!(after_fail.status, DownloadStatus::Failed);
        assert_eq!(after_fail.error_code.as_deref(), Some("no_stream"));

        // 5b. Provider resolve error transitions cleanly to `Failed` with `resolve_failed`.
        *gw.resolve_mode.lock().unwrap() = ResolveMode::Error("upstream unavailable".into());
        let entry_after_empty = mgr
            .offline_page(true, 0, 10, &gw)
            .unwrap()
            .into_iter()
            .find(|e| e.id == dl_id)
            .unwrap();
        let reserved_err = match mgr
            .manage_download(
                &dl_id,
                &entry_after_empty.version,
                OfflineAction::Retry,
                &gw,
            )
            .unwrap()
        {
            OfflineActionOutcome::RetryReserved(r) => r,
            other => panic!("expected RetryReserved, got {other:?}"),
        };
        assert!(mgr.run_reserved_retry(reserved_err, &gw).await.is_err());
        let after_resolve_err = store.get_download(&dl_id).unwrap().unwrap();
        assert_eq!(after_resolve_err.status, DownloadStatus::Failed);
        assert_eq!(
            after_resolve_err.error_code.as_deref(),
            Some("resolve_failed")
        );

        // 6. Cancel during resolve transitions cleanly to `Cancelled`.
        let started = Arc::new(Notify::new());
        let release = Arc::new(Notify::new());
        *gw.resolve_mode.lock().unwrap() = ResolveMode::Block {
            started: Arc::clone(&started),
            release: Arc::clone(&release),
            then_url: None,
        };
        let entry_before_cancel = mgr
            .offline_page(true, 0, 10, &gw)
            .unwrap()
            .into_iter()
            .find(|e| e.id == dl_id)
            .unwrap();
        let reserved_cancel = match mgr
            .manage_download(
                &dl_id,
                &entry_before_cancel.version,
                OfflineAction::Retry,
                &gw,
            )
            .unwrap()
        {
            OfflineActionOutcome::RetryReserved(r) => r,
            other => panic!("expected RetryReserved, got {other:?}"),
        };
        let mgr_c = mgr.clone();
        let gw_c = Arc::new(gw);
        let gw_task = Arc::clone(&gw_c);
        // notify_waiters does not retain a permit for a late subscriber.
        let resolve_started = started.notified();
        tokio::pin!(resolve_started);
        resolve_started.as_mut().enable();
        let cancel_task = tokio::spawn(async move {
            mgr_c
                .run_reserved_retry(reserved_cancel, gw_task.as_ref())
                .await
        });
        tokio::time::timeout(Duration::from_secs(5), resolve_started)
            .await
            .expect("resolve started");
        let queued_entry = mgr
            .offline_page(true, 0, 10, gw_c.as_ref())
            .unwrap()
            .into_iter()
            .find(|e| e.id == dl_id)
            .unwrap();
        assert_eq!(queued_entry.status, DownloadStatus::Queued);
        assert!(queued_entry.can_cancel);
        assert!(!queued_entry.can_retry);
        assert!(!queued_entry.can_remove);
        assert!(matches!(
            mgr.manage_download(
                &dl_id,
                &queued_entry.version,
                OfflineAction::Cancel,
                gw_c.as_ref()
            )
            .unwrap(),
            OfflineActionOutcome::Applied
        ));
        assert!(matches!(
            tokio::time::timeout(Duration::from_secs(5), cancel_task)
                .await
                .unwrap()
                .unwrap(),
            Err(CoreError::DownloadCancelled)
        ));
        assert_eq!(
            store.get_download(&dl_id).unwrap().unwrap().status,
            DownloadStatus::Cancelled
        );

        // 7. Successful retry downloads from loopback HTTP and moves to verified copies.
        *gw_c.resolve_mode.lock().unwrap() = ResolveMode::StreamUrl(stream_url);
        active_at_notify.lock().unwrap().clear();
        let entry_for_ok = mgr
            .offline_page(true, 0, 10, gw_c.as_ref())
            .unwrap()
            .into_iter()
            .find(|e| e.id == dl_id)
            .unwrap();
        assert!(entry_for_ok.can_retry);
        let reserved_ok = match mgr
            .manage_download(
                &dl_id,
                &entry_for_ok.version,
                OfflineAction::Retry,
                gw_c.as_ref(),
            )
            .unwrap()
        {
            OfflineActionOutcome::RetryReserved(r) => r,
            other => panic!("expected RetryReserved, got {other:?}"),
        };
        let completed = mgr
            .run_reserved_retry(reserved_ok, gw_c.as_ref())
            .await
            .expect("retry succeeds");
        assert_eq!(completed.status, DownloadStatus::Completed);
        assert_eq!(std::fs::read(&expected_final).unwrap(), body);
        assert!(mgr.offline_member(&dl_id, &track).unwrap());
        let copies = mgr.offline_page(false, 0, 10, gw_c.as_ref()).unwrap();
        assert_eq!(copies.len(), 1);
        assert_eq!(copies[0].id, dl_id);
        assert!(copies[0].playable);
        assert!(!copies[0].can_retry);
        assert_eq!(copies[0].reclaimable_bytes, body.len() as u64);
        // The final notification MUST run AFTER the active reservation was dropped!
        assert_eq!(
            active_at_notify.lock().unwrap().last().copied(),
            Some(false)
        );

        // Deactivating provider drops retry eligibility immediately.
        gw_c.deactivate("org.vehicoule.ytm");
        assert!(
            gw_c.active_providers()
                .iter()
                .all(|p| p.id != "org.vehicoule.ytm")
        );
    }

    struct ScanGate {
        entered: (Mutex<bool>, std::sync::Condvar),
        released: (Mutex<bool>, std::sync::Condvar),
    }

    impl ScanGate {
        fn new() -> Arc<Self> {
            Arc::new(Self {
                entered: (Mutex::new(false), std::sync::Condvar::new()),
                released: (Mutex::new(false), std::sync::Condvar::new()),
            })
        }

        fn hook(self: &Arc<Self>, safety_timeout: Duration) -> Arc<dyn Fn() + Send + Sync> {
            let gate = Arc::clone(self);
            Arc::new(move || {
                {
                    let mut entered = gate.entered.0.lock().unwrap();
                    *entered = true;
                    gate.entered.1.notify_all();
                }
                let released = gate.released.0.lock().unwrap();
                let _ = gate
                    .released
                    .1
                    .wait_timeout_while(released, safety_timeout, |done| !*done)
                    .unwrap();
            })
        }

        fn wait_entered(&self, timeout: Duration) -> bool {
            let entered = self.entered.0.lock().unwrap();
            let (guard, _) = self
                .entered
                .1
                .wait_timeout_while(entered, timeout, |ready| !*ready)
                .unwrap();
            *guard
        }

        fn release(&self) {
            let mut released = self.released.0.lock().unwrap();
            *released = true;
            self.released.1.notify_all();
        }
    }

    struct ScanGateGuard(Arc<ScanGate>);

    impl ScanGateGuard {
        fn release(&self) {
            self.0.release();
        }
    }

    impl Drop for ScanGateGuard {
        fn drop(&mut self) {
            self.0.release();
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn offline_page_blocked_scan_does_not_block_cancel_reservation_or_commit() {
        let timeout = Duration::from_secs(5);
        let store = LibraryStore::open_in_memory().unwrap();
        let dir = TempDirGuard::new("vehicoule-l8-nonblocking-page");
        let changes = Arc::new(AtomicU64::new(0));
        let changes_cb = Arc::clone(&changes);
        let mgr = Arc::new(
            DownloadManager::new(store.clone(), dir.path())
                .unwrap()
                .with_on_change(Arc::new(move || {
                    changes_cb.fetch_add(1, Ordering::SeqCst);
                })),
        );

        // Seed a verified copy so `offline_page(false, ...)` runs DB read + file check + alias scan.
        let copy_media = insert_media(
            &store,
            "m-verified-copy",
            Universe::Music,
            MediaKind::Track,
            "Verified Copy",
        );
        let copy_path = seed_download_file(
            &store,
            &mgr,
            "dl-verified-copy",
            &copy_media,
            "verified.audio",
            Some(&vec![0x33u8; 512]),
            DownloadStatus::Completed,
            1_000,
        );

        // Task A: pre-DB `download_saved_track` blocked in provider `resolve`.
        let resolve_media = insert_media(
            &store,
            "m-resolve-cancel",
            Universe::Music,
            MediaKind::Track,
            "Resolving Track",
        );
        store
            .attach_provider_ref(&ProviderRef {
                media_id: resolve_media.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                role: RefRole::Playback,
                provider_item_id: "vid-resolve-cancel".into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 200,
            })
            .unwrap();
        let resolve_dl_id =
            saved_track_download_id(&resolve_media, "org.vehicoule.ytm", "vid-resolve-cancel");
        let gw = Arc::new(OfflineTestGateway::with_music_provider(
            "org.vehicoule.ytm",
            "http://127.0.0.1:1/unused",
        ));
        let resolve_started = Arc::new(Notify::new());
        let resolve_release = Arc::new(Notify::new());
        *gw.resolve_mode.lock().unwrap() = ResolveMode::Block {
            started: Arc::clone(&resolve_started),
            release: Arc::clone(&resolve_release),
            then_url: None,
        };
        let resolve_started_fut = resolve_started.notified();
        tokio::pin!(resolve_started_fut);
        resolve_started_fut.as_mut().enable();

        let mgr_resolve = Arc::clone(&mgr);
        let gw_resolve = Arc::clone(&gw);
        let resolve_media_task = resolve_media.clone();
        let resolve_handle = tokio::spawn(async move {
            mgr_resolve
                .download_saved_track(resolve_media_task, gw_resolve.as_ref())
                .await
        });
        tokio::time::timeout(timeout, resolve_started_fut)
            .await
            .expect("resolve task started");

        // Task B: active streaming `download_stream` paused mid-body on loopback TCP.
        let stream_media = insert_media(
            &store,
            "m-stream-cancel",
            Universe::Music,
            MediaKind::Track,
            "Streaming Track",
        );
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (stream_disconnected_tx, stream_disconnected_rx) = tokio::sync::oneshot::channel();
        let srv_handle = tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut req = [0u8; 512];
                let _ = sock.read(&mut req).await;
                let header = "HTTP/1.1 200 OK\r\nContent-Length: 32768\r\nETag: \"blk-1\"\r\n\r\n";
                let _ = sock.write_all(header.as_bytes()).await;
                let _ = sock.write_all(&[0x44u8; 4096]).await;
                let _ = sock.flush().await;
                let mut eof_buf = [0u8; 64];
                loop {
                    match sock.read(&mut eof_buf).await {
                        Ok(0) | Err(_) => {
                            let _ = stream_disconnected_tx.send(());
                            break;
                        }
                        Ok(_) => {}
                    }
                }
            }
        });

        let egress = Arc::new(EgressClient::new_for_loopback_tests(
            HostAllowlist::parse(&["example.com"]).unwrap(),
        ));
        let (_, stream_part_path) = mgr.paths_for("dl-stream-cancel", "stream.audio");
        let mgr_stream = Arc::clone(&mgr);
        let egress_stream = Arc::clone(&egress);
        let stream_media_task = stream_media.clone();
        let stream_handle = tokio::spawn(async move {
            mgr_stream
                .download_stream(
                    DownloadParams {
                        download_id: "dl-stream-cancel".into(),
                        media_id: stream_media_task,
                        plugin_id: "org.vehicoule.ytm".into(),
                        provider_item_id: "vid-stream-cancel".into(),
                        source_url: format!("http://{addr}/stream.audio"),
                        file_name: "stream.audio".into(),
                        expected_identity: None,
                    },
                    &egress_stream,
                    GrantToken::new(),
                )
                .await
        });
        tokio::time::timeout(timeout, async {
            while regular_file_len(&stream_part_path) < 4096 {
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("stream wrote first chunk");

        // Capture live versions before blocking `offline_page`.
        let transfers_before = mgr.offline_page(true, 0, 10, gw.as_ref()).unwrap();
        let resolve_entry = transfers_before
            .iter()
            .find(|e| e.id == resolve_dl_id)
            .expect("pre-DB resolve entry visible")
            .clone();
        let stream_entry = transfers_before
            .iter()
            .find(|e| e.id == "dl-stream-cancel")
            .expect("streaming entry visible")
            .clone();
        assert!(resolve_entry.can_cancel);
        assert!(stream_entry.can_cancel);

        // Start a blocked `offline_page(false, ...)` paused inside SQLite read tx + alias scan.
        let gate = ScanGate::new();
        let gate_guard = ScanGateGuard(Arc::clone(&gate));
        let mut blocked_mgr = (*mgr).clone();
        blocked_mgr.during_offline_page_scan = Some(gate.hook(Duration::from_secs(10)));
        let gw_page = Arc::clone(&gw);
        let page_handle = tokio::task::spawn_blocking(move || {
            blocked_mgr.offline_page(false, 0, 10, gw_page.as_ref())
        });
        let gate_wait = Arc::clone(&gate);
        assert!(
            tokio::task::spawn_blocking(move || gate_wait.wait_entered(timeout))
                .await
                .unwrap(),
            "offline_page must reach filesystem alias scan"
        );

        // 1. Stale-version Cancel must be rejected immediately while `offline_page` is blocked.
        let mgr_c1 = Arc::clone(&mgr);
        let gw_c1 = Arc::clone(&gw);
        let resolve_id_c1 = resolve_dl_id.clone();
        let stale_outcome = tokio::time::timeout(
            timeout,
            tokio::task::spawn_blocking(move || {
                mgr_c1.manage_download(
                    &resolve_id_c1,
                    "0000000000000000000000000000000000000000000000000000000000000000",
                    OfflineAction::Cancel,
                    gw_c1.as_ref(),
                )
            }),
        )
        .await
        .expect("stale Cancel must not block on offline_page")
        .unwrap()
        .unwrap();
        assert!(matches!(stale_outcome, OfflineActionOutcome::Rejected));

        // 2. Valid Cancel on pre-DB resolving task succeeds immediately AND reaches task while blocked.
        let mgr_c2 = Arc::clone(&mgr);
        let gw_c2 = Arc::clone(&gw);
        let resolve_id_c2 = resolve_dl_id.clone();
        let resolve_ver_c2 = resolve_entry.version.clone();
        let applied_a = tokio::time::timeout(
            timeout,
            tokio::task::spawn_blocking(move || {
                mgr_c2.manage_download(
                    &resolve_id_c2,
                    &resolve_ver_c2,
                    OfflineAction::Cancel,
                    gw_c2.as_ref(),
                )
            }),
        )
        .await
        .expect("Cancel of pre-DB task must not block on offline_page")
        .unwrap()
        .unwrap();
        assert!(matches!(applied_a, OfflineActionOutcome::Applied));

        // Duplicate Cancel with the same version is rejected immediately while blocked.
        let mgr_c3 = Arc::clone(&mgr);
        let gw_c3 = Arc::clone(&gw);
        let resolve_id_c3 = resolve_dl_id.clone();
        let resolve_ver_c3 = resolve_entry.version.clone();
        let dup_a = tokio::time::timeout(
            timeout,
            tokio::task::spawn_blocking(move || {
                mgr_c3.manage_download(
                    &resolve_id_c3,
                    &resolve_ver_c3,
                    OfflineAction::Cancel,
                    gw_c3.as_ref(),
                )
            }),
        )
        .await
        .expect("duplicate Cancel must not block on offline_page")
        .unwrap()
        .unwrap();
        assert!(matches!(dup_a, OfflineActionOutcome::Rejected));

        // The resolving task MUST observe cancellation and release its guard while page is STILL blocked!
        let resolve_res = tokio::time::timeout(timeout, resolve_handle)
            .await
            .expect("resolving task must cancel while offline_page is still blocked")
            .unwrap();
        assert!(matches!(resolve_res, Err(CoreError::DownloadCancelled)));
        assert!(!mgr.is_active(&resolve_dl_id));

        // 3. Valid Cancel on active streaming task succeeds immediately AND closes HTTP stream while blocked.
        let mgr_c4 = Arc::clone(&mgr);
        let gw_c4 = Arc::clone(&gw);
        let stream_ver = stream_entry.version.clone();
        let applied_b = tokio::time::timeout(
            timeout,
            tokio::task::spawn_blocking(move || {
                mgr_c4.manage_download(
                    "dl-stream-cancel",
                    &stream_ver,
                    OfflineAction::Cancel,
                    gw_c4.as_ref(),
                )
            }),
        )
        .await
        .expect("Cancel of streaming task must not block on offline_page")
        .unwrap()
        .unwrap();
        assert!(matches!(applied_b, OfflineActionOutcome::Applied));
        tokio::time::timeout(timeout, stream_disconnected_rx)
            .await
            .expect("streaming task must receive cancellation and close socket while offline_page is blocked")
            .unwrap();

        // 4. New reservation and finalization `begin_commit` must not block while `offline_page` is blocked.
        let mgr_res = Arc::clone(&mgr);
        let reserve_media = MediaId("m-new-reserve".into());
        tokio::time::timeout(
            timeout,
            tokio::task::spawn_blocking(move || {
                let exec = mgr_res
                    .reserve_download(
                        "dl-new-reserve",
                        &reserve_media,
                        "org.vehicoule.ytm",
                        "vid-new-reserve",
                        "new-reserve.audio",
                        GrantToken::new(),
                    )
                    .expect("reserve_download must succeed while offline_page is blocked");
                exec.active_guard
                    .begin_commit(&exec.grant)
                    .expect("begin_commit must succeed while offline_page is blocked");
                drop(exec);
            }),
        )
        .await
        .expect("reservation and begin_commit must not block on offline_page")
        .unwrap();

        // Release `offline_page` and confirm clean completion and persisted state.
        gate_guard.release();
        let copies = tokio::time::timeout(timeout, page_handle)
            .await
            .expect("offline_page completes after release")
            .unwrap()
            .unwrap();
        assert_eq!(copies.len(), 1);
        assert_eq!(copies[0].id, "dl-verified-copy");
        assert_eq!(copies[0].reclaimable_bytes, 512);

        let stream_res = tokio::time::timeout(timeout, stream_handle)
            .await
            .expect("streaming task persists cancellation after offline_page finishes")
            .unwrap();
        assert!(matches!(stream_res, Err(CoreError::DownloadCancelled)));
        let _ = tokio::time::timeout(timeout, srv_handle).await;
        assert_eq!(
            store
                .get_download("dl-stream-cancel")
                .unwrap()
                .unwrap()
                .status,
            DownloadStatus::Cancelled
        );
        assert!(!stream_part_path.exists());
        assert!(mgr.active.lock().unwrap().is_empty());

        // Transactional stale-version rejection and verified Remove still work after unblock.
        assert!(matches!(
            mgr.manage_download(
                "dl-verified-copy",
                "0000000000000000000000000000000000000000000000000000000000000000",
                OfflineAction::Remove,
                gw.as_ref()
            )
            .unwrap(),
            OfflineActionOutcome::Rejected
        ));
        assert!(copy_path.exists());
        assert!(matches!(
            mgr.manage_download(
                "dl-verified-copy",
                &copies[0].version,
                OfflineAction::Remove,
                gw.as_ref()
            )
            .unwrap(),
            OfflineActionOutcome::Applied
        ));
        assert!(!copy_path.exists());
        assert!(changes.load(Ordering::SeqCst) > 0);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn offline_cancel_delivers_signal_during_blocked_page_when_on_change_reads_sqlite() {
        let timeout = Duration::from_secs(5);
        let store = LibraryStore::open_in_memory().unwrap();
        let dir = TempDirGuard::new("vehicoule-l8-on-change-db");

        // Mirror `vehicoule-ffi`'s `on_change` hook which reads from `LibraryStore` (acquiring SQLite).
        let on_change_count = Arc::new(AtomicU64::new(0));
        let (both_entered_tx, both_entered_rx) = tokio::sync::oneshot::channel();
        let both_entered_tx = Arc::new(Mutex::new(Some(both_entered_tx)));
        let armed = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let store_cb = store.clone();
        let count_cb = Arc::clone(&on_change_count);
        let both_cb = Arc::clone(&both_entered_tx);
        let armed_cb = Arc::clone(&armed);
        let mgr = Arc::new(
            DownloadManager::new(store.clone(), dir.path())
                .unwrap()
                .with_on_change(Arc::new(move || {
                    if armed_cb.load(Ordering::SeqCst)
                        && count_cb.fetch_add(1, Ordering::SeqCst) + 1 >= 2
                        && let Some(tx) = both_cb.lock().unwrap().take()
                    {
                        let _ = tx.send(());
                    }
                    let _ = store_cb.list_incomplete_downloads();
                })),
        );

        let copy_media = insert_media(
            &store,
            "m-copy-dbcb",
            Universe::Music,
            MediaKind::Track,
            "Copy",
        );
        seed_download_file(
            &store,
            &mgr,
            "dl-copy-dbcb",
            &copy_media,
            "copy.audio",
            Some(&vec![0x55u8; 256]),
            DownloadStatus::Completed,
            1_000,
        );

        let resolve_media = insert_media(
            &store,
            "m-resolve-dbcb",
            Universe::Music,
            MediaKind::Track,
            "Resolve",
        );
        store
            .attach_provider_ref(&ProviderRef {
                media_id: resolve_media.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                role: RefRole::Playback,
                provider_item_id: "vid-dbcb".into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 200,
            })
            .unwrap();
        let resolve_dl_id =
            saved_track_download_id(&resolve_media, "org.vehicoule.ytm", "vid-dbcb");
        let gw = Arc::new(OfflineTestGateway::with_music_provider(
            "org.vehicoule.ytm",
            "http://127.0.0.1:1/unused",
        ));
        let resolve_started = Arc::new(Notify::new());
        let resolve_release = Arc::new(Notify::new());
        *gw.resolve_mode.lock().unwrap() = ResolveMode::Block {
            started: Arc::clone(&resolve_started),
            release: Arc::clone(&resolve_release),
            then_url: None,
        };
        let resolve_started_fut = resolve_started.notified();
        tokio::pin!(resolve_started_fut);
        resolve_started_fut.as_mut().enable();

        let mgr_dl = Arc::clone(&mgr);
        let gw_dl = Arc::clone(&gw);
        let dl_handle = tokio::spawn(async move {
            mgr_dl
                .download_saved_track(resolve_media, gw_dl.as_ref())
                .await
        });
        tokio::time::timeout(timeout, resolve_started_fut)
            .await
            .expect("resolve started");

        let entry = mgr
            .offline_page(true, 0, 10, gw.as_ref())
            .unwrap()
            .into_iter()
            .find(|e| e.id == resolve_dl_id)
            .expect("active resolve entry");

        // Block `offline_page(false, ...)` while holding SQLite.
        let gate = ScanGate::new();
        let gate_guard = ScanGateGuard(Arc::clone(&gate));
        let mut blocked_mgr = (*mgr).clone();
        blocked_mgr.during_offline_page_scan = Some(gate.hook(Duration::from_secs(10)));
        let gw_page = Arc::clone(&gw);
        let page_handle = tokio::task::spawn_blocking(move || {
            blocked_mgr.offline_page(false, 0, 10, gw_page.as_ref())
        });
        let gate_wait = Arc::clone(&gate);
        assert!(
            tokio::task::spawn_blocking(move || gate_wait.wait_entered(timeout))
                .await
                .unwrap()
        );

        // Arm the counter, then issue `manage_download(Cancel)` on another thread.
        armed.store(true, Ordering::SeqCst);
        let mgr_cancel = Arc::clone(&mgr);
        let gw_cancel = Arc::clone(&gw);
        let dl_id_cancel = resolve_dl_id.clone();
        let version_cancel = entry.version.clone();
        let cancel_handle = tokio::task::spawn_blocking(move || {
            mgr_cancel.manage_download(
                &dl_id_cancel,
                &version_cancel,
                OfflineAction::Cancel,
                gw_cancel.as_ref(),
            )
        });

        // Both `manage_download(Cancel)` and the cancelled `download_saved_track` task
        // MUST signal and reach `on_change` (dropping the active guard first) WHILE
        // `offline_page` is STILL holding SQLite.
        tokio::time::timeout(timeout, both_entered_rx)
            .await
            .expect("cancel signal must reach resolving task while offline_page holds SQLite")
            .unwrap();
        assert!(!mgr.is_active(&resolve_dl_id));

        // Releasing `offline_page` lets every thread finish cleanly with no deadlock.
        gate_guard.release();
        let copies = tokio::time::timeout(timeout, page_handle)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        assert_eq!(copies.len(), 1);
        let outcome = tokio::time::timeout(timeout, cancel_handle)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        assert!(matches!(outcome, OfflineActionOutcome::Applied));
        let dl_res = tokio::time::timeout(timeout, dl_handle)
            .await
            .unwrap()
            .unwrap();
        assert!(matches!(dl_res, Err(CoreError::DownloadCancelled)));
        assert!(mgr.active.lock().unwrap().is_empty());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn queued_mutations_during_blocked_offline_page_do_not_block_unrelated_cancel_or_commit()
    {
        let timeout = Duration::from_secs(5);
        let store = LibraryStore::open_in_memory().unwrap();
        let dir = TempDirGuard::new("vehicoule-l8-queued-mutations");
        let mgr = Arc::new(DownloadManager::new(store.clone(), dir.path()).unwrap());
        let gw = Arc::new(OfflineTestGateway::with_music_provider(
            "org.vehicoule.ytm",
            "http://127.0.0.1:1/unused",
        ));

        // Keep one verified copy so `offline_page(false, ...)` always scans DB + disk.
        let keep_media = insert_media(
            &store,
            "m-keep-copy",
            Universe::Music,
            MediaKind::Track,
            "Keep Copy",
        );
        seed_download_file(
            &store,
            &mgr,
            "dl-keep-copy",
            &keep_media,
            "keep.audio",
            Some(&vec![0x11u8; 256]),
            DownloadStatus::Completed,
            1_000,
        );

        // Helper: block `offline_page`, queue `spawn_mutation`, verify unrelated `Cancel` and
        // `begin_commit` complete immediately while BOTH `offline_page` and the mutation remain
        // blocked on SQLite, then release and return the mutation result.
        async fn run_phase<T, F>(
            label: &str,
            store: &LibraryStore,
            mgr: &Arc<DownloadManager>,
            gw: &Arc<OfflineTestGateway>,
            timeout: Duration,
            spawn_mutation: F,
        ) -> T
        where
            T: Send + 'static,
            F: FnOnce() -> T + Send + 'static,
        {
            let resolve_media = insert_media(
                store,
                &format!("m-resolve-{label}"),
                Universe::Music,
                MediaKind::Track,
                "Resolving",
            );
            let prov_id = format!("vid-resolve-{label}");
            store
                .attach_provider_ref(&ProviderRef {
                    media_id: resolve_media.clone(),
                    plugin_id: "org.vehicoule.ytm".into(),
                    role: RefRole::Playback,
                    provider_item_id: prov_id.clone(),
                    pinned_by_user: false,
                    extra_json: None,
                    updated_at_ms: 200,
                })
                .unwrap();
            let resolve_dl_id =
                saved_track_download_id(&resolve_media, "org.vehicoule.ytm", &prov_id);

            let resolve_started = Arc::new(Notify::new());
            let resolve_release = Arc::new(Notify::new());
            *gw.resolve_mode.lock().unwrap() = ResolveMode::Block {
                started: Arc::clone(&resolve_started),
                release: Arc::clone(&resolve_release),
                then_url: None,
            };
            let resolve_started_fut = resolve_started.notified();
            tokio::pin!(resolve_started_fut);
            resolve_started_fut.as_mut().enable();

            let mgr_dl = Arc::clone(mgr);
            let gw_dl = Arc::clone(gw);
            let resolve_handle = tokio::spawn(async move {
                mgr_dl
                    .download_saved_track(resolve_media, gw_dl.as_ref())
                    .await
            });
            tokio::time::timeout(timeout, resolve_started_fut)
                .await
                .unwrap_or_else(|_| panic!("{label}: resolve task started"));

            let resolve_entry = mgr
                .offline_page(true, 0, 20, gw.as_ref())
                .unwrap()
                .into_iter()
                .find(|e| e.id == resolve_dl_id)
                .unwrap_or_else(|| panic!("{label}: active resolve entry visible"));
            assert!(resolve_entry.can_cancel);

            // Reserve a second unrelated active download to exercise `begin_commit`.
            let commit_dl_id = format!("dl-commit-{label}");
            let commit_media = MediaId(format!("m-commit-{label}"));
            let commit_exec = mgr
                .reserve_download(
                    &commit_dl_id,
                    &commit_media,
                    "org.vehicoule.ytm",
                    &format!("vid-commit-{label}"),
                    &format!("commit-{label}.audio"),
                    GrantToken::new(),
                )
                .unwrap_or_else(|e| panic!("{label}: reserve commit slot failed: {e}"));

            // Pause `offline_page(false, ...)` while holding SQLite.
            let gate = ScanGate::new();
            let gate_guard = ScanGateGuard(Arc::clone(&gate));
            let mut blocked_mgr = (**mgr).clone();
            blocked_mgr.during_offline_page_scan = Some(gate.hook(Duration::from_secs(10)));
            let gw_page = Arc::clone(gw);
            let page_handle = tokio::task::spawn_blocking(move || {
                blocked_mgr.offline_page(false, 0, 20, gw_page.as_ref())
            });
            let gate_wait = Arc::clone(&gate);
            assert!(
                tokio::task::spawn_blocking(move || gate_wait.wait_entered(timeout))
                    .await
                    .unwrap(),
                "{label}: offline_page must enter scan gate"
            );

            // Queue the mutation and wait deterministically until it holds `reservation_gate`
            // (blocked behind `offline_page`'s SQLite lock).
            let mutation_handle = tokio::task::spawn_blocking(spawn_mutation);
            tokio::time::timeout(timeout, async {
                while mgr.reservation_gate.try_lock().is_ok() {
                    tokio::task::yield_now().await;
                }
            })
            .await
            .unwrap_or_else(|_| panic!("{label}: mutation must acquire reservation_gate"));

            // Unrelated `Cancel` must succeed immediately and reach the resolving task while BOTH
            // `offline_page` and the queued mutation are still blocked on SQLite.
            let mgr_cancel = Arc::clone(mgr);
            let gw_cancel = Arc::clone(gw);
            let cancel_id = resolve_dl_id.clone();
            let cancel_ver = resolve_entry.version.clone();
            let cancel_outcome = tokio::time::timeout(
                timeout,
                tokio::task::spawn_blocking(move || {
                    mgr_cancel.manage_download(
                        &cancel_id,
                        &cancel_ver,
                        OfflineAction::Cancel,
                        gw_cancel.as_ref(),
                    )
                }),
            )
            .await
            .unwrap_or_else(|_| {
                panic!("{label}: unrelated Cancel must not block on queued mutation")
            })
            .unwrap()
            .unwrap();
            assert!(matches!(cancel_outcome, OfflineActionOutcome::Applied));

            let resolve_res = tokio::time::timeout(timeout, resolve_handle)
                .await
                .unwrap_or_else(|_| {
                    panic!(
                        "{label}: resolving task must cancel and drop guard while mutation waits"
                    )
                })
                .unwrap();
            assert!(matches!(resolve_res, Err(CoreError::DownloadCancelled)));
            assert!(!mgr.is_active(&resolve_dl_id));

            // Unrelated `begin_commit` and guard drop must also succeed immediately without waiting.
            tokio::time::timeout(
                timeout,
                tokio::task::spawn_blocking(move || {
                    commit_exec
                        .active_guard
                        .begin_commit(&commit_exec.grant)
                        .expect("unrelated begin_commit must not block on queued mutation");
                    drop(commit_exec);
                }),
            )
            .await
            .unwrap_or_else(|_| {
                panic!("{label}: unrelated begin_commit must not block on queued mutation")
            })
            .unwrap();
            assert!(!mgr.is_active(&commit_dl_id));

            // Confirm the queued mutation is STILL waiting on SQLite before releasing the page scan.
            assert!(
                mgr.reservation_gate.try_lock().is_err(),
                "{label}: queued mutation must still be waiting behind offline_page"
            );

            gate_guard.release();
            resolve_release.notify_waiters();
            tokio::time::timeout(timeout, page_handle)
                .await
                .unwrap_or_else(|_| panic!("{label}: offline_page completes after release"))
                .unwrap()
                .unwrap();
            let mutation_res = tokio::time::timeout(timeout, mutation_handle)
                .await
                .unwrap_or_else(|_| panic!("{label}: queued mutation completes after release"))
                .unwrap();
            assert!(mgr.reservation_gate.try_lock().is_ok());
            mutation_res
        }

        // Phase 1: Queued `OfflineAction::Remove`.
        let remove_media = insert_media(
            &store,
            "m-remove-target",
            Universe::Music,
            MediaKind::Track,
            "Remove Target",
        );
        let remove_path = seed_download_file(
            &store,
            &mgr,
            "dl-remove-target",
            &remove_media,
            "remove.audio",
            Some(&vec![0x22u8; 256]),
            DownloadStatus::Completed,
            2_000,
        );
        let remove_ver = mgr
            .offline_page(false, 0, 20, gw.as_ref())
            .unwrap()
            .into_iter()
            .find(|e| e.id == "dl-remove-target")
            .expect("remove target visible")
            .version;
        let mgr_rm = Arc::clone(&mgr);
        let gw_rm = Arc::clone(&gw);
        let remove_outcome = run_phase("remove", &store, &mgr, &gw, timeout, move || {
            mgr_rm.manage_download(
                "dl-remove-target",
                &remove_ver,
                OfflineAction::Remove,
                gw_rm.as_ref(),
            )
        })
        .await
        .unwrap();
        assert!(matches!(remove_outcome, OfflineActionOutcome::Applied));
        assert!(!remove_path.exists());
        assert!(mgr.active.lock().unwrap().is_empty());

        // Phase 2: Queued `OfflineAction::Retry`.
        let retry_media = insert_media(
            &store,
            "m-retry-target",
            Universe::Music,
            MediaKind::Track,
            "Retry Target",
        );
        store
            .attach_provider_ref(&ProviderRef {
                media_id: retry_media.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                role: RefRole::Playback,
                provider_item_id: "vid-retry-target".into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 300,
            })
            .unwrap();
        let retry_dl_id =
            saved_track_download_id(&retry_media, "org.vehicoule.ytm", "vid-retry-target");
        let retry_file = saved_track_file_name(&retry_dl_id);
        let (retry_final, _) = mgr.paths_for(&retry_dl_id, &retry_file);
        store
            .upsert_download(&DownloadRecord {
                id: retry_dl_id.clone(),
                media_id: retry_media.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                provider_item_id: "vid-retry-target".into(),
                source_url: "https://example.com/retry".into(),
                local_path: retry_final.to_string_lossy().to_string(),
                total_bytes: Some(256),
                downloaded_bytes: 0,
                etag: None,
                last_modified: None,
                sha256: None,
                status: DownloadStatus::Failed,
                error_code: Some("egress_error".into()),
                updated_at_ms: 3_000,
            })
            .unwrap();
        let retry_ver = mgr
            .offline_page(true, 0, 20, gw.as_ref())
            .unwrap()
            .into_iter()
            .find(|e| e.id == retry_dl_id)
            .expect("retry target visible")
            .version;
        let mgr_retry = Arc::clone(&mgr);
        let gw_retry = Arc::clone(&gw);
        let retry_id_arg = retry_dl_id.clone();
        let retry_outcome = run_phase("retry", &store, &mgr, &gw, timeout, move || {
            mgr_retry.manage_download(
                &retry_id_arg,
                &retry_ver,
                OfflineAction::Retry,
                gw_retry.as_ref(),
            )
        })
        .await
        .unwrap();
        match retry_outcome {
            OfflineActionOutcome::RetryReserved(reserved) => {
                assert!(mgr.is_active(&retry_dl_id));
                drop(reserved);
            }
            other => panic!("expected RetryReserved, got {other:?}"),
        }
        assert!(mgr.active.lock().unwrap().is_empty());

        // Phase 3: Queued `delete_media_item`.
        let delete_media = insert_media(
            &store,
            "m-delete-target",
            Universe::Music,
            MediaKind::Track,
            "Delete Target",
        );
        let delete_path = seed_download_file(
            &store,
            &mgr,
            "dl-delete-target",
            &delete_media,
            "delete.audio",
            Some(&vec![0x33u8; 256]),
            DownloadStatus::Completed,
            4_000,
        );
        let mgr_del = Arc::clone(&mgr);
        let delete_media_arg = delete_media.clone();
        let deleted = run_phase("delete", &store, &mgr, &gw, timeout, move || {
            mgr_del.delete_media_item(&delete_media_arg)
        })
        .await
        .unwrap();
        assert!(deleted);
        assert!(!delete_path.exists());
        assert!(mgr.active.lock().unwrap().is_empty());
    }
}
