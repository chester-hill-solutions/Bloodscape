use libloading::Library;
use std::ffi::{c_char, CStr};
use std::path::{Path, PathBuf};

#[cfg(all(target_os = "macos", feature = "native-host"))]
pub mod auth;
#[cfg(all(target_os = "macos", feature = "native-host"))]
pub mod ax;
#[cfg(all(target_os = "macos", feature = "native-host"))]
pub use ax::{AxLocationChange, AxNodeData, AxRect, AxTreeData, AxTreeUpdate, AxValue};
#[cfg(all(target_os = "macos", feature = "native-host"))]
mod console;
#[cfg(all(target_os = "macos", feature = "native-host"))]
pub use console::{ConsoleEntry, ConsoleSnapshot};
#[cfg(all(target_os = "macos", feature = "native-host"))]
mod cef150;
#[cfg(all(target_os = "macos", feature = "native-host"))]
pub mod downloads;
#[cfg(target_os = "macos")]
pub mod host_window;
#[cfg(target_os = "macos")]
pub use host_window::HostWindowId;
#[cfg(target_os = "macos")]
pub mod macos_accessibility;
#[cfg(target_os = "macos")]
pub mod macos_application;
#[cfg(all(target_os = "macos", feature = "native-host"))]
pub mod osr;
#[cfg(all(target_os = "macos", feature = "native-host"))]
pub mod osr_png;
#[cfg(all(target_os = "macos", feature = "native-host"))]
pub use osr::{
    OsrComposition, OsrError, OsrFrame, OsrImeRange, OsrKeyEvent, OsrKeyPhase, OsrMouseButton,
    OsrMouseEvent, OsrRect, OsrViewport,
};
#[cfg(all(target_os = "macos", feature = "native-host"))]
pub use osr_png::{OsrPng, MAX_PNG_BYTES};
#[cfg(all(target_os = "macos", feature = "native-host"))]
pub mod page_interaction;
#[cfg(all(target_os = "macos", feature = "native-host"))]
pub mod page_text;
#[cfg(all(target_os = "macos", feature = "native-host"))]
pub mod profiles;
#[cfg(all(target_os = "macos", feature = "native-host"))]
pub mod runtime;

pub const STABLE_API_VERSION: i32 = 14_800;
// Locked to the passed CEF 150 framework receipt in
// spike/rune-cef/.cache/cef150-evaluation/framework-api-check.json and the
// matching `stable_api` / `framework` fields in preparation.json.
pub const EXPECTED_MAC_API_HASH: &str = "c4a25b0e7f0beb51b9f5db9fb75904d11dd856a1";
pub const EXPECTED_CEF_VERSION: [i32; 4] = [150, 0, 9, 3542];
pub const EXPECTED_CHROMIUM_VERSION: [i32; 4] = [150, 0, 7871, 46];
pub const REQUIRED_SYMBOLS: [&[u8]; 3] = [
    b"cef_api_hash\0",
    b"cef_api_version\0",
    b"cef_version_info\0",
];

type CefApiHash = unsafe extern "C" fn(i32, i32) -> *const c_char;
type CefApiVersion = unsafe extern "C" fn() -> i32;
type CefVersionInfo = unsafe extern "C" fn(i32) -> i32;

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct CefVersion {
    pub cef: [i32; 4],
    pub chromium: [i32; 4],
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ProbeReport {
    pub framework_binary: PathBuf,
    pub api_version: i32,
    pub api_hash: String,
    pub version: CefVersion,
    pub runtime_initialized: bool,
    pub ui_validated: bool,
}

/// A validated framework image kept loaded for callers that install CEF-linked
/// Objective-C protocols or classes after inspecting its exported metadata.
pub struct LoadedFramework {
    pub report: ProbeReport,
    _library: Library,
}

impl LoadedFramework {
    /// Copy a function pointer from the validated CEF image. The owner must stay
    /// alive for every invocation of the returned pointer.
    ///
    /// # Safety
    /// The caller must select the exact signature declared by the pinned CEF
    /// headers and retain this `LoadedFramework` while using the pointer.
    pub unsafe fn get_symbol<T: Copy>(&self, name: &[u8]) -> Result<T, ProbeError> {
        let symbol = unsafe { self._library.get::<T>(name) }
            .map_err(|error| ProbeError::Load(error.to_string()))?;
        Ok(*symbol)
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum ProbeError {
    MissingPath(PathBuf),
    InvalidFrameworkPath(PathBuf),
    MissingSymbol(&'static str),
    NullApiHash,
    UnsupportedApiVersion(i32),
    ApiHashMismatch {
        expected: String,
        actual: String,
    },
    VersionMismatch {
        expected: CefVersion,
        actual: CefVersion,
    },
    Load(String),
}

impl std::fmt::Display for ProbeError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::MissingPath(path) => {
                write!(f, "framework path does not exist: {}", path.display())
            }
            Self::InvalidFrameworkPath(path) => write!(
                f,
                "not a CEF framework or framework binary: {}",
                path.display()
            ),
            Self::MissingSymbol(name) => {
                write!(f, "CEF framework is missing required symbol {name}")
            }
            Self::NullApiHash => f.write_str("cef_api_hash returned a null pointer"),
            Self::UnsupportedApiVersion(version) => write!(
                f,
                "CEF configured API version {version}, expected {STABLE_API_VERSION}"
            ),
            Self::ApiHashMismatch { expected, actual } => write!(
                f,
                "CEF API hash mismatch: expected {expected}, got {actual}"
            ),
            Self::VersionMismatch { expected, actual } => write!(
                f,
                "CEF/Chromium version mismatch: expected {:?}/{:?}, got {:?}/{:?}",
                expected.cef, expected.chromium, actual.cef, actual.chromium
            ),
            Self::Load(message) => write!(f, "could not load CEF framework: {message}"),
        }
    }
}

impl std::error::Error for ProbeError {}

pub fn framework_binary_path(path: &Path) -> Result<PathBuf, ProbeError> {
    if !path.exists() {
        return Err(ProbeError::MissingPath(path.to_path_buf()));
    }
    if path.is_file() {
        return Ok(path.to_path_buf());
    }
    if !path.is_dir() || path.extension().and_then(|s| s.to_str()) != Some("framework") {
        return Err(ProbeError::InvalidFrameworkPath(path.to_path_buf()));
    }
    let binary_name = path
        .file_stem()
        .and_then(|s| s.to_str())
        .ok_or_else(|| ProbeError::InvalidFrameworkPath(path.to_path_buf()))?;
    let binary = path.join(binary_name);
    if !binary.is_file() {
        return Err(ProbeError::InvalidFrameworkPath(path.to_path_buf()));
    }
    Ok(binary)
}

pub fn validate_report(
    api_version: i32,
    api_hash: &str,
    version: CefVersion,
) -> Result<(), ProbeError> {
    if api_version != STABLE_API_VERSION {
        return Err(ProbeError::UnsupportedApiVersion(api_version));
    }
    if api_hash != EXPECTED_MAC_API_HASH {
        return Err(ProbeError::ApiHashMismatch {
            expected: EXPECTED_MAC_API_HASH.to_owned(),
            actual: api_hash.to_owned(),
        });
    }
    let expected = CefVersion {
        cef: EXPECTED_CEF_VERSION,
        chromium: EXPECTED_CHROMIUM_VERSION,
    };
    if version != expected {
        return Err(ProbeError::VersionMismatch {
            expected,
            actual: version,
        });
    }
    Ok(())
}

fn check_required_symbols(
    mut has_symbol: impl FnMut(&'static [u8]) -> bool,
) -> Result<(), ProbeError> {
    for symbol in REQUIRED_SYMBOLS {
        if !has_symbol(symbol) {
            let name =
                std::str::from_utf8(&symbol[..symbol.len() - 1]).expect("static symbol is UTF-8");
            return Err(ProbeError::MissingSymbol(name));
        }
    }
    Ok(())
}

/// Load and inspect the CEF framework without initializing the browser runtime.
///
/// # Safety
/// Loading a dynamic library can execute its image initializers. The caller must pass a trusted CEF
/// framework path. The framework remains alive until every resolved function pointer is no longer
/// used; this function calls all pointers before its local `Library` is dropped and retains none.
pub unsafe fn probe_framework(path: &Path) -> Result<ProbeReport, ProbeError> {
    // SAFETY: the caller upholds the trusted-framework requirement. This convenience API does not
    // install framework-owned Objective-C objects, so unloading after metadata inspection is safe.
    Ok(unsafe { load_framework(path)? }.report)
}

/// Load and validate CEF while retaining its image for the returned value's lifetime.
///
/// # Safety
/// Loading a dynamic library can execute its image initializers. The caller must pass a trusted CEF
/// framework path. No raw function pointer escapes, and the returned owner keeps the image mapped.
pub unsafe fn load_framework(path: &Path) -> Result<LoadedFramework, ProbeError> {
    let framework_binary = framework_binary_path(path)?;
    // SAFETY: the caller is responsible for providing a trusted CEF image. Symbols are only called
    // with the exact signatures declared by cef_api_hash.h and cef_version_info.h.
    let library =
        unsafe { Library::new(&framework_binary) }.map_err(|e| ProbeError::Load(e.to_string()))?;
    check_required_symbols(|name| unsafe { library.get::<unsafe extern "C" fn()>(name).is_ok() })?;

    // SAFETY: signatures match the pinned CEF 150 generated C headers.
    let api_hash: libloading::Symbol<CefApiHash> = unsafe { library.get(REQUIRED_SYMBOLS[0]) }
        .map_err(|_| ProbeError::MissingSymbol("cef_api_hash"))?;
    // SAFETY: symbol type from cef_api_hash.h is `const char *(int, int)`.
    let hash_ptr = unsafe { api_hash(STABLE_API_VERSION, 0) };
    if hash_ptr.is_null() {
        return Err(ProbeError::NullApiHash);
    }
    // SAFETY: CEF owns this NUL-terminated static hash string for the library lifetime.
    let hash = unsafe { CStr::from_ptr(hash_ptr) }
        .to_string_lossy()
        .into_owned();

    // cef_api_version() reports the API version selected by the first cef_api_hash call.
    // SAFETY: signature from cef_api_hash.h is `int(void)`.
    let api_version: libloading::Symbol<CefApiVersion> =
        unsafe { library.get(REQUIRED_SYMBOLS[1]) }
            .map_err(|_| ProbeError::MissingSymbol("cef_api_version"))?;
    let selected_api = unsafe { api_version() };

    // cef_version_info(entry) returns one integer component for entries 0 through 7.
    // SAFETY: signature from cef_version_info.h is `int(int)`; indexes are the documented range.
    let version_info: libloading::Symbol<CefVersionInfo> =
        unsafe { library.get(REQUIRED_SYMBOLS[2]) }
            .map_err(|_| ProbeError::MissingSymbol("cef_version_info"))?;
    let component = |entry| unsafe { version_info(entry) };
    let version = CefVersion {
        cef: [component(0), component(1), component(2), component(3)],
        chromium: [component(4), component(5), component(6), component(7)],
    };
    validate_report(selected_api, &hash, version.clone())?;

    // Keep the loaded image available through later AppKit protocol/class setup. No function
    // pointers escape this method.
    Ok(LoadedFramework {
        report: ProbeReport {
            framework_binary,
            api_version: selected_api,
            api_hash: hash,
            version,
            runtime_initialized: false,
            ui_validated: false,
        },
        _library: library,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn expected_version() -> CefVersion {
        CefVersion {
            cef: EXPECTED_CEF_VERSION,
            chromium: EXPECTED_CHROMIUM_VERSION,
        }
    }

    #[test]
    fn validates_pinned_cef_chromium_tuple_and_stable_api_hash() {
        assert_eq!(
            validate_report(
                STABLE_API_VERSION,
                EXPECTED_MAC_API_HASH,
                expected_version()
            ),
            Ok(())
        );
        assert!(matches!(
            validate_report(STABLE_API_VERSION, "wrong", expected_version()),
            Err(ProbeError::ApiHashMismatch { .. })
        ));
        assert!(matches!(
            validate_report(
                STABLE_API_VERSION - 1,
                EXPECTED_MAC_API_HASH,
                expected_version()
            ),
            Err(ProbeError::UnsupportedApiVersion(_))
        ));
        let mut wrong_version = expected_version();
        wrong_version.chromium[2] += 1;
        assert!(matches!(
            validate_report(STABLE_API_VERSION, EXPECTED_MAC_API_HASH, wrong_version),
            Err(ProbeError::VersionMismatch { .. })
        ));
    }

    #[test]
    fn rejects_missing_framework_path_and_incomplete_framework_directory() {
        let absent = Path::new("/definitely/missing/Chromium Embedded Framework.framework");
        assert!(matches!(
            framework_binary_path(absent),
            Err(ProbeError::MissingPath(_))
        ));
        let dir = std::env::temp_dir().join(format!("cef-incomplete-{}", std::process::id()));
        let framework = dir.join("Missing.framework");
        std::fs::create_dir_all(&framework).unwrap();
        assert!(matches!(
            framework_binary_path(&framework),
            Err(ProbeError::InvalidFrameworkPath(_))
        ));
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn reports_the_first_missing_required_symbol() {
        let err = check_required_symbols(|symbol| symbol != b"cef_version_info\0").unwrap_err();
        assert_eq!(err, ProbeError::MissingSymbol("cef_version_info"));
    }

    /// R10 OSR-8a's gate: no call site in `crab-cef` may speak CDP.
    ///
    /// The generated bindings (`cef150.rs`) declare the host vtable and are
    /// ignored; a new DevTools message call, a dispatched input event, a page
    /// capture or an emulation override in the hand-written modules fails this
    /// test. `scripts/check-cdp-boundary.py` enforces the same rule in CI with
    /// an empty baseline.
    #[test]
    fn no_cdp_call_sites_in_the_hand_written_crab_cef_sources() {
        const FORBIDDEN: [&str; 5] = [
            concat!("send_dev", "_tools_message"),
            concat!("send_dev", "tools"),
            concat!("Input.", "dispatch"),
            concat!("Page.", "captureScreenshot"),
            concat!("Emulation.", "set"),
        ];
        let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
        let mut checked = 0;
        for entry in std::fs::read_dir(&source).expect("crab-cef/src is readable") {
            let path = entry.expect("directory entry").path();
            if path.extension().and_then(|value| value.to_str()) != Some("rs")
                || path.file_name().and_then(|value| value.to_str()) == Some("cef150.rs")
            {
                continue;
            }
            let text = std::fs::read_to_string(&path).expect("crab-cef source is UTF-8");
            for pattern in FORBIDDEN {
                assert!(
                    !text.contains(pattern),
                    "{} still contains {pattern}",
                    path.display()
                );
            }
            checked += 1;
        }
        assert!(
            checked > 0,
            "the CDP scan must read at least one source file"
        );
    }
}
