//! Bounded disk LRU artwork cache fetched exclusively through `vehicoule-egress`.
//!
//! Provider-agnostic by design: `ArtworkCache` hardcodes zero CDN hostnames and always uses
//! the caller/plugin-supplied [`EgressClient`] + revocable [`GrantToken`].

use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use sha2::{Digest, Sha256};
use vehicoule_egress::{CallCancel, EgressClient, EgressError, EgressRequest, GrantToken, Method};

use crate::error::CoreError;
use crate::model::AccentSeed;
use crate::palette::extract_accent_from_bytes;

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

        // Hydrate existing cached files sorted by mtime so oldest files evict first.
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
            if name.ends_with(".tmp") || name.ends_with(".accent") {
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
                },
            );
        }

        let cache = Self {
            cache_dir: dir,
            max_bytes,
            max_response_bytes: DEFAULT_MAX_ARTWORK_BYTES,
            state: Mutex::new(LruState {
                entries,
                total_bytes,
                seq,
            }),
        };
        cache.evict_if_needed();
        Ok(cache)
    }

    /// Returns cached artwork immediately on hit, or fetches it strictly via `egress` on miss.
    pub async fn get_or_fetch(
        &self,
        url: &str,
        egress: &EgressClient,
        grant: &GrantToken,
        cancel: &CallCancel,
    ) -> Result<CachedArtwork, CoreError> {
        let key = url_cache_key(url);

        if let Some(hit) = self.touch_hit(&key) {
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

        let accent = extract_accent_from_bytes(&resp.body);
        let final_path = self.cache_dir.join(&key);
        let tmp_path = self.cache_dir.join(format!("{key}.{}.tmp", now_nanos()));
        std::fs::write(&tmp_path, &resp.body)?;
        std::fs::rename(&tmp_path, &final_path)?;
        write_accent_sidecar(&final_path, accent);

        let bytes_len = resp.body.len() as u64;
        {
            let mut st = self
                .state
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            st.seq += 1;
            let seq = st.seq;
            if let Some(prev) = st.entries.insert(
                key,
                CacheEntry {
                    path: final_path.clone(),
                    bytes_len,
                    last_used_seq: seq,
                    accent,
                },
            ) {
                st.total_bytes = st.total_bytes.saturating_sub(prev.bytes_len);
            }
            st.total_bytes = st.total_bytes.saturating_add(bytes_len);
        }
        self.evict_if_needed();

        Ok(CachedArtwork {
            path: final_path,
            accent,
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

    fn touch_hit(&self, key: &str) -> Option<CachedArtwork> {
        let mut st = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        st.seq += 1;
        let seq = st.seq;
        let entry = st.entries.get_mut(key)?;
        if !entry.path.exists() {
            let len = entry.bytes_len;
            st.entries.remove(key);
            st.total_bytes = st.total_bytes.saturating_sub(len);
            return None;
        }
        entry.last_used_seq = seq;
        Some(CachedArtwork {
            path: entry.path.clone(),
            accent: entry.accent,
            bytes_len: entry.bytes_len,
        })
    }

    fn evict_if_needed(&self) {
        let mut st = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        while st.total_bytes > self.max_bytes && !st.entries.is_empty() {
            let Some(oldest_key) = st
                .entries
                .iter()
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
}

fn url_cache_key(url: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(url.as_bytes());
    hex::encode(hasher.finalize())
}

fn accent_sidecar_path(path: &Path) -> PathBuf {
    let mut os = path.as_os_str().to_os_string();
    os.push(".accent");
    PathBuf::from(os)
}

fn write_accent_sidecar(path: &Path, accent: AccentSeed) {
    let payload = [
        accent.rgb[0],
        accent.rgb[1],
        accent.rgb[2],
        u8::from(accent.is_fallback),
    ];
    let _ = std::fs::write(accent_sidecar_path(path), payload);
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
    async fn fetches_via_egress_caches_with_accent_and_evicts_lru() {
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
            .get_or_fetch(&url1, &egress, &grant, &CallCancel::new())
            .await
            .unwrap();
        assert!(!first.accent.is_fallback);
        assert!(first.path.exists());

        // Second call hits disk cache (server already closed after 1 request).
        let cached = cache
            .get_or_fetch(&url1, &egress, &grant, &CallCancel::new())
            .await
            .unwrap();
        assert_eq!(cached.path, first.path);
        assert_eq!(cached.accent, first.accent);

        // Fetching a second image exceeding `cap` evicts the first entry.
        let url2 = serve_bytes_once(png2).await;
        let second = cache
            .get_or_fetch(&url2, &egress, &grant, &CallCancel::new())
            .await
            .unwrap();
        assert!(second.path.exists());
        assert!(!first.path.exists(), "LRU entry should have been evicted");

        // Disallowed non-loopback host is rejected by egress policy.
        let denied = cache
            .get_or_fetch(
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
}
