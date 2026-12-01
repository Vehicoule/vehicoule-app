//! Pure, deterministic recording matcher and ranker for multi-source resolution,
//! fallback, and local enrichment (`docs/PLAN.md` §2).

use std::collections::BTreeSet;

use unicode_normalization::UnicodeNormalization;
use vehicoule_contract::{EditionHints, TrackCandidate};

/// Target track metadata to match against provider candidates.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MatchTarget {
    pub title: String,
    pub artists: Vec<String>,
    pub album: Option<String>,
    pub duration_ms: Option<u64>,
    pub isrc: Option<String>,
    pub explicit: Option<bool>,
}

/// Three-way audio verification outcome (`docs/PLAN.md` §2).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioVerificationOutcome {
    Matched,
    Rejected,
    Unavailable,
}

/// Final host decision for a candidate set.
#[derive(Debug, Clone, PartialEq)]
pub enum MatchDecision {
    AutoAccept { candidate_index: usize, score: f64 },
    NeedsReview { candidate_index: usize, score: f64 },
    NeedsAudioVerification { candidate_index: usize, score: f64 },
    NoMatch,
}

/// Scored candidate entry returned in descending score order.
#[derive(Debug, Clone, PartialEq)]
pub struct ScoredCandidate {
    pub candidate_index: usize,
    pub provider_id: String,
    pub score: f64,
    pub requires_audio_verification: bool,
}

/// Ranked result and decision returned by [`rank_candidates`].
#[derive(Debug, Clone, PartialEq)]
pub struct MatchOutcome {
    pub decision: MatchDecision,
    pub ranked: Vec<ScoredCandidate>,
}

const AUTO_ACCEPT_THRESHOLD: f64 = 0.78;
const REVIEW_THRESHOLD: f64 = 0.56;

/// Ranks `candidates` for `target` deterministically.
///
/// Honors `user_override_provider_id` immediately if present in `candidates`.
pub fn rank_candidates(
    target: &MatchTarget,
    candidates: &[TrackCandidate],
    user_override_provider_id: Option<&str>,
) -> MatchOutcome {
    if candidates.is_empty() {
        return MatchOutcome {
            decision: MatchDecision::NoMatch,
            ranked: Vec::new(),
        };
    }

    if let Some(override_id) = user_override_provider_id
        && let Some((idx, cand)) = candidates
            .iter()
            .enumerate()
            .find(|(_, c)| c.provider_id == override_id)
    {
        return MatchOutcome {
            decision: MatchDecision::AutoAccept {
                candidate_index: idx,
                score: 1.0,
            },
            ranked: vec![ScoredCandidate {
                candidate_index: idx,
                provider_id: cand.provider_id.clone(),
                score: 1.0,
                requires_audio_verification: false,
            }],
        };
    }

    let t_info = ParsedTrack::from_target(target);
    let mut ranked = Vec::with_capacity(candidates.len());

    for (idx, cand) in candidates.iter().enumerate() {
        let c_info = ParsedTrack::from_candidate(cand);
        let requires_verif = cand
            .edition_hints
            .labels
            .iter()
            .any(|l| l.eq_ignore_ascii_case("requires_audio_verification"));

        if let Some(score) = score_pair(target, &t_info, cand, &c_info) {
            ranked.push(ScoredCandidate {
                candidate_index: idx,
                provider_id: cand.provider_id.clone(),
                score,
                requires_audio_verification: requires_verif,
            });
        }
    }

    ranked.sort_by(|a, b| {
        b.score
            .total_cmp(&a.score)
            .then_with(|| a.candidate_index.cmp(&b.candidate_index))
    });

    let Some(best) = ranked.first() else {
        return MatchOutcome {
            decision: MatchDecision::NoMatch,
            ranked,
        };
    };

    let decision = if best.requires_audio_verification {
        if best.score >= REVIEW_THRESHOLD {
            MatchDecision::NeedsAudioVerification {
                candidate_index: best.candidate_index,
                score: best.score,
            }
        } else {
            MatchDecision::NoMatch
        }
    } else if best.score >= AUTO_ACCEPT_THRESHOLD {
        MatchDecision::AutoAccept {
            candidate_index: best.candidate_index,
            score: best.score,
        }
    } else if best.score >= REVIEW_THRESHOLD {
        MatchDecision::NeedsReview {
            candidate_index: best.candidate_index,
            score: best.score,
        }
    } else {
        MatchDecision::NoMatch
    };

    MatchOutcome { decision, ranked }
}

/// Applies a 3-way [`AudioVerificationOutcome`] to a [`MatchOutcome`].
///
/// Only `NeedsAudioVerification` decisions are transformed; all other decisions pass through.
pub fn apply_audio_verification(
    outcome: &MatchOutcome,
    verification: AudioVerificationOutcome,
) -> MatchDecision {
    let MatchDecision::NeedsAudioVerification {
        candidate_index,
        score,
    } = outcome.decision
    else {
        return outcome.decision.clone();
    };

    match verification {
        AudioVerificationOutcome::Matched => MatchDecision::AutoAccept {
            candidate_index,
            score,
        },
        AudioVerificationOutcome::Unavailable => MatchDecision::NeedsReview {
            candidate_index,
            score,
        },
        AudioVerificationOutcome::Rejected => {
            if let Some(fallback) = outcome
                .ranked
                .iter()
                .find(|c| c.candidate_index != candidate_index && !c.requires_audio_verification)
            {
                if fallback.score >= AUTO_ACCEPT_THRESHOLD {
                    MatchDecision::AutoAccept {
                        candidate_index: fallback.candidate_index,
                        score: fallback.score,
                    }
                } else if fallback.score >= REVIEW_THRESHOLD {
                    MatchDecision::NeedsReview {
                        candidate_index: fallback.candidate_index,
                        score: fallback.score,
                    }
                } else {
                    MatchDecision::NoMatch
                }
            } else {
                MatchDecision::NoMatch
            }
        }
    }
}

#[derive(Default, Clone, Copy)]
struct EditionFlags {
    live: bool,
    remix: bool,
    remaster: bool,
    acoustic: bool,
    instrumental: bool,
    karaoke_or_cover: bool,
    altered_speed: bool,
    alt_edition: bool,
    music_video: bool,
    official_clip: bool,
}

struct ParsedTrack {
    core_title: String,
    alt_core_title: Option<String>,
    artists: Vec<String>,
    album_core: Option<String>,
    album_full: Option<String>,
    flags: EditionFlags,
    remixers: BTreeSet<String>,
    venue_tokens: BTreeSet<String>,
}

impl ParsedTrack {
    fn from_target(t: &MatchTarget) -> Self {
        let mut flags = EditionFlags::default();
        let mut remixers = BTreeSet::new();
        let mut venue_tokens = BTreeSet::new();
        let mut extra_artists = Vec::new();

        let (core, segments) = split_brackets(&t.title);
        for seg in &segments {
            inspect_segment(
                seg,
                &mut flags,
                &mut extra_artists,
                &mut remixers,
                &mut venue_tokens,
            );
        }
        inspect_plain_text(&core, &mut flags);
        if let Some(alb) = &t.album {
            inspect_album_text(alb, &mut flags, &mut venue_tokens);
        }

        let mut artists = collect_artists(&t.artists, &extra_artists);
        if artists.is_empty() && !t.artists.is_empty() {
            artists.push(normalize_text(&t.artists[0]));
        }
        let (core_title, alt_core_title) = extract_core_titles(&core);
        Self {
            core_title,
            alt_core_title,
            artists,
            album_core: t.album.as_deref().map(normalize_album_core),
            album_full: t.album.as_deref().map(normalize_text),
            flags,
            remixers,
            venue_tokens,
        }
    }

    fn from_candidate(c: &TrackCandidate) -> Self {
        let mut flags = EditionFlags::from_hints(&c.edition_hints);
        let mut remixers = BTreeSet::new();
        let mut venue_tokens = BTreeSet::new();
        let mut extra_artists = Vec::new();

        let (core, mut segments) = split_brackets(&c.title);
        segments.extend(c.edition_hints.labels.iter().cloned());
        for seg in &segments {
            inspect_segment(
                seg,
                &mut flags,
                &mut extra_artists,
                &mut remixers,
                &mut venue_tokens,
            );
        }
        inspect_plain_text(&core, &mut flags);
        if let Some(alb) = &c.album {
            inspect_album_text(alb, &mut flags, &mut venue_tokens);
        }
        for a in &c.artists {
            let low = normalize_text(a);
            if has_karaoke_or_cover_marker(&low) {
                flags.karaoke_or_cover = true;
            }
        }

        let artists = collect_artists(&c.artists, &extra_artists);
        let (core_title, alt_core_title) = extract_core_titles(&core);
        Self {
            core_title,
            alt_core_title,
            artists,
            album_core: c.album.as_deref().map(normalize_album_core),
            album_full: c.album.as_deref().map(normalize_text),
            flags,
            remixers,
            venue_tokens,
        }
    }
}

impl EditionFlags {
    fn from_hints(h: &EditionHints) -> Self {
        let official_clip = h
            .labels
            .iter()
            .any(|l| l.eq_ignore_ascii_case("official_clip"));
        Self {
            live: h.live.unwrap_or(false),
            remix: h.remix.unwrap_or(false),
            remaster: h.remaster.unwrap_or(false),
            acoustic: h.acoustic.unwrap_or(false),
            instrumental: h.instrumental.unwrap_or(false),
            karaoke_or_cover: false,
            altered_speed: false,
            alt_edition: false,
            music_video: h.music_video.unwrap_or(false),
            official_clip,
        }
    }
}

fn score_pair(
    target: &MatchTarget,
    t: &ParsedTrack,
    cand: &TrackCandidate,
    c: &ParsedTrack,
) -> Option<f64> {
    // Hard edition vetoes.
    if c.flags.karaoke_or_cover && !t.flags.karaoke_or_cover {
        return None;
    }
    if c.flags.altered_speed && !t.flags.altered_speed {
        return None;
    }
    if t.flags.live != c.flags.live {
        return None;
    }
    if t.flags.remix != c.flags.remix {
        return None;
    }
    if t.flags.remix
        && !t.remixers.is_empty()
        && !c.remixers.is_empty()
        && t.remixers.is_disjoint(&c.remixers)
    {
        return None;
    }
    if t.flags.instrumental != c.flags.instrumental {
        return None;
    }

    // Exact ISRC fast-path (after edition vetoes).
    if let (Some(ti), Some(ci)) = (&target.isrc, &cand.isrc) {
        let tn = normalize_isrc(ti);
        let cn = normalize_isrc(ci);
        if !tn.is_empty() && tn == cn {
            return Some(0.99);
        }
    }

    let title_sim = best_title_similarity(t, c);
    if title_sim < 0.42 {
        return None;
    }

    let dur_diff_ms = match (target.duration_ms, cand.duration_ms) {
        (Some(td), Some(cd)) if td > 0 && cd > 0 => Some(td.abs_diff(cd)),
        _ => None,
    };

    let album_sim = album_similarity(t, c);

    let mut artist_sim = artist_similarity(&t.artists, &c.artists);
    // Cross-script romanized artist support (e.g. "Sung Si Kyung" vs "성시경") when title,
    // album, and duration all corroborate the exact same release.
    if artist_sim < 0.30
        && title_sim >= 0.95
        && album_sim >= 0.85
        && dur_diff_ms.is_some_and(|d| d <= 3_000)
        && is_cross_script_artist_pair(&t.artists, &c.artists)
    {
        artist_sim = 0.80;
    }
    if artist_sim < 0.30 {
        return None;
    }

    let dur_score = match (target.duration_ms, dur_diff_ms) {
        (Some(td), Some(diff)) => {
            let max_allowed = ((td as f64 * 0.18) as u64).max(28_000);
            if diff > max_allowed && !c.flags.official_clip {
                return None;
            }
            if diff <= 10_000 {
                // Strictly monotonic so closer durations always win ties over compilations.
                1.0 - (diff as f64 / 10_000.0) * 0.35
            } else if diff <= 25_000 {
                0.65 - ((diff - 10_000) as f64 / 15_000.0) * 0.30
            } else {
                0.35
            }
        }
        _ => 0.72,
    };

    // Gate album bonus so coincidental 1-word overlaps ("Volume 1", artist/composer name)
    // never override closer duration.
    let effective_album = if album_sim >= 0.45 { album_sim } else { 0.0 };
    let mut score =
        0.39 * title_sim + 0.30 * artist_sim + 0.26 * dur_score + 0.05 * effective_album;

    if t.flags.live && c.flags.live && !t.venue_tokens.is_empty() && !c.venue_tokens.is_empty() {
        let overlap = t.venue_tokens.intersection(&c.venue_tokens).count() as f64;
        score += 0.04 * (overlap / t.venue_tokens.len() as f64);
    }

    if t.flags.acoustic != c.flags.acoustic {
        score -= 0.14;
    }
    if c.flags.alt_edition && !t.flags.alt_edition {
        score -= 0.20;
    }
    if c.flags.music_video && !c.flags.official_clip {
        score -= 0.10;
    } else if c.flags.official_clip {
        score -= 0.05;
    }
    if t.flags.remaster != c.flags.remaster {
        score -= 0.015;
    }
    if let Some(t_exp) = target.explicit {
        if t_exp && cand.edition_hints.clean == Some(true) {
            score -= 0.08;
        } else if t_exp && cand.edition_hints.explicit == Some(true) {
            score += 0.015;
        } else if t_exp && cand.edition_hints.explicit.is_none() {
            score -= 0.01;
        }
    }

    // Multi-artist performer check (e.g. composer + soloist/orchestra): if target has 2 artists
    // and one matches while the second has zero overlap AND duration differs > 10s, penalize.
    if t.artists.len() >= 2 && dur_diff_ms.is_some_and(|d| d > 10_000) {
        let unmatched = t
            .artists
            .iter()
            .filter(|ta| {
                c.artists
                    .iter()
                    .map(|ca| title_pair_sim(ta, ca))
                    .fold(0.0_f64, f64::max)
                    < 0.35
            })
            .count();
        if unmatched > 0 && album_sim < 0.45 {
            score -= 0.16;
        }
    }

    // Live concert disambiguation: conflicting venue/year or missing album match on a
    // venue-pinned target must not auto-accept a different concert.
    if t.flags.live && album_sim < 0.50 {
        let venue_conflict = !t.venue_tokens.is_empty()
            && !c.venue_tokens.is_empty()
            && t.venue_tokens.is_disjoint(&c.venue_tokens);
        let pinned_target_unmatched = !t.venue_tokens.is_empty() && c.venue_tokens.is_empty();
        if venue_conflict || pinned_target_unmatched || dur_diff_ms.is_some_and(|d| d >= 6_000) {
            score = score.min(AUTO_ACCEPT_THRESHOLD - 0.05);
        }
    }

    // Classical multi-recording guard: catalog/opus works with >= 5s duration drift and
    // non-matching album are often different studio recordings of the same piece.
    if is_classical_work(&t.core_title)
        && dur_diff_ms.is_some_and(|d| d >= 5_000)
        && album_sim < 0.65
    {
        score = score.min(AUTO_ACCEPT_THRESHOLD - 0.04);
    }

    // Compilation disambiguation: duration diff >= 4.5s + zero album match + non-exact title.
    if dur_diff_ms.is_some_and(|d| d >= 4_500) && album_sim < 0.25 && title_sim < 0.92 {
        score = score.min(AUTO_ACCEPT_THRESHOLD - 0.04);
    }

    Some(score.clamp(0.0, 1.0))
}

fn album_similarity(t: &ParsedTrack, c: &ParsedTrack) -> f64 {
    let core = match (&t.album_core, &c.album_core) {
        (Some(ta), Some(ca)) if !ta.is_empty() && !ca.is_empty() => token_similarity(ta, ca),
        _ => 0.0,
    };
    let full = match (&t.album_full, &c.album_full) {
        (Some(ta), Some(ca)) if !ta.is_empty() && !ca.is_empty() => {
            if ta == ca {
                1.0
            } else {
                token_similarity(ta, ca)
            }
        }
        _ => 0.0,
    };
    0.55 * full + 0.45 * core
}

fn is_cross_script_artist_pair(target: &[String], cand: &[String]) -> bool {
    let has_non_latin = |list: &[String]| {
        list.iter()
            .any(|s| s.chars().any(|ch| ch.is_alphabetic() && !ch.is_ascii()))
    };
    has_non_latin(target) != has_non_latin(cand)
}

fn best_title_similarity(t: &ParsedTrack, c: &ParsedTrack) -> f64 {
    let mut best = title_pair_sim(&t.core_title, &c.core_title);
    if let Some(ta) = &t.alt_core_title {
        best = best.max(title_pair_sim(ta, &c.core_title));
    }
    if let Some(ca) = &c.alt_core_title {
        best = best.max(title_pair_sim(&t.core_title, ca));
    }
    if let (Some(ta), Some(ca)) = (&t.alt_core_title, &c.alt_core_title) {
        best = best.max(title_pair_sim(ta, ca));
    }
    best
}

fn title_pair_sim(a: &str, b: &str) -> f64 {
    if a.is_empty() || b.is_empty() {
        return 0.0;
    }
    if a == b {
        return 1.0;
    }
    let tok = token_similarity(a, b);
    let lev = normalized_levenshtein(a, b);
    let a_chars = a.chars().count();
    let b_chars = b.chars().count();
    let contain = if a_chars >= 4 && b_chars >= 4 && (a.contains(b) || b.contains(a)) {
        let ratio = (a_chars.min(b_chars) as f64) / (a_chars.max(b_chars) as f64);
        0.55 + 0.40 * ratio
    } else {
        0.0
    };
    tok.max(lev).max(contain)
}

fn artist_similarity(target: &[String], cand: &[String]) -> f64 {
    if target.is_empty() || cand.is_empty() {
        return 0.0;
    }
    let mut matched = 0.0;
    let mut primary_best = 0.0_f64;
    for (i, ta) in target.iter().enumerate() {
        let best_for_ta = cand
            .iter()
            .map(|ca| title_pair_sim(ta, ca).max(subsequence_abbrev_sim(ta, ca)))
            .fold(0.0_f64, f64::max);
        if i == 0 {
            primary_best = best_for_ta;
        }
        matched += best_for_ta;
    }
    let avg = matched / (target.len() as f64);
    let joined_t = target.join(" ");
    let joined_c = cand.join(" ");
    let joined_sim = token_similarity(&joined_t, &joined_c);
    (0.60 * primary_best + 0.25 * avg + 0.15 * joined_sim).min(1.0)
}

fn subsequence_abbrev_sim(a: &str, b: &str) -> f64 {
    let (short, long) = if a.chars().count() <= b.chars().count() {
        (a, b)
    } else {
        (b, a)
    };
    if short.contains(' ') || long.contains(' ') {
        return 0.0;
    }
    let s_chars: Vec<char> = short.chars().collect();
    let l_chars: Vec<char> = long.chars().collect();
    if !(3..=6).contains(&s_chars.len()) || l_chars.len() <= s_chars.len() {
        return 0.0;
    }
    if s_chars[..2] != l_chars[..2] {
        return 0.0;
    }
    let mut idx = 0;
    for ch in l_chars {
        if idx < s_chars.len() && ch == s_chars[idx] {
            idx += 1;
        }
    }
    if idx == s_chars.len() { 0.75 } else { 0.0 }
}

fn is_classical_work(norm_title: &str) -> bool {
    const MARKERS: &[&str] = &[" bwv ", " op ", " kv ", " hob ", " rv "];
    let padded = format!(" {norm_title} ");
    MARKERS.iter().any(|m| padded.contains(m))
}

fn collect_artists(primary: &[String], extra: &[String]) -> Vec<String> {
    let mut out = Vec::new();
    for raw in primary.iter().chain(extra.iter()) {
        for part in split_artist_list(raw) {
            let norm = strip_leading_the(&normalize_text(&part));
            if !norm.is_empty() && !out.contains(&norm) {
                out.push(norm);
            }
        }
    }
    out
}

fn split_artist_list(raw: &str) -> Vec<String> {
    let mut parts = Vec::new();
    let lower = raw.to_lowercase();
    let replaced = lower
        .replace(" feat. ", ",")
        .replace(" ft. ", ",")
        .replace(" featuring ", ",")
        .replace(" & ", ",")
        .replace(" x ", ",");
    for seg in replaced.split(',') {
        let trimmed = seg.trim();
        if !trimmed.is_empty() {
            parts.push(trimmed.to_string());
        }
    }
    if parts.is_empty() && !raw.trim().is_empty() {
        parts.push(raw.trim().to_string());
    }
    parts
}

fn extract_core_titles(raw: &str) -> (String, Option<String>) {
    let main = normalize_text(raw);
    let alt = raw
        .rsplit_once(':')
        .or_else(|| raw.split_once(" - "))
        .map(|(_, rhs)| normalize_text(rhs))
        .filter(|s| s.chars().count() >= 3 && s != &main);
    (main, alt)
}

fn split_brackets(title: &str) -> (String, Vec<String>) {
    let mut core = String::with_capacity(title.len());
    let mut segments = Vec::new();
    let mut current = String::new();
    let mut depth: usize = 0;

    for ch in title.chars() {
        match ch {
            '(' | '[' | '（' | '【' => {
                if depth == 0 {
                    current.clear();
                } else {
                    current.push(ch);
                }
                depth += 1;
            }
            ')' | ']' | '）' | '】' if depth > 0 => {
                depth -= 1;
                if depth == 0 {
                    let seg = current.trim().to_string();
                    if !seg.is_empty() {
                        segments.push(seg);
                    }
                    current.clear();
                } else {
                    current.push(ch);
                }
            }
            _ => {
                if depth == 0 {
                    core.push(ch);
                } else {
                    current.push(ch);
                }
            }
        }
    }
    if depth > 0 && !current.trim().is_empty() {
        segments.push(current.trim().to_string());
    }
    if let Some((lhs, rhs)) = core.rsplit_once(" - ") {
        let low = normalize_text(rhs);
        if is_edition_suffix(&low) {
            segments.push(rhs.trim().to_string());
            return (lhs.trim().to_string(), segments);
        }
    }
    (core.trim().to_string(), segments)
}

fn is_edition_suffix(low: &str) -> bool {
    const MARKERS: &[&str] = &[
        "remaster",
        "live",
        "remix",
        "acoustic",
        "instrumental",
        "karaoke",
        "radio edit",
        "single version",
        "album version",
        "deluxe",
        "mono",
        "stereo",
        "en vivo",
        "unplugged",
        "from ",
    ];
    MARKERS.iter().any(|m| low.contains(m))
}

fn inspect_segment(
    seg: &str,
    flags: &mut EditionFlags,
    extra_artists: &mut Vec<String>,
    remixers: &mut BTreeSet<String>,
    venue_tokens: &mut BTreeSet<String>,
) {
    let low = normalize_text(seg);
    if let Some(rest) = low
        .strip_prefix("feat ")
        .or_else(|| low.strip_prefix("ft "))
        .or_else(|| low.strip_prefix("featuring "))
        .or_else(|| low.strip_prefix("with "))
    {
        extra_artists.push(rest.to_string());
    }
    if has_word(&low, "live") || low.contains("en vivo") || has_word(&low, "unplugged") {
        flags.live = true;
        extract_venue_tokens(&low, venue_tokens);
    }
    if low.contains("remix") || low.contains("rework") || low.contains("vip mix") {
        flags.remix = true;
        for tok in low.split_whitespace() {
            if !matches!(
                tok,
                "remix" | "mix" | "edit" | "version" | "radio" | "extended" | "club" | "the"
            ) && tok.len() >= 2
            {
                remixers.insert(tok.to_string());
            }
        }
    }
    if low.contains("remaster") {
        flags.remaster = true;
    }
    if low.contains("acoustic") {
        flags.acoustic = true;
    }
    if low.contains("instrumental") || low.contains("off vocal") {
        flags.instrumental = true;
    }
    if is_alt_edition_segment(&low) {
        flags.alt_edition = true;
    }
    if has_karaoke_or_cover_marker(&low) || seg.contains("カラオケ") {
        flags.karaoke_or_cover = true;
    }
    if low.contains("sped up")
        || low.contains("slowed")
        || low.contains("nightcore")
        || low.contains("8d audio")
    {
        flags.altered_speed = true;
    }
}

fn inspect_plain_text(raw: &str, flags: &mut EditionFlags) {
    let low = normalize_text(raw);
    if has_karaoke_or_cover_marker(&low) || raw.contains("カラオケ") {
        flags.karaoke_or_cover = true;
    }
    if low.contains("sped up") || low.contains("slowed") || low.contains("nightcore") {
        flags.altered_speed = true;
    }
}

fn inspect_album_text(alb: &str, flags: &mut EditionFlags, venue_tokens: &mut BTreeSet<String>) {
    let low = normalize_text(alb);
    if low.contains("live at ")
        || low.contains("live in ")
        || low.contains("live from ")
        || low.contains("en vivo")
        || low.contains("unplugged")
    {
        flags.live = true;
        extract_venue_tokens(&low, venue_tokens);
    }
    if has_karaoke_or_cover_marker(&low) {
        flags.karaoke_or_cover = true;
    }
}

fn extract_venue_tokens(low: &str, out: &mut BTreeSet<String>) {
    for tok in low.split_whitespace() {
        if tok.len() >= 3
            && !matches!(
                tok,
                "live"
                    | "at"
                    | "in"
                    | "on"
                    | "from"
                    | "the"
                    | "and"
                    | "show"
                    | "mtv"
                    | "version"
                    | "remaster"
                    | "remastered"
                    | "unplugged"
                    | "vivo"
            )
        {
            out.insert(tok.to_string());
        }
    }
}

fn is_alt_edition_segment(low: &str) -> bool {
    const SUBSTR_MARKERS: &[&str] = &[
        "english ver",
        "japanese",
        "japanease",
        "korean ver",
        "spanish ver",
        "chinese ver",
        "wedding version",
        "piano version",
        "orchestral",
        "mashup",
        "reprise",
        "stripped",
        "choir",
    ];
    SUBSTR_MARKERS.iter().any(|m| low.contains(m)) || has_word(low, "demo")
}

fn has_word(normalized: &str, word: &str) -> bool {
    normalized.split_whitespace().any(|tok| tok == word)
}

fn normalize_isrc(raw: &str) -> String {
    raw.chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .map(|c| c.to_ascii_lowercase())
        .collect()
}

fn has_karaoke_or_cover_marker(low: &str) -> bool {
    const MARKERS: &[&str] = &[
        "karaoke",
        "originally performed by",
        "tribute to",
        "in the style of",
        "made famous by",
        "cover version",
        "lullaby rendition",
        "8 bit",
    ];
    MARKERS.iter().any(|m| low.contains(m))
}

fn normalize_album_core(raw: &str) -> String {
    let (core, _) = split_brackets(raw);
    normalize_text(&core)
}

fn strip_leading_the(s: &str) -> String {
    s.strip_prefix("the ").unwrap_or(s).to_string()
}

fn normalize_text(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let mut prev_space = true;
    for ch in raw.nfkd() {
        if ('\u{0300}'..='\u{036F}').contains(&ch) {
            continue;
        }
        if ch.is_alphanumeric() {
            for lc in ch.to_lowercase() {
                out.push(lc);
            }
            prev_space = false;
        } else if !prev_space {
            out.push(' ');
            prev_space = true;
        }
    }
    out.trim().to_string()
}

fn token_similarity(a: &str, b: &str) -> f64 {
    let set_a: BTreeSet<&str> = a.split_whitespace().collect();
    let set_b: BTreeSet<&str> = b.split_whitespace().collect();
    if set_a.is_empty() || set_b.is_empty() {
        return 0.0;
    }
    let inter = set_a.intersection(&set_b).count() as f64;
    let union = set_a.union(&set_b).count() as f64;
    let jaccard = inter / union;
    let min_len = set_a.len().min(set_b.len()) as f64;
    let overlap = inter / min_len;
    0.65 * jaccard + 0.35 * overlap
}

fn normalized_levenshtein(a: &str, b: &str) -> f64 {
    let va: Vec<char> = a.chars().collect();
    let vb: Vec<char> = b.chars().collect();
    let max_len = va.len().max(vb.len());
    if max_len == 0 {
        return 1.0;
    }
    let mut prev: Vec<usize> = (0..=vb.len()).collect();
    let mut curr = vec![0usize; vb.len() + 1];
    for (i, &ca) in va.iter().enumerate() {
        curr[0] = i + 1;
        for (j, &cb) in vb.iter().enumerate() {
            let cost = usize::from(ca != cb);
            curr[j + 1] = (prev[j + 1] + 1).min(curr[j] + 1).min(prev[j] + cost);
        }
        std::mem::swap(&mut prev, &mut curr);
    }
    1.0 - (prev[vb.len()] as f64 / max_len as f64)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cand(id: &str, title: &str, artists: &[&str], duration_ms: u64) -> TrackCandidate {
        TrackCandidate {
            provider_id: id.into(),
            title: title.into(),
            artists: artists.iter().map(|s| (*s).into()).collect(),
            album: None,
            duration_ms: Some(duration_ms),
            isrc: None,
            artwork_url: None,
            edition_hints: EditionHints::default(),
        }
    }

    #[test]
    fn override_and_isrc_and_karaoke_veto() {
        let target = MatchTarget {
            title: "Instant Crush".into(),
            artists: vec!["Daft Punk".into()],
            album: Some("Random Access Memories".into()),
            duration_ms: Some(337_000),
            isrc: Some("USQX91300105".into()),
            explicit: Some(false),
        };
        let mut karaoke = cand(
            "k1",
            "Instant Crush (Karaoke Version)",
            &["Karaoke Stars"],
            337_000,
        );
        karaoke.edition_hints.instrumental = Some(true);
        let good = cand("g1", "Instant Crush", &["Daft Punk"], 337_500);

        let res = rank_candidates(&target, &[karaoke.clone(), good.clone()], None);
        assert!(matches!(
            res.decision,
            MatchDecision::AutoAccept {
                candidate_index: 1,
                ..
            }
        ));

        let forced = rank_candidates(&target, &[karaoke, good], Some("k1"));
        assert!(matches!(
            forced.decision,
            MatchDecision::AutoAccept {
                candidate_index: 0,
                ..
            }
        ));
    }

    #[test]
    fn hyphenated_isrc_word_boundaries_and_audio_verification_work() {
        // Hyphenated ISRC matches compact ISRC.
        let target = MatchTarget {
            title: "Stay Alive (Demons)".into(),
            artists: vec!["Artist A Feat. Artist B".into()],
            album: None,
            duration_ms: Some(200_000),
            isrc: Some("US-QX9-13-00105".into()),
            explicit: None,
        };
        let mut c1 = cand(
            "c1",
            "Stay Alive (Demons)",
            &["Artist A", "Artist B"],
            200_000,
        );
        c1.isrc = Some("USQX91300105".into());
        let res = rank_candidates(&target, &[c1], None);
        assert!(matches!(
            res.decision,
            MatchDecision::AutoAccept {
                candidate_index: 0,
                ..
            }
        ));

        // 3-way AudioVerificationOutcome resolution.
        let mut web = cand(
            "web1",
            "Stay Alive (Demons)",
            &["Artist A", "Artist B"],
            200_000,
        );
        web.edition_hints
            .labels
            .push("requires_audio_verification".into());
        let fallback = cand(
            "fb1",
            "Stay Alive (Demons)",
            &["Artist A", "Artist B"],
            201_000,
        );
        let verif_outcome = rank_candidates(&target, &[web, fallback], None);
        assert!(matches!(
            verif_outcome.decision,
            MatchDecision::NeedsAudioVerification {
                candidate_index: 0,
                ..
            }
        ));
        assert!(matches!(
            apply_audio_verification(&verif_outcome, AudioVerificationOutcome::Matched),
            MatchDecision::AutoAccept {
                candidate_index: 0,
                ..
            }
        ));
        assert!(matches!(
            apply_audio_verification(&verif_outcome, AudioVerificationOutcome::Unavailable),
            MatchDecision::NeedsReview {
                candidate_index: 0,
                ..
            }
        ));
        assert!(matches!(
            apply_audio_verification(&verif_outcome, AudioVerificationOutcome::Rejected),
            MatchDecision::AutoAccept {
                candidate_index: 1,
                ..
            }
        ));
    }
}
