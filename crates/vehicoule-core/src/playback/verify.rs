//! Acoustic verification orchestration bridging [`crate::AudioFingerprint`],
//! [`AudioExcerptDecoder`], catalog preview egress streams, and [`super::StreamUrlCache`].

use std::sync::Arc;
use std::time::Duration;

use tokio::sync::OnceCell;
use vehicoule_contract::TrackCandidate;
use vehicoule_egress::{CallCancel, EgressError, GrantToken};

use super::resolver::{ensure_active, resolve_with_cache};
use super::{AudioVerifier, PlaybackSource};
use crate::error::CoreError;
use crate::fingerprint::{AudioFingerprint, DecodedAudioExcerpt, FingerprintConfig};
use crate::gateway::BoxFuture;
use crate::matcher::AudioVerificationOutcome;
use crate::model::{MediaItem, RefRole};

/// Cached reference fingerprint extracted once per `resolve_item` session and reused across
/// multiple verification candidates.
pub(crate) type ReferenceFingerprintCache =
    Arc<OnceCell<Option<(AudioFingerprint, Option<u64>, Option<GrantToken>)>>>;

/// Platform boundary for decoding a policy-enforced [`PlaybackSource`] into 8 kHz mono PCM.
///
/// Desktop uses `MpvAudioDecoder` (`vehicoule-playback-desktop`, supporting Opus, AAC, MP3, FLAC,
/// Vorbis, and WAV over hardened `vehicoule://` `mpv_stream_cb`).
pub trait AudioExcerptDecoder: Send + Sync {
    fn decode_8khz_mono(
        &self,
        source: PlaybackSource,
        max_duration: Duration,
        cancel: CallCancel,
    ) -> BoxFuture<'static, Result<DecodedAudioExcerpt, CoreError>>;
}

/// Builds a production [`AudioVerifier`] backed by `decoder` and pure-Rust [`AudioFingerprint`].
///
/// Reference audio is resolved from any `RefRole::Catalog` ref carrying `"previewUrl"` /
/// `"preview_url"` in `extra_json`, fetched strictly through that catalog plugin's allowlisted
/// `EgressClient` and `GrantToken`, and extracted once per resolution session.
///
/// When no reference excerpt exists, returns [`AudioVerificationOutcome::Unavailable`] without
/// resolving the candidate. Candidate streams populate [`super::StreamUrlCache`] so accepted
/// candidates play on cache hit without a duplicate plugin `resolve` call.
pub fn build_acoustic_audio_verifier(
    decoder: Arc<dyn AudioExcerptDecoder>,
    config: FingerprintConfig,
) -> AudioVerifier {
    let config = Arc::new(config);
    AudioVerifier::with_context(move |req| {
        let task = VerificationTask {
            decoder: Arc::clone(&decoder),
            config: Arc::clone(&config),
            item: req.item.clone(),
            plugin_id: req.plugin_id.to_string(),
            candidate: req.candidate.clone(),
            candidate_grant: req.candidate_grant.clone(),
            store: req.store.clone(),
            gateway: Arc::clone(req.gateway),
            stream_cache: req.stream_cache.clone(),
            ref_cache: Arc::clone(&req.reference_cache),
            cancel: req.cancel.clone(),
        };
        Box::pin(task.run())
    })
}

struct VerificationTask {
    decoder: Arc<dyn AudioExcerptDecoder>,
    config: Arc<FingerprintConfig>,
    item: MediaItem,
    plugin_id: String,
    candidate: TrackCandidate,
    candidate_grant: GrantToken,
    store: crate::db::LibraryStore,
    gateway: Arc<dyn crate::gateway::ProviderGateway>,
    stream_cache: super::StreamUrlCache,
    ref_cache: ReferenceFingerprintCache,
    cancel: CallCancel,
}

impl VerificationTask {
    async fn run(self) -> Result<AudioVerificationOutcome, CoreError> {
        ensure_active(&self.cancel, &self.candidate_grant)?;

        // Extract reference fingerprint once per resolution session and reuse across candidates.
        let ref_entry = self
            .ref_cache
            .get_or_try_init(|| async {
                let Some((ref_source, ref_grant)) =
                    resolve_catalog_preview_source(&self.store, &self.gateway, &self.item).await
                else {
                    return Ok::<_, CoreError>(None);
                };
                let Some(decoded) = unwrap_or_soft_fail(
                    self.decoder
                        .decode_8khz_mono(
                            ref_source,
                            self.config.reference_decode_cap,
                            self.cancel.clone(),
                        )
                        .await,
                )?
                else {
                    return Ok(None);
                };
                ensure_active(&self.cancel, &ref_grant)?;
                let total_ms = decoded.total_duration_ms;
                let fp = tokio::task::spawn_blocking(move || {
                    AudioFingerprint::extract(&decoded.samples_8khz)
                })
                .await
                .ok()
                .flatten();
                Ok(fp.map(|fp| (fp, total_ms, Some(ref_grant))))
            })
            .await?;

        let Some((ref_fp, ref_decoded_ms, ref_grant)) = ref_entry else {
            return Ok(AudioVerificationOutcome::Unavailable);
        };
        if ref_grant.as_ref().is_some_and(GrantToken::is_revoked) {
            return Err(CoreError::Revoked);
        }

        let Some(cand_target) = unwrap_or_soft_fail(
            resolve_with_cache(
                &self.gateway,
                &self.stream_cache,
                &self.plugin_id,
                &self.candidate.provider_id,
                self.cancel.clone(),
            )
            .await,
        )?
        else {
            return Ok(AudioVerificationOutcome::Unavailable);
        };

        if let super::resolver::ResolvedTarget::Remote { grant, .. } = &cand_target
            && (self.candidate_grant.is_revoked() || !self.candidate_grant.same_activation(grant))
        {
            return Err(CoreError::Revoked);
        }

        let Some(cand_decoded) = unwrap_or_soft_fail(
            self.decoder
                .decode_8khz_mono(
                    cand_target.into_playback_source(),
                    self.config.candidate_decode_cap,
                    self.cancel.clone(),
                )
                .await,
        )?
        else {
            return Ok(AudioVerificationOutcome::Unavailable);
        };

        ensure_active(&self.cancel, &self.candidate_grant)?;
        if ref_grant.as_ref().is_some_and(GrantToken::is_revoked) {
            return Err(CoreError::Revoked);
        }

        let ref_duration_ms = self.item.duration_ms.or(*ref_decoded_ms).unwrap_or(0);
        let cand_duration_ms = self
            .candidate
            .duration_ms
            .or(cand_decoded.total_duration_ms)
            .unwrap_or(0);
        let mut effective_cfg = (*self.config).clone();
        if is_official_clip(&self.candidate) {
            // Official music videos may include cinematic intros/outros (`CONTRACT.md` §5).
            effective_cfg.max_duration_residual_ms = None;
        }

        let ref_fp = ref_fp.clone();
        let verdict = tokio::task::spawn_blocking(move || {
            ref_fp.compare_candidate_pcm(
                &cand_decoded.samples_8khz,
                ref_duration_ms,
                cand_duration_ms,
                &effective_cfg,
            )
        })
        .await
        .unwrap_or(AudioVerificationOutcome::Unavailable);

        Ok(verdict)
    }
}

/// Propagates hard security/cancellation aborts while degrading transient decode/network errors
/// to `None` (`AudioVerificationOutcome::Unavailable`).
fn unwrap_or_soft_fail<T>(res: Result<T, CoreError>) -> Result<Option<T>, CoreError> {
    match res {
        Ok(v) => Ok(Some(v)),
        Err(
            err @ (CoreError::Revoked
            | CoreError::Egress(EgressError::Revoked | EgressError::Cancelled)),
        ) => Err(err),
        Err(_) => Ok(None),
    }
}

fn is_official_clip(candidate: &TrackCandidate) -> bool {
    candidate.edition_hints.music_video == Some(true)
        || candidate
            .edition_hints
            .labels
            .iter()
            .any(|l| l.eq_ignore_ascii_case("official_clip"))
}

async fn resolve_catalog_preview_source(
    store: &crate::db::LibraryStore,
    gateway: &Arc<dyn crate::gateway::ProviderGateway>,
    item: &MediaItem,
) -> Option<(PlaybackSource, GrantToken)> {
    let store_clone = store.clone();
    let media_id = item.id.clone();
    let refs = tokio::task::spawn_blocking(move || store_clone.refs_for_media(&media_id))
        .await
        .ok()?
        .ok()?;

    for pref in refs.iter().filter(|r| r.role == RefRole::Catalog) {
        let Some(extra) = pref.extra_json.as_deref() else {
            continue;
        };
        let Some(preview_url) = extract_preview_url(extra) else {
            continue;
        };
        let Some((egress, grant)) = gateway.egress_for(&pref.plugin_id) else {
            continue;
        };
        if grant.is_revoked() || egress.check_url(&preview_url).is_err() {
            continue;
        }
        return Some((
            PlaybackSource::RemoteStream {
                plugin_id: pref.plugin_id.clone(),
                url: preview_url,
                egress,
                grant: grant.clone(),
                mime: "audio/mpeg".into(),
                content_length: None,
            },
            grant,
        ));
    }

    None
}

fn extract_preview_url(extra_json: &str) -> Option<String> {
    let val: serde_json::Value = serde_json::from_str(extra_json).ok()?;
    ["previewUrl", "preview_url"]
        .into_iter()
        .filter_map(|key| val.get(key).and_then(|v| v.as_str()).map(str::trim))
        .find(|url| !url.is_empty())
        .map(str::to_string)
}

/// Pure-Rust WAV [`AudioExcerptDecoder`] for unit/integration tests.
#[cfg(test)]
#[derive(Debug, Default, Clone, Copy)]
pub(crate) struct WavAudioExcerptDecoder;

#[cfg(test)]
impl AudioExcerptDecoder for WavAudioExcerptDecoder {
    fn decode_8khz_mono(
        &self,
        source: PlaybackSource,
        max_duration: Duration,
        cancel: CallCancel,
    ) -> BoxFuture<'static, Result<DecodedAudioExcerpt, CoreError>> {
        use crate::fingerprint::decode_wav_to_mono_8khz;

        const MAX_WAV_FETCH_BYTES: usize = 24 * 1024 * 1024;
        const STREAM_TIMEOUT: Duration = Duration::from_secs(15);

        Box::pin(async move {
            let raw_bytes = match source {
                PlaybackSource::LocalFile { path, allowed_root } => {
                    let roots: Vec<std::path::PathBuf> = allowed_root.into_iter().collect();
                    tokio::task::spawn_blocking(move || -> Result<Vec<u8>, CoreError> {
                        let (canon, _) =
                            super::resolver::resolve_authorized_local_path(&path, &roots)
                                .ok_or_else(|| {
                                    CoreError::Playback("local audio file not found".into())
                                })??;
                        let meta = std::fs::metadata(&canon)?;
                        if meta.len() as usize > MAX_WAV_FETCH_BYTES {
                            return Err(CoreError::Playback(
                                "local WAV exceeds verification byte cap".into(),
                            ));
                        }
                        Ok(std::fs::read(&canon)?)
                    })
                    .await
                    .map_err(|e| CoreError::Io(format!("wav read task panicked: {e}")))??
                }
                PlaybackSource::RemoteStream {
                    url, egress, grant, ..
                } => {
                    if grant.is_revoked() {
                        return Err(CoreError::Revoked);
                    }
                    let mut stream = egress
                        .open_range(&url, 0, None, STREAM_TIMEOUT, grant.clone(), cancel.clone())
                        .await?;
                    let mut out = Vec::new();
                    while let Some(chunk) = stream.read_chunk(STREAM_TIMEOUT).await? {
                        if grant.is_revoked() {
                            out.fill(0);
                            return Err(CoreError::Revoked);
                        }
                        if cancel.is_cancelled() {
                            out.fill(0);
                            return Err(CoreError::Egress(EgressError::Cancelled));
                        }
                        let remaining = MAX_WAV_FETCH_BYTES.saturating_sub(out.len());
                        if remaining == 0 {
                            break;
                        }
                        let take = chunk.len().min(remaining);
                        out.extend_from_slice(&chunk[..take]);
                        if take < chunk.len() {
                            break;
                        }
                    }
                    out
                }
            };
            if cancel.is_cancelled() {
                return Err(CoreError::Egress(EgressError::Cancelled));
            }
            tokio::task::spawn_blocking(move || {
                decode_wav_to_mono_8khz(&raw_bytes, Some(max_duration))
            })
            .await
            .map_err(|e| CoreError::Io(format!("wav decode task panicked: {e}")))?
        })
    }
}

/// Ensures `AudioVerificationRequest` carries a fresh reference cache per resolution session.
pub(crate) fn new_reference_cache() -> ReferenceFingerprintCache {
    Arc::new(OnceCell::new())
}

#[cfg(test)]
mod tests {
    use super::extract_preview_url;

    #[test]
    fn extract_preview_url_prefers_canonical_camel_case_and_falls_back_when_empty() {
        assert_eq!(
            extract_preview_url(
                r#"{"preview_url":"https://old.example/a.mp3","previewUrl":" https://new.example/b.mp3 "}"#
            )
            .as_deref(),
            Some("https://new.example/b.mp3")
        );
        assert_eq!(
            extract_preview_url(
                r#"{"previewUrl":"   ","preview_url":"https://legacy.example/c.mp3"}"#
            )
            .as_deref(),
            Some("https://legacy.example/c.mp3")
        );
        assert_eq!(
            extract_preview_url(
                r#"{"previewUrl":null,"preview_url":"https://legacy.example/d.mp3"}"#
            )
            .as_deref(),
            Some("https://legacy.example/d.mp3")
        );
        assert_eq!(extract_preview_url(r#"{"previewUrl":"   "}"#), None);
    }
}
