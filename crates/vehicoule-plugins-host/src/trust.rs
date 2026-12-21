//! Serialized, monotonic, crash-safe TUF-lite [`TrustState`] persistence shared by
//! Desktop (`vehicoule-desktop`) and Mobile (`vehicoule-ffi`).

use std::collections::HashMap;
use std::io::{ErrorKind, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use time::OffsetDateTime;
use uuid::Uuid;
use vehicoule_trust::{
    InstallStatus, PluginEntry, TrustState, VerifiedIndex, VerifyError, parse_index_document,
    sha256_hex, verify_catalog,
};

use crate::HostError;

pub(crate) struct CommitCheck<'a> {
    pub repository: &'a str,
    pub channel: &'a str,
    pub verified_revision: u64,
    pub entry: &'a PluginEntry,
}

#[derive(Default)]
struct TrustStoreInner {
    states: HashMap<(String, String), TrustState>,
    anchors: HashMap<(String, String), Vec<u8>>,
}

/// Serializes catalog trust verification and crash-safe [`TrustState`] persistence per
/// `(repository, channel)` so concurrent activations (in-process or across processes sharing
/// `trust_dir`) can never race or roll back revisions.
pub struct TrustStateStore {
    trust_dir: Option<PathBuf>,
    inner: Mutex<TrustStoreInner>,
}

impl TrustStateStore {
    /// Creates a trust store optionally backed by `trust_dir` on disk.
    pub fn new(trust_dir: Option<PathBuf>) -> Self {
        Self {
            trust_dir,
            inner: Mutex::new(TrustStoreInner::default()),
        }
    }

    /// Verifies `index_bytes` against `anchor_bytes` + `keys_docs` at `now`, atomically
    /// advances and persists [`TrustState`] under a single mutex (and cross-process file lock
    /// when backed by `trust_dir`), and returns [`VerifiedIndex`].
    pub fn verify_catalog(
        &self,
        anchor_bytes: &[u8],
        keys_docs: &[&[u8]],
        index_bytes: &[u8],
        now: OffsetDateTime,
    ) -> Result<VerifiedIndex, HostError> {
        self.verify_catalog_with_hook(anchor_bytes, keys_docs, index_bytes, now, |_, _, _| {})
    }

    /// Verifies `index_bytes`, persists monotonic [`TrustState`] under both the in-process mutex
    /// and cross-process file lock, and runs `on_verified` while still holding the lock (maintaining
    /// strict lock order `trust.inner` -> `runtime.slots`).
    ///
    /// `on_verified` may be called twice if another host advanced disk state prior to verifying
    /// `index_bytes` — first with the synced disk state, then with the newly verified state.
    pub(crate) fn verify_catalog_with_hook(
        &self,
        anchor_bytes: &[u8],
        keys_docs: &[&[u8]],
        index_bytes: &[u8],
        now: OffsetDateTime,
        mut on_verified: impl FnMut(&str, &str, &TrustState),
    ) -> Result<VerifiedIndex, HostError> {
        let parsed = parse_index_document(index_bytes).map_err(trust_err)?;
        let repository = parsed.signed.repository.clone();
        let channel = parsed.signed.channel.clone();
        let key = (repository.clone(), channel.clone());

        let mut inner = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());

        let state_path = self
            .trust_dir
            .as_deref()
            .map(|dir| trust_state_path(dir, &repository, &channel));
        let _file_lock = match (self.trust_dir.as_deref(), state_path.as_deref()) {
            (Some(dir), Some(path)) => Some(acquire_trust_file_lock(dir, path)?),
            _ => None,
        };

        let prev_mem = inner.states.get(&key).cloned();
        let on_disk = match state_path.as_deref() {
            Some(path) => load_saved_state(path, anchor_bytes, &channel)?,
            None => SavedTrustState::Missing,
        };
        let (current, disk_advanced) = match (prev_mem, on_disk) {
            (Some(mem), SavedTrustState::Restored(disk)) => {
                let disk = *disk;
                let advanced = is_newer_trust_state(&disk, &mem);
                (newest_trust_state(mem, disk), advanced)
            }
            (Some(mem), SavedTrustState::Missing | SavedTrustState::Corrupt) => (mem, false),
            (None, SavedTrustState::Restored(disk)) => (*disk, true),
            (None, SavedTrustState::Missing | SavedTrustState::Corrupt) => (
                TrustState::from_anchor(anchor_bytes, &channel).map_err(trust_err)?,
                false,
            ),
        };
        // If another host advanced disk state, sync memory and enforce revocations even if
        // `index_bytes` below fails as a stale rollback.
        if disk_advanced {
            on_verified(&repository, &channel, &current);
            inner.anchors.insert(key.clone(), anchor_bytes.to_vec());
            inner.states.insert(key.clone(), current.clone());
        }

        let (next_state, verified) =
            verify_catalog(&current, keys_docs, index_bytes, now).map_err(trust_err)?;

        // Explicit monotonic revision guard in addition to `vehicoule-trust` checks.
        if next_state.root.version < current.root.version
            || next_state.index_revision < current.index_revision
        {
            return Err(HostError::Trust {
                code: vehicoule_trust::code::ROLLBACK.into(),
                detail: format!(
                    "non-monotonic trust transition (root v{} -> v{}, index rev {} -> {})",
                    current.root.version,
                    next_state.root.version,
                    current.index_revision,
                    next_state.index_revision,
                ),
            });
        }

        if let (Some(dir), Some(path)) = (self.trust_dir.as_deref(), state_path.as_deref()) {
            persist_atomic(dir, path, &next_state)?;
        }

        on_verified(&repository, &channel, &next_state);
        inner.anchors.insert(key.clone(), anchor_bytes.to_vec());
        inner.states.insert(key, next_state);
        Ok(verified)
    }

    /// Atomically verifies under the trust-state lock (and cross-process file lock when persisted)
    /// that `(repository, channel)` has not moved past `verified_revision` and still authorizes
    /// `(plugin_id, version, sha256)`, then runs `on_authorized` while holding the lock
    /// (maintaining lock order `trust.inner` -> `runtime.slots`).
    ///
    /// If another host advanced disk state, `on_disk_advanced` runs under the lock first so
    /// newly revoked or delisted slots are evicted immediately even if authorization fails.
    pub(crate) fn run_if_still_authorized<R>(
        &self,
        check: CommitCheck<'_>,
        on_disk_advanced: impl FnOnce(&str, &str, &TrustState),
        on_authorized: impl FnOnce() -> R,
    ) -> Result<R, HostError> {
        let mut inner = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let key = (check.repository.to_string(), check.channel.to_string());
        let state_path = self
            .trust_dir
            .as_deref()
            .map(|dir| trust_state_path(dir, check.repository, check.channel));
        let _file_lock = match (self.trust_dir.as_deref(), state_path.as_deref()) {
            (Some(dir), Some(path)) => Some(acquire_trust_file_lock(dir, path)?),
            _ => None,
        };

        let on_disk = match (state_path.as_deref(), inner.anchors.get(&key)) {
            (Some(path), Some(anchor)) => load_saved_state(path, anchor, check.channel)?,
            _ => SavedTrustState::Missing,
        };
        let (current, disk_advanced) = match (inner.states.get(&key).cloned(), on_disk) {
            (Some(mem), SavedTrustState::Restored(disk)) => {
                let disk = *disk;
                let advanced = is_newer_trust_state(&disk, &mem);
                (Some(newest_trust_state(mem, disk)), advanced)
            }
            (Some(mem), SavedTrustState::Missing) => (Some(mem), false),
            (None, SavedTrustState::Restored(disk)) => (Some(*disk), true),
            (_, SavedTrustState::Corrupt) | (None, SavedTrustState::Missing) => (None, false),
        };
        let Some(current) = current else {
            return Err(HostError::Trust {
                code: vehicoule_trust::code::CORRUPT_STATE.into(),
                detail: format!(
                    "trust state missing for {}/{}",
                    check.repository, check.channel
                ),
            });
        };
        if disk_advanced {
            on_disk_advanced(check.repository, check.channel, &current);
            inner.states.insert(key, current.clone());
        }
        if check.verified_revision < current.index_revision {
            return Err(HostError::Trust {
                code: vehicoule_trust::code::ROLLBACK.into(),
                detail: format!(
                    "stale plugin activation from index rev {} superseded by rev {}",
                    check.verified_revision, current.index_revision
                ),
            });
        }
        match current.install_status(&check.entry.id, &check.entry.version, &check.entry.sha256) {
            InstallStatus::Allowed => Ok(on_authorized()),
            InstallStatus::Revoked { reason } => Err(HostError::BadSignature(format!(
                "{}@{} revoked: {reason}",
                check.entry.id, check.entry.version
            ))),
            InstallStatus::NotListed => Err(HostError::BadSignature(format!(
                "{}@{} no longer authorized by current index",
                check.entry.id, check.entry.version
            ))),
        }
    }

    /// Loads and caches the latest persisted [`TrustState`] for `(repository, channel)` under
    /// the in-process mutex and cross-process file lock without performing any network access.
    pub(crate) fn load_current_state(
        &self,
        anchor_bytes: &[u8],
        repository: &str,
        channel: &str,
    ) -> Result<Option<TrustState>, HostError> {
        self.with_latest_state(
            anchor_bytes,
            repository,
            channel,
            |_, _, _| {},
            |state| state.cloned(),
        )
    }

    /// Loads the latest persisted [`TrustState`] for `(repository, channel)` and runs `f` while
    /// holding both the in-process trust mutex and cross-process file lock (maintaining strict
    /// lock order `trust.inner` -> `runtime.slots`).
    ///
    /// When persistent storage (`trust_dir`) is configured and the on-disk trust file is missing
    /// or corrupt (and no in-memory state exists), this falls back to [`TrustState::from_anchor`]
    /// so offline reactivation fails closed rather than silently bypassing prior revocations.
    pub(crate) fn with_latest_state<R>(
        &self,
        anchor_bytes: &[u8],
        repository: &str,
        channel: &str,
        on_disk_advanced: impl FnOnce(&str, &str, &TrustState),
        f: impl FnOnce(Option<&TrustState>) -> R,
    ) -> Result<R, HostError> {
        let mut inner = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let key = (repository.to_string(), channel.to_string());
        let state_path = self
            .trust_dir
            .as_deref()
            .map(|dir| trust_state_path(dir, repository, channel));
        let _file_lock = match (self.trust_dir.as_deref(), state_path.as_deref()) {
            (Some(dir), Some(path)) => Some(acquire_trust_file_lock(dir, path)?),
            _ => None,
        };
        let prev_mem = inner.states.get(&key).cloned();
        let on_disk = match state_path.as_deref() {
            Some(path) => load_saved_state(path, anchor_bytes, channel)?,
            None => SavedTrustState::Missing,
        };
        let (resolved, disk_advanced, cache_resolved) = match (prev_mem, on_disk) {
            (Some(mem), SavedTrustState::Restored(disk)) => {
                let disk = *disk;
                let advanced = is_newer_trust_state(&disk, &mem);
                (Some(newest_trust_state(mem, disk)), advanced, true)
            }
            (Some(mem), SavedTrustState::Missing) => (Some(mem), false, true),
            (None, SavedTrustState::Restored(disk)) => (Some(*disk), true, true),
            // Per `vehicoule-trust::TrustState::restore`, corrupt state resets to anchor
            // (fail-closed for offline reactivation since `authorized` is empty).
            (_, SavedTrustState::Corrupt) => {
                let reset = TrustState::from_anchor(anchor_bytes, channel).map_err(trust_err)?;
                (Some(reset), false, false)
            }
            // Persistent trust store configured, yet no saved trust state exists on disk or in
            // memory: return an anchor-only state so offline reactivation fails closed.
            (None, SavedTrustState::Missing) if self.trust_dir.is_some() => {
                let reset = TrustState::from_anchor(anchor_bytes, channel).map_err(trust_err)?;
                (Some(reset), false, false)
            }
            (None, SavedTrustState::Missing) => (None, false, false),
        };
        if cache_resolved && let Some(state) = &resolved {
            if disk_advanced {
                on_disk_advanced(repository, channel, state);
            }
            inner.anchors.insert(key.clone(), anchor_bytes.to_vec());
            inner.states.insert(key, state.clone());
        }
        Ok(f(resolved.as_ref()))
    }

    /// Returns the currently loaded [`TrustState`] for `(repository, channel)`, if any.
    #[cfg(test)]
    pub(crate) fn state_for(&self, repository: &str, channel: &str) -> Option<TrustState> {
        self.inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .states
            .get(&(repository.to_string(), channel.to_string()))
            .cloned()
    }

    /// Returns the disk path used for `(repository, channel)` when persistence is enabled.
    #[cfg(test)]
    pub(crate) fn state_path(&self, repository: &str, channel: &str) -> Option<PathBuf> {
        self.trust_dir
            .as_deref()
            .map(|dir| trust_state_path(dir, repository, channel))
    }
}

enum SavedTrustState {
    Restored(Box<TrustState>),
    Missing,
    Corrupt,
}

fn trust_err(err: VerifyError) -> HostError {
    HostError::Trust {
        code: err.code.to_string(),
        detail: err.detail,
    }
}

fn is_newer_trust_state(candidate: &TrustState, baseline: &TrustState) -> bool {
    (
        candidate.root.version,
        candidate.index_revision,
        candidate.clock_floor.as_deref(),
    ) > (
        baseline.root.version,
        baseline.index_revision,
        baseline.clock_floor.as_deref(),
    )
}

fn newest_trust_state(a: TrustState, b: TrustState) -> TrustState {
    if is_newer_trust_state(&b, &a) { b } else { a }
}

fn acquire_trust_file_lock(dir: &Path, state_path: &Path) -> Result<std::fs::File, HostError> {
    std::fs::create_dir_all(dir)
        .map_err(|e| HostError::Io(format!("failed to create trust dir: {e}")))?;
    let lock_path = PathBuf::from(format!("{}.lock", state_path.display()));
    let file = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(&lock_path)
        .map_err(|e| HostError::Io(format!("failed to open trust lock file: {e}")))?;
    file.lock()
        .map_err(|e| HostError::Io(format!("failed to lock trust state file: {e}")))?;
    Ok(file)
}

fn load_saved_state(
    path: &Path,
    anchor_bytes: &[u8],
    channel: &str,
) -> Result<SavedTrustState, HostError> {
    match std::fs::read(path) {
        Ok(saved) => match TrustState::restore(&saved, anchor_bytes, channel) {
            Ok(restored) => Ok(SavedTrustState::Restored(Box::new(restored))),
            Err(_) => Ok(SavedTrustState::Corrupt),
        },
        Err(err) if err.kind() == ErrorKind::NotFound => Ok(SavedTrustState::Missing),
        Err(err) => Err(HostError::Io(format!(
            "failed to read TrustState at {}: {err}",
            path.display()
        ))),
    }
}

fn persist_atomic(dir: &Path, path: &Path, state: &TrustState) -> Result<(), HostError> {
    std::fs::create_dir_all(dir)
        .map_err(|e| HostError::Io(format!("failed to create trust dir: {e}")))?;

    let file_name = path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("state.trust.json");
    let tmp = dir.join(format!("{file_name}.{}.tmp", Uuid::new_v4()));
    let payload = serde_json::to_vec_pretty(state)
        .map_err(|e| HostError::Io(format!("failed to serialize TrustState: {e}")))?;

    let write_res = (|| -> std::io::Result<()> {
        let mut f = std::fs::File::create(&tmp)?;
        f.write_all(&payload)?;
        f.sync_all()?;
        Ok(())
    })();
    if let Err(e) = write_res {
        let _ = std::fs::remove_file(&tmp);
        return Err(HostError::Io(format!(
            "failed to write TrustState tmp: {e}"
        )));
    }

    if let Err(e) = std::fs::rename(&tmp, path) {
        let _ = std::fs::remove_file(&tmp);
        return Err(HostError::Io(format!("failed to commit TrustState: {e}")));
    }

    #[cfg(unix)]
    if let Ok(dir_handle) = std::fs::File::open(dir) {
        let _ = dir_handle.sync_all();
    }

    Ok(())
}

fn sanitize_ident(raw: &str) -> String {
    raw.chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '-' | '_') {
                c
            } else {
                '_'
            }
        })
        .collect()
}

pub(crate) fn trust_state_path(dir: &Path, repository: &str, channel: &str) -> PathBuf {
    let digest = sha256_hex(format!("{repository}\0{channel}").as_bytes());
    let key_hash = &digest[..16];
    let safe_repo = sanitize_ident(repository);
    let safe_channel = sanitize_ident(channel);
    dir.join(format!("{safe_repo}@{safe_channel}_{key_hash}.trust.json"))
}
