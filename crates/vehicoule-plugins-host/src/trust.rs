//! Serialized, monotonic, crash-safe TUF-lite [`TrustState`] persistence shared by
//! Desktop (`desktop/`) and Mobile (`vehicoule-ffi`).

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

/// Serializes catalog trust verification and crash-safe [`TrustState`] persistence per
/// `(repository, channel)` so concurrent activations can never race or roll back revisions.
pub struct TrustStateStore {
    trust_dir: Option<PathBuf>,
    states: Mutex<HashMap<(String, String), TrustState>>,
}

impl TrustStateStore {
    /// Creates a trust store optionally backed by `trust_dir` on disk.
    pub fn new(trust_dir: Option<PathBuf>) -> Self {
        Self {
            trust_dir,
            states: Mutex::new(HashMap::new()),
        }
    }

    /// Verifies `index_bytes` against `anchor_bytes` + `keys_docs` at `now`, atomically
    /// advances and persists [`TrustState`] under a single mutex, and returns [`VerifiedIndex`].
    pub fn verify_catalog(
        &self,
        anchor_bytes: &[u8],
        keys_docs: &[&[u8]],
        index_bytes: &[u8],
        now: OffsetDateTime,
    ) -> Result<VerifiedIndex, HostError> {
        let parsed = parse_index_document(index_bytes).map_err(trust_err)?;
        let repository = parsed.signed.repository.clone();
        let channel = parsed.signed.channel.clone();
        let key = (repository.clone(), channel.clone());

        let mut states = self
            .states
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());

        let current = match states.get(&key) {
            Some(existing) => existing.clone(),
            None => load_or_init_state(
                self.trust_dir.as_deref(),
                anchor_bytes,
                &repository,
                &channel,
            )?,
        };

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

        if let Some(dir) = self.trust_dir.as_deref() {
            let path = trust_state_path(dir, &repository, &channel);
            persist_atomic(dir, &path, &next_state)?;
        }

        states.insert(key, next_state);
        Ok(verified)
    }

    /// Atomically verifies under the trust-state lock that `(repository, channel)` has not
    /// moved past `verified_revision` and still authorizes `(plugin_id, version, sha256)`,
    /// then runs `on_authorized` while holding the lock (maintaining lock order
    /// `trust.states` -> `runtime.slots`).
    pub(crate) fn run_if_still_authorized<R>(
        &self,
        check: CommitCheck<'_>,
        on_authorized: impl FnOnce() -> R,
    ) -> Result<R, HostError> {
        let states = self
            .states
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let key = (check.repository.to_string(), check.channel.to_string());
        let Some(current) = states.get(&key) else {
            return Err(HostError::Trust {
                code: vehicoule_trust::code::CORRUPT_STATE.into(),
                detail: format!(
                    "trust state missing for {}/{}",
                    check.repository, check.channel
                ),
            });
        };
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

    /// Returns the currently loaded [`TrustState`] for `(repository, channel)`, if any.
    #[cfg(test)]
    pub(crate) fn state_for(&self, repository: &str, channel: &str) -> Option<TrustState> {
        self.states
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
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

fn trust_err(err: VerifyError) -> HostError {
    HostError::Trust {
        code: err.code.to_string(),
        detail: err.detail,
    }
}

fn load_or_init_state(
    trust_dir: Option<&Path>,
    anchor_bytes: &[u8],
    repository: &str,
    channel: &str,
) -> Result<TrustState, HostError> {
    if let Some(dir) = trust_dir {
        let path = trust_state_path(dir, repository, channel);
        match std::fs::read(&path) {
            Ok(saved) => {
                if let Ok(restored) = TrustState::restore(&saved, anchor_bytes, channel) {
                    return Ok(restored);
                }
                // Per `vehicoule-trust::TrustState::restore`, `corrupt_state` resets to anchor.
            }
            Err(err) if err.kind() == ErrorKind::NotFound => {}
            Err(err) => {
                return Err(HostError::Io(format!(
                    "failed to read TrustState at {}: {err}",
                    path.display()
                )));
            }
        }
    }
    TrustState::from_anchor(anchor_bytes, channel).map_err(trust_err)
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
