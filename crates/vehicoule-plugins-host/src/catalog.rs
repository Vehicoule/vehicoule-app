//! Policy-checked HTTP catalog fetcher for signed `keys.json`, `index.json`, and `.wasm`
//! artifacts (`docs/PLAN.md` §2, §4.1, §4.3).
//!
//! All requests go strictly through [`vehicoule_egress::EgressClient`] (HTTP/1.1, no proxies,
//! DNS pinning, public-IP-only, redirect allowlist enforcement). Zero network occurs until the
//! user explicitly opts in and configures a catalog URL.

use std::collections::BTreeMap;
use std::time::Duration;

use vehicoule_egress::{
    CallCancel, EgressClient, EgressError, EgressRequest, GrantToken, HostAllowlist, Method,
    validate_url,
};

use crate::HostError;

/// Official Vehicoule signed plugin catalog base URL (`vehicoule-plugins`).
pub const DEFAULT_CATALOG_URL: &str =
    "https://raw.githubusercontent.com/Vehicoule/vehicoule-plugins/main/catalog";

pub const MAX_CATALOG_URL_BYTES: usize = 512;
pub const MAX_KEYS_JSON_BYTES: usize = 256 * 1024;
pub const MAX_INDEX_JSON_BYTES: usize = 1024 * 1024;
pub const MAX_WASM_ARTIFACT_BYTES: usize = 16 * 1024 * 1024;

const CATALOG_METADATA_TIMEOUT: Duration = Duration::from_secs(15);
const CATALOG_WASM_TIMEOUT: Duration = Duration::from_secs(30);

/// Signed catalog documents downloaded from a configured catalog source.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FetchedCatalog {
    pub keys_json: String,
    pub index_json: String,
}

/// Validates and normalizes a user-configured HTTPS catalog base URL, returning the normalized
/// URL (without trailing slash) and an exact-host [`HostAllowlist`].
pub fn validate_catalog_url(raw: &str) -> Result<(String, HostAllowlist), HostError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > MAX_CATALOG_URL_BYTES {
        return Err(HostError::PolicyDenied(
            "catalog URL must be non-empty and at most 512 bytes".into(),
        ));
    }
    if trimmed
        .bytes()
        .any(|b| b.is_ascii_control() || b.is_ascii_whitespace())
    {
        return Err(HostError::PolicyDenied(
            "catalog URL contains whitespace or control characters".into(),
        ));
    }
    let Some(rest) = trimmed.strip_prefix("https://") else {
        return Err(HostError::PolicyDenied(
            "catalog URL must use https://".into(),
        ));
    };
    if rest.contains(['?', '#', '\\']) {
        return Err(HostError::PolicyDenied(
            "catalog URL must not contain query, fragment, or backslash".into(),
        ));
    }
    let (authority, path) = match rest.split_once('/') {
        Some((auth, path)) => (auth, path),
        None => (rest, ""),
    };
    if authority.is_empty() || authority.contains('@') || authority.contains(':') {
        return Err(HostError::PolicyDenied(
            "catalog URL must have a plain hostname without credentials or port".into(),
        ));
    }
    for segment in path.split('/').filter(|s| !s.is_empty()) {
        if segment == "." || segment == ".." {
            return Err(HostError::PolicyDenied(
                "catalog URL must not contain dot segments".into(),
            ));
        }
    }
    let host = authority.to_ascii_lowercase();
    let allowlist = HostAllowlist::parse(&[host.as_str()]).map_err(HostError::from_egress)?;
    let normalized = trimmed.trim_end_matches('/').to_owned();
    validate_url(&normalized, &allowlist).map_err(HostError::from_egress)?;
    Ok((normalized, allowlist))
}

/// Validates a relative artifact URL from a signed `index.json` entry so it can never escape
/// the configured catalog base URL or redirect to an arbitrary host.
pub fn validate_relative_artifact_url(relative: &str) -> Result<String, HostError> {
    let trimmed = relative.trim();
    if trimmed.is_empty() || trimmed.len() > 256 {
        return Err(HostError::PolicyDenied(
            "artifact URL must be non-empty and at most 256 bytes".into(),
        ));
    }
    if trimmed.starts_with('/')
        || trimmed.contains("://")
        || trimmed.contains(['\\', '?', '#'])
        || trimmed
            .bytes()
            .any(|b| b.is_ascii_control() || b.is_ascii_whitespace())
    {
        return Err(HostError::PolicyDenied(
            "artifact URL must be a clean relative path".into(),
        ));
    }
    for segment in trimmed.split('/') {
        if segment.is_empty() || segment == "." || segment == ".." {
            return Err(HostError::PolicyDenied(
                "artifact URL contains invalid path segment".into(),
            ));
        }
    }
    Ok(trimmed.to_owned())
}

/// Fetches signed catalog metadata and Wasm artifacts over `vehicoule-egress`.
#[derive(Clone)]
pub struct CatalogFetcher {
    base_url: String,
    egress: EgressClient,
}

impl CatalogFetcher {
    /// Creates a policy-enforcing fetcher scoped exclusively to `base_url`'s HTTPS host.
    pub fn new(base_url: &str) -> Result<Self, HostError> {
        let (normalized, allowlist) = validate_catalog_url(base_url)?;
        let egress = EgressClient::new(allowlist).map_err(HostError::from_egress)?;
        Ok(Self {
            base_url: normalized,
            egress,
        })
    }

    /// Creates a fetcher using a caller-supplied [`EgressClient`] (for loopback tests).
    pub fn with_egress(base_url: String, egress: EgressClient) -> Self {
        Self {
            base_url: base_url.trim_end_matches('/').to_owned(),
            egress,
        }
    }

    pub fn base_url(&self) -> &str {
        &self.base_url
    }

    /// Fetches `{base_url}/keys.json` and `{base_url}/index.json`.
    pub async fn fetch_catalog(&self, cancel: &CallCancel) -> Result<FetchedCatalog, HostError> {
        let grant = GrantToken::new();
        let keys_bytes = self
            .get_bytes(
                format!("{}/keys.json", self.base_url),
                MAX_KEYS_JSON_BYTES,
                CATALOG_METADATA_TIMEOUT,
                &grant,
                cancel,
            )
            .await?;
        let index_bytes = self
            .get_bytes(
                format!("{}/index.json", self.base_url),
                MAX_INDEX_JSON_BYTES,
                CATALOG_METADATA_TIMEOUT,
                &grant,
                cancel,
            )
            .await?;
        let keys_json = String::from_utf8(keys_bytes)
            .map_err(|_| HostError::BadSignature("keys.json is not valid UTF-8".into()))?;
        let index_json = String::from_utf8(index_bytes)
            .map_err(|_| HostError::BadSignature("index.json is not valid UTF-8".into()))?;
        Ok(FetchedCatalog {
            keys_json,
            index_json,
        })
    }

    /// Fetches `{base_url}/{relative_url}`, enforcing the signed `expected_size` cap.
    pub async fn fetch_wasm(
        &self,
        relative_url: &str,
        expected_size: u64,
        cancel: &CallCancel,
    ) -> Result<Vec<u8>, HostError> {
        let rel = validate_relative_artifact_url(relative_url)?;
        let expected = usize::try_from(expected_size)
            .ok()
            .filter(|&n| n > 0 && n <= MAX_WASM_ARTIFACT_BYTES)
            .ok_or_else(|| {
                HostError::PolicyDenied(format!(
                    "signed artifact size {expected_size} out of bounds (1..={MAX_WASM_ARTIFACT_BYTES})"
                ))
            })?;
        let grant = GrantToken::new();
        let bytes = self
            .get_bytes(
                format!("{}/{rel}", self.base_url),
                expected,
                CATALOG_WASM_TIMEOUT,
                &grant,
                cancel,
            )
            .await?;
        if bytes.len() != expected {
            return Err(HostError::BadSignature(format!(
                "artifact size mismatch: expected {expected} bytes, got {}",
                bytes.len()
            )));
        }
        Ok(bytes)
    }

    async fn get_bytes(
        &self,
        url: String,
        max_response_bytes: usize,
        timeout: Duration,
        grant: &GrantToken,
        cancel: &CallCancel,
    ) -> Result<Vec<u8>, HostError> {
        let mut headers = BTreeMap::new();
        headers.insert(
            "user-agent".into(),
            concat!("vehicoule/", env!("CARGO_PKG_VERSION")).into(),
        );
        let resp = self
            .egress
            .execute(
                EgressRequest {
                    method: Method::GET,
                    url,
                    headers,
                    body: Vec::new(),
                    max_response_bytes,
                    timeout,
                },
                grant,
                cancel,
            )
            .await
            .map_err(HostError::from_egress)?;
        if !(200..300).contains(&resp.status) {
            return Err(HostError::from_egress(EgressError::HttpStatus(resp.status)));
        }
        Ok(resp.body)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validate_catalog_url_accepts_https_and_rejects_unsafe_urls() {
        let (norm, allow) = validate_catalog_url(
            "https://raw.githubusercontent.com/Vehicoule/vehicoule-plugins/main/catalog/",
        )
        .unwrap();
        assert_eq!(norm, DEFAULT_CATALOG_URL);
        assert!(allow.matches_host("raw.githubusercontent.com"));
        assert!(!allow.matches_host("evil.example.com"));

        for bad in [
            "",
            "http://raw.githubusercontent.com/catalog",
            "https://127.0.0.1/catalog",
            "https://user:pass@raw.githubusercontent.com/catalog",
            "https://raw.githubusercontent.com:8443/catalog",
            "https://raw.githubusercontent.com/catalog?foo=bar",
            "https://raw.githubusercontent.com/catalog#frag",
            "https://raw.githubusercontent.com/a/../b",
            "https://raw.githubusercontent.com/catalog with space",
        ] {
            assert!(
                validate_catalog_url(bad).is_err(),
                "expected catalog URL to be rejected: {bad}"
            );
        }
    }

    #[test]
    fn validate_relative_artifact_url_rejects_traversal_and_absolute_urls() {
        assert_eq!(
            validate_relative_artifact_url("dist/org.vehicoule.lrclib-0.3.0.wasm").unwrap(),
            "dist/org.vehicoule.lrclib-0.3.0.wasm"
        );
        for bad in [
            "",
            "/dist/a.wasm",
            "../a.wasm",
            "dist/../a.wasm",
            "https://evil.com/a.wasm",
            "dist//a.wasm",
            "dist/./a.wasm",
            "dist/a.wasm?x=1",
            "dist\\a.wasm",
        ] {
            assert!(
                validate_relative_artifact_url(bad).is_err(),
                "expected artifact URL to be rejected: {bad}"
            );
        }
    }
}
