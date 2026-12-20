//! Playback source resolution, bounded [`StreamUrlCache`], authorized local file checks,
//! multi-source candidate matching, and acoustic verification routing.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use vehicoule_contract::{CandidatesInput, ResolveInput, Stream, TrackCandidate};
use vehicoule_egress::{CallCancel, EgressClient, EgressError, GrantToken};

use super::verify::{ReferenceFingerprintCache, new_reference_cache};
use super::{AudioVerificationRequest, AudioVerifier, PlaybackSource, now_epoch_ms};
use crate::db::LibraryStore;
use crate::error::CoreError;
use crate::gateway::ProviderGateway;
use crate::matcher::{
    AudioVerificationOutcome, MatchDecision, MatchTarget, apply_audio_verification, rank_candidates,
};
use crate::model::{MediaItem, ProviderRef, RefRole};

const EXPIRY_SAFETY_MARGIN_MS: i64 = 60_000;
const DEFAULT_STREAM_TTL_MS: i64 = 15 * 60 * 1_000;
const MAX_CACHED_STREAMS: usize = 256;
const MAX_WEB_RECOVERY_CANDIDATES: usize = 3;

#[derive(Debug, Clone)]
struct CachedStreamEntry {
    stream: Stream,
    grant: GrantToken,
    expires_at_ms: i64,
    cached_at_ms: i64,
}

/// Bounded thread-safe stream URL cache honoring `Stream.expires_at` with a 60 s safety margin.
#[derive(Clone, Default)]
pub struct StreamUrlCache {
    inner: Arc<Mutex<HashMap<(String, String), CachedStreamEntry>>>,
}

impl StreamUrlCache {
    pub fn new() -> Self {
        Self::default()
    }

    /// Inserts the best playable stream for `(plugin_id, provider_id)`, computing expiry from
    /// that selected stream and pruning expired or excess entries.
    pub fn insert(
        &self,
        plugin_id: String,
        provider_id: String,
        streams: Vec<Stream>,
        now_ms: i64,
        grant: GrantToken,
    ) {
        let Some(best) = pick_best_stream(streams, now_ms) else {
            return;
        };
        self.insert_selected(plugin_id, provider_id, best, now_ms, grant);
    }

    fn insert_selected(
        &self,
        plugin_id: String,
        provider_id: String,
        best: Stream,
        now_ms: i64,
        grant: GrantToken,
    ) {
        let expires_at_ms = stream_expiry_ms(&best, now_ms);
        let mut map = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if grant.is_revoked() {
            return;
        }
        map.retain(|_, v| {
            !v.grant.is_revoked()
                && now_ms.saturating_add(EXPIRY_SAFETY_MARGIN_MS) < v.expires_at_ms
        });
        if map.len() >= MAX_CACHED_STREAMS
            && let Some(oldest_key) = map
                .iter()
                .min_by_key(|(_, v)| v.cached_at_ms)
                .map(|(k, _)| k.clone())
        {
            map.remove(&oldest_key);
        }
        map.insert(
            (plugin_id, provider_id),
            CachedStreamEntry {
                stream: best,
                grant,
                expires_at_ms,
                cached_at_ms: now_ms,
            },
        );
    }

    /// Returns the cached [`Stream`] if it has at least `EXPIRY_SAFETY_MARGIN_MS` remaining.
    fn get_valid_entry(
        &self,
        plugin_id: &str,
        provider_id: &str,
        now_ms: i64,
    ) -> Option<CachedStreamEntry> {
        let mut map = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let key = (plugin_id.to_string(), provider_id.to_string());
        let entry = map.get(&key)?;
        if entry.grant.is_revoked()
            || now_ms.saturating_add(EXPIRY_SAFETY_MARGIN_MS) >= entry.expires_at_ms
        {
            map.remove(&key);
            return None;
        }
        Some(entry.clone())
    }

    pub fn get_valid(&self, plugin_id: &str, provider_id: &str, now_ms: i64) -> Option<Stream> {
        self.get_valid_entry(plugin_id, provider_id, now_ms)
            .map(|entry| entry.stream)
    }

    /// Returns `true` if a non-expired stream is currently cached for `(plugin_id, provider_id)`.
    pub fn contains_valid(&self, plugin_id: &str, provider_id: &str, now_ms: i64) -> bool {
        self.get_valid(plugin_id, provider_id, now_ms).is_some()
    }

    /// Evicts a single cached stream entry (e.g. after HTTP 403/410 playback error).
    pub fn invalidate_item(&self, plugin_id: &str, provider_id: &str) {
        let mut map = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        map.remove(&(plugin_id.to_string(), provider_id.to_string()));
    }

    /// Evicts all cached stream entries belonging to a deactivated plugin.
    pub fn invalidate_plugin(&self, plugin_id: &str) {
        let mut map = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        map.retain(|(pid, _), _| pid != plugin_id);
    }

    /// Evicts only cached stream entries belonging to `plugin_id` whose grant is already revoked,
    /// preserving entries created by a newly committed replacement activation.
    pub fn invalidate_revoked_plugin(&self, plugin_id: &str) -> bool {
        let mut map = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let before = map.len();
        map.retain(|(pid, _), entry| pid != plugin_id || !entry.grant.is_revoked());
        map.len() != before
    }
}

pub(crate) enum ResolvedTarget {
    LocalFile {
        path: PathBuf,
        allowed_root: Option<PathBuf>,
    },
    Remote {
        plugin_id: String,
        provider_id: String,
        stream: Stream,
        egress: EgressClient,
        grant: GrantToken,
        matched_ref: Option<Box<ProviderRef>>,
    },
}

impl ResolvedTarget {
    pub(crate) fn into_playback_source(self) -> PlaybackSource {
        match self {
            Self::LocalFile { path, allowed_root } => {
                PlaybackSource::LocalFile { path, allowed_root }
            }
            Self::Remote {
                plugin_id,
                stream,
                egress,
                grant,
                ..
            } => PlaybackSource::RemoteStream {
                plugin_id,
                url: stream.url,
                egress,
                grant,
                mime: stream.mime,
                content_length: stream.content_length,
            },
        }
    }
}

pub(crate) struct ResolveContext {
    pub(crate) store: LibraryStore,
    pub(crate) gateway: Arc<dyn ProviderGateway>,
    pub(crate) stream_cache: StreamUrlCache,
    pub(crate) allowed_local_roots: Vec<PathBuf>,
    pub(crate) audio_verifier: Option<AudioVerifier>,
}

pub(crate) fn resolve_authorized_local_path(
    path: &Path,
    roots: &[PathBuf],
) -> Option<Result<(PathBuf, Option<PathBuf>), CoreError>> {
    let canon = std::fs::canonicalize(path).ok()?;
    if !canon.is_file() {
        return None;
    }
    if let Some(matching_root) = roots.iter().find(|r| {
        std::fs::canonicalize(r)
            .map(|cr| canon.starts_with(&cr))
            .unwrap_or(false)
    }) {
        Some(Ok((canon, Some(matching_root.clone()))))
    } else {
        Some(Err(CoreError::Playback(
            "local file outside authorized roots".into(),
        )))
    }
}

pub(crate) async fn resolve_item(
    ctx: &ResolveContext,
    item: &MediaItem,
    cancel: CallCancel,
) -> Result<ResolvedTarget, CoreError> {
    // 1. Load attached provider refs + completed offline downloads and probe local files off the
    // async worker thread. Uses `downloads` directly as single source of truth for offline files.
    let store_clone = ctx.store.clone();
    let media_id = item.id.clone();
    let roots = ctx.allowed_local_roots.clone();
    let (refs, local_match) = tokio::task::spawn_blocking(move || -> Result<_, CoreError> {
        let refs = store_clone.refs_for_media(&media_id)?;
        let downloads = store_clone.completed_downloads_for_media(&media_id)?;

        let mut local_found: Option<Result<(PathBuf, Option<PathBuf>), CoreError>> = None;
        for dl in &downloads {
            let path = PathBuf::from(&dl.local_path);
            match resolve_authorized_local_path(&path, &roots) {
                Some(Ok((canon, root))) => {
                    if crate::downloads::is_part_file_name(&path) || dl.downloaded_bytes == 0 {
                        continue;
                    }
                    let Ok(meta) = std::fs::symlink_metadata(&path) else {
                        continue;
                    };
                    if !meta.file_type().is_file() {
                        continue;
                    }
                    let len = meta.len();
                    if len == 0
                        || len != dl.downloaded_bytes
                        || dl.total_bytes.is_some_and(|expected| len != expected)
                    {
                        continue;
                    }
                    local_found = Some(Ok((canon, root)));
                    break;
                }
                Some(Err(err)) => {
                    local_found = Some(Err(err));
                    break;
                }
                None => {}
            }
        }
        if local_found.is_none() {
            for local_ref in refs.iter().filter(|r| r.role == RefRole::LocalFile) {
                let path = PathBuf::from(&local_ref.provider_item_id);
                if let Some(res) = resolve_authorized_local_path(&path, &roots) {
                    local_found = Some(res);
                    break;
                }
            }
        }
        Ok((refs, local_found))
    })
    .await
    .map_err(|e| CoreError::Storage(format!("refs lookup panicked: {e}")))??;

    // 2. Local file fast path (works completely offline).
    if let Some(local_res) = local_match {
        let (path, allowed_root) = local_res?;
        return Ok(ResolvedTarget::LocalFile { path, allowed_root });
    }

    // 3. Direct Playback ref fast path (zero matching when catalog plugin also resolves streams).
    let active = ctx.gateway.active_providers();
    let active_playback = |pid: &str| {
        active
            .iter()
            .any(|p| p.id == pid && p.has_capability("resolve-stream"))
    };
    let mut tried_direct: HashSet<&str> = HashSet::new();
    let mut best_error: Option<CoreError> = None;
    for pb_ref in refs
        .iter()
        .filter(|r| r.role == RefRole::Playback && active_playback(&r.plugin_id))
    {
        if cancel.is_cancelled() {
            return Err(CoreError::Egress(EgressError::Cancelled));
        }
        match resolve_with_cache(
            &ctx.gateway,
            &ctx.stream_cache,
            &pb_ref.plugin_id,
            &pb_ref.provider_item_id,
            cancel.clone(),
        )
        .await
        {
            Ok(resolved) => return Ok(resolved),
            Err(err @ CoreError::Egress(EgressError::Cancelled)) => return Err(err),
            Err(err) => {
                tried_direct.insert(pb_ref.plugin_id.as_str());
                best_error = merge_fallback_error(best_error, err);
            }
        }
    }

    // 4. Multi-source / fallback matching across all eligible `candidates` + `resolve-stream`
    // plugins in deterministic `plugin_id` order.
    let mut eligible: Vec<_> = active
        .into_iter()
        .filter(|p| {
            p.supports_universe(item.universe)
                && p.has_capability("candidates")
                && p.has_capability("resolve-stream")
                && !tried_direct.contains(p.id.as_str())
        })
        .collect();
    if eligible.is_empty() {
        return Err(best_error.unwrap_or(CoreError::NoActiveProvider));
    }
    eligible.sort_by(|a, b| a.id.cmp(&b.id));

    let target = MatchTarget {
        title: item.title.clone(),
        artists: item.artists.clone(),
        album: item.album.clone(),
        duration_ms: item.duration_ms,
        isrc: item.isrc.clone(),
        explicit: Some(item.explicit),
    };
    let ref_cache = new_reference_cache();

    for provider in &eligible {
        if cancel.is_cancelled() {
            return Err(CoreError::Egress(EgressError::Cancelled));
        }
        match resolve_via_provider(ctx, item, &provider.id, &target, &ref_cache, &cancel).await {
            Ok(resolved) => return Ok(resolved),
            Err(err @ CoreError::Egress(EgressError::Cancelled)) => return Err(err),
            Err(err) => {
                best_error = merge_fallback_error(best_error, err);
            }
        }
    }

    Err(best_error.unwrap_or(CoreError::NoMatch))
}

async fn resolve_via_provider(
    ctx: &ResolveContext,
    item: &MediaItem,
    plugin_id: &str,
    target: &MatchTarget,
    ref_cache: &ReferenceFingerprintCache,
    cancel: &CallCancel,
) -> Result<ResolvedTarget, CoreError> {
    let (_, candidate_grant) = ctx
        .gateway
        .egress_for(plugin_id)
        .ok_or(CoreError::NoActiveProvider)?;
    let cand_out = ctx
        .gateway
        .candidates(
            plugin_id,
            CandidatesInput {
                title: item.title.clone(),
                artists: item.artists.clone(),
                album: item.album.clone(),
                duration_ms: item.duration_ms,
                isrc: item.isrc.clone(),
                verification_only: false,
                limit: 10,
            },
            cancel.clone(),
        )
        .await?;

    let outcome = rank_candidates(target, &cand_out.candidates, None);
    let seen_ids: HashSet<&str> = cand_out
        .candidates
        .iter()
        .map(|c| c.provider_id.as_str())
        .collect();
    let decision = match &outcome.decision {
        MatchDecision::NeedsAudioVerification {
            candidate_index, ..
        } => {
            let verdict = verify_candidate(
                ctx,
                item,
                plugin_id,
                &cand_out.candidates[*candidate_index],
                &candidate_grant,
                ref_cache,
                cancel,
            )
            .await?;
            apply_audio_verification(&outcome, verdict)
        }
        other => other.clone(),
    };
    let chosen_id = match decision {
        MatchDecision::AutoAccept {
            candidate_index, ..
        } => cand_out.candidates[candidate_index].provider_id.clone(),
        MatchDecision::NeedsReview { .. } | MatchDecision::NeedsAudioVerification { .. } => {
            return Err(CoreError::MatchNeedsReview);
        }
        // Contract 1.1 `verificationOnly` web recovery: when standard candidates yield `NoMatch`
        // and an acoustic verifier is configured, ask the provider for untrusted web-recovery
        // candidates and auto-accept only one that passes audio verification.
        MatchDecision::NoMatch if ctx.audio_verifier.is_some() => {
            resolve_web_recovery(
                ctx,
                &RecoverySession {
                    item,
                    plugin_id,
                    candidate_grant: &candidate_grant,
                    target,
                    seen_ids: &seen_ids,
                    reference_cache: ref_cache,
                    cancel,
                },
            )
            .await?
        }
        MatchDecision::NoMatch => return Err(CoreError::NoMatch),
    };

    let mut resolved = resolve_with_cache(
        &ctx.gateway,
        &ctx.stream_cache,
        plugin_id,
        &chosen_id,
        cancel.clone(),
    )
    .await?;

    if let ResolvedTarget::Remote {
        grant, matched_ref, ..
    } = &mut resolved
    {
        if candidate_grant.is_revoked() || !candidate_grant.same_activation(grant) {
            return Err(CoreError::Revoked);
        }
        *matched_ref = Some(Box::new(ProviderRef {
            media_id: item.id.clone(),
            plugin_id: plugin_id.to_string(),
            role: RefRole::Playback,
            provider_item_id: chosen_id,
            pinned_by_user: false,
            extra_json: None,
            updated_at_ms: now_epoch_ms(),
        }));
    }

    Ok(resolved)
}

fn error_priority(err: &CoreError) -> u8 {
    match err {
        CoreError::MatchNeedsReview => 4,
        CoreError::Revoked | CoreError::Egress(EgressError::Revoked) => 3,
        CoreError::NoMatch => 1,
        _ => 2,
    }
}

fn merge_fallback_error(current: Option<CoreError>, next: CoreError) -> Option<CoreError> {
    match current {
        None => Some(next),
        Some(prev) => {
            if error_priority(&next) > error_priority(&prev) {
                Some(next)
            } else {
                Some(prev)
            }
        }
    }
}

pub(super) fn ensure_active(cancel: &CallCancel, grant: &GrantToken) -> Result<(), CoreError> {
    if cancel.is_cancelled() {
        return Err(CoreError::Egress(EgressError::Cancelled));
    }
    if grant.is_revoked() {
        return Err(CoreError::Revoked);
    }
    Ok(())
}

async fn verify_candidate(
    ctx: &ResolveContext,
    item: &MediaItem,
    plugin_id: &str,
    candidate: &TrackCandidate,
    candidate_grant: &GrantToken,
    reference_cache: &ReferenceFingerprintCache,
    cancel: &CallCancel,
) -> Result<AudioVerificationOutcome, CoreError> {
    ensure_active(cancel, candidate_grant)?;
    let Some(verifier) = &ctx.audio_verifier else {
        return Ok(AudioVerificationOutcome::Unavailable);
    };
    let req = AudioVerificationRequest {
        item,
        plugin_id,
        candidate,
        candidate_grant: candidate_grant.clone(),
        store: &ctx.store,
        gateway: &ctx.gateway,
        stream_cache: &ctx.stream_cache,
        allowed_local_roots: &ctx.allowed_local_roots,
        cancel: cancel.clone(),
        reference_cache: Arc::clone(reference_cache),
    };
    let verdict = tokio::select! {
        _ = cancel.cancelled() => return Err(CoreError::Egress(EgressError::Cancelled)),
        verdict = verifier.verify_request(&req) => verdict?,
    };
    ensure_active(cancel, candidate_grant)?;
    Ok(verdict)
}

struct RecoverySession<'a> {
    item: &'a MediaItem,
    plugin_id: &'a str,
    candidate_grant: &'a GrantToken,
    target: &'a MatchTarget,
    seen_ids: &'a HashSet<&'a str>,
    reference_cache: &'a ReferenceFingerprintCache,
    cancel: &'a CallCancel,
}

async fn resolve_web_recovery(
    ctx: &ResolveContext,
    session: &RecoverySession<'_>,
) -> Result<String, CoreError> {
    let recovery = match ctx
        .gateway
        .candidates(
            session.plugin_id,
            CandidatesInput {
                title: session.item.title.clone(),
                artists: session.item.artists.clone(),
                album: session.item.album.clone(),
                duration_ms: session.item.duration_ms,
                isrc: session.item.isrc.clone(),
                verification_only: true,
                limit: MAX_WEB_RECOVERY_CANDIDATES,
            },
            session.cancel.clone(),
        )
        .await
    {
        Ok(out) => out,
        Err(
            err @ (CoreError::Revoked
            | CoreError::Egress(EgressError::Revoked | EgressError::Cancelled)),
        ) => {
            return Err(err);
        }
        Err(_) => return Err(CoreError::NoMatch),
    };

    let fresh: Vec<TrackCandidate> = recovery
        .candidates
        .into_iter()
        .filter(|c| !session.seen_ids.contains(c.provider_id.as_str()))
        .collect();
    if fresh.is_empty() {
        return Err(CoreError::NoMatch);
    }

    // Prioritize candidates ordered by `rank_candidates`, then include any remaining provider-
    // shortlisted web-recovery entries (since recovery titles/artists are untrusted search
    // metadata per `CONTRACT.md` §5 and every entry must still pass acoustic verification).
    let ranked = rank_candidates(session.target, &fresh, None);
    let mut ordered_indices: Vec<usize> = ranked.ranked.iter().map(|s| s.candidate_index).collect();
    for idx in 0..fresh.len() {
        if !ordered_indices.contains(&idx) {
            ordered_indices.push(idx);
        }
    }

    let mut saw_unavailable = false;
    for idx in ordered_indices
        .into_iter()
        .take(MAX_WEB_RECOVERY_CANDIDATES)
    {
        let cand = &fresh[idx];
        match verify_candidate(
            ctx,
            session.item,
            session.plugin_id,
            cand,
            session.candidate_grant,
            session.reference_cache,
            session.cancel,
        )
        .await?
        {
            AudioVerificationOutcome::Matched => return Ok(cand.provider_id.clone()),
            AudioVerificationOutcome::Rejected => continue,
            AudioVerificationOutcome::Unavailable => {
                saw_unavailable = true;
            }
        }
    }

    if saw_unavailable {
        Err(CoreError::MatchNeedsReview)
    } else {
        Err(CoreError::NoMatch)
    }
}

pub(crate) async fn resolve_with_cache(
    gateway: &Arc<dyn ProviderGateway>,
    stream_cache: &StreamUrlCache,
    plugin_id: &str,
    provider_id: &str,
    cancel: CallCancel,
) -> Result<ResolvedTarget, CoreError> {
    let (egress, grant) = gateway
        .egress_for(plugin_id)
        .ok_or(CoreError::NoActiveProvider)?;
    let now_ms = now_epoch_ms();
    if let Some(cached) = stream_cache.get_valid_entry(plugin_id, provider_id, now_ms)
        && cached.grant.same_activation(&grant)
    {
        return Ok(ResolvedTarget::Remote {
            plugin_id: plugin_id.to_string(),
            provider_id: provider_id.to_string(),
            stream: cached.stream,
            egress,
            grant,
            matched_ref: None,
        });
    }

    let resolved = gateway
        .resolve(
            plugin_id,
            ResolveInput {
                provider_id: provider_id.to_string(),
                preferred_client: None,
            },
            cancel.clone(),
        )
        .await?;
    ensure_active(&cancel, &grant)?;
    let now_ms = now_epoch_ms();
    let best = pick_best_stream(resolved.streams, now_ms)
        .ok_or_else(|| CoreError::Playback("provider returned no playable streams".into()))?;
    stream_cache.insert_selected(
        plugin_id.to_string(),
        provider_id.to_string(),
        best.clone(),
        now_ms,
        grant.clone(),
    );

    Ok(ResolvedTarget::Remote {
        plugin_id: plugin_id.to_string(),
        provider_id: provider_id.to_string(),
        stream: best,
        egress,
        grant,
        matched_ref: None,
    })
}

pub(crate) fn pick_best_stream(
    streams: impl IntoIterator<Item = Stream>,
    now_ms: i64,
) -> Option<Stream> {
    // The safety margin applies only to cache reuse. A short-lived URL can still play now.
    streams
        .into_iter()
        .filter(|s| !s.url.is_empty() && stream_expiry_ms(s, now_ms) > now_ms)
        .max_by_key(|s| s.bitrate.unwrap_or(0))
}

fn stream_expiry_ms(stream: &Stream, now_ms: i64) -> i64 {
    stream
        .expires_at
        .map(normalize_epoch_ms)
        .unwrap_or_else(|| now_ms.saturating_add(DEFAULT_STREAM_TTL_MS))
}

fn normalize_epoch_ms(raw: u64) -> i64 {
    if raw < 10_000_000_000 {
        (raw as i64).saturating_mul(1_000)
    } else {
        raw as i64
    }
}

#[cfg(test)]
mod expiry_tests {
    use super::*;

    const NOW: i64 = 1_800_000_000_000;

    fn stream(bitrate: u64, expires_at: Option<u64>) -> Stream {
        Stream {
            url: format!("https://example.com/{bitrate}"),
            mime: "audio/webm".into(),
            codec: None,
            bitrate: Some(bitrate),
            expires_at,
            content_length: None,
            itag: None,
            is_progressive: Some(true),
        }
    }

    #[test]
    fn expired_high_bitrate_does_not_hide_valid_stream() {
        let streams = [
            stream(160_000, Some(1_799_999_999)),
            stream(64_000, Some(1_800_000_120_000)),
        ];
        assert_eq!(
            pick_best_stream(streams, NOW).unwrap().bitrate,
            Some(64_000)
        );
    }

    #[test]
    fn fresh_expiry_is_exclusive_in_seconds_and_milliseconds() {
        for expiry in [1_800_000_000, 1_800_000_000_000] {
            let candidate = stream(160_000, Some(expiry));
            assert!(pick_best_stream([candidate.clone()], NOW - 1).is_some());
            assert!(pick_best_stream([candidate.clone()], NOW).is_none());
            assert!(
                pick_best_stream([candidate, stream(64_000, Some(1_799_999_999))], NOW + 1)
                    .is_none()
            );
        }
    }

    #[test]
    fn cache_margin_is_exclusive_and_missing_expiry_gets_fifteen_minutes() {
        for (expiry, ttl) in [
            (Some(1_800_000_120), 120_000),
            (Some(1_800_000_120_000), 120_000),
            (None, 900_000),
        ] {
            let cache = StreamUrlCache::new();
            cache.insert(
                "p".into(),
                "id".into(),
                vec![stream(160_000, Some(1_800_000_000)), stream(64_000, expiry)],
                NOW,
                GrantToken::new(),
            );
            let cutoff = NOW + ttl - 60_000;
            assert_eq!(
                cache.get_valid("p", "id", cutoff - 1).unwrap().bitrate,
                Some(64_000)
            );
            assert!(!cache.contains_valid("p", "id", cutoff));
        }
    }

    #[test]
    fn short_lived_stream_wins_for_immediate_use_only() {
        let streams = vec![stream(64_000, None), stream(160_000, Some(1_800_000_001))];
        assert_eq!(
            pick_best_stream(streams.clone(), NOW).unwrap().bitrate,
            Some(160_000)
        );
        let cache = StreamUrlCache::new();
        cache.insert("p".into(), "id".into(), streams, NOW, GrantToken::new());
        assert!(!cache.contains_valid("p", "id", NOW));
    }
}
