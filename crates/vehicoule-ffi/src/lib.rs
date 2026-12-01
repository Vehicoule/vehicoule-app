//! Thin UniFFI facade exposing host lifecycle, signed Wasm plugin activation,
//! and revocable [`EgressStreamHandle`] byte streams to Android (Jetpack Compose + Media3)
//! and future iOS.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use thiserror::Error;
use time::OffsetDateTime;
use vehicoule_egress::{
    CallCancel, EgressClient, EgressError, EgressRangeStream, GrantToken, HostAllowlist,
    ResourceIdentity,
};
use vehicoule_plugins_host::{HostError, Limits, PluginRuntime};
use vehicoule_trust::{TrustState, VerifyError, parse_index_document, verify_catalog};

uniffi::setup_scaffolding!();

/// Typed FFI errors mapped from trust, plugin-host, and egress failures (never UI prose).
#[derive(Debug, Clone, PartialEq, Eq, Error, uniffi::Error)]
pub enum FfiError {
    #[error("runtime init failed: {detail}")]
    Init { detail: String },
    #[error("trust verification failed ({code}): {detail}")]
    Trust { code: String, detail: String },
    #[error("bad signature or digest: {detail}")]
    BadSignature { detail: String },
    #[error("preflight rejected module: {detail}")]
    Preflight { detail: String },
    #[error("policy denied: {detail}")]
    PolicyDenied { detail: String },
    #[error("offline: {detail}")]
    Offline { detail: String },
    #[error("upstream timeout: {detail}")]
    UpstreamTimeout { detail: String },
    #[error("deadline exceeded")]
    DeadlineExceeded,
    #[error("grant revoked")]
    Revoked,
    #[error("cancelled")]
    Cancelled,
    #[error("plugin not installed: {plugin_id}")]
    NotInstalled { plugin_id: String },
    #[error("stream resource identity mismatch")]
    IdentityMismatch,
    #[error("unexpected HTTP status {status}")]
    HttpStatus { status: u16 },
    #[error("response exceeded cap of {limit} bytes")]
    ResponseTooLarge { limit: u64 },
    #[error("plugin error: {detail}")]
    Plugin { detail: String },
    #[error("invalid argument: {detail}")]
    InvalidArgument { detail: String },
}

impl From<VerifyError> for FfiError {
    fn from(err: VerifyError) -> Self {
        Self::Trust {
            code: err.code.to_string(),
            detail: err.detail,
        }
    }
}

impl From<EgressError> for FfiError {
    fn from(err: EgressError) -> Self {
        match err {
            EgressError::PolicyDenied(detail) => Self::PolicyDenied { detail },
            EgressError::Offline(detail) => Self::Offline { detail },
            EgressError::UpstreamTimeout(detail) => Self::UpstreamTimeout { detail },
            EgressError::DeadlineExceeded => Self::DeadlineExceeded,
            EgressError::Revoked => Self::Revoked,
            EgressError::Cancelled => Self::Cancelled,
            EgressError::TooManyRedirects => Self::PolicyDenied {
                detail: "too many redirects".into(),
            },
            EgressError::ResponseTooLarge { limit } => Self::ResponseTooLarge {
                limit: limit as u64,
            },
            EgressError::IdentityMismatch => Self::IdentityMismatch,
            EgressError::HttpStatus(status) => Self::HttpStatus { status },
        }
    }
}

impl From<HostError> for FfiError {
    fn from(err: HostError) -> Self {
        match err {
            HostError::Domain(e) => Self::Plugin {
                detail: format!("{:?}: {}", e.code, e.message),
            },
            HostError::BadSignature(detail) => Self::BadSignature { detail },
            HostError::Preflight(detail) => Self::Preflight { detail },
            HostError::PolicyDenied(detail) => Self::PolicyDenied { detail },
            HostError::Offline(detail) => Self::Offline { detail },
            HostError::UpstreamTimeout(detail) => Self::UpstreamTimeout { detail },
            HostError::Timeout => Self::DeadlineExceeded,
            HostError::Trap(detail) | HostError::MalformedOutput(detail) => {
                Self::Plugin { detail }
            }
            HostError::Revoked => Self::Revoked,
            HostError::Cancelled => Self::Cancelled,
            HostError::NotInstalled(plugin_id) => Self::NotInstalled { plugin_id },
        }
    }
}

/// Immutable representation identity checked across Range reopens to prevent splicing.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct StreamIdentity {
    pub total_len: Option<u64>,
    pub strong_etag: Option<String>,
    pub last_modified: Option<String>,
}

impl From<&ResourceIdentity> for StreamIdentity {
    fn from(id: &ResourceIdentity) -> Self {
        Self {
            total_len: id.total_len,
            strong_etag: id.strong_etag.clone(),
            last_modified: id.last_modified.clone(),
        }
    }
}

impl From<&StreamIdentity> for ResourceIdentity {
    fn from(id: &StreamIdentity) -> Self {
        Self {
            total_len: id.total_len,
            strong_etag: id.strong_etag.clone(),
            last_modified: id.last_modified.clone(),
        }
    }
}

/// Minimal verified plugin metadata returned after activation.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PluginSummary {
    pub id: String,
    pub name: String,
    pub version: String,
    pub contract_version: String,
}

/// Revocable byte-stream handle consumed by Android Media3 `VehicouleDataSource`.
/// Guarantees immediate revocation and post-read zero-fill (`docs/PLAN.md` §4).
#[derive(uniffi::Object)]
pub struct EgressStreamHandle {
    tokio: tokio::runtime::Handle,
    stream: Mutex<Option<EgressRangeStream>>,
    identity: StreamIdentity,
    grant: GrantToken,
    cancel: CallCancel,
}

impl EgressStreamHandle {
    fn new(
        stream: EgressRangeStream,
        tokio: tokio::runtime::Handle,
        grant: GrantToken,
        cancel: CallCancel,
    ) -> Self {
        let identity = StreamIdentity::from(&stream.identity);
        Self {
            tokio,
            stream: Mutex::new(Some(stream)),
            identity,
            grant,
            cancel,
        }
    }
}

#[uniffi::export]
impl EgressStreamHandle {
    /// Synchronously reads the next chunk (returns `None` at EOF).
    /// Enforces pre-read and post-read grant revocation with zero-fill on withdrawal.
    pub fn read_chunk(&self, timeout_ms: u64) -> Result<Option<Vec<u8>>, FfiError> {
        if self.grant.is_revoked() {
            return Err(FfiError::Revoked);
        }
        if self.cancel.is_cancelled() {
            return Err(FfiError::Cancelled);
        }

        let mut guard = self
            .stream
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let Some(stream) = guard.as_mut() else {
            return if self.grant.is_revoked() {
                Err(FfiError::Revoked)
            } else {
                Err(FfiError::Cancelled)
            };
        };

        let chunk = self
            .tokio
            .block_on(stream.read_chunk(Duration::from_millis(timeout_ms)))
            .map_err(FfiError::from)?;

        let Some(mut bytes) = chunk else {
            if self.grant.is_revoked() {
                return Err(FfiError::Revoked);
            }
            return Ok(None);
        };

        // Defense-in-depth post-read revocation zero-fill at the FFI boundary.
        if self.grant.is_revoked() {
            bytes.fill(0);
            return Err(FfiError::Revoked);
        }
        if self.cancel.is_cancelled() {
            bytes.fill(0);
            return Err(FfiError::Cancelled);
        }
        Ok(Some(bytes))
    }

    /// Returns the immutable stream identity (`total_len`, strong `ETag`, `Last-Modified`).
    pub fn identity(&self) -> StreamIdentity {
        self.identity.clone()
    }

    /// Returns `true` if the backing plugin grant has been retired.
    pub fn is_revoked(&self) -> bool {
        self.grant.is_revoked()
    }

    /// Cancels any in-flight read immediately and releases the underlying HTTP stream.
    /// Call before `AutoCloseable.close()` (handle destruction) so blocked reads abort immediately.
    pub fn close_stream(&self) {
        self.cancel.cancel();
        let mut guard = self
            .stream
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let _ = guard.take();
    }
}

impl Drop for EgressStreamHandle {
    fn drop(&mut self) {
        self.cancel.cancel();
    }
}

/// Narrow UniFFI host object owning the Tokio runtime, `wasmi` plugin runtime,
/// and base policy-enforcing egress client.
#[derive(uniffi::Object)]
pub struct VehicouleHost {
    tokio: tokio::runtime::Runtime,
    plugins: PluginRuntime,
    _egress: EgressClient,
}

#[uniffi::export]
impl VehicouleHost {
    /// Initializes the Rust host runtime (Tokio, `wasmi 2.0.4`, and `vehicoule-egress`).
    #[uniffi::constructor]
    pub fn new() -> Result<Arc<Self>, FfiError> {
        let tokio = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("vehicoule-rt")
            .enable_all()
            .build()
            .map_err(|e| FfiError::Init {
                detail: e.to_string(),
            })?;
        let deny_all = HostAllowlist::parse::<&str>(&[])?;
        let egress = EgressClient::new(deny_all)?;
        let plugins = PluginRuntime::new(Limits::default());
        Ok(Arc::new(Self {
            tokio,
            plugins,
            _egress: egress,
        }))
    }

    /// Returns the crate version of the native host library.
    pub fn version(&self) -> String {
        env!("CARGO_PKG_VERSION").to_string()
    }

    /// Verifies a signed catalog (`vehicoule-trust`) and activates a single Wasm plugin
    /// (`wasmi 2.0.4` preflight + network-denied manifest bootstrap).
    pub fn verify_and_activate_plugin(
        &self,
        anchor_json: String,
        keys_json: String,
        index_json: String,
        now_epoch_secs: i64,
        plugin_id: String,
        wasm_bytes: Vec<u8>,
    ) -> Result<PluginSummary, FfiError> {
        let now = OffsetDateTime::from_unix_timestamp(now_epoch_secs).map_err(|e| {
            FfiError::InvalidArgument {
                detail: format!("invalid unix timestamp: {e}"),
            }
        })?;
        let parsed_index = parse_index_document(index_json.as_bytes())?;
        let state = TrustState::from_anchor(anchor_json.as_bytes(), &parsed_index.signed.channel)?;
        let (_next_state, verified) = verify_catalog(
            &state,
            &[keys_json.as_bytes()],
            index_json.as_bytes(),
            now,
        )?;
        let manifest = self.plugins.activate(&verified, &plugin_id, &wasm_bytes)?;
        Ok(PluginSummary {
            id: manifest.id,
            name: manifest.name,
            version: manifest.version,
            contract_version: manifest.contract_version,
        })
    }

    /// Returns the number of currently active plugins.
    pub fn plugin_count(&self) -> u32 {
        self.plugins.active_entries().len() as u32
    }

    /// Deactivates a plugin and immediately retires its grant (aborting all active streams).
    pub fn deactivate_plugin(&self, plugin_id: String) {
        self.plugins.deactivate(&plugin_id);
    }

    /// Opens a revocable Range stream through an active plugin's allowlisted `EgressClient`.
    pub fn open_plugin_stream(
        &self,
        plugin_id: String,
        url: String,
        offset: u64,
        expected_identity: Option<StreamIdentity>,
        timeout_ms: u64,
    ) -> Result<Arc<EgressStreamHandle>, FfiError> {
        let egress = self.plugins.egress_for(&plugin_id).ok_or_else(|| {
            FfiError::NotInstalled {
                plugin_id: plugin_id.clone(),
            }
        })?;
        let grant = self
            .plugins
            .grant_for(&plugin_id)
            .ok_or(FfiError::NotInstalled { plugin_id })?;
        let cancel = CallCancel::new();
        let expected_res = expected_identity.as_ref().map(ResourceIdentity::from);
        let stream = self.tokio.block_on(egress.open_range(
            &url,
            offset,
            expected_res.as_ref(),
            Duration::from_millis(timeout_ms),
            grant.clone(),
            cancel.clone(),
        ))?;
        Ok(Arc::new(EgressStreamHandle::new(
            stream,
            self.tokio.handle().clone(),
            grant,
            cancel,
        )))
    }
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use super::*;

    fn catalog_dir() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../vehicoule-plugins/catalog")
    }

    #[test]
    fn host_verifies_activates_and_deactivates_real_signed_plugins() {
        let host = VehicouleHost::new().expect("host init");
        assert_eq!(host.plugin_count(), 0);
        assert_eq!(host.version(), env!("CARGO_PKG_VERSION"));

        let catalog = catalog_dir();
        let anchor = std::fs::read_to_string(catalog.join("trust-anchor.json")).unwrap();
        let keys = std::fs::read_to_string(catalog.join("keys.json")).unwrap();
        let index = std::fs::read_to_string(catalog.join("index.json")).unwrap();
        let lrclib_wasm = std::fs::read(catalog.join("dist/org.vehicoule.lrclib-0.3.0.wasm"))
            .unwrap();
        // 2026-12-01T12:00:00Z (within catalog validity 2026-11-26..2026-12-26).
        let now_epoch_secs = 1_796_126_400;

        let summary = host
            .verify_and_activate_plugin(
                anchor.clone(),
                keys.clone(),
                index.clone(),
                now_epoch_secs,
                "org.vehicoule.lrclib".into(),
                lrclib_wasm.clone(),
            )
            .expect("activate lrclib");
        assert_eq!(summary.id, "org.vehicoule.lrclib");
        assert_eq!(summary.version, "0.3.0");
        assert_eq!(host.plugin_count(), 1);

        // Tampered Wasm bytes must be rejected by vehicoule-trust digest verification.
        let mut tampered = lrclib_wasm;
        tampered[0] ^= 0xff;
        let err = host
            .verify_and_activate_plugin(
                anchor.clone(),
                keys.clone(),
                index.clone(),
                now_epoch_secs,
                "org.vehicoule.lrclib".into(),
                tampered,
            )
            .unwrap_err();
        assert!(matches!(err, FfiError::BadSignature { .. }));

        // Opening a disallowed URL through the active plugin is blocked by egress policy.
        let denied = host
            .open_plugin_stream(
                "org.vehicoule.lrclib".into(),
                "http://127.0.0.1/forbidden".into(),
                0,
                None,
                2_000,
            )
            .err()
            .expect("disallowed url must fail");
        assert!(matches!(denied, FfiError::PolicyDenied { .. }));

        host.deactivate_plugin("org.vehicoule.lrclib".into());
        assert_eq!(host.plugin_count(), 0);

        // Opening a stream after deactivation fails with NotInstalled.
        let missing = host
            .open_plugin_stream(
                "org.vehicoule.lrclib".into(),
                "https://lrclib.net/api/get".into(),
                0,
                None,
                2_000,
            )
            .err()
            .expect("deactivated plugin must fail");
        assert!(matches!(missing, FfiError::NotInstalled { .. }));

        // Expired timestamp is rejected by vehicoule-trust.
        let expired = host
            .verify_and_activate_plugin(
                anchor,
                keys,
                index,
                now_epoch_secs + 60 * 86_400,
                "org.vehicoule.lrclib".into(),
                Vec::new(),
            )
            .unwrap_err();
        assert!(matches!(expired, FfiError::Trust { ref code, .. } if code == "expired"));
    }
}
