//! Desktop playback engine: LGPL `libmpv 0.42` dynamic C ABI bridge, `mpv_stream_cb`
//! over `vehicoule-egress::EgressRangeStream`, and event-driven property observation.

pub mod backend;
pub mod ffi;
pub mod stream_cb;
pub mod verify_decoder;

pub use backend::{MpvConfig, MpvPlaybackBackend};
pub use stream_cb::{StreamCbError, StreamRegistry, VehicouleStream};
pub use verify_decoder::MpvAudioDecoder;
