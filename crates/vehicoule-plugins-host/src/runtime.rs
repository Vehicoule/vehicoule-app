//! Plugin slot management, contract version negotiation, manifest bootstrap verification,
//! and revocable per-activation grants (`docs/PLAN.md` §4, `CONTRACT.md` §1–§2).

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde::Serialize;
use serde::de::DeserializeOwned;
use serde_json::Value;
use vehicoule_contract::{
    CONTRACT_MINOR, ContractError, ErrorCode, InvokeResponse, Manifest, PluginFailureSubcode,
};
use vehicoule_egress::{CallCancel, EgressClient, GrantToken, HostAllowlist};
use vehicoule_trust::{PluginEntry, VerifiedIndex};
use wasmi::{Engine, Module};

use crate::HostError;
use crate::kernel::{DenyAllTransport, EgressTransport, HttpTransport, PluginInstance, new_engine};
use crate::preflight::{Limits, preflight};

const DEFAULT_CALL_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct WireInvokeRequest<'a, P: Serialize> {
    contract_version: &'a str,
    method: &'a str,
    params: &'a P,
}

/// Active verified plugin slot. Shares ONE `EgressClient` across foreground & background lanes
/// while isolating per-call cancellation from slot-level grant revocation (`PLAN.md` §4).
struct PluginSlot {
    entry: PluginEntry,
    negotiated_contract: String,
    module: Module,
    egress: EgressClient,
    grant: GrantToken,
    instance: Mutex<Option<PluginInstance>>,
    limits: Limits,
}

/// Manages activated Wasm plugins in-process on `wasmi 2.0.4`.
pub struct PluginRuntime {
    engine: Engine,
    limits: Limits,
    slots: Mutex<HashMap<String, Arc<PluginSlot>>>,
}

impl PluginRuntime {
    pub fn new(limits: Limits) -> Self {
        Self {
            engine: new_engine(),
            limits,
            slots: Mutex::new(HashMap::new()),
        }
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

        let slot = Arc::new(PluginSlot {
            entry: entry.clone(),
            negotiated_contract,
            module,
            egress,
            grant: GrantToken::new(),
            instance: Mutex::new(Some(instance)),
            limits: self.limits,
        });

        let mut slots = self.slots.lock().unwrap();
        if let Some(prev) = slots.insert(entry.id.clone(), slot) {
            prev.grant.retire();
        }
        Ok(manifest)
    }

    /// Retires and removes a plugin slot, immediately cancelling all in-flight HTTP calls & streams.
    pub fn deactivate(&self, plugin_id: &str) {
        if let Some(slot) = self.slots.lock().unwrap().remove(plugin_id) {
            slot.grant.retire();
        }
    }

    /// Returns the plugin's active revocable `GrantToken` (for binding playback/download streams).
    pub fn grant_for(&self, plugin_id: &str) -> Option<GrantToken> {
        self.slots
            .lock()
            .unwrap()
            .get(plugin_id)
            .map(|s| s.grant.clone())
    }

    /// Returns the plugin's allowlisted `EgressClient` (for `libmpv`, Media3, and downloads).
    pub fn egress_for(&self, plugin_id: &str) -> Option<EgressClient> {
        self.slots
            .lock()
            .unwrap()
            .get(plugin_id)
            .map(|s| s.egress.clone())
    }

    /// Atomically returns both the plugin's allowlisted `EgressClient` and revocable
    /// `GrantToken` under a single slot lock so concurrent reactivation cannot mix slots.
    pub fn egress_and_grant_for(&self, plugin_id: &str) -> Option<(EgressClient, GrantToken)> {
        self.slots
            .lock()
            .unwrap()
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
            .unwrap()
            .get(plugin_id)
            .cloned()
            .ok_or_else(|| HostError::NotInstalled(plugin_id.to_string()))?;
        let transport: Arc<dyn HttpTransport> = Arc::new(EgressTransport::new(
            slot.egress.clone(),
            slot.grant.clone(),
            cancel,
            tokio_handle,
        ));
        self.invoke_with_transport(&slot, method, params, DEFAULT_CALL_TIMEOUT, transport)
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
            .unwrap()
            .get(plugin_id)
            .cloned()
            .ok_or_else(|| HostError::NotInstalled(plugin_id.to_string()))?;
        self.invoke_with_transport(&slot, method, params, DEFAULT_CALL_TIMEOUT, transport)
    }

    fn invoke_with_transport<P: Serialize, R: DeserializeOwned>(
        &self,
        slot: &PluginSlot,
        method: &str,
        params: &P,
        timeout: Duration,
        transport: Arc<dyn HttpTransport>,
    ) -> Result<R, HostError> {
        if slot.grant.is_revoked() {
            return Err(HostError::Revoked);
        }

        let mut guard = slot.instance.lock().unwrap();
        let mut instance = match guard.take() {
            Some(inst) => inst,
            None => PluginInstance::instantiate(&self.engine, &slot.module, slot.limits)?,
        };

        let res = invoke_typed_on_instance(
            &mut instance,
            &slot.negotiated_contract,
            method,
            params,
            timeout,
            transport,
        );

        // Discard instance on trap/timeout/policy/malformed; keep warm on success or domain error.
        let keep_instance = matches!(&res, Ok(_) | Err(HostError::Domain(_)));
        if keep_instance && !slot.grant.is_revoked() {
            *guard = Some(instance);
        }
        res
    }

    pub fn active_entries(&self) -> Vec<PluginEntry> {
        self.slots
            .lock()
            .unwrap()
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
        HostError::BadSignature(_) => host_failure(
            PluginFailureSubcode::BadSignature,
            "plugin signature or digest verification failed",
        ),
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
