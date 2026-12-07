//! Bounded disk LRU artwork cache fetched exclusively through `vehicoule-egress`.
//!
//! Provider-agnostic by design: `ArtworkCache` hardcodes zero CDN hostnames and always uses
//! the caller/plugin-supplied [`EgressClient`] + revocable [`GrantToken`].

use std::collections::{BTreeMap, HashMap};
use std::fs::OpenOptions;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use sha2::{Digest, Sha256};
use vehicoule_egress::{CallCancel, EgressClient, EgressError, EgressRequest, GrantToken, Method};

use crate::error::CoreError;
use crate::model::AccentSeed;
use crate::palette::decode_and_extract_accent;

/// Default maximum artwork response size (5 MiB).
pub const DEFAULT_MAX_ARTWORK_BYTES: usize = 5 * 1024 * 1024;
const DEFAULT_FETCH_TIMEOUT: Duration = Duration::from_secs(15);

/// Result returned from [`ArtworkCache::get_or_fetch`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CachedArtwork {
    pub path: PathBuf,
    pub accent: AccentSeed,
    pub bytes_len: u64,
}

#[derive(Debug, Clone)]
struct CacheEntry {
    path: PathBuf,
    bytes_len: u64,
    last_used_seq: u64,
    accent: AccentSeed,
    grant: Option<GrantToken>,
}

struct LruState {
    entries: HashMap<String, CacheEntry>,
    total_bytes: u64,
    seq: u64,
}

/// Bounded disk LRU cache for artwork + precomputed OkLab [`AccentSeed`].
pub struct ArtworkCache {
    cache_dir: PathBuf,
    max_bytes: u64,
    max_response_bytes: usize,
    state: Mutex<LruState>,
}

impl ArtworkCache {
    /// Creates or loads an LRU artwork cache rooted at `cache_dir`.
    pub fn new(cache_dir: impl AsRef<Path>, max_bytes: u64) -> Result<Self, CoreError> {
        let dir = cache_dir.as_ref().to_path_buf();
        std::fs::create_dir_all(&dir)?;

        let mut entries = HashMap::new();
        let mut total_bytes = 0u64;
        let mut seq = 0u64;

        // Hydrate existing cached files sorted by mtime so oldest files evict first,
        // and purge any leftover `.tmp` files from interrupted writes.
        let mut disk_files: Vec<(u128, String, PathBuf, u64)> = Vec::new();
        for entry in std::fs::read_dir(&dir)? {
            let entry = entry?;
            let path = entry.path();
            if !path.is_file() {
                continue;
            }
            let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            if name.ends_with(".tmp") {
                let _ = std::fs::remove_file(&path);
                continue;
            }
            if name.ends_with(".accent") {
                continue;
            }
            let meta = entry.metadata()?;
            let mtime = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| d.as_nanos())
                .unwrap_or(0);
            disk_files.push((mtime, name.to_string(), path, meta.len()));
        }
        disk_files.sort_by_key(|(mtime, _, _, _)| *mtime);

        for (_, key, path, len) in disk_files {
            seq += 1;
            let accent = read_accent_sidecar(&path).unwrap_or_else(AccentSeed::brand_fallback);
            total_bytes = total_bytes.saturating_add(len);
            entries.insert(
                key,
                CacheEntry {
                    path,
                    bytes_len: len,
                    last_used_seq: seq,
                    accent,
                    grant: None,
                },
            );
        }

        let effective_max_resp =
            DEFAULT_MAX_ARTWORK_BYTES.min(max_bytes.min(usize::MAX as u64) as usize);
        let cache = Self {
            cache_dir: dir,
            max_bytes,
            max_response_bytes: effective_max_resp,
            state: Mutex::new(LruState {
                entries,
                total_bytes,
                seq,
            }),
        };
        cache.evict_if_needed(None);
        Ok(cache)
    }

    /// Returns cached artwork immediately on hit, or fetches it strictly via `egress` on miss.
    pub async fn get_or_fetch(
        &self,
        plugin_id: &str,
        url: &str,
        egress: &EgressClient,
        grant: &GrantToken,
        cancel: &CallCancel,
    ) -> Result<CachedArtwork, CoreError> {
        egress.check_url(url)?;
        check_artwork_request(grant, cancel)?;
        let key = remote_cache_key(plugin_id, url);

        if let Some(hit) = self.touch_hit(&key, Some(grant)) {
            check_artwork_request(grant, cancel)?;
            return Ok(hit);
        }

        let resp = egress
            .execute(
                EgressRequest {
                    method: Method::GET,
                    url: url.to_string(),
                    headers: BTreeMap::new(),
                    body: Vec::new(),
                    max_response_bytes: self.max_response_bytes,
                    timeout: DEFAULT_FETCH_TIMEOUT,
                },
                grant,
                cancel,
            )
            .await?;

        if !(200..300).contains(&resp.status) {
            return Err(CoreError::Egress(EgressError::HttpStatus(resp.status)));
        }

        let bytes_len = resp.body.len() as u64;
        if bytes_len > self.max_bytes {
            return Err(CoreError::Egress(EgressError::ResponseTooLarge {
                limit: self.max_response_bytes,
            }));
        }

        let cache_dir = self.cache_dir.clone();
        let key_for_io = key.clone();
        let body = resp.body;
        let staged = tokio::task::spawn_blocking(move || {
            stage_artwork_tmp_files(&cache_dir, &key_for_io, &body)
        })
        .await
        .map_err(|e| CoreError::Io(format!("artwork write task panicked: {e}")))??;

        self.commit_staged_artwork(key, bytes_len, staged, Some((grant, cancel)))
    }

    /// Synchronous cache-hit lookup without performing any network request.
    pub fn get_cached(&self, url_or_key: &str) -> Option<CachedArtwork> {
        let key = url_cache_key(url_or_key);
        self.touch_hit(&key, None)
    }

    pub fn get_cached_for_plugin(
        &self,
        plugin_id: &str,
        url: &str,
        egress: &EgressClient,
        grant: &GrantToken,
    ) -> Option<CachedArtwork> {
        egress.check_url(url).ok()?;
        self.touch_hit(&remote_cache_key(plugin_id, url), Some(grant))
    }

    /// Validates, extracts the OkLab accent, and stores local/embedded image bytes into the
    /// bounded disk LRU cache under `key_seed`.
    pub fn store_bytes(&self, key_seed: &str, body: &[u8]) -> Result<CachedArtwork, CoreError> {
        let key = url_cache_key(key_seed);
        let bytes_len = body.len() as u64;
        if bytes_len > self.max_bytes || body.len() > self.max_response_bytes {
            return Err(CoreError::Egress(EgressError::ResponseTooLarge {
                limit: self.max_response_bytes,
            }));
        }
        let staged = stage_artwork_tmp_files(&self.cache_dir, &key, body)?;
        self.commit_staged_artwork(key, bytes_len, staged, None)
    }

    /// Publishes an image atomically. Clear any old derived accent before replacing its image.
    fn commit_staged_artwork(
        &self,
        key: String,
        bytes_len: u64,
        staged: StagedArtwork,
        authorization: Option<(&GrantToken, &CallCancel)>,
    ) -> Result<CachedArtwork, CoreError> {
        let mut st = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some((grant, cancel)) = authorization {
            check_artwork_request(grant, cancel)?;
        }
        let final_path = self.cache_dir.join(&key);
        let sidecar_path = accent_sidecar_path(&final_path);

        if let Err(err) = std::fs::remove_file(&sidecar_path)
            && err.kind() != std::io::ErrorKind::NotFound
        {
            return Err(err.into());
        }
        std::fs::rename(&staged.image_tmp, &final_path)?;
        let _ = std::fs::rename(&staged.sidecar_tmp, &sidecar_path);

        st.seq += 1;
        let seq = st.seq;
        if let Some(prev) = st.entries.insert(
            key.clone(),
            CacheEntry {
                path: final_path.clone(),
                bytes_len,
                last_used_seq: seq,
                accent: staged.accent,
                grant: authorization.map(|(grant, _)| grant.clone()),
            },
        ) {
            st.total_bytes = st.total_bytes.saturating_sub(prev.bytes_len);
        }
        st.total_bytes = st.total_bytes.saturating_add(bytes_len);
        evict_if_needed_locked(&mut st, self.max_bytes, Some(&key));

        Ok(CachedArtwork {
            path: final_path,
            accent: staged.accent,
            bytes_len,
        })
    }

    /// Returns total cached bytes currently tracked in the LRU cache.
    pub fn total_bytes(&self) -> u64 {
        self.state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .total_bytes
    }

    fn touch_hit(&self, key: &str, grant: Option<&GrantToken>) -> Option<CachedArtwork> {
        let mut st = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        st.seq += 1;
        let seq = st.seq;
        let entry = st.entries.get_mut(key)?;
        if let Some(grant) = grant
            && (grant.is_revoked()
                || !entry
                    .grant
                    .as_ref()
                    .is_some_and(|cached| cached.same_activation(grant)))
        {
            return None;
        }
        if !entry.path.exists() {
            let len = entry.bytes_len;
            st.entries.remove(key);
            st.total_bytes = st.total_bytes.saturating_sub(len);
            return None;
        }
        entry.last_used_seq = seq;
        if let Ok(file) = OpenOptions::new().write(true).open(&entry.path) {
            let _ = file.set_modified(SystemTime::now());
        }
        Some(CachedArtwork {
            path: entry.path.clone(),
            accent: entry.accent,
            bytes_len: entry.bytes_len,
        })
    }

    fn evict_if_needed(&self, keep_key: Option<&str>) {
        let mut st = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        evict_if_needed_locked(&mut st, self.max_bytes, keep_key);
    }
}

struct StagedArtwork {
    image_tmp: PathBuf,
    sidecar_tmp: PathBuf,
    accent: AccentSeed,
}

impl Drop for StagedArtwork {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.image_tmp);
        let _ = std::fs::remove_file(&self.sidecar_tmp);
    }
}

fn check_artwork_request(grant: &GrantToken, cancel: &CallCancel) -> Result<(), EgressError> {
    if grant.is_revoked() {
        return Err(EgressError::Revoked);
    }
    if cancel.is_cancelled() {
        return Err(EgressError::Cancelled);
    }
    Ok(())
}
fn evict_if_needed_locked(st: &mut LruState, max_bytes: u64, keep_key: Option<&str>) {
    while st.total_bytes > max_bytes && !st.entries.is_empty() {
        let Some(oldest_key) = st
            .entries
            .iter()
            .filter(|(k, _)| keep_key != Some(k.as_str()))
            .min_by_key(|(_, e)| e.last_used_seq)
            .map(|(k, _)| k.clone())
        else {
            break;
        };
        if let Some(removed) = st.entries.remove(&oldest_key) {
            st.total_bytes = st.total_bytes.saturating_sub(removed.bytes_len);
            let _ = std::fs::remove_file(&removed.path);
            let _ = std::fs::remove_file(accent_sidecar_path(&removed.path));
        }
    }
}

fn url_cache_key(url: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(url.as_bytes());
    hex::encode(hasher.finalize())
}

fn remote_cache_key(plugin_id: &str, url: &str) -> String {
    format!("remote-{}", url_cache_key(&format!("{plugin_id}\0{url}")))
}

fn accent_sidecar_path(path: &Path) -> PathBuf {
    let mut os = path.as_os_str().to_os_string();
    os.push(".accent");
    PathBuf::from(os)
}

fn stage_artwork_tmp_files(
    cache_dir: &Path,
    key: &str,
    body: &[u8],
) -> Result<StagedArtwork, CoreError> {
    // Validate & extract OkLab accent before touching disk so corrupt bodies are never persisted.
    let accent = decode_and_extract_accent(body)?;
    let nonce = unique_tmp_nonce();
    let image_tmp = cache_dir.join(format!("{key}.{nonce}.tmp"));
    let sidecar_tmp = cache_dir.join(format!("{key}.accent.{nonce}.tmp"));
    let payload = [
        accent.rgb[0],
        accent.rgb[1],
        accent.rgb[2],
        u8::from(accent.is_fallback),
    ];
    std::fs::write(&image_tmp, body)?;
    if let Err(err) = std::fs::write(&sidecar_tmp, payload) {
        let _ = std::fs::remove_file(&image_tmp);
        return Err(err.into());
    }
    Ok(StagedArtwork {
        image_tmp,
        sidecar_tmp,
        accent,
    })
}

fn read_accent_sidecar(path: &Path) -> Option<AccentSeed> {
    let bytes = std::fs::read(accent_sidecar_path(path)).ok()?;
    if bytes.len() != 4 {
        return None;
    }
    Some(AccentSeed {
        rgb: [bytes[0], bytes[1], bytes[2]],
        is_fallback: bytes[3] != 0,
    })
}

fn unique_tmp_nonce() -> String {
    static NEXT_NONCE: AtomicU64 = AtomicU64::new(0);
    let seq = NEXT_NONCE.fetch_add(1, Ordering::Relaxed);
    format!("{}-{}-{}", std::process::id(), now_nanos(), seq)
}

fn now_nanos() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use std::io::Cursor;

    use image::{ImageFormat, Rgb, RgbImage};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use vehicoule_egress::HostAllowlist;

    use super::*;

    fn png_bytes(rgb: [u8; 3]) -> Vec<u8> {
        let img = RgbImage::from_pixel(32, 32, Rgb(rgb));
        let mut buf = Cursor::new(Vec::new());
        img.write_to(&mut buf, ImageFormat::Png).unwrap();
        buf.into_inner()
    }

    async fn serve_bytes_once(body: Vec<u8>) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut req = [0u8; 1024];
                let _ = sock.read(&mut req).await;
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: {}\r\n\r\n",
                    body.len()
                );
                let _ = sock.write_all(header.as_bytes()).await;
                let _ = sock.write_all(&body).await;
                let _ = sock.shutdown().await;
            }
        });
        format!("http://{addr}/art.png")
    }

    #[tokio::test]
    async fn fetches_via_egress_caches_with_accent_evicts_lru_and_rejects_corrupt_body() {
        let dir = std::env::temp_dir().join(format!("vehicoule-art-test-{}", now_nanos()));
        let png1 = png_bytes([200, 40, 60]);
        let png2 = png_bytes([40, 180, 90]);
        let cap = (png1.len() + 16) as u64;

        let cache = ArtworkCache::new(&dir, cap).unwrap();
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let grant = GrantToken::new();

        let url1 = serve_bytes_once(png1.clone()).await;
        let first = cache
            .get_or_fetch(
                "org.vehicoule.test",
                &url1,
                &egress,
                &grant,
                &CallCancel::new(),
            )
            .await
            .unwrap();
        assert!(!first.accent.is_fallback);
        assert!(first.path.exists());

        // Second call hits disk cache (server already closed after 1 request).
        let cached = cache
            .get_or_fetch(
                "org.vehicoule.test",
                &url1,
                &egress,
                &grant,
                &CallCancel::new(),
            )
            .await
            .unwrap();
        assert_eq!(cached.path, first.path);
        assert_eq!(cached.accent, first.accent);

        // Corrupt HTTP 200 body must be rejected and not cached.
        let bad_url = serve_bytes_once(b"<html>not an image</html>".to_vec()).await;
        let bad_err = cache
            .get_or_fetch(
                "org.vehicoule.test",
                &bad_url,
                &egress,
                &grant,
                &CallCancel::new(),
            )
            .await
            .unwrap_err();
        assert!(matches!(bad_err, CoreError::InvalidInput(_)));

        // Fetching a second image exceeding `cap` evicts the first entry.
        let url2 = serve_bytes_once(png2).await;
        let second = cache
            .get_or_fetch(
                "org.vehicoule.test",
                &url2,
                &egress,
                &grant,
                &CallCancel::new(),
            )
            .await
            .unwrap();
        assert!(second.path.exists());
        assert!(!first.path.exists(), "LRU entry should have been evicted");

        // Disallowed non-loopback host is rejected by egress policy.
        let denied = cache
            .get_or_fetch(
                "org.vehicoule.test",
                "https://unlisted.example.org/cover.png",
                &egress,
                &grant,
                &CallCancel::new(),
            )
            .await
            .unwrap_err();
        assert!(matches!(
            denied,
            CoreError::Egress(EgressError::PolicyDenied(_))
        ));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn artwork_rejects_payload_exceeding_max_cap() {
        let dir = std::env::temp_dir().join(format!("vehicoule-art-cap-{}", now_nanos()));
        // Cap the cache to 128 bytes so a normal PNG exceeds `max_response_bytes`.
        let cache = ArtworkCache::new(&dir, 128).unwrap();
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let grant = GrantToken::new();

        let oversized = vec![0x89u8; 512];
        let url = serve_bytes_once(oversized).await;
        let err = cache
            .get_or_fetch(
                "org.vehicoule.test",
                &url,
                &egress,
                &grant,
                &CallCancel::new(),
            )
            .await
            .unwrap_err();
        assert!(matches!(
            err,
            CoreError::Egress(EgressError::ResponseTooLarge { .. })
        ));
        assert_eq!(cache.total_bytes(), 0);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn artwork_honors_revoked_grant_and_cancelled_call() {
        let dir = std::env::temp_dir().join(format!("vehicoule-art-revoke-{}", now_nanos()));
        let cache = ArtworkCache::new(&dir, 1024 * 1024).unwrap();
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());

        let revoked_grant = GrantToken::new();
        revoked_grant.retire();
        let url1 = serve_bytes_once(png_bytes([180, 60, 80])).await;
        let err1 = cache
            .get_or_fetch(
                "org.vehicoule.test",
                &url1,
                &egress,
                &revoked_grant,
                &CallCancel::new(),
            )
            .await
            .unwrap_err();
        assert!(matches!(err1, CoreError::Egress(EgressError::Revoked)));

        let active_grant = GrantToken::new();
        let cancelled = CallCancel::new();
        cancelled.cancel();
        let url2 = serve_bytes_once(png_bytes([60, 180, 80])).await;
        let err2 = cache
            .get_or_fetch(
                "org.vehicoule.test",
                &url2,
                &egress,
                &active_grant,
                &cancelled,
            )
            .await
            .unwrap_err();
        assert!(matches!(err2, CoreError::Egress(EgressError::Cancelled)));
        assert_eq!(cache.total_bytes(), 0);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn store_bytes_caches_locally_evicts_lru_and_rejects_corrupt_bytes() {
        struct TempDir(PathBuf);
        impl Drop for TempDir {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }

        let dir = TempDir(
            std::env::temp_dir().join(format!("vehicoule-art-local-{}", unique_tmp_nonce())),
        );
        let img1 = png_bytes([220, 40, 60]);
        let img2 = png_bytes([40, 140, 220]);
        let cache = ArtworkCache::new(&dir.0, (img1.len() + 32) as u64).unwrap();

        assert!(cache.get_cached("local://a").is_none());
        assert!(cache.store_bytes("local://bad", b"not-an-image").is_err());
        assert_eq!(cache.total_bytes(), 0);

        let first = cache.store_bytes("local://a", &img1).unwrap();
        assert!(!first.accent.is_fallback);
        assert_eq!(cache.get_cached("local://a").unwrap().path, first.path);

        let second = cache.store_bytes("local://b", &img2).unwrap();
        assert!(second.path.exists());
        assert!(!first.path.exists(), "LRU entry should have been evicted");
        assert!(cache.get_cached("local://a").is_none());
    }
}
