//! 306-track matching benchmark verifying >= 97% auto-accept and < 0.5% false accept.

use std::path::PathBuf;

use serde::Deserialize;
use vehicoule_contract::{EditionHints, TrackCandidate};
use vehicoule_core::matcher::{MatchDecision, MatchTarget, rank_candidates};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct BenchmarkFile {
    tracks: Vec<BenchmarkTrack>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct BenchmarkTrack {
    index: usize,
    category: String,
    target: BenchmarkTarget,
    candidates: Vec<BenchmarkCandidate>,
    ground_truth: GroundTruth,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct BenchmarkTarget {
    title: String,
    artists: Vec<String>,
    album: Option<String>,
    duration_ms: Option<u64>,
    isrc: Option<String>,
    explicit: Option<bool>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct BenchmarkCandidate {
    provider_id: String,
    title: String,
    artists: Vec<String>,
    album: Option<String>,
    duration_ms: Option<u64>,
    isrc: Option<String>,
    edition_hints: EditionHints,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct GroundTruth {
    has_correct_candidate: bool,
    acceptable_candidate_ids: Vec<String>,
}

#[test]
fn benchmark_306_meets_auto_accept_and_false_accept_targets() {
    let fixture_path =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/benchmark_306_replay.json");
    let raw = std::fs::read_to_string(&fixture_path).expect("read benchmark fixture");
    let bench: BenchmarkFile = serde_json::from_str(&raw).expect("parse benchmark fixture");
    assert_eq!(bench.tracks.len(), 306);

    let mut total_with_correct = 0usize;
    let mut correct_auto_accept = 0usize;
    let mut false_auto_accept = 0usize;
    let mut missed_details = Vec::new();
    let mut false_details = Vec::new();

    for track in &bench.tracks {
        let target = MatchTarget {
            title: track.target.title.clone(),
            artists: track.target.artists.clone(),
            album: track.target.album.clone(),
            duration_ms: track.target.duration_ms,
            isrc: track.target.isrc.clone(),
            explicit: track.target.explicit,
        };
        let candidates: Vec<TrackCandidate> = track
            .candidates
            .iter()
            .map(|c| TrackCandidate {
                provider_id: c.provider_id.clone(),
                title: c.title.clone(),
                artists: c.artists.clone(),
                album: c.album.clone(),
                duration_ms: c.duration_ms,
                isrc: c.isrc.clone(),
                artwork_url: None,
                edition_hints: c.edition_hints.clone(),
            })
            .collect();

        if track.ground_truth.has_correct_candidate {
            total_with_correct += 1;
        }

        let outcome = rank_candidates(&target, &candidates, None);
        if let MatchDecision::AutoAccept {
            candidate_index,
            score,
        } = outcome.decision
        {
            let chosen_id = &candidates[candidate_index].provider_id;
            if track
                .ground_truth
                .acceptable_candidate_ids
                .contains(chosen_id)
            {
                correct_auto_accept += 1;
            } else {
                false_auto_accept += 1;
                false_details.push(format!(
                    "#{} [{}] '{}' -> wrong '{}' (score {:.3}, expected {:?})",
                    track.index,
                    track.category,
                    track.target.title,
                    chosen_id,
                    score,
                    track.ground_truth.acceptable_candidate_ids
                ));
            }
        } else if track.ground_truth.has_correct_candidate {
            missed_details.push(format!(
                "#{} [{}] '{}' -> {:?} (top={:?})",
                track.index,
                track.category,
                track.target.title,
                outcome.decision,
                outcome.ranked.first().map(|r| (&r.provider_id, r.score))
            ));
        }
    }

    let auto_accept_rate = correct_auto_accept as f64 / total_with_correct as f64;
    let false_accept_rate = false_auto_accept as f64 / bench.tracks.len() as f64;

    eprintln!(
        "Matcher benchmark: {correct_auto_accept}/{total_with_correct} ({:.2}%) auto-accept, \
         {false_auto_accept}/{} ({:.2}%) false-accept",
        auto_accept_rate * 100.0,
        bench.tracks.len(),
        false_accept_rate * 100.0
    );
    if !false_details.is_empty() {
        eprintln!("False accepts:\n  {}", false_details.join("\n  "));
    }
    if !missed_details.is_empty() {
        eprintln!(
            "Missed ({}):\n  {}",
            missed_details.len(),
            missed_details
                .iter()
                .take(20)
                .cloned()
                .collect::<Vec<_>>()
                .join("\n  ")
        );
    }

    assert!(
        auto_accept_rate >= 0.97,
        "auto-accept rate {:.2}% below 97.00% target ({correct_auto_accept}/{total_with_correct})",
        auto_accept_rate * 100.0
    );
    assert!(
        false_accept_rate < 0.005,
        "false-accept rate {:.2}% exceeds 0.50% limit ({false_auto_accept}/{})",
        false_accept_rate * 100.0,
        bench.tracks.len()
    );
}
