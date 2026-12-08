//! HTTP/1.1 policy-enforcing egress client and revocable Range stream.

use std::collections::BTreeMap;
use std::net::SocketAddr;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use reqwest::Method;
use reqwest::dns::{Addrs, Name, Resolve, Resolving};
use reqwest::header::{HeaderName, HeaderValue};
use tokio::sync::Notify;
use url::Url;

use crate::EgressError;
use crate::policy::{
    HostAllowlist, filter_response_headers, is_public_ip, same_origin, strip_cross_origin_headers,
    validate_request_headers, validate_url,
};

const MAX_REDIRECT_HOPS: usize = 5;
const DEFAULT_CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const DEFAULT_DNS_TIMEOUT: Duration = Duration::from_secs(8);

/// Revocable token bound to a plugin activation grant (retiring a grant aborts all
/// in-flight HTTP calls and active media streams for that plugin).
#[derive(Debug, Clone, Default)]
pub struct GrantToken {
    revoked: Arc<AtomicBool>,
    notify: Arc<Notify>,
}

impl GrantToken {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn retire(&self) {
        if !self.revoked.swap(true, Ordering::SeqCst) {
            self.notify.notify_waiters();
        }
    }

    pub fn is_revoked(&self) -> bool {
        self.revoked.load(Ordering::Acquire)
    }

    pub fn same_activation(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.revoked, &other.revoked)
    }

    pub async fn revoked(&self) {
        if self.is_revoked() {
            return;
        }
        let notified = self.notify.notified();
        tokio::pin!(notified);
        notified.as_mut().enable();
        if self.revoked.load(Ordering::SeqCst) {
            return;
        }
        notified.await;
    }
}

/// Per-call cancellation token (independent of `GrantToken` so cancelling one lane
/// never retires another lane's connections).
#[derive(Debug, Clone, Default)]
pub struct CallCancel {
    cancelled: Arc<AtomicBool>,
    notify: Arc<Notify>,
}

impl CallCancel {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn cancel(&self) {
        if !self.cancelled.swap(true, Ordering::SeqCst) {
            self.notify.notify_waiters();
        }
    }

    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::Acquire)
    }

    pub async fn cancelled(&self) {
        if self.is_cancelled() {
            return;
        }
        let notified = self.notify.notified();
        tokio::pin!(notified);
        notified.as_mut().enable();
        if self.cancelled.load(Ordering::SeqCst) {
            return;
        }
        notified.await;
    }
}

/// Custom DNS resolver: resolves hostnames, rejects every non-public IP before dialing,
/// so the verified IP is the exact IP dialed with TLS/SNI unchanged.
#[derive(Debug, Clone)]
struct PolicyDnsResolver {
    dns_timeout: Duration,
    #[cfg(any(test, all(feature = "test-support", debug_assertions)))]
    allow_loopback: bool,
}

impl Resolve for PolicyDnsResolver {
    fn resolve(&self, name: Name) -> Resolving {
        let host = name.as_str().to_string();
        let timeout = self.dns_timeout;
        #[cfg(any(test, all(feature = "test-support", debug_assertions)))]
        let allow_loopback = self.allow_loopback;

        Box::pin(async move {
            let lookup = tokio::time::timeout(timeout, tokio::net::lookup_host((host.as_str(), 0)))
                .await
                .map_err(|_| {
                    Box::new(EgressError::UpstreamTimeout(format!(
                        "DNS lookup timed out for {host}"
                    ))) as Box<dyn std::error::Error + Send + Sync>
                })?
                .map_err(|e| {
                    Box::new(EgressError::UpstreamTimeout(format!(
                        "DNS lookup failed for {host}: {e}"
                    ))) as Box<dyn std::error::Error + Send + Sync>
                })?;

            let mut allowed: Vec<SocketAddr> = Vec::new();
            let mut saw_any = false;
            for addr in lookup {
                saw_any = true;
                #[cfg(any(test, all(feature = "test-support", debug_assertions)))]
                let ok = is_public_ip(addr.ip()) || (allow_loopback && addr.ip().is_loopback());
                #[cfg(not(any(test, all(feature = "test-support", debug_assertions))))]
                let ok = is_public_ip(addr.ip());
                if ok {
                    allowed.push(addr);
                }
            }
            if allowed.is_empty() {
                if saw_any {
                    return Err(Box::new(EgressError::PolicyDenied(format!(
                        "all resolved IPs for {host} were non-public"
                    )))
                        as Box<dyn std::error::Error + Send + Sync>);
                }
                return Err(Box::new(EgressError::UpstreamTimeout(format!(
                    "no DNS records for {host}"
                )))
                    as Box<dyn std::error::Error + Send + Sync>);
            }
            let iter: Addrs = Box::new(allowed.into_iter());
            Ok(iter)
        })
    }
}

/// Outbound HTTP request submitted to `EgressClient::execute`.
#[derive(Debug, Clone)]
pub struct EgressRequest {
    pub method: Method,
    pub url: String,
    pub headers: BTreeMap<String, String>,
    pub body: Vec<u8>,
    pub max_response_bytes: usize,
    pub timeout: Duration,
}

/// Bounded HTTP response returned by `EgressClient::execute`.
#[derive(Debug, Clone)]
pub struct EgressResponse {
    pub status: u16,
    pub headers: BTreeMap<String, String>,
    pub body: Vec<u8>,
    pub final_url: String,
}

/// Immutable representation identity checked across Range reopens to prevent splicing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResourceIdentity {
    pub total_len: Option<u64>,
    pub strong_etag: Option<String>,
    pub last_modified: Option<String>,
}

impl ResourceIdentity {
    pub fn from_headers(headers: &reqwest::header::HeaderMap, total_len: Option<u64>) -> Self {
        let strong_etag = headers
            .get(reqwest::header::ETAG)
            .and_then(|v| v.to_str().ok())
            .map(str::trim)
            .filter(|s| !s.is_empty() && !s.starts_with("W/") && !s.starts_with("w/"))
            .map(str::to_string);
        let last_modified = headers
            .get(reqwest::header::LAST_MODIFIED)
            .and_then(|v| v.to_str().ok())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string);
        Self {
            total_len,
            strong_etag,
            last_modified,
        }
    }

    pub fn matches(&self, other: &Self) -> bool {
        if let Some(expected) = self.total_len
            && other.total_len != Some(expected)
        {
            return false;
        }
        if let Some(expected) = &self.strong_etag
            && other.strong_etag.as_ref() != Some(expected)
        {
            return false;
        }
        if let Some(expected) = &self.last_modified
            && other.last_modified.as_ref() != Some(expected)
        {
            return false;
        }
        true
    }
}

struct RedirectRequest {
    url: Url,
    method: Method,
    headers: Vec<(String, String)>,
    body: Vec<u8>,
}

/// Single HTTP/1.1 policy-enforcing egress client.
#[derive(Clone)]
pub struct EgressClient {
    http: reqwest::Client,
    allowlist: Arc<HostAllowlist>,
    #[cfg(any(test, all(feature = "test-support", debug_assertions)))]
    allow_loopback_http: bool,
}

impl EgressClient {
    pub fn new(allowlist: HostAllowlist) -> Result<Self, EgressError> {
        let resolver = PolicyDnsResolver {
            dns_timeout: DEFAULT_DNS_TIMEOUT,
            #[cfg(any(test, all(feature = "test-support", debug_assertions)))]
            allow_loopback: false,
        };
        let http = reqwest::Client::builder()
            .http1_only()
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .connect_timeout(DEFAULT_CONNECT_TIMEOUT)
            .pool_max_idle_per_host(4)
            .dns_resolver(Arc::new(resolver))
            .build()
            .map_err(|e| EgressError::Offline(format!("egress client init failed: {e}")))?;
        Ok(Self {
            http,
            allowlist: Arc::new(allowlist),
            #[cfg(any(test, all(feature = "test-support", debug_assertions)))]
            allow_loopback_http: false,
        })
    }

    #[cfg(any(test, all(feature = "test-support", debug_assertions)))]
    pub fn new_for_loopback_tests(allowlist: HostAllowlist) -> Self {
        let resolver = PolicyDnsResolver {
            dns_timeout: DEFAULT_DNS_TIMEOUT,
            allow_loopback: true,
        };
        let http = reqwest::Client::builder()
            .http1_only()
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .connect_timeout(DEFAULT_CONNECT_TIMEOUT)
            .dns_resolver(Arc::new(resolver))
            .build()
            .expect("loopback test client");
        Self {
            http,
            allowlist: Arc::new(allowlist),
            allow_loopback_http: true,
        }
    }

    fn validate_hop_url(&self, raw: &str) -> Result<Url, EgressError> {
        #[cfg(any(test, all(feature = "test-support", debug_assertions)))]
        if self.allow_loopback_http {
            let url = Url::parse(raw)
                .map_err(|e| EgressError::PolicyDenied(format!("malformed url: {e}")))?;
            if url.scheme() == "http" && matches!(url.host_str(), Some("127.0.0.1" | "localhost")) {
                return Ok(url);
            }
        }
        validate_url(raw, &self.allowlist)
    }

    pub fn check_url(&self, raw: &str) -> Result<(), EgressError> {
        self.validate_hop_url(raw).map(|_| ())
    }

    /// Executes a bounded HTTP/1.1 request with manual per-hop redirect validation.
    pub async fn execute(
        &self,
        req: EgressRequest,
        grant: &GrantToken,
        cancel: &CallCancel,
    ) -> Result<EgressResponse, EgressError> {
        let mut redirect_req = RedirectRequest {
            url: self.validate_hop_url(&req.url)?,
            method: req.method,
            headers: validate_request_headers(&req.headers)?,
            body: req.body,
        };
        let deadline = Instant::now() + req.timeout;

        let (resp, final_url) = self
            .send_with_redirects(&mut redirect_req, deadline, grant, cancel)
            .await?;

        let status = resp.status().as_u16();
        let resp_headers = filter_response_headers(resp.headers());

        // Fast-reject if Content-Length already exceeds cap.
        if let Some(cl) = resp.content_length()
            && cl as usize > req.max_response_bytes
        {
            return Err(EgressError::ResponseTooLarge {
                limit: req.max_response_bytes,
            });
        }

        let body_bytes =
            read_bounded_body(resp, req.max_response_bytes, deadline, grant, cancel).await?;

        Ok(EgressResponse {
            status,
            headers: resp_headers,
            body: body_bytes,
            final_url: final_url.to_string(),
        })
    }

    /// Opens a revocable Range stream starting at `offset` (enforcing `ResourceIdentity`
    /// if `expected_identity` is supplied on a reconnect).
    pub async fn open_range(
        &self,
        url: &str,
        offset: u64,
        expected_identity: Option<&ResourceIdentity>,
        timeout: Duration,
        grant: GrantToken,
        cancel: CallCancel,
    ) -> Result<EgressRangeStream, EgressError> {
        let mut redirect_req = RedirectRequest {
            url: self.validate_hop_url(url)?,
            method: Method::GET,
            headers: vec![("range".to_string(), format!("bytes={offset}-"))],
            body: Vec::new(),
        };
        let deadline = Instant::now() + timeout;

        let (resp, final_url) = self
            .send_with_redirects(&mut redirect_req, deadline, &grant, &cancel)
            .await?;

        let status = resp.status().as_u16();
        if status != 200 && status != 206 {
            return Err(EgressError::HttpStatus(status));
        }

        if status == 206 {
            let Some(actual_start) = parse_range_start(resp.headers()) else {
                return Err(EgressError::IdentityMismatch);
            };
            if actual_start != offset {
                return Err(EgressError::IdentityMismatch);
            }
        }

        let total_len = parse_total_length(status, resp.headers());
        let identity = ResourceIdentity::from_headers(resp.headers(), total_len);
        if let Some(expected) = expected_identity
            && !expected.matches(&identity)
        {
            return Err(EgressError::IdentityMismatch);
        }

        Ok(EgressRangeStream {
            resp,
            final_url: final_url.to_string(),
            status,
            identity,
            grant,
            cancel,
        })
    }

    async fn send_with_redirects(
        &self,
        req: &mut RedirectRequest,
        deadline: Instant,
        grant: &GrantToken,
        cancel: &CallCancel,
    ) -> Result<(reqwest::Response, Url), EgressError> {
        for hop in 0..=MAX_REDIRECT_HOPS {
            if grant.is_revoked() {
                return Err(EgressError::Revoked);
            }
            if cancel.is_cancelled() {
                return Err(EgressError::Cancelled);
            }
            let remaining = deadline
                .checked_duration_since(Instant::now())
                .ok_or(EgressError::DeadlineExceeded)?;

            let mut builder = self.http.request(req.method.clone(), req.url.clone());
            for (k, v) in &req.headers {
                let hn = HeaderName::from_bytes(k.as_bytes())
                    .map_err(|_| EgressError::PolicyDenied(format!("invalid header name: {k}")))?;
                let hv = HeaderValue::from_str(v).map_err(|_| {
                    EgressError::PolicyDenied(format!("invalid header value for {k}"))
                })?;
                builder = builder.header(hn, hv);
            }
            if !req.body.is_empty() {
                builder = builder.body(req.body.clone());
            }

            let send_fut = builder.send();
            let resp = tokio::select! {
                biased;
                _ = grant.revoked() => return Err(EgressError::Revoked),
                _ = cancel.cancelled() => return Err(EgressError::Cancelled),
                res = tokio::time::timeout(remaining, send_fut) => {
                    match res {
                        Ok(Ok(r)) => r,
                        Ok(Err(e)) => return Err(classify_reqwest_error(e)),
                        Err(_) => return Err(EgressError::DeadlineExceeded),
                    }
                }
            };

            let status = resp.status().as_u16();
            if matches!(status, 301 | 302 | 303 | 307 | 308) {
                if hop == MAX_REDIRECT_HOPS {
                    return Err(EgressError::TooManyRedirects);
                }
                let loc = resp
                    .headers()
                    .get(reqwest::header::LOCATION)
                    .and_then(|v| v.to_str().ok())
                    .ok_or_else(|| {
                        EgressError::PolicyDenied("redirect missing Location header".into())
                    })?;
                let next_url = req
                    .url
                    .join(loc)
                    .map_err(|e| EgressError::PolicyDenied(format!("invalid redirect url: {e}")))?;
                let next_url = self.validate_hop_url(next_url.as_str())?;
                let cross_origin = !same_origin(&req.url, &next_url);

                // Refuse cross-origin 307/308 body replay (`docs/PLAN.md` §4 / `CONTRACT.md` §2).
                if cross_origin && matches!(status, 307 | 308) && !req.body.is_empty() {
                    return Err(EgressError::PolicyDenied(
                        "cross-origin 307/308 body replay refused".into(),
                    ));
                }
                if cross_origin {
                    strip_cross_origin_headers(&mut req.headers);
                }
                if status == 303
                    || (matches!(status, 301 | 302)
                        && req.method != Method::GET
                        && req.method != Method::HEAD)
                {
                    req.method = Method::GET;
                    req.body.clear();
                    req.headers.retain(|(k, _)| k != "content-type");
                }
                req.url = next_url;
                continue;
            }

            return Ok((resp, req.url.clone()));
        }
        Err(EgressError::TooManyRedirects)
    }
}

/// Revocable streaming response for `libmpv` `mpv_stream_cb`, Android Media3 `DataSource`,
/// and downloads. Guarantees post-read revocation zero-fill (`docs/PLAN.md` §4).
pub struct EgressRangeStream {
    resp: reqwest::Response,
    pub final_url: String,
    pub status: u16,
    pub identity: ResourceIdentity,
    grant: GrantToken,
    cancel: CallCancel,
}

impl EgressRangeStream {
    /// Reads the next chunk into `dst` (returning `Ok(None)` at EOF).
    /// Always checks revocation *after* the network read completes and zero-fills `dst`
    /// if the grant was retired mid-read.
    pub async fn read_chunk(&mut self, timeout: Duration) -> Result<Option<Vec<u8>>, EgressError> {
        if self.grant.is_revoked() {
            return Err(EgressError::Revoked);
        }
        if self.cancel.is_cancelled() {
            return Err(EgressError::Cancelled);
        }

        let chunk_res = tokio::select! {
            biased;
            _ = self.grant.revoked() => return Err(EgressError::Revoked),
            _ = self.cancel.cancelled() => return Err(EgressError::Cancelled),
            res = tokio::time::timeout(timeout, self.resp.chunk()) => {
                match res {
                    Ok(Ok(opt)) => opt,
                    Ok(Err(e)) => return Err(classify_reqwest_error(e)),
                    Err(_) => return Err(EgressError::UpstreamTimeout("stream chunk timed out".into())),
                }
            }
        };

        let Some(bytes) = chunk_res else {
            if self.grant.is_revoked() {
                return Err(EgressError::Revoked);
            }
            return Ok(None);
        };

        let mut out = bytes.to_vec();
        // Post-read revocation check + zero-fill (never leak bytes after grant withdrawal).
        if self.grant.is_revoked() {
            out.fill(0);
            return Err(EgressError::Revoked);
        }
        if self.cancel.is_cancelled() {
            out.fill(0);
            return Err(EgressError::Cancelled);
        }
        Ok(Some(out))
    }
}

async fn read_bounded_body(
    mut resp: reqwest::Response,
    max_bytes: usize,
    deadline: Instant,
    grant: &GrantToken,
    cancel: &CallCancel,
) -> Result<Vec<u8>, EgressError> {
    let cap_hint = resp
        .content_length()
        .map(|n| (n as usize).min(max_bytes))
        .unwrap_or(0);
    let mut out = Vec::with_capacity(cap_hint);

    loop {
        if grant.is_revoked() {
            out.fill(0);
            return Err(EgressError::Revoked);
        }
        if cancel.is_cancelled() {
            out.fill(0);
            return Err(EgressError::Cancelled);
        }
        let remaining = deadline
            .checked_duration_since(Instant::now())
            .ok_or(EgressError::DeadlineExceeded)?;

        let next = tokio::select! {
            biased;
            _ = grant.revoked() => {
                out.fill(0);
                return Err(EgressError::Revoked);
            }
            _ = cancel.cancelled() => {
                out.fill(0);
                return Err(EgressError::Cancelled);
            }
            res = tokio::time::timeout(remaining, resp.chunk()) => {
                match res {
                    Ok(Ok(opt)) => opt,
                    Ok(Err(e)) => return Err(classify_reqwest_error(e)),
                    Err(_) => return Err(EgressError::DeadlineExceeded),
                }
            }
        };

        let Some(chunk) = next else {
            break;
        };
        if out.len().saturating_add(chunk.len()) > max_bytes {
            out.fill(0);
            return Err(EgressError::ResponseTooLarge { limit: max_bytes });
        }
        out.extend_from_slice(&chunk);
    }

    if grant.is_revoked() {
        out.fill(0);
        return Err(EgressError::Revoked);
    }
    Ok(out)
}

fn parse_range_start(headers: &reqwest::header::HeaderMap) -> Option<u64> {
    let cr = headers
        .get(reqwest::header::CONTENT_RANGE)?
        .to_str()
        .ok()?
        .trim();
    let rest = cr.strip_prefix("bytes ")?;
    let (range_part, _) = rest.split_once('/')?;
    let (start_str, _) = range_part.split_once('-')?;
    start_str.trim().parse::<u64>().ok()
}

fn parse_total_length(status: u16, headers: &reqwest::header::HeaderMap) -> Option<u64> {
    if status == 206 {
        // Content-Range: bytes start-end/total
        let cr = headers.get(reqwest::header::CONTENT_RANGE)?.to_str().ok()?;
        let (_, total_str) = cr.rsplit_once('/')?;
        return total_str.trim().parse::<u64>().ok();
    }
    headers
        .get(reqwest::header::CONTENT_LENGTH)?
        .to_str()
        .ok()?
        .trim()
        .parse::<u64>()
        .ok()
}

fn classify_reqwest_error(err: reqwest::Error) -> EgressError {
    // Walk the source chain to preserve PolicyDenied / UpstreamTimeout from PolicyDnsResolver.
    let mut cur: Option<&(dyn std::error::Error + 'static)> = Some(&err);
    while let Some(e) = cur {
        if let Some(eg) = e.downcast_ref::<EgressError>() {
            return eg.clone();
        }
        cur = e.source();
    }
    if err.is_timeout() {
        EgressError::UpstreamTimeout(err.to_string())
    } else {
        EgressError::Offline(err.to_string())
    }
}
