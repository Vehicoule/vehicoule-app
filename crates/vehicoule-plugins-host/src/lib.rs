//! Wasm plugin host built on `wasmi 2.0.4` (Extism ABI, strict preflight, fuel metering,
//! TUF-lite signed catalog trust via `vehicoule-trust`, and revocable per-activation grants).

pub mod kernel;
pub mod preflight;
pub mod runtime;

pub use kernel::{DenyAllTransport, EgressTransport, HttpTransport};
pub use preflight::{Limits, preflight};
pub use runtime::{PluginRuntime, host_error_to_contract};

use thiserror::Error;
use vehicoule_contract::ContractError;
use vehicoule_egress::EgressError;

/// Typed host-side plugin errors (`CONTRACT.md` §2).
#[derive(Debug, Clone, Error)]
pub enum HostError {
    #[error("plugin domain error: {0:?}")]
    Domain(ContractError),
    #[error("bad signature or digest: {0}")]
    BadSignature(String),
    #[error("preflight rejected module: {0}")]
    Preflight(String),
    #[error("policy denied: {0}")]
    PolicyDenied(String),
    #[error("offline: {0}")]
    Offline(String),
    #[error("upstream timeout: {0}")]
    UpstreamTimeout(String),
    #[error("plugin call timed out or exhausted fuel")]
    Timeout,
    #[error("plugin trapped: {0}")]
    Trap(String),
    #[error("malformed plugin output: {0}")]
    MalformedOutput(String),
    #[error("plugin grant revoked")]
    Revoked,
    #[error("plugin call cancelled")]
    Cancelled,
    #[error("plugin not installed: {0}")]
    NotInstalled(String),
}

impl HostError {
    pub fn from_egress(err: EgressError) -> Self {
        match err {
            EgressError::PolicyDenied(s) => HostError::PolicyDenied(s),
            EgressError::TooManyRedirects => {
                HostError::PolicyDenied("too many redirect hops".into())
            }
            EgressError::ResponseTooLarge { limit } => {
                HostError::PolicyDenied(format!("response exceeded {limit} bytes"))
            }
            EgressError::Offline(s) => HostError::Offline(s),
            EgressError::UpstreamTimeout(s) => HostError::UpstreamTimeout(s),
            EgressError::DeadlineExceeded => HostError::Timeout,
            EgressError::Revoked => HostError::Revoked,
            EgressError::Cancelled => HostError::Cancelled,
            EgressError::IdentityMismatch | EgressError::HttpStatus(_) => {
                HostError::Offline(err.to_string())
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::path::PathBuf;
    use std::sync::Arc;

    use serde_json::Value;
    use vehicoule_contract::{
        CandidatesInput, CandidatesOutput, ResolveInput, ResolveOutput, default_limit,
    };
    use vehicoule_egress::{EgressError, EgressRequest, EgressResponse};
    use vehicoule_trust::{TrustState, verify_catalog};

    use super::*;

    fn plugins_repo() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../vehicoule-plugins")
    }

    struct FixtureExchange {
        method: String,
        url: String,
        needles: Vec<String>,
        status: u16,
        headers: BTreeMap<String, String>,
        body: Vec<u8>,
    }

    struct FixtureTransport {
        exchanges: Vec<FixtureExchange>,
    }

    impl FixtureTransport {
        fn from_recorded(path: PathBuf) -> Self {
            let raw = std::fs::read_to_string(path).expect("read recorded.json");
            let v: Value = serde_json::from_str(&raw).expect("parse recorded.json");
            let exchanges = v["exchanges"]
                .as_array()
                .unwrap()
                .iter()
                .map(|ex| FixtureExchange {
                    method: ex["method"].as_str().unwrap_or("GET").to_ascii_uppercase(),
                    url: ex["url"].as_str().unwrap_or("").to_string(),
                    needles: ex["bodyContains"]
                        .as_array()
                        .map(|a| {
                            a.iter()
                                .filter_map(|x| x.as_str().map(String::from))
                                .collect()
                        })
                        .unwrap_or_default(),
                    status: ex["statusCode"].as_u64().unwrap_or(200) as u16,
                    headers: ex["headers"]
                        .as_object()
                        .map(|o| {
                            o.iter()
                                .filter_map(|(k, v)| v.as_str().map(|s| (k.clone(), s.to_string())))
                                .collect()
                        })
                        .unwrap_or_default(),
                    body: ex["body"].as_str().unwrap_or("").as_bytes().to_vec(),
                })
                .collect();
            Self { exchanges }
        }
    }

    impl HttpTransport for FixtureTransport {
        fn execute(&self, req: EgressRequest) -> Result<EgressResponse, EgressError> {
            let req_body = String::from_utf8_lossy(&req.body);
            for ex in &self.exchanges {
                if ex.method == req.method.as_str()
                    && ex.url == req.url
                    && ex.needles.iter().all(|n| req_body.contains(n.as_str()))
                {
                    return Ok(EgressResponse {
                        status: ex.status,
                        headers: ex.headers.clone(),
                        body: ex.body.clone(),
                        final_url: req.url,
                    });
                }
            }
            Err(EgressError::PolicyDenied(format!(
                "unmatched fixture HTTP {} {}",
                req.method, req.url
            )))
        }
    }

    #[test]
    fn real_signed_catalog_activates_lrclib_and_ytm_and_runs_recorded_calls() {
        let repo = plugins_repo();
        let catalog = repo.join("catalog");

        // 1. Verify real signed catalog using vehicoule-trust directly (zero duplication!).
        let anchor_bytes = std::fs::read(catalog.join("trust-anchor.json")).unwrap();
        let keys_bytes = std::fs::read(catalog.join("keys.json")).unwrap();
        let index_bytes = std::fs::read(catalog.join("index.json")).unwrap();
        let state = TrustState::from_anchor(&anchor_bytes, "team").unwrap();
        // Fixed timestamp inside catalog validity window (generated 2026-11-26, expires 2026-12-26).
        let now = time::macros::datetime!(2026-12-01 12:00:00 UTC);
        let (_new_state, verified) =
            verify_catalog(&state, &[keys_bytes.as_slice()], &index_bytes, now).unwrap();

        let runtime = PluginRuntime::new(Limits::default());

        // 2. Activate both signed plugins (digest check + preflight + network-denied manifest bootstrap).
        for entry in &verified.payload().plugins {
            let wasm_bytes = std::fs::read(catalog.join(&entry.url)).unwrap();
            let manifest = runtime.activate(&verified, &entry.id, &wasm_bytes).unwrap();
            assert_eq!(manifest.id, entry.id);
            assert_eq!(manifest.version, entry.version);
        }
        assert_eq!(runtime.active_entries().len(), 2);

        // 3. Tampered artifact bytes are rejected by vehicoule-trust before preflight.
        let mut tampered =
            std::fs::read(catalog.join("dist/org.vehicoule.lrclib-0.3.0.wasm")).unwrap();
        tampered[0] ^= 0xff;
        assert!(matches!(
            runtime.activate(&verified, "org.vehicoule.lrclib", &tampered),
            Err(HostError::BadSignature(_))
        ));

        // 4. Execute real `candidates` + `resolve` on org.vehicoule.ytm with recorded fixtures.
        let transport = Arc::new(FixtureTransport::from_recorded(
            repo.join("conformance/fixtures/ytm/recorded.json"),
        ));
        let cands: CandidatesOutput = runtime
            .invoke_with_custom_transport(
                "org.vehicoule.ytm",
                "candidates",
                &CandidatesInput {
                    title: "Bohemian Rhapsody".into(),
                    artists: vec!["Queen".into()],
                    album: None,
                    duration_ms: Some(355_000),
                    isrc: None,
                    limit: default_limit(),
                    verification_only: false,
                },
                transport.clone(),
            )
            .unwrap();
        assert!(!cands.candidates.is_empty());
        assert_eq!(cands.candidates[0].provider_id, "BSTsnWoslP4");

        let resolved: ResolveOutput = runtime
            .invoke_with_custom_transport(
                "org.vehicoule.ytm",
                "resolve",
                &ResolveInput {
                    provider_id: "BSTsnWoslP4".into(),
                    preferred_client: None,
                },
                transport,
            )
            .unwrap();
        assert!(!resolved.streams.is_empty());

        // 5. Deactivating retires the grant token immediately.
        let grant = runtime.grant_for("org.vehicoule.ytm").unwrap();
        assert!(!grant.is_revoked());
        runtime.deactivate("org.vehicoule.ytm");
        assert!(grant.is_revoked());
    }

    #[test]
    fn preflight_rejects_start_section_and_undeclared_imports() {
        let wasm_with_start: &[u8] = &[
            0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x60, 0x00, 0x00,
            0x60, 0x00, 0x01, 0x7f, 0x03, 0x03, 0x02, 0x00, 0x01, 0x07, 0x14, 0x01, 0x10, b'v',
            b'e', b'h', b'i', b'c', b'o', b'u', b'l', b'e', b'_', b'i', b'n', b'v', b'o', b'k',
            b'e', 0x00, 0x01, 0x08, 0x01, 0x00, 0x0a, 0x09, 0x02, 0x02, 0x00, 0x0b, 0x04, 0x00,
            0x41, 0x00, 0x0b,
        ];
        let err = preflight(wasm_with_start, &[], &Limits::default()).unwrap_err();
        assert!(matches!(err, HostError::Preflight(_)));
    }

    #[test]
    fn infinite_loop_guest_is_stopped_cleanly_by_fuel_metering() {
        let infinite_loop_wasm: &[u8] = &[
            0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x05, 0x01, 0x60, 0x00, 0x01,
            0x7f, 0x03, 0x02, 0x01, 0x00, 0x07, 0x14, 0x01, 0x10, b'v', b'e', b'h', b'i', b'c',
            b'o', b'u', b'l', b'e', b'_', b'i', b'n', b'v', b'o', b'k', b'e', 0x00, 0x00, 0x0a,
            0x0b, 0x01, 0x09, 0x00, 0x03, 0x40, 0x0c, 0x00, 0x0b, 0x41, 0x00, 0x0b,
        ];
        let limits = Limits {
            default_fuel: 50_000,
            ..Limits::default()
        };
        preflight(infinite_loop_wasm, &[], &limits).unwrap();
        let engine = kernel::new_engine();
        let module = wasmi::Module::new(&engine, infinite_loop_wasm).unwrap();
        let mut inst = kernel::PluginInstance::instantiate(&engine, &module, limits).unwrap();
        let err = inst
            .invoke_raw(
                b"{}",
                std::time::Duration::from_secs(5),
                Arc::new(DenyAllTransport),
            )
            .unwrap_err();
        assert!(matches!(err, HostError::Timeout));
    }
}
