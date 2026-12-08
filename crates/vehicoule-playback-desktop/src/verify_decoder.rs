//! Hardened LGPL `libmpv 0.42` acoustic-verification audio decoder implementing
//! [`vehicoule_core::AudioExcerptDecoder`].
//!
//! Decodes any format supported by `libmpv` (Opus, AAC, MP3, FLAC, Vorbis, WAV) strictly
//! through the `vehicoule://` `mpv_stream_cb` boundary (`docs/PLAN.md` §4) into bounded
//! 8 kHz mono PCM for pure-Rust acoustic fingerprinting.

use std::fs::OpenOptions;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use vehicoule_core::{
    AudioExcerptDecoder, BoxFuture, CoreError, DecodedAudioExcerpt, FINGERPRINT_SAMPLE_RATE,
    PlaybackSource, decode_wav_to_mono_8khz,
};
use vehicoule_egress::{CallCancel, EgressError, GrantToken};

use crate::backend::{
    create_hardened_mpv_handle, run_command, set_optional_option, set_required_option,
};
use crate::ffi::{
    MPV_END_FILE_REASON_EOF, MPV_END_FILE_REASON_ERROR, MPV_ERROR_SUCCESS, MPV_EVENT_END_FILE,
    MPV_EVENT_FILE_LOADED, MPV_EVENT_NONE, MPV_EVENT_SHUTDOWN, MPV_FORMAT_DOUBLE, MpvApi,
    MpvEventEndFile,
};

const DECODE_WALL_TIMEOUT: Duration = Duration::from_secs(20);
const MAX_DECODED_WAV_BYTES: u64 = 8 * 1024 * 1024; // ~500 s of 8 kHz mono 16-bit PCM

/// Desktop [`AudioExcerptDecoder`] powered by runtime-loaded LGPL `libmpv 0.42` (`ao=pcm`).
#[derive(Clone)]
pub struct MpvAudioDecoder {
    api: Arc<MpvApi>,
    tokio: tokio::runtime::Handle,
}

impl MpvAudioDecoder {
    /// Creates a decoder using a newly loaded LGPL `libmpv` handle.
    pub fn new(tokio: tokio::runtime::Handle) -> Result<Self, CoreError> {
        Ok(Self {
            api: MpvApi::load()?,
            tokio,
        })
    }

    /// Creates a decoder sharing an already-loaded [`MpvApi`] table (e.g. from [`crate::MpvPlaybackBackend::api`]).
    pub fn from_api(api: Arc<MpvApi>, tokio: tokio::runtime::Handle) -> Self {
        Self { api, tokio }
    }
}

impl AudioExcerptDecoder for MpvAudioDecoder {
    fn decode_8khz_mono(
        &self,
        source: PlaybackSource,
        max_duration: Duration,
        cancel: CallCancel,
    ) -> BoxFuture<'static, Result<DecodedAudioExcerpt, CoreError>> {
        let api = Arc::clone(&self.api);
        let tokio = self.tokio.clone();
        Box::pin(async move {
            if cancel.is_cancelled() {
                return Err(CoreError::Egress(EgressError::Cancelled));
            }
            tokio::task::spawn_blocking(move || {
                decode_excerpt_blocking(api, tokio, source, max_duration, cancel)
            })
            .await
            .map_err(|e| CoreError::Playback(format!("mpv verification decode panicked: {e}")))?
        })
    }
}

struct TempWavGuard(PathBuf);

impl TempWavGuard {
    fn create_private() -> Result<Self, CoreError> {
        static SEQ: AtomicU64 = AtomicU64::new(0);
        let ts = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let pid = std::process::id();
        for _ in 0..8 {
            let seq = SEQ.fetch_add(1, Ordering::Relaxed);
            let path = std::env::temp_dir().join(format!("vehicoule-verify-{pid}-{ts}-{seq}.wav"));
            let mut opts = OpenOptions::new();
            opts.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                opts.mode(0o600);
            }
            match opts.open(&path) {
                Ok(_) => return Ok(Self(path)),
                Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => continue,
                Err(err) => return Err(CoreError::Io(format!("temp WAV creation failed: {err}"))),
            }
        }
        Err(CoreError::Io(
            "failed to allocate unique temp WAV for audio verification".into(),
        ))
    }

    fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for TempWavGuard {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

fn decode_excerpt_blocking(
    api: Arc<MpvApi>,
    tokio: tokio::runtime::Handle,
    source: PlaybackSource,
    max_duration: Duration,
    cancel: CallCancel,
) -> Result<DecodedAudioExcerpt, CoreError> {
    if cancel.is_cancelled() {
        return Err(CoreError::Egress(EgressError::Cancelled));
    }

    let remote_grant: Option<GrantToken> = match &source {
        PlaybackSource::RemoteStream { grant, .. } => Some(grant.clone()),
        PlaybackSource::LocalFile { .. } => None,
    };
    if remote_grant.as_ref().is_some_and(GrantToken::is_revoked) {
        return Err(CoreError::Revoked);
    }

    let temp_wav = TempWavGuard::create_private()?;
    let wav_path_str = temp_wav
        .path()
        .to_str()
        .ok_or_else(|| CoreError::Playback("non-UTF-8 temporary WAV path".into()))?;
    let end_secs = format!("{:.3}", max_duration.as_secs_f64().max(1.0));
    let sr_str = FINGERPRINT_SAMPLE_RATE.to_string();

    let container_duration_ms = {
        let guard = create_hardened_mpv_handle(Arc::clone(&api), tokio.clone(), |api, handle| {
            set_required_option(api, handle, "ao", "pcm")?;
            set_required_option(api, handle, "ao-pcm-waveheader", "yes")?;
            set_required_option(api, handle, "ao-pcm-append", "no")?;
            set_required_option(api, handle, "ao-pcm-file", wav_path_str)?;
            set_required_option(api, handle, "audio-channels", "mono")?;
            set_required_option(api, handle, "audio-samplerate", &sr_str)?;
            set_required_option(api, handle, "audio-format", "s16")?;
            set_required_option(api, handle, "end", &end_secs)?;
            set_optional_option(api, handle, "audio-pitch-correction", "no")?;
            set_optional_option(api, handle, "gapless-audio", "no")?;
            Ok(())
        })?;

        let uri = guard.registry.register(source);

        // Spawn cancellation watcher AFTER registering so `cancel_all()` atomically latches the
        // registry and aborts any open/read immediately.
        let cancel_watch = cancel.clone();
        let cancel_registry = Arc::clone(&guard.registry);
        let cancel_watcher = tokio.spawn(async move {
            cancel_watch.cancelled().await;
            cancel_registry.cancel_all();
        });

        if let Err(err) = run_command(&api, guard.handle, &["loadfile", &uri, "replace"]) {
            cancel_watcher.abort();
            if remote_grant.as_ref().is_some_and(GrantToken::is_revoked) {
                return Err(CoreError::Revoked);
            }
            if cancel.is_cancelled() {
                return Err(CoreError::Egress(EgressError::Cancelled));
            }
            return Err(err);
        }

        let deadline = Instant::now() + DECODE_WALL_TIMEOUT;
        let mut container_duration_ms: Option<u64> = None;
        let decode_result: Result<(), CoreError> = loop {
            if remote_grant.as_ref().is_some_and(GrantToken::is_revoked) {
                guard.registry.cancel_all();
                break Err(CoreError::Revoked);
            }
            if cancel.is_cancelled() {
                guard.registry.cancel_all();
                break Err(CoreError::Egress(EgressError::Cancelled));
            }
            if Instant::now() >= deadline {
                guard.registry.cancel_all();
                break Err(CoreError::Egress(EgressError::DeadlineExceeded));
            }

            // SAFETY: `guard.handle.0` is an initialized `mpv_handle` owned exclusively by this call.
            let evt_ptr = unsafe { (api.wait_event)(guard.handle.0, 0.05) };
            if evt_ptr.is_null() {
                continue;
            }
            // SAFETY: `mpv_wait_event` returns a valid pointer until the next call on `guard.handle.0`.
            let evt = unsafe { &*evt_ptr };
            match evt.event_id {
                MPV_EVENT_NONE => continue,
                MPV_EVENT_FILE_LOADED => {
                    let mut secs = 0.0_f64;
                    // SAFETY: `guard.handle.0` accepts an `f64` slot for `MPV_FORMAT_DOUBLE`.
                    let rc = unsafe {
                        (api.get_property)(
                            guard.handle.0,
                            c"duration".as_ptr(),
                            MPV_FORMAT_DOUBLE,
                            (&mut secs as *mut f64).cast(),
                        )
                    };
                    if rc >= MPV_ERROR_SUCCESS && secs.is_finite() && secs > 0.0 {
                        container_duration_ms = Some((secs * 1_000.0).round() as u64);
                    }
                }
                MPV_EVENT_END_FILE => {
                    if evt.data.is_null() {
                        break Ok(());
                    }
                    // SAFETY: `evt.data` points to `MpvEventEndFile` for `MPV_EVENT_END_FILE`.
                    let end = unsafe { &*(evt.data as *const MpvEventEndFile) };
                    match end.reason {
                        MPV_END_FILE_REASON_EOF => break Ok(()),
                        MPV_END_FILE_REASON_ERROR => {
                            if remote_grant.as_ref().is_some_and(GrantToken::is_revoked) {
                                break Err(CoreError::Revoked);
                            }
                            if cancel.is_cancelled() {
                                break Err(CoreError::Egress(EgressError::Cancelled));
                            }
                            break Err(CoreError::Playback(format!(
                                "mpv verification decode error code {}",
                                end.error
                            )));
                        }
                        _ => {
                            if remote_grant.as_ref().is_some_and(GrantToken::is_revoked) {
                                break Err(CoreError::Revoked);
                            }
                            break Err(CoreError::Egress(EgressError::Cancelled));
                        }
                    }
                }
                MPV_EVENT_SHUTDOWN => {
                    if remote_grant.as_ref().is_some_and(GrantToken::is_revoked) {
                        break Err(CoreError::Revoked);
                    }
                    break Err(CoreError::Egress(EgressError::Cancelled));
                }
                _ => {}
            }
        };

        cancel_watcher.abort();
        // Drop `guard` BEFORE reading the WAV file so `ao_pcm` flushes and finalizes its header.
        drop(guard);
        // Mandatory post-decode revocation/cancellation check (`docs/PLAN.md` §4) BEFORE
        // propagating `decode_result?` so mid-decode grant withdrawal or cancellation never
        // degrades into a soft-failed `CoreError::Playback`.
        if remote_grant.as_ref().is_some_and(GrantToken::is_revoked) {
            return Err(CoreError::Revoked);
        }
        if cancel.is_cancelled() {
            return Err(CoreError::Egress(EgressError::Cancelled));
        }
        decode_result?;
        container_duration_ms
    };
    let meta = std::fs::metadata(temp_wav.path())?;
    if meta.len() > MAX_DECODED_WAV_BYTES {
        return Err(CoreError::Playback(
            "decoded verification WAV exceeded size cap".into(),
        ));
    }
    let bytes = std::fs::read(temp_wav.path())?;
    drop(temp_wav);

    let mut excerpt = decode_wav_to_mono_8khz(&bytes, Some(max_duration))?;
    if container_duration_ms.is_some() {
        excerpt.total_duration_ms = container_duration_ms;
    }
    Ok(excerpt)
}

#[cfg(test)]
mod tests {
    use std::f64::consts::PI;

    use vehicoule_core::{AudioVerificationOutcome, compare_pcm};
    use vehicoule_egress::{EgressClient, GrantToken, HostAllowlist};

    use super::*;
    use crate::backend::tests::{encode_pcm16_wav, live_libmpv_required, spawn_wav_server};

    struct TempDirGuard(PathBuf);

    impl Drop for TempDirGuard {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn init_live_decoder() -> Option<MpvAudioDecoder> {
        match MpvAudioDecoder::new(tokio::runtime::Handle::current()) {
            Ok(d) => Some(d),
            Err(err) => {
                if live_libmpv_required(
                    std::env::var("LIBMPV_LGPL_DIR").ok().as_deref(),
                    std::env::var("VEHICOULE_REQUIRE_LIVE_LIBMPV")
                        .ok()
                        .as_deref(),
                ) {
                    panic!("live libmpv is required but MpvAudioDecoder::new failed: {err}");
                }
                None
            }
        }
    }

    fn synth_stereo_44k_wav(seed: u64, duration_secs: f64) -> Vec<u8> {
        let (sr, sr_f) = (44_100u32, 44_100.0_f64);
        let len = (duration_secs * sr_f).round() as usize;
        let mut rng = seed ^ 0x9E37_79B9_7F4A_7C15;
        let mut next = || {
            rng ^= rng << 13;
            rng ^= rng >> 7;
            rng ^= rng << 17;
            rng
        };
        let mut events = Vec::new();
        let mut t = 0.05_f64;
        while t < duration_secs {
            events.push((
                t,
                120.0 + (next() % 420) as f64,
                620.0 + (next() % 1_600) as f64,
                0.09 + (next() % 160) as f64 / 1_000.0,
                0.4 + (next() % 40) as f64 / 100.0,
            ));
            t += 0.19 + (next() % 200) as f64 / 1_000.0;
        }
        let samples: Vec<i16> = (0..len)
            .map(|idx| {
                let sec = (idx as f64) / sr_f;
                let v: f64 = events
                    .iter()
                    .filter(|&&(st, ..)| sec >= st && sec < st + 0.5)
                    .map(|&(st, f0, f1, decay, amp)| {
                        let dt = sec - st;
                        let env = (-dt / decay).exp() * (1.0 - (-dt / 0.004).exp());
                        amp * env * ((2.0 * PI * f0 * dt).sin() + 0.5 * (2.0 * PI * f1 * dt).sin())
                    })
                    .sum();
                ((v * 0.4).clamp(-1.0, 1.0) * 32_767.0).round() as i16
            })
            .collect();
        encode_pcm16_wav(&samples, sr, 2)
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_decodes_egress_stream_to_8khz_mono_and_matches_fingerprint() {
        let Some(decoder) = init_live_decoder() else {
            return;
        };

        let wav = synth_stereo_44k_wav(515, 6.0);
        let url = spawn_wav_server(wav.clone()).await;
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let source = PlaybackSource::RemoteStream {
            plugin_id: "org.vehicoule.ytm".into(),
            url,
            egress,
            grant: GrantToken::new(),
            mime: "audio/wav".into(),
            content_length: Some(wav.len() as u64),
        };

        let t0 = Instant::now();
        let decoded = decoder
            .decode_8khz_mono(source, Duration::from_secs(10), CallCancel::new())
            .await
            .expect("libmpv ao=pcm decode succeeds");
        assert!(
            t0.elapsed() < Duration::from_secs(4),
            "ao=pcm decode must run untimed (faster than real time), took {:?}",
            t0.elapsed()
        );
        assert!(
            decoded.samples_8khz.len() > 40_000,
            "expected ~48k samples for 6s @ 8kHz, got {}",
            decoded.samples_8khz.len()
        );
        assert!(
            decoded
                .total_duration_ms
                .is_some_and(|ms| (5_500..=6_500).contains(&ms)),
            "expected ~6000 ms duration, got {:?}",
            decoded.total_duration_ms
        );

        let reference = decode_wav_to_mono_8khz(&wav, None).unwrap();
        assert_eq!(
            compare_pcm(
                &reference.samples_8khz,
                &decoded.samples_8khz,
                210_000,
                210_000
            ),
            AudioVerificationOutcome::Matched
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_decoder_honors_revoked_grant_fail_closed() {
        let Some(decoder) = init_live_decoder() else {
            return;
        };

        let grant = GrantToken::new();
        grant.retire();
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
        let source = PlaybackSource::RemoteStream {
            plugin_id: "org.vehicoule.ytm".into(),
            url: "http://127.0.0.1:1/never.wav".into(),
            egress,
            grant,
            mime: "audio/wav".into(),
            content_length: None,
        };
        let err = decoder
            .decode_8khz_mono(source, Duration::from_secs(5), CallCancel::new())
            .await
            .unwrap_err();
        assert!(matches!(err, CoreError::Revoked));
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_decoder_respects_max_duration_cap_while_reporting_full_duration() {
        let Some(decoder) = init_live_decoder() else {
            return;
        };

        let dir = TempDirGuard(
            std::env::temp_dir().join(format!("vehicoule-verify-cap-{}", std::process::id())),
        );
        std::fs::create_dir_all(&dir.0).unwrap();
        let wav_path = dir.0.join("long.wav");
        std::fs::write(&wav_path, synth_stereo_44k_wav(808, 8.0)).unwrap();

        let source = PlaybackSource::LocalFile {
            path: wav_path,
            allowed_root: Some(dir.0.clone()),
        };
        let decoded = decoder
            .decode_8khz_mono(source, Duration::from_secs(3), CallCancel::new())
            .await
            .expect("capped local decode succeeds");

        // Decoded PCM is capped at ~3 s (~24k samples), while full container duration stays ~8 s.
        assert!(
            (18_000..=26_000).contains(&decoded.samples_8khz.len()),
            "expected ~24k capped samples, got {}",
            decoded.samples_8khz.len()
        );
        assert!(
            decoded
                .total_duration_ms
                .is_some_and(|ms| (7_500..=8_500).contains(&ms)),
            "expected full ~8000 ms container duration, got {:?}",
            decoded.total_duration_ms
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn live_libmpv_decoder_returns_revoked_and_cancelled_when_aborted_mid_decode() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let Some(decoder) = init_live_decoder() else {
            return;
        };

        // Helper that serves a 3-second WAV header + tiny prefix, signals `stalled_tx`, then
        // holds the connection open so mid-stream revoke/cancel hits an active decode.
        async fn spawn_stalling_wav_server(
            wav: Vec<u8>,
        ) -> (
            String,
            tokio::sync::oneshot::Receiver<()>,
            tokio::sync::oneshot::Sender<()>,
        ) {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let addr = listener.local_addr().unwrap();
            let (stalled_tx, stalled_rx) = tokio::sync::oneshot::channel::<()>();
            let (release_tx, release_rx) = tokio::sync::oneshot::channel::<()>();
            tokio::spawn(async move {
                if let Ok((mut sock, _)) = listener.accept().await {
                    let mut req_buf = [0u8; 1024];
                    let _ = sock.read(&mut req_buf).await;
                    let total = wav.len();
                    let header = format!(
                        "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-{}/{total}\r\nETag: \"mid-abort\"\r\nContent-Length: {total}\r\n\r\n",
                        total - 1
                    );
                    let _ = sock.write_all(header.as_bytes()).await;
                    let prefix_len = 512.min(total);
                    let _ = sock.write_all(&wav[..prefix_len]).await;
                    let _ = sock.flush().await;
                    let _ = stalled_tx.send(());
                    let _ = release_rx.await;
                }
            });
            (format!("http://{addr}/mid.wav"), stalled_rx, release_tx)
        }

        let wav = synth_stereo_44k_wav(42, 3.0);
        let egress =
            EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());

        // Case 1: grant revoked mid-decode must return `CoreError::Revoked` (never `Playback`).
        {
            let (url, stalled_rx, _release_tx) = spawn_stalling_wav_server(wav.clone()).await;
            let grant = GrantToken::new();
            let grant_bg = grant.clone();
            let source = PlaybackSource::RemoteStream {
                plugin_id: "org.vehicoule.ytm".into(),
                url,
                egress: egress.clone(),
                grant,
                mime: "audio/wav".into(),
                content_length: Some(wav.len() as u64),
            };
            let decode_task = tokio::spawn({
                let dec = decoder.clone();
                async move {
                    dec.decode_8khz_mono(source, Duration::from_secs(5), CallCancel::new())
                        .await
                }
            });
            tokio::time::timeout(Duration::from_secs(3), stalled_rx)
                .await
                .expect("decoder must read initial prefix")
                .unwrap();
            grant_bg.retire();
            let err = tokio::time::timeout(Duration::from_secs(5), decode_task)
                .await
                .expect("mid-decode revoke must terminate decode promptly")
                .unwrap()
                .unwrap_err();
            assert!(
                matches!(err, CoreError::Revoked),
                "mid-decode grant revocation must return CoreError::Revoked, got {err:?}"
            );
        }

        // Case 2: call cancelled mid-decode must return `EgressError::Cancelled`.
        {
            let (url, stalled_rx, _release_tx) = spawn_stalling_wav_server(wav.clone()).await;
            let cancel = CallCancel::new();
            let cancel_bg = cancel.clone();
            let source = PlaybackSource::RemoteStream {
                plugin_id: "org.vehicoule.ytm".into(),
                url,
                egress,
                grant: GrantToken::new(),
                mime: "audio/wav".into(),
                content_length: Some(wav.len() as u64),
            };
            let decode_task = tokio::spawn({
                let dec = decoder.clone();
                async move {
                    dec.decode_8khz_mono(source, Duration::from_secs(5), cancel)
                        .await
                }
            });
            tokio::time::timeout(Duration::from_secs(3), stalled_rx)
                .await
                .expect("decoder must read initial prefix")
                .unwrap();
            cancel_bg.cancel();
            let err = tokio::time::timeout(Duration::from_secs(5), decode_task)
                .await
                .expect("mid-decode cancel must terminate decode promptly")
                .unwrap()
                .unwrap_err();
            assert!(
                matches!(
                    err,
                    CoreError::Egress(vehicoule_egress::EgressError::Cancelled)
                ),
                "mid-decode cancel must return EgressError::Cancelled, got {err:?}"
            );
        }
    }
}
