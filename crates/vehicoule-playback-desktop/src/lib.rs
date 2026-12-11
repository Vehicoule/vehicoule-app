//! Desktop playback engine: LGPL `libmpv 0.42` dynamic C ABI bridge, `mpv_stream_cb`
//! over `vehicoule-egress::EgressRangeStream`, and event-driven property observation.

use std::path::PathBuf;
use std::sync::Arc;

use vehicoule_core::{
    CoordinatorConfig, CoreError, LibraryStore, PlaybackCoordinator, ProviderGateway,
};

pub mod backend;
pub mod ffi;
pub mod stream_cb;
pub mod verify_decoder;

pub use backend::{MpvConfig, MpvPlaybackBackend};
pub use stream_cb::{StreamCbError, StreamRegistry, VehicouleStream};
pub use verify_decoder::MpvAudioDecoder;

/// Start the desktop transport and restore the saved queue before exposing it.
/// Each host supplies its own authorized roots. Never add implicit filesystem access.
pub fn start_desktop_playback(
    runtime: &tokio::runtime::Runtime,
    store: LibraryStore,
    gateway: Arc<dyn ProviderGateway>,
    allowed_local_roots: Vec<PathBuf>,
    config: MpvConfig,
) -> Result<PlaybackCoordinator, CoreError> {
    let (backend, verifier) =
        MpvPlaybackBackend::with_audio_verifier(runtime.handle().clone(), config)?;
    let config = CoordinatorConfig {
        allowed_local_roots,
        audio_verifier: Some(verifier),
        ..CoordinatorConfig::default()
    };
    runtime.block_on(PlaybackCoordinator::start(
        store,
        gateway,
        Arc::new(backend),
        config,
    ))
}
