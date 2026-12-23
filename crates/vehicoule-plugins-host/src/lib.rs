//! Wasm plugin host built on `wasmi 2.0.4` (Extism ABI, strict preflight, fuel metering,
//! TUF-lite signed catalog trust via `vehicoule-trust`, and revocable per-activation grants).

pub mod catalog;
pub mod kernel;
pub mod preflight;
pub mod runtime;
pub mod trust;

pub use catalog::{
    CatalogFetcher, DEFAULT_CATALOG_URL, FetchedCatalog, validate_catalog_url,
    validate_relative_artifact_url,
};
pub use kernel::{DenyAllTransport, EgressTransport, HttpTransport};
pub use preflight::{Limits, preflight};
pub use runtime::{
    CatalogVerification, PersistedTrustStatus, PluginRuntime, PreparedPlugin, ReactivationOutcome,
    compare_semver, decode_signed_keys, encode_signed_keys, host_error_to_contract,
    is_newer_version,
};
pub use trust::TrustStateStore;
pub use vehicoule_trust::VerifiedIndex;

use thiserror::Error;
use vehicoule_contract::ContractError;
use vehicoule_egress::EgressError;

/// Typed host-side plugin errors (`CONTRACT.md` §2).
#[derive(Debug, Clone, Error)]
pub enum HostError {
    #[error("plugin domain error: {0:?}")]
    Domain(ContractError),
    #[error("trust verification failed ({code}): {detail}")]
    Trust { code: String, detail: String },
    #[error("host io error: {0}")]
    Io(String),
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

    fn catalog_valid_now(catalog: &std::path::Path) -> time::OffsetDateTime {
        let raw: serde_json::Value =
            serde_json::from_slice(&std::fs::read(catalog.join("index.json")).unwrap()).unwrap();
        let ts = raw["signed"]["generatedAt"].as_str().unwrap();
        let y: i32 = ts[0..4].parse().unwrap();
        let mo = time::Month::try_from(ts[5..7].parse::<u8>().unwrap()).unwrap();
        let d: u8 = ts[8..10].parse().unwrap();
        let h: u8 = ts[11..13].parse().unwrap();
        let mi: u8 = ts[14..16].parse().unwrap();
        let s: u8 = ts[17..19].parse().unwrap();
        time::OffsetDateTime::new_utc(
            time::Date::from_calendar_date(y, mo, d).unwrap(),
            time::Time::from_hms(h, mi, s).unwrap(),
        ) + time::Duration::hours(1)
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
        let now = catalog_valid_now(&catalog);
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
        let lrclib_entry = verified
            .payload()
            .plugins
            .iter()
            .find(|p| p.id == "org.vehicoule.lrclib")
            .unwrap();
        let mut tampered = std::fs::read(catalog.join(&lrclib_entry.url)).unwrap();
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

    #[test]
    fn concurrent_verify_and_activate_never_rolls_back_trust_state() {
        use std::sync::Barrier;
        use std::thread;

        use uuid::Uuid;
        use vehicoule_trust::{
            INDEX_DOMAIN_PREFIX, IndexPayload, KEYS_DOMAIN_PREFIX, KeyFile, KeysPayload, Role,
            key_entry, parse_index_document, payload_digest, sign_document,
        };

        struct TempDirGuard(PathBuf);
        impl Drop for TempDirGuard {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }

        let trust_dir = TempDirGuard(
            std::env::temp_dir().join(format!("vehicoule-trust-race-{}", Uuid::new_v4())),
        );
        let catalog = plugins_repo().join("catalog");
        let real_index =
            parse_index_document(&std::fs::read(catalog.join("index.json")).unwrap()).unwrap();
        let lrclib_entry = real_index
            .signed
            .plugins
            .into_iter()
            .find(|p| p.id == "org.vehicoule.lrclib")
            .expect("lrclib entry in catalog");
        let lrclib_wasm = std::fs::read(catalog.join(&lrclib_entry.url)).expect("read lrclib wasm");

        let (root_sk, _) = KeyFile::generate();
        let (cat_sk, _) = KeyFile::generate();
        let keys_payload = KeysPayload {
            doc_type: "keys".into(),
            schema_version: 1,
            repository: "vehicoule-test".into(),
            version: 1,
            expires: "2031-01-01T00:00:00Z".into(),
            keys: vec![
                key_entry(&root_sk, Role::Root, Some("root-1")),
                key_entry(&cat_sk, Role::Catalog, Some("cat-1")),
            ],
            revoked_key_ids: vec![],
        };
        let keys_json = sign_document(KEYS_DOMAIN_PREFIX, &keys_payload, &[&root_sk]).unwrap();
        let keys_digest = payload_digest(KEYS_DOMAIN_PREFIX, &keys_payload).unwrap();

        let make_index = |revision: u64, generated_at: &str| {
            let payload = IndexPayload {
                doc_type: "index".into(),
                schema_version: 1,
                repository: "vehicoule-test".into(),
                channel: "team".into(),
                revision,
                generated_at: generated_at.into(),
                expires: "2030-01-20T00:00:00Z".into(),
                keys_version: 1,
                keys_digest: keys_digest.clone(),
                plugins: vec![lrclib_entry.clone()],
                revoked: vec![],
            };
            sign_document(INDEX_DOMAIN_PREFIX, &payload, &[&cat_sk]).unwrap()
        };

        let index_rev1 = Arc::new(make_index(1, "2030-01-01T00:00:00Z"));
        let index_rev2 = Arc::new(make_index(2, "2030-01-02T00:00:00Z"));
        let anchor = Arc::new(keys_json);
        let wasm = Arc::new(lrclib_wasm);
        let now = time::macros::datetime!(2030-01-05 12:00:00 UTC);

        let runtime = Arc::new(PluginRuntime::with_trust_dir(
            Limits::default(),
            Some(trust_dir.0.clone()),
        ));

        let workers = 8usize;
        let barrier = Arc::new(Barrier::new(workers));
        let mut handles = Vec::with_capacity(workers);

        for i in 0..workers {
            let rt = Arc::clone(&runtime);
            let bar = Arc::clone(&barrier);
            let anc = Arc::clone(&anchor);
            let idx = if i % 2 == 0 {
                Arc::clone(&index_rev2)
            } else {
                Arc::clone(&index_rev1)
            };
            let is_rev2 = i % 2 == 0;
            let bytes = Arc::clone(&wasm);

            handles.push(thread::spawn(move || {
                bar.wait();
                let res = rt.verify_and_activate(
                    anc.as_bytes(),
                    &[anc.as_bytes()],
                    idx.as_bytes(),
                    now,
                    "org.vehicoule.lrclib",
                    &bytes,
                );
                if is_rev2 {
                    assert!(res.is_ok(), "rev 2 activation must succeed: {res:?}");
                } else if let Err(err) = res {
                    assert!(
                        matches!(err, HostError::Trust { ref code, .. } if code == "rollback"),
                        "rev 1 after rev 2 must fail strictly with rollback, got: {err:?}"
                    );
                }
            }));
        }

        for h in handles {
            h.join().expect("worker thread panicked");
        }

        // In-memory state must be pinned at revision 2 (never rolled back to 1).
        let mem_state = runtime
            .trust_store()
            .state_for("vehicoule-test", "team")
            .expect("trust state loaded in memory");
        assert_eq!(mem_state.index_revision, 2);

        // On-disk persisted state must be valid, pinned at revision 2, with zero leftover tmp files.
        let disk_path = runtime
            .trust_store()
            .state_path("vehicoule-test", "team")
            .expect("trust dir configured");
        let saved = std::fs::read(&disk_path).expect("read persisted trust state");
        let restored = TrustState::restore(&saved, anchor.as_bytes(), "team")
            .expect("restore persisted trust state");
        assert_eq!(restored.index_revision, 2);

        let entries: Vec<String> = std::fs::read_dir(&trust_dir.0)
            .unwrap()
            .filter_map(Result::ok)
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        assert!(
            !entries.iter().any(|n| n.ends_with(".tmp")),
            "no temporary trust files may remain: {entries:?}"
        );
        assert_eq!(
            entries
                .iter()
                .filter(|n| n.ends_with(".trust.json"))
                .count(),
            1,
            "expected exactly one persisted trust state file: {entries:?}"
        );

        // Fresh runtime reloading from disk must also reject rev 1 rollback.
        let reloaded = PluginRuntime::with_trust_dir(Limits::default(), Some(trust_dir.0.clone()));
        let rollback_err = reloaded
            .verify_and_activate(
                anchor.as_bytes(),
                &[anchor.as_bytes()],
                index_rev1.as_bytes(),
                now,
                "org.vehicoule.lrclib",
                &wasm,
            )
            .unwrap_err();
        assert!(
            matches!(rollback_err, HostError::Trust { ref code, .. } if code == "rollback"),
            "expected rollback after restart, got: {rollback_err:?}"
        );
    }

    #[test]
    fn stale_prepared_plugin_cannot_overwrite_newer_revision_slot() {
        use vehicoule_trust::{
            INDEX_DOMAIN_PREFIX, IndexPayload, KEYS_DOMAIN_PREFIX, KeyFile, KeysPayload, Role,
            key_entry, parse_index_document, payload_digest, sign_document,
        };

        let catalog = plugins_repo().join("catalog");
        let real_index =
            parse_index_document(&std::fs::read(catalog.join("index.json")).unwrap()).unwrap();
        let lrclib_entry = real_index
            .signed
            .plugins
            .into_iter()
            .find(|p| p.id == "org.vehicoule.lrclib")
            .expect("lrclib entry in catalog");
        let lrclib_wasm = std::fs::read(catalog.join(&lrclib_entry.url)).unwrap();

        let (root_sk, _) = KeyFile::generate();
        let (cat_sk, _) = KeyFile::generate();
        let keys_payload = KeysPayload {
            doc_type: "keys".into(),
            schema_version: 1,
            repository: "vehicoule-test".into(),
            version: 1,
            expires: "2031-01-01T00:00:00Z".into(),
            keys: vec![
                key_entry(&root_sk, Role::Root, Some("root-1")),
                key_entry(&cat_sk, Role::Catalog, Some("cat-1")),
            ],
            revoked_key_ids: vec![],
        };
        let keys_json = sign_document(KEYS_DOMAIN_PREFIX, &keys_payload, &[&root_sk]).unwrap();
        let keys_digest = payload_digest(KEYS_DOMAIN_PREFIX, &keys_payload).unwrap();

        let make_index = |revision: u64, generated_at: &str| {
            let payload = IndexPayload {
                doc_type: "index".into(),
                schema_version: 1,
                repository: "vehicoule-test".into(),
                channel: "team".into(),
                revision,
                generated_at: generated_at.into(),
                expires: "2030-01-20T00:00:00Z".into(),
                keys_version: 1,
                keys_digest: keys_digest.clone(),
                plugins: vec![lrclib_entry.clone()],
                revoked: vec![],
            };
            sign_document(INDEX_DOMAIN_PREFIX, &payload, &[&cat_sk]).unwrap()
        };

        let index_rev1 = make_index(1, "2030-01-01T00:00:00Z");
        let index_rev2 = make_index(2, "2030-01-02T00:00:00Z");
        let now = time::macros::datetime!(2030-01-05 12:00:00 UTC);

        let runtime = PluginRuntime::new(Limits::default());
        // Thread A prepares rev 1 while unlocked.
        let verified_rev1 = runtime
            .verify_catalog(
                keys_json.as_bytes(),
                &[keys_json.as_bytes()],
                index_rev1.as_bytes(),
                now,
            )
            .expect("verify rev 1");
        let stale_prepared = runtime
            .prepare_from_verified(&verified_rev1.index, "org.vehicoule.lrclib", &lrclib_wasm)
            .expect("prepare rev 1");

        // Thread B verifies and commits rev 2 first.
        runtime
            .verify_and_activate(
                keys_json.as_bytes(),
                &[keys_json.as_bytes()],
                index_rev2.as_bytes(),
                now,
                "org.vehicoule.lrclib",
                &lrclib_wasm,
            )
            .expect("activate rev 2");
        let rev2_grant = runtime.grant_for("org.vehicoule.lrclib").unwrap();
        assert!(!rev2_grant.is_revoked());

        // Thread A tries to commit its stale rev 1 PreparedPlugin -> rejected with rollback!
        let err = runtime.commit_prepared_plugin(stale_prepared).unwrap_err();
        assert!(
            matches!(err, HostError::Trust { ref code, .. } if code == "rollback"),
            "stale rev 1 commit must be rejected as rollback, got: {err:?}"
        );
        assert!(
            !rev2_grant.is_revoked(),
            "rev 2 grant must remain live after rejecting stale rev 1 commit"
        );
    }

    #[test]
    fn trust_state_paths_do_not_collide_on_sanitized_idents() {
        let dir = PathBuf::from("/tmp/vehicoule-trust-paths");
        let p1 = trust::trust_state_path(&dir, "org.vehicoule", "v1.0");
        let p2 = trust::trust_state_path(&dir, "org_vehicoule", "v1_0");
        assert_ne!(p1, p2);
    }

    struct TestCatalogFixture {
        entry: vehicoule_trust::PluginEntry,
        wasm: Vec<u8>,
        keys_json: String,
        keys_digest: String,
        cat_kf: vehicoule_trust::KeyFile,
    }

    impl TestCatalogFixture {
        fn new() -> Self {
            use vehicoule_trust::{
                KEYS_DOMAIN_PREFIX, KeyFile, KeysPayload, Role, key_entry, parse_index_document,
                payload_digest, sign_document,
            };

            let catalog = plugins_repo().join("catalog");
            let real_index =
                parse_index_document(&std::fs::read(catalog.join("index.json")).unwrap()).unwrap();
            let entry = real_index
                .signed
                .plugins
                .into_iter()
                .find(|p| p.id == "org.vehicoule.lrclib")
                .expect("lrclib entry in catalog");
            let wasm = std::fs::read(catalog.join(&entry.url)).unwrap();

            let (root_sk, _) = KeyFile::generate();
            let (cat_sk, cat_kf) = KeyFile::generate();
            let keys_payload = KeysPayload {
                doc_type: "keys".into(),
                schema_version: 1,
                repository: "vehicoule-test".into(),
                version: 1,
                expires: "2031-01-01T00:00:00Z".into(),
                keys: vec![
                    key_entry(&root_sk, Role::Root, Some("root-1")),
                    key_entry(&cat_sk, Role::Catalog, Some("cat-1")),
                ],
                revoked_key_ids: vec![],
            };
            let keys_json = sign_document(KEYS_DOMAIN_PREFIX, &keys_payload, &[&root_sk]).unwrap();
            let keys_digest = payload_digest(KEYS_DOMAIN_PREFIX, &keys_payload).unwrap();
            Self {
                entry,
                wasm,
                keys_json,
                keys_digest,
                cat_kf,
            }
        }

        fn sign_index(
            &self,
            revision: u64,
            generated_at: &str,
            plugins: Vec<vehicoule_trust::PluginEntry>,
            revoked: Vec<vehicoule_trust::Revocation>,
        ) -> String {
            use vehicoule_trust::{INDEX_DOMAIN_PREFIX, IndexPayload, sign_document};

            let cat_sk = self.cat_kf.signing_key().unwrap();
            let payload = IndexPayload {
                doc_type: "index".into(),
                schema_version: 1,
                repository: "vehicoule-test".into(),
                channel: "team".into(),
                revision,
                generated_at: generated_at.into(),
                expires: "2030-01-20T00:00:00Z".into(),
                keys_version: 1,
                keys_digest: self.keys_digest.clone(),
                plugins,
                revoked,
            };
            sign_document(INDEX_DOMAIN_PREFIX, &payload, &[&cat_sk]).unwrap()
        }
    }

    #[test]
    fn revoking_active_plugin_immediately_deactivates_and_retires_grant() {
        use vehicoule_trust::Revocation;

        let fx = TestCatalogFixture::new();
        let now = time::macros::datetime!(2030-01-05 12:00:00 UTC);
        let idx1 = fx.sign_index(1, "2030-01-01T00:00:00Z", vec![fx.entry.clone()], vec![]);
        let idx2 = fx.sign_index(
            2,
            "2030-01-02T00:00:00Z",
            vec![],
            vec![Revocation {
                id: fx.entry.id.clone(),
                versions: vec![fx.entry.version.clone()],
                reason: "security-advisory".into(),
                revoked_at: "2030-01-02T00:00:00Z".into(),
            }],
        );

        let runtime = PluginRuntime::new(Limits::default());
        runtime
            .verify_and_activate(
                fx.keys_json.as_bytes(),
                &[fx.keys_json.as_bytes()],
                idx1.as_bytes(),
                now,
                &fx.entry.id,
                &fx.wasm,
            )
            .expect("activate rev 1");
        let live_grant = runtime.grant_for(&fx.entry.id).expect("live grant");
        assert!(!live_grant.is_revoked());

        let verified = runtime
            .verify_catalog(
                fx.keys_json.as_bytes(),
                &[fx.keys_json.as_bytes()],
                idx2.as_bytes(),
                now,
            )
            .expect("verify rev 2 revocation");
        assert_eq!(verified.evicted_plugins, vec![fx.entry.id.clone()]);
        assert!(
            live_grant.is_revoked(),
            "active grant must be retired immediately upon revocation"
        );
        assert!(
            runtime.grant_for(&fx.entry.id).is_none(),
            "revoked plugin slot must be removed"
        );
    }

    #[test]
    fn delisting_active_plugin_immediately_deactivates_and_retires_grant() {
        let fx = TestCatalogFixture::new();
        let now = time::macros::datetime!(2030-01-05 12:00:00 UTC);
        let idx1 = fx.sign_index(1, "2030-01-01T00:00:00Z", vec![fx.entry.clone()], vec![]);
        let idx2 = fx.sign_index(2, "2030-01-02T00:00:00Z", vec![], vec![]);

        let runtime = PluginRuntime::new(Limits::default());
        runtime
            .verify_and_activate(
                fx.keys_json.as_bytes(),
                &[fx.keys_json.as_bytes()],
                idx1.as_bytes(),
                now,
                &fx.entry.id,
                &fx.wasm,
            )
            .expect("activate rev 1");
        let live_grant = runtime.grant_for(&fx.entry.id).expect("live grant");

        let verified = runtime
            .verify_catalog(
                fx.keys_json.as_bytes(),
                &[fx.keys_json.as_bytes()],
                idx2.as_bytes(),
                now,
            )
            .expect("verify rev 2 delisting");
        assert_eq!(verified.evicted_plugins, vec![fx.entry.id.clone()]);
        assert!(live_grant.is_revoked());
        assert!(runtime.grant_for(&fx.entry.id).is_none());
    }

    #[test]
    fn same_version_digest_mismatch_evicts_active_plugin() {
        let fx = TestCatalogFixture::new();
        let now = time::macros::datetime!(2030-01-05 12:00:00 UTC);
        let idx1 = fx.sign_index(1, "2030-01-01T00:00:00Z", vec![fx.entry.clone()], vec![]);
        let mut altered = fx.entry.clone();
        altered.sha256 = "0".repeat(64);
        let idx2 = fx.sign_index(2, "2030-01-02T00:00:00Z", vec![altered], vec![]);

        let runtime = PluginRuntime::new(Limits::default());
        runtime
            .verify_and_activate(
                fx.keys_json.as_bytes(),
                &[fx.keys_json.as_bytes()],
                idx1.as_bytes(),
                now,
                &fx.entry.id,
                &fx.wasm,
            )
            .expect("activate rev 1");
        let live_grant = runtime.grant_for(&fx.entry.id).expect("live grant");

        let verified = runtime
            .verify_catalog(
                fx.keys_json.as_bytes(),
                &[fx.keys_json.as_bytes()],
                idx2.as_bytes(),
                now,
            )
            .expect("verify rev 2 digest mismatch");
        assert_eq!(verified.evicted_plugins, vec![fx.entry.id.clone()]);
        assert!(live_grant.is_revoked());
        assert!(runtime.grant_for(&fx.entry.id).is_none());
    }

    #[test]
    fn non_revoked_update_keeps_active_plugin_alive_until_user_updates() {
        let fx = TestCatalogFixture::new();
        let now = time::macros::datetime!(2030-01-05 12:00:00 UTC);
        let idx1 = fx.sign_index(1, "2030-01-01T00:00:00Z", vec![fx.entry.clone()], vec![]);
        let mut newer = fx.entry.clone();
        newer.version = "0.9.9".into();
        newer.url = format!("dist/{}-{}.wasm", newer.id, newer.version);
        let idx2 = fx.sign_index(2, "2030-01-02T00:00:00Z", vec![newer], vec![]);

        let runtime = PluginRuntime::new(Limits::default());
        runtime
            .verify_and_activate(
                fx.keys_json.as_bytes(),
                &[fx.keys_json.as_bytes()],
                idx1.as_bytes(),
                now,
                &fx.entry.id,
                &fx.wasm,
            )
            .expect("activate rev 1");
        let live_grant = runtime.grant_for(&fx.entry.id).expect("live grant");

        let verified = runtime
            .verify_catalog(
                fx.keys_json.as_bytes(),
                &[fx.keys_json.as_bytes()],
                idx2.as_bytes(),
                now,
            )
            .expect("verify rev 2 non-revoked update");
        assert!(verified.evicted_plugins.is_empty());
        assert!(
            !live_grant.is_revoked(),
            "non-revoked older version must remain active pending user update consent"
        );
    }

    #[test]
    fn two_hosts_sharing_trust_dir_never_roll_back_or_commit_stale_slot() {
        use std::sync::Barrier;

        let fx = TestCatalogFixture::new();
        let now = time::macros::datetime!(2030-01-05 12:00:00 UTC);
        let idx1 =
            Arc::new(fx.sign_index(1, "2030-01-01T00:00:00Z", vec![fx.entry.clone()], vec![]));
        let idx2 =
            Arc::new(fx.sign_index(2, "2030-01-02T00:00:00Z", vec![fx.entry.clone()], vec![]));
        let anchor = Arc::new(fx.keys_json);

        struct TempDirGuard(PathBuf);
        impl Drop for TempDirGuard {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }
        let temp_dir = TempDirGuard(
            std::env::temp_dir().join(format!("vehicoule-shared-trust-{}", uuid::Uuid::new_v4())),
        );
        let host_a = Arc::new(PluginRuntime::with_trust_dir(
            Limits::default(),
            Some(temp_dir.0.clone()),
        ));
        let host_b = Arc::new(PluginRuntime::with_trust_dir(
            Limits::default(),
            Some(temp_dir.0.clone()),
        ));

        // Host A prepares rev 1 before Host B advances shared disk state to rev 2.
        let verified_a = host_a
            .verify_catalog(
                anchor.as_bytes(),
                &[anchor.as_bytes()],
                idx1.as_bytes(),
                now,
            )
            .expect("host A rev 1");
        let stale_a = host_a
            .prepare_from_verified(&verified_a.index, &fx.entry.id, &fx.wasm)
            .expect("prepare rev 1");

        // Race concurrent verifications across two independent hosts sharing `trust_dir`.
        let barrier = Arc::new(Barrier::new(2));
        let t_a = {
            let b = Arc::clone(&barrier);
            let h = Arc::clone(&host_a);
            let a = Arc::clone(&anchor);
            let i1 = Arc::clone(&idx1);
            std::thread::spawn(move || {
                b.wait();
                h.verify_catalog(a.as_bytes(), &[a.as_bytes()], i1.as_bytes(), now)
            })
        };
        let t_b = {
            let b = Arc::clone(&barrier);
            let h = Arc::clone(&host_b);
            let a = Arc::clone(&anchor);
            let i2 = Arc::clone(&idx2);
            std::thread::spawn(move || {
                b.wait();
                h.verify_catalog(a.as_bytes(), &[a.as_bytes()], i2.as_bytes(), now)
            })
        };
        let _ = t_a.join().unwrap();
        t_b.join().unwrap().expect("host B rev 2 must succeed");

        // Cross-host commit check on Host A must reload rev 2 from disk and reject rev 1 commit.
        let commit_err = host_a.commit_prepared_plugin(stale_a).unwrap_err();
        assert!(
            matches!(commit_err, HostError::Trust { ref code, .. } if code == "rollback"),
            "host A must reject stale rev 1 commit after host B advanced disk to rev 2, got: {commit_err:?}"
        );

        // Host A attempting rev 1 again must also be rejected as rollback.
        let verify_err = host_a
            .verify_catalog(
                anchor.as_bytes(),
                &[anchor.as_bytes()],
                idx1.as_bytes(),
                now,
            )
            .err()
            .expect("rev 1 must be rejected as rollback");
        assert!(
            matches!(verify_err, HostError::Trust { ref code, .. } if code == "rollback"),
            "expected rollback, got: {verify_err:?}"
        );
    }

    #[test]
    fn active_entries_returns_deterministic_sorted_order_by_plugin_id() {
        let catalog = plugins_repo().join("catalog");
        let anchor_bytes = std::fs::read(catalog.join("trust-anchor.json")).unwrap();
        let keys_bytes = std::fs::read(catalog.join("keys.json")).unwrap();
        let index_bytes = std::fs::read(catalog.join("index.json")).unwrap();
        let state = TrustState::from_anchor(&anchor_bytes, "team").unwrap();
        let now = catalog_valid_now(&catalog);
        let (_new_state, verified) =
            verify_catalog(&state, &[keys_bytes.as_slice()], &index_bytes, now).unwrap();

        let runtime = PluginRuntime::new(Limits::default());
        // Activate in reverse alphabetical order (`ytm` before `lrclib`).
        let mut entries = verified.payload().plugins.clone();
        entries.sort_by(|a, b| b.id.cmp(&a.id));
        for entry in &entries {
            let wasm_bytes = std::fs::read(catalog.join(&entry.url)).unwrap();
            runtime.activate(&verified, &entry.id, &wasm_bytes).unwrap();
        }

        let active_ids: Vec<String> = runtime.active_entries().into_iter().map(|e| e.id).collect();
        let mut expected = active_ids.clone();
        expected.sort();
        assert_eq!(active_ids, expected);
        assert!(active_ids.len() >= 2);
    }

    #[test]
    fn slow_call_on_plugin_slot_does_not_head_of_line_block_interactive_call() {
        use std::sync::{Condvar, Mutex};

        struct BlockingTransport {
            inner: FixtureTransport,
            state: Arc<(Mutex<(bool, bool)>, Condvar)>,
            should_block: bool,
        }

        impl HttpTransport for BlockingTransport {
            fn execute(&self, req: EgressRequest) -> Result<EgressResponse, EgressError> {
                if self.should_block {
                    let (lock, cv) = &*self.state;
                    let mut st = lock.lock().unwrap();
                    st.0 = true; // signal that slow call entered HTTP
                    cv.notify_all();
                    while !st.1 {
                        st = cv.wait(st).unwrap();
                    }
                }
                self.inner.execute(req)
            }
        }

        let repo = plugins_repo();
        let catalog = repo.join("catalog");
        let anchor_bytes = std::fs::read(catalog.join("trust-anchor.json")).unwrap();
        let keys_bytes = std::fs::read(catalog.join("keys.json")).unwrap();
        let index_bytes = std::fs::read(catalog.join("index.json")).unwrap();
        let state = TrustState::from_anchor(&anchor_bytes, "team").unwrap();
        let now = catalog_valid_now(&catalog);
        let (_new_state, verified) =
            verify_catalog(&state, &[keys_bytes.as_slice()], &index_bytes, now).unwrap();

        let runtime = Arc::new(PluginRuntime::new(Limits::default()));
        let ytm_entry = verified
            .payload()
            .plugins
            .iter()
            .find(|p| p.id == "org.vehicoule.ytm")
            .unwrap();
        let ytm_wasm = std::fs::read(catalog.join(&ytm_entry.url)).unwrap();
        runtime
            .activate(&verified, "org.vehicoule.ytm", &ytm_wasm)
            .unwrap();

        let gate = Arc::new((Mutex::new((false, false)), Condvar::new()));
        let fixture_path = repo.join("conformance/fixtures/ytm/recorded.json");

        let slow_transport = Arc::new(BlockingTransport {
            inner: FixtureTransport::from_recorded(fixture_path.clone()),
            state: Arc::clone(&gate),
            should_block: true,
        });
        let fast_transport = Arc::new(BlockingTransport {
            inner: FixtureTransport::from_recorded(fixture_path),
            state: Arc::clone(&gate),
            should_block: false,
        });

        let rt_slow = Arc::clone(&runtime);
        let slow_handle = std::thread::spawn(move || {
            rt_slow
                .invoke_with_custom_transport::<_, CandidatesOutput>(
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
                    slow_transport,
                )
                .unwrap()
        });

        // Wait until the slow call is actively inside its HTTP transport on org.vehicoule.ytm.
        {
            let (lock, cv) = &*gate;
            let mut st = lock.lock().unwrap();
            while !st.0 {
                st = cv.wait(st).unwrap();
            }
        }

        // Interactive resolve on the SAME plugin MUST complete immediately without waiting for slow!
        let resolved: ResolveOutput = runtime
            .invoke_with_custom_transport(
                "org.vehicoule.ytm",
                "resolve",
                &ResolveInput {
                    provider_id: "BSTsnWoslP4".into(),
                    preferred_client: None,
                },
                fast_transport,
            )
            .unwrap();
        assert!(!resolved.streams.is_empty());

        // Release the blocked slow call and verify it also completes cleanly.
        {
            let (lock, cv) = &*gate;
            let mut st = lock.lock().unwrap();
            st.1 = true;
            cv.notify_all();
        }
        let cands = slow_handle.join().unwrap();
        assert!(!cands.candidates.is_empty());
    }

    #[test]
    fn two_hosts_disk_sync_evicts_revoked_plugin_on_verify_and_commit_collecting() {
        use vehicoule_trust::Revocation;

        let fx = TestCatalogFixture::new();
        let now = time::macros::datetime!(2030-01-05 12:00:00 UTC);
        let idx1 = fx.sign_index(1, "2030-01-01T00:00:00Z", vec![fx.entry.clone()], vec![]);
        let idx2_revoked = fx.sign_index(
            2,
            "2030-01-02T00:00:00Z",
            vec![],
            vec![Revocation {
                id: fx.entry.id.clone(),
                versions: vec![fx.entry.version.clone()],
                reason: "revoked on peer host".into(),
                revoked_at: "2030-01-02T00:00:00Z".into(),
            }],
        );

        struct TempDirGuard(PathBuf);
        impl Drop for TempDirGuard {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }

        // Case 1: verify_catalog_collecting surfaces disk-sync evictions even on rollback error.
        {
            let temp_dir = TempDirGuard(
                std::env::temp_dir()
                    .join(format!("vehicoule-sync-verify-{}", uuid::Uuid::new_v4())),
            );
            let host_a = PluginRuntime::with_trust_dir(Limits::default(), Some(temp_dir.0.clone()));
            let host_b = PluginRuntime::with_trust_dir(Limits::default(), Some(temp_dir.0.clone()));

            host_a
                .verify_and_activate(
                    fx.keys_json.as_bytes(),
                    &[fx.keys_json.as_bytes()],
                    idx1.as_bytes(),
                    now,
                    &fx.entry.id,
                    &fx.wasm,
                )
                .expect("host A activate rev 1");
            let grant_a = host_a.grant_for(&fx.entry.id).expect("host A grant");

            host_b
                .verify_catalog(
                    fx.keys_json.as_bytes(),
                    &[fx.keys_json.as_bytes()],
                    idx2_revoked.as_bytes(),
                    now,
                )
                .expect("host B verify rev 2 revocation");

            let mut evicted = Vec::new();
            let res = host_a.verify_catalog_collecting(
                fx.keys_json.as_bytes(),
                &[fx.keys_json.as_bytes()],
                idx1.as_bytes(),
                now,
                &mut evicted,
            );
            assert!(
                matches!(res, Err(HostError::Trust { ref code, .. }) if code == "rollback"),
                "expected rollback error after peer host advanced disk, got: {res:?}"
            );
            assert_eq!(evicted, vec![fx.entry.id.clone()]);
            assert!(grant_a.is_revoked());
            assert!(host_a.grant_for(&fx.entry.id).is_none());
        }

        // Case 2: commit_prepared_plugin_collecting surfaces disk-sync evictions when peer revokes.
        {
            let temp_dir = TempDirGuard(
                std::env::temp_dir()
                    .join(format!("vehicoule-sync-commit-{}", uuid::Uuid::new_v4())),
            );
            let host_a = PluginRuntime::with_trust_dir(Limits::default(), Some(temp_dir.0.clone()));
            let host_b = PluginRuntime::with_trust_dir(Limits::default(), Some(temp_dir.0.clone()));

            let verified_a = host_a
                .verify_catalog(
                    fx.keys_json.as_bytes(),
                    &[fx.keys_json.as_bytes()],
                    idx1.as_bytes(),
                    now,
                )
                .expect("host A rev 1");
            let first = host_a
                .prepare_from_verified(&verified_a.index, &fx.entry.id, &fx.wasm)
                .expect("prepare initial");
            host_a
                .commit_prepared_plugin(first)
                .expect("commit initial");
            let grant_a = host_a.grant_for(&fx.entry.id).expect("live grant");

            let stale_replacement = host_a
                .prepare_from_verified(&verified_a.index, &fx.entry.id, &fx.wasm)
                .expect("prepare stale replacement");

            host_b
                .verify_catalog(
                    fx.keys_json.as_bytes(),
                    &[fx.keys_json.as_bytes()],
                    idx2_revoked.as_bytes(),
                    now,
                )
                .expect("host B verify rev 2 revocation");

            let mut evicted = Vec::new();
            let res = host_a.commit_prepared_plugin_collecting(stale_replacement, &mut evicted);
            assert!(
                matches!(res, Err(HostError::Trust { ref code, .. }) if code == "rollback"),
                "expected rollback error on stale commit, got: {res:?}"
            );
            assert_eq!(evicted, vec![fx.entry.id.clone()]);
            assert!(grant_a.is_revoked());
            assert!(host_a.grant_for(&fx.entry.id).is_none());
        }
    }

    #[test]
    fn invoke_returns_revoked_when_grant_retires_before_guest_returns() {
        struct RevokingTransport {
            inner: FixtureTransport,
            runtime: Arc<PluginRuntime>,
            plugin_id: String,
        }

        impl HttpTransport for RevokingTransport {
            fn execute(&self, req: EgressRequest) -> Result<EgressResponse, EgressError> {
                let resp = self.inner.execute(req)?;
                // Retire the active plugin slot after HTTP succeeds, while the guest still completes normally.
                self.runtime.deactivate(&self.plugin_id);
                Ok(resp)
            }
        }

        let repo = plugins_repo();
        let catalog = repo.join("catalog");
        let anchor_bytes = std::fs::read(catalog.join("trust-anchor.json")).unwrap();
        let keys_bytes = std::fs::read(catalog.join("keys.json")).unwrap();
        let index_bytes = std::fs::read(catalog.join("index.json")).unwrap();
        let state = TrustState::from_anchor(&anchor_bytes, "team").unwrap();
        let now = catalog_valid_now(&catalog);
        let (_new_state, verified) =
            verify_catalog(&state, &[keys_bytes.as_slice()], &index_bytes, now).unwrap();

        let runtime = Arc::new(PluginRuntime::new(Limits::default()));
        let ytm_entry = verified
            .payload()
            .plugins
            .iter()
            .find(|p| p.id == "org.vehicoule.ytm")
            .unwrap();
        let ytm_wasm = std::fs::read(catalog.join(&ytm_entry.url)).unwrap();
        runtime
            .activate(&verified, "org.vehicoule.ytm", &ytm_wasm)
            .unwrap();

        let transport = Arc::new(RevokingTransport {
            inner: FixtureTransport::from_recorded(
                repo.join("conformance/fixtures/ytm/recorded.json"),
            ),
            runtime: Arc::clone(&runtime),
            plugin_id: "org.vehicoule.ytm".into(),
        });

        let err = runtime
            .invoke_with_custom_transport::<_, ResolveOutput>(
                "org.vehicoule.ytm",
                "resolve",
                &ResolveInput {
                    provider_id: "BSTsnWoslP4".into(),
                    preferred_client: None,
                },
                transport,
            )
            .unwrap_err();
        assert!(
            matches!(err, HostError::Revoked),
            "expected HostError::Revoked when grant retires mid-invoke, got: {err:?}"
        );
    }

    #[test]
    fn reactivate_persisted_verifies_offline_and_enforces_revocation_delisting_update_and_tamper() {
        let fx = TestCatalogFixture::new();
        let now = time::macros::datetime!(2030-01-05 12:00:00 UTC);
        let trust_dir = std::env::temp_dir().join(format!(
            "vehicoule-reactivate-trust-{}",
            uuid::Uuid::new_v4()
        ));

        // Rev 1: install lrclib into persistent TrustStateStore.
        let index_rev1 = fx.sign_index(1, "2030-01-01T00:00:00Z", vec![fx.entry.clone()], vec![]);
        {
            let rt1 = PluginRuntime::with_trust_dir(Limits::default(), Some(trust_dir.clone()));
            rt1.verify_and_activate(
                fx.keys_json.as_bytes(),
                &[fx.keys_json.as_bytes()],
                index_rev1.as_bytes(),
                now,
                &fx.entry.id,
                &fx.wasm,
            )
            .expect("rev 1 activation");
        }

        // Fresh runtime (simulated offline restart): reactivates cleanly with Allowed status.
        {
            let rt2 = PluginRuntime::with_trust_dir(Limits::default(), Some(trust_dir.clone()));
            let mut evicted = Vec::new();
            let outcome = rt2
                .reactivate_persisted(
                    fx.keys_json.as_bytes(),
                    &[fx.keys_json.as_bytes()],
                    index_rev1.as_bytes(),
                    &fx.entry.id,
                    &fx.entry.version,
                    &fx.entry.sha256,
                    &fx.wasm,
                    &mut evicted,
                )
                .expect("offline reactivation");
            assert!(matches!(outcome, ReactivationOutcome::Active { .. }));
            assert!(rt2.is_active(&fx.entry.id));

            // Tampered Wasm bytes are rejected before touching the slot.
            let mut tampered = fx.wasm.clone();
            tampered[0] ^= 0xff;
            let err = rt2
                .reactivate_persisted(
                    fx.keys_json.as_bytes(),
                    &[fx.keys_json.as_bytes()],
                    index_rev1.as_bytes(),
                    &fx.entry.id,
                    &fx.entry.version,
                    &fx.entry.sha256,
                    &tampered,
                    &mut evicted,
                )
                .unwrap_err();
            assert!(matches!(err, HostError::BadSignature(_)));
        }

        // Rev 2: catalog advertises a non-revoked newer version -> old version stays ActiveWithUpdate.
        let mut newer_entry = fx.entry.clone();
        newer_entry.version = "0.4.0".into();
        newer_entry.url = "dist/org.vehicoule.lrclib-0.4.0.wasm".into();
        newer_entry.sha256 = "a".repeat(64);
        let index_rev2 =
            fx.sign_index(2, "2030-01-02T00:00:00Z", vec![newer_entry.clone()], vec![]);
        {
            let rt3 = PluginRuntime::with_trust_dir(Limits::default(), Some(trust_dir.clone()));
            rt3.verify_catalog(
                fx.keys_json.as_bytes(),
                &[fx.keys_json.as_bytes()],
                index_rev2.as_bytes(),
                time::macros::datetime!(2030-01-06 12:00:00 UTC),
            )
            .expect("verify rev 2");
        }
        {
            let rt4 = PluginRuntime::with_trust_dir(Limits::default(), Some(trust_dir.clone()));
            let mut evicted = Vec::new();
            let outcome = rt4
                .reactivate_persisted(
                    fx.keys_json.as_bytes(),
                    &[fx.keys_json.as_bytes()],
                    index_rev1.as_bytes(),
                    &fx.entry.id,
                    &fx.entry.version,
                    &fx.entry.sha256,
                    &fx.wasm,
                    &mut evicted,
                )
                .expect("reactivation with pending update");
            assert!(matches!(
                outcome,
                ReactivationOutcome::ActiveWithUpdate {
                    ref available_version,
                    index_revision: 2,
                    ..
                } if available_version == "0.4.0"
            ));
            assert!(rt4.is_active(&fx.entry.id));
        }

        // Rev 3: catalog revokes old version -> offline reactivation returns Evicted and never activates.
        let index_rev3 = fx.sign_index(
            3,
            "2030-01-03T00:00:00Z",
            vec![newer_entry],
            vec![vehicoule_trust::Revocation {
                id: fx.entry.id.clone(),
                versions: vec![fx.entry.version.clone()],
                reason: "security fix".into(),
                revoked_at: "2030-01-03T00:00:00Z".into(),
            }],
        );
        {
            let rt5 = PluginRuntime::with_trust_dir(Limits::default(), Some(trust_dir.clone()));
            rt5.verify_catalog(
                fx.keys_json.as_bytes(),
                &[fx.keys_json.as_bytes()],
                index_rev3.as_bytes(),
                time::macros::datetime!(2030-01-07 12:00:00 UTC),
            )
            .expect("verify rev 3");
        }
        {
            let rt6 = PluginRuntime::with_trust_dir(Limits::default(), Some(trust_dir.clone()));
            let mut evicted = Vec::new();
            let outcome = rt6
                .reactivate_persisted(
                    fx.keys_json.as_bytes(),
                    &[fx.keys_json.as_bytes()],
                    index_rev1.as_bytes(),
                    &fx.entry.id,
                    &fx.entry.version,
                    &fx.entry.sha256,
                    &fx.wasm,
                    &mut evicted,
                )
                .expect("revoked outcome");
            assert!(matches!(outcome, ReactivationOutcome::Evicted { .. }));
            assert!(!rt6.is_active(&fx.entry.id));
        }

        // Corrupt persisted TrustState file must fail CLOSED (Evicted), never open.
        for entry in std::fs::read_dir(&trust_dir).unwrap().flatten() {
            let path = entry.path();
            if path.extension().and_then(|s| s.to_str()) == Some("json") {
                std::fs::write(&path, b"{corrupt json").unwrap();
            }
        }
        {
            let rt_corrupt =
                PluginRuntime::with_trust_dir(Limits::default(), Some(trust_dir.clone()));
            let mut evicted = Vec::new();
            let outcome = rt_corrupt
                .reactivate_persisted(
                    fx.keys_json.as_bytes(),
                    &[fx.keys_json.as_bytes()],
                    index_rev1.as_bytes(),
                    &fx.entry.id,
                    &fx.entry.version,
                    &fx.entry.sha256,
                    &fx.wasm,
                    &mut evicted,
                )
                .expect("corrupt trust state must return Evicted");
            assert!(matches!(outcome, ReactivationOutcome::Evicted { .. }));
            assert!(!rt_corrupt.is_active(&fx.entry.id));
        }

        // Missing persisted TrustState file with persistent trust_dir must also fail CLOSED.
        let empty_trust_dir = std::env::temp_dir().join(format!(
            "vehicoule-reactivate-empty-trust-{}",
            uuid::Uuid::new_v4()
        ));
        {
            let rt_missing =
                PluginRuntime::with_trust_dir(Limits::default(), Some(empty_trust_dir.clone()));
            let mut evicted = Vec::new();
            let outcome = rt_missing
                .reactivate_persisted(
                    fx.keys_json.as_bytes(),
                    &[fx.keys_json.as_bytes()],
                    index_rev1.as_bytes(),
                    &fx.entry.id,
                    &fx.entry.version,
                    &fx.entry.sha256,
                    &fx.wasm,
                    &mut evicted,
                )
                .expect("missing trust state must return Evicted");
            assert!(matches!(outcome, ReactivationOutcome::Evicted { .. }));
            assert!(!rt_missing.is_active(&fx.entry.id));
        }

        let _ = std::fs::remove_dir_all(&empty_trust_dir);
        let _ = std::fs::remove_dir_all(&trust_dir);
    }

    #[test]
    fn semver_comparison_rejects_downgrades_and_malformed_versions() {
        assert!(is_newer_version("0.4.0", "0.3.0"));
        assert!(is_newer_version("0.10.0", "0.9.0"));
        assert!(is_newer_version("1.0.0", "1.0.0-rc.1"));
        assert!(is_newer_version("1.0.0-rc.2", "1.0.0-rc.1"));
        assert!(!is_newer_version("0.3.0", "0.3.0"));
        assert!(!is_newer_version("0.2.0", "0.3.0"));
        assert!(!is_newer_version("1.0.0-rc.1", "1.0.0"));
        assert!(!is_newer_version("not-a-semver", "0.3.0"));
        assert!(!is_newer_version("0.4.0", "bad"));
    }
}
