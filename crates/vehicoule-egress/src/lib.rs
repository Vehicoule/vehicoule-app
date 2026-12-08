//! Single policy-enforcing HTTP/1.1 egress client (DNS pinning, host allowlist,
//! revocable Range streaming) shared across plugins, playback, downloads, and artwork.

pub mod client;
pub mod policy;

pub use client::{
    CallCancel, EgressClient, EgressRangeStream, EgressRequest, EgressResponse, GrantToken,
    ResourceIdentity,
};
pub use policy::{HostAllowlist, is_public_ip, validate_url};
pub use reqwest::Method;

use thiserror::Error;

/// Typed egress errors mapped directly to contract/core error codes (never user prose).
#[derive(Debug, Clone, Error, PartialEq, Eq)]
pub enum EgressError {
    #[error("policy denied: {0}")]
    PolicyDenied(String),
    #[error("offline: {0}")]
    Offline(String),
    #[error("upstream timeout: {0}")]
    UpstreamTimeout(String),
    #[error("call deadline exceeded")]
    DeadlineExceeded,
    #[error("grant revoked")]
    Revoked,
    #[error("call cancelled")]
    Cancelled,
    #[error("too many redirects")]
    TooManyRedirects,
    #[error("response exceeded cap of {limit} bytes")]
    ResponseTooLarge { limit: usize },
    #[error("stream resource identity mismatch on reopen")]
    IdentityMismatch,
    #[error("unexpected HTTP status {0}")]
    HttpStatus(u16),
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::net::IpAddr;
    use std::time::Duration;

    use reqwest::Method;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    use super::*;
    use crate::policy::{strip_cross_origin_headers, validate_request_headers};

    #[test]
    fn allowlist_enforces_exact_and_subdomain_without_apex() {
        let list = HostAllowlist::parse(&["lrclib.net", "*.youtube.com"]).unwrap();
        assert!(list.matches_host("lrclib.net"));
        assert!(list.matches_host("LRCLIB.NET."));
        assert!(!list.matches_host("api.lrclib.net"));
        assert!(list.matches_host("music.youtube.com"));
        assert!(list.matches_host("a.b.youtube.com"));
        // Apex must be excluded for *.domain.tld
        assert!(!list.matches_host("youtube.com"));
        assert!(!list.matches_host("evil-youtube.com"));
        assert!(!list.matches_host("127.0.0.1"));

        assert!(HostAllowlist::parse(&["*"]).is_err());
        assert!(HostAllowlist::parse(&["*.com"]).is_err());
        assert!(HostAllowlist::parse(&["127.0.0.1"]).is_err());
    }

    #[test]
    fn url_validation_rejects_http_ports_credentials_and_unlisted_hosts() {
        let list = HostAllowlist::parse(&["*.youtube.com"]).unwrap();
        assert!(validate_url("https://music.youtube.com/youtubei/v1/search", &list).is_ok());
        assert!(validate_url("http://music.youtube.com/", &list).is_err());
        assert!(validate_url("https://music.youtube.com:8443/", &list).is_err());
        assert!(validate_url("https://user:pass@music.youtube.com/", &list).is_err());
        assert!(validate_url("https://youtube.com/", &list).is_err());
        assert!(validate_url("https://1.1.1.1/", &list).is_err());
    }

    #[test]
    fn public_ip_blocks_private_loopback_cgnat_and_mapped_v6() {
        let blocked = [
            "0.0.0.0",
            "10.0.0.1",
            "100.64.0.1",
            "127.0.0.1",
            "169.254.169.254",
            "172.16.0.1",
            "192.168.1.1",
            "224.0.0.1",
            "255.255.255.255",
            "::",
            "::1",
            "::ffff:127.0.0.1",
            "::ffff:10.0.0.1",
            "::ffff:169.254.169.254",
            "64:ff9b::127.0.0.1",
            "fc00::1",
            "fd12::1",
            "fe80::1",
            "ff02::1",
            "2001:db8::1",
            "2002::1",
        ];
        for s in blocked {
            let ip: IpAddr = s.parse().unwrap();
            assert!(!is_public_ip(ip), "expected {s} to be blocked");
        }

        let public = [
            "1.1.1.1",
            "8.8.8.8",
            "142.250.185.78",
            "2606:4700:4700::1111",
        ];
        for s in public {
            let ip: IpAddr = s.parse().unwrap();
            assert!(is_public_ip(ip), "expected {s} to be allowed");
        }
    }

    #[test]
    fn request_headers_and_cross_origin_stripping() {
        let mut h = BTreeMap::new();
        h.insert("Content-Type".into(), "application/json".into());
        h.insert("X-Goog-FieldMask".into(), "contents".into());
        h.insert("User-Agent".into(), "vehicoule".into());
        let mut ok = validate_request_headers(&h).unwrap();
        assert_eq!(ok.len(), 3);
        strip_cross_origin_headers(&mut ok);
        assert_eq!(ok, vec![("user-agent".into(), "vehicoule".into())]);

        let mut bad = BTreeMap::new();
        bad.insert("Authorization".into(), "Bearer secret".into());
        assert!(matches!(
            validate_request_headers(&bad),
            Err(EgressError::PolicyDenied(_))
        ));

        let mut bad_fwd = BTreeMap::new();
        bad_fwd.insert("X-Forwarded-For".into(), "1.2.3.4".into());
        assert!(matches!(
            validate_request_headers(&bad_fwd),
            Err(EgressError::PolicyDenied(_))
        ));
    }

    async fn spawn_http_once(response: &'static str) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut buf = [0u8; 2048];
                let _ = sock.read(&mut buf).await;
                let _ = sock.write_all(response.as_bytes()).await;
                let _ = sock.shutdown().await;
            }
        });
        format!("http://{addr}")
    }

    #[tokio::test]
    async fn execute_enforces_response_cap_and_filters_headers() {
        let base = spawn_http_once(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nSet-Cookie: secret=1\r\nContent-Length: 11\r\n\r\nhello world",
        )
        .await;
        let client =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let grant = GrantToken::new();
        let cancel = CallCancel::new();

        let resp = client
            .execute(
                EgressRequest {
                    method: Method::GET,
                    url: format!("{base}/ok"),
                    headers: BTreeMap::new(),
                    body: Vec::new(),
                    max_response_bytes: 64,
                    timeout: Duration::from_secs(5),
                },
                &grant,
                &cancel,
            )
            .await
            .unwrap();
        assert_eq!(resp.status, 200);
        assert_eq!(resp.body, b"hello world");
        assert!(resp.headers.contains_key("content-type"));
        assert!(!resp.headers.contains_key("set-cookie"));

        let base2 =
            spawn_http_once("HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n1234567890").await;
        let err = client
            .execute(
                EgressRequest {
                    method: Method::GET,
                    url: format!("{base2}/big"),
                    headers: BTreeMap::new(),
                    body: Vec::new(),
                    max_response_bytes: 16,
                    timeout: Duration::from_secs(5),
                },
                &grant,
                &cancel,
            )
            .await
            .unwrap_err();
        assert_eq!(err, EgressError::ResponseTooLarge { limit: 16 });
    }

    #[tokio::test]
    async fn cross_origin_307_body_replay_is_refused() {
        let target = spawn_http_once("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok").await;
        // Redirect from 127.0.0.1:<p1> to localhost:<p2> (different origin!)
        let target_localhost = target.replace("127.0.0.1", "localhost");
        let redirect_resp: &'static str = Box::leak(
            format!("HTTP/1.1 307 Temporary Redirect\r\nLocation: {target_localhost}/dest\r\nContent-Length: 0\r\n\r\n")
                .into_boxed_str(),
        );
        let origin = spawn_http_once(redirect_resp).await;
        let client =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let err = client
            .execute(
                EgressRequest {
                    method: Method::POST,
                    url: format!("{origin}/start"),
                    headers: BTreeMap::new(),
                    body: b"payload".to_vec(),
                    max_response_bytes: 64,
                    timeout: Duration::from_secs(5),
                },
                &GrantToken::new(),
                &CallCancel::new(),
            )
            .await
            .unwrap_err();
        assert!(matches!(err, EgressError::PolicyDenied(_)));
    }

    #[tokio::test]
    async fn range_stream_checks_identity_and_revocation() {
        let base = spawn_http_once(
            "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-9/10\r\nETag: \"abc\"\r\nContent-Length: 10\r\n\r\n0123456789",
        )
        .await;
        let client =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let grant = GrantToken::new();
        let mut stream = client
            .open_range(
                &format!("{base}/audio"),
                0,
                None,
                Duration::from_secs(5),
                grant.clone(),
                CallCancel::new(),
            )
            .await
            .unwrap();
        assert_eq!(stream.identity.total_len, Some(10));
        assert_eq!(stream.identity.strong_etag.as_deref(), Some("\"abc\""));

        // Revoking the grant immediately blocks reads.
        grant.retire();
        let err = stream.read_chunk(Duration::from_secs(2)).await.unwrap_err();
        assert_eq!(err, EgressError::Revoked);

        // Reopen with mismatched ETag must fail with IdentityMismatch.
        let base2 = spawn_http_once(
            "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-9/10\r\nETag: \"xyz\"\r\nContent-Length: 10\r\n\r\n0123456789",
        )
        .await;
        let mismatch = client
            .open_range(
                &format!("{base2}/audio"),
                0,
                Some(&stream.identity),
                Duration::from_secs(5),
                GrantToken::new(),
                CallCancel::new(),
            )
            .await;
        assert!(matches!(mismatch, Err(EgressError::IdentityMismatch)));

        // A 206 response whose Content-Range start does not match the requested offset must fail.
        let base3 = spawn_http_once(
            "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-9/10\r\nETag: \"abc\"\r\nContent-Length: 10\r\n\r\n0123456789",
        )
        .await;
        let bad_start = client
            .open_range(
                &format!("{base3}/audio"),
                4,
                None,
                Duration::from_secs(5),
                GrantToken::new(),
                CallCancel::new(),
            )
            .await;
        assert!(matches!(bad_start, Err(EgressError::IdentityMismatch)));
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn grant_and_cancel_waiters_never_lose_concurrent_wakeups() {
        use std::sync::Arc;
        use tokio::sync::Barrier;

        for _ in 0..500 {
            let grant = GrantToken::new();
            let cancel = CallCancel::new();
            let barrier = Arc::new(Barrier::new(3));

            let b1 = Arc::clone(&barrier);
            let g1 = grant.clone();
            let c1 = cancel.clone();
            let waiter_grant = tokio::spawn(async move {
                b1.wait().await;
                g1.revoked().await;
            });

            let b2 = Arc::clone(&barrier);
            let waiter_cancel = tokio::spawn(async move {
                b2.wait().await;
                c1.cancelled().await;
            });

            barrier.wait().await;
            grant.retire();
            cancel.cancel();

            tokio::time::timeout(Duration::from_secs(2), async {
                waiter_grant.await.unwrap();
                waiter_cancel.await.unwrap();
            })
            .await
            .expect("revoked/cancelled waiters must never lose concurrent wakeups");
        }
    }
}
