//! Pure-Rust acoustic fingerprint extractor/comparator and WAV-to-8 kHz mono PCM decoder
//! (`docs/PLAN.md` §2 & `CONTRACT.md` §5).
//!
//! Compares 16-band log-compressed spectral-flux onsets at 8 kHz over a consistent lag and
//! tight tempo tolerance, enforcing both global alignment and 3-section consistency so spliced,
//! speed-altered, or mismatched recordings are rejected while valid gain-scaled or mildly noisy
//! matches pass.

use std::f64::consts::PI;
use std::time::Duration;

use crate::error::CoreError;
use crate::matcher::AudioVerificationOutcome;

/// Canonical mono sample rate (Hz) used by the acoustic fingerprint comparator.
pub const FINGERPRINT_SAMPLE_RATE: u32 = 8_000;

const FRAME_SIZE: usize = 1_024;
const HOP_SIZE: usize = 160;
const NUM_BANDS: usize = 16;
const MIN_REFERENCE_FRAMES: usize = 75; // ~1.6 s of audio (25 frames per section)
const WHITEN_RADIUS: usize = 8; // ±160 ms local moving-mean window
const TOP_LAG_CANDIDATES: usize = 12;
const MIN_RMS_FLOOR: f64 = 1e-5;
const MIN_ENVELOPE_ENERGY: f64 = 1e-6;
const DEFAULT_REFERENCE_DECODE_CAP: Duration = Duration::from_secs(35);
const DEFAULT_CANDIDATE_DECODE_CAP: Duration = Duration::from_secs(120);

/// Tunable thresholds for [`AudioFingerprint::compare`] and [`compare_pcm_with_config`].
#[derive(Debug, Clone)]
pub struct FingerprintConfig {
    /// Minimum multi-band correlation required across the full aligned excerpt.
    pub min_global_score: f64,
    /// Minimum correlation required on every one of the 3 contiguous excerpt sections.
    pub min_section_score: f64,
    /// Maximum tolerated difference between reference duration and tempo-adjusted candidate
    /// duration (milliseconds). `None` skips duration-residual rejection (e.g. for official
    /// music videos with cinematic intros/outros per `CONTRACT.md` §5).
    pub max_duration_residual_ms: Option<f64>,
    /// Fine tempo ratios evaluated when `1.000×` does not clear thresholds.
    pub tempo_ratios: Vec<f64>,
    /// Maximum audio duration decoded from the reference source.
    pub reference_decode_cap: Duration,
    /// Maximum audio duration decoded from the candidate source.
    pub candidate_decode_cap: Duration,
}

impl Default for FingerprintConfig {
    fn default() -> Self {
        Self {
            min_global_score: 0.60,
            min_section_score: 0.55,
            max_duration_residual_ms: Some(8_000.0),
            tempo_ratios: vec![0.990, 0.994, 0.997, 1.003, 1.006, 1.010],
            reference_decode_cap: DEFAULT_REFERENCE_DECODE_CAP,
            candidate_decode_cap: DEFAULT_CANDIDATE_DECODE_CAP,
        }
    }
}

/// Decoded 8 kHz mono PCM excerpt ready for [`AudioFingerprint::extract`].
#[derive(Debug, Clone)]
pub struct DecodedAudioExcerpt {
    pub samples_8khz: Vec<f32>,
    /// Full recording duration reported by the container/decoder when known, even if decoding
    /// stopped at `max_duration`.
    pub total_duration_ms: Option<u64>,
}

/// Reusable 16-band log-spectral-flux acoustic fingerprint extracted from 8 kHz mono PCM.
///
/// Extract once for a reference preview and call [`AudioFingerprint::compare`] against multiple
/// candidate recordings without repeating reference STFT extraction.
#[derive(Debug, Clone)]
pub struct AudioFingerprint {
    num_frames: usize,
    /// Flat `[frame * NUM_BANDS + band]` locally whitened positive spectral flux.
    bands: Vec<f64>,
    /// 1D summed onset envelope (zero-mean) used for O(N log N) FFT lag discovery.
    onset_1d: Vec<f64>,
    total_energy: f64,
}

impl AudioFingerprint {
    /// Extracts a reusable onset fingerprint from 8 kHz mono `f32` PCM samples.
    ///
    /// Returns `None` when the buffer contains non-finite samples, is shorter than one flux frame,
    /// or falls below the silence RMS floor.
    pub fn extract(samples_8khz: &[f32]) -> Option<Self> {
        if !all_finite(samples_8khz) {
            return None;
        }
        extract_onset_features(samples_8khz)
    }

    /// Number of 20 ms onset frames in this fingerprint.
    pub fn num_frames(&self) -> usize {
        self.num_frames
    }

    /// Extracts a candidate fingerprint from 8 kHz mono PCM and compares it against `self`,
    /// preserving the distinction between a too-short/non-finite candidate (`Unavailable`) and
    /// a silent/degenerate candidate (`Rejected`).
    pub fn compare_candidate_pcm(
        &self,
        candidate_8khz: &[f32],
        reference_duration_ms: u64,
        candidate_duration_ms: u64,
        config: &FingerprintConfig,
    ) -> AudioVerificationOutcome {
        if reference_duration_ms == 0 || candidate_duration_ms == 0 || !all_finite(candidate_8khz) {
            return AudioVerificationOutcome::Unavailable;
        }
        if self.num_frames < MIN_REFERENCE_FRAMES || self.total_energy <= MIN_ENVELOPE_ENERGY {
            return AudioVerificationOutcome::Unavailable;
        }
        let min_candidate_frames = ((self.num_frames * 4) / 5).max(MIN_REFERENCE_FRAMES);
        let Some(cand_fp) = Self::extract(candidate_8khz) else {
            return if frame_count(candidate_8khz.len()) < min_candidate_frames {
                AudioVerificationOutcome::Unavailable
            } else {
                AudioVerificationOutcome::Rejected
            };
        };
        self.compare(
            &cand_fp,
            reference_duration_ms,
            candidate_duration_ms,
            config,
        )
    }

    /// Compares this reference fingerprint against `candidate` using `config`.
    pub fn compare(
        &self,
        candidate: &Self,
        reference_duration_ms: u64,
        candidate_duration_ms: u64,
        config: &FingerprintConfig,
    ) -> AudioVerificationOutcome {
        if reference_duration_ms == 0 || candidate_duration_ms == 0 {
            return AudioVerificationOutcome::Unavailable;
        }
        if self.num_frames < MIN_REFERENCE_FRAMES || self.total_energy <= MIN_ENVELOPE_ENERGY {
            return AudioVerificationOutcome::Unavailable;
        }
        let min_candidate_frames = ((self.num_frames * 4) / 5).max(MIN_REFERENCE_FRAMES);
        if candidate.num_frames < min_candidate_frames {
            return AudioVerificationOutcome::Unavailable;
        }
        if candidate.total_energy <= MIN_ENVELOPE_ENERGY {
            return AudioVerificationOutcome::Rejected;
        }

        let ref_ms = reference_duration_ms as f64;
        let cand_ms = candidate_duration_ms as f64;
        let duration_ok = |tempo: f64| match config.max_duration_residual_ms {
            Some(max_ms) => (ref_ms - cand_ms * tempo).abs() <= max_ms,
            None => true,
        };

        // Evaluate natural 1.000x tempo first; accept immediately if it satisfies thresholds.
        if duration_ok(1.0) {
            let score = best_alignment_score(self, candidate);
            if score.passes(config.min_global_score, config.min_section_score) {
                return AudioVerificationOutcome::Matched;
            }
        }

        // Fine tempo sweep inside natural drift bounds (e.g. 0.990..=1.010).
        for &tempo in &config.tempo_ratios {
            if !(tempo.is_finite() && tempo > 0.0) || !duration_ok(tempo) {
                continue;
            }
            let Some(stretched) = resample_features(self, tempo) else {
                continue;
            };
            if stretched.num_frames < MIN_REFERENCE_FRAMES {
                continue;
            }
            let score = best_alignment_score(&stretched, candidate);
            if score.passes(config.min_global_score, config.min_section_score) {
                return AudioVerificationOutcome::Matched;
            }
        }

        AudioVerificationOutcome::Rejected
    }
}

/// Compares a reference 8 kHz mono excerpt against a candidate 8 kHz mono excerpt using default
/// [`FingerprintConfig`] thresholds.
///
/// Returns [`AudioVerificationOutcome::Unavailable`] when preconditions fail before any
/// correlation runs (missing/zero durations, non-finite samples, excerpt too short, or silent
/// reference). Returns [`AudioVerificationOutcome::Matched`] only when global correlation,
/// all 3 contiguous sub-section correlations, and tempo-adjusted duration residual pass.
pub fn compare_pcm(
    reference: &[f32],
    candidate: &[f32],
    reference_duration_ms: u64,
    candidate_duration_ms: u64,
) -> AudioVerificationOutcome {
    compare_pcm_with_config(
        reference,
        candidate,
        reference_duration_ms,
        candidate_duration_ms,
        &FingerprintConfig::default(),
    )
}

/// Compares a reference 8 kHz mono excerpt against a candidate 8 kHz mono excerpt with explicit
/// [`FingerprintConfig`] thresholds.
pub fn compare_pcm_with_config(
    reference: &[f32],
    candidate: &[f32],
    reference_duration_ms: u64,
    candidate_duration_ms: u64,
    config: &FingerprintConfig,
) -> AudioVerificationOutcome {
    let Some(ref_fp) = AudioFingerprint::extract(reference) else {
        return AudioVerificationOutcome::Unavailable;
    };
    ref_fp.compare_candidate_pcm(
        candidate,
        reference_duration_ms,
        candidate_duration_ms,
        config,
    )
}

/// Decodes a 16-bit PCM RIFF/WAVE buffer (mono or multi-channel, `>= 8 kHz`) into 8 kHz mono
/// `f32` samples in `[-1.0, 1.0]`.
pub fn decode_wav_to_mono_8khz(
    bytes: &[u8],
    max_duration: Option<Duration>,
) -> Result<DecodedAudioExcerpt, CoreError> {
    if bytes.len() < 44 || &bytes[0..4] != b"RIFF" || &bytes[8..12] != b"WAVE" {
        return Err(CoreError::Playback("invalid WAV header".into()));
    }

    let (mut pos, mut channels, mut sample_rate, mut fmt_ok, mut data_slice) =
        (12usize, 0u16, 0u32, false, None);
    while pos + 8 <= bytes.len() {
        let chunk_id = &bytes[pos..pos + 4];
        let chunk_size = u32::from_le_bytes(bytes[pos + 4..pos + 8].try_into().unwrap()) as usize;
        pos += 8;
        let chunk = &bytes[pos..pos + chunk_size.min(bytes.len().saturating_sub(pos))];
        if chunk_id == b"fmt " && chunk.len() >= 16 {
            let raw_tag = u16::from_le_bytes(chunk[0..2].try_into().unwrap());
            let tag = if raw_tag == 0xFFFE && chunk.len() >= 40 {
                u16::from_le_bytes(chunk[24..26].try_into().unwrap())
            } else {
                raw_tag
            };
            channels = u16::from_le_bytes(chunk[2..4].try_into().unwrap());
            sample_rate = u32::from_le_bytes(chunk[4..8].try_into().unwrap());
            let bits = u16::from_le_bytes(chunk[14..16].try_into().unwrap());
            if tag != 1 || bits != 16 {
                return Err(CoreError::Playback(format!(
                    "unsupported WAV format tag={tag} bits={bits}"
                )));
            }
            fmt_ok = true;
        } else if chunk_id == b"data" {
            data_slice = Some(chunk);
            if fmt_ok {
                break;
            }
        }
        pos = pos.saturating_add(chunk_size.saturating_add(chunk_size & 1));
    }

    if !fmt_ok {
        return Err(CoreError::Playback("WAV missing fmt chunk".into()));
    }
    let data = data_slice.ok_or_else(|| CoreError::Playback("WAV missing data chunk".into()))?;
    if channels == 0 || channels > 8 || sample_rate < FINGERPRINT_SAMPLE_RATE {
        return Err(CoreError::Playback(
            "unsupported WAV channel count or sample rate".into(),
        ));
    }

    let ch_count = usize::from(channels);
    let frame_bytes = 2 * ch_count;
    let total_frames = data.len() / frame_bytes;
    let total_duration_ms = (total_frames > 0)
        .then(|| ((total_frames as u128 * 1_000) / u128::from(sample_rate)) as u64);
    let max_frames = max_duration
        .map(|d| ((d.as_secs_f64() * f64::from(sample_rate)).ceil() as usize).min(total_frames))
        .unwrap_or(total_frames);

    let inv_scale = 1.0_f32 / (32_768.0 * f32::from(channels));
    let mono: Vec<f32> = data[..max_frames * frame_bytes]
        .chunks_exact(frame_bytes)
        .map(|frame| {
            let sum: f32 = frame
                .as_chunks::<2>()
                .0
                .iter()
                .map(|&b| f32::from(i16::from_le_bytes(b)))
                .sum();
            sum * inv_scale
        })
        .collect();

    Ok(DecodedAudioExcerpt {
        samples_8khz: downsample_mono_to_8khz(&mono, sample_rate),
        total_duration_ms,
    })
}

// =============================================================================
// Internal DSP: Hann window, radix-2 FFT, 16-band log spectral flux, alignment
// =============================================================================

#[derive(Debug, Clone, Copy, Default)]
struct AlignmentScore {
    global: f64,
    min_section: f64,
}

impl AlignmentScore {
    fn passes(self, min_global: f64, min_section: f64) -> bool {
        self.global >= min_global && self.min_section >= min_section
    }
}

fn all_finite(samples: &[f32]) -> bool {
    samples.iter().all(|s| s.is_finite())
}

fn frame_count(sample_len: usize) -> usize {
    if sample_len < FRAME_SIZE + HOP_SIZE {
        return 0;
    }
    let stft_frames = 1 + (sample_len - FRAME_SIZE) / HOP_SIZE;
    stft_frames.saturating_sub(1)
}

fn band_edges() -> [usize; NUM_BANDS + 1] {
    let mut edges = [0usize; NUM_BANDS + 1];
    let ratio = (460.0_f64 / 4.0_f64).ln();
    let mut prev = 0usize;
    for (i, slot) in edges.iter_mut().enumerate() {
        let mut edge = (4.0 * (ratio * (i as f64) / (NUM_BANDS as f64)).exp()).round() as usize;
        if i > 0 && edge <= prev {
            edge = prev + 1;
        }
        let clamped = edge.min(FRAME_SIZE / 2);
        *slot = clamped;
        prev = clamped;
    }
    edges
}

fn hann_window() -> [f64; FRAME_SIZE] {
    let mut win = [0.0_f64; FRAME_SIZE];
    let denom = (FRAME_SIZE - 1) as f64;
    for (i, slot) in win.iter_mut().enumerate() {
        *slot = 0.5 * (1.0 - (2.0 * PI * (i as f64) / denom).cos());
    }
    win
}

fn extract_onset_features(samples: &[f32]) -> Option<AudioFingerprint> {
    if samples.len() < FRAME_SIZE + HOP_SIZE {
        return None;
    }
    let mean_sq = samples
        .iter()
        .map(|&s| {
            let v = f64::from(s);
            v * v
        })
        .sum::<f64>()
        / (samples.len() as f64);
    let rms = mean_sq.sqrt();
    if !rms.is_finite() || rms < MIN_RMS_FLOOR {
        return None;
    }
    let inv_rms = 1.0 / rms;

    let stft_frames = 1 + (samples.len() - FRAME_SIZE) / HOP_SIZE;
    let num_frames = stft_frames - 1;
    let edges = band_edges();
    let window = hann_window();

    let mut re = vec![0.0_f64; FRAME_SIZE];
    let mut im = vec![0.0_f64; FRAME_SIZE];
    let mut prev_log = [0.0_f64; NUM_BANDS];
    let mut raw_flux = vec![0.0_f64; num_frames * NUM_BANDS];
    let inv_fft = 1.0 / (FRAME_SIZE as f64);

    for frame_idx in 0..stft_frames {
        let start = frame_idx * HOP_SIZE;
        for i in 0..FRAME_SIZE {
            re[i] = f64::from(samples[start + i]) * inv_rms * window[i];
            im[i] = 0.0;
        }
        fft_in_place(&mut re, &mut im, false);

        let mut cur_log = [0.0_f64; NUM_BANDS];
        for b in 0..NUM_BANDS {
            let lo = edges[b];
            let hi = edges[b + 1];
            let mut sum_sq = 0.0_f64;
            for k in lo..hi {
                sum_sq += re[k] * re[k] + im[k] * im[k];
            }
            let mean_mag = (sum_sq / ((hi - lo).max(1) as f64)).sqrt() * inv_fft;
            cur_log[b] = (1.0 + 100.0 * mean_mag).ln();
        }

        if frame_idx > 0 {
            let out_row = (frame_idx - 1) * NUM_BANDS;
            for b in 0..NUM_BANDS {
                raw_flux[out_row + b] = (cur_log[b] - prev_log[b]).max(0.0);
            }
        }
        prev_log = cur_log;
    }

    // Local moving-mean whitening per band removes stationary spectral floors and highlights
    // rhythmic and harmonic transitions.
    let mut bands = vec![0.0_f64; num_frames * NUM_BANDS];
    let mut onset_1d = vec![0.0_f64; num_frames];
    let mut total_energy = 0.0_f64;

    for b in 0..NUM_BANDS {
        let mut prefix = vec![0.0_f64; num_frames + 1];
        for t in 0..num_frames {
            prefix[t + 1] = prefix[t] + raw_flux[t * NUM_BANDS + b];
        }
        for t in 0..num_frames {
            let lo = t.saturating_sub(WHITEN_RADIUS);
            let hi = (t + WHITEN_RADIUS + 1).min(num_frames);
            let local_mean = (prefix[hi] - prefix[lo]) / ((hi - lo) as f64);
            let whitened = raw_flux[t * NUM_BANDS + b] - local_mean;
            bands[t * NUM_BANDS + b] = whitened;
            onset_1d[t] += whitened.max(0.0);
            total_energy += whitened * whitened;
        }
    }

    Some(finalize_fingerprint(
        num_frames,
        bands,
        onset_1d,
        total_energy,
    ))
}

fn finalize_fingerprint(
    num_frames: usize,
    bands: Vec<f64>,
    mut onset_1d: Vec<f64>,
    total_energy: f64,
) -> AudioFingerprint {
    let mean_1d = onset_1d.iter().sum::<f64>() / (num_frames as f64);
    for v in &mut onset_1d {
        *v -= mean_1d;
    }
    AudioFingerprint {
        num_frames,
        bands,
        onset_1d,
        total_energy,
    }
}

fn resample_features(src: &AudioFingerprint, tempo: f64) -> Option<AudioFingerprint> {
    let dst_frames = ((src.num_frames as f64) / tempo).round() as usize;
    if dst_frames < MIN_REFERENCE_FRAMES {
        return None;
    }
    let mut bands = vec![0.0_f64; dst_frames * NUM_BANDS];
    let mut onset_1d = vec![0.0_f64; dst_frames];
    let mut total_energy = 0.0_f64;
    let last_src = (src.num_frames - 1) as f64;

    for t in 0..dst_frames {
        let pos = ((t as f64) * tempo).min(last_src);
        let i0 = pos.floor() as usize;
        let i1 = (i0 + 1).min(src.num_frames - 1);
        let frac = pos - (i0 as f64);
        let mut s1 = 0.0_f64;
        for b in 0..NUM_BANDS {
            let v0 = src.bands[i0 * NUM_BANDS + b];
            let v1 = src.bands[i1 * NUM_BANDS + b];
            let v = v0 + (v1 - v0) * frac;
            bands[t * NUM_BANDS + b] = v;
            s1 += v.max(0.0);
            total_energy += v * v;
        }
        onset_1d[t] = s1;
    }
    Some(finalize_fingerprint(
        dst_frames,
        bands,
        onset_1d,
        total_energy,
    ))
}

fn best_alignment_score(
    reference: &AudioFingerprint,
    candidate: &AudioFingerprint,
) -> AlignmentScore {
    let m = reference.num_frames;
    let n = candidate.num_frames;
    let min_overlap = ((m * 4) / 5).max(MIN_REFERENCE_FRAMES);
    let max_margin = (m / 8) as isize;
    let min_lag = -max_margin;
    let max_lag = (n as isize) - (m as isize) + max_margin;
    if max_lag < min_lag {
        return AlignmentScore::default();
    }

    let peaks = find_top_lags_fft(&reference.onset_1d, &candidate.onset_1d, min_lag, max_lag);
    let mut best = AlignmentScore::default();

    for peak_lag in peaks {
        for delta in -1isize..=1isize {
            let lag = peak_lag + delta;
            if lag < min_lag || lag > max_lag {
                continue;
            }
            let score = score_multiband_at_lag(reference, candidate, lag, min_overlap);
            if score.global > best.global
                || ((score.global - best.global).abs() < 1e-9
                    && score.min_section > best.min_section)
            {
                best = score;
            }
        }
    }
    best
}

fn find_top_lags_fft(
    ref_1d: &[f64],
    cand_1d: &[f64],
    min_lag: isize,
    max_lag: isize,
) -> Vec<isize> {
    let m = ref_1d.len();
    let n = cand_1d.len();
    let fft_len = (m + n).next_power_of_two();

    let mut cand_re = vec![0.0_f64; fft_len];
    let mut cand_im = vec![0.0_f64; fft_len];
    cand_re[..n].copy_from_slice(cand_1d);

    let mut ref_re = vec![0.0_f64; fft_len];
    let mut ref_im = vec![0.0_f64; fft_len];
    ref_re[..m].copy_from_slice(ref_1d);

    fft_in_place(&mut cand_re, &mut cand_im, false);
    fft_in_place(&mut ref_re, &mut ref_im, false);

    // Cross-correlation: IFFT(FFT(cand) * conj(FFT(ref))).
    for i in 0..fft_len {
        let cr = cand_re[i];
        let ci = cand_im[i];
        let rr = ref_re[i];
        let ri = ref_im[i];
        cand_re[i] = cr * rr + ci * ri;
        cand_im[i] = ci * rr - cr * ri;
    }
    fft_in_place(&mut cand_re, &mut cand_im, true);

    // Collect valid lag scores with local non-maximum suppression (±5 frames = ±100 ms).
    let mut candidates: Vec<(isize, f64)> =
        Vec::with_capacity((max_lag - min_lag + 1).max(0) as usize);
    for lag in min_lag..=max_lag {
        let idx = if lag >= 0 {
            lag as usize
        } else {
            (fft_len as isize + lag) as usize
        };
        let val = cand_re[idx];
        if val.is_finite() {
            candidates.push((lag, val));
        }
    }
    candidates.sort_by(|a, b| b.1.total_cmp(&a.1));

    let mut selected = Vec::with_capacity(TOP_LAG_CANDIDATES);
    for (lag, _) in candidates {
        if selected
            .iter()
            .all(|&chosen: &isize| (chosen - lag).abs() > 5)
        {
            selected.push(lag);
            if selected.len() >= TOP_LAG_CANDIDATES {
                break;
            }
        }
    }
    selected
}

fn score_multiband_at_lag(
    reference: &AudioFingerprint,
    candidate: &AudioFingerprint,
    lag: isize,
    min_overlap: usize,
) -> AlignmentScore {
    let ref_start = (-lag).max(0) as usize;
    let cand_start = lag.max(0) as usize;
    let ref_rem = reference.num_frames.saturating_sub(ref_start);
    let cand_rem = candidate.num_frames.saturating_sub(cand_start);
    let overlap = ref_rem.min(cand_rem);
    if overlap < min_overlap {
        return AlignmentScore::default();
    }

    let global = cosine_slice(reference, candidate, ref_start, cand_start, overlap);
    let sec_len = overlap / 3;
    if sec_len == 0 {
        return AlignmentScore::default();
    }
    let s0 = cosine_slice(reference, candidate, ref_start, cand_start, sec_len);
    let s1 = cosine_slice(
        reference,
        candidate,
        ref_start + sec_len,
        cand_start + sec_len,
        sec_len,
    );
    let s2 = cosine_slice(
        reference,
        candidate,
        ref_start + 2 * sec_len,
        cand_start + 2 * sec_len,
        overlap - 2 * sec_len,
    );

    AlignmentScore {
        global,
        min_section: s0.min(s1).min(s2),
    }
}

fn cosine_slice(
    reference: &AudioFingerprint,
    candidate: &AudioFingerprint,
    ref_start: usize,
    cand_start: usize,
    len: usize,
) -> f64 {
    let mut dot = 0.0_f64;
    let mut nr = 0.0_f64;
    let mut nc = 0.0_f64;
    for t in 0..len {
        let r_off = (ref_start + t) * NUM_BANDS;
        let c_off = (cand_start + t) * NUM_BANDS;
        for b in 0..NUM_BANDS {
            let rv = reference.bands[r_off + b];
            let cv = candidate.bands[c_off + b];
            dot += rv * cv;
            nr += rv * rv;
            nc += cv * cv;
        }
    }
    let denom = (nr * nc).sqrt();
    if denom <= 1e-12 {
        0.0
    } else {
        (dot / denom).clamp(-1.0, 1.0)
    }
}

/// In-place iterative radix-2 Cooley-Tukey FFT (`len` must be a power of two).
fn fft_in_place(re: &mut [f64], im: &mut [f64], inverse: bool) {
    let n = re.len();
    debug_assert_eq!(n, im.len());
    debug_assert!(n.is_power_of_two());

    // Bit-reversal permutation.
    let mut j = 0usize;
    for i in 1..n {
        let mut bit = n >> 1;
        while j & bit != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j ^= bit;
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
    }

    let sign = if inverse { 1.0_f64 } else { -1.0_f64 };
    let mut len = 2usize;
    while len <= n {
        let half = len >> 1;
        let ang = sign * 2.0 * PI / (len as f64);
        let wlen_re = ang.cos();
        let wlen_im = ang.sin();
        let mut i = 0usize;
        while i < n {
            let mut w_re = 1.0_f64;
            let mut w_im = 0.0_f64;
            for k in 0..half {
                let u_re = re[i + k];
                let u_im = im[i + k];
                let v_re = re[i + k + half] * w_re - im[i + k + half] * w_im;
                let v_im = re[i + k + half] * w_im + im[i + k + half] * w_re;
                re[i + k] = u_re + v_re;
                im[i + k] = u_im + v_im;
                re[i + k + half] = u_re - v_re;
                im[i + k + half] = u_im - v_im;
                let next_w_re = w_re * wlen_re - w_im * wlen_im;
                w_im = w_re * wlen_im + w_im * wlen_re;
                w_re = next_w_re;
            }
            i += len;
        }
        len <<= 1;
    }

    if inverse {
        let inv_n = 1.0 / (n as f64);
        for v in re.iter_mut() {
            *v *= inv_n;
        }
        for v in im.iter_mut() {
            *v *= inv_n;
        }
    }
}

fn downsample_mono_to_8khz(mono: &[f32], src_rate: u32) -> Vec<f32> {
    if mono.is_empty() || src_rate == FINGERPRINT_SAMPLE_RATE {
        return mono.to_vec();
    }
    let ratio = f64::from(src_rate) / f64::from(FINGERPRINT_SAMPLE_RATE);
    let out_len = ((mono.len() as f64) / ratio).floor() as usize;
    let half_width = (ratio * 0.5).ceil() as usize;
    (0..out_len)
        .map(|i| {
            let center = ((i as f64 + 0.5) * ratio).floor() as usize;
            let lo = center.saturating_sub(half_width);
            let hi = (center + half_width + 1).min(mono.len());
            mono[lo..hi].iter().copied().sum::<f32>() / ((hi - lo) as f32)
        })
        .collect()
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    /// Synthesizes a deterministic music-like broadband signal with percussive transients and
    /// evolving multi-harmonic melodies across the 8 kHz spectrum.
    pub(crate) fn synth_music(seed: u64, duration_secs: f64, sample_rate: u32) -> Vec<f32> {
        let len = (duration_secs * f64::from(sample_rate)).round() as usize;
        let mut out = vec![0.0_f32; len];
        let mut rng = seed ^ 0x9E37_79B9_7F4A_7C15;
        let mut next_u64 = || {
            rng ^= rng << 13;
            rng ^= rng >> 7;
            rng ^= rng << 17;
            rng
        };

        let mut events = Vec::new();
        let mut t = 0.05_f64;
        while t < duration_secs {
            let f0 = 110.0 + ((next_u64() % 440) as f64);
            let f1 = 600.0 + ((next_u64() % 1800) as f64);
            let decay = 0.08 + ((next_u64() % 180) as f64) / 1_000.0;
            let amp = 0.35 + ((next_u64() % 50) as f64) / 100.0;
            let burst = (next_u64() % 3) == 0;
            events.push((t, f0, f1, decay, amp, burst));
            t += 0.16 + ((next_u64() % 260) as f64) / 1_000.0;
        }

        let sr = f64::from(sample_rate);
        for (idx, slot) in out.iter_mut().enumerate() {
            let sec = (idx as f64) / sr;
            let mut v = 0.0_f64;
            for &(start, f0, f1, decay, amp, burst) in &events {
                if sec >= start && sec < start + 0.6 {
                    let dt = sec - start;
                    let env = (-dt / decay).exp() * (1.0 - (-dt / 0.004).exp());
                    v += amp
                        * env
                        * ((2.0 * PI * f0 * dt).sin()
                            + 0.55 * (2.0 * PI * (f0 * 2.0) * dt).sin()
                            + 0.35 * (2.0 * PI * f1 * dt).sin());
                    if burst && dt < 0.03 {
                        let noise = (((idx as u64).wrapping_mul(2_654_435_761) >> 16) % 1000)
                            as f64
                            / 500.0
                            - 1.0;
                        v += 0.45 * amp * (-dt / 0.012).exp() * noise;
                    }
                }
            }
            *slot = (v * 0.4).clamp(-1.0, 1.0) as f32;
        }
        out
    }

    fn time_stretch(samples: &[f32], factor: f64) -> Vec<f32> {
        let out_len = ((samples.len() as f64) / factor).floor() as usize;
        let last = samples.len().saturating_sub(1);
        (0..out_len)
            .map(|i| {
                let pos = (i as f64) * factor;
                let idx = (pos.floor() as usize).min(last);
                let next = (idx + 1).min(last);
                let frac = (pos - (idx as f64)) as f32;
                samples[idx] + (samples[next] - samples[idx]) * frac
            })
            .collect()
    }

    pub(crate) fn encode_wav_i16(samples: &[f32], sample_rate: u32, channels: u16) -> Vec<u8> {
        let data_bytes = (samples.len() * usize::from(channels) * 2) as u32;
        let mut buf = Vec::with_capacity(44 + data_bytes as usize);
        buf.extend_from_slice(b"RIFF");
        buf.extend_from_slice(&(36 + data_bytes).to_le_bytes());
        buf.extend_from_slice(b"WAVE");
        buf.extend_from_slice(b"fmt ");
        buf.extend_from_slice(&16u32.to_le_bytes());
        buf.extend_from_slice(&1u16.to_le_bytes());
        buf.extend_from_slice(&channels.to_le_bytes());
        buf.extend_from_slice(&sample_rate.to_le_bytes());
        let byte_rate = sample_rate * u32::from(channels) * 2;
        buf.extend_from_slice(&byte_rate.to_le_bytes());
        buf.extend_from_slice(&(channels * 2).to_le_bytes());
        buf.extend_from_slice(&16u16.to_le_bytes());
        buf.extend_from_slice(b"data");
        buf.extend_from_slice(&data_bytes.to_le_bytes());
        for &s in samples {
            let pcm = (s.clamp(-1.0, 1.0) * 32_767.0).round() as i16;
            for _ in 0..channels {
                buf.extend_from_slice(&pcm.to_le_bytes());
            }
        }
        buf
    }

    pub(crate) fn synth_music_wav_slice(
        seed: u64,
        duration_secs: f64,
        slice_start_secs: f64,
        slice_len_secs: f64,
    ) -> Vec<u8> {
        let pcm = synth_music(seed, duration_secs, FINGERPRINT_SAMPLE_RATE);
        let sr = f64::from(FINGERPRINT_SAMPLE_RATE);
        let lo = (slice_start_secs * sr).round() as usize;
        let hi = ((slice_start_secs + slice_len_secs) * sr)
            .round()
            .min(pcm.len() as f64) as usize;
        encode_wav_i16(&pcm[lo..hi], FINGERPRINT_SAMPLE_RATE, 1)
    }

    #[test]
    fn matches_offset_gain_scaled_and_lightly_noisy_excerpt() {
        let full = synth_music(42, 24.0, FINGERPRINT_SAMPLE_RATE);
        let preview_start = 7 * FINGERPRINT_SAMPLE_RATE as usize;
        let preview_len = 8 * FINGERPRINT_SAMPLE_RATE as usize;
        let preview: Vec<f32> = full[preview_start..preview_start + preview_len]
            .iter()
            .enumerate()
            .map(|(i, &s)| {
                let jitter =
                    ((((i as u64).wrapping_mul(1_103_515_245) >> 16) % 200) as f32 / 100.0 - 1.0)
                        * 0.008;
                ((s + jitter) * 0.25).clamp(-1.0, 1.0)
            })
            .collect();

        assert_eq!(
            compare_pcm(&preview, &full, 210_000, 212_000),
            AudioVerificationOutcome::Matched
        );
    }

    #[test]
    fn extracted_fingerprint_is_reusable_across_multiple_candidates() {
        let song_a = synth_music(11, 16.0, FINGERPRINT_SAMPLE_RATE);
        let song_b = synth_music(22, 16.0, FINGERPRINT_SAMPLE_RATE);
        let preview =
            &song_a[3 * FINGERPRINT_SAMPLE_RATE as usize..9 * FINGERPRINT_SAMPLE_RATE as usize];

        let ref_fp = AudioFingerprint::extract(preview).unwrap();
        let fp_b = AudioFingerprint::extract(&song_b).unwrap();
        let fp_a = AudioFingerprint::extract(&song_a).unwrap();
        let cfg = FingerprintConfig::default();

        assert_eq!(
            ref_fp.compare(&fp_b, 200_000, 200_000, &cfg),
            AudioVerificationOutcome::Rejected
        );
        assert_eq!(
            ref_fp.compare(&fp_a, 200_000, 200_000, &cfg),
            AudioVerificationOutcome::Matched
        );
    }

    #[test]
    fn matches_small_natural_tempo_drift() {
        let full = synth_music(7, 20.0, FINGERPRINT_SAMPLE_RATE);
        let preview =
            &full[4 * FINGERPRINT_SAMPLE_RATE as usize..12 * FINGERPRINT_SAMPLE_RATE as usize];
        let drifted = time_stretch(&full, 1.005);
        assert_eq!(
            compare_pcm(preview, &drifted, 200_000, 199_000),
            AudioVerificationOutcome::Matched
        );
    }

    #[test]
    fn rejects_different_track() {
        let song_a = synth_music(101, 20.0, FINGERPRINT_SAMPLE_RATE);
        let song_b = synth_music(202, 20.0, FINGERPRINT_SAMPLE_RATE);
        let preview_a =
            &song_a[4 * FINGERPRINT_SAMPLE_RATE as usize..12 * FINGERPRINT_SAMPLE_RATE as usize];
        assert_eq!(
            compare_pcm(preview_a, &song_b, 210_000, 210_000),
            AudioVerificationOutcome::Rejected
        );
    }

    #[test]
    fn rejects_spliced_track_via_section_consistency() {
        let song_a = synth_music(101, 20.0, FINGERPRINT_SAMPLE_RATE);
        let song_b = synth_music(202, 20.0, FINGERPRINT_SAMPLE_RATE);
        let preview_a =
            &song_a[4 * FINGERPRINT_SAMPLE_RATE as usize..12 * FINGERPRINT_SAMPLE_RATE as usize];
        let half = preview_a.len() / 2;
        let mut spliced = Vec::with_capacity(preview_a.len());
        spliced.extend_from_slice(&preview_a[..half]);
        spliced.extend_from_slice(&song_b[..preview_a.len() - half]);
        assert_eq!(
            compare_pcm(preview_a, &spliced, 210_000, 210_000),
            AudioVerificationOutcome::Rejected
        );
    }

    #[test]
    fn rejects_sped_up_nightcore_upload() {
        let song_a = synth_music(101, 20.0, FINGERPRINT_SAMPLE_RATE);
        let preview_a =
            &song_a[4 * FINGERPRINT_SAMPLE_RATE as usize..12 * FINGERPRINT_SAMPLE_RATE as usize];
        let nightcore = time_stretch(&song_a, 1.20);
        assert_eq!(
            compare_pcm(preview_a, &nightcore, 210_000, 175_000),
            AudioVerificationOutcome::Rejected
        );
    }

    #[test]
    fn rejects_duration_mismatch_unless_residual_check_is_relaxed_for_official_clip() {
        let song_a = synth_music(101, 20.0, FINGERPRINT_SAMPLE_RATE);
        let preview_a =
            &song_a[4 * FINGERPRINT_SAMPLE_RATE as usize..12 * FINGERPRINT_SAMPLE_RATE as usize];
        assert_eq!(
            compare_pcm(preview_a, &song_a, 210_000, 260_000),
            AudioVerificationOutcome::Rejected
        );
        let clip_cfg = FingerprintConfig {
            max_duration_residual_ms: None,
            ..FingerprintConfig::default()
        };
        assert_eq!(
            compare_pcm_with_config(preview_a, &song_a, 210_000, 260_000, &clip_cfg),
            AudioVerificationOutcome::Matched
        );
    }

    #[test]
    fn rejects_silent_candidate_against_musical_reference() {
        let song_a = synth_music(101, 20.0, FINGERPRINT_SAMPLE_RATE);
        let preview_a =
            &song_a[4 * FINGERPRINT_SAMPLE_RATE as usize..12 * FINGERPRINT_SAMPLE_RATE as usize];
        let silent = vec![0.0_f32; song_a.len()];
        assert_eq!(
            compare_pcm(preview_a, &silent, 210_000, 210_000),
            AudioVerificationOutcome::Rejected
        );
    }

    #[test]
    fn preconditions_return_unavailable_before_correlation() {
        let song = synth_music(5, 10.0, FINGERPRINT_SAMPLE_RATE);

        assert_eq!(
            compare_pcm(&song, &song, 0, 200_000),
            AudioVerificationOutcome::Unavailable
        );
        assert_eq!(
            compare_pcm(&song, &song, 200_000, 0),
            AudioVerificationOutcome::Unavailable
        );
        assert_eq!(
            compare_pcm(&song[..4_000], &song, 200_000, 200_000),
            AudioVerificationOutcome::Unavailable
        );
        let silent = vec![0.0_f32; song.len()];
        assert_eq!(
            compare_pcm(&silent, &song, 200_000, 200_000),
            AudioVerificationOutcome::Unavailable
        );
        let mut bad = song.clone();
        bad[10] = f32::NAN;
        assert_eq!(
            compare_pcm(&bad, &song, 200_000, 200_000),
            AudioVerificationOutcome::Unavailable
        );
    }

    #[test]
    fn wav_decoder_downmixes_and_resamples_44100_stereo_for_matching() {
        let hi_res = synth_music(99, 10.0, 44_100);
        let wav_bytes = encode_wav_i16(&hi_res, 44_100, 2);
        let decoded = decode_wav_to_mono_8khz(&wav_bytes, None).unwrap();
        assert_eq!(decoded.total_duration_ms, Some(10_000));

        let ref_8k = synth_music(99, 10.0, FINGERPRINT_SAMPLE_RATE);
        let preview =
            &ref_8k[2 * FINGERPRINT_SAMPLE_RATE as usize..8 * FINGERPRINT_SAMPLE_RATE as usize];
        assert_eq!(
            compare_pcm(preview, &decoded.samples_8khz, 210_000, 210_000),
            AudioVerificationOutcome::Matched
        );
    }
}
