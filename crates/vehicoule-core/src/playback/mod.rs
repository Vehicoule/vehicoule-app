//! Non-blocking async [`PlaybackCoordinator`] actor, minimal [`PlaybackBackend`] platform
//! boundary, [`StreamUrlCache`] respecting `expiresAt`, early debounced pre-resolve, and
//! decoupled playhead clock (`docs/PLAN.md` §5).

mod coordinator;
mod preload;
mod queue;
pub(crate) mod resolver;
#[cfg(test)]
mod tests;
pub(crate) mod verify;

use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use tokio::sync::{broadcast, watch};
use vehicoule_contract::TrackCandidate;
use vehicoule_egress::{CallCancel, EgressClient, GrantToken};

use crate::db::LibraryStore;
use crate::error::CoreError;
use crate::gateway::{BoxFuture, ProviderGateway};
use crate::matcher::AudioVerificationOutcome;
use crate::model::MediaItem;

pub use coordinator::PlaybackCoordinator;
pub use resolver::StreamUrlCache;
pub use verify::{AudioExcerptDecoder, build_acoustic_audio_verifier};

pub(crate) const DEFAULT_PRE_RESOLVE_DEBOUNCE: Duration = Duration::from_millis(1_200);
/// Default interval for periodic playback resume progress checkpoints while playing.
pub const DEFAULT_PROGRESS_PERSIST_INTERVAL: Duration = Duration::from_secs(10);

/// Policy-enforced playback input handed to a [`PlaybackBackend`].
/// Players never receive raw unguarded URLs (`docs/PLAN.md` §4).
#[derive(Clone)]
pub enum PlaybackSource {
    RemoteStream {
        plugin_id: String,
        url: String,
        egress: EgressClient,
        grant: GrantToken,
        mime: String,
        content_length: Option<u64>,
    },
    LocalFile {
        path: PathBuf,
        allowed_root: Option<PathBuf>,
    },
}

/// High-level player transport state published in [`crate::PlayerSnapshot`].
/// Typed error details live solely in [`crate::PlayerSnapshot::last_error`] (never UI prose).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PlaybackState {
    Idle,
    Loading,
    Buffering,
    Playing,
    Paused,
    Error,
}

/// High-frequency playhead tick published strictly on its own decoupled `watch` channel.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct PlayheadSnapshot {
    pub load_id: u64,
    pub confirmed: bool,
    pub ended: bool,
    pub seek_id: u64,
    pub position_ms: u64,
    pub buffered_ms: u64,
    pub duration_ms: Option<u64>,
    pub is_playing: bool,
    pub updated_at_ms: i64,
}

impl PlayheadSnapshot {
    pub fn for_load(self, load_id: Option<u64>) -> Self {
        if load_id == Some(self.load_id) {
            self
        } else {
            Self {
                load_id: load_id.unwrap_or(0),
                ..Self::default()
            }
        }
    }
}

/// Event emitted by a [`PlaybackBackend`] back to [`PlaybackCoordinator`].
#[derive(Debug, Clone)]
pub enum BackendEvent {
    Loaded(u64),
    StateChanged(u64, PlaybackState),
    /// Only this request failed. The load remains live until a terminal event.
    SeekRejected {
        load_id: u64,
        seek_id: u64,
        error: CoreError,
    },
    Ended(u64),
    Error(u64, CoreError),
}

impl BackendEvent {
    pub(crate) fn load_id(&self) -> u64 {
        match self {
            Self::SeekRejected { load_id, .. } => *load_id,
            Self::Loaded(id) | Self::StateChanged(id, _) | Self::Ended(id) | Self::Error(id, _) => {
                *id
            }
        }
    }
}

/// Minimal platform player boundary implemented by Desktop `libmpv`, Android Media3, and tests.
pub trait PlaybackBackend: Send + Sync {
    fn load(
        &self,
        load_id: u64,
        source: PlaybackSource,
        start_paused: bool,
        start_position_ms: u64,
    ) -> Result<(), CoreError>;
    fn play(&self) -> Result<(), CoreError>;
    fn pause(&self) -> Result<(), CoreError>;
    fn stop(&self) -> Result<(), CoreError>;
    fn seek(&self, load_id: u64, seek_id: u64, position_ms: u64) -> Result<(), CoreError>;
    /// Backends reporting `SeekRejected` retain the latest rejection for synchronous
    /// checkpoint reads. Suspend or shutdown can overtake its queued notification.
    fn seek_was_rejected(&self, _load_id: u64, _seek_id: u64) -> bool {
        false
    }
    fn set_volume(&self, volume: f32) -> Result<(), CoreError>;
    fn subscribe_events(&self) -> broadcast::Receiver<BackendEvent>;
    fn playhead_watch(&self) -> watch::Receiver<PlayheadSnapshot>;
}

/// Full resolution context handed to an [`AudioVerifier`] when verifying a candidate.
pub struct AudioVerificationRequest<'a> {
    pub item: &'a MediaItem,
    pub plugin_id: &'a str,
    pub candidate: &'a TrackCandidate,
    pub candidate_grant: GrantToken,
    pub store: &'a LibraryStore,
    pub gateway: &'a Arc<dyn ProviderGateway>,
    pub stream_cache: &'a StreamUrlCache,
    pub allowed_local_roots: &'a [PathBuf],
    pub cancel: CallCancel,
    pub(crate) reference_cache: verify::ReferenceFingerprintCache,
}

type SimpleAudioVerifierFn = dyn Fn(&MediaItem, &TrackCandidate) -> BoxFuture<'static, AudioVerificationOutcome>
    + Send
    + Sync;

type ContextualAudioVerifierFn = dyn Fn(
        &AudioVerificationRequest<'_>,
    ) -> BoxFuture<'static, Result<AudioVerificationOutcome, CoreError>>
    + Send
    + Sync;

#[derive(Clone)]
enum AudioVerifierInner {
    Simple(Arc<SimpleAudioVerifierFn>),
    Contextual(Arc<ContextualAudioVerifierFn>),
}

/// Optional acoustic verification hook invoked only when the deterministic matcher returns
/// [`crate::MatchDecision::NeedsAudioVerification`] or during `verificationOnly` web recovery.
///
/// When unset (`None`), verification resolves as [`AudioVerificationOutcome::Unavailable`],
/// which maps via [`crate::apply_audio_verification`] to [`crate::MatchDecision::NeedsReview`]
/// and surfaces [`CoreError::MatchNeedsReview`] without auto-playing an unverified candidate.
#[derive(Clone)]
pub struct AudioVerifier(AudioVerifierInner);

impl AudioVerifier {
    /// Creates an acoustic verifier receiving `(item, candidate)`.
    pub fn new<F>(f: F) -> Self
    where
        F: Fn(&MediaItem, &TrackCandidate) -> BoxFuture<'static, AudioVerificationOutcome>
            + Send
            + Sync
            + 'static,
    {
        Self(AudioVerifierInner::Simple(Arc::new(f)))
    }

    /// Creates an acoustic verifier with access to the full [`AudioVerificationRequest`]
    /// (gateway, grant token, stream cache, library store, and cancellation token).
    pub fn with_context<F>(f: F) -> Self
    where
        F: Fn(
                &AudioVerificationRequest<'_>,
            ) -> BoxFuture<'static, Result<AudioVerificationOutcome, CoreError>>
            + Send
            + Sync
            + 'static,
    {
        Self(AudioVerifierInner::Contextual(Arc::new(f)))
    }

    /// Invokes a simple verifier created via [`AudioVerifier::new`]. Contextual verifiers that
    /// require gateway/store access return [`AudioVerificationOutcome::Unavailable`] when called
    /// without an [`AudioVerificationRequest`].
    pub fn verify(
        &self,
        item: &MediaItem,
        candidate: &TrackCandidate,
    ) -> BoxFuture<'static, AudioVerificationOutcome> {
        match &self.0 {
            AudioVerifierInner::Simple(f) => f(item, candidate),
            AudioVerifierInner::Contextual(_) => {
                Box::pin(async { AudioVerificationOutcome::Unavailable })
            }
        }
    }

    /// Invokes this verifier against a complete [`AudioVerificationRequest`].
    pub fn verify_request(
        &self,
        req: &AudioVerificationRequest<'_>,
    ) -> BoxFuture<'static, Result<AudioVerificationOutcome, CoreError>> {
        match &self.0 {
            AudioVerifierInner::Simple(f) => {
                let fut = f(req.item, req.candidate);
                Box::pin(async move { Ok(fut.await) })
            }
            AudioVerifierInner::Contextual(f) => f(req),
        }
    }
}

impl std::fmt::Debug for AudioVerifier {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("AudioVerifier(..)")
    }
}

/// Configuration for [`PlaybackCoordinator`].
#[derive(Debug, Clone)]
pub struct CoordinatorConfig {
    pub pre_resolve_debounce: Duration,
    /// Interval between periodic progress bookmark writes while actively playing (`Duration::ZERO` disables).
    pub progress_persist_interval: Duration,
    /// Authorized local directories (downloads + watched folders). Local files outside these
    /// roots (or when this list is empty) are refused fail-closed before reaching the backend.
    pub allowed_local_roots: Vec<PathBuf>,
    /// Optional verifier for [`crate::MatchDecision::NeedsAudioVerification`]. Defaults to `None`
    /// (`AudioVerificationOutcome::Unavailable`, which surfaces [`CoreError::MatchNeedsReview`]).
    pub audio_verifier: Option<AudioVerifier>,
}

impl Default for CoordinatorConfig {
    fn default() -> Self {
        Self {
            pre_resolve_debounce: DEFAULT_PRE_RESOLVE_DEBOUNCE,
            progress_persist_interval: DEFAULT_PROGRESS_PERSIST_INTERVAL,
            allowed_local_roots: Vec::new(),
            audio_verifier: None,
        }
    }
}

pub(crate) fn now_epoch_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}
