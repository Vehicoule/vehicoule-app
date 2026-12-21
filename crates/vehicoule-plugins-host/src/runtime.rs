//! Plugin slot management, contract version negotiation, manifest bootstrap verification,
//! and revocable per-activation grants (`docs/PLAN.md` §4, `CONTRACT.md` §1–§2).

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use serde::Serialize;
use serde::de::DeserializeOwned;
use serde_json::Value;
use time::OffsetDateTime;
use vehicoule_contract::{
    CONTRACT_MINOR, ContractError, ErrorCode, InvokeResponse, Manifest, PluginFailureSubcode,
};
use vehicoule_egress::{CallCancel, EgressClient, GrantToken, HostAllowlist};
use vehicoule_trust::{
    InstallStatus, PluginEntry, TrustState, VerifiedIndex, parse_index_document, parse_timestamp,
    verify_catalog,
};
use wasmi::{Engine, Module};

use crate::HostError;
use crate::kernel::{DenyAllTransport, EgressTransport, HttpTransport, PluginInstance, new_engine};
use crate::preflight::{Limits, preflight};
use crate::trust::{CommitCheck, TrustStateStore};

const DEFAULT_CALL_TIMEOUT: Duration = Duration::from_secs(15);
const MAX_CONCURRENT_INSTANCES: usize = 4;
const MAX_POOLED_INSTANCES: usize = 2;
const POOL_WAIT_POLL: Duration = Duration::from_millis(25);

struct InstancePoolState {
    idle: Vec<PluginInstance>,
    in_use: usize,
    retired: bool,
}

struct InstancePool {
    state: Mutex<InstancePoolState>,
    available: Condvar,
}

impl InstancePool {
    fn with_warm(instance: PluginInstance) -> Self {
        Self {
            state: Mutex::new(InstancePoolState {
                idle: vec![instance],
                in_use: 0,
                retired: false,
            }),
            available: Condvar::new(),
        }
    }

    fn retire(&self) {
        let drained = {
            let mut st = self
                .state
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            st.retired = true;
            let drained = std::mem::take(&mut st.idle);
            self.available.notify_all();
            drained
        };
        drop(drained);
    }

    fn acquire(
        &self,
        grant: &GrantToken,
        cancel: Option<&CallCancel>,
        deadline: Instant,
    ) -> Result<(CheckedOutPermit<'_>, Option<PluginInstance>), HostError> {
        let mut st = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        loop {
            if st.retired || grant.is_revoked() {
                return Err(HostError::Revoked);
            }
            if cancel.is_some_and(CallCancel::is_cancelled) {
                return Err(HostError::Cancelled);
            }
            if st.in_use < MAX_CONCURRENT_INSTANCES {
                st.in_use += 1;
                let pooled = st.idle.pop();
                return Ok((
                    CheckedOutPermit {
                        pool: self,
                        released: false,
                    },
                    pooled,
                ));
            }
            let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
                return Err(HostError::Timeout);
            };
            let wait = remaining.min(POOL_WAIT_POLL);
            let (guard, _) = self
                .available
                .wait_timeout(st, wait)
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            st = guard;
        }
    }
}

struct CheckedOutPermit<'a> {
    pool: &'a InstancePool,
    released: bool,
}

impl CheckedOutPermit<'_> {
    fn release(mut self, warm_instance: Option<PluginInstance>) {
        self.released = true;
        let mut discarded = None;
        {
            let mut st = self
                .pool
                .state
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            st.in_use = st.in_use.saturating_sub(1);
            if let Some(instance) = warm_instance {
                if !st.retired && st.idle.len() < MAX_POOLED_INSTANCES {
                    st.idle.push(instance);
                } else {
                    discarded = Some(instance);
                }
            }
            self.pool.available.notify_one();
        }
        drop(discarded);
    }
}

impl Drop for CheckedOutPermit<'_> {
    fn drop(&mut self) {
        if !self.released {
            let mut st = self
                .pool
                .state
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            st.in_use = st.in_use.saturating_sub(1);
            self.pool.available.notify_one();
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct WireInvokeRequest<'a, P: Serialize> {
    contract_version: &'a str,
    method: &'a str,
    params: &'a P,
}

/// Active verified plugin slot. Shares ONE `EgressClient` across foreground & background lanes
/// while isolating per-call cancellation from slot-level grant revocation (`PLAN.md` §4).
///
/// Maintains a bounded warm pool of [`PluginInstance`]s and releases the pool mutex BEFORE
/// executing Wasm/HTTP so a slow background call never head-of-line blocks interactive calls.
struct PluginSlot {
    repository: String,
    channel: String,
    entry: PluginEntry,
    negotiated_contract: String,
    module: Module,
    egress: EgressClient,
    grant: GrantToken,
    pool: InstancePool,
    limits: Limits,
}

impl PluginSlot {
    fn retire(&self) {
        self.grant.retire();
        self.pool.retire();
    }
}

/// Result of verifying a signed catalog and immediately enforcing any revocations or delistings
/// against currently active plugin slots.
pub struct CatalogVerification {
    pub index: VerifiedIndex,
    /// Plugin IDs whose live slots were evicted and grants retired during verification.
    pub evicted_plugins: Vec<String>,
}

/// Verified, preflighted, and manifest-bootstrapped plugin ready to be committed atomically
/// into [`PluginRuntime`] via [`PluginRuntime::commit_prepared_plugin`].
pub struct PreparedPlugin {
    repository: String,
    channel: String,
    index_revision: u64,
    manifest: Manifest,
    slot: Arc<PluginSlot>,
}

impl PreparedPlugin {
    /// Returns the verified plugin identifier.
    pub fn plugin_id(&self) -> &str {
        &self.manifest.id
    }

    pub fn repository(&self) -> &str {
        &self.repository
    }

    pub fn channel(&self) -> &str {
        &self.channel
    }

    pub fn index_revision(&self) -> u64 {
        self.index_revision
    }

    pub fn entry(&self) -> &PluginEntry {
        &self.slot.entry
    }
}

/// Result of checking a persisted plugin version against the latest monotonic [`TrustState`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PersistedTrustStatus {
    Allowed,
    UpdateAvailable {
        available_version: String,
        available_sha256: String,
        index_revision: u64,
    },
    Evicted {
        reason: String,
    },
}

/// Outcome of offline startup reactivation for a persisted plugin (`docs/PLAN.md` §4.1).
#[derive(Debug, Clone)]
pub enum ReactivationOutcome {
    Active {
        manifest: Manifest,
    },
    ActiveWithUpdate {
        manifest: Manifest,
        available_version: String,
        available_sha256: String,
        index_revision: u64,
    },
    Evicted {
        reason: String,
    },
}

/// Manages activated Wasm plugins in-process on `wasmi 2.0.4` and serialized catalog trust state.
pub struct PluginRuntime {
    engine: Engine,
    limits: Limits,
    trust: TrustStateStore,
    slots: Mutex<BTreeMap<String, Arc<PluginSlot>>>,
}

impl PluginRuntime {
    /// Creates a runtime with an ephemeral in-memory [`TrustStateStore`].
    pub fn new(limits: Limits) -> Self {
        Self::with_trust_dir(limits, None)
    }

    /// Creates a runtime whose [`TrustStateStore`] persists crash-safely into `trust_dir`
    /// when `Some(...)`, or stays in memory when `None`.
    pub fn with_trust_dir(limits: Limits, trust_dir: Option<PathBuf>) -> Self {
        Self {
            engine: new_engine(),
            limits,
            trust: TrustStateStore::new(trust_dir),
            slots: Mutex::new(BTreeMap::new()),
        }
    }

    /// Returns the runtime's serialized [`TrustStateStore`].
    #[cfg(test)]
    pub(crate) fn trust_store(&self) -> &TrustStateStore {
        &self.trust
    }

    /// Verifies a signed catalog via `vehicoule-trust`, atomically advances/persists
    /// [`TrustStateStore`] under a mutex, and immediately deactivates (and retires grants for)
    /// any currently active plugin from the same `(repository, channel)` that was revoked,
    /// delisted, or hash-invalidated.
    pub fn verify_catalog(
        &self,
        anchor_bytes: &[u8],
        keys_docs: &[&[u8]],
        index_bytes: &[u8],
        now: OffsetDateTime,
    ) -> Result<CatalogVerification, HostError> {
        let mut evicted_plugins = Vec::new();
        let index = self.verify_catalog_collecting(
            anchor_bytes,
            keys_docs,
            index_bytes,
            now,
            &mut evicted_plugins,
        )?;
        Ok(CatalogVerification {
            index,
            evicted_plugins,
        })
    }

    /// Like [`Self::verify_catalog`], but appends all evicted plugin IDs into `evicted_out`
    /// (including evictions triggered when syncing newer cross-host disk state, even if the
    /// incoming catalog subsequently fails as a rollback).
    pub fn verify_catalog_collecting(
        &self,
        anchor_bytes: &[u8],
        keys_docs: &[&[u8]],
        index_bytes: &[u8],
        now: OffsetDateTime,
        evicted_out: &mut Vec<String>,
    ) -> Result<VerifiedIndex, HostError> {
        self.trust.verify_catalog_with_hook(
            anchor_bytes,
            keys_docs,
            index_bytes,
            now,
            |repository, channel, next_state| {
                evicted_out.extend(self.evict_unauthorized_slots(repository, channel, next_state));
            },
        )
    }

    /// Runs digest/preflight checks, parses Wasm, and bootstraps `manifest` for `plugin_id`
    /// from an already-verified [`VerifiedIndex`] without yet replacing any live plugin slot.
    /// Call [`Self::commit_prepared_plugin`] to install.
    pub fn prepare_from_verified(
        &self,
        verified: &VerifiedIndex,
        plugin_id: &str,
        wasm_bytes: &[u8],
    ) -> Result<PreparedPlugin, HostError> {
        let (manifest, slot) = self.build_verified_slot(verified, plugin_id, wasm_bytes)?;
        let payload = verified.payload();
        Ok(PreparedPlugin {
            repository: payload.repository.clone(),
            channel: payload.channel.clone(),
            index_revision: payload.revision,
            manifest,
            slot,
        })
    }

    fn evict_unauthorized_slots(
        &self,
        repository: &str,
        channel: &str,
        state: &TrustState,
    ) -> Vec<String> {
        let mut slots = self
            .slots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let to_evict: Vec<String> = slots
            .iter()
            .filter(|(_, slot)| {
                slot.repository == repository
                    && slot.channel == channel
                    && slot_must_be_evicted(state, &slot.entry)
            })
            .map(|(id, _)| id.clone())
            .collect();
        for id in &to_evict {
            if let Some(slot) = slots.remove(id) {
                slot.retire();
            }
        }
        to_evict
    }

    /// Commits a [`PreparedPlugin`] into the live slot table iff the channel's monotonic
    /// [`TrustStateStore`] has not superseded its catalog revision or revoked the plugin.
    pub fn commit_prepared_plugin(&self, prepared: PreparedPlugin) -> Result<Manifest, HostError> {
        let mut _evicted = Vec::new();
        self.commit_prepared_plugin_collecting(prepared, &mut _evicted)
    }

    /// Like [`Self::commit_prepared_plugin`], also appending any plugin IDs evicted if a newer
    /// cross-host disk trust state was synced before checking authorization.
    pub fn commit_prepared_plugin_collecting(
        &self,
        prepared: PreparedPlugin,
        evicted_out: &mut Vec<String>,
    ) -> Result<Manifest, HostError> {
        let PreparedPlugin {
            repository,
            channel,
            index_revision,
            manifest,
            slot,
        } = prepared;
        let slot_to_install = Arc::clone(&slot);
        self.trust.run_if_still_authorized(
            CommitCheck {
                repository: &repository,
                channel: &channel,
                verified_revision: index_revision,
                entry: &slot.entry,
            },
            |repo, chan, synced_state| {
                evicted_out.extend(self.evict_unauthorized_slots(repo, chan, synced_state));
            },
            move || {
                let mut slots = self
                    .slots
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                if let Some(prev) = slots.insert(slot_to_install.entry.id.clone(), slot_to_install)
                {
                    prev.retire();
                }
            },
        )?;
        Ok(manifest)
    }

    /// Atomically verifies the signed catalog (advancing/persisting monotonic `TrustState` and
    /// evicting any revoked/delisted active slots) and activates `plugin_id` from the verified
    /// index, refusing stale slot overwrites. Callers with downstream caches/streams should use
    /// [`Self::verify_catalog`] + [`Self::prepare_from_verified`] + [`Self::commit_prepared_plugin`]
    /// to invalidate evicted plugins' downstream state as well.
    pub fn verify_and_activate(
        &self,
        anchor_bytes: &[u8],
        keys_docs: &[&[u8]],
        index_bytes: &[u8],
        now: OffsetDateTime,
        plugin_id: &str,
        wasm_bytes: &[u8],
    ) -> Result<Manifest, HostError> {
        let verified = self.verify_catalog(anchor_bytes, keys_docs, index_bytes, now)?;
        let prepared = self.prepare_from_verified(&verified.index, plugin_id, wasm_bytes)?;
        self.commit_prepared_plugin(prepared)
    }

    /// Activates a plugin strictly from a cryptographically verified [`VerifiedIndex`]:
    /// verifies revocation, size, and SHA-256 via `vehicoule-trust`, runs Wasm preflight,
    /// parses the module, and bootstraps `manifest` with **network strictly denied**.
    pub fn activate(
        &self,
        index: &VerifiedIndex,
        plugin_id: &str,
        wasm_bytes: &[u8],
    ) -> Result<Manifest, HostError> {
        let (manifest, slot) = self.build_verified_slot(index, plugin_id, wasm_bytes)?;
        let mut slots = self
            .slots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(prev) = slots.insert(slot.entry.id.clone(), slot) {
            prev.retire();
        }
        Ok(manifest)
    }

    /// Checks whether a persisted `(plugin_id, version, sha256)` from `(repository, channel)`
    /// is still authorized by the latest persisted monotonic [`TrustState`] without network access.
    pub fn check_persisted_trust_status(
        &self,
        anchor_bytes: &[u8],
        repository: &str,
        channel: &str,
        plugin_id: &str,
        version: &str,
        sha256: &str,
    ) -> Result<PersistedTrustStatus, HostError> {
        let Some(latest) = self
            .trust
            .load_current_state(anchor_bytes, repository, channel)?
        else {
            return Ok(PersistedTrustStatus::Allowed);
        };
        Ok(persisted_trust_status(&latest, plugin_id, version, sha256))
    }

    /// Cryptographically reactivates a persisted plugin completely offline (`docs/PLAN.md` §4.1):
    ///
    /// 1. Re-verifies the persisted `signed_keys_bytes` + `signed_index_bytes` against
    ///    `anchor_bytes` at the index's `generated_at` timestamp (full Ed25519 root → keys → index
    ///    chain without failing offline freshness or mutating monotonic `TrustState`).
    /// 2. Verifies `wasm_bytes` SHA-256 + size, runs strict Wasm preflight, parses the module,
    ///    and bootstraps `manifest` with network strictly denied.
    /// 3. Under the serialized `TrustStateStore` lock (strict lock order `trust.inner` →
    ///    `runtime.slots`), checks the latest persisted monotonic `TrustState` for revocations,
    ///    delistings, or newer authorized versions before inserting the live slot.
    #[allow(clippy::too_many_arguments)]
    pub fn reactivate_persisted(
        &self,
        anchor_bytes: &[u8],
        signed_keys_docs: &[&[u8]],
        signed_index_bytes: &[u8],
        plugin_id: &str,
        expected_version: &str,
        expected_sha256: &str,
        wasm_bytes: &[u8],
        evicted_out: &mut Vec<String>,
    ) -> Result<ReactivationOutcome, HostError> {
        let parsed = parse_index_document(signed_index_bytes).map_err(|e| HostError::Trust {
            code: e.code.to_string(),
            detail: e.detail,
        })?;
        let repository = parsed.signed.repository.clone();
        let channel = parsed.signed.channel.clone();
        let verified_at =
            parse_timestamp(&parsed.signed.generated_at).map_err(|e| HostError::Trust {
                code: e.code.to_string(),
                detail: e.detail,
            })?;

        let ephemeral_state =
            TrustState::from_anchor(anchor_bytes, &channel).map_err(|e| HostError::Trust {
                code: e.code.to_string(),
                detail: e.detail,
            })?;
        let (_ephemeral_next, verified) = verify_catalog(
            &ephemeral_state,
            signed_keys_docs,
            signed_index_bytes,
            verified_at,
        )
        .map_err(|e| HostError::Trust {
            code: e.code.to_string(),
            detail: e.detail,
        })?;

        let matched_entry = verified
            .payload()
            .plugins
            .iter()
            .find(|p| p.id == plugin_id)
            .ok_or_else(|| {
                HostError::BadSignature(format!(
                    "persisted signed index does not contain plugin {plugin_id}"
                ))
            })?;
        if matched_entry.version != expected_version || matched_entry.sha256 != expected_sha256 {
            return Err(HostError::BadSignature(format!(
                "persisted metadata mismatch for {plugin_id}: expected {expected_version}@{expected_sha256}, index has {}@{}",
                matched_entry.version, matched_entry.sha256
            )));
        }

        let (manifest, slot) = self.build_verified_slot(&verified, plugin_id, wasm_bytes)?;
        let slot_entry = slot.entry.clone();

        self.trust.with_latest_state(
            anchor_bytes,
            &repository,
            &channel,
            |repo, chan, synced_state| {
                evicted_out.extend(self.evict_unauthorized_slots(repo, chan, synced_state));
            },
            move |latest_state| {
                let status = latest_state
                    .map(|state| {
                        persisted_trust_status(
                            state,
                            &slot_entry.id,
                            &slot_entry.version,
                            &slot_entry.sha256,
                        )
                    })
                    .unwrap_or(PersistedTrustStatus::Allowed);

                match status {
                    PersistedTrustStatus::Evicted { reason } => {
                        slot.retire();
                        ReactivationOutcome::Evicted { reason }
                    }
                    PersistedTrustStatus::Allowed => {
                        let mut slots = self
                            .slots
                            .lock()
                            .unwrap_or_else(|poisoned| poisoned.into_inner());
                        if let Some(prev) = slots.insert(slot.entry.id.clone(), slot) {
                            prev.retire();
                        }
                        ReactivationOutcome::Active { manifest }
                    }
                    PersistedTrustStatus::UpdateAvailable {
                        available_version,
                        available_sha256,
                        index_revision,
                    } => {
                        let mut slots = self
                            .slots
                            .lock()
                            .unwrap_or_else(|poisoned| poisoned.into_inner());
                        if let Some(prev) = slots.insert(slot.entry.id.clone(), slot) {
                            prev.retire();
                        }
                        ReactivationOutcome::ActiveWithUpdate {
                            manifest,
                            available_version,
                            available_sha256,
                            index_revision,
                        }
                    }
                }
            },
        )
    }

    /// Returns whether `plugin_id` currently has an active live slot.
    pub fn is_active(&self, plugin_id: &str) -> bool {
        self.slots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .contains_key(plugin_id)
    }

    fn build_verified_slot(
        &self,
        index: &VerifiedIndex,
        plugin_id: &str,
        wasm_bytes: &[u8],
    ) -> Result<(Manifest, Arc<PluginSlot>), HostError> {
        // 1. Cryptographic revocation, size, and SHA-256 verification via vehicoule-trust.
        let entry = index
            .verify_artifact(plugin_id, wasm_bytes)
            .map_err(|e| HostError::BadSignature(e.to_string()))?
            .clone();

        // 2. Contract version negotiation: "1.<min(host_minor, plugin_minor)>" (`CONTRACT.md` §1).
        let plugin_minor = parse_contract_minor(&entry.contract_version)?;
        #[allow(clippy::unnecessary_min_or_max)]
        let negotiated_contract = format!("1.{}", CONTRACT_MINOR.min(plugin_minor));

        // 3. Strict Wasm preflight before wasmi parses the module.
        preflight(wasm_bytes, &entry.required_host_imports, &self.limits)?;

        // 4. Parse module and build per-plugin allowlisted EgressClient.
        let module = Module::new(&self.engine, wasm_bytes)
            .map_err(|e| HostError::Preflight(format!("wasmi module parse failed: {e}")))?;
        let allowlist = HostAllowlist::parse(&entry.allowlist)
            .map_err(|e| HostError::PolicyDenied(e.to_string()))?;
        let egress = EgressClient::new(allowlist).map_err(HostError::from_egress)?;

        // 5. Bootstrap `manifest` with network strictly denied (`CONTRACT.md` §2–§3).
        let mut instance = PluginInstance::instantiate(&self.engine, &module, self.limits)?;
        let manifest: Manifest = invoke_typed_on_instance(
            &mut instance,
            &negotiated_contract,
            "manifest",
            &serde_json::json!({}),
            Duration::from_secs(5),
            Arc::new(DenyAllTransport),
        )?;
        verify_manifest_matches_entry(&manifest, &entry)?;

        let payload = index.payload();
        let slot = Arc::new(PluginSlot {
            repository: payload.repository.clone(),
            channel: payload.channel.clone(),
            entry,
            negotiated_contract,
            module,
            egress,
            grant: GrantToken::new(),
            pool: InstancePool::with_warm(instance),
            limits: self.limits,
        });
        Ok((manifest, slot))
    }

    /// Retires and removes a plugin slot, immediately cancelling all in-flight HTTP calls & streams.
    pub fn deactivate(&self, plugin_id: &str) {
        if let Some(slot) = self
            .slots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(plugin_id)
        {
            slot.retire();
        }
    }

    /// Returns the plugin's active revocable `GrantToken` (for binding playback/download streams).
    pub fn grant_for(&self, plugin_id: &str) -> Option<GrantToken> {
        self.slots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(plugin_id)
            .map(|s| s.grant.clone())
    }

    /// Returns the plugin's allowlisted `EgressClient` (for `libmpv`, Media3, and downloads).
    pub fn egress_for(&self, plugin_id: &str) -> Option<EgressClient> {
        self.slots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(plugin_id)
            .map(|s| s.egress.clone())
    }

    /// Atomically returns both the plugin's allowlisted `EgressClient` and revocable
    /// `GrantToken` under a single slot lock so concurrent reactivation cannot mix slots.
    pub fn egress_and_grant_for(&self, plugin_id: &str) -> Option<(EgressClient, GrantToken)> {
        self.slots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(plugin_id)
            .map(|s| (s.egress.clone(), s.grant.clone()))
    }

    /// Invokes a contract method using the slot's real `EgressClient`.
    pub fn invoke<P: Serialize, R: DeserializeOwned>(
        &self,
        plugin_id: &str,
        method: &str,
        params: &P,
        cancel: CallCancel,
        tokio_handle: tokio::runtime::Handle,
    ) -> Result<R, HostError> {
        let slot = self
            .slots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(plugin_id)
            .cloned()
            .ok_or_else(|| HostError::NotInstalled(plugin_id.to_string()))?;
        let transport: Arc<dyn HttpTransport> = Arc::new(EgressTransport::new(
            slot.egress.clone(),
            slot.grant.clone(),
            cancel.clone(),
            tokio_handle,
        ));
        self.invoke_with_transport(
            &slot,
            method,
            params,
            DEFAULT_CALL_TIMEOUT,
            Some(&cancel),
            transport,
        )
    }

    /// Invokes a contract method with a caller-supplied `HttpTransport` (e.g. recorded fixtures).
    pub fn invoke_with_custom_transport<P: Serialize, R: DeserializeOwned>(
        &self,
        plugin_id: &str,
        method: &str,
        params: &P,
        transport: Arc<dyn HttpTransport>,
    ) -> Result<R, HostError> {
        let slot = self
            .slots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(plugin_id)
            .cloned()
            .ok_or_else(|| HostError::NotInstalled(plugin_id.to_string()))?;
        self.invoke_with_transport(&slot, method, params, DEFAULT_CALL_TIMEOUT, None, transport)
    }

    fn invoke_with_transport<P: Serialize, R: DeserializeOwned>(
        &self,
        slot: &PluginSlot,
        method: &str,
        params: &P,
        timeout: Duration,
        cancel: Option<&CallCancel>,
        transport: Arc<dyn HttpTransport>,
    ) -> Result<R, HostError> {
        let deadline = Instant::now() + timeout;
        // Acquire a bounded concurrency permit and pop a warm instance under a brief lock
        // so concurrent calls on the same plugin never head-of-line block each other while
        // total simultaneous Wasm linear memories stay capped at `MAX_CONCURRENT_INSTANCES`.
        let (permit, pooled) = slot.pool.acquire(&slot.grant, cancel, deadline)?;
        let mut instance = match pooled {
            Some(inst) => inst,
            None => PluginInstance::instantiate(&self.engine, &slot.module, slot.limits)?,
        };

        let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
            return Err(HostError::Timeout);
        };
        let res = invoke_typed_on_instance(
            &mut instance,
            &slot.negotiated_contract,
            method,
            params,
            remaining,
            transport,
        );

        // Discard instance on trap/timeout/policy/malformed or revoked grant; return warm
        // instance to bounded pool otherwise.
        if slot.grant.is_revoked() {
            permit.release(None);
            return Err(HostError::Revoked);
        }
        let keep_instance = matches!(&res, Ok(_) | Err(HostError::Domain(_)));
        permit.release(keep_instance.then_some(instance));
        res
    }

    /// Returns active plugin entries in deterministic `plugin_id` order.
    pub fn active_entries(&self) -> Vec<PluginEntry> {
        self.slots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .values()
            .map(|s| s.entry.clone())
            .collect()
    }
}

fn invoke_typed_on_instance<P: Serialize, R: DeserializeOwned>(
    instance: &mut PluginInstance,
    negotiated_contract: &str,
    method: &str,
    params: &P,
    timeout: Duration,
    transport: Arc<dyn HttpTransport>,
) -> Result<R, HostError> {
    let req = WireInvokeRequest {
        contract_version: negotiated_contract,
        method,
        params,
    };
    let req_bytes =
        serde_json::to_vec(&req).map_err(|e| HostError::MalformedOutput(e.to_string()))?;

    let out_bytes = instance.invoke_raw(&req_bytes, timeout, transport)?;
    let env: InvokeResponse<Value> = serde_json::from_slice(&out_bytes)
        .map_err(|e| HostError::MalformedOutput(format!("invalid response envelope: {e}")))?;

    if env.contract_version != negotiated_contract {
        return Err(HostError::MalformedOutput(format!(
            "contract version mismatch: expected {negotiated_contract}, got {}",
            env.contract_version
        )));
    }

    if env.ok {
        let result_val = env
            .result
            .ok_or_else(|| HostError::MalformedOutput("ok=true response missing result".into()))?;
        serde_json::from_value::<R>(result_val)
            .map_err(|e| HostError::MalformedOutput(format!("invalid result payload: {e}")))
    } else {
        let err = env
            .error
            .ok_or_else(|| HostError::MalformedOutput("ok=false response missing error".into()))?;
        // Guests may never emit `plugin_failure` or a subcode (`CONTRACT.md` §2).
        if err.code == ErrorCode::PluginFailure || err.subcode.is_some() {
            return Err(HostError::MalformedOutput(
                "guest attempted to emit host-owned plugin_failure".into(),
            ));
        }
        Err(HostError::Domain(err))
    }
}

fn parse_contract_minor(version: &str) -> Result<u32, HostError> {
    let Some((major_str, minor_str)) = version.split_once('.') else {
        return Err(HostError::Preflight(format!(
            "invalid contract version: {version}"
        )));
    };
    let valid_part = |s: &str| {
        !s.is_empty()
            && s.bytes().all(|b| b.is_ascii_digit())
            && (s.len() == 1 || !s.starts_with('0'))
    };
    if !valid_part(major_str) || !valid_part(minor_str) || major_str != "1" {
        return Err(HostError::Preflight(format!(
            "unsupported contract version: {version}"
        )));
    }
    minor_str
        .parse::<u32>()
        .map_err(|_| HostError::Preflight(format!("invalid contract minor: {version}")))
}

fn verify_manifest_matches_entry(
    manifest: &Manifest,
    entry: &PluginEntry,
) -> Result<(), HostError> {
    if manifest.id != entry.id
        || manifest.version != entry.version
        || manifest.contract_version != entry.contract_version
    {
        return Err(HostError::MalformedOutput(format!(
            "manifest ({}@{} contract {}) does not match signed entry ({}@{} contract {})",
            manifest.id,
            manifest.version,
            manifest.contract_version,
            entry.id,
            entry.version,
            entry.contract_version
        )));
    }
    Ok(())
}

fn persisted_trust_status(
    state: &TrustState,
    plugin_id: &str,
    version: &str,
    sha256: &str,
) -> PersistedTrustStatus {
    match state.install_status(plugin_id, version, sha256) {
        InstallStatus::Allowed => PersistedTrustStatus::Allowed,
        InstallStatus::Revoked { reason } => PersistedTrustStatus::Evicted { reason },
        InstallStatus::NotListed => {
            // Keep a non-revoked older version active while awaiting user update consent
            // ONLY when the plugin ID is still listed in `authorized` at a strictly newer
            // semver version. Delisted plugins, catalog rollbacks/downgrades, or same-version
            // digest mismatches are evicted immediately.
            if let Some(newer) = state
                .authorized
                .iter()
                .find(|a| a.id == plugin_id && is_newer_version(&a.version, version))
            {
                PersistedTrustStatus::UpdateAvailable {
                    available_version: newer.version.clone(),
                    available_sha256: newer.sha256.clone(),
                    index_revision: state.index_revision,
                }
            } else {
                PersistedTrustStatus::Evicted {
                    reason: format!("{plugin_id}@{version} is no longer authorized by catalog"),
                }
            }
        }
    }
}

fn slot_must_be_evicted(state: &TrustState, entry: &PluginEntry) -> bool {
    matches!(
        persisted_trust_status(state, &entry.id, &entry.version, &entry.sha256),
        PersistedTrustStatus::Evicted { .. }
    )
}

/// Compares two SemVer 2.0.0 version strings (ignoring `+build` metadata).
/// Returns `None` if either version is malformed.
pub fn compare_semver(a: &str, b: &str) -> Option<std::cmp::Ordering> {
    #[derive(PartialEq, Eq)]
    enum PreId<'a> {
        Num(u64),
        Text(&'a str),
    }

    fn parse_semver(raw: &str) -> Option<((u64, u64, u64), Vec<PreId<'_>>)> {
        let without_build = raw.split_once('+').map_or(raw, |(v, _)| v);
        let (core, pre_raw) = match without_build.split_once('-') {
            Some((c, p)) => (c, Some(p)),
            None => (without_build, None),
        };
        let mut parts = core.split('.');
        let major: u64 = parts.next()?.parse().ok()?;
        let minor: u64 = parts.next()?.parse().ok()?;
        let patch: u64 = parts.next()?.parse().ok()?;
        if parts.next().is_some() {
            return None;
        }
        let mut pre = Vec::new();
        if let Some(pre_str) = pre_raw {
            if pre_str.is_empty() {
                return None;
            }
            for seg in pre_str.split('.') {
                if seg.is_empty() {
                    return None;
                }
                if seg.bytes().all(|b| b.is_ascii_digit()) {
                    pre.push(PreId::Num(seg.parse().ok()?));
                } else {
                    pre.push(PreId::Text(seg));
                }
            }
        }
        Some(((major, minor, patch), pre))
    }

    let (core_a, pre_a) = parse_semver(a)?;
    let (core_b, pre_b) = parse_semver(b)?;
    match core_a.cmp(&core_b) {
        std::cmp::Ordering::Equal => {}
        ord => return Some(ord),
    }
    match (pre_a.is_empty(), pre_b.is_empty()) {
        (true, true) => Some(std::cmp::Ordering::Equal),
        (true, false) => Some(std::cmp::Ordering::Greater),
        (false, true) => Some(std::cmp::Ordering::Less),
        (false, false) => {
            for (ia, ib) in pre_a.iter().zip(pre_b.iter()) {
                let ord = match (ia, ib) {
                    (PreId::Num(x), PreId::Num(y)) => x.cmp(y),
                    (PreId::Num(_), PreId::Text(_)) => std::cmp::Ordering::Less,
                    (PreId::Text(_), PreId::Num(_)) => std::cmp::Ordering::Greater,
                    (PreId::Text(x), PreId::Text(y)) => x.cmp(y),
                };
                if ord != std::cmp::Ordering::Equal {
                    return Some(ord);
                }
            }
            Some(pre_a.len().cmp(&pre_b.len()))
        }
    }
}

/// Returns `true` iff both versions are valid SemVer and `candidate > current`.
pub fn is_newer_version(candidate: &str, current: &str) -> bool {
    compare_semver(candidate, current) == Some(std::cmp::Ordering::Greater)
}

/// Serializes one or more signed `keys.json` documents into a single JSON string for SQLite
/// persistence (single document stored verbatim; multi-document rotation chains stored as a JSON
/// array of strings).
pub fn encode_signed_keys(keys_chain: &[&[u8]]) -> Result<String, HostError> {
    if keys_chain.is_empty() {
        return Err(HostError::BadSignature(
            "keys chain must contain at least one keys.json document".into(),
        ));
    }
    let mut docs = Vec::with_capacity(keys_chain.len());
    for doc in keys_chain {
        let s = std::str::from_utf8(doc)
            .map_err(|_| HostError::BadSignature("keys.json is not valid UTF-8".into()))?;
        docs.push(s.to_owned());
    }
    if docs.len() == 1 {
        Ok(docs.remove(0))
    } else {
        serde_json::to_string(&docs).map_err(|e| HostError::MalformedOutput(e.to_string()))
    }
}

/// Decodes a persisted `signed_keys_json` column back into one or more signed `keys.json`
/// documents.
pub fn decode_signed_keys(raw: &str) -> Result<Vec<String>, HostError> {
    let trimmed = raw.trim_start();
    if trimmed.starts_with('[') {
        let docs: Vec<String> = serde_json::from_str(trimmed)
            .map_err(|e| HostError::BadSignature(format!("invalid persisted keys chain: {e}")))?;
        if docs.is_empty() {
            return Err(HostError::BadSignature(
                "persisted keys chain must not be empty".into(),
            ));
        }
        Ok(docs)
    } else {
        Ok(vec![raw.to_owned()])
    }
}

/// Converts a `HostError` into a canonical `CONTRACT.md` §2 [`ContractError`].
pub fn host_error_to_contract(err: &HostError) -> ContractError {
    let host_failure = |subcode: PluginFailureSubcode, msg: &str| ContractError {
        code: ErrorCode::PluginFailure,
        message: msg.into(),
        retry_after_ms: None,
        subcode: Some(subcode),
        provider_code: None,
        retryable: Some(false),
    };
    match err {
        HostError::Domain(obj) => obj.clone(),
        HostError::Offline(_) => ContractError::new(ErrorCode::Offline, "network unavailable"),
        HostError::UpstreamTimeout(_) => {
            ContractError::new(ErrorCode::Transient, "upstream request timed out")
                .with_provider_code("UPSTREAM_TIMEOUT")
        }
        HostError::PolicyDenied(_) => host_failure(
            PluginFailureSubcode::PolicyDenied,
            "request denied by host policy",
        ),
        HostError::Timeout => host_failure(PluginFailureSubcode::Timeout, "plugin call timed out"),
        HostError::BadSignature(_) | HostError::Trust { .. } => host_failure(
            PluginFailureSubcode::BadSignature,
            "plugin signature or digest verification failed",
        ),
        HostError::Io(_) => ContractError::unavailable("plugin host storage error"),
        HostError::MalformedOutput(_) => host_failure(
            PluginFailureSubcode::MalformedOutput,
            "plugin returned malformed output",
        ),
        HostError::Trap(_) | HostError::Preflight(_) => host_failure(
            PluginFailureSubcode::Trap,
            "plugin trapped or failed preflight",
        ),
        HostError::Revoked | HostError::Cancelled | HostError::NotInstalled(_) => {
            ContractError::unavailable("plugin unavailable")
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn minimal_plugin_instance() -> PluginInstance {
        // Minimal valid Wasm module exporting `vehicoule_invoke: () -> i32 { 0 }`.
        const MINIMAL_WASM: &[u8] = &[
            0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, // magic + version
            0x01, 0x05, 0x01, 0x60, 0x00, 0x01, 0x7f, // type 0: () -> i32
            0x03, 0x02, 0x01, 0x00, // func 0: type 0
            0x07, 0x14, 0x01, 0x10, b'v', b'e', b'h', b'i', b'c', b'o', b'u', b'l', b'e', b'_',
            b'i', b'n', b'v', b'o', b'k', b'e', 0x00, 0x00, // export func 0
            0x0a, 0x06, 0x01, 0x04, 0x00, 0x41, 0x00, 0x0b, // body: i32.const 0; end
        ];
        let engine = new_engine();
        let module = Module::new(&engine, MINIMAL_WASM).expect("compile minimal wasm");
        PluginInstance::instantiate(&engine, &module, Limits::default())
            .expect("instantiate minimal wasm")
    }

    #[test]
    fn instance_pool_enforces_concurrency_cap_idle_cap_cancel_timeout_and_retire() {
        let pool = Arc::new(InstancePool::with_warm(minimal_plugin_instance()));
        let grant = GrantToken::new();
        let deadline = Instant::now() + Duration::from_secs(5);

        // Acquire all `MAX_CONCURRENT_INSTANCES` permits: first pops warm, rest return None.
        let mut permits = Vec::new();
        for idx in 0..MAX_CONCURRENT_INSTANCES {
            let (permit, warm) = pool
                .acquire(&grant, None, deadline)
                .expect("permit within cap");
            assert_eq!(warm.is_some(), idx == 0);
            permits.push(permit);
        }

        // Next acquire beyond cap times out once deadline passes.
        let timeout_err = pool
            .acquire(&grant, None, Instant::now() + Duration::from_millis(40))
            .err()
            .expect("must time out at concurrency cap");
        assert!(matches!(timeout_err, HostError::Timeout));

        // Next acquire beyond cap wakes promptly when its `CallCancel` is triggered.
        let cancel = CallCancel::new();
        let cancel_bg = cancel.clone();
        let pool_bg = Arc::clone(&pool);
        let grant_bg = grant.clone();
        let waiter = std::thread::spawn(move || {
            pool_bg
                .acquire(
                    &grant_bg,
                    Some(&cancel_bg),
                    Instant::now() + Duration::from_secs(5),
                )
                .err()
        });
        std::thread::sleep(Duration::from_millis(30));
        cancel.cancel();
        assert!(matches!(waiter.join().unwrap(), Some(HostError::Cancelled)));

        // Drop one permit without calling `release` (simulating early return / panic) and
        // verify `in_use` is decremented so a new caller can immediately acquire.
        let dropped = permits.pop().unwrap();
        drop(dropped);
        let (reacquired, warm_after_drop) = pool
            .acquire(&grant, None, Instant::now() + Duration::from_secs(1))
            .expect("permit freed on drop");
        assert!(warm_after_drop.is_none());
        permits.push(reacquired);

        // Releasing all 4 with warm instances caps idle pool size at `MAX_POOLED_INSTANCES`.
        for permit in permits {
            permit.release(Some(minimal_plugin_instance()));
        }
        {
            let st = pool.state.lock().unwrap();
            assert_eq!(st.in_use, 0);
            assert_eq!(st.idle.len(), MAX_POOLED_INSTANCES);
        }

        // Fill permits again, queue a waiter, then retire the pool: waiter must fail with Revoked
        // and any in-flight permit released afterwards must NOT leave warm instances in idle.
        let mut held = Vec::new();
        for _ in 0..MAX_CONCURRENT_INSTANCES {
            held.push(
                pool.acquire(&grant, None, Instant::now() + Duration::from_secs(5))
                    .unwrap()
                    .0,
            );
        }
        let pool_retire = Arc::clone(&pool);
        let grant_retire = grant.clone();
        let retire_waiter = std::thread::spawn(move || {
            pool_retire
                .acquire(&grant_retire, None, Instant::now() + Duration::from_secs(5))
                .err()
        });
        std::thread::sleep(Duration::from_millis(30));
        grant.retire();
        pool.retire();
        assert!(matches!(
            retire_waiter.join().unwrap(),
            Some(HostError::Revoked)
        ));
        for permit in held {
            permit.release(Some(minimal_plugin_instance()));
        }
        let st = pool.state.lock().unwrap();
        assert_eq!(st.in_use, 0);
        assert!(st.idle.is_empty());
        assert!(st.retired);
    }
}
