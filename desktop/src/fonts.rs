//! Runtime Google Sans Flex variable font loader and `tnum` helper (`docs/DESIGN.md` §1).

use std::borrow::Cow;
use std::path::PathBuf;
use std::sync::{Arc, LazyLock};

use gpui_kit::{App, FontFeatures, SharedString};

pub const GOOGLE_SANS_FLEX: &str = "Google Sans Flex";
#[cfg(target_os = "macos")]
pub const SYSTEM_SANS_FALLBACK: &str = ".SystemUIFont";
#[cfg(not(target_os = "macos"))]
pub const SYSTEM_SANS_FALLBACK: &str = "sans-serif";
const FONT_FILE: &str = "GoogleSansFlex.ttf";

/// Lookup cascade: `<exe_dir>/../Resources/fonts/` → `<CARGO_MANIFEST_DIR>/assets/fonts/`.
pub fn candidate_font_paths() -> Vec<PathBuf> {
    let mut paths = Vec::with_capacity(2);
    if let Ok(exe) = std::env::current_exe()
        && let Some(dir) = exe.parent()
    {
        paths.push(dir.join("../Resources/fonts").join(FONT_FILE));
    }
    paths.push(
        PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("assets/fonts")
            .join(FONT_FILE),
    );
    paths
}

/// Loads `GoogleSansFlex.ttf` via lookup cascade, falling back gracefully to system sans-serif.
/// On macOS, registers at CoreText process scope so all named `wght` instances (`400..700`) load.
pub fn load_app_fonts(cx: &App) -> SharedString {
    let has_family = |cx: &App| {
        cx.text_system()
            .all_font_names()
            .iter()
            .any(|n| n == GOOGLE_SANS_FLEX)
    };
    for path in candidate_font_paths() {
        if !path.is_file() {
            continue;
        }
        #[cfg(target_os = "macos")]
        {
            register_coretext_process_font(&path);
            if has_family(cx) {
                return SharedString::from(GOOGLE_SANS_FLEX);
            }
        }
        if let Ok(bytes) = std::fs::read(&path)
            && cx.text_system().add_fonts(vec![Cow::Owned(bytes)]).is_ok()
            && has_family(cx)
        {
            return SharedString::from(GOOGLE_SANS_FLEX);
        }
    }
    SharedString::from(SYSTEM_SANS_FALLBACK)
}

/// Shared `FontFeatures` enabling tabular numerals (`tnum`) for durations and timestamps.
pub fn tabular_numerals() -> FontFeatures {
    static TNUM: LazyLock<Arc<Vec<(String, u32)>>> =
        LazyLock::new(|| Arc::new(vec![("tnum".into(), 1)]));
    FontFeatures(Arc::clone(&TNUM))
}

#[cfg(target_os = "macos")]
fn register_coretext_process_font(path: &std::path::Path) {
    use std::ffi::c_void;
    use std::os::unix::ffi::OsStrExt;
    use std::ptr;

    const K_CT_FONT_MANAGER_SCOPE_PROCESS: u32 = 1;

    // SAFETY: Standard Apple CoreFoundation C ABI symbols (`Boolean` = `u8`).
    #[link(name = "CoreFoundation", kind = "framework")]
    unsafe extern "C" {
        fn CFURLCreateFromFileSystemRepresentation(
            allocator: *const c_void,
            buffer: *const u8,
            buf_len: isize,
            is_directory: u8,
        ) -> *const c_void;
        fn CFRelease(cf: *const c_void);
    }

    // SAFETY: Standard Apple CoreText C ABI symbol (`Boolean` = `u8`).
    #[link(name = "CoreText", kind = "framework")]
    unsafe extern "C" {
        fn CTFontManagerRegisterFontsForURL(
            font_url: *const c_void,
            scope: u32,
            error: *mut *const c_void,
        ) -> u8;
    }

    let bytes = path.as_os_str().as_bytes();
    // SAFETY: `bytes` is a valid path slice of length `bytes.len()`.
    let url = unsafe {
        CFURLCreateFromFileSystemRepresentation(
            ptr::null(),
            bytes.as_ptr(),
            bytes.len() as isize,
            0,
        )
    };
    if url.is_null() {
        return;
    }
    let mut err: *const c_void = ptr::null();
    // SAFETY: `url` is a valid owned `CFURLRef`; `err` receives an optional retained `CFErrorRef`.
    unsafe {
        let _ = CTFontManagerRegisterFontsForURL(url, K_CT_FONT_MANAGER_SCOPE_PROCESS, &mut err);
        if !err.is_null() {
            CFRelease(err);
        }
        CFRelease(url);
    }
}
