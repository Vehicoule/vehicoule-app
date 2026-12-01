//! Network egress policy: host allowlist, public-IP verification (anti-DNS-rebinding),
//! URL canonicalization, and request/response header filtering (`docs/PLAN.md` §4).

use std::collections::BTreeMap;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

use url::Url;

use crate::EgressError;

/// Allowed non-`x-` request headers (lowercase).
const ALLOWED_REQUEST_HEADERS: &[&str] = &[
    "accept",
    "accept-encoding",
    "accept-language",
    "cache-control",
    "content-type",
    "if-modified-since",
    "if-none-match",
    "origin",
    "range",
    "referer",
    "user-agent",
];

/// Headers safe to forward across a cross-origin redirect hop.
const CROSS_ORIGIN_SAFE_HEADERS: &[&str] = &["accept", "accept-language", "range", "user-agent"];

/// Response headers exposed back to Wasm plugins (`CONTRACT.md` §2 + range contract).
const EXPOSED_RESPONSE_HEADERS: &[&str] = &[
    "accept-ranges",
    "content-length",
    "content-range",
    "content-type",
    "date",
    "etag",
    "last-modified",
    "retry-after",
];

#[derive(Debug, Clone, PartialEq, Eq)]
enum HostPattern {
    Exact(String),
    WildcardSuffix(String), // stores ".example.com" (apex excluded)
}

/// Per-plugin signed host allowlist.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HostAllowlist {
    patterns: Vec<HostPattern>,
}

impl HostAllowlist {
    pub fn parse<S: AsRef<str>>(raw_patterns: &[S]) -> Result<Self, EgressError> {
        let mut patterns = Vec::with_capacity(raw_patterns.len());
        for raw in raw_patterns {
            let s = raw.as_ref().trim().to_ascii_lowercase();
            if s.is_empty() || s == "*" || s.contains('/') || s.contains(':') {
                return Err(EgressError::PolicyDenied(format!(
                    "invalid allowlist pattern: {s}"
                )));
            }
            if let Some(rest) = s.strip_prefix("*.") {
                if rest.is_empty() || !rest.contains('.') || rest.contains('*') {
                    return Err(EgressError::PolicyDenied(format!(
                        "invalid wildcard allowlist pattern: {s}"
                    )));
                }
                if rest.parse::<IpAddr>().is_ok() {
                    return Err(EgressError::PolicyDenied(format!(
                        "IP literal not allowed in allowlist: {s}"
                    )));
                }
                patterns.push(HostPattern::WildcardSuffix(format!(".{rest}")));
            } else {
                if s.contains('*') || s.starts_with('.') || s.ends_with('.') {
                    return Err(EgressError::PolicyDenied(format!(
                        "invalid exact allowlist pattern: {s}"
                    )));
                }
                if s.parse::<IpAddr>().is_ok() {
                    return Err(EgressError::PolicyDenied(format!(
                        "IP literal not allowed in allowlist: {s}"
                    )));
                }
                patterns.push(HostPattern::Exact(s));
            }
        }
        Ok(Self { patterns })
    }

    pub fn matches_host(&self, host: &str) -> bool {
        let h = host.trim_end_matches('.').to_ascii_lowercase();
        if h.is_empty() || h.parse::<IpAddr>().is_ok() {
            return false;
        }
        self.patterns.iter().any(|p| match p {
            HostPattern::Exact(exact) => h == *exact,
            HostPattern::WildcardSuffix(suffix) => {
                // Must have at least one non-empty label before the suffix (apex excluded).
                h.len() > suffix.len() && h.ends_with(suffix.as_str())
            }
        })
    }
}

/// Validates and canonicalizes an outbound HTTPS URL against `allowlist`.
/// Rejects userinfo, non-HTTPS schemes, non-443 ports, IP literals, and unlisted hosts.
pub fn validate_url(raw: &str, allowlist: &HostAllowlist) -> Result<Url, EgressError> {
    let url = Url::parse(raw)
        .map_err(|e| EgressError::PolicyDenied(format!("malformed url: {e}")))?;
    if url.scheme() != "https" {
        return Err(EgressError::PolicyDenied(format!(
            "disallowed scheme: {}",
            url.scheme()
        )));
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err(EgressError::PolicyDenied(
            "URL credentials are forbidden".into(),
        ));
    }
    if let Some(port) = url.port()
        && port != 443
    {
        return Err(EgressError::PolicyDenied(format!(
            "disallowed port: {port}"
        )));
    }
    let host = url
        .host_str()
        .ok_or_else(|| EgressError::PolicyDenied("missing URL host".into()))?;
    if !allowlist.matches_host(host) {
        return Err(EgressError::PolicyDenied(format!(
            "host not in allowlist: {host}"
        )));
    }
    Ok(url)
}

/// Returns `true` iff two URLs share the exact same scheme, host, and effective port.
pub fn same_origin(a: &Url, b: &Url) -> bool {
    a.scheme() == b.scheme()
        && a.host_str().map(str::to_ascii_lowercase) == b.host_str().map(str::to_ascii_lowercase)
        && a.port_or_known_default() == b.port_or_known_default()
}

/// Validates guest-supplied request headers against the fixed allowlist (+ `x-` custom headers).
pub fn validate_request_headers(
    headers: &BTreeMap<String, String>,
) -> Result<Vec<(String, String)>, EgressError> {
    let mut out = Vec::with_capacity(headers.len());
    for (k, v) in headers {
        let lower = k.trim().to_ascii_lowercase();
        if lower.is_empty() || lower.contains(['\r', '\n']) || v.contains(['\r', '\n']) {
            return Err(EgressError::PolicyDenied("invalid header syntax".into()));
        }
        let allowed = ALLOWED_REQUEST_HEADERS.contains(&lower.as_str())
            || (lower.starts_with("x-") && lower.len() > 2 && !lower.starts_with("x-forwarded-"));
        if !allowed {
            return Err(EgressError::PolicyDenied(format!(
                "disallowed request header: {lower}"
            )));
        }
        out.push((lower, v.clone()));
    }
    Ok(out)
}

/// Strips non-safe request headers when following a cross-origin redirect.
pub fn strip_cross_origin_headers(headers: &mut Vec<(String, String)>) {
    headers.retain(|(k, _)| CROSS_ORIGIN_SAFE_HEADERS.contains(&k.as_str()));
}

/// Filters upstream response headers down to the contract-exposed set.
pub fn filter_response_headers(headers: &reqwest::header::HeaderMap) -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    for (name, value) in headers {
        let lower = name.as_str().to_ascii_lowercase();
        if EXPOSED_RESPONSE_HEADERS.contains(&lower.as_str())
            && let Ok(v) = value.to_str()
        {
            out.insert(lower, v.to_string());
        }
    }
    out
}

/// Returns `true` iff `ip` is a globally routable public address.
/// Blocks loopback, RFC1918 private, link-local, CGNAT, multicast, broadcast,
/// unspecified, documentation, benchmarking, ULA, IPv4-mapped non-public, 6to4, and Teredo.
pub fn is_public_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_public_v4(v4),
        IpAddr::V6(v6) => is_public_v6(v6),
    }
}

fn is_public_v4(ip: Ipv4Addr) -> bool {
    let o = ip.octets();
    // 0.0.0.0/8 (unspecified / "this network")
    if o[0] == 0 {
        return false;
    }
    // 10.0.0.0/8 (private)
    if o[0] == 10 {
        return false;
    }
    // 100.64.0.0/10 (CGNAT / shared address space)
    if o[0] == 100 && (o[1] & 0xc0) == 64 {
        return false;
    }
    // 127.0.0.0/8 (loopback)
    if o[0] == 127 {
        return false;
    }
    // 169.254.0.0/16 (link-local)
    if o[0] == 169 && o[1] == 254 {
        return false;
    }
    // 172.16.0.0/12 (private)
    if o[0] == 172 && (o[1] & 0xf0) == 16 {
        return false;
    }
    // 192.0.0.0/24 (IETF protocol assignments) & 192.0.2.0/24 (TEST-NET-1)
    if o[0] == 192 && o[1] == 0 && (o[2] == 0 || o[2] == 2) {
        return false;
    }
    // 192.168.0.0/16 (private)
    if o[0] == 192 && o[1] == 168 {
        return false;
    }
    // 198.18.0.0/15 (benchmarking) & 198.51.100.0/24 (TEST-NET-2)
    if o[0] == 198 && (o[1] == 18 || o[1] == 19 || (o[1] == 51 && o[2] == 100)) {
        return false;
    }
    // 203.0.113.0/24 (TEST-NET-3)
    if o[0] == 203 && o[1] == 0 && o[2] == 113 {
        return false;
    }
    // 224.0.0.0/4 (multicast) & 240.0.0.0/4 (reserved + 255.255.255.255 broadcast)
    if o[0] >= 224 {
        return false;
    }
    true
}

fn is_public_v6(ip: Ipv6Addr) -> bool {
    if let Some(v4) = ip.to_ipv4_mapped() {
        return is_public_v4(v4);
    }
    let seg = ip.segments();
    // :: (unspecified) and ::1 (loopback)
    if ip.is_unspecified() || ip.is_loopback() {
        return false;
    }
    // ::ffff:0:0/96 already handled; also reject deprecated IPv4-compatible ::/96
    if seg[0..6] == [0, 0, 0, 0, 0, 0] {
        return false;
    }
    // 64:ff9b::/96 (NAT64 well-known prefix — check embedded IPv4)
    if seg[0] == 0x0064 && seg[1] == 0xff9b && seg[2..6] == [0, 0, 0, 0] {
        let v4 = Ipv4Addr::new(
            (seg[6] >> 8) as u8,
            seg[6] as u8,
            (seg[7] >> 8) as u8,
            seg[7] as u8,
        );
        return is_public_v4(v4);
    }
    // 100::/64 (discard-only)
    if seg[0] == 0x0100 && seg[1] == 0 && seg[2] == 0 && seg[3] == 0 {
        return false;
    }
    // 2001::/32 (Teredo), 2001:db8::/32 (documentation), 2002::/16 (6to4)
    if (seg[0] == 0x2001 && (seg[1] == 0 || seg[1] == 0x0db8)) || seg[0] == 0x2002 {
        return false;
    }
    // fc00::/7 (Unique Local Addresses)
    if (seg[0] & 0xfe00) == 0xfc00 {
        return false;
    }
    // fe80::/10 (link-local) & fec0::/10 (deprecated site-local)
    if (seg[0] & 0xffc0) == 0xfe80 || (seg[0] & 0xffc0) == 0xfec0 {
        return false;
    }
    // ff00::/8 (multicast)
    if (seg[0] & 0xff00) == 0xff00 {
        return false;
    }
    // Only allow Global Unicast range 2000::/3
    (seg[0] & 0xe000) == 0x2000
}
