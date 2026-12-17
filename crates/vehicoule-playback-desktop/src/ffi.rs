//! Minimal direct C ABI bindings for LGPL `libmpv 0.42` (`mpv/client.h` + `mpv/stream_cb.h`),
//! loaded dynamically via `libloading` (`flake.nix` / `docs/PLAN.md` §3–§4).

use std::ffi::{c_char, c_int, c_void};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use libloading::Library;
use vehicoule_core::CoreError;

// Exact `libmpv 0.42` (`mpv/client.h`) error codes.
pub const MPV_ERROR_SUCCESS: c_int = 0;
pub const MPV_ERROR_OPTION_NOT_FOUND: c_int = -5;
pub const MPV_ERROR_LOADING_FAILED: c_int = -13;
pub const MPV_ERROR_UNSUPPORTED: c_int = -18;
pub const MPV_ERROR_GENERIC: c_int = -20;

// Exact `libmpv 0.42` (`mpv/client.h`) property formats.
pub const MPV_FORMAT_NONE: c_int = 0;
pub const MPV_FORMAT_STRING: c_int = 1;
pub const MPV_FORMAT_FLAG: c_int = 3;
pub const MPV_FORMAT_INT64: c_int = 4;
pub const MPV_FORMAT_DOUBLE: c_int = 5;

// Exact `libmpv 0.42` (`mpv/client.h`) event IDs.
pub const MPV_EVENT_NONE: c_int = 0;
pub const MPV_EVENT_SHUTDOWN: c_int = 1;
pub const MPV_EVENT_COMMAND_REPLY: c_int = 5;
pub const MPV_EVENT_START_FILE: c_int = 6;
pub const MPV_EVENT_END_FILE: c_int = 7;
pub const MPV_EVENT_FILE_LOADED: c_int = 8;
pub const MPV_EVENT_SEEK: c_int = 20;
pub const MPV_EVENT_PLAYBACK_RESTART: c_int = 21;
pub const MPV_EVENT_PROPERTY_CHANGE: c_int = 22;

// Exact `libmpv 0.42` (`mpv/client.h`) end-file reasons.
pub const MPV_END_FILE_REASON_EOF: c_int = 0;
pub const MPV_END_FILE_REASON_STOP: c_int = 2;
pub const MPV_END_FILE_REASON_QUIT: c_int = 3;
pub const MPV_END_FILE_REASON_ERROR: c_int = 4;

/// Opaque `mpv_handle`.
#[repr(C)]
pub struct MpvHandle {
    _private: [u8; 0],
}

#[repr(C)]
pub struct MpvEventProperty {
    pub name: *const c_char,
    pub format: c_int,
    pub data: *mut c_void,
}

#[repr(C)]
pub struct MpvEventStartFile {
    pub playlist_entry_id: i64,
}

#[repr(C)]
pub struct MpvEventEndFile {
    pub reason: c_int,
    pub error: c_int,
    pub playlist_entry_id: i64,
    pub playlist_insert_id: i64,
    pub playlist_insert_num_entries: c_int,
}

#[repr(C)]
pub struct MpvEvent {
    pub event_id: c_int,
    pub error: c_int,
    pub reply_userdata: u64,
    pub data: *mut c_void,
}

pub type MpvStreamCbReadFn =
    unsafe extern "C" fn(cookie: *mut c_void, buf: *mut c_char, nbytes: u64) -> i64;
pub type MpvStreamCbSeekFn = unsafe extern "C" fn(cookie: *mut c_void, offset: i64) -> i64;
pub type MpvStreamCbSizeFn = unsafe extern "C" fn(cookie: *mut c_void) -> i64;
pub type MpvStreamCbCloseFn = unsafe extern "C" fn(cookie: *mut c_void);
pub type MpvStreamCbCancelFn = unsafe extern "C" fn(cookie: *mut c_void);
pub type MpvStreamCbOpenRoFn = unsafe extern "C" fn(
    user_data: *mut c_void,
    uri: *mut c_char,
    info: *mut MpvStreamCbInfo,
) -> c_int;

#[repr(C)]
pub struct MpvStreamCbInfo {
    pub cookie: *mut c_void,
    pub read_fn: Option<MpvStreamCbReadFn>,
    pub seek_fn: Option<MpvStreamCbSeekFn>,
    pub size_fn: Option<MpvStreamCbSizeFn>,
    pub close_fn: Option<MpvStreamCbCloseFn>,
    pub cancel_fn: Option<MpvStreamCbCancelFn>,
}

type FnMpvCreate = unsafe extern "C" fn() -> *mut MpvHandle;
type FnMpvInitialize = unsafe extern "C" fn(*mut MpvHandle) -> c_int;
type FnMpvTerminateDestroy = unsafe extern "C" fn(*mut MpvHandle);
type FnMpvSetOptionString =
    unsafe extern "C" fn(*mut MpvHandle, *const c_char, *const c_char) -> c_int;
type FnMpvCommand = unsafe extern "C" fn(*mut MpvHandle, *mut *const c_char) -> c_int;
type FnMpvCommandAsync = unsafe extern "C" fn(*mut MpvHandle, u64, *mut *const c_char) -> c_int;
type FnMpvSetProperty =
    unsafe extern "C" fn(*mut MpvHandle, *const c_char, c_int, *mut c_void) -> c_int;
type FnMpvGetProperty =
    unsafe extern "C" fn(*mut MpvHandle, *const c_char, c_int, *mut c_void) -> c_int;
type FnMpvObserveProperty =
    unsafe extern "C" fn(*mut MpvHandle, u64, *const c_char, c_int) -> c_int;
type FnMpvWaitEvent = unsafe extern "C" fn(*mut MpvHandle, f64) -> *mut MpvEvent;
type FnMpvWakeup = unsafe extern "C" fn(*mut MpvHandle);
type FnMpvStreamCbAddRo =
    unsafe extern "C" fn(*mut MpvHandle, *const c_char, *mut c_void, MpvStreamCbOpenRoFn) -> c_int;

/// Dynamically loaded LGPL `libmpv` function table.
/// Keeps the underlying [`Library`] alive for the lifetime of all handles referencing it.
pub struct MpvApi {
    _lib: Library,
    pub create: FnMpvCreate,
    pub initialize: FnMpvInitialize,
    pub terminate_destroy: FnMpvTerminateDestroy,
    pub set_option_string: FnMpvSetOptionString,
    pub command: FnMpvCommand,
    pub command_async: FnMpvCommandAsync,
    pub set_property: FnMpvSetProperty,
    pub get_property: FnMpvGetProperty,
    pub observe_property: FnMpvObserveProperty,
    pub wait_event: FnMpvWaitEvent,
    pub wakeup: FnMpvWakeup,
    pub stream_cb_add_ro: FnMpvStreamCbAddRo,
}

const _: fn() = || {
    fn assert_send_sync<T: Send + Sync>() {}
    assert_send_sync::<MpvApi>();
};

impl MpvApi {
    /// Dynamically loads LGPL `libmpv` from `$LIBMPV_LGPL_DIR`, macOS `.app` `../Frameworks/`,
    /// or standard OS library paths.
    ///
    /// Keeps the loaded [`Library`] alive for the lifetime of the process so `dlclose(libmpv)`
    /// never runs while FFmpeg/mpv thread-local state or audio backends are tearing down on Linux.
    pub fn load() -> Result<Arc<Self>, CoreError> {
        static LOADED: Mutex<Option<Arc<MpvApi>>> = Mutex::new(None);
        let mut slot = LOADED
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(api) = slot.as_ref() {
            return Ok(Arc::clone(api));
        }
        let api = Self::load_uncached()?;
        *slot = Some(Arc::clone(&api));
        Ok(api)
    }

    fn load_uncached() -> Result<Arc<Self>, CoreError> {
        let lib = open_libmpv()?;
        // SAFETY: All symbols match the exact `libmpv 0.42` C ABI (`mpv/client.h`, `stream_cb.h`),
        // and `_lib` is stored inside `MpvApi` so the resolved pointers remain valid for `Self`'s lifetime.
        unsafe {
            let create = *lib.get::<FnMpvCreate>(b"mpv_create\0").map_err(sym_err)?;
            let initialize = *lib
                .get::<FnMpvInitialize>(b"mpv_initialize\0")
                .map_err(sym_err)?;
            let terminate_destroy = *lib
                .get::<FnMpvTerminateDestroy>(b"mpv_terminate_destroy\0")
                .map_err(sym_err)?;
            let set_option_string = *lib
                .get::<FnMpvSetOptionString>(b"mpv_set_option_string\0")
                .map_err(sym_err)?;
            let command = *lib.get::<FnMpvCommand>(b"mpv_command\0").map_err(sym_err)?;
            let command_async = *lib
                .get::<FnMpvCommandAsync>(b"mpv_command_async\0")
                .map_err(sym_err)?;
            let set_property = *lib
                .get::<FnMpvSetProperty>(b"mpv_set_property\0")
                .map_err(sym_err)?;
            let get_property = *lib
                .get::<FnMpvGetProperty>(b"mpv_get_property\0")
                .map_err(sym_err)?;
            let observe_property = *lib
                .get::<FnMpvObserveProperty>(b"mpv_observe_property\0")
                .map_err(sym_err)?;
            let wait_event = *lib
                .get::<FnMpvWaitEvent>(b"mpv_wait_event\0")
                .map_err(sym_err)?;
            let wakeup = *lib.get::<FnMpvWakeup>(b"mpv_wakeup\0").map_err(sym_err)?;
            let stream_cb_add_ro = *lib
                .get::<FnMpvStreamCbAddRo>(b"mpv_stream_cb_add_ro\0")
                .map_err(sym_err)?;

            Ok(Arc::new(Self {
                _lib: lib,
                create,
                initialize,
                terminate_destroy,
                set_option_string,
                command,
                command_async,
                set_property,
                get_property,
                observe_property,
                wait_event,
                wakeup,
                stream_cb_add_ro,
            }))
        }
    }
}

fn sym_err(err: libloading::Error) -> CoreError {
    CoreError::Playback(format!("libmpv symbol lookup failed: {err}"))
}

fn open_libmpv() -> Result<Library, CoreError> {
    let candidates = candidate_library_paths();
    let mut last_err = String::from("no candidate paths");
    for path in candidates {
        // SAFETY: Opening a dynamic library with `libloading::Library::new` is standard FFI
        // loading for the bundled LGPL `libmpv` dynamic library.
        match unsafe { Library::new(&path) } {
            Ok(lib) => return Ok(lib),
            Err(e) => last_err = format!("{}: {e}", path.display()),
        }
    }
    Err(CoreError::Playback(format!(
        "failed to load libmpv: {last_err}"
    )))
}

fn candidate_library_paths() -> Vec<PathBuf> {
    let lib_names: &[&str] = if cfg!(target_os = "macos") {
        &["libmpv.2.dylib", "libmpv.dylib"]
    } else if cfg!(target_os = "windows") {
        &["libmpv-2.dll", "mpv-2.dll"]
    } else {
        &["libmpv.so.2", "libmpv.so"]
    };

    let mut out = Vec::new();
    if let Ok(dir) = std::env::var("LIBMPV_LGPL_DIR")
        && !dir.is_empty()
    {
        for name in lib_names {
            out.push(PathBuf::from(&dir).join(name));
        }
    }
    if let Ok(exe) = std::env::current_exe()
        && let Some(parent) = exe.parent()
    {
        for name in lib_names {
            out.push(parent.join("../Frameworks").join(name));
        }
    }
    for name in lib_names {
        out.push(PathBuf::from(name));
    }
    out
}
