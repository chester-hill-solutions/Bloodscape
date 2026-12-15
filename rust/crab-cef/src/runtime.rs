//! Rust-owned, main-thread CEF browser runtime.
//!
//! This module is enabled with `native-host` on macOS. All CEF API structures
//! come from the checked-in bindings generated from the pinned CEF 150.0.9
//! headers in `cef150.rs`.

use std::collections::{BTreeMap, HashMap};
use std::ffi::c_void;
use std::ffi::CString;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::path::PathBuf;
use std::ptr::NonNull;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub use crate::ax::AxTreeUpdate;
use crate::ax::{
    AxLocationChange, AxNodeData, AxRect, AxTreeData, AxValue, MAX_AX_LOCATIONS,
    MAX_AX_NODE_ATTRIBUTES, MAX_AX_QUEUED_LOCATIONS, MAX_AX_QUEUED_NODES, MAX_AX_QUEUED_UPDATES,
    MAX_AX_STRING_BYTES, MAX_AX_UPDATE_NODES,
};
use crate::cef150;
use crate::console::{ConsoleBuffer, ConsoleSnapshot};
use crate::osr::{OsrFrame, OsrKeyEvent, OsrKeyPhase, OsrMouseButton, OsrMouseEvent, OsrViewport};
pub use crate::page_interaction::{
    ElementHandle, ElementHandlesRequest, ElementHandlesRequestId, ElementHandlesResult,
    PageAction, PageActionDiff, PageActionDiffEntry, PageActionRequest, PageActionRequestId,
    PageActionResult, ScreenshotRequest, ScreenshotRequestId, ScreenshotResult, ScrollRequest,
    ScrollRequestId, ScrollResult,
};
use crate::page_text;
pub use crate::page_text::{PageTextRequest, PageTextRequestId, PageTextResult, PageTextStatus};
#[path = "runtime_interaction.rs"]
mod runtime_interaction;
use objc2::rc::Retained;
use objc2::runtime::NSObjectProtocol;
use objc2::ClassType;
use objc2::MainThreadMarker;
use objc2_app_kit::NSView;
use objc2_foundation::{NSPoint, NSRect, NSSize};

pub use crate::auth::{AuthChallengeId, AuthResolution, PendingAuthChallenge};
#[path = "runtime_auth.rs"]
mod auth_runtime;
use auth_runtime::{
    cancel_auth_for_browser, cancel_auth_record, cancel_auth_records, next_auth_challenge_id,
    AuthChallengeMetadata, PendingAuthCallback, PendingAuthChallengeRecord, PendingAuthStore,
};

const _: () = assert!(cef150::CRAB_CEF_BINDINGS_API_VERSION == crate::STABLE_API_VERSION as u32);

/// Callback used to wake the Rune main loop after CEF schedules work.
pub type Waker = Arc<dyn Fn() + Send + Sync + 'static>;

/// Validated identity for one browser storage context.
#[derive(Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct ProfileId(String);

impl ProfileId {
    pub fn new(value: &str) -> Result<Self, CefError> {
        let valid = !value.is_empty()
            && value.len() <= 64
            && !value.starts_with('.')
            && value != "."
            && value != ".."
            && value
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.'));
        valid
            .then(|| Self(value.to_owned()))
            .ok_or_else(|| CefError::InvalidProfileId(value.to_owned()))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ProfileStorage {
    Persistent,
    InMemory,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ProfileSpec {
    pub id: ProfileId,
    pub storage: ProfileStorage,
}

impl ProfileSpec {
    fn default_profile() -> Self {
        Self {
            id: ProfileId("default".into()),
            storage: ProfileStorage::Persistent,
        }
    }
}

impl Default for ProfileSpec {
    fn default() -> Self {
        Self::default_profile()
    }
}

/// Filesystem locations for one isolated CEF runtime.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct CefPaths {
    pub framework: PathBuf,
    pub helper: PathBuf,
    pub resources: PathBuf,
    pub cache: PathBuf,
    /// Keychain behavior for this isolated runtime. The mock option is intended
    /// only for disposable development profiles.
    pub safe_storage: SafeStoragePolicy,
}

/// Selects whether Chromium safe storage may use the system keychain.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub enum SafeStoragePolicy {
    /// Preserve CEF's normal system-keychain behavior.
    #[default]
    SystemKeychain,
    /// Use Chromium's mock keychain for disposable profiles only.
    DisposableMockKeychain,
}

/// Top-left-origin logical-point rectangle supplied by Rune.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl Rect {
    pub fn is_valid(self) -> bool {
        self.x.is_finite()
            && self.y.is_finite()
            && self.width.is_finite()
            && self.height.is_finite()
            && self.width > 0.0
            && self.height > 0.0
    }
}

/// Stable ID assigned to a native CEF browser for the runtime lifetime.
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct BrowserId(pub i32);

/// What a windowless agent upload's file chooser answered.
///
/// Only produced for a browser with an armed upload, so an unanswered chooser
/// (no outcome yet) is distinguishable from one that was dismissed.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum OsrUploadOutcome {
    /// The chooser was continued with exactly the armed absolute path.
    Continued { files: Vec<String> },
    /// The chooser was dismissed, or asked for a mode an upload cannot satisfy.
    Cancelled,
}

/// Stable identity for one native window that hosts CEF browsers.
///
/// Defined in [`crate::host_window`] so the always-built macOS application
/// glue can use it without the `native-host` runtime being compiled in.
pub use crate::host_window::HostWindowId;

/// Stable identifier for one outstanding page dialog. IDs are never reused
/// during this process lifetime, so stale UI actions cannot resolve a new dialog.
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct PendingDialogId(pub u64);

static NEXT_PENDING_DIALOG_ID: AtomicU64 = AtomicU64::new(1);
static NEXT_PERMISSION_REQUEST_ID: AtomicU64 = AtomicU64::new(1);

/// Kind of a page-originated JavaScript dialog.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PageDialogKind {
    Alert,
    Confirm,
    Prompt,
    BeforeUnload { is_reload: bool },
}

/// Content-free projection metadata plus the page's dialog text for deliberate
/// review by the host UI. Dialogs do not focus or select their browser on arrival.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PendingPageDialog {
    pub id: PendingDialogId,
    pub browser_id: BrowserId,
    pub kind: PageDialogKind,
    pub origin: String,
    pub message: String,
    pub default_prompt_text: String,
}

/// Explicit answer for one exact pending dialog request.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum PageDialogDecision {
    Acknowledge,
    Accept,
    Dismiss,
    SubmitPrompt(String),
    Stay,
    Leave,
}

struct DialogAnswer {
    success: bool,
    prompt_text: Option<String>,
    stay_before_unload: bool,
}

fn dialog_answer(
    id: PendingDialogId,
    kind: PageDialogKind,
    decision: PageDialogDecision,
) -> Result<DialogAnswer, CefError> {
    let answer = match (kind, decision) {
        (PageDialogKind::Alert, PageDialogDecision::Acknowledge)
        | (PageDialogKind::Confirm, PageDialogDecision::Accept)
        | (PageDialogKind::BeforeUnload { .. }, PageDialogDecision::Leave) => DialogAnswer {
            success: true,
            prompt_text: None,
            stay_before_unload: false,
        },
        (PageDialogKind::Confirm, PageDialogDecision::Dismiss)
        | (PageDialogKind::Prompt, PageDialogDecision::Dismiss) => DialogAnswer {
            success: false,
            prompt_text: None,
            stay_before_unload: false,
        },
        (PageDialogKind::Prompt, PageDialogDecision::SubmitPrompt(text)) => DialogAnswer {
            success: true,
            prompt_text: Some(text),
            stay_before_unload: false,
        },
        (PageDialogKind::BeforeUnload { .. }, PageDialogDecision::Stay) => DialogAnswer {
            success: false,
            prompt_text: None,
            stay_before_unload: true,
        },
        (kind, _) => return Err(CefError::InvalidDialogDecision { dialog: id, kind }),
    };
    Ok(answer)
}

/// Browser state projected from live CEF callbacks and frame APIs.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BrowserFailure {
    /// The exact CEF `cef_errorcode_t` value reported for the main frame.
    pub code: i64,
    /// CEF's localized error description.
    pub message: String,
    /// The URL supplied by CEF for the failed main-frame load.
    pub url: String,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct BrowserSnapshot {
    pub url: String,
    pub title: String,
    pub loading: bool,
    /// CEF's measured navigation progress, from 0.0 through 1.0.
    pub progress: f64,
    pub can_go_back: bool,
    pub can_go_forward: bool,
    /// Read from the live CEF browser host when `browser_state` is requested.
    pub is_muted: bool,
    /// CEF zoom factor, where 1.0 is 100%; unavailable for invalid levels.
    pub zoom_factor: Option<f64>,
    /// CEF's last main-frame load failure, cleared when a new navigation starts.
    pub failure: Option<BrowserFailure>,
    /// Incremented whenever CEF reports a new main-frame load start.
    pub document_version: u64,
    pub error: Option<String>,
    pub closed: bool,
}

/// CEF metadata for one frame in a browser's current frame tree.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FrameInfo {
    pub frame_id: String,
    pub parent_frame_id: Option<String>,
    pub name: Option<String>,
    pub url: Option<String>,
    pub is_main: bool,
}

/// Bounded frame listing for one browser.
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct FrameSnapshot {
    pub frames: Vec<FrameInfo>,
    pub truncated: bool,
}

/// Stable ID assigned to one host-visible find operation.
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct FindRequestId(pub u64);

/// One CEF find-result notification. `final_update` marks CEF's terminal update
/// for the active native search; intermediate counts may change as frames load.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FindResult {
    pub request_id: FindRequestId,
    pub browser_id: BrowserId,
    pub document_version: u64,
    pub count: i32,
    pub active_ordinal: i32,
    pub final_update: bool,
}

/// Stable identifier for one explicit site permission review.
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct PermissionRequestId(pub u64);

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PermissionKind {
    Geolocation,
    Camera,
    Microphone,
    CameraAndMicrophone,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PendingPermission {
    pub id: PermissionRequestId,
    pub browser_id: BrowserId,
    pub document_version: u64,
    pub origin: String,
    pub kind: PermissionKind,
    pub prompt_id: Option<u64>,
    pub frame_id: Option<String>,
    pub is_main_frame: Option<bool>,
    pub requested_mask: u32,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PermissionDecision {
    Allow,
    Deny,
    Dismiss,
}

struct PendingPageText {
    id: PageTextRequestId,
    request: PageTextRequest,
    start_url: String,
    start_frame_identifier: String,
    document_version: u64,
    deadline: Instant,
}

struct PendingPermissionRecord {
    projection: PendingPermission,
    callback: PermissionCallback,
}

struct DownloadRuntimeState {
    store: Option<crate::downloads::DownloadStore>,
    ledger: Mutex<crate::downloads::DownloadLedger>,
    store_error: Option<String>,
}

struct RetainedDownloadCallback(NonNull<cef150::_cef_download_item_callback_t>);
unsafe impl Send for RetainedDownloadCallback {}

impl RetainedDownloadCallback {
    unsafe fn retain(pointer: *mut cef150::_cef_download_item_callback_t) -> Option<Self> {
        let pointer = NonNull::new(pointer)?;
        unsafe { app_add_child_ref(&mut (*pointer.as_ptr()).base) };
        Some(Self(pointer))
    }
    fn cancel(&self) -> bool {
        if let Some(cancel) = unsafe { self.0.as_ref() }.cancel {
            unsafe { cancel(self.0.as_ptr()) };
            true
        } else {
            false
        }
    }
    fn clone_ref(&self) -> Self {
        unsafe { app_add_child_ref(&mut (*self.0.as_ptr()).base) };
        Self(self.0)
    }
}
impl Drop for RetainedDownloadCallback {
    fn drop(&mut self) {
        unsafe { release_base(self.0.as_ptr().cast()) };
    }
}

struct PendingPermissionStore {
    records: Mutex<std::collections::BTreeMap<PermissionRequestId, PendingPermissionRecord>>,
}

impl Default for PendingPermissionStore {
    fn default() -> Self {
        Self {
            records: Mutex::new(std::collections::BTreeMap::new()),
        }
    }
}

impl PendingPermissionStore {
    fn insert(&self, record: PendingPermissionRecord) -> Result<(), PendingPermissionRecord> {
        let mut records = self.records.lock().unwrap_or_else(|p| p.into_inner());
        let per_browser = records
            .values()
            .filter(|item| item.projection.browser_id == record.projection.browser_id)
            .count();
        if records.len() >= MAX_PENDING_PERMISSIONS
            || per_browser >= MAX_PENDING_PERMISSIONS_PER_BROWSER
        {
            return Err(record);
        }
        records.insert(record.projection.id, record);
        Ok(())
    }

    fn snapshots(&self) -> Vec<PendingPermission> {
        self.records
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .values()
            .rev()
            .map(|record| record.projection.clone())
            .collect()
    }

    fn take(&self, id: PermissionRequestId) -> Option<PendingPermissionRecord> {
        self.records
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .remove(&id)
    }

    fn get(&self, id: PermissionRequestId) -> Option<PendingPermission> {
        self.records
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .get(&id)
            .map(|record| record.projection.clone())
    }

    fn cancel_browser(&self, browser: BrowserId) -> Vec<PendingPermissionRecord> {
        let mut records = self.records.lock().unwrap_or_else(|p| p.into_inner());
        let ids = records
            .iter()
            .filter_map(|(id, item)| (item.projection.browser_id == browser).then_some(*id))
            .collect::<Vec<_>>();
        ids.into_iter()
            .filter_map(|id| records.remove(&id))
            .collect()
    }

    fn cancel_frame(&self, browser: BrowserId, frame_id: &str) -> Vec<PendingPermissionRecord> {
        let mut records = self.records.lock().unwrap_or_else(|p| p.into_inner());
        let ids = records
            .iter()
            .filter_map(|(id, item)| {
                (item.projection.browser_id == browser
                    && item.projection.frame_id.as_deref() == Some(frame_id))
                .then_some(*id)
            })
            .collect::<Vec<_>>();
        ids.into_iter()
            .filter_map(|id| records.remove(&id))
            .collect()
    }

    fn dismiss_prompt(
        &self,
        browser: BrowserId,
        prompt_id: u64,
    ) -> Option<PendingPermissionRecord> {
        let mut records = self.records.lock().unwrap_or_else(|p| p.into_inner());
        let id = records.iter().find_map(|(id, item)| {
            (item.projection.browser_id == browser && item.projection.prompt_id == Some(prompt_id))
                .then_some(*id)
        })?;
        records.remove(&id)
    }
}

enum PermissionCallback {
    Geolocation(NonNull<cef150::_cef_permission_prompt_callback_t>),
    Media(NonNull<cef150::_cef_media_access_callback_t>),
}
// CEF permission callbacks are retained and only invoked/dropped by the main-thread runtime.
unsafe impl Send for PermissionCallback {}

impl PermissionCallback {
    fn from_geo(callback: OwnedCef<cef150::_cef_permission_prompt_callback_t>) -> Self {
        let ptr = NonNull::new(callback.as_ptr()).expect("owned callback pointer");
        std::mem::forget(callback);
        Self::Geolocation(ptr)
    }
    fn from_media(callback: OwnedCef<cef150::_cef_media_access_callback_t>) -> Self {
        let ptr = NonNull::new(callback.as_ptr()).expect("owned callback pointer");
        std::mem::forget(callback);
        Self::Media(ptr)
    }
    fn resolve(self, decision: PermissionDecision, mask: u32) {
        match self {
            Self::Geolocation(ptr) => {
                let result = match decision {
                    PermissionDecision::Allow => {
                        cef150::cef_permission_request_result_t_CEF_PERMISSION_RESULT_ACCEPT
                    }
                    PermissionDecision::Deny => {
                        cef150::cef_permission_request_result_t_CEF_PERMISSION_RESULT_DENY
                    }
                    PermissionDecision::Dismiss => {
                        cef150::cef_permission_request_result_t_CEF_PERMISSION_RESULT_DISMISS
                    }
                };
                if let Some(cont) = unsafe { ptr.as_ref() }.cont {
                    unsafe { cont(ptr.as_ptr(), result) };
                }
                unsafe { release_base(ptr.as_ptr().cast()) };
            }
            Self::Media(ptr) => {
                match decision {
                    PermissionDecision::Allow => {
                        if let Some(cont) = unsafe { ptr.as_ref() }.cont {
                            unsafe { cont(ptr.as_ptr(), mask) };
                        }
                    }
                    PermissionDecision::Deny | PermissionDecision::Dismiss => {
                        if let Some(cancel) = unsafe { ptr.as_ref() }.cancel {
                            unsafe { cancel(ptr.as_ptr()) };
                        }
                    }
                }
                unsafe { release_base(ptr.as_ptr().cast()) };
            }
        }
        std::mem::forget(self);
    }
}

impl Drop for PermissionCallback {
    fn drop(&mut self) {
        match self {
            Self::Geolocation(ptr) => unsafe { release_base(ptr.as_ptr().cast()) },
            Self::Media(ptr) => unsafe { release_base(ptr.as_ptr().cast()) },
        }
    }
}

#[derive(Clone, Debug)]
struct ActiveFind {
    id: FindRequestId,
    query: String,
    match_case: bool,
    document_version: u64,
    previous_identifier: Option<i32>,
    active_identifier: Option<i32>,
    awaiting_new_identifier: bool,
    followup_in_flight: bool,
    followup_traced: bool,
}

/// Main-thread-only CEF state. This API's methods are being implemented against
/// the pinned generated bindings; it intentionally is not `Send` or `Sync`.
pub struct CefRuntime {
    core: Option<RuntimeCore>,
    _main_thread_only: std::marker::PhantomData<std::rc::Rc<()>>,
}

/// Failures from CEF startup, native embedding, browser operations, or teardown.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PageActionRefusal {
    NotDisplayed,
    NotEditable,
    OutsideViewport,
    NotActionable,
}

impl std::fmt::Display for PageActionRefusal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::NotDisplayed => "not displayed",
            Self::NotEditable => "not editable",
            Self::OutsideViewport => "outside the viewport",
            Self::NotActionable => "not actionable",
        })
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum CefError {
    WrongThread,
    InvalidPath(PathBuf),
    InvalidProfileId(String),
    ProfileModeConflict {
        profile: ProfileId,
        existing: ProfileStorage,
        requested: ProfileStorage,
    },
    ProfileContextCreationFailed(ProfileId),
    ProfileContextNotReady(ProfileId),
    ProfileStorage(String),
    UnknownProfile(BrowserId),
    BrowserProfileMismatch(ProfileId),
    InvalidRect,
    ParentViewNotAttached,
    ParentViewUnavailable,
    HostWindowHasBrowsers(HostWindowId),
    InvalidConsoleLevel(String),
    ContextNotReady,
    Framework(crate::ProbeError),
    MissingSymbol(&'static str),
    InitializationFailed,
    BrowserCreationFailed,
    UnknownBrowser(BrowserId),
    UnknownDialog(PendingDialogId),
    InvalidDialogDecision {
        dialog: PendingDialogId,
        kind: PageDialogKind,
    },
    InvalidDialogCallback,
    UnknownPermission(PermissionRequestId),
    InvalidPermissionDecision(PermissionRequestId),
    StalePermission(PermissionRequestId),
    UnknownAuthChallenge(AuthChallengeId),
    StaleAuthChallenge(AuthChallengeId),
    InvalidAuthCredentials,
    DownloadStoreUnavailable(String),
    UnknownDownload(crate::downloads::DownloadKey),
    DownloadCancellationUnavailable(crate::downloads::DownloadKey),
    InvalidPageTextRequest,
    InvalidElementHandlesRequest,
    InvalidPageActionRequest,
    InvalidElementSelector(ElementHandlesRequestId),
    UnknownElementHandlesRequest(ElementHandlesRequestId),
    ElementHandlesTimedOut(ElementHandlesRequestId),
    ElementHandlesCancelled(ElementHandlesRequestId),
    ElementHandlesDocumentChanged(ElementHandlesRequestId),
    ElementHandlesBrowserClosed(ElementHandlesRequestId),
    MalformedElementHandlesReport(ElementHandlesRequestId),
    UnknownPageAction(PageActionRequestId),
    PageActionTimedOut(PageActionRequestId),
    PageActionCancelled(PageActionRequestId),
    PageActionDocumentChanged(PageActionRequestId),
    PageActionBrowserClosed(PageActionRequestId),
    MalformedPageActionReport(PageActionRequestId),
    PageActionRefused(PageActionRequestId, PageActionRefusal),
    PageActionNotActionable(PageActionRequestId),
    /// Another page action is already running in this browser.
    PageActionBusy(BrowserId),
    /// The handle named by a page action does not exist in the current document.
    PageActionNoSuchHandle(PageActionRequestId),
    InvalidPageScrollRequest,
    UnknownPageScroll(ScrollRequestId),
    PageScrollTimedOut(ScrollRequestId),
    PageScrollCancelled(ScrollRequestId),
    PageScrollDocumentChanged(ScrollRequestId),
    MalformedPageScrollReport(ScrollRequestId),
    InvalidScreenshotRequest,
    UnknownScreenshot(ScreenshotRequestId),
    ScreenshotTimedOut(ScreenshotRequestId),
    ScreenshotCancelled(ScreenshotRequestId),
    ScreenshotDocumentChanged(ScreenshotRequestId),
    MalformedScreenshotReport(ScreenshotRequestId),
    /// The tab has no renderer-side capture; windowed capture was removed with
    /// CDP and off-screen tabs capture from their OSR frame in `crab-app`.
    ScreenshotUnavailable(BrowserId),
    UnknownPageTextRequest(PageTextRequestId),
    PageTextTimedOut(PageTextRequestId),
    PageDocumentChanged(PageTextRequestId),
    PageBrowserClosed(PageTextRequestId),
    PageBrowserLoading(BrowserId),
    PageBrowserClosing(BrowserId),
    PageTextCancelled(PageTextRequestId),
    MalformedPageTextReport(PageTextRequestId),
    InvalidFindQuery,
    NoActiveFind(BrowserId),
    FindOperationPending(BrowserId),
    BrowsersStillOpen(usize),
    NotInitialized,
    Native(String),
    /// A file-dialog arm was requested for a browser that is not windowless.
    UploadRequiresWindowless(BrowserId),
}

impl std::fmt::Display for CefError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::WrongThread => f.write_str("CEF operation must run on the main thread"),
            Self::InvalidPath(path) => write!(f, "invalid CEF runtime path: {}", path.display()),
            Self::InvalidProfileId(id) => write!(f, "invalid browser profile ID: {id}"),
            Self::ProfileModeConflict {
                profile,
                existing,
                requested,
            } => write!(
                f,
                "profile {} already uses {existing:?} storage and cannot switch to {requested:?}",
                profile.as_str()
            ),
            Self::ProfileContextCreationFailed(profile) => write!(
                f,
                "CEF could not create request context for profile {}",
                profile.as_str()
            ),
            Self::ProfileContextNotReady(profile) => write!(
                f,
                "CEF request context for profile {} is still initializing",
                profile.as_str()
            ),
            Self::ProfileStorage(error) => write!(f, "profile storage is unavailable: {error}"),
            Self::UnknownProfile(browser) => {
                write!(f, "no retained profile identity for browser {}", browser.0)
            }
            Self::BrowserProfileMismatch(profile) => write!(
                f,
                "CEF browser request context did not match profile {}",
                profile.as_str()
            ),
            Self::InvalidRect => f.write_str("browser rectangle must be finite and non-empty"),
            Self::ParentViewNotAttached => {
                f.write_str("attach the Rune root NSView before creating a browser")
            }
            Self::ParentViewUnavailable => f.write_str("Rune root NSView could not be retained"),
            Self::HostWindowHasBrowsers(window) => write!(
                f,
                "cannot detach host window {} while it still owns CEF browsers",
                window.0
            ),
            Self::InvalidConsoleLevel(level) => write!(
                f,
                "invalid console level {level:?}; expected debug, info, warning, or error"
            ),
            Self::ContextNotReady => f.write_str("CEF browser context is not initialized yet"),
            Self::Framework(error) => write!(f, "CEF framework error: {error}"),
            Self::MissingSymbol(name) => write!(f, "CEF framework is missing {name}"),
            Self::InitializationFailed => f.write_str("cef_initialize returned false"),
            Self::BrowserCreationFailed => f.write_str("CEF could not create a windowed browser"),
            Self::UnknownBrowser(id) => write!(f, "unknown CEF browser {}", id.0),
            Self::UnknownDialog(id) => write!(f, "unknown or stale page dialog {}", id.0),
            Self::InvalidDialogDecision { dialog, kind } => {
                write!(
                    f,
                    "decision does not match page dialog {} ({kind:?})",
                    dialog.0
                )
            }
            Self::InvalidDialogCallback => f.write_str("CEF page dialog callback is invalid"),
            Self::UnknownPermission(id) => {
                write!(f, "unknown or stale permission request {}", id.0)
            }
            Self::InvalidPermissionDecision(id) => {
                write!(f, "permission request {} cannot accept that decision", id.0)
            }
            Self::StalePermission(id) => {
                write!(f, "permission request {} is no longer current", id.0)
            }
            Self::UnknownAuthChallenge(id) => {
                write!(f, "unknown or stale authentication challenge {}", id.0)
            }
            Self::StaleAuthChallenge(id) => {
                write!(f, "authentication challenge {} is no longer current", id.0)
            }
            Self::InvalidAuthCredentials => {
                f.write_str("authentication credentials exceed the native input limit")
            }
            Self::DownloadStoreUnavailable(error) => {
                write!(f, "download store is unavailable: {error}")
            }
            Self::UnknownDownload(key) => write!(
                f,
                "unknown download {} for browser {}",
                key.download_id, key.browser_id
            ),
            Self::DownloadCancellationUnavailable(key) => write!(
                f,
                "CEF cannot cancel download {} for browser {}",
                key.download_id, key.browser_id
            ),
            Self::InvalidPageTextRequest => f.write_str("page text request is outside its bounds"),
            Self::InvalidElementHandlesRequest => {
                f.write_str("element handle request is outside its bounds")
            }
            Self::InvalidPageActionRequest => f.write_str("page action is outside its bounds"),
            Self::InvalidElementSelector(id) => write!(
                f,
                "element handles request {} has an invalid selector",
                id.0
            ),
            Self::UnknownElementHandlesRequest(id) => {
                write!(f, "unknown element handles request {}", id.0)
            }
            Self::ElementHandlesTimedOut(id) => {
                write!(f, "element handles request {} timed out", id.0)
            }
            Self::ElementHandlesCancelled(id) => {
                write!(f, "element handles request {} was cancelled", id.0)
            }
            Self::ElementHandlesDocumentChanged(id) => write!(
                f,
                "page document changed during element handles request {}",
                id.0
            ),
            Self::ElementHandlesBrowserClosed(id) => {
                write!(f, "browser closed during element handles request {}", id.0)
            }
            Self::MalformedElementHandlesReport(id) => write!(
                f,
                "element handles report {} was malformed or exceeded its bound",
                id.0
            ),
            Self::UnknownPageAction(id) => write!(f, "unknown page action {}", id.0),
            Self::PageActionTimedOut(id) => write!(f, "page action {} timed out", id.0),
            Self::PageActionCancelled(id) => write!(f, "page action {} was cancelled", id.0),
            Self::PageActionDocumentChanged(id) => {
                write!(f, "page document changed during action {}", id.0)
            }
            Self::PageActionBrowserClosed(id) => write!(f, "browser closed during action {}", id.0),
            Self::MalformedPageActionReport(id) => write!(
                f,
                "page action report {} was malformed or exceeded its bound",
                id.0
            ),
            Self::PageActionRefused(id, reason) => {
                write!(f, "page action target {} was refused: {reason}", id.0)
            }
            Self::PageActionNotActionable(id) => {
                write!(f, "page action target {} is not actionable", id.0)
            }
            Self::PageActionBusy(browser) => {
                write!(
                    f,
                    "browser {} already has a page action in flight",
                    browser.0
                )
            }
            Self::PageActionNoSuchHandle(id) => {
                write!(
                    f,
                    "page action {} names a handle that is not in the document",
                    id.0
                )
            }
            Self::InvalidPageScrollRequest => {
                f.write_str("page scroll request is outside its bounds")
            }
            Self::UnknownPageScroll(id) => write!(f, "unknown page scroll request {}", id.0),
            Self::PageScrollTimedOut(id) => write!(f, "page scroll request {} timed out", id.0),
            Self::PageScrollCancelled(id) => {
                write!(f, "page scroll request {} was cancelled", id.0)
            }
            Self::PageScrollDocumentChanged(id) => {
                write!(f, "page document changed during scroll request {}", id.0)
            }
            Self::MalformedPageScrollReport(id) => write!(
                f,
                "page scroll report {} was malformed or exceeded its bound",
                id.0
            ),
            Self::InvalidScreenshotRequest => {
                f.write_str("screenshot request is outside its bounds")
            }
            Self::UnknownScreenshot(id) => write!(f, "unknown screenshot request {}", id.0),
            Self::ScreenshotTimedOut(id) => write!(f, "screenshot request {} timed out", id.0),
            Self::ScreenshotCancelled(id) => {
                write!(f, "screenshot request {} was cancelled", id.0)
            }
            Self::ScreenshotDocumentChanged(id) => {
                write!(
                    f,
                    "page document changed during screenshot request {}",
                    id.0
                )
            }
            Self::MalformedScreenshotReport(id) => write!(
                f,
                "screenshot report {} was malformed or exceeded its bound",
                id.0
            ),
            Self::ScreenshotUnavailable(browser) => write!(
                f,
                "browser {} has no renderer-side capture; capture off-screen tabs from their OSR frame",
                browser.0
            ),
            Self::UnknownPageTextRequest(id) => write!(f, "unknown page text request {}", id.0),
            Self::PageTextTimedOut(id) => write!(f, "page text request {} timed out", id.0),
            Self::PageDocumentChanged(id) => {
                write!(f, "page document changed during request {}", id.0)
            }
            Self::PageBrowserClosed(id) => {
                write!(f, "browser closed during page text request {}", id.0)
            }
            Self::PageBrowserLoading(id) => write!(f, "browser {} is still loading", id.0),
            Self::PageBrowserClosing(id) => write!(f, "browser {} is closing", id.0),
            Self::PageTextCancelled(id) => write!(f, "page text request {} was cancelled", id.0),
            Self::MalformedPageTextReport(id) => {
                write!(
                    f,
                    "page text report {} was malformed or exceeded its bound",
                    id.0
                )
            }
            Self::InvalidFindQuery => f.write_str("find query must contain 1–1024 UTF-8 bytes"),
            Self::NoActiveFind(id) => write!(f, "browser {} has no active find request", id.0),
            Self::FindOperationPending(id) => {
                write!(f, "browser {} is awaiting its CEF find identifier", id.0)
            }
            Self::BrowsersStillOpen(count) => {
                write!(f, "cannot shut down CEF with {count} browser(s) still open")
            }
            Self::NotInitialized => f.write_str("CEF runtime is not initialized"),
            Self::Native(message) => f.write_str(message),
            Self::UploadRequiresWindowless(id) => write!(
                f,
                "browser {} is not windowless; an agent upload needs an off-screen browser",
                id.0
            ),
        }
    }
}

impl std::error::Error for CefError {}

impl From<crate::ProbeError> for CefError {
    fn from(value: crate::ProbeError) -> Self {
        Self::Framework(value)
    }
}

impl From<crate::osr::OsrError> for CefError {
    fn from(value: crate::osr::OsrError) -> Self {
        // The enum is mirrored across crates that match on `CefError`, so the
        // off-screen layout failure stays inside the existing `Native` arm.
        Self::Native(format!("off-screen rendering: {value}"))
    }
}

type CefExecuteProcessFn = unsafe extern "C" fn(
    *const cef150::cef_main_args_t,
    *mut cef150::cef_app_t,
    *mut c_void,
) -> i32;
type CefInitializeFn = unsafe extern "C" fn(
    *const cef150::cef_main_args_t,
    *const cef150::cef_settings_t,
    *mut cef150::cef_app_t,
    *mut c_void,
) -> i32;
type CefShutdownFn = unsafe extern "C" fn();
type CefDoMessageLoopWorkFn = unsafe extern "C" fn();
type CefCreateBrowserSyncFn = unsafe extern "C" fn(
    *const cef150::cef_window_info_t,
    *mut cef150::cef_client_t,
    *const cef150::cef_string_t,
    *const cef150::cef_browser_settings_t,
    *mut c_void,
    *mut c_void,
) -> *mut cef150::cef_browser_t;
type CefCreateRequestContextFn = unsafe extern "C" fn(
    *const cef150::_cef_request_context_settings_t,
    *mut cef150::_cef_request_context_handler_t,
) -> *mut cef150::_cef_request_context_t;
type CefStringUserFreeFn = unsafe extern "C" fn(cef150::cef_string_userfree_t);
type CefStringListAllocFn = unsafe extern "C" fn() -> cef150::cef_string_list_t;
type CefStringListSizeFn = unsafe extern "C" fn(cef150::cef_string_list_t) -> usize;
type CefStringListValueFn =
    unsafe extern "C" fn(cef150::cef_string_list_t, usize, *mut cef150::cef_string_t) -> i32;
type CefStringListAppendFn =
    unsafe extern "C" fn(cef150::cef_string_list_t, *const cef150::cef_string_t);
type CefStringListFreeFn = unsafe extern "C" fn(cef150::cef_string_list_t);

#[derive(Clone, Copy)]
struct CefApi {
    initialize: CefInitializeFn,
    shutdown: CefShutdownFn,
    do_message_loop_work: CefDoMessageLoopWorkFn,
    create_browser_sync: CefCreateBrowserSyncFn,
    create_request_context: CefCreateRequestContextFn,
    free_userfree_string: CefStringUserFreeFn,
    string_list_alloc: CefStringListAllocFn,
    string_list_size: CefStringListSizeFn,
    string_list_value: CefStringListValueFn,
    string_list_append: CefStringListAppendFn,
    string_list_free: CefStringListFreeFn,
}

/// The three string-list calls a file-dialog handler needs at callback time.
///
/// Handlers only hold `Arc<RuntimeShared>`, not the runtime's full `CefApi`, so
/// these exports are mirrored here during initialization.
#[derive(Clone, Copy)]
struct StringListApi {
    alloc: CefStringListAllocFn,
    append: CefStringListAppendFn,
    free: CefStringListFreeFn,
}

struct RuntimeShared {
    snapshots: Mutex<std::collections::HashMap<BrowserId, BrowserSnapshot>>,
    console_buffers: Arc<Mutex<HashMap<BrowserId, ConsoleBuffer>>>,
    embedded_views: Mutex<std::collections::HashSet<BrowserId>>,
    hidden_browsers: Mutex<std::collections::HashSet<BrowserId>>,
    close_requested: Mutex<std::collections::HashSet<BrowserId>>,
    cancelled_close_requests: Mutex<std::collections::HashSet<BrowserId>>,
    close_ready: Mutex<std::collections::HashSet<BrowserId>>,
    dialogs: PendingDialogStore,
    permissions: PendingPermissionStore,
    auth_challenges: PendingAuthStore,
    auth_profiles: Mutex<std::collections::HashMap<BrowserId, ProfileSpec>>,
    downloads: Mutex<Option<Arc<DownloadRuntimeState>>>,
    download_callbacks:
        Mutex<std::collections::BTreeMap<crate::downloads::DownloadKey, RetainedDownloadCallback>>,
    download_errors: Mutex<std::collections::BTreeMap<crate::downloads::DownloadKey, String>>,
    page_text_pending: Mutex<std::collections::HashMap<String, PendingPageText>>,
    page_text_ids: Mutex<std::collections::HashMap<PageTextRequestId, String>>,
    page_text_results:
        Mutex<std::collections::HashMap<PageTextRequestId, Result<PageTextResult, CefError>>>,
    next_page_text_id: AtomicU64,
    interaction: runtime_interaction::InteractionShared,
    finds: Mutex<std::collections::HashMap<BrowserId, ActiveFind>>,
    last_find_identifier: Mutex<std::collections::HashMap<BrowserId, i32>>,
    find_results: Mutex<std::collections::VecDeque<FindResult>>,
    next_find_id: AtomicU64,
    scheduled_work: Mutex<Option<Instant>>,
    waker: Mutex<Option<Waker>>,
    free_userfree_string: CefStringUserFreeFn,
    context_ready: AtomicBool,
    /// Viewports for windowless browsers, plus the in-flight creation value.
    osr_viewports: Mutex<HashMap<BrowserId, crate::osr::OsrViewport>>,
    osr_pending_viewport: Mutex<Option<crate::osr::OsrViewport>>,
    osr_browsers: Mutex<std::collections::HashSet<BrowserId>>,
    osr_frames: Mutex<HashMap<BrowserId, crate::osr::OsrFrame>>,
    /// The popup widget each windowless browser is showing, if any.
    osr_popups: Mutex<HashMap<BrowserId, OsrPopup>>,
    /// The newest `OnImeCompositionRangeChanged` per windowless browser.
    osr_ime_ranges: Mutex<HashMap<BrowserId, crate::osr::OsrImeRange>>,
    /// One-shot file-dialog arms for windowless agent uploads. A browser has an
    /// entry only between `arm_osr_upload` and the chooser it was armed for, so
    /// CEF's default, person-owned chooser serves every other request.
    osr_uploads: Mutex<HashMap<BrowserId, PathBuf>>,
    /// The chooser's answer for a browser whose arm was consumed. The app takes
    /// this before arming another upload, and `clear_osr_browser` drops it.
    osr_upload_results: Mutex<HashMap<BrowserId, OsrUploadOutcome>>,
    /// The string-list exports needed to answer a CEF file dialog. Resolved at
    /// initialize; `None` only in tests that never exercise a chooser.
    string_list_api: Mutex<Option<StringListApi>>,
    /// Opt-in accessibility capture, one target per browser, so a windowless
    /// page can hand its tree to the embedding UI while windowed pages keep
    /// CEF's default platform implementation.
    ax_targets: Mutex<HashMap<BrowserId, Arc<AxTarget>>>,
    /// Captured updates, oldest first, already attributed to a browser.
    ax_updates: Mutex<std::collections::VecDeque<(BrowserId, AxTreeUpdate)>>,
    /// Location-only changes, in the same shape.
    ax_locations: Mutex<std::collections::VecDeque<(BrowserId, Vec<AxLocationChange>)>>,
}

/// One windowless popup widget: where CEF put it and what it last painted.
///
/// `rect` is view DIP from `OnPopupSize`; `frame` is device pixels from
/// `OnPaint(PET_POPUP)`. CEF already routes mouse input into the popup: its
/// OSR view hit-tests `popup_position_` in `SendMouseEvent` and offsets the
/// event before forwarding it, so composing the paint is the whole client-side
/// job. No click forwarding or coordinate offset belongs here.
#[derive(Clone, Debug, Default)]
struct OsrPopup {
    rect: Option<crate::osr::OsrRect>,
    frame: Option<crate::osr::OsrFrame>,
}

/// One browser's accessibility opt-in and identity.
///
/// CEF delivers `OnAccessibilityTreeChange` on the shared render handler, which
/// carries no browser argument; a client per browser is what lets the handler
/// name the page it is describing.
#[derive(Default)]
struct AxTarget {
    browser: std::sync::OnceLock<BrowserId>,
    enabled: AtomicBool,
}

impl RuntimeShared {
    fn new(free_userfree_string: CefStringUserFreeFn, initial_work: Option<Instant>) -> Self {
        Self {
            snapshots: Mutex::new(std::collections::HashMap::new()),
            console_buffers: Arc::new(Mutex::new(HashMap::new())),
            embedded_views: Mutex::new(std::collections::HashSet::new()),
            hidden_browsers: Mutex::new(std::collections::HashSet::new()),
            close_requested: Mutex::new(std::collections::HashSet::new()),
            cancelled_close_requests: Mutex::new(std::collections::HashSet::new()),
            close_ready: Mutex::new(std::collections::HashSet::new()),
            dialogs: PendingDialogStore::default(),
            permissions: PendingPermissionStore::default(),
            auth_challenges: PendingAuthStore::default(),
            auth_profiles: Mutex::new(std::collections::HashMap::new()),
            downloads: Mutex::new(None),
            download_callbacks: Mutex::new(std::collections::BTreeMap::new()),
            download_errors: Mutex::new(std::collections::BTreeMap::new()),
            page_text_pending: Mutex::new(std::collections::HashMap::new()),
            page_text_ids: Mutex::new(std::collections::HashMap::new()),
            page_text_results: Mutex::new(std::collections::HashMap::new()),
            next_page_text_id: AtomicU64::new(1),
            interaction: runtime_interaction::InteractionShared::default(),
            finds: Mutex::new(std::collections::HashMap::new()),
            last_find_identifier: Mutex::new(std::collections::HashMap::new()),
            find_results: Mutex::new(std::collections::VecDeque::new()),
            next_find_id: AtomicU64::new(1),
            scheduled_work: Mutex::new(initial_work),
            waker: Mutex::new(None),
            free_userfree_string,
            context_ready: AtomicBool::new(false),
            osr_viewports: Mutex::new(HashMap::new()),
            osr_pending_viewport: Mutex::new(None),
            osr_browsers: Mutex::new(std::collections::HashSet::new()),
            osr_frames: Mutex::new(HashMap::new()),
            osr_popups: Mutex::new(HashMap::new()),
            osr_ime_ranges: Mutex::new(HashMap::new()),
            osr_uploads: Mutex::new(HashMap::new()),
            osr_upload_results: Mutex::new(HashMap::new()),
            string_list_api: Mutex::new(None),
            ax_targets: Mutex::new(HashMap::new()),
            ax_updates: Mutex::new(std::collections::VecDeque::new()),
            ax_locations: Mutex::new(std::collections::VecDeque::new()),
        }
    }

    fn register_embedded_view(&self, id: BrowserId) {
        self.embedded_views
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(id);
    }

    /// Hold the viewport for a windowless browser that is still being created.
    /// `GetViewRect` can run inside `create_browser_sync`, before the browser ID
    /// is known, so the newest pending viewport answers for any unknown ID.
    fn set_pending_osr_viewport(&self, viewport: Option<crate::osr::OsrViewport>) {
        *self
            .osr_pending_viewport
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = viewport;
    }

    fn register_osr_browser(&self, id: BrowserId, viewport: crate::osr::OsrViewport) {
        self.set_osr_viewport(id, viewport);
        self.osr_browsers
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(id);
        self.set_pending_osr_viewport(None);
    }

    /// Store the viewport `GetViewRect` will answer, returning the previous one.
    ///
    /// `WasResized` can synchronously call `GetViewRect`, so the new size must
    /// be visible before the host is notified.
    fn set_osr_viewport(
        &self,
        id: BrowserId,
        viewport: crate::osr::OsrViewport,
    ) -> Option<crate::osr::OsrViewport> {
        self.osr_viewports
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(id, viewport)
    }

    fn osr_viewport(&self, id: BrowserId) -> Option<crate::osr::OsrViewport> {
        let viewport = self
            .osr_viewports
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&id)
            .copied();
        viewport.or_else(|| {
            *self
                .osr_pending_viewport
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
        })
    }

    fn is_osr_browser(&self, id: BrowserId) -> bool {
        self.osr_browsers
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .contains(&id)
    }

    fn set_string_list_api(&self, api: StringListApi) {
        *self
            .string_list_api
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(api);
    }

    fn string_list_api(&self) -> Option<StringListApi> {
        *self
            .string_list_api
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Arm one windowless browser's next file chooser with an absolute path.
    ///
    /// A non-windowless browser is refused: this path exists so an agent tab
    /// with no native window can answer a chooser it triggered. Re-arming while
    /// the previous answer is still unread is refused rather than overwritten.
    fn arm_osr_upload(&self, id: BrowserId, path: PathBuf) -> Result<(), CefError> {
        if !self.is_osr_browser(id) {
            return Err(CefError::UploadRequiresWindowless(id));
        }
        let mut uploads = self
            .osr_uploads
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if uploads.contains_key(&id) {
            return Err(CefError::Native(
                "an upload chooser is already armed for this browser".into(),
            ));
        }
        let mut results = self
            .osr_upload_results
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        results.remove(&id);
        uploads.insert(id, path);
        Ok(())
    }

    fn disarm_osr_upload(&self, id: BrowserId) {
        self.osr_uploads
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        self.osr_upload_results
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
    }

    /// Whether any browser is waiting for a chooser answer.
    ///
    /// `GetDialogHandler` consults this: with nothing armed CEF keeps its
    /// default, person-owned dialog implementation.
    fn osr_upload_armed(&self) -> bool {
        !self
            .osr_uploads
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .is_empty()
    }

    fn take_osr_upload(&self, id: BrowserId) -> Option<PathBuf> {
        self.osr_uploads
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id)
    }

    fn finish_osr_upload(&self, id: BrowserId, outcome: OsrUploadOutcome) {
        self.osr_upload_results
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(id, outcome);
    }

    fn osr_upload_outcome(&self, id: BrowserId) -> Option<OsrUploadOutcome> {
        self.osr_upload_results
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&id)
            .cloned()
    }

    fn clear_osr_browser(&self, id: BrowserId) {
        self.osr_viewports
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        self.osr_browsers
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        self.osr_frames
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        self.osr_popups
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        self.osr_ime_ranges
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        self.disarm_osr_upload(id);
    }

    /// Reuse the browser's frame buffer when its size has not changed and
    /// allocate a new one otherwise. Latest paint wins; there is no queue.
    fn store_osr_frame(&self, id: BrowserId, width: i32, height: i32, source: &[u8]) {
        if !self.is_osr_browser(id) {
            return;
        }
        let Ok(expected) = crate::osr::frame_bytes(width, height) else {
            return;
        };
        if source.len() != expected {
            return;
        }
        let mut frames = self
            .osr_frames
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(frame) = frames
            .get_mut(&id)
            .filter(|frame| frame.has_size(width, height))
        {
            let _ = frame.copy_from_bgra(source);
            return;
        }
        if let Ok(frame) = crate::osr::OsrFrame::from_bgra(width, height, source) {
            frames.insert(id, frame);
        }
    }

    /// Record a popup widget's visibility. Showing starts a new popup, so a
    /// frame left from the previous one cannot reappear before CEF paints it.
    fn set_osr_popup_shown(&self, id: BrowserId, shown: bool) {
        if !self.is_osr_browser(id) {
            return;
        }
        let mut popups = self
            .osr_popups
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if shown {
            popups.insert(id, OsrPopup::default());
        } else {
            popups.remove(&id);
        }
    }

    /// Record the popup widget's rectangle, in view DIP.
    fn store_osr_popup_size(&self, id: BrowserId, rect: crate::osr::OsrRect) {
        if !self.is_osr_browser(id) {
            return;
        }
        let mut popups = self
            .osr_popups
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(popup) = popups.get_mut(&id) {
            popup.rect = Some(rect);
        }
    }

    /// Keep the newest popup paint, in device pixels.
    fn store_osr_popup_frame(&self, id: BrowserId, width: i32, height: i32, source: &[u8]) {
        if !self.is_osr_browser(id) {
            return;
        }
        let Ok(expected) = crate::osr::frame_bytes(width, height) else {
            return;
        };
        if source.len() != expected {
            return;
        }
        let Ok(frame) = crate::osr::OsrFrame::from_bgra(width, height, source) else {
            return;
        };
        let mut popups = self
            .osr_popups
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(popup) = popups.get_mut(&id) {
            popup.frame = Some(frame);
        }
    }

    /// Take the newest view frame with any popup widget composed over it.
    ///
    /// The popup rect is view DIP and its paint is device pixels, so placement
    /// scales the rect origin the same way `GetScreenInfo` scales the view.
    /// Composition happens on take rather than on paint, which keeps it
    /// correct whichever of the two paints arrives last.
    fn take_osr_frame(&self, id: BrowserId) -> Option<crate::osr::OsrFrame> {
        let mut frame = self
            .osr_frames
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id)?;
        let popup = self
            .osr_popups
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&id)
            .cloned();
        if let Some(OsrPopup {
            rect: Some(rect),
            frame: Some(popup_frame),
        }) = popup
        {
            let scale = self
                .osr_viewport(id)
                .map_or(1.0, |viewport| viewport.device_scale);
            let x = (f64::from(rect.x) * scale).round() as i32;
            let y = (f64::from(rect.y) * scale).round() as i32;
            frame.overlay(&popup_frame, x, y);
        }
        Some(frame)
    }

    /// Latest-wins: CEF reports a composition range each time it changes, and
    /// only the newest one can describe where the candidate window goes.
    fn store_osr_ime_range(&self, id: BrowserId, range: crate::osr::OsrImeRange) {
        if !self.is_osr_browser(id) {
            return;
        }
        self.osr_ime_ranges
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(id, range);
    }

    fn osr_ime_range(&self, id: BrowserId) -> Option<crate::osr::OsrImeRange> {
        self.osr_ime_ranges
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&id)
            .cloned()
    }

    ///
    /// Register one browser's accessibility target. The client CEF calls for
    /// that browser holds the same `Arc`, so a payload can name its page.
    fn register_ax_target(&self, id: BrowserId, target: Arc<AxTarget>) {
        self.ax_targets
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(id, target);
    }

    fn ax_target(&self, id: BrowserId) -> Option<Arc<AxTarget>> {
        self.ax_targets
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&id)
            .cloned()
    }

    /// Forget one closed browser's target and anything it left queued.
    fn forget_ax(&self, id: BrowserId) {
        self.ax_targets
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        self.drop_ax_updates(id);
    }

    /// Drop one browser's queued updates, keeping its target so it can capture
    /// again after a re-graft.
    fn drop_ax_updates(&self, id: BrowserId) {
        self.ax_updates
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .retain(|(owner, _)| *owner != id);
        self.ax_locations
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .retain(|(owner, _)| *owner != id);
    }

    /// Keep the newest updates; the oldest goes when either bound is reached, so
    /// a stalled reader cannot pin a whole document's trees.
    fn push_ax_update(&self, id: BrowserId, update: AxTreeUpdate) {
        let mut updates = self
            .ax_updates
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        updates.push_back((id, update));
        let total = |updates: &std::collections::VecDeque<(BrowserId, AxTreeUpdate)>| {
            updates
                .iter()
                .map(|(_, update)| update.nodes.len())
                .sum::<usize>()
        };
        while updates.len() > MAX_AX_QUEUED_UPDATES
            || (updates.len() > 1 && total(&updates) > MAX_AX_QUEUED_NODES)
        {
            updates.pop_front();
        }
    }

    fn take_ax_updates(&self, browser: Option<BrowserId>) -> Vec<(BrowserId, AxTreeUpdate)> {
        let mut updates = self
            .ax_updates
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut kept = std::collections::VecDeque::with_capacity(updates.len());
        let mut taken = Vec::new();
        for entry in updates.drain(..) {
            if browser.is_none_or(|id| entry.0 == id) {
                taken.push(entry);
            } else {
                kept.push_back(entry);
            }
        }
        *updates = kept;
        taken
    }

    /// Keep the newest location payloads; the oldest falls off at the bound.
    fn push_ax_locations(&self, id: BrowserId, changes: Vec<AxLocationChange>) {
        if changes.is_empty() {
            return;
        }
        let mut queued = self
            .ax_locations
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        queued.push_back((id, changes));
        while queued.len() > MAX_AX_QUEUED_LOCATIONS {
            queued.pop_front();
        }
    }

    fn take_ax_locations(
        &self,
        browser: Option<BrowserId>,
    ) -> Vec<(BrowserId, Vec<AxLocationChange>)> {
        let mut queued = self
            .ax_locations
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut kept = std::collections::VecDeque::with_capacity(queued.len());
        let mut taken = Vec::new();
        for entry in queued.drain(..) {
            if browser.is_none_or(|id| entry.0 == id) {
                taken.push(entry);
            } else {
                kept.push_back(entry);
            }
        }
        *queued = kept;
        taken
    }

    fn set_browser_hidden(&self, id: BrowserId, hidden: bool) {
        let mut hidden_browsers = self
            .hidden_browsers
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if hidden {
            hidden_browsers.insert(id);
        } else {
            hidden_browsers.remove(&id);
        }
    }

    fn should_cancel_focus(&self, id: BrowserId) -> bool {
        self.hidden_browsers
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .contains(&id)
    }

    fn mark_close_ready(&self, id: BrowserId) -> bool {
        let embedded = self
            .embedded_views
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .contains(&id);
        if !embedded && !self.is_osr_browser(id) {
            return false;
        }
        self.close_ready
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(id);
        true
    }

    fn is_close_ready(&self, id: BrowserId) -> bool {
        self.close_ready
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .contains(&id)
    }

    fn begin_close_request(&self, id: BrowserId) -> bool {
        self.close_requested
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(id)
    }

    fn clear_close_request(&self, id: BrowserId, notify: bool) -> bool {
        let cancelled = self
            .close_requested
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        if cancelled && notify {
            self.cancelled_close_requests
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .insert(id);
        }
        if cancelled {
            self.auth_challenges.set_closing(id, false);
        }
        cancelled
    }

    fn take_cancelled_close_requests(&self) -> Vec<BrowserId> {
        let mut cancelled = self
            .cancelled_close_requests
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut ids = cancelled.drain().collect::<Vec<_>>();
        ids.sort_unstable();
        ids
    }

    fn close_ready_ids(&self) -> Vec<BrowserId> {
        let mut ids = self
            .close_ready
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .iter()
            .copied()
            .collect::<Vec<_>>();
        ids.sort_unstable();
        ids
    }

    fn finish_close(&self, id: BrowserId) {
        self.auth_challenges.mark_closed(id);
        self.auth_profiles
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .remove(&id);
        self.clear_close_request(id, false);
        self.cancelled_close_requests
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        cancel_pending_dialogs(self, id, false);
        cancel_auth_for_browser(self, id, "close");
        drop(self.permissions.cancel_browser(id));
        if let Some(downloads) = self
            .downloads
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .clone()
        {
            let keys = downloads
                .ledger
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .snapshots()
                .into_iter()
                .filter(|item| item.key.browser_id == id.0 && !item.phase.is_terminal())
                .map(|item| item.key)
                .collect::<Vec<_>>();
            {
                let mut ledger = downloads.ledger.lock().unwrap_or_else(|p| p.into_inner());
                for key in keys {
                    ledger.close_unconfirmed(key);
                }
            }
        }
        let callbacks = {
            let mut callbacks = self
                .download_callbacks
                .lock()
                .unwrap_or_else(|p| p.into_inner());
            let keys = callbacks
                .keys()
                .filter(|key| key.browser_id == id.0)
                .copied()
                .collect::<Vec<_>>();
            keys.into_iter()
                .filter_map(|key| callbacks.remove(&key))
                .collect::<Vec<_>>()
        };
        drop(callbacks);
        cancel_page_text_for_browser(self, id, CefError::PageBrowserClosed);
        runtime_interaction::cancel_browser(self, id, false);
        clear_find_for_browser(self, id);
        self.last_find_identifier
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        self.close_ready
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        self.embedded_views
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        self.hidden_browsers
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        self.clear_osr_browser(id);
    }

    fn wake(&self) {
        let waker = self
            .waker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone();
        if let Some(waker) = waker {
            let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| waker()));
        }
    }

    fn schedule_work(&self, delay_ms: i64) {
        let delay = Duration::from_millis(delay_ms.max(0) as u64);
        *self
            .scheduled_work
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(Instant::now() + delay);
        self.wake();
    }
}

#[repr(C)]
struct AppObject {
    interface: cef150::cef_app_t,
    refs: std::sync::atomic::AtomicUsize,
    browser_process: *mut BrowserProcessObject,
}

#[repr(C)]
struct BrowserProcessObject {
    interface: cef150::cef_browser_process_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    shared: Arc<RuntimeShared>,
}

#[repr(C)]
struct ClientObject {
    interface: cef150::cef_client_t,
    refs: std::sync::atomic::AtomicUsize,
    request: *mut RequestObject,
    life_span: *mut LifeSpanObject,
    load: *mut LoadObject,
    display: *mut DisplayObject,
    focus: *mut FocusObject,
    find: *mut FindObject,
    js_dialog: *mut JsDialogObject,
    permission: *mut PermissionObject,
    download: *mut DownloadObject,
    dialog: *mut DialogObject,
    render: *mut RenderObject,
}

#[repr(C)]
struct RequestObject {
    interface: cef150::_cef_request_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    shared: Arc<RuntimeShared>,
}

#[repr(C)]
struct LifeSpanObject {
    interface: cef150::cef_life_span_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    shared: Arc<RuntimeShared>,
}

#[repr(C)]
struct LoadObject {
    interface: cef150::cef_load_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    shared: Arc<RuntimeShared>,
}

#[repr(C)]
struct DisplayObject {
    interface: cef150::cef_display_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    shared: Arc<RuntimeShared>,
}

#[repr(C)]
struct FocusObject {
    interface: cef150::_cef_focus_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    shared: Arc<RuntimeShared>,
}

#[repr(C)]
struct FindObject {
    interface: cef150::_cef_find_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    shared: Arc<RuntimeShared>,
}

#[repr(C)]
struct JsDialogObject {
    interface: cef150::_cef_jsdialog_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    shared: Arc<RuntimeShared>,
}

#[repr(C)]
struct PermissionObject {
    interface: cef150::_cef_permission_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    shared: Arc<RuntimeShared>,
}

#[repr(C)]
struct DownloadObject {
    interface: cef150::_cef_download_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    shared: Arc<RuntimeShared>,
}

/// File-dialog handler shared by every browser. It is only exposed to CEF
/// while [`RuntimeShared::osr_upload_armed`], so CEF's default, person-owned
/// file chooser answers every request that is not an armed agent upload.
#[repr(C)]
struct DialogObject {
    interface: cef150::_cef_dialog_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    shared: Arc<RuntimeShared>,
}

/// Render handler shared by every browser; it only acts on windowless browsers
/// registered as off-screen in [`RuntimeShared`].
#[repr(C)]
struct RenderObject {
    interface: cef150::_cef_render_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    shared: Arc<RuntimeShared>,
    accessibility: *mut AccessibilityObject,
    ax: Arc<AxTarget>,
}

/// Accessibility handler for one browser's client. It only hears updates while
/// that browser's [`AxTarget`] is enabled, so a page whose tree nobody grafts
/// keeps CEF's default platform implementation.
#[repr(C)]
struct AccessibilityObject {
    interface: cef150::_cef_accessibility_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    shared: Arc<RuntimeShared>,
    ax: Arc<AxTarget>,
}

struct ProfileContextReadiness {
    ready: AtomicBool,
    shared: Arc<RuntimeShared>,
}

#[repr(C)]
struct ProfileContextHandlerObject {
    interface: cef150::_cef_request_context_handler_t,
    refs: std::sync::atomic::AtomicUsize,
    readiness: Arc<ProfileContextReadiness>,
}

macro_rules! ref_count_callbacks {
    ($add:ident, $release:ident, $one:ident, $many:ident, $interface:ty, $owner:ty, $cleanup:path) => {
        unsafe extern "C" fn $add(base: *mut cef150::cef_base_ref_counted_t) {
            if !base.is_null() {
                let object = unsafe { &*base.cast::<$owner>() };
                object
                    .refs
                    .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            }
        }
        unsafe extern "C" fn $release(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
            if base.is_null() {
                return 0;
            }
            let object = unsafe { &*base.cast::<$owner>() };
            if object
                .refs
                .fetch_sub(1, std::sync::atomic::Ordering::AcqRel)
                == 1
            {
                let owner = unsafe { Box::from_raw(base.cast::<$owner>()) };
                let _: core::marker::PhantomData<$interface> = core::marker::PhantomData;
                unsafe { $cleanup(owner) };
                1
            } else {
                0
            }
        }
        unsafe extern "C" fn $one(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
            if base.is_null() {
                return 0;
            }
            let object = unsafe { &*base.cast::<$owner>() };
            i32::from(object.refs.load(std::sync::atomic::Ordering::Acquire) == 1)
        }
        unsafe extern "C" fn $many(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
            if base.is_null() {
                return 0;
            }
            let object = unsafe { &*base.cast::<$owner>() };
            i32::from(object.refs.load(std::sync::atomic::Ordering::Acquire) >= 1)
        }
    };
}

ref_count_callbacks!(
    app_add_ref,
    app_release,
    app_has_one_ref,
    app_has_at_least_one_ref,
    cef150::cef_app_t,
    AppObject,
    cleanup_app
);
ref_count_callbacks!(
    permission_add_ref,
    permission_release,
    permission_has_one_ref,
    permission_has_at_least_one_ref,
    cef150::_cef_permission_handler_t,
    PermissionObject,
    cleanup_permission
);
ref_count_callbacks!(
    download_add_ref,
    download_release,
    download_has_one_ref,
    download_has_at_least_one_ref,
    cef150::_cef_download_handler_t,
    DownloadObject,
    cleanup_download
);
ref_count_callbacks!(
    dialog_add_ref,
    dialog_release,
    dialog_has_one_ref,
    dialog_has_at_least_one_ref,
    cef150::_cef_dialog_handler_t,
    DialogObject,
    cleanup_dialog
);
ref_count_callbacks!(
    render_add_ref,
    render_release,
    render_has_one_ref,
    render_has_at_least_one_ref,
    cef150::_cef_render_handler_t,
    RenderObject,
    cleanup_render
);
ref_count_callbacks!(
    accessibility_add_ref,
    accessibility_release,
    accessibility_has_one_ref,
    accessibility_has_at_least_one_ref,
    cef150::_cef_accessibility_handler_t,
    AccessibilityObject,
    cleanup_accessibility
);
ref_count_callbacks!(
    profile_context_add_ref,
    profile_context_release,
    profile_context_has_one_ref,
    profile_context_has_at_least_one_ref,
    cef150::_cef_request_context_handler_t,
    ProfileContextHandlerObject,
    cleanup_profile_context_handler
);
ref_count_callbacks!(
    process_add_ref,
    process_release,
    process_has_one_ref,
    process_has_at_least_one_ref,
    cef150::cef_browser_process_handler_t,
    BrowserProcessObject,
    cleanup_browser_process
);
ref_count_callbacks!(
    client_add_ref,
    client_release,
    client_has_one_ref,
    client_has_at_least_one_ref,
    cef150::cef_client_t,
    ClientObject,
    cleanup_client
);
ref_count_callbacks!(
    request_add_ref,
    request_release,
    request_has_one_ref,
    request_has_at_least_one_ref,
    cef150::_cef_request_handler_t,
    RequestObject,
    cleanup_request
);
ref_count_callbacks!(
    life_add_ref,
    life_release,
    life_has_one_ref,
    life_has_at_least_one_ref,
    cef150::cef_life_span_handler_t,
    LifeSpanObject,
    cleanup_life_span
);
ref_count_callbacks!(
    load_add_ref,
    load_release,
    load_has_one_ref,
    load_has_at_least_one_ref,
    cef150::cef_load_handler_t,
    LoadObject,
    cleanup_load
);
ref_count_callbacks!(
    display_add_ref,
    display_release,
    display_has_one_ref,
    display_has_at_least_one_ref,
    cef150::cef_display_handler_t,
    DisplayObject,
    cleanup_display
);
ref_count_callbacks!(
    focus_add_ref,
    focus_release,
    focus_has_one_ref,
    focus_has_at_least_one_ref,
    cef150::_cef_focus_handler_t,
    FocusObject,
    cleanup_focus
);
ref_count_callbacks!(
    find_add_ref,
    find_release,
    find_has_one_ref,
    find_has_at_least_one_ref,
    cef150::_cef_find_handler_t,
    FindObject,
    cleanup_find
);
ref_count_callbacks!(
    js_dialog_add_ref,
    js_dialog_release,
    js_dialog_has_one_ref,
    js_dialog_has_at_least_one_ref,
    cef150::_cef_jsdialog_handler_t,
    JsDialogObject,
    cleanup_js_dialog
);

unsafe fn cleanup_app(owner: Box<AppObject>) {
    unsafe { release_base(&mut (*owner.browser_process).interface.base) };
}
unsafe fn cleanup_browser_process(_owner: Box<BrowserProcessObject>) {}
unsafe fn cleanup_client(owner: Box<ClientObject>) {
    unsafe {
        release_base(&mut (*owner.request).interface.base);
        release_base(&mut (*owner.life_span).interface.base);
        release_base(&mut (*owner.load).interface.base);
        release_base(&mut (*owner.display).interface.base);
        release_base(&mut (*owner.focus).interface.base);
        release_base(&mut (*owner.find).interface.base);
        release_base(&mut (*owner.js_dialog).interface.base);
        release_base(&mut (*owner.permission).interface.base);
        release_base(&mut (*owner.download).interface.base);
        release_base(&mut (*owner.dialog).interface.base);
        release_base(&mut (*owner.render).interface.base);
    }
}
unsafe fn cleanup_request(_owner: Box<RequestObject>) {}
unsafe fn cleanup_life_span(_owner: Box<LifeSpanObject>) {}
unsafe fn cleanup_load(_owner: Box<LoadObject>) {}
unsafe fn cleanup_display(_owner: Box<DisplayObject>) {}
unsafe fn cleanup_focus(_owner: Box<FocusObject>) {}
unsafe fn cleanup_find(_owner: Box<FindObject>) {}
unsafe fn cleanup_js_dialog(_owner: Box<JsDialogObject>) {}
unsafe fn cleanup_permission(_owner: Box<PermissionObject>) {}
unsafe fn cleanup_download(_owner: Box<DownloadObject>) {}
unsafe fn cleanup_dialog(_owner: Box<DialogObject>) {}
unsafe fn cleanup_render(owner: Box<RenderObject>) {
    unsafe { release_base(&mut (*owner.accessibility).interface.base) };
}
unsafe fn cleanup_accessibility(_owner: Box<AccessibilityObject>) {}
unsafe fn cleanup_profile_context_handler(_owner: Box<ProfileContextHandlerObject>) {}

fn new_profile_context_handler(
    shared: Arc<RuntimeShared>,
) -> (
    *mut cef150::_cef_request_context_handler_t,
    Arc<ProfileContextReadiness>,
) {
    let readiness = Arc::new(ProfileContextReadiness {
        ready: AtomicBool::new(false),
        shared,
    });
    let mut object = Box::new(ProfileContextHandlerObject {
        interface: cef150::_cef_request_context_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        readiness: readiness.clone(),
    });
    unsafe {
        setup_ref_base(
            &mut object.interface.base,
            core::mem::size_of::<cef150::_cef_request_context_handler_t>(),
            profile_context_add_ref,
            profile_context_release,
            profile_context_has_one_ref,
            profile_context_has_at_least_one_ref,
        );
    }
    object.interface.on_request_context_initialized = Some(on_request_context_initialized);
    (Box::into_raw(object).cast(), readiness)
}

unsafe extern "C" fn on_request_context_initialized(
    self_: *mut cef150::_cef_request_context_handler_t,
    context_ptr: *mut cef150::_cef_request_context_t,
) {
    let Some(owner) = (unsafe { self_.cast::<ProfileContextHandlerObject>().as_ref() }) else {
        return;
    };
    // The CEF callback exposes a +1 request-context reference for the duration
    // of this callback; immediately guard it so every return releases it.
    let Some(_context) = OwnedCef::new(context_ptr) else {
        return;
    };
    owner.readiness.ready.store(true, Ordering::Release);
    owner.readiness.shared.wake();
}

unsafe fn release_base(base: *mut cef150::cef_base_ref_counted_t) {
    if let Some(release) = unsafe { base.as_ref() }.and_then(|base| base.release) {
        let _ = unsafe { release(base) };
    }
}

unsafe fn setup_ref_base(
    base: &mut cef150::cef_base_ref_counted_t,
    size: usize,
    add_ref: unsafe extern "C" fn(*mut cef150::cef_base_ref_counted_t),
    release: unsafe extern "C" fn(*mut cef150::cef_base_ref_counted_t) -> i32,
    has_one_ref: unsafe extern "C" fn(*mut cef150::cef_base_ref_counted_t) -> i32,
    has_at_least_one_ref: unsafe extern "C" fn(*mut cef150::cef_base_ref_counted_t) -> i32,
) {
    base.size = size;
    base.add_ref = Some(add_ref);
    base.release = Some(release);
    base.has_one_ref = Some(has_one_ref);
    base.has_at_least_one_ref = Some(has_at_least_one_ref);
}

fn new_browser_process(shared: Arc<RuntimeShared>) -> *mut BrowserProcessObject {
    let mut object = Box::new(BrowserProcessObject {
        interface: cef150::cef_browser_process_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        shared,
    });
    unsafe {
        setup_ref_base(
            &mut object.interface.base,
            core::mem::size_of::<cef150::cef_browser_process_handler_t>(),
            process_add_ref,
            process_release,
            process_has_one_ref,
            process_has_at_least_one_ref,
        );
    }
    object.interface.on_schedule_message_pump_work = Some(schedule_message_pump_work);
    object.interface.on_context_initialized = Some(on_context_initialized);
    Box::into_raw(object)
}

fn new_cef_app(shared: Arc<RuntimeShared>) -> *mut cef150::cef_app_t {
    let process = new_browser_process(shared);
    let mut object = Box::new(AppObject {
        interface: cef150::cef_app_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        browser_process: process,
    });
    unsafe {
        setup_ref_base(
            &mut object.interface.base,
            core::mem::size_of::<cef150::cef_app_t>(),
            app_add_ref,
            app_release,
            app_has_one_ref,
            app_has_at_least_one_ref,
        );
    }
    object.interface.on_before_command_line_processing = Some(on_before_command_line_processing);
    object.interface.get_browser_process_handler = Some(get_browser_process_handler);
    Box::into_raw(object).cast::<cef150::cef_app_t>()
}

unsafe extern "C" fn on_before_command_line_processing(
    _self_: *mut cef150::cef_app_t,
    process_type: *const cef150::cef_string_t,
    command_line: *mut cef150::_cef_command_line_t,
) {
    if command_line.is_null() {
        return;
    }
    let process_type = bounded_cef_string(process_type, 128);
    if !process_type.is_empty() {
        return;
    }
    let Some(append_switch) = (unsafe { (*command_line).append_switch }) else {
        return;
    };
    let mut switch_name = Utf16::new("disable-chrome-login-prompt");
    let switch_name = switch_name.raw();
    unsafe { append_switch(command_line, &switch_name) };
}

fn new_client(shared: Arc<RuntimeShared>, ax: Arc<AxTarget>) -> *mut cef150::cef_client_t {
    let mut request = Box::new(RequestObject {
        interface: cef150::_cef_request_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        shared: shared.clone(),
    });
    unsafe {
        setup_ref_base(
            &mut request.interface.base,
            core::mem::size_of::<cef150::_cef_request_handler_t>(),
            request_add_ref,
            request_release,
            request_has_one_ref,
            request_has_at_least_one_ref,
        );
    }
    request.interface.get_auth_credentials = Some(on_get_auth_credentials);
    let request = Box::into_raw(request);

    let mut life = Box::new(LifeSpanObject {
        interface: cef150::cef_life_span_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        shared: shared.clone(),
    });
    unsafe {
        setup_ref_base(
            &mut life.interface.base,
            core::mem::size_of::<cef150::cef_life_span_handler_t>(),
            life_add_ref,
            life_release,
            life_has_one_ref,
            life_has_at_least_one_ref,
        );
    }
    life.interface.on_after_created = Some(on_after_created);
    life.interface.do_close = Some(on_do_close);
    life.interface.on_before_close = Some(on_before_close);

    let mut load = Box::new(LoadObject {
        interface: cef150::cef_load_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        shared: shared.clone(),
    });
    unsafe {
        setup_ref_base(
            &mut load.interface.base,
            core::mem::size_of::<cef150::cef_load_handler_t>(),
            load_add_ref,
            load_release,
            load_has_one_ref,
            load_has_at_least_one_ref,
        );
    }
    load.interface.on_loading_state_change = Some(on_loading_state_change);
    load.interface.on_load_start = Some(on_load_start);
    load.interface.on_load_error = Some(on_load_error);

    let mut display = Box::new(DisplayObject {
        interface: cef150::cef_display_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        shared: shared.clone(),
    });
    unsafe {
        setup_ref_base(
            &mut display.interface.base,
            core::mem::size_of::<cef150::cef_display_handler_t>(),
            display_add_ref,
            display_release,
            display_has_one_ref,
            display_has_at_least_one_ref,
        );
    }
    display.interface.on_title_change = Some(on_title_change);
    display.interface.on_address_change = Some(on_address_change);
    display.interface.on_loading_progress_change = Some(on_loading_progress_change);
    display.interface.on_console_message = Some(on_console_message);

    let mut focus = Box::new(FocusObject {
        interface: cef150::_cef_focus_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        shared: shared.clone(),
    });
    unsafe {
        setup_ref_base(
            &mut focus.interface.base,
            core::mem::size_of::<cef150::_cef_focus_handler_t>(),
            focus_add_ref,
            focus_release,
            focus_has_one_ref,
            focus_has_at_least_one_ref,
        );
    }
    focus.interface.on_set_focus = Some(on_set_focus);

    let mut find = Box::new(FindObject {
        interface: cef150::_cef_find_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        shared: shared.clone(),
    });
    unsafe {
        setup_ref_base(
            &mut find.interface.base,
            core::mem::size_of::<cef150::_cef_find_handler_t>(),
            find_add_ref,
            find_release,
            find_has_one_ref,
            find_has_at_least_one_ref,
        );
    }
    find.interface.on_find_result = Some(on_find_result);

    let mut js_dialog = Box::new(JsDialogObject {
        interface: cef150::_cef_jsdialog_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        shared: shared.clone(),
    });
    unsafe {
        setup_ref_base(
            &mut js_dialog.interface.base,
            core::mem::size_of::<cef150::_cef_jsdialog_handler_t>(),
            js_dialog_add_ref,
            js_dialog_release,
            js_dialog_has_one_ref,
            js_dialog_has_at_least_one_ref,
        );
    }
    js_dialog.interface.on_jsdialog = Some(on_jsdialog);
    js_dialog.interface.on_before_unload_dialog = Some(on_before_unload_dialog);
    js_dialog.interface.on_reset_dialog_state = Some(on_reset_dialog_state);
    js_dialog.interface.on_dialog_closed = Some(on_dialog_closed);

    let mut permission = Box::new(PermissionObject {
        interface: cef150::_cef_permission_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        shared: shared.clone(),
    });
    unsafe {
        setup_ref_base(
            &mut permission.interface.base,
            core::mem::size_of::<cef150::_cef_permission_handler_t>(),
            permission_add_ref,
            permission_release,
            permission_has_one_ref,
            permission_has_at_least_one_ref,
        );
    }
    permission.interface.on_request_media_access_permission = Some(on_request_media_permission);
    permission.interface.on_show_permission_prompt = Some(on_show_permission_prompt);
    permission.interface.on_dismiss_permission_prompt = Some(on_dismiss_permission_prompt);

    let mut accessibility = Box::new(AccessibilityObject {
        interface: cef150::_cef_accessibility_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        shared: shared.clone(),
        ax: ax.clone(),
    });
    unsafe {
        setup_ref_base(
            &mut accessibility.interface.base,
            core::mem::size_of::<cef150::_cef_accessibility_handler_t>(),
            accessibility_add_ref,
            accessibility_release,
            accessibility_has_one_ref,
            accessibility_has_at_least_one_ref,
        );
    }
    accessibility.interface.on_accessibility_tree_change = Some(on_accessibility_tree_change);
    accessibility.interface.on_accessibility_location_change =
        Some(on_accessibility_location_change);
    let accessibility = Box::into_raw(accessibility);

    let mut render = Box::new(RenderObject {
        interface: cef150::_cef_render_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        shared: shared.clone(),
        accessibility,
        ax,
    });
    unsafe {
        setup_ref_base(
            &mut render.interface.base,
            core::mem::size_of::<cef150::_cef_render_handler_t>(),
            render_add_ref,
            render_release,
            render_has_one_ref,
            render_has_at_least_one_ref,
        );
    }
    // Software off-screen paint: no shared-texture or accelerated path.
    render.interface.get_view_rect = Some(on_get_view_rect);
    render.interface.get_screen_info = Some(on_get_screen_info);
    render.interface.on_popup_show = Some(on_popup_show);
    render.interface.on_popup_size = Some(on_popup_size);
    render.interface.on_paint = Some(on_paint);
    render.interface.on_ime_composition_range_changed = Some(on_ime_composition_range_changed);
    render.interface.get_accessibility_handler = Some(get_accessibility_handler);

    let mut download = Box::new(DownloadObject {
        interface: cef150::_cef_download_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        shared: shared.clone(),
    });
    unsafe {
        setup_ref_base(
            &mut download.interface.base,
            core::mem::size_of::<cef150::_cef_download_handler_t>(),
            download_add_ref,
            download_release,
            download_has_one_ref,
            download_has_at_least_one_ref,
        );
    }
    download.interface.can_download = Some(on_can_download);
    download.interface.on_before_download = Some(on_before_download);
    download.interface.on_download_updated = Some(on_download_updated);

    let mut dialog = Box::new(DialogObject {
        interface: cef150::_cef_dialog_handler_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        shared: shared.clone(),
    });
    unsafe {
        setup_ref_base(
            &mut dialog.interface.base,
            core::mem::size_of::<cef150::_cef_dialog_handler_t>(),
            dialog_add_ref,
            dialog_release,
            dialog_has_one_ref,
            dialog_has_at_least_one_ref,
        );
    }
    dialog.interface.on_file_dialog = Some(on_file_dialog);

    let life = Box::into_raw(life);
    let load = Box::into_raw(load);
    let display = Box::into_raw(display);
    let focus = Box::into_raw(focus);
    let find = Box::into_raw(find);
    let js_dialog = Box::into_raw(js_dialog);
    let permission = Box::into_raw(permission);
    let download = Box::into_raw(download);
    let dialog = Box::into_raw(dialog);
    let render = Box::into_raw(render);
    let mut client = Box::new(ClientObject {
        interface: cef150::cef_client_t::default(),
        refs: std::sync::atomic::AtomicUsize::new(1),
        request,
        life_span: life,
        load,
        display,
        focus,
        find,
        js_dialog,
        permission,
        download,
        dialog,
        render,
    });
    unsafe {
        setup_ref_base(
            &mut client.interface.base,
            core::mem::size_of::<cef150::cef_client_t>(),
            client_add_ref,
            client_release,
            client_has_one_ref,
            client_has_at_least_one_ref,
        );
    }
    client.interface.get_request_handler = Some(get_request_handler);
    client.interface.get_life_span_handler = Some(get_life_span_handler);
    client.interface.get_load_handler = Some(get_load_handler);
    client.interface.get_display_handler = Some(get_display_handler);
    client.interface.get_focus_handler = Some(get_focus_handler);
    client.interface.get_find_handler = Some(get_find_handler);
    client.interface.get_jsdialog_handler = Some(get_js_dialog_handler);
    client.interface.get_permission_handler = Some(get_permission_handler);
    client.interface.get_download_handler = Some(get_download_handler);
    client.interface.get_dialog_handler = Some(get_dialog_handler);
    client.interface.get_render_handler = Some(get_render_handler);
    Box::into_raw(client).cast::<cef150::cef_client_t>()
}

unsafe extern "C" fn get_browser_process_handler(
    self_: *mut cef150::cef_app_t,
) -> *mut cef150::cef_browser_process_handler_t {
    if self_.is_null() {
        return std::ptr::null_mut();
    }
    let app = unsafe { &*self_.cast::<AppObject>() };
    unsafe { app_add_child_ref(&mut (*app.browser_process).interface.base) };
    app.browser_process
        .cast::<cef150::cef_browser_process_handler_t>()
}

unsafe extern "C" fn get_request_handler(
    self_: *mut cef150::cef_client_t,
) -> *mut cef150::_cef_request_handler_t {
    let Some(client) = (unsafe { self_.cast::<ClientObject>().as_ref() }) else {
        return std::ptr::null_mut();
    };
    unsafe { app_add_child_ref(&mut (*client.request).interface.base) };
    client.request.cast::<cef150::_cef_request_handler_t>()
}

unsafe extern "C" fn on_get_auth_credentials(
    self_: *mut cef150::_cef_request_handler_t,
    browser_ptr: *mut cef150::_cef_browser_t,
    origin_url: *const cef150::cef_string_t,
    is_proxy: i32,
    host: *const cef150::cef_string_t,
    port: i32,
    realm: *const cef150::cef_string_t,
    scheme: *const cef150::cef_string_t,
    callback_ptr: *mut cef150::_cef_auth_callback_t,
) -> i32 {
    let Some(callback) = PendingAuthCallback::new(callback_ptr) else {
        return 0;
    };
    let Some(owner) = (unsafe { self_.cast::<RequestObject>().as_ref() }) else {
        return 0;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return 0;
    };
    let Some(browser_id) = browser_id(browser.as_ptr()) else {
        return 0;
    };
    if !callback.can_continue() || !callback.can_cancel() || port < 0 || port > u16::MAX as i32 {
        return 0;
    }
    let Some(document_version) = owner
        .shared
        .snapshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&browser_id)
        .filter(|snapshot| !snapshot.closed)
        .map(|snapshot| snapshot.document_version)
    else {
        return 0;
    };
    let Some(profile) = owner
        .shared
        .auth_profiles
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&browser_id)
        .cloned()
    else {
        return 0;
    };
    let Ok(id) = next_auth_challenge_id() else {
        return 0;
    };
    let Some(origin_url) =
        crate::auth::sanitized_origin_url(&bounded_cef_string(origin_url, MAX_AUTH_FIELD_UNITS))
    else {
        return 0;
    };
    let metadata = AuthChallengeMetadata {
        id,
        browser_id,
        profile: profile.clone(),
        document_version,
        origin_url,
        is_proxy: is_proxy != 0,
        host: bounded_cef_string(host, MAX_AUTH_FIELD_UNITS),
        port,
        realm: (!realm.is_null()).then(|| bounded_cef_string(realm, MAX_AUTH_FIELD_UNITS)),
        scheme: (!scheme.is_null()).then(|| bounded_cef_string(scheme, MAX_AUTH_FIELD_UNITS)),
    };
    if metadata.host.is_empty() {
        return 0;
    }
    let record = PendingAuthChallengeRecord { metadata, callback };
    if owner.shared.auth_challenges.insert(record).is_err() {
        return 0;
    }
    let still_current = owner
        .shared
        .snapshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&browser_id)
        .is_some_and(|snapshot| !snapshot.closed && snapshot.document_version == document_version)
        && owner
            .shared
            .auth_profiles
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .get(&browser_id)
            == Some(&profile);
    if !still_current {
        if let Some(record) = owner.shared.auth_challenges.take(id) {
            record.callback.cancel();
            drop(record);
        }
        // Once accepted, all cancellation is explicit through the retained
        // callback; returning true avoids a second implicit CEF cancellation.
        return 1;
    }
    eprintln!(
        "crab-cef: auth challenge pending id={} browser_id={} profile_id={} document_version={}",
        id.0,
        browser_id.0,
        profile.id.as_str(),
        document_version
    );
    owner.shared.wake();
    1
}

unsafe fn app_add_child_ref(base: *mut cef150::cef_base_ref_counted_t) {
    if let Some(add_ref) = unsafe { base.as_ref() }.and_then(|base| base.add_ref) {
        unsafe { add_ref(base) };
    }
}

unsafe extern "C" fn schedule_message_pump_work(
    self_: *mut cef150::cef_browser_process_handler_t,
    delay_ms: i64,
) {
    if let Some(process) = unsafe { self_.cast::<BrowserProcessObject>().as_ref() } {
        process.shared.schedule_work(delay_ms);
    }
}

unsafe extern "C" fn on_context_initialized(self_: *mut cef150::cef_browser_process_handler_t) {
    if let Some(process) = unsafe { self_.cast::<BrowserProcessObject>().as_ref() } {
        process.shared.context_ready.store(true, Ordering::Release);
        process.shared.schedule_work(0);
    }
}

unsafe extern "C" fn get_life_span_handler(
    self_: *mut cef150::cef_client_t,
) -> *mut cef150::cef_life_span_handler_t {
    let Some(client) = (unsafe { self_.cast::<ClientObject>().as_ref() }) else {
        return std::ptr::null_mut();
    };
    unsafe { app_add_child_ref(&mut (*client.life_span).interface.base) };
    client.life_span.cast::<cef150::cef_life_span_handler_t>()
}

unsafe extern "C" fn get_load_handler(
    self_: *mut cef150::cef_client_t,
) -> *mut cef150::cef_load_handler_t {
    let Some(client) = (unsafe { self_.cast::<ClientObject>().as_ref() }) else {
        return std::ptr::null_mut();
    };
    unsafe { app_add_child_ref(&mut (*client.load).interface.base) };
    client.load.cast::<cef150::cef_load_handler_t>()
}

unsafe extern "C" fn get_display_handler(
    self_: *mut cef150::cef_client_t,
) -> *mut cef150::cef_display_handler_t {
    let Some(client) = (unsafe { self_.cast::<ClientObject>().as_ref() }) else {
        return std::ptr::null_mut();
    };
    unsafe { app_add_child_ref(&mut (*client.display).interface.base) };
    client.display.cast::<cef150::cef_display_handler_t>()
}

unsafe extern "C" fn get_focus_handler(
    self_: *mut cef150::cef_client_t,
) -> *mut cef150::_cef_focus_handler_t {
    let Some(client) = (unsafe { self_.cast::<ClientObject>().as_ref() }) else {
        return std::ptr::null_mut();
    };
    unsafe { app_add_child_ref(&mut (*client.focus).interface.base) };
    client.focus.cast::<cef150::_cef_focus_handler_t>()
}

unsafe extern "C" fn get_js_dialog_handler(
    self_: *mut cef150::cef_client_t,
) -> *mut cef150::_cef_jsdialog_handler_t {
    let Some(client) = (unsafe { self_.cast::<ClientObject>().as_ref() }) else {
        return std::ptr::null_mut();
    };
    unsafe { app_add_child_ref(&mut (*client.js_dialog).interface.base) };
    client.js_dialog.cast::<cef150::_cef_jsdialog_handler_t>()
}

unsafe extern "C" fn get_permission_handler(
    self_: *mut cef150::cef_client_t,
) -> *mut cef150::_cef_permission_handler_t {
    let Some(client) = (unsafe { self_.cast::<ClientObject>().as_ref() }) else {
        return std::ptr::null_mut();
    };
    unsafe { app_add_child_ref(&mut (*client.permission).interface.base) };
    client
        .permission
        .cast::<cef150::_cef_permission_handler_t>()
}

unsafe extern "C" fn get_download_handler(
    self_: *mut cef150::cef_client_t,
) -> *mut cef150::_cef_download_handler_t {
    let Some(client) = (unsafe { self_.cast::<ClientObject>().as_ref() }) else {
        return std::ptr::null_mut();
    };
    unsafe { app_add_child_ref(&mut (*client.download).interface.base) };
    client.download.cast::<cef150::_cef_download_handler_t>()
}

unsafe extern "C" fn get_render_handler(
    self_: *mut cef150::cef_client_t,
) -> *mut cef150::_cef_render_handler_t {
    let Some(client) = (unsafe { self_.cast::<ClientObject>().as_ref() }) else {
        return std::ptr::null_mut();
    };
    unsafe { app_add_child_ref(&mut (*client.render).interface.base) };
    client.render.cast::<cef150::_cef_render_handler_t>()
}

/// Expose the dialog handler only while an upload chooser is armed.
///
/// `cef_dialog_handler.h`: "To display the default dialog return false." With
/// nothing armed this returns null, which keeps CEF's built-in, person-owned
/// file chooser byte-for-byte unchanged.
unsafe extern "C" fn get_dialog_handler(
    self_: *mut cef150::cef_client_t,
) -> *mut cef150::_cef_dialog_handler_t {
    let Some(client) = (unsafe { self_.cast::<ClientObject>().as_ref() }) else {
        return std::ptr::null_mut();
    };
    let Some(dialog) = (unsafe { client.dialog.as_ref() }) else {
        return std::ptr::null_mut();
    };
    if !dialog.shared.osr_upload_armed() {
        return std::ptr::null_mut();
    }
    unsafe { app_add_child_ref(&mut (*client.dialog).interface.base) };
    client.dialog.cast::<cef150::_cef_dialog_handler_t>()
}

/// Answer one armed windowless upload chooser with its validated absolute path.
///
/// The arm is consumed first, so a second chooser in the same browser is
/// person-owned again. A different browser's chooser (or one that arrives after
/// the arm was consumed) returns 0, which asks CEF for its default dialog.
unsafe extern "C" fn on_file_dialog(
    self_: *mut cef150::_cef_dialog_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    mode: cef150::cef_file_dialog_mode_t,
    _title: *const cef150::cef_string_t,
    _default_file_path: *const cef150::cef_string_t,
    _accept_filters: cef150::cef_string_list_t,
    _accept_extensions: cef150::cef_string_list_t,
    _accept_descriptions: cef150::cef_string_list_t,
    callback_ptr: *mut cef150::_cef_file_dialog_callback_t,
) -> i32 {
    let Some(owner) = (unsafe { self_.cast::<DialogObject>().as_ref() }) else {
        return 0;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return 0;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return 0;
    };
    let Some(path) = owner.shared.take_osr_upload(id) else {
        return 0;
    };
    let Some(callback) = OwnedCef::new(callback_ptr) else {
        owner
            .shared
            .finish_osr_upload(id, OsrUploadOutcome::Cancelled);
        return 0;
    };
    let cancel = |owner: &RuntimeShared,
                  callback: &OwnedCef<cef150::_cef_file_dialog_callback_t>| {
        if let Some(cancel) = callback.as_ref().cancel {
            unsafe { cancel(callback.as_ptr()) };
        }
        owner.finish_osr_upload(id, OsrUploadOutcome::Cancelled);
    };
    if mode != cef150::cef_file_dialog_mode_t_FILE_DIALOG_OPEN
        && mode != cef150::cef_file_dialog_mode_t_FILE_DIALOG_OPEN_MULTIPLE
    {
        cancel(&owner.shared, &callback);
        return 1;
    }
    let Some(api) = owner.shared.string_list_api() else {
        cancel(&owner.shared, &callback);
        return 1;
    };
    let list = unsafe { (api.alloc)() };
    if list.is_null() {
        cancel(&owner.shared, &callback);
        return 1;
    }
    let file = path.to_string_lossy().into_owned();
    let mut utf16 = Utf16::new(&file);
    let raw = utf16.raw();
    unsafe { (api.append)(list, &raw) };
    let Some(cont) = callback.as_ref().cont else {
        unsafe { (api.free)(list) };
        cancel(&owner.shared, &callback);
        return 1;
    };
    unsafe { cont(callback.as_ptr(), list) };
    unsafe { (api.free)(list) };
    owner
        .shared
        .finish_osr_upload(id, OsrUploadOutcome::Continued { files: vec![file] });
    1
}

/// Answer `GetViewRect` in view DIP coordinates for the windowless browser.
unsafe extern "C" fn on_get_view_rect(
    self_: *mut cef150::_cef_render_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    rect_ptr: *mut cef150::cef_rect_t,
) {
    let Some(owner) = (unsafe { self_.cast::<RenderObject>().as_ref() }) else {
        return;
    };
    if rect_ptr.is_null() {
        return;
    }
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    // CEF requires a non-empty rect on every call. A 1x1 fallback is only
    // reachable for a stale callback arriving after close cleared the viewport.
    let (x, y, width, height) = owner
        .shared
        .osr_viewport(id)
        .map_or((0, 0, 1, 1), |viewport| viewport.view_rect());
    unsafe {
        *rect_ptr = cef150::cef_rect_t {
            x,
            y,
            width,
            height,
        }
    };
}

/// Report the windowless browser's device scale so `OnPaint` sizes its buffer.
unsafe extern "C" fn on_get_screen_info(
    self_: *mut cef150::_cef_render_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    screen_info_ptr: *mut cef150::cef_screen_info_t,
) -> i32 {
    let Some(owner) = (unsafe { self_.cast::<RenderObject>().as_ref() }) else {
        return 0;
    };
    if screen_info_ptr.is_null() {
        return 0;
    }
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return 0;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return 0;
    };
    let Some(viewport) = owner.shared.osr_viewport(id) else {
        return 0;
    };
    let (x, y, width, height) = viewport.view_rect();
    let rect = cef150::cef_rect_t {
        x,
        y,
        width,
        height,
    };
    unsafe {
        let screen_info = &mut *screen_info_ptr;
        screen_info.size = core::mem::size_of::<cef150::cef_screen_info_t>();
        screen_info.device_scale_factor = viewport.device_scale as f32;
        screen_info.depth = 32;
        screen_info.depth_per_component = 8;
        screen_info.is_monochrome = 0;
        screen_info.rect = rect;
        screen_info.available_rect = rect;
    }
    1
}

/// Record a popup widget's visibility for a windowless browser.
unsafe extern "C" fn on_popup_show(
    self_: *mut cef150::_cef_render_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    show: core::ffi::c_int,
) {
    let Some(owner) = (unsafe { self_.cast::<RenderObject>().as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    owner.shared.set_osr_popup_shown(id, show != 0);
}

/// Record where CEF put the popup widget, in view DIP.
unsafe extern "C" fn on_popup_size(
    self_: *mut cef150::_cef_render_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    rect_ptr: *const cef150::cef_rect_t,
) {
    let Some(owner) = (unsafe { self_.cast::<RenderObject>().as_ref() }) else {
        return;
    };
    let Some(rect) = (unsafe { rect_ptr.as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    owner.shared.store_osr_popup_size(
        id,
        crate::osr::OsrRect::new(rect.x, rect.y, rect.width, rect.height),
    );
}

/// Copy one software BGRA paint into the browser's slot: the view frame, or
/// the popup widget's own buffer, which `take_osr_frame` later composes over
/// it. CEF only calls this when `shared_texture_enabled` is 0, which is how
/// every windowless browser is created here.
unsafe extern "C" fn on_paint(
    self_: *mut cef150::_cef_render_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    paint_element: cef150::cef_paint_element_type_t,
    _dirty_rects_count: usize,
    _dirty_rects: *const cef150::cef_rect_t,
    buffer: *const c_void,
    width: i32,
    height: i32,
) {
    let Some(owner) = (unsafe { self_.cast::<RenderObject>().as_ref() }) else {
        return;
    };
    let popup = paint_element == cef150::cef_paint_element_type_t_PET_POPUP;
    if !popup && paint_element != cef150::cef_paint_element_type_t_PET_VIEW {
        return;
    }
    if buffer.is_null() {
        return;
    }
    let Ok(byte_len) = crate::osr::frame_bytes(width, height) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    // SAFETY: for both paint types, CEF guarantees |buffer| points at exactly
    // width*height*4 bytes of BGRA for the duration of this callback.
    let source = unsafe { std::slice::from_raw_parts(buffer.cast::<u8>(), byte_len) };
    if popup {
        owner
            .shared
            .store_osr_popup_frame(id, width, height, source);
    } else {
        owner.shared.store_osr_frame(id, width, height, source);
    }
}

/// Record the newest IME composition range for a windowless browser.
///
/// `cef_render_handler.h` documents `selected_range` and each character bound
/// as UTF-16 and view DIP respectively; both are copied here so the caller can
/// place a candidate window without holding a CEF pointer. A windowed browser
/// is ignored: it has no OSR IME path, and its range belongs to the native view.
unsafe extern "C" fn on_ime_composition_range_changed(
    self_: *mut cef150::_cef_render_handler_t,
    browser_ptr: *mut cef150::_cef_browser_t,
    selected_range: *const cef150::cef_range_t,
    character_bounds_count: usize,
    character_bounds: *const cef150::cef_rect_t,
) {
    let Some(owner) = (unsafe { self_.cast::<RenderObject>().as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    let selected = unsafe { selected_range.as_ref() }
        .map(|range| (range.from, range.to))
        .unwrap_or((0, 0));
    // A null array, or one longer than the bound, is copied defensively: the
    // range is only used to place a candidate window, so no report is worth
    // trusting beyond `MAX_IME_BOUNDS` rects.
    let bounds = if character_bounds.is_null() {
        Vec::new()
    } else {
        let count = character_bounds_count.min(crate::osr::MAX_IME_BOUNDS);
        // SAFETY: CEF passes `character_boundsCount` rects for the duration of
        // this callback, and the slice is bounded by both that count and the cap.
        unsafe { std::slice::from_raw_parts(character_bounds, count) }
            .iter()
            .map(|rect| crate::osr::OsrRect::new(rect.x, rect.y, rect.width, rect.height))
            .collect()
    };
    owner
        .shared
        .store_osr_ime_range(id, crate::osr::OsrImeRange::new(selected, bounds));
}

/// Expose the accessibility handler only to browsers that opted into capture.
///
/// `cef_render_handler.h`: "If no handler is provided the default
/// implementation will be used." Windowed browsers rely on that default, so an
/// untouched browser keeps returning null here.
unsafe extern "C" fn get_accessibility_handler(
    self_: *mut cef150::_cef_render_handler_t,
) -> *mut cef150::_cef_accessibility_handler_t {
    let Some(owner) = (unsafe { self_.cast::<RenderObject>().as_ref() }) else {
        return std::ptr::null_mut();
    };
    if !owner.ax.enabled.load(Ordering::Acquire) {
        return std::ptr::null_mut();
    }
    unsafe { app_add_child_ref(&mut (*owner.accessibility).interface.base) };
    owner
        .accessibility
        .cast::<cef150::_cef_accessibility_handler_t>()
}

/// Record every tree update in one `OnAccessibilityTreeChange` payload.
///
/// The `value` argument is borrowed: CEF owns the `CefValue` for the duration
/// of the call, so it must not be released here. Objects obtained from its
/// getters are owned and released through [`OwnedCef`].
unsafe extern "C" fn on_accessibility_tree_change(
    self_: *mut cef150::_cef_accessibility_handler_t,
    value: *mut cef150::_cef_value_t,
) {
    let Some(owner) = (unsafe { self_.cast::<AccessibilityObject>().as_ref() }) else {
        return;
    };
    if !owner.ax.enabled.load(Ordering::Acquire) {
        return;
    }
    let Some(browser) = owner.ax.browser.get().copied() else {
        return;
    };
    for update in unsafe { ax_tree_updates(&owner.shared, value) } {
        owner.shared.push_ax_update(browser, update);
    }
}

unsafe extern "C" fn on_accessibility_location_change(
    self_: *mut cef150::_cef_accessibility_handler_t,
    value: *mut cef150::_cef_value_t,
) {
    let Some(owner) = (unsafe { self_.cast::<AccessibilityObject>().as_ref() }) else {
        return;
    };
    if !owner.ax.enabled.load(Ordering::Acquire) {
        return;
    }
    let Some(browser) = owner.ax.browser.get().copied() else {
        return;
    };
    let changes = unsafe { ax_location_changes(&owner.shared, value) };
    owner.shared.push_ax_locations(browser, changes);
}

/// Parse `ParseAccessibilityLocationData`'s payload: a list of
/// `{ "id", "ax_tree_id", "new_location": { "bounds", "offset_container_id"? } }`.
unsafe fn ax_location_changes(
    shared: &RuntimeShared,
    value: *mut cef150::_cef_value_t,
) -> Vec<AxLocationChange> {
    let Some(value_ref) = (unsafe { value.as_ref() }) else {
        return Vec::new();
    };
    let Some(get_list) = value_ref.get_list else {
        return Vec::new();
    };
    let Some(list) = OwnedCef::new(unsafe { get_list(value) }) else {
        return Vec::new();
    };
    let mut changes = Vec::new();
    for index in 0..unsafe { ax_list_size(list.as_ptr()) }.min(MAX_AX_LOCATIONS) {
        let Some(change) = (unsafe { ax_list_dictionary(list.as_ptr(), index) }) else {
            continue;
        };
        let Some(location) = (unsafe { ax_dictionary_dictionary(change.as_ptr(), "new_location") })
        else {
            continue;
        };
        changes.push(AxLocationChange {
            ax_tree_id: unsafe { ax_dictionary_string(shared, change.as_ptr(), "ax_tree_id") }
                .unwrap_or_default(),
            id: unsafe { ax_dictionary_int(change.as_ptr(), "id") },
            bounds: unsafe { ax_rect(location.as_ptr()) },
            offset_container_id: unsafe {
                ax_optional_int(location.as_ptr(), "offset_container_id")
            },
        });
    }
    changes
}

/// Parse the payload CEF builds in `osr_accessibility_util.cc`:
/// `{ "ax_tree_id", "updates": [{ "root_id", "nodes": [...] }], "events": [...] }`.
///
/// Events are not mirrored: an update already carries everything the grafted
/// tree needs, and the platform adapter derives its own announcements.
unsafe fn ax_tree_updates(
    shared: &RuntimeShared,
    value: *mut cef150::_cef_value_t,
) -> Vec<AxTreeUpdate> {
    let Some(value_ref) = (unsafe { value.as_ref() }) else {
        return Vec::new();
    };
    let Some(get_dictionary) = value_ref.get_dictionary else {
        return Vec::new();
    };
    let Some(dictionary) = OwnedCef::new(unsafe { get_dictionary(value) }) else {
        return Vec::new();
    };
    let dictionary_ptr = dictionary.as_ptr();
    let Some(updates) = (unsafe { ax_dictionary_list(dictionary_ptr, "updates") }) else {
        return Vec::new();
    };
    let ax_tree_id =
        unsafe { ax_dictionary_string(shared, dictionary_ptr, "ax_tree_id") }.unwrap_or_default();
    let mut parsed = Vec::new();
    for update_index in 0..unsafe { ax_list_size(updates.as_ptr()) } {
        let Some(update) = (unsafe { ax_list_dictionary(updates.as_ptr(), update_index) }) else {
            continue;
        };
        parsed.push(unsafe { ax_tree_update(shared, &ax_tree_id, update.as_ptr()) });
    }
    parsed
}

unsafe fn ax_tree_update(
    shared: &RuntimeShared,
    ax_tree_id: &str,
    update: *mut cef150::_cef_dictionary_value_t,
) -> AxTreeUpdate {
    let mut parsed = AxTreeUpdate {
        ax_tree_id: ax_tree_id.to_owned(),
        root_id: unsafe { ax_optional_int(update, "root_id") },
        node_id_to_clear: unsafe { ax_optional_int(update, "node_id_to_clear") },
        tree_data: unsafe { ax_dictionary_dictionary(update, "tree_data") }
            .map(|data| unsafe { ax_tree_data(shared, data.as_ptr()) }),
        nodes: Vec::new(),
        truncated: false,
    };
    let Some(nodes) = (unsafe { ax_dictionary_list(update, "nodes") }) else {
        return parsed;
    };
    let node_count = unsafe { ax_list_size(nodes.as_ptr()) };
    parsed.truncated = node_count > MAX_AX_UPDATE_NODES;
    for node_index in 0..node_count.min(MAX_AX_UPDATE_NODES) {
        let Some(node) = (unsafe { ax_list_dictionary(nodes.as_ptr(), node_index) }) else {
            continue;
        };
        parsed.nodes.push(unsafe { ax_node(shared, node.as_ptr()) });
    }
    parsed
}

unsafe fn ax_tree_data(
    shared: &RuntimeShared,
    data: *mut cef150::_cef_dictionary_value_t,
) -> AxTreeData {
    AxTreeData {
        url: unsafe { ax_dictionary_string(shared, data, "url") }.map(|url| ax_string(&url)),
        title: unsafe { ax_dictionary_string(shared, data, "title") }
            .map(|title| ax_string(&title)),
        doctype: unsafe { ax_dictionary_string(shared, data, "doctype") }
            .map(|doctype| ax_string(&doctype)),
        mimetype: unsafe { ax_dictionary_string(shared, data, "mimetype") }
            .map(|mimetype| ax_string(&mimetype)),
        loaded: unsafe { ax_dictionary_bool(data, "loaded") }.unwrap_or(false),
        focus_id: unsafe { ax_optional_int(data, "focus_id") },
    }
}

unsafe fn ax_node(
    shared: &RuntimeShared,
    node: *mut cef150::_cef_dictionary_value_t,
) -> AxNodeData {
    AxNodeData {
        id: unsafe { ax_dictionary_int(node, "id") },
        role: unsafe { ax_dictionary_string(shared, node, "role") }.unwrap_or_default(),
        states: unsafe { ax_dictionary_list(node, "state") }
            .map(|states| unsafe { ax_string_list(shared, states.as_ptr()) })
            .unwrap_or_default(),
        bounds: unsafe { ax_dictionary_dictionary(node, "location") }
            .map(|location| unsafe { ax_rect(location.as_ptr()) })
            .unwrap_or_default(),
        offset_container_id: unsafe { ax_optional_int(node, "offset_container_id") },
        transform: unsafe { ax_dictionary_string(shared, node, "transform") },
        child_ids: unsafe { ax_dictionary_list(node, "child_ids") }
            .map(|children| unsafe { ax_int_list(children.as_ptr()) })
            .unwrap_or_default(),
        actions: unsafe { ax_dictionary_list(node, "actions") }
            .map(|actions| unsafe { ax_string_list(shared, actions.as_ptr()) })
            .unwrap_or_default(),
        attributes: unsafe { ax_dictionary_dictionary(node, "attributes") }
            .map(|attributes| unsafe { ax_attributes(shared, attributes.as_ptr()) })
            .unwrap_or_default(),
    }
}

/// The attributes the bridge reads. CEF serializes every Chromium attribute it
/// can name; enumerating them needs the C string-list API, and nothing here
/// mirrors an attribute it cannot map, so the known set is cheaper and keeps a
/// page from flooding a node with a hundred keys.
const AX_ATTRIBUTE_KEYS: &[&str] = &[
    // Names and text.
    "name",
    "description",
    "value",
    "placeholder",
    "url",
    "tooltip",
    "ariaValueText",
    "doDefaultLabel",
    // Element identity.
    "htmlTag",
    "inputType",
    "role",
    // State carried as attributes rather than `state` entries.
    "checkedState",
    "invalidState",
    "ariaCurrentState",
    "liveStatus",
    "containerLiveStatus",
    "hierarchicalLevel",
    "nameFrom",
    "descriptionFrom",
    "setSize",
    "posInSet",
    "scrollX",
    "scrollY",
    "scrollXMax",
    "scrollYMax",
    "caretBounds",
];

unsafe fn ax_attributes(
    shared: &RuntimeShared,
    attributes: *mut cef150::_cef_dictionary_value_t,
) -> BTreeMap<String, AxValue> {
    if unsafe { attributes.as_ref() }.is_none() {
        return BTreeMap::new();
    }
    let mut parsed = BTreeMap::new();
    for key in AX_ATTRIBUTE_KEYS {
        if parsed.len() >= MAX_AX_NODE_ATTRIBUTES {
            break;
        }
        if let Some(value) = unsafe { ax_attribute(shared, attributes, key) } {
            parsed.insert((*key).to_owned(), value);
        }
    }
    parsed
}

unsafe fn ax_attribute(
    shared: &RuntimeShared,
    attributes: *mut cef150::_cef_dictionary_value_t,
    key: &str,
) -> Option<AxValue> {
    let attributes_ref = unsafe { attributes.as_ref() }?;
    let get_type = attributes_ref.get_type?;
    let mut cef_key = Utf16::new(key);
    let raw = cef_key.raw();
    match unsafe { get_type(attributes, &raw) } {
        cef150::cef_value_type_t_VTYPE_BOOL => {
            unsafe { ax_dictionary_bool(attributes, key) }.map(AxValue::Bool)
        }
        cef150::cef_value_type_t_VTYPE_INT => Some(AxValue::Int(i64::from(unsafe {
            ax_dictionary_int(attributes, key)
        }))),
        cef150::cef_value_type_t_VTYPE_DOUBLE => {
            unsafe { ax_dictionary_double(attributes, key) }.map(AxValue::Float)
        }
        cef150::cef_value_type_t_VTYPE_STRING => {
            unsafe { ax_dictionary_string(shared, attributes, key) }
                .map(|text| AxValue::Text(ax_string(&text)))
        }
        cef150::cef_value_type_t_VTYPE_LIST => unsafe { ax_dictionary_list(attributes, key) }
            .map(|list| AxValue::List(unsafe { ax_string_list(shared, list.as_ptr()) })),
        _ => None,
    }
}

/// One bounded string: a page name or URL must not be able to pin a megabyte.
fn ax_string(text: &str) -> String {
    crate::console::cap_utf8(text, MAX_AX_STRING_BYTES).to_owned()
}

unsafe fn ax_rect(location: *mut cef150::_cef_dictionary_value_t) -> AxRect {
    let rect = AxRect {
        x: unsafe { ax_dictionary_double(location, "x") }.unwrap_or(0.0),
        y: unsafe { ax_dictionary_double(location, "y") }.unwrap_or(0.0),
        width: unsafe { ax_dictionary_double(location, "width") }.unwrap_or(0.0),
        height: unsafe { ax_dictionary_double(location, "height") }.unwrap_or(0.0),
    };
    if rect.is_finite() {
        rect
    } else {
        AxRect::default()
    }
}

unsafe fn ax_int_list(list: *mut cef150::_cef_list_value_t) -> Vec<i32> {
    let Some(get_int) = (unsafe { list.as_ref() }).and_then(|list| list.get_int) else {
        return Vec::new();
    };
    let mut values = Vec::new();
    for index in 0..unsafe { ax_list_size(list) } {
        let value = unsafe { get_int(list, index) };
        if value != 0 {
            values.push(value);
        }
    }
    values
}

unsafe fn ax_string_list(
    shared: &RuntimeShared,
    list: *mut cef150::_cef_list_value_t,
) -> Vec<String> {
    let mut values = Vec::new();
    for index in 0..unsafe { ax_list_size(list) } {
        let Some(value) = (unsafe { ax_list_string(shared, list, index) }) else {
            continue;
        };
        values.push(ax_string(&value));
    }
    values
}

unsafe fn ax_list_string(
    shared: &RuntimeShared,
    list: *mut cef150::_cef_list_value_t,
    index: usize,
) -> Option<String> {
    let list_ref = unsafe { list.as_ref() }?;
    let get_string = list_ref.get_string?;
    let value = unsafe { get_string(list, index) };
    if value.is_null() {
        return None;
    }
    Some(unsafe { read_userfree_string(shared.free_userfree_string, value) })
}

unsafe fn ax_dictionary_double(
    dictionary: *mut cef150::_cef_dictionary_value_t,
    key: &str,
) -> Option<f64> {
    let dictionary_ref = unsafe { dictionary.as_ref() }?;
    let get_double = dictionary_ref.get_double?;
    let mut key = Utf16::new(key);
    let raw = key.raw();
    Some(unsafe { get_double(dictionary, &raw) })
}

unsafe fn ax_dictionary_bool(
    dictionary: *mut cef150::_cef_dictionary_value_t,
    key: &str,
) -> Option<bool> {
    let dictionary_ref = unsafe { dictionary.as_ref() }?;
    let get_bool = dictionary_ref.get_bool?;
    let mut key = Utf16::new(key);
    let raw = key.raw();
    Some(unsafe { get_bool(dictionary, &raw) } != 0)
}

/// An integer key CEF omits when it is unset; absence is `None`.
unsafe fn ax_optional_int(
    dictionary: *mut cef150::_cef_dictionary_value_t,
    key: &str,
) -> Option<i32> {
    let dictionary_ref = unsafe { dictionary.as_ref() }?;
    let has_key = dictionary_ref.has_key?;
    let mut cef_key = Utf16::new(key);
    let raw = cef_key.raw();
    if unsafe { has_key(dictionary, &raw) } == 0 {
        return None;
    }
    Some(unsafe { ax_dictionary_int(dictionary, key) })
}

unsafe fn ax_dictionary_string(
    shared: &RuntimeShared,
    dictionary: *mut cef150::_cef_dictionary_value_t,
    key: &str,
) -> Option<String> {
    let dictionary_ref = unsafe { dictionary.as_ref() }?;
    let get_string = dictionary_ref.get_string?;
    let mut key = Utf16::new(key);
    let raw = key.raw();
    let value = unsafe { get_string(dictionary, &raw) };
    if value.is_null() {
        return None;
    }
    Some(unsafe { read_userfree_string(shared.free_userfree_string, value) })
}

unsafe fn ax_dictionary_int(dictionary: *mut cef150::_cef_dictionary_value_t, key: &str) -> i32 {
    let Some(dictionary_ref) = (unsafe { dictionary.as_ref() }) else {
        return 0;
    };
    let Some(get_int) = dictionary_ref.get_int else {
        return 0;
    };
    let mut key = Utf16::new(key);
    let raw = key.raw();
    unsafe { get_int(dictionary, &raw) }
}

unsafe fn ax_dictionary_list(
    dictionary: *mut cef150::_cef_dictionary_value_t,
    key: &str,
) -> Option<OwnedCef<cef150::_cef_list_value_t>> {
    let dictionary_ref = unsafe { dictionary.as_ref() }?;
    let get_list = dictionary_ref.get_list?;
    let mut key = Utf16::new(key);
    let raw = key.raw();
    OwnedCef::new(unsafe { get_list(dictionary, &raw) })
}

unsafe fn ax_dictionary_dictionary(
    dictionary: *mut cef150::_cef_dictionary_value_t,
    key: &str,
) -> Option<OwnedCef<cef150::_cef_dictionary_value_t>> {
    let dictionary_ref = unsafe { dictionary.as_ref() }?;
    let get_dictionary = dictionary_ref.get_dictionary?;
    let mut key = Utf16::new(key);
    let raw = key.raw();
    OwnedCef::new(unsafe { get_dictionary(dictionary, &raw) })
}

unsafe fn ax_list_dictionary(
    list: *mut cef150::_cef_list_value_t,
    index: usize,
) -> Option<OwnedCef<cef150::_cef_dictionary_value_t>> {
    let list_ref = unsafe { list.as_ref() }?;
    let get_dictionary = list_ref.get_dictionary?;
    OwnedCef::new(unsafe { get_dictionary(list, index) })
}

unsafe fn ax_list_size(list: *mut cef150::_cef_list_value_t) -> usize {
    let Some(list_ref) = (unsafe { list.as_ref() }) else {
        return 0;
    };
    let Some(get_size) = list_ref.get_size else {
        return 0;
    };
    unsafe { get_size(list) }
}

const CEF_PERMISSION_TYPE_GEOLOCATION: u32 = 1 << 8;
const CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE: u32 = 1 << 0;
const CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE: u32 = 1 << 1;
const MAX_PERMISSION_ORIGIN_UNITS: usize = 2048;
const MAX_PERMISSION_FRAME_ID_UNITS: usize = 256;
const MAX_PENDING_PERMISSIONS: usize = 32;
const MAX_PENDING_PERMISSIONS_PER_BROWSER: usize = 8;
const MAX_AUTH_FIELD_UNITS: usize = 2048;
const MAX_AUTH_CREDENTIAL_UNITS: usize = 4096;

fn next_permission_request_id() -> Result<PermissionRequestId, CefError> {
    NEXT_PERMISSION_REQUEST_ID
        .try_update(Ordering::Relaxed, Ordering::Relaxed, |next| {
            next.checked_add(1)
        })
        .map(PermissionRequestId)
        .map_err(|_| CefError::Native("permission request ID space exhausted".into()))
}

fn bounded_cef_string(value: *const cef150::cef_string_t, max_units: usize) -> String {
    if value.is_null() {
        return String::new();
    }
    let value = unsafe { &*value };
    if value.str_.is_null() || value.length == 0 {
        return String::new();
    }
    let length = value.length.min(max_units);
    String::from_utf16_lossy(unsafe { std::slice::from_raw_parts(value.str_, length) })
}

unsafe fn permission_frame_identity(
    shared: &RuntimeShared,
    frame: *mut cef150::cef_frame_t,
) -> (Option<String>, Option<bool>) {
    let Some(frame_ref) = (unsafe { frame.as_ref() }) else {
        return (None, None);
    };
    let identifier = frame_ref.get_identifier.and_then(|get| {
        let ptr = unsafe { get(frame) };
        if ptr.is_null() {
            return None;
        }
        let value = bounded_cef_string(ptr, MAX_PERMISSION_FRAME_ID_UNITS);
        unsafe { (shared.free_userfree_string)(ptr) };
        (!value.is_empty()).then_some(value)
    });
    let main = frame_ref
        .is_main
        .map(|is_main| unsafe { is_main(frame) != 0 });
    (identifier, main)
}

fn media_permission_kind(mask: u32) -> Option<PermissionKind> {
    match mask {
        CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE => Some(PermissionKind::Microphone),
        CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE => Some(PermissionKind::Camera),
        3 => Some(PermissionKind::CameraAndMicrophone),
        _ => None,
    }
}

fn origin_key(url: &str) -> Option<String> {
    let (scheme, rest) = url.split_once("://")?;
    let authority = rest.split(['/', '?', '#']).next()?;
    if scheme.is_empty() || authority.is_empty() {
        return None;
    }
    Some(format!(
        "{}://{}",
        scheme.to_ascii_lowercase(),
        authority.to_ascii_lowercase()
    ))
}

fn permission_frame_is_current(core: &RuntimeCore, permission: &PendingPermission) -> bool {
    let (Some(frame_id), Some(browser)) = (
        permission.frame_id.as_deref(),
        core.browsers.get(&permission.browser_id),
    ) else {
        return false;
    };
    let Some(get_frame) = browser.cef_browser.as_ref().get_frame_by_identifier else {
        return false;
    };
    let mut frame_id = Utf16::new(frame_id);
    let frame_id = frame_id.raw();
    let Some(frame) = OwnedCef::new(unsafe { get_frame(browser.cef_browser.as_ptr(), &frame_id) })
    else {
        return false;
    };
    let Some(is_valid) = frame.as_ref().is_valid else {
        return false;
    };
    if unsafe { is_valid(frame.as_ptr()) } == 0 {
        return false;
    }
    let Some(get_url) = frame.as_ref().get_url else {
        return false;
    };
    let url = unsafe { get_url(frame.as_ptr()) };
    if url.is_null() {
        return false;
    }
    let current_origin = bounded_cef_string(url, MAX_PERMISSION_ORIGIN_UNITS);
    unsafe { (core.shared.free_userfree_string)(url) };
    same_origin(&current_origin, &permission.origin)
}

fn same_origin(first: &str, second: &str) -> bool {
    matches!((origin_key(first), origin_key(second)), (Some(a), Some(b)) if a == b)
}

fn permission_frame_origin_matches(
    shared: &RuntimeShared,
    frame_ptr: *mut cef150::cef_frame_t,
    requesting_origin: &str,
) -> bool {
    let Some(frame) = (unsafe { frame_ptr.as_ref() }) else {
        return false;
    };
    let Some(get_url) = frame.get_url else {
        return false;
    };
    let url = unsafe { get_url(frame_ptr) };
    if url.is_null() {
        return false;
    }
    let current = bounded_cef_string(url, MAX_PERMISSION_ORIGIN_UNITS);
    unsafe { (shared.free_userfree_string)(url) };
    same_origin(&current, requesting_origin)
}

unsafe extern "C" fn on_show_permission_prompt(
    self_: *mut cef150::_cef_permission_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    prompt_id: u64,
    requesting_origin: *const cef150::cef_string_t,
    requested_permissions: u32,
    callback_ptr: *mut cef150::_cef_permission_prompt_callback_t,
) -> i32 {
    let callback = OwnedCef::new(callback_ptr);
    let browser = OwnedCef::new(browser_ptr);
    let (Some(callback), Some(browser)) = (callback, browser) else {
        return 0;
    };
    let Some(owner) = (unsafe { self_.cast::<PermissionObject>().as_ref() }) else {
        return 0;
    };
    if requested_permissions != CEF_PERMISSION_TYPE_GEOLOCATION {
        if let Some(cont) = callback.as_ref().cont {
            unsafe {
                cont(
                    callback.as_ptr(),
                    cef150::cef_permission_request_result_t_CEF_PERMISSION_RESULT_IGNORE,
                )
            };
        }
        return 1;
    }
    let Some(browser_id) = browser_id(browser.as_ptr()) else {
        return 0;
    };
    let snapshot = owner
        .shared
        .snapshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&browser_id)
        .cloned();
    let Some(snapshot) = snapshot.filter(|s| !s.closed) else {
        return 0;
    };
    let origin = bounded_cef_string(requesting_origin, MAX_PERMISSION_ORIGIN_UNITS);
    if !matches!((origin_key(&snapshot.url), origin_key(&origin)), (Some(page), Some(requested)) if page == requested)
    {
        if let Some(cont) = callback.as_ref().cont {
            unsafe {
                cont(
                    callback.as_ptr(),
                    cef150::cef_permission_request_result_t_CEF_PERMISSION_RESULT_DISMISS,
                )
            };
        }
        return 1;
    }
    let id = match next_permission_request_id() {
        Ok(id) => id,
        Err(_) => {
            if let Some(cont) = callback.as_ref().cont {
                unsafe {
                    cont(
                        callback.as_ptr(),
                        cef150::cef_permission_request_result_t_CEF_PERMISSION_RESULT_DISMISS,
                    )
                };
            }
            return 1;
        }
    };
    let record = PendingPermissionRecord {
        projection: PendingPermission {
            id,
            browser_id,
            document_version: snapshot.document_version,
            origin,
            kind: PermissionKind::Geolocation,
            prompt_id: Some(prompt_id),
            frame_id: None,
            is_main_frame: None,
            requested_mask: requested_permissions,
        },
        callback: PermissionCallback::from_geo(callback),
    };
    if let Err(record) = owner.shared.permissions.insert(record) {
        record
            .callback
            .resolve(PermissionDecision::Dismiss, requested_permissions);
        return 1;
    }
    owner.shared.wake();
    1
}

unsafe extern "C" fn on_request_media_permission(
    self_: *mut cef150::_cef_permission_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    frame_ptr: *mut cef150::cef_frame_t,
    requesting_origin: *const cef150::cef_string_t,
    requested_permissions: u32,
    callback_ptr: *mut cef150::_cef_media_access_callback_t,
) -> i32 {
    let callback = OwnedCef::new(callback_ptr);
    let browser = OwnedCef::new(browser_ptr);
    let frame = OwnedCef::new(frame_ptr);
    let (Some(callback), Some(browser), Some(frame)) = (callback, browser, frame) else {
        return 0;
    };
    let Some(owner) = (unsafe { self_.cast::<PermissionObject>().as_ref() }) else {
        return 0;
    };
    let Some(kind) = media_permission_kind(requested_permissions) else {
        if let Some(cancel) = callback.as_ref().cancel {
            unsafe { cancel(callback.as_ptr()) };
        }
        return 1;
    };
    let Some(browser_id) = browser_id(browser.as_ptr()) else {
        return 0;
    };
    let snapshot = owner
        .shared
        .snapshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&browser_id)
        .cloned();
    let Some(snapshot) = snapshot.filter(|s| !s.closed) else {
        return 0;
    };
    let (frame_id, is_main_frame) =
        unsafe { permission_frame_identity(&owner.shared, frame.as_ptr()) };
    let origin = bounded_cef_string(requesting_origin, MAX_PERMISSION_ORIGIN_UNITS);
    let frame_matches = frame_id.as_deref().is_some_and(|id| !id.is_empty())
        && is_main_frame.is_some()
        && permission_frame_origin_matches(&owner.shared, frame.as_ptr(), &origin);
    if !frame_matches {
        PermissionCallback::from_media(callback)
            .resolve(PermissionDecision::Deny, requested_permissions);
        return 1;
    }
    let id = match next_permission_request_id() {
        Ok(id) => id,
        Err(_) => return 0,
    };
    let record = PendingPermissionRecord {
        projection: PendingPermission {
            id,
            browser_id,
            document_version: snapshot.document_version,
            origin,
            kind,
            prompt_id: None,
            frame_id,
            is_main_frame,
            requested_mask: requested_permissions,
        },
        callback: PermissionCallback::from_media(callback),
    };
    if let Err(record) = owner.shared.permissions.insert(record) {
        record
            .callback
            .resolve(PermissionDecision::Deny, requested_permissions);
        return 1;
    }
    owner.shared.wake();
    1
}

unsafe extern "C" fn on_dismiss_permission_prompt(
    self_: *mut cef150::_cef_permission_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    prompt_id: u64,
    _result: cef150::cef_permission_request_result_t,
) {
    let Some(owner) = (unsafe { self_.cast::<PermissionObject>().as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(browser_id) = browser_id(browser.as_ptr()) else {
        return;
    };
    drop(
        owner
            .shared
            .permissions
            .dismiss_prompt(browser_id, prompt_id),
    );
    owner.shared.wake();
}

fn download_key(
    browser_ptr: *mut cef150::cef_browser_t,
    item_ptr: *mut cef150::_cef_download_item_t,
) -> Option<crate::downloads::DownloadKey> {
    let browser = unsafe { browser_ptr.as_ref() }?;
    let item = unsafe { item_ptr.as_ref() }?;
    Some(crate::downloads::DownloadKey {
        browser_id: unsafe { (browser.get_identifier?)(browser_ptr) },
        download_id: unsafe { (item.get_id?)(item_ptr) },
    })
}

fn download_values(
    item: &cef150::_cef_download_item_t,
    item_ptr: *mut cef150::_cef_download_item_t,
    name: String,
) -> Option<(
    String,
    i64,
    Option<i64>,
    Option<crate::downloads::DownloadTerminal>,
)> {
    let received = item
        .get_received_bytes
        .map(|get| unsafe { get(item_ptr) })
        .unwrap_or(0)
        .max(0);
    let total = item
        .get_total_bytes
        .map(|get| unsafe { get(item_ptr) })
        .unwrap_or(-1);
    let total = (total >= 0).then_some(total);
    let terminal = if item
        .is_complete
        .is_some_and(|f| unsafe { f(item_ptr) != 0 })
    {
        Some(crate::downloads::DownloadTerminal::Complete)
    } else if item
        .is_canceled
        .is_some_and(|f| unsafe { f(item_ptr) != 0 })
    {
        Some(crate::downloads::DownloadTerminal::Canceled)
    } else if item
        .is_interrupted
        .is_some_and(|f| unsafe { f(item_ptr) != 0 })
    {
        Some(crate::downloads::DownloadTerminal::Interrupted {
            reason: item
                .get_interrupt_reason
                .map(|f| unsafe { f(item_ptr) as i32 })
                .unwrap_or(-1),
        })
    } else {
        None
    };
    Some((name, received, total, terminal))
}

fn apply_download_terminal(
    state: &DownloadRuntimeState,
    key: crate::downloads::DownloadKey,
    name: String,
    received: i64,
    total: Option<i64>,
    terminal: crate::downloads::DownloadTerminal,
) -> Option<Option<bool>> {
    let accepted = state
        .ledger
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .finish(key, name, received, total, terminal);
    if !accepted {
        return None;
    }
    let cleanup = if matches!(
        terminal,
        crate::downloads::DownloadTerminal::Canceled
            | crate::downloads::DownloadTerminal::Interrupted { .. }
    ) {
        state
            .store
            .as_ref()
            .map(|store| store.remove_incomplete(key, terminal))
    } else {
        None
    };
    if let Some(result) = cleanup {
        state
            .ledger
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .record_cleanup(key, result);
    }
    Some(cleanup)
}

unsafe extern "C" fn on_can_download(
    self_: *mut cef150::_cef_download_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    _url: *const cef150::cef_string_t,
    _request_method: *const cef150::cef_string_t,
) -> i32 {
    let browser = OwnedCef::new(browser_ptr);
    let Some(owner) = (unsafe { self_.cast::<DownloadObject>().as_ref() }) else {
        return 0;
    };
    let Some(browser) = browser else {
        return 0;
    };
    if browser_id(browser.as_ptr()).is_none() {
        return 0;
    }
    let _ = owner;
    1
}

unsafe extern "C" fn on_before_download(
    self_: *mut cef150::_cef_download_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    item_ptr: *mut cef150::_cef_download_item_t,
    suggested_name: *const cef150::cef_string_t,
    callback_ptr: *mut cef150::_cef_before_download_callback_t,
) -> i32 {
    let browser = OwnedCef::new(browser_ptr);
    let item = OwnedCef::new(item_ptr);
    let callback = OwnedCef::new(callback_ptr);
    let (Some(browser), Some(item), Some(callback)) = (browser, item, callback) else {
        return 0;
    };
    let Some(owner) = (unsafe { self_.cast::<DownloadObject>().as_ref() }) else {
        return 0;
    };
    let Some(key) = download_key(browser.as_ptr(), item.as_ptr()) else {
        return 0;
    };
    let name = bounded_cef_string(suggested_name, 512);
    let Some((name, received, total, _)) = download_values(item.as_ref(), item.as_ptr(), name)
    else {
        return 0;
    };
    let state = owner
        .shared
        .downloads
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .clone();
    let Some(state) = state else {
        owner
            .shared
            .download_errors
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .insert(key, "download runtime state unavailable".into());
        return 0;
    };
    {
        let mut ledger = state.ledger.lock().unwrap_or_else(|p| p.into_inner());
        ledger.observe(key, name.clone(), received, total);
    }
    let Some(store) = state.store.as_ref() else {
        owner
            .shared
            .download_errors
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .insert(
                key,
                state
                    .store_error
                    .clone()
                    .unwrap_or_else(|| "private download directory unavailable".into()),
            );
        eprintln!(
            "crab-cef: download rejected store unavailable browser_id={} download_id={}",
            key.browser_id, key.download_id
        );
        return 0;
    };
    let phase = state
        .ledger
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(key)
        .map(|snapshot| snapshot.phase.clone())
        .unwrap_or(crate::downloads::DownloadPhase::ClosedUnconfirmed);
    let destination = match store.destination_if_allowed(key, &name, &phase) {
        Ok(Some(path)) => path,
        Ok(None) => return 0,
        Err(error) => {
            owner
                .shared
                .download_errors
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .insert(key, error.to_string());
            eprintln!(
                "crab-cef: download rejected allocation error browser_id={} download_id={} error={error}",
                key.browser_id, key.download_id
            );
            return 0;
        }
    };
    state
        .ledger
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .set_destination(key, destination.clone());
    owner
        .shared
        .download_errors
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .remove(&key);
    let Some(cont) = callback.as_ref().cont else {
        return 0;
    };
    let mut path = Utf16::new(&destination.to_string_lossy());
    let raw = path.raw();
    unsafe { cont(callback.as_ptr(), &raw, 0) };
    eprintln!(
        "crab-cef: download destination selected browser_id={} download_id={}",
        key.browser_id, key.download_id
    );
    owner.shared.wake();
    1
}

unsafe extern "C" fn on_download_updated(
    self_: *mut cef150::_cef_download_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    item_ptr: *mut cef150::_cef_download_item_t,
    callback_ptr: *mut cef150::_cef_download_item_callback_t,
) {
    let browser = OwnedCef::new(browser_ptr);
    let item = OwnedCef::new(item_ptr);
    let callback_arg = OwnedCef::new(callback_ptr);
    let (Some(browser), Some(item), Some(_callback_arg)) = (browser, item, callback_arg) else {
        return;
    };
    let Some(owner) = (unsafe { self_.cast::<DownloadObject>().as_ref() }) else {
        return;
    };
    let Some(key) = download_key(browser.as_ptr(), item.as_ptr()) else {
        return;
    };
    let name_ptr = item
        .as_ref()
        .get_suggested_file_name
        .map(|get| unsafe { get(item.as_ptr()) })
        .unwrap_or(std::ptr::null_mut());
    let name =
        unsafe { read_userfree_string_bounded(owner.shared.free_userfree_string, name_ptr, 512) };
    let Some((name, received, total, terminal)) =
        download_values(item.as_ref(), item.as_ptr(), name)
    else {
        return;
    };
    let state = owner
        .shared
        .downloads
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .clone();
    let Some(state) = state else {
        return;
    };
    let (accepted, cleanup_result) = if let Some(terminal) = terminal {
        match apply_download_terminal(&state, key, name, received, total, terminal) {
            Some(cleanup) => (true, cleanup),
            None => (false, None),
        }
    } else {
        let accepted = state
            .ledger
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .observe(key, name, received, total);
        (accepted, None)
    };
    if accepted && terminal.is_none() {
        if let Some(retained) = unsafe { RetainedDownloadCallback::retain(callback_ptr) } {
            owner
                .shared
                .download_callbacks
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .insert(key, retained);
        }
    }
    if accepted && terminal.is_some() {
        owner
            .shared
            .download_callbacks
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .remove(&key);
        let cleanup_succeeded = cleanup_result;
        eprintln!(
            "crab-cef: download terminal browser_id={} download_id={} phase={:?} received_bytes={} total_bytes={total:?} cleanup_succeeded={cleanup_succeeded:?}",
            key.browser_id, key.download_id, terminal, received
        );
    }
    owner.shared.wake();
}

unsafe extern "C" fn get_find_handler(
    self_: *mut cef150::cef_client_t,
) -> *mut cef150::_cef_find_handler_t {
    let Some(client) = (unsafe { self_.cast::<ClientObject>().as_ref() }) else {
        return std::ptr::null_mut();
    };
    unsafe { app_add_child_ref(&mut (*client.find).interface.base) };
    client.find.cast::<cef150::_cef_find_handler_t>()
}

fn browser_id(browser_ptr: *mut cef150::cef_browser_t) -> Option<BrowserId> {
    let browser = unsafe { browser_ptr.as_ref() }?;
    let get_identifier = browser.get_identifier?;
    let id = unsafe { get_identifier(browser_ptr) };
    Some(BrowserId(id))
}

/// Record the per-browser identity that every handler and accessor relies on.
/// Both the windowed and windowless creation paths register identically. The
/// fields are passed separately so the windowed path can keep its borrow of
/// `host_windows` alive across the call.
fn register_browser_profile(
    shared: &RuntimeShared,
    console_buffers: &Mutex<HashMap<BrowserId, ConsoleBuffer>>,
    browser_profiles: &mut HashMap<BrowserId, ProfileSpec>,
    id: BrowserId,
    profile: &ProfileSpec,
) {
    shared.auth_challenges.register_browser(id, 0);
    console_buffers
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .entry(id)
        .or_default();
    browser_profiles.insert(id, profile.clone());
    shared
        .auth_profiles
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .insert(id, profile.clone());
}

unsafe extern "C" fn on_set_focus(
    self_: *mut cef150::_cef_focus_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    _source: cef150::cef_focus_source_t,
) -> i32 {
    // CEF transfers a +1 browser reference into callbacks. Keep the guard
    // alive through all exits so hidden-focus vetoes cannot leak browser refs.
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return 1;
    };
    let Some(owner) = (unsafe { self_.cast::<FocusObject>().as_ref() }) else {
        return 1;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return 1;
    };
    let cancel = owner.shared.should_cancel_focus(id);
    if cancel {
        eprintln!("crab-cef: hidden_focus_veto browser_id={}", id.0);
    }
    i32::from(cancel)
}

unsafe fn frame_identity(
    shared: &RuntimeShared,
    frame: *mut cef150::_cef_frame_t,
) -> Option<(String, String)> {
    let frame_ref = unsafe { frame.as_ref() }?;
    let get_url = frame_ref.get_url?;
    let get_identifier = frame_ref.get_identifier?;
    let url = unsafe { get_url(frame) };
    let identifier = unsafe { get_identifier(frame) };
    Some((
        unsafe { read_userfree_string(shared.free_userfree_string, url) },
        unsafe { read_userfree_string(shared.free_userfree_string, identifier) },
    ))
}

unsafe fn browser_main_frame_identity(
    shared: &RuntimeShared,
    browser: *mut cef150::_cef_browser_t,
) -> Option<(String, String)> {
    let browser_ref = unsafe { browser.as_ref() }?;
    let get_main_frame = browser_ref.get_main_frame?;
    let frame = OwnedCef::new(unsafe { get_main_frame(browser) })?;
    unsafe { frame_identity(shared, frame.as_ptr()) }
}

unsafe fn browser_url(
    free_string: CefStringUserFreeFn,
    browser: *mut cef150::cef_browser_t,
) -> String {
    let Some(browser_ref) = (unsafe { browser.as_ref() }) else {
        return String::new();
    };
    let Some(get_main_frame) = browser_ref.get_main_frame else {
        return String::new();
    };
    let Some(frame) = OwnedCef::new(unsafe { get_main_frame(browser) }) else {
        return String::new();
    };
    let frame_ref = frame.as_ref();
    let Some(get_url) = frame_ref.get_url else {
        return String::new();
    };
    let url = unsafe { get_url(frame.as_ptr()) };
    let result = unsafe { read_userfree_string(free_string, url) };
    result
}

fn update_browser_snapshot(
    shared: &RuntimeShared,
    id: BrowserId,
    update: impl FnOnce(&mut BrowserSnapshot),
) {
    let mut snapshots = shared
        .snapshots
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    update(snapshots.entry(id).or_default());
    drop(snapshots);
    shared.wake();
}

fn clear_console_buffer(buffers: &Mutex<HashMap<BrowserId, ConsoleBuffer>>, browser: BrowserId) {
    if let Some(buffer) = buffers
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .get_mut(&browser)
    {
        buffer.clear();
    }
}

fn remove_console_buffer(buffers: &Mutex<HashMap<BrowserId, ConsoleBuffer>>, browser: BrowserId) {
    buffers
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .remove(&browser);
}

fn console_snapshot_from_buffers(
    buffers: &Mutex<HashMap<BrowserId, ConsoleBuffer>>,
    browser: BrowserId,
    level: Option<&str>,
    limit: Option<usize>,
) -> Result<ConsoleSnapshot, CefError> {
    if level.is_some_and(|level| !crate::console::is_valid_level(level)) {
        return Err(CefError::InvalidConsoleLevel(level.unwrap().to_owned()));
    }
    let buffers = buffers
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    buffers
        .get(&browser)
        .map(|buffer| buffer.snapshot(level, limit))
        .ok_or(CefError::UnknownBrowser(browser))
}

fn cancel_page_text_for_browser(
    shared: &RuntimeShared,
    browser_id: BrowserId,
    error_for: impl Fn(PageTextRequestId) -> CefError,
) {
    let removed = {
        let mut pending = shared
            .page_text_pending
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let nonces = pending
            .iter()
            .filter_map(|(nonce, request)| {
                (request.request.browser == browser_id).then(|| nonce.clone())
            })
            .collect::<Vec<_>>();
        nonces
            .into_iter()
            .filter_map(|nonce| pending.remove(&nonce).map(|request| (nonce, request.id)))
            .collect::<Vec<_>>()
    };
    if removed.is_empty() {
        return;
    }
    let mut ids = shared
        .page_text_ids
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let mut results = shared
        .page_text_results
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    for (nonce, id) in removed {
        ids.remove(&id);
        results.insert(id, Err(error_for(id)));
        drop(nonce);
    }
    drop(results);
    drop(ids);
    shared.wake();
}

fn clear_find_for_browser(shared: &RuntimeShared, browser_id: BrowserId) {
    shared
        .finds
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .remove(&browser_id);
    shared
        .find_results
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .retain(|result| result.browser_id != browser_id);
}

fn accept_find_identifier(active: &mut ActiveFind, identifier: i32, final_update: bool) -> bool {
    if active.awaiting_new_identifier {
        if active.previous_identifier == Some(identifier) {
            return false;
        }
        active.active_identifier = Some(identifier);
        active.awaiting_new_identifier = false;
        true
    } else {
        let accepted = match active.active_identifier {
            Some(current) if identifier == current => true,
            // The public CEF 150 API omits an explicit search ID on `find`;
            // follow-up callbacks may advance the native identifier. Accept
            // only monotonic IDs while a Next operation is awaiting results.
            Some(current) if active.followup_in_flight && identifier > current => {
                active.active_identifier = Some(identifier);
                true
            }
            _ => false,
        };
        if accepted && final_update {
            active.followup_in_flight = false;
        }
        accepted
    }
}

fn begin_document_navigation(shared: &RuntimeShared, browser_id: BrowserId) {
    let document_version = shared
        .snapshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&browser_id)
        .map_or(1, |snapshot| snapshot.document_version.saturating_add(1));
    cancel_auth_records(
        shared
            .auth_challenges
            .cancel_before_document(browser_id, document_version),
        "navigation",
    );
    {
        let mut snapshots = shared.snapshots.lock().unwrap_or_else(|p| p.into_inner());
        let snapshot = snapshots.entry(browser_id).or_default();
        snapshot.document_version = document_version;
        snapshot.loading = true;
        snapshot.failure = None;
        snapshot.error = None;
    }
    shared.wake();
    cancel_page_text_for_browser(shared, browser_id, CefError::PageDocumentChanged);
    runtime_interaction::cancel_browser(shared, browser_id, true);
    dismiss_permission_records(shared.permissions.cancel_browser(browser_id));
    clear_find_for_browser(shared, browser_id);
    clear_console_buffer(&shared.console_buffers, browser_id);
}

fn dismiss_permission_records(records: Vec<PendingPermissionRecord>) {
    for record in records {
        record.callback.resolve(
            PermissionDecision::Dismiss,
            record.projection.requested_mask,
        );
    }
}

fn fail_page_text_nonce(
    shared: &RuntimeShared,
    browser_id: BrowserId,
    nonce: &str,
    error_for: impl Fn(PageTextRequestId) -> CefError,
) {
    let pending = {
        let mut pending = shared
            .page_text_pending
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if pending
            .get(nonce)
            .is_none_or(|pending| pending.request.browser != browser_id)
        {
            return;
        }
        pending.remove(nonce)
    };
    let Some(pending) = pending else { return };
    shared
        .page_text_ids
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .remove(&pending.id);
    shared
        .page_text_results
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .insert(pending.id, Err(error_for(pending.id)));
    shared.wake();
}

fn expire_page_text_requests(shared: &RuntimeShared, now: Instant) {
    let expired: Vec<(String, BrowserId)> = shared
        .page_text_pending
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .iter()
        .filter_map(|(nonce, pending)| {
            (pending.deadline <= now).then(|| (nonce.clone(), pending.request.browser))
        })
        .collect::<Vec<_>>();
    for (nonce, browser_id) in expired {
        fail_page_text_nonce(shared, browser_id, &nonce, CefError::PageTextTimedOut);
    }
}

fn page_text_result(
    parsed: page_text::ParsedPageText,
    pending: PendingPageText,
    current: &BrowserSnapshot,
) -> Result<PageTextResult, CefError> {
    if Instant::now() >= pending.deadline {
        return Err(CefError::PageTextTimedOut(pending.id));
    }
    if current.closed
        || current.document_version != pending.document_version
        || current.url != pending.start_url
    {
        return Err(CefError::PageDocumentChanged(pending.id));
    }
    let stale = pending
        .request
        .mutation_gen
        .is_some_and(|expected| expected != parsed.mutation_gen);
    let text = if stale {
        String::new()
    } else {
        page_text::cap_utf8(&parsed.text, pending.request.max_bytes)
    };
    let offset = parsed.offset;
    let next_offset = if stale {
        0
    } else {
        offset.saturating_add(text.len())
    };
    let status = if stale {
        PageTextStatus::Stale
    } else if parsed.total_bytes == 0 {
        PageTextStatus::Empty
    } else if next_offset < parsed.total_bytes {
        PageTextStatus::More
    } else {
        PageTextStatus::End
    };
    Ok(PageTextResult {
        text,
        title: current.title.clone(),
        url: current.url.clone(),
        offset,
        next_offset,
        total_bytes: parsed.total_bytes,
        mutation_gen: parsed.mutation_gen,
        status,
        document_version: current.document_version,
    })
}

fn finish_page_text_nonce(
    shared: &RuntimeShared,
    browser_id: BrowserId,
    nonce: &str,
    result: Result<page_text::ParsedPageText, CefError>,
) {
    let pending = {
        let mut pending = shared
            .page_text_pending
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if pending
            .get(nonce)
            .is_none_or(|pending| pending.request.browser != browser_id)
        {
            return;
        }
        pending.remove(nonce)
    };
    let Some(pending) = pending else { return };
    shared
        .page_text_ids
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .remove(&pending.id);
    let request_id = pending.id;
    let current = shared
        .snapshots
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .get(&browser_id)
        .cloned();
    let result = match (result, current) {
        (Err(error), _) => Err(error),
        (Ok(_), None) => Err(CefError::PageBrowserClosed(request_id)),
        (Ok(parsed), Some(current)) => page_text_result(parsed, pending, &current),
    };
    shared
        .page_text_results
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .insert(request_id, result);
    shared.wake();
}

unsafe extern "C" fn on_after_created(
    self_: *mut cef150::cef_life_span_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
) {
    let Some(owner) = (unsafe { self_.cast::<LifeSpanObject>().as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    let url = unsafe { browser_url_from_shared(&owner.shared, browser.as_ptr()) };
    update_browser_snapshot(&owner.shared, id, |state| {
        state.url = url;
        state.closed = false;
    });
}

unsafe fn browser_url_from_shared(
    shared: &RuntimeShared,
    browser: *mut cef150::cef_browser_t,
) -> String {
    unsafe { browser_url(shared.free_userfree_string, browser) }
}

unsafe extern "C" fn on_before_close(
    self_: *mut cef150::cef_life_span_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
) {
    let Some(owner) = (unsafe { self_.cast::<LifeSpanObject>().as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    if let Some(id) = browser_id(browser.as_ptr()) {
        eprintln!("crab-cef: browser before-close id={}", id.0);
        update_browser_snapshot(&owner.shared, id, |state| {
            state.loading = false;
            state.closed = true;
        });
        remove_console_buffer(&owner.shared.console_buffers, id);
        owner.shared.finish_close(id);
    }
}

unsafe extern "C" fn on_do_close(
    self_: *mut cef150::cef_life_span_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
) -> i32 {
    let Some(owner) = (unsafe { self_.cast::<LifeSpanObject>().as_ref() }) else {
        return 0;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return 0;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return 0;
    };
    if !owner.shared.mark_close_ready(id) {
        eprintln!("crab-cef: do-close untracked browser id={}", id.0);
        return 0;
    }
    // cef_life_span_handler.h: with windowed rendering disabled there is no
    // host view to tear down, and returning false lets CEF destroy the browser
    // immediately (which delivers `on_before_close`). Windowed browsers keep
    // returning true because the host window close path drives their teardown.
    if owner.shared.is_osr_browser(id) {
        eprintln!("crab-cef: do-close windowless browser_id={}", id.0);
        owner.shared.schedule_work(0);
        return 0;
    }
    eprintln!("crab-cef: do-close accepted browser_id={}", id.0);
    owner.shared.schedule_work(0);
    1
}

unsafe extern "C" fn on_loading_state_change(
    self_: *mut cef150::cef_load_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    is_loading: i32,
    can_go_back: i32,
    can_go_forward: i32,
) {
    let Some(owner) = (unsafe { self_.cast::<LoadObject>().as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    let url = unsafe { browser_url_from_shared(&owner.shared, browser.as_ptr()) };
    update_browser_snapshot(&owner.shared, id, |state| {
        apply_loading_state(
            state,
            is_loading != 0,
            can_go_back != 0,
            can_go_forward != 0,
        );
        if !url.is_empty() {
            state.url = url;
        }
    });
}

unsafe extern "C" fn on_load_start(
    self_: *mut cef150::_cef_load_handler_t,
    browser_ptr: *mut cef150::_cef_browser_t,
    frame_ptr: *mut cef150::_cef_frame_t,
    _transition_type: cef150::cef_transition_type_t,
) {
    let Some(owner) = (unsafe { self_.cast::<LoadObject>().as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(frame) = OwnedCef::new(frame_ptr) else {
        return;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    let (frame_id, is_main) = unsafe { permission_frame_identity(&owner.shared, frame.as_ptr()) };
    if is_main == Some(true) {
        begin_document_navigation(&owner.shared, id);
    } else if let Some(frame_id) = frame_id {
        dismiss_permission_records(owner.shared.permissions.cancel_frame(id, &frame_id));
    }
}

unsafe extern "C" fn on_loading_progress_change(
    self_: *mut cef150::cef_display_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    progress: f64,
) {
    let Some(owner) = (unsafe { self_.cast::<DisplayObject>().as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    update_browser_snapshot(&owner.shared, id, |state| {
        apply_loading_progress(state, progress);
    });
}

unsafe extern "C" fn on_console_message(
    self_: *mut cef150::_cef_display_handler_t,
    browser_ptr: *mut cef150::_cef_browser_t,
    level: cef150::cef_log_severity_t,
    message_ptr: *const cef150::cef_string_t,
    source_ptr: *const cef150::cef_string_t,
    line: i32,
) -> i32 {
    let Some(owner) = (unsafe { self_.cast::<DisplayObject>().as_ref() }) else {
        return 0;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return 0;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return 0;
    };
    match classify_console_message(&owner.shared, browser.as_ptr(), id, message_ptr) {
        ConsoleMessageKind::InteractionSentinel => return 1,
        ConsoleMessageKind::Page => {
            let message = utf16_from_cef(message_ptr);
            let source = utf16_from_cef(source_ptr);
            let source = (!source.is_empty()).then_some(source.as_str());
            let line_number = (line > 0).then_some(line as u32);
            let mut buffers = owner
                .shared
                .console_buffers
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            buffers.entry(id).or_default().push(
                crate::console::level_from_cef(level),
                &message,
                source,
                line_number,
            );
            return 0;
        }
        ConsoleMessageKind::PageTextSentinel => {}
    }
    let Some(nonce) = page_text::report_nonce_utf16(message_ptr) else {
        return 1;
    };
    let pending = owner
        .shared
        .page_text_pending
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .get(&nonce)
        .filter(|pending| pending.request.browser == id)
        .map(|pending| {
            (
                pending.id,
                pending.start_url.clone(),
                pending.start_frame_identifier.clone(),
                pending.document_version,
            )
        });
    let Some((request_id, start_url, start_frame_identifier, document_version)) = pending else {
        return 1;
    };
    let Some(message) = (unsafe { message_ptr.as_ref() }) else {
        return 1;
    };
    if message.length > page_text::report_utf16_limit() {
        finish_page_text_nonce(
            &owner.shared,
            id,
            &nonce,
            Err(CefError::MalformedPageTextReport(request_id)),
        );
        return 1;
    }
    let current_frame = unsafe { browser_main_frame_identity(&owner.shared, browser.as_ptr()) };
    let current_document_version = owner
        .shared
        .snapshots
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .get(&id)
        .map(|snapshot| snapshot.document_version);
    if current_frame
        .as_ref()
        .is_none_or(|(url, frame_id)| url != &start_url || frame_id != &start_frame_identifier)
        || current_document_version != Some(document_version)
    {
        finish_page_text_nonce(
            &owner.shared,
            id,
            &nonce,
            Err(CefError::PageDocumentChanged(request_id)),
        );
        return 1;
    }
    let message_text = utf16_from_cef(message_ptr);
    let parsed = page_text::parse_report(&message_text, &nonce)
        .ok_or(CefError::MalformedPageTextReport(request_id));
    finish_page_text_nonce(&owner.shared, id, &nonce, parsed);
    1
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum ConsoleMessageKind {
    Page,
    InteractionSentinel,
    PageTextSentinel,
}

fn classify_console_message(
    shared: &RuntimeShared,
    browser_ptr: *mut cef150::_cef_browser_t,
    browser: BrowserId,
    message: *const cef150::cef_string_t,
) -> ConsoleMessageKind {
    if runtime_interaction::on_console_message(shared, browser_ptr, browser, message) {
        ConsoleMessageKind::InteractionSentinel
    } else if page_text::has_report_sentinel_utf16(message) {
        ConsoleMessageKind::PageTextSentinel
    } else {
        ConsoleMessageKind::Page
    }
}

unsafe extern "C" fn on_find_result(
    self_: *mut cef150::_cef_find_handler_t,
    browser_ptr: *mut cef150::_cef_browser_t,
    identifier: i32,
    count: i32,
    _selection_rect: *const cef150::cef_rect_t,
    active_match_ordinal: i32,
    final_update: i32,
) {
    let Some(owner) = (unsafe { self_.cast::<FindObject>().as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    let document_version = owner
        .shared
        .snapshots
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .get(&id)
        .map(|snapshot| snapshot.document_version);
    let Some(document_version) = document_version else {
        return;
    };
    let result_id = {
        let mut finds = owner
            .shared
            .finds
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let Some(active) = finds.get_mut(&id) else {
            return;
        };
        if active.document_version != document_version {
            finds.remove(&id);
            return;
        }
        let trace_followup = active.followup_in_flight && !active.followup_traced;
        let previous_identifier = active.active_identifier;
        let accepted = accept_find_identifier(active, identifier, final_update != 0);
        if trace_followup {
            active.followup_traced = true;
            eprintln!(
                "crab-cef: find_next_callback browser={} request={} previous_identifier={:?} identifier={} count={} ordinal={} final={} accepted={}",
                id.0,
                active.id.0,
                previous_identifier,
                identifier,
                count,
                active_match_ordinal,
                final_update != 0,
                accepted,
            );
        }
        if !accepted {
            return;
        }
        active.id
    };
    owner
        .shared
        .last_find_identifier
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .insert(id, identifier);
    let result = FindResult {
        request_id: result_id,
        browser_id: id,
        document_version,
        count,
        active_ordinal: active_match_ordinal,
        final_update: final_update != 0,
    };
    let mut results = owner
        .shared
        .find_results
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if let Some(previous) = results
        .iter_mut()
        .find(|previous| previous.browser_id == id && previous.request_id == result_id)
    {
        *previous = result;
    } else {
        results.push_back(result);
    }
    drop(results);
    owner.shared.wake();
}

fn apply_loading_state(
    snapshot: &mut BrowserSnapshot,
    is_loading: bool,
    can_go_back: bool,
    can_go_forward: bool,
) {
    if is_loading && !snapshot.loading {
        // The callback is CEF's navigation-start fact; clear the previous
        // document's completed progress instead of carrying it into this load.
        snapshot.progress = 0.0;
        snapshot.failure = None;
        snapshot.error = None;
    }
    snapshot.loading = is_loading;
    snapshot.can_go_back = can_go_back;
    snapshot.can_go_forward = can_go_forward;
}

fn apply_loading_progress(snapshot: &mut BrowserSnapshot, progress: f64) -> bool {
    if !progress.is_finite() || !(0.0..=1.0).contains(&progress) {
        return false;
    }
    snapshot.progress = progress;
    true
}

fn zoom_factor_from_level(level: f64) -> Option<f64> {
    if !level.is_finite() {
        return None;
    }
    let factor = 1.2_f64.powf(level);
    (factor.is_finite() && factor > 0.0).then_some(factor)
}

fn observe_cef_host(
    host: &cef150::cef_browser_host_t,
    host_pointer: *mut cef150::cef_browser_host_t,
) -> Result<(bool, Option<f64>), CefError> {
    let is_audio_muted = host.is_audio_muted.ok_or(CefError::BrowserCreationFailed)?;
    // SAFETY: The caller holds a live CEF browser-host reference on the UI
    // thread, and the generated ABI matches the pinned CEF headers.
    let is_muted = unsafe { is_audio_muted(host_pointer) != 0 };
    let zoom_factor = host.get_zoom_level.and_then(|get_zoom_level| {
        // SAFETY: Same live host/reference and UI-thread contract as above.
        zoom_factor_from_level(unsafe { get_zoom_level(host_pointer) })
    });
    Ok((is_muted, zoom_factor))
}

unsafe extern "C" fn on_load_error(
    self_: *mut cef150::cef_load_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    frame_ptr: *mut cef150::cef_frame_t,
    error_code: i32,
    error_text: *const cef150::cef_string_t,
    failed_url: *const cef150::cef_string_t,
) {
    let browser = OwnedCef::new(browser_ptr);
    let frame = OwnedCef::new(frame_ptr);
    let (Some(browser), Some(frame)) = (browser, frame) else {
        return;
    };
    let Some(owner) = (unsafe { self_.cast::<LoadObject>().as_ref() }) else {
        return;
    };
    if frame
        .as_ref()
        .is_main
        .is_none_or(|is_main| unsafe { is_main(frame.as_ptr()) } == 0)
    {
        return;
    }
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    // ERR_ABORTED is expected when a navigation is superseded or a main-frame
    // response is handed off as a download. It is not a failed rendered page.
    if error_code == cef150::cef_errorcode_t_ERR_ABORTED {
        return;
    }
    let error = utf16_from_cef(error_text);
    let failed_url = utf16_from_cef(failed_url);
    update_browser_snapshot(&owner.shared, id, |state| {
        if !failed_url.is_empty() {
            state.url = failed_url.clone();
        }
        apply_load_failure(state, error_code, error, failed_url);
    });
}

fn apply_load_failure(
    snapshot: &mut BrowserSnapshot,
    error_code: i32,
    message: String,
    url: String,
) {
    snapshot.error = Some(message.clone());
    snapshot.failure = Some(BrowserFailure {
        code: i64::from(error_code),
        message,
        url,
    });
}

unsafe extern "C" fn on_title_change(
    self_: *mut cef150::cef_display_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    title: *const cef150::cef_string_t,
) {
    let Some(owner) = (unsafe { self_.cast::<DisplayObject>().as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    let title = utf16_from_cef(title);
    update_browser_snapshot(&owner.shared, id, |state| state.title = title);
}

unsafe extern "C" fn on_address_change(
    self_: *mut cef150::cef_display_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    frame_ptr: *mut cef150::cef_frame_t,
    url: *const cef150::cef_string_t,
) {
    let Some(owner) = (unsafe { self_.cast::<DisplayObject>().as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(frame) = OwnedCef::new(frame_ptr) else {
        return;
    };
    if frame
        .as_ref()
        .is_main
        .is_none_or(|is_main| unsafe { is_main(frame.as_ptr()) } == 0)
    {
        return;
    }
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    let url = utf16_from_cef(url);
    update_browser_snapshot(&owner.shared, id, |state| {
        state.url = url;
        state.error = None;
    });
}

struct BrowserNative {
    cef_browser: OwnedCef<cef150::cef_browser_t>,
    view: Option<Retained<NSView>>,
}

struct PendingDialogRecord {
    projection: PendingPageDialog,
    callback: PendingJsDialogCallback,
}

struct PendingDialogStore {
    records: Mutex<std::collections::BTreeMap<PendingDialogId, PendingDialogRecord>>,
}

impl Default for PendingDialogStore {
    fn default() -> Self {
        Self {
            records: Mutex::new(std::collections::BTreeMap::new()),
        }
    }
}

impl PendingDialogStore {
    fn insert(&self, record: PendingDialogRecord) {
        self.records
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(record.projection.id, record);
    }

    fn snapshots(&self) -> Vec<PendingPageDialog> {
        self.records
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .values()
            .map(|record| record.projection.clone())
            .collect()
    }

    fn get(&self, id: PendingDialogId) -> Option<PendingPageDialog> {
        self.records
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&id)
            .map(|record| record.projection.clone())
    }

    fn take(&self, id: PendingDialogId) -> Option<PendingDialogRecord> {
        self.records
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id)
    }

    fn cancel_browser(&self, browser_id: BrowserId) -> Vec<PendingDialogRecord> {
        let mut records = self
            .records
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let ids = records
            .iter()
            .filter_map(|(id, record)| (record.projection.browser_id == browser_id).then_some(*id))
            .collect::<Vec<_>>();
        ids.into_iter()
            .filter_map(|id| records.remove(&id))
            .collect()
    }

    fn cancel_non_before_unload(&self, browser_id: BrowserId) -> Vec<PendingDialogRecord> {
        let mut records = self
            .records
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let ids = records
            .iter()
            .filter_map(|(id, record)| {
                (record.projection.browser_id == browser_id
                    && !matches!(record.projection.kind, PageDialogKind::BeforeUnload { .. }))
                .then_some(*id)
            })
            .collect::<Vec<_>>();
        ids.into_iter()
            .filter_map(|id| records.remove(&id))
            .collect()
    }
}

struct PendingJsDialogCallback(NonNull<cef150::_cef_jsdialog_callback_t>);

// CEF calls JS dialog handlers on the UI thread. The retained pointer may move
// inside the mutex-protected registry, but it is only invoked or dropped from
// main-thread runtime methods and UI-thread reset/close callbacks.
unsafe impl Send for PendingJsDialogCallback {}

impl PendingJsDialogCallback {
    fn take_owned(callback: OwnedCef<cef150::_cef_jsdialog_callback_t>) -> Self {
        let pointer = NonNull::new(callback.as_ptr()).expect("OwnedCef always has a pointer");
        std::mem::forget(callback);
        Self(pointer)
    }

    fn continue_with(&self, success: bool, prompt_text: Option<&str>) {
        let Some(continue_dialog) = (unsafe { self.0.as_ref() }).cont else {
            return;
        };
        match prompt_text {
            Some(text) => {
                let mut value = Utf16::new(text);
                let raw = value.raw();
                unsafe { continue_dialog(self.0.as_ptr(), i32::from(success), &raw) };
            }
            None => unsafe {
                continue_dialog(self.0.as_ptr(), i32::from(success), std::ptr::null())
            },
        }
    }
}

fn next_pending_dialog_id() -> Result<PendingDialogId, CefError> {
    NEXT_PENDING_DIALOG_ID
        .try_update(Ordering::Relaxed, Ordering::Relaxed, |next| {
            next.checked_add(1)
        })
        .map(PendingDialogId)
        .map_err(|_| CefError::Native("page dialog ID space exhausted".into()))
}

unsafe extern "C" fn on_jsdialog(
    self_: *mut cef150::_cef_jsdialog_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    origin_url: *const cef150::cef_string_t,
    dialog_type: cef150::cef_jsdialog_type_t,
    message_text: *const cef150::cef_string_t,
    default_prompt_text: *const cef150::cef_string_t,
    callback: *mut cef150::_cef_jsdialog_callback_t,
    suppress_message: *mut i32,
) -> i32 {
    if !suppress_message.is_null() {
        unsafe { *suppress_message = 0 };
    }
    let Some(callback) = OwnedCef::new(callback) else {
        if !suppress_message.is_null() {
            unsafe { *suppress_message = 1 };
        }
        return 0;
    };
    let Some(owner) = (unsafe { self_.cast::<JsDialogObject>().as_ref() }) else {
        if !suppress_message.is_null() {
            unsafe { *suppress_message = 1 };
        }
        return 0;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        if !suppress_message.is_null() {
            unsafe { *suppress_message = 1 };
        }
        return 0;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        if !suppress_message.is_null() {
            unsafe { *suppress_message = 1 };
        }
        return 0;
    };
    let kind = match dialog_type {
        cef150::cef_jsdialog_type_t_JSDIALOGTYPE_ALERT => PageDialogKind::Alert,
        cef150::cef_jsdialog_type_t_JSDIALOGTYPE_CONFIRM => PageDialogKind::Confirm,
        cef150::cef_jsdialog_type_t_JSDIALOGTYPE_PROMPT => PageDialogKind::Prompt,
        _ => {
            if !suppress_message.is_null() {
                unsafe { *suppress_message = 1 };
            }
            eprintln!("crab-cef: unsupported JS dialog type browser_id={}", id.0);
            return 0;
        }
    };
    let dialog_id = match next_pending_dialog_id() {
        Ok(dialog_id) => dialog_id,
        Err(error) => {
            if !suppress_message.is_null() {
                unsafe { *suppress_message = 1 };
            }
            eprintln!(
                "crab-cef: page dialog rejected browser_id={} error={error}",
                id.0
            );
            return 0;
        }
    };
    owner.shared.dialogs.insert(PendingDialogRecord {
        projection: PendingPageDialog {
            id: dialog_id,
            browser_id: id,
            kind,
            origin: utf16_from_cef(origin_url),
            message: utf16_from_cef(message_text),
            default_prompt_text: utf16_from_cef(default_prompt_text),
        },
        callback: PendingJsDialogCallback::take_owned(callback),
    });
    eprintln!(
        "crab-cef: page dialog pending dialog_id={} browser_id={} kind={kind:?}",
        dialog_id.0, id.0
    );
    owner.shared.wake();
    1
}

unsafe extern "C" fn on_before_unload_dialog(
    self_: *mut cef150::_cef_jsdialog_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
    message_text: *const cef150::cef_string_t,
    is_reload: i32,
    callback: *mut cef150::_cef_jsdialog_callback_t,
) -> i32 {
    let Some(callback) = OwnedCef::new(callback) else {
        return 0;
    };
    let Some(owner) = (unsafe { self_.cast::<JsDialogObject>().as_ref() }) else {
        PendingJsDialogCallback::take_owned(callback).continue_with(false, None);
        return 1;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        PendingJsDialogCallback::take_owned(callback).continue_with(false, None);
        return 1;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        PendingJsDialogCallback::take_owned(callback).continue_with(false, None);
        return 1;
    };
    let origin = unsafe { browser_url_from_shared(&owner.shared, browser.as_ptr()) };
    let kind = PageDialogKind::BeforeUnload {
        is_reload: is_reload != 0,
    };
    let dialog_id = match next_pending_dialog_id() {
        Ok(dialog_id) => dialog_id,
        Err(error) => {
            // If the projection cannot be created, fail closed by keeping the
            // current page instead of falling through to CEF's native modal.
            owner.shared.clear_close_request(id, true);
            PendingJsDialogCallback::take_owned(callback).continue_with(false, None);
            eprintln!(
                "crab-cef: before-unload dialog rejected browser_id={} error={error}",
                id.0
            );
            return 1;
        }
    };
    owner.shared.dialogs.insert(PendingDialogRecord {
        projection: PendingPageDialog {
            id: dialog_id,
            browser_id: id,
            kind,
            origin,
            message: utf16_from_cef(message_text),
            default_prompt_text: String::new(),
        },
        callback: PendingJsDialogCallback::take_owned(callback),
    });
    eprintln!(
        "crab-cef: page dialog pending dialog_id={} browser_id={} kind=before_unload",
        dialog_id.0, id.0
    );
    owner.shared.wake();
    1
}

unsafe extern "C" fn on_reset_dialog_state(
    self_: *mut cef150::_cef_jsdialog_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
) {
    let Some(owner) = (unsafe { self_.cast::<JsDialogObject>().as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    cancel_pending_dialogs(&owner.shared, id, true);
}

unsafe extern "C" fn on_dialog_closed(
    self_: *mut cef150::_cef_jsdialog_handler_t,
    browser_ptr: *mut cef150::cef_browser_t,
) {
    let Some(owner) = (unsafe { self_.cast::<JsDialogObject>().as_ref() }) else {
        return;
    };
    let Some(browser) = OwnedCef::new(browser_ptr) else {
        return;
    };
    let Some(id) = browser_id(browser.as_ptr()) else {
        return;
    };
    cancel_pending_dialogs(&owner.shared, id, true);
}

fn cancel_pending_dialogs(shared: &RuntimeShared, browser_id: BrowserId, notify_close: bool) {
    let records = shared.dialogs.cancel_browser(browser_id);
    if records.is_empty() {
        return;
    }
    let had_before_unload = records
        .iter()
        .any(|record| matches!(record.projection.kind, PageDialogKind::BeforeUnload { .. }));
    if had_before_unload {
        shared.clear_close_request(browser_id, notify_close);
    }
    eprintln!(
        "crab-cef: page dialogs cancelled browser_id={} count={} before_unload={}",
        browser_id.0,
        records.len(),
        had_before_unload
    );
    drop(records); // Release retained callback refs outside the registry lock.
    shared.wake();
}

fn invalidate_dialogs_for_navigation(shared: &RuntimeShared, browser_id: BrowserId) {
    let records = shared.dialogs.cancel_non_before_unload(browser_id);
    if records.is_empty() {
        return;
    }
    eprintln!(
        "crab-cef: page dialogs invalidated for navigation browser_id={} count={}",
        browser_id.0,
        records.len()
    );
    drop(records); // Reset/navigation owns cancellation; do not invoke stale callbacks.
    shared.wake();
}

impl Drop for PendingJsDialogCallback {
    fn drop(&mut self) {
        unsafe { release_base(self.0.as_ptr().cast()) };
    }
}

struct OwnedCef<T> {
    pointer: NonNull<T>,
}

impl<T> OwnedCef<T> {
    fn new(pointer: *mut T) -> Option<Self> {
        NonNull::new(pointer).map(|pointer| Self { pointer })
    }

    fn as_ptr(&self) -> *mut T {
        self.pointer.as_ptr()
    }

    fn as_ref(&self) -> &T {
        unsafe { self.pointer.as_ref() }
    }
}

impl<T> Drop for OwnedCef<T> {
    fn drop(&mut self) {
        unsafe { release_base(self.pointer.as_ptr().cast()) };
    }
}

struct RuntimeCore {
    _framework: crate::LoadedFramework,
    api: CefApi,
    shared: Arc<RuntimeShared>,
    application: NonNull<cef150::cef_app_t>,
    console_buffers: Arc<Mutex<HashMap<BrowserId, ConsoleBuffer>>>,
    host_windows: HashMap<HostWindowId, HostWindowAttachment>,
    browsers: HashMap<BrowserId, BrowserNative>,
    browser_host_windows: HashMap<BrowserId, HostWindowId>,
    profile_contexts: BTreeMap<ProfileId, ProfileContext>,
    profile_storage_modes: BTreeMap<ProfileId, ProfileStorage>,
    browser_profiles: HashMap<BrowserId, ProfileSpec>,
    profile_cache_root: PathBuf,
    initialized: bool,
}

struct HostWindowAttachment {
    parent_view: Retained<NSView>,
    accessibility_bridge: crate::macos_accessibility::AccessibilityBridge,
    native_window_close_guard: crate::macos_application::NativeWindowCloseGuard,
    host_window_number: isize,
}

struct ProfileContext {
    spec: ProfileSpec,
    context: OwnedCef<cef150::_cef_request_context_t>,
    _handler: OwnedCef<cef150::_cef_request_context_handler_t>,
    readiness: Arc<ProfileContextReadiness>,
    _persistent_path: Option<PathBuf>,
    cache_path_verified: bool,
    identity_verified: bool,
    active_browser_seen: bool,
}

type SandboxInitializeFn = unsafe extern "C" fn(i32, *mut *mut core::ffi::c_char) -> *mut c_void;
type SandboxDestroyFn = unsafe extern "C" fn(*mut c_void);

struct SandboxContext {
    _library: libloading::Library,
    context: *mut c_void,
    destroy: SandboxDestroyFn,
}

impl SandboxContext {
    unsafe fn load(framework: &Path, args: &MainArgs) -> Result<Self, CefError> {
        let library_path = framework.join("Libraries/libcef_sandbox.dylib");
        if !library_path.is_file() {
            return Err(CefError::InvalidPath(library_path));
        }
        // Load the helper before CEF itself, as required by CEF's macOS sandbox API.
        let library = unsafe { libloading::Library::new(&library_path) }
            .map_err(|error| CefError::Native(format!("load CEF sandbox library: {error}")))?;
        let initialize: SandboxInitializeFn = unsafe {
            *library
                .get(b"cef_sandbox_initialize\0")
                .map_err(|_| CefError::MissingSymbol("cef_sandbox_initialize"))?
        };
        let destroy: SandboxDestroyFn = unsafe {
            *library
                .get(b"cef_sandbox_destroy\0")
                .map_err(|_| CefError::MissingSymbol("cef_sandbox_destroy"))?
        };
        let context = unsafe { initialize(args.raw.argc, args.raw.argv) };
        if context.is_null() {
            return Err(CefError::Native(
                "cef_sandbox_initialize returned null".into(),
            ));
        }
        Ok(Self {
            _library: library,
            context,
            destroy,
        })
    }

    fn destroy(&mut self) {
        if !self.context.is_null() {
            unsafe { (self.destroy)(self.context) };
            self.context = std::ptr::null_mut();
        }
    }
}

impl Drop for SandboxContext {
    fn drop(&mut self) {
        self.destroy();
    }
}

struct MainArgs {
    _arguments: Vec<CString>,
    _pointers: Vec<*mut core::ffi::c_char>,
    raw: cef150::cef_main_args_t,
}

impl MainArgs {
    fn from_os(args: &[std::ffi::OsString]) -> Result<Self, CefError> {
        let mut arguments = Vec::with_capacity(args.len());
        for arg in args {
            arguments.push(
                CString::new(arg.as_os_str().as_bytes())
                    .map_err(|_| CefError::Native("process argument contains NUL".into()))?,
            );
        }
        let mut pointers = arguments
            .iter()
            .map(|arg| arg.as_ptr() as *mut core::ffi::c_char)
            .collect::<Vec<_>>();
        let argc = i32::try_from(pointers.len())
            .map_err(|_| CefError::Native("too many process arguments".into()))?;
        let raw = cef150::cef_main_args_t {
            argc,
            argv: pointers.as_mut_ptr(),
        };
        Ok(Self {
            _arguments: arguments,
            _pointers: pointers,
            raw,
        })
    }

    fn raw(&self) -> &cef150::cef_main_args_t {
        &self.raw
    }
}

fn apply_safe_storage_policy(
    args: &[std::ffi::OsString],
    policy: SafeStoragePolicy,
) -> Vec<std::ffi::OsString> {
    let mut result = args.to_vec();
    if policy == SafeStoragePolicy::DisposableMockKeychain
        && !result.iter().any(|arg| arg == "--use-mock-keychain")
    {
        result.push("--use-mock-keychain".into());
    }
    result
}

fn apply_fake_media_policy(args: &[std::ffi::OsString], enabled: bool) -> Vec<std::ffi::OsString> {
    let mut result = args.to_vec();
    if enabled
        && !result
            .iter()
            .any(|arg| arg == "--use-fake-device-for-media-stream")
    {
        result.push("--use-fake-device-for-media-stream".into());
    }
    result
}

struct Utf16(Vec<u16>);

impl Utf16 {
    fn new(value: &str) -> Self {
        Self(value.encode_utf16().collect())
    }

    fn raw(&mut self) -> cef150::cef_string_t {
        cef150::cef_string_t {
            str_: self.0.as_mut_ptr(),
            length: self.0.len(),
            dtor: None,
        }
    }
}

fn utf16_from_cef(value: *const cef150::cef_string_t) -> String {
    if value.is_null() {
        return String::new();
    }
    // SAFETY: CEF callbacks provide a live cef_string_t for the callback duration.
    let value = unsafe { &*value };
    if value.str_.is_null() || value.length == 0 {
        return String::new();
    }
    // SAFETY: CEF's string contract gives a valid UTF-16 allocation of `length` code units.
    let slice = unsafe { std::slice::from_raw_parts(value.str_, value.length) };
    String::from_utf16_lossy(slice)
}

unsafe fn read_userfree_string(
    free_string: CefStringUserFreeFn,
    value: cef150::cef_string_userfree_t,
) -> String {
    if value.is_null() {
        return String::new();
    }
    let result = utf16_from_cef(value);
    // SAFETY: CEF returned an allocated userfree string and the matching CEF
    // release function was resolved from the same loaded framework.
    unsafe { free_string(value) };
    result
}

unsafe fn read_userfree_string_bounded(
    free_string: CefStringUserFreeFn,
    value: cef150::cef_string_userfree_t,
    max_units: usize,
) -> String {
    if value.is_null() {
        return String::new();
    }
    let result = bounded_cef_string(value, max_units);
    unsafe { free_string(value) };
    result
}

fn native_frame(parent: &NSView, rect: Rect) -> NSRect {
    let bounds = parent.bounds();
    let (x, y) = appkit_origin(
        (
            bounds.origin.x,
            bounds.origin.y,
            bounds.size.width,
            bounds.size.height,
        ),
        parent.isFlipped(),
        (rect.x, rect.y, rect.width, rect.height),
    );
    NSRect::new(NSPoint::new(x, y), NSSize::new(rect.width, rect.height))
}

fn appkit_origin(
    bounds: (f64, f64, f64, f64),
    parent_is_flipped: bool,
    rect: (f64, f64, f64, f64),
) -> (f64, f64) {
    let (bounds_x, bounds_y, _bounds_width, bounds_height) = bounds;
    let (x, y, _width, height) = rect;
    let native_y = if parent_is_flipped {
        bounds_y + y
    } else {
        bounds_y + bounds_height - y - height
    };
    (bounds_x + x, native_y)
}

fn cef_rect(parent: &NSView, rect: Rect) -> cef150::cef_rect_t {
    let frame = native_frame(parent, rect);
    cef150::cef_rect_t {
        x: frame.origin.x.round() as i32,
        y: frame.origin.y.round() as i32,
        width: frame.size.width.round().max(1.0) as i32,
        height: frame.size.height.round().max(1.0) as i32,
    }
}

fn main_thread() -> Result<MainThreadMarker, CefError> {
    MainThreadMarker::new().ok_or(CefError::WrongThread)
}

unsafe fn resolve<T: Copy>(
    framework: &crate::LoadedFramework,
    name: &'static [u8],
    display_name: &'static str,
) -> Result<T, CefError> {
    unsafe { framework.get_symbol(name) }.map_err(|_| CefError::MissingSymbol(display_name))
}

unsafe fn resolve_api(framework: &crate::LoadedFramework) -> Result<CefApi, CefError> {
    Ok(CefApi {
        initialize: unsafe { resolve(framework, b"cef_initialize\0", "cef_initialize")? },
        shutdown: unsafe { resolve(framework, b"cef_shutdown\0", "cef_shutdown")? },
        do_message_loop_work: unsafe {
            resolve(
                framework,
                b"cef_do_message_loop_work\0",
                "cef_do_message_loop_work",
            )?
        },
        create_browser_sync: unsafe {
            resolve(
                framework,
                b"cef_browser_host_create_browser_sync\0",
                "cef_browser_host_create_browser_sync",
            )?
        },
        create_request_context: unsafe {
            resolve(
                framework,
                b"cef_request_context_create_context\0",
                "cef_request_context_create_context",
            )?
        },
        free_userfree_string: unsafe {
            resolve(
                framework,
                b"cef_string_userfree_utf16_free\0",
                "cef_string_userfree_utf16_free",
            )?
        },
        string_list_alloc: unsafe {
            resolve(
                framework,
                b"cef_string_list_alloc\0",
                "cef_string_list_alloc",
            )?
        },
        string_list_size: unsafe {
            resolve(framework, b"cef_string_list_size\0", "cef_string_list_size")?
        },
        string_list_value: unsafe {
            resolve(
                framework,
                b"cef_string_list_value\0",
                "cef_string_list_value",
            )?
        },
        string_list_append: unsafe {
            resolve(
                framework,
                b"cef_string_list_append\0",
                "cef_string_list_append",
            )?
        },
        string_list_free: unsafe {
            resolve(framework, b"cef_string_list_free\0", "cef_string_list_free")?
        },
    })
}

fn validate_paths(paths: &CefPaths) -> Result<(), CefError> {
    if !paths.framework.is_absolute() || !paths.framework.is_dir() {
        return Err(CefError::InvalidPath(paths.framework.clone()));
    }
    if !paths.helper.is_absolute() || !paths.helper.is_file() {
        return Err(CefError::InvalidPath(paths.helper.clone()));
    }
    if !paths.resources.is_absolute() || !paths.resources.is_dir() {
        return Err(CefError::InvalidPath(paths.resources.clone()));
    }
    if !paths.cache.is_absolute() {
        return Err(CefError::InvalidPath(paths.cache.clone()));
    }
    Ok(())
}

fn main_bundle_path(helper: &Path) -> Option<PathBuf> {
    // Expected bundle layout: Contents/Frameworks/<Helper>.app/Contents/MacOS/<bin>.
    let helper_bundle = helper.parent()?.parent()?.parent()?;
    let frameworks = helper_bundle.parent()?;
    let contents = frameworks.parent()?;
    let main_bundle = contents.parent()?;
    (main_bundle.extension().and_then(|ext| ext.to_str()) == Some("app"))
        .then(|| main_bundle.to_path_buf())
}

fn request_close(
    shared: &RuntimeShared,
    id: BrowserId,
    browser: &BrowserNative,
) -> Result<(), CefError> {
    if shared.is_close_ready(id)
        || shared
            .snapshots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&id)
            .is_some_and(|snapshot| snapshot.closed)
    {
        return Ok(());
    }
    if !shared.begin_close_request(id) {
        return Ok(());
    }
    shared.auth_challenges.set_closing(id, true);
    cancel_auth_for_browser(shared, id, "close_request");
    let browser_ref = browser.cef_browser.as_ref();
    let host = browser_ref
        .get_host
        .map(|get_host| unsafe { get_host(browser.cef_browser.as_ptr()) })
        .and_then(NonNull::new)
        .ok_or_else(|| {
            shared.clear_close_request(id, false);
            CefError::BrowserCreationFailed
        })?;
    let Some(close) = (unsafe { host.as_ref() }).close_browser else {
        shared.clear_close_request(id, false);
        unsafe { release_base(&mut (*host.as_ptr()).base) };
        return Err(CefError::BrowserCreationFailed);
    };
    cancel_page_text_for_browser(shared, id, CefError::PageTextCancelled);
    unsafe { close(host.as_ptr(), 0) };
    unsafe { release_base(&mut (*host.as_ptr()).base) };
    Ok(())
}

fn release_closed_browsers(core: &mut RuntimeCore) {
    let closed = core
        .shared
        .snapshots
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .iter()
        .filter_map(|(id, state)| state.closed.then_some(*id))
        .collect::<Vec<_>>();
    for id in closed {
        core.browsers.remove(&id);
        core.browser_host_windows.remove(&id);
        core.shared.forget_ax(id);
    }
    retire_unused_in_memory_profiles(core);
}

fn host_window_has_browsers(
    browser_host_windows: &HashMap<BrowserId, HostWindowId>,
    window: HostWindowId,
) -> bool {
    browser_host_windows.values().any(|owner| *owner == window)
}

fn browser_host_window(
    browser_host_windows: &HashMap<BrowserId, HostWindowId>,
    browser: BrowserId,
) -> Result<HostWindowId, CefError> {
    browser_host_windows
        .get(&browser)
        .copied()
        .ok_or(CefError::UnknownBrowser(browser))
}

/// Resolve a windowless browser's host and reject a windowed browser.
///
/// Windowless browsers have no native view and no host-window entry, so every
/// input and resize call checks the off-screen marker first instead of failing
/// later with a misleading native-view error.
fn osr_browser_host(
    core: &RuntimeCore,
    browser: BrowserId,
) -> Result<OwnedCef<cef150::_cef_browser_host_t>, CefError> {
    let native = core
        .browsers
        .get(&browser)
        .ok_or(CefError::UnknownBrowser(browser))?;
    if !core.shared.is_osr_browser(browser) {
        return Err(CefError::Native(format!(
            "browser {} is windowed, not an off-screen browser",
            browser.0
        )));
    }
    native
        .cef_browser
        .as_ref()
        .get_host
        .map(|get_host| unsafe { get_host(native.cef_browser.as_ptr()) })
        .and_then(OwnedCef::new)
        .ok_or(CefError::UnknownBrowser(browser))
}

/// Send one wheel input to a windowless browser.
///
/// Shared by the Rune pane's `WheelEvent` path and the agent `scroll` path so a
/// wheel is delivered the same way to both: view DIP, Blink's sign, one event.
fn send_osr_wheel(
    core: &RuntimeCore,
    browser: BrowserId,
    event: OsrMouseEvent,
    delta_x: i32,
    delta_y: i32,
) -> Result<(), CefError> {
    let host = osr_browser_host(core, browser)?;
    let Some(send) = host.as_ref().send_mouse_wheel_event else {
        return Err(CefError::Native(
            "CEF windowless wheel API is unavailable".into(),
        ));
    };
    let event = cef_mouse_event(event);
    unsafe { send(host.as_ptr(), &event, delta_x, delta_y) };
    Ok(())
}

/// Map a view-DIP mouse event onto CEF's fixed-width mouse struct.
fn cef_mouse_event(event: OsrMouseEvent) -> cef150::cef_mouse_event_t {
    cef150::cef_mouse_event_t {
        x: event.x,
        y: event.y,
        modifiers: event.modifiers,
    }
}

/// Map a key input onto `cef_key_event_t`.
///
/// `KEYEVENT_CHAR` is the event that inserts text; a raw key down carries the
/// key identity and modifiers. `character` is set on both so a non-ASCII key
/// with no Windows virtual-key code is still a valid event.
fn cef_key_event(event: OsrKeyEvent, phase: OsrKeyPhase) -> cef150::cef_key_event_t {
    let type_ = match phase {
        OsrKeyPhase::Down => cef150::cef_key_event_type_t_KEYEVENT_RAWKEYDOWN,
        OsrKeyPhase::Up => cef150::cef_key_event_type_t_KEYEVENT_KEYUP,
        OsrKeyPhase::Char => cef150::cef_key_event_type_t_KEYEVENT_CHAR,
    };
    cef150::cef_key_event_t {
        size: core::mem::size_of::<cef150::cef_key_event_t>(),
        type_,
        modifiers: event.modifiers,
        windows_key_code: event.windows_key_code,
        native_key_code: event.native_key_code,
        is_system_key: i32::from(event.is_system_key),
        character: event.character,
        unmodified_character: event.character,
        focus_on_editable_field: i32::from(event.focus_on_editable_field),
    }
}

fn retire_unused_in_memory_profiles(core: &mut RuntimeCore) {
    let unused = core
        .profile_contexts
        .iter()
        .filter_map(|(profile_id, context)| {
            let has_live_browser = core.browser_profiles.iter().any(|(browser_id, profile)| {
                profile.id == *profile_id && core.browsers.contains_key(browser_id)
            });
            should_retire_profile_context(
                context.spec.storage,
                context.active_browser_seen,
                has_live_browser,
            )
            .then_some(profile_id.clone())
        })
        .collect::<Vec<_>>();
    for id in unused {
        if core.profile_contexts.remove(&id).is_some() {
            core.browser_profiles.retain(|_, profile| profile.id != id);
            eprintln!(
                "crab-cef: in-memory profile context retired profile_id={}",
                id.as_str()
            );
        }
    }
}

fn should_retire_profile_context(
    storage: ProfileStorage,
    active_browser_seen: bool,
    has_live_browser: bool,
) -> bool {
    storage == ProfileStorage::InMemory && active_browser_seen && !has_live_browser
}

fn ensure_profile_context<'a>(
    core: &'a mut RuntimeCore,
    spec: &ProfileSpec,
) -> Result<&'a ProfileContext, CefError> {
    register_profile_storage_mode(&mut core.profile_storage_modes, &spec.id, spec.storage)?;
    if core.profile_contexts.contains_key(&spec.id) {
        let (existing_storage, ready, cache_path_verified, identity_verified) = core
            .profile_contexts
            .get(&spec.id)
            .map(|existing| {
                (
                    existing.spec.storage,
                    existing.readiness.ready.load(Ordering::Acquire),
                    existing.cache_path_verified,
                    existing.identity_verified,
                )
            })
            .expect("profile context presence checked");
        validate_profile_storage(&spec.id, existing_storage, spec.storage)?;
        if !ready {
            return Err(CefError::ProfileContextNotReady(spec.id.clone()));
        }
        if !identity_verified {
            verify_profile_context_identity(core, &spec.id)?;
        }
        if !cache_path_verified {
            verify_profile_cache_path(core, &spec.id)?;
        }
        return Ok(core
            .profile_contexts
            .get(&spec.id)
            .expect("profile context presence checked"));
    }

    let persistent_path = match spec.storage {
        ProfileStorage::Persistent => Some(
            crate::profiles::persistent_cache_path(&core.profile_cache_root, spec.id.as_str())
                .map_err(|error| CefError::ProfileStorage(error.to_string()))?,
        ),
        ProfileStorage::InMemory => None,
    };
    let mut settings = cef150::_cef_request_context_settings_t::default();
    settings.size = core::mem::size_of::<cef150::_cef_request_context_settings_t>();
    let mut path_string = persistent_path
        .as_ref()
        .map(|path| Utf16::new(&path.to_string_lossy()));
    if let Some(path) = path_string.as_mut() {
        settings.cache_path = path.raw();
    }

    let (handler_ptr, readiness) = new_profile_context_handler(core.shared.clone());
    let handler = OwnedCef::new(handler_ptr)
        .ok_or_else(|| CefError::Native("allocate request-context handler failed".into()))?;
    let context_ptr = unsafe { (core.api.create_request_context)(&settings, handler.as_ptr()) };
    let context = OwnedCef::new(context_ptr)
        .ok_or_else(|| CefError::ProfileContextCreationFailed(spec.id.clone()))?;
    core.profile_contexts.insert(
        spec.id.clone(),
        ProfileContext {
            spec: spec.clone(),
            context,
            _handler: handler,
            readiness,
            _persistent_path: persistent_path,
            cache_path_verified: false,
            identity_verified: false,
            active_browser_seen: false,
        },
    );
    let ready = core
        .profile_contexts
        .get(&spec.id)
        .expect("inserted profile context")
        .readiness
        .ready
        .load(Ordering::Acquire);
    if !ready {
        return Err(CefError::ProfileContextNotReady(spec.id.clone()));
    }
    verify_profile_context_identity(core, &spec.id)?;
    verify_profile_cache_path(core, &spec.id)?;
    Ok(core
        .profile_contexts
        .get(&spec.id)
        .expect("inserted profile context"))
}

fn verify_profile_context_identity(core: &mut RuntimeCore, id: &ProfileId) -> Result<(), CefError> {
    let (context_ptr, is_global) = {
        let profile = core
            .profile_contexts
            .get(id)
            .ok_or_else(|| CefError::ProfileContextCreationFailed(id.clone()))?;
        let context = profile.context.as_ref();
        let is_global = context
            .is_global
            .ok_or_else(|| CefError::ProfileContextCreationFailed(id.clone()))?;
        let is_global = unsafe { is_global(profile.context.as_ptr()) } != 0;
        (profile.context.as_ptr(), is_global)
    };
    if is_global {
        return Err(CefError::ProfileStorage(
            "named profile resolved to CEF's global request context".into(),
        ));
    }
    for (other_id, other_profile) in &core.profile_contexts {
        if other_id == id || !other_profile.readiness.ready.load(Ordering::Acquire) {
            continue;
        }
        let Some(is_same) = other_profile.context.as_ref().is_same else {
            return Err(CefError::ProfileContextCreationFailed(id.clone()));
        };
        // `is_same` receives its `other` argument as a transferred CEF ref.
        unsafe { app_add_child_ref(&mut (*other_profile.context.as_ptr()).base.base) };
        if unsafe { is_same(context_ptr, other_profile.context.as_ptr()) } != 0 {
            return Err(CefError::ProfileStorage(format!(
                "profile {} shares a CEF request context with {}",
                id.as_str(),
                other_id.as_str()
            )));
        }
    }
    core.profile_contexts
        .get_mut(id)
        .ok_or_else(|| CefError::ProfileContextCreationFailed(id.clone()))?
        .identity_verified = true;
    eprintln!(
        "crab-cef: profile context identity verified profile_id={}",
        id.as_str()
    );
    Ok(())
}

fn verify_profile_cache_path(core: &mut RuntimeCore, id: &ProfileId) -> Result<(), CefError> {
    let profile = core
        .profile_contexts
        .get_mut(id)
        .ok_or_else(|| CefError::ProfileContextCreationFailed(id.clone()))?;
    // CEF GetCachePath echoes configuration, including after an internal OTR
    // fallback. Direct-child validation and live restart tests prove more than this getter.
    let get_cache_path = profile
        .context
        .as_ref()
        .get_cache_path
        .ok_or_else(|| CefError::ProfileContextCreationFailed(id.clone()))?;
    let reported = unsafe {
        read_userfree_string(
            core.shared.free_userfree_string,
            get_cache_path(profile.context.as_ptr()),
        )
    };
    let matches =
        crate::profiles::cache_path_matches(profile._persistent_path.as_deref(), &reported);
    if !matches {
        return Err(CefError::ProfileStorage(
            "CEF request context cache path did not match the requested profile storage".into(),
        ));
    }
    profile.cache_path_verified = true;
    eprintln!(
        "crab-cef: profile cache configuration verified profile_id={} storage={:?} direct_child={}",
        profile.spec.id.as_str(),
        profile.spec.storage,
        matches!(profile.spec.storage, ProfileStorage::Persistent)
    );
    Ok(())
}

fn validate_profile_storage(
    profile: &ProfileId,
    existing: ProfileStorage,
    requested: ProfileStorage,
) -> Result<(), CefError> {
    if existing == requested {
        Ok(())
    } else {
        Err(CefError::ProfileModeConflict {
            profile: profile.clone(),
            existing,
            requested,
        })
    }
}

fn register_profile_storage_mode(
    modes: &mut BTreeMap<ProfileId, ProfileStorage>,
    profile: &ProfileId,
    requested: ProfileStorage,
) -> Result<(), CefError> {
    if let Some(existing) = modes.get(profile).copied() {
        validate_profile_storage(profile, existing, requested)
    } else {
        modes.insert(profile.clone(), requested);
        Ok(())
    }
}

fn expected_detached_view(shared: &RuntimeShared, id: BrowserId, view_present: bool) -> bool {
    !view_present && shared.is_close_ready(id)
}

fn remove_host_window_attachment(
    window: HostWindowId,
    attachment: HostWindowAttachment,
) -> Result<(), CefError> {
    let HostWindowAttachment {
        parent_view,
        accessibility_bridge,
        native_window_close_guard,
        host_window_number,
    } = attachment;

    // Restore the window delegate before removing the root accessibility bridge.
    let close_result = native_window_close_guard
        .remove()
        .map_err(|error| CefError::Native(format!("remove native window close guard: {error}")));
    let accessibility_result = accessibility_bridge
        .remove()
        .map_err(|error| CefError::Native(format!("remove native accessibility bridge: {error}")));
    crate::macos_application::unregister_host_window_number(host_window_number);
    drop(parent_view);

    // Complete every cleanup step even when restoration detects an external
    // class/delegate change; report the first failure afterwards.
    close_result?;
    accessibility_result?;
    eprintln!("crab-cef: host window detached window_id={}", window.0);
    Ok(())
}

fn responder_is_within(view: &NSView, responder: &objc2::runtime::AnyObject) -> bool {
    let Some(responder_view) = responder.downcast_ref::<NSView>() else {
        return false;
    };
    std::ptr::eq(responder_view, view) || responder_view.isDescendantOf(view)
}

/// Complete CEF's embedded-window close after `do_close` has returned.
/// Removing and releasing the CEF-owned child view triggers WindowDestroyed;
/// the Rune top-level view and all browser owners remain alive until CEF sends
/// `on_before_close`.
fn detach_ready_browser_views(core: &mut RuntimeCore) {
    let ids = core.shared.close_ready_ids();
    for id in ids {
        // Windowless browsers own no AppKit view, so close readiness needs no
        // view detachment and must not report a missing view.
        if core.shared.is_osr_browser(id) {
            continue;
        }
        let host_window = core.browser_host_windows.get(&id).copied();
        let parent = host_window
            .and_then(|window| core.host_windows.get(&window))
            .map(|attachment| attachment.parent_view.clone());
        let bridge = host_window
            .and_then(|window| core.host_windows.get_mut(&window))
            .map(|attachment| &mut attachment.accessibility_bridge);
        let Some(browser) = core.browsers.get_mut(&id) else {
            continue;
        };
        let Some(view) = browser.view.take() else {
            eprintln!("crab-cef: close-view missing browser_id={}", id.0);
            continue;
        };
        if let Some(window) = view.window() {
            if let Some(responder) = window.firstResponder() {
                if responder_is_within(&view, &responder) {
                    let accepted = parent
                        .as_ref()
                        .is_some_and(|root| window.makeFirstResponder(Some(&**root)));
                    eprintln!(
                        "crab-cef: close-focus-root browser_id={} accepted={}",
                        id.0, accepted
                    );
                }
            }
        }
        if let Some(bridge) = bridge {
            if let Err(error) = bridge.unregister_host(&view) {
                eprintln!(
                    "crab-cef: accessibility host unregister failed browser_id={} error={error}",
                    id.0
                );
            }
        }
        view.removeFromSuperview();
        eprintln!("crab-cef: close-view detached browser_id={}", id.0);
        drop(view);
    }
}

/// Execute a CEF child process. `None` means this invocation is the browser
/// process and should continue to `CefRuntime::initialize`; `Some(code)` is the
/// helper's process exit status. This forwards the complete original argv.
pub unsafe fn run_helper_process(
    framework: &std::path::Path,
    argv: &[std::ffi::OsString],
) -> Result<Option<i32>, CefError> {
    if !argv
        .iter()
        .any(|argument| argument.to_string_lossy().starts_with("--type="))
    {
        return Ok(None);
    }
    let args = MainArgs::from_os(argv)?;
    let mut sandbox = unsafe { SandboxContext::load(framework, &args)? };
    let loaded = unsafe { crate::load_framework(framework)? };
    let process_type = argv
        .iter()
        .find_map(|arg| {
            arg.to_string_lossy()
                .strip_prefix("--type=")
                .map(str::to_owned)
        })
        .unwrap_or_else(|| "unknown".to_owned());
    eprintln!(
        "crab-cef: helper start pid={} process_type={}",
        std::process::id(),
        process_type
    );
    // Signature is generated from the pinned `cef_app_capi.h` declaration.
    let execute: CefExecuteProcessFn = unsafe {
        loaded
            .get_symbol(b"cef_execute_process\0")
            .map_err(|_| CefError::MissingSymbol("cef_execute_process"))?
    };
    // On macOS CEF sandbox context is established by the sandbox dylib before
    // loading libcef; the cef_execute_process sandbox parameter is Windows-only.
    let exit_code = unsafe { execute(args.raw(), std::ptr::null_mut(), std::ptr::null_mut()) };
    eprintln!(
        "crab-cef: helper exit pid={} process_type={} code={}",
        std::process::id(),
        process_type,
        exit_code
    );
    sandbox.destroy();
    Ok((exit_code >= 0).then_some(exit_code))
}

impl CefRuntime {
    /// Initialize CEF for this process. Must run on the main thread.
    ///
    /// CEF's application-level windowless rendering capability is always on:
    /// every connection-owned agent tab is windowless, so the capability must
    /// not depend on a launch flag. The setting does not change how existing
    /// browsers are created — a browser still opts in per browser via
    /// [`Self::create_windowless_browser`], and windowed browsing is unchanged.
    pub fn initialize(paths: CefPaths) -> Result<Self, CefError> {
        let mtm = main_thread()?;
        validate_paths(&paths)?;
        std::fs::create_dir_all(paths.cache.join("Default"))
            .map_err(|error| CefError::Native(format!("create isolated CEF cache: {error}")))?;
        let app_contract = crate::macos_application::install_cef_application()
            .map_err(|error| CefError::Native(error.to_string()))?;

        let process_args = std::env::args_os().collect::<Vec<_>>();
        let cef_args = apply_fake_media_policy(
            &apply_safe_storage_policy(&process_args, paths.safe_storage),
            std::env::var_os("CRAB_RUST_FAKE_MEDIA").is_some_and(|value| value == "1"),
        );
        eprintln!(
            "crab-cef: safe_storage={}",
            match paths.safe_storage {
                SafeStoragePolicy::SystemKeychain => "system_keychain",
                SafeStoragePolicy::DisposableMockKeychain => "disposable_mock_keychain",
            }
        );
        let args = MainArgs::from_os(&cef_args)?;
        let framework = unsafe { crate::load_framework(&paths.framework)? };
        eprintln!(
            "crab-cef: initialize api={} hash={} cef={:?} chromium={:?}",
            framework.report.api_version,
            framework.report.api_hash,
            framework.report.version.cef,
            framework.report.version.chromium
        );
        eprintln!(
            "crab-cef: application class={} cef_app_protocol={} handling_send_event={}",
            app_contract.class_name,
            app_contract.conforms_to_cef_app_protocol,
            app_contract.handling_send_event
        );
        let api = unsafe { resolve_api(&framework)? };
        let shared = Arc::new(RuntimeShared::new(
            api.free_userfree_string,
            Some(Instant::now()),
        ));
        shared.set_string_list_api(StringListApi {
            alloc: api.string_list_alloc,
            append: api.string_list_append,
            free: api.string_list_free,
        });
        let console_buffers = shared.console_buffers.clone();
        let download_root = paths
            .cache
            .parent()
            .unwrap_or(&paths.cache)
            .join("downloads");
        let (download_store, download_store_error) =
            match crate::downloads::DownloadStore::new(&download_root) {
                Ok(store) => (Some(store), None),
                Err(error) => (None, Some(error.to_string())),
            };
        *shared.downloads.lock().unwrap_or_else(|p| p.into_inner()) =
            Some(Arc::new(DownloadRuntimeState {
                store: download_store,
                ledger: Mutex::new(crate::downloads::DownloadLedger::new()),
                store_error: download_store_error,
            }));
        let application = NonNull::new(new_cef_app(shared.clone()))
            .ok_or_else(|| CefError::Native("allocate CEF application callbacks".into()))?;

        let helper = paths.helper.to_string_lossy().into_owned();
        let framework_path = paths.framework.to_string_lossy().into_owned();
        let main_bundle = main_bundle_path(&paths.helper)
            .map(|path| path.to_string_lossy().into_owned())
            .unwrap_or_default();
        let cache_root = paths.cache.to_string_lossy().into_owned();
        let cache_default = paths.cache.join("Default").to_string_lossy().into_owned();
        let resources = paths.resources.to_string_lossy().into_owned();
        let locales = paths.resources.join("locales");
        let locales = if locales.is_dir() {
            locales
        } else {
            paths.resources.clone()
        };
        let locales = locales.to_string_lossy().into_owned();
        let mut strings = [
            Utf16::new(&helper),
            Utf16::new(&framework_path),
            Utf16::new(&main_bundle),
            Utf16::new(&cache_default),
            Utf16::new(&cache_root),
            Utf16::new(&resources),
            Utf16::new(&locales),
        ];
        let raw_strings = strings.iter_mut().map(Utf16::raw).collect::<Vec<_>>();
        let mut settings = cef150::cef_settings_t::default();
        settings.size = core::mem::size_of::<cef150::cef_settings_t>();
        settings.browser_subprocess_path = raw_strings[0];
        settings.framework_dir_path = raw_strings[1];
        settings.main_bundle_path = raw_strings[2];
        settings.cache_path = raw_strings[3];
        settings.root_cache_path = raw_strings[4];
        settings.resources_dir_path = raw_strings[5];
        settings.locales_dir_path = raw_strings[6];
        settings.multi_threaded_message_loop = 0;
        settings.external_message_pump = 1;
        // Agent tabs are always windowless (R10 OSR-8a), so the capability is
        // unconditional; the person's windowed browsers are unaffected.
        settings.windowless_rendering_enabled = 1;

        // The C API consumes one transferred reference even when initialization
        // fails. Keep our original +1 for runtime teardown.
        unsafe { app_add_child_ref(&mut (*application.as_ptr()).base) };
        let initialized = unsafe {
            (api.initialize)(
                args.raw(),
                &settings,
                application.as_ptr(),
                std::ptr::null_mut(),
            )
        };
        drop(raw_strings);
        drop(strings);
        if initialized == 0 {
            unsafe {
                release_base(&mut (*application.as_ptr()).base);
            }
            let _ = mtm;
            return Err(CefError::InitializationFailed);
        }
        eprintln!("crab-cef: initialize complete");
        shared.schedule_work(0);
        let _ = mtm;
        Ok(Self {
            core: Some(RuntimeCore {
                _framework: framework,
                api,
                shared,
                application,
                console_buffers,
                host_windows: HashMap::new(),
                browsers: HashMap::new(),
                browser_host_windows: HashMap::new(),
                profile_contexts: BTreeMap::new(),
                profile_storage_modes: BTreeMap::new(),
                browser_profiles: HashMap::new(),
                profile_cache_root: paths.cache.clone(),
                initialized: true,
            }),
            _main_thread_only: std::marker::PhantomData,
        })
    }

    /// Retain the Rune root view. The pointer must be a live AppKit `NSView` on
    /// the main thread; this runtime keeps its own Objective-C retain.
    pub unsafe fn attach_parent(&mut self, view: NonNull<c_void>) -> Result<(), CefError> {
        unsafe { self.attach_parent_for(HostWindowId::PRIMARY, view) }
    }

    /// Retain and register one Rune root view for a native host window.
    ///
    /// # Safety
    /// `view` must point to a live AppKit `NSView` on the main thread.
    pub unsafe fn attach_parent_for(
        &mut self,
        window: HostWindowId,
        view: NonNull<c_void>,
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        if core.host_windows.contains_key(&window) {
            return Err(CefError::Native(format!(
                "Rune root NSView for host window {} is already attached",
                window.0
            )));
        }
        // SAFETY: caller guarantees this is a live AppKit NSView. Retain it so
        // CEF child views can outlive temporary winit borrows.
        let retained = unsafe { Retained::<NSView>::retain(view.as_ptr().cast()) }
            .ok_or(CefError::ParentViewUnavailable)?;
        let host_window = retained.window().ok_or(CefError::ParentViewUnavailable)?;
        let close_guard = crate::macos_application::NativeWindowCloseGuard::install_for_host(
            &host_window,
            window,
        )
        .map_err(|error| CefError::Native(format!("install native window close guard: {error}")))?;
        let accessibility_bridge =
            crate::macos_accessibility::AccessibilityBridge::install(&retained).map_err(
                |error| CefError::Native(format!("install native accessibility bridge: {error}")),
            )?;
        let host_window_number = host_window.windowNumber() as isize;
        crate::macos_application::register_host_window(window, host_window_number);
        core.host_windows.insert(
            window,
            HostWindowAttachment {
                parent_view: retained,
                accessibility_bridge,
                native_window_close_guard: close_guard,
                host_window_number,
            },
        );
        Ok(())
    }

    /// Detach one host window. Returns `ParentViewNotAttached` for an unknown
    /// ID and `HostWindowHasBrowsers` while any browser owned by it remains.
    ///
    /// After the last browser closes, cleanup restores the native close guard,
    /// removes the accessibility bridge, unregisters the AppKit window number,
    /// then releases the retained root `NSView`. All cleanup steps are attempted
    /// even if restoring an AppKit class/delegate reports an error; the
    /// attachment is removed regardless, and the first cleanup error is returned.
    pub fn detach_parent_for(&mut self, window: HostWindowId) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        if !core.host_windows.contains_key(&window) {
            return Err(CefError::ParentViewNotAttached);
        }
        if host_window_has_browsers(&core.browser_host_windows, window) {
            return Err(CefError::HostWindowHasBrowsers(window));
        }
        let attachment = core
            .host_windows
            .remove(&window)
            .expect("host window was checked above");
        remove_host_window_attachment(window, attachment)
    }

    pub fn create_browser(&mut self, bounds: Rect, url: &str) -> Result<BrowserId, CefError> {
        self.create_browser_in_profile(&ProfileSpec::default_profile(), bounds, url)
    }

    pub fn create_browser_in_profile(
        &mut self,
        profile: &ProfileSpec,
        bounds: Rect,
        url: &str,
    ) -> Result<BrowserId, CefError> {
        self.create_browser_in_window(HostWindowId::PRIMARY, profile, bounds, url)
    }

    /// Create a browser attached to the selected native host window.
    pub fn create_browser_in_window(
        &mut self,
        window: HostWindowId,
        profile: &ProfileSpec,
        bounds: Rect,
        url: &str,
    ) -> Result<BrowserId, CefError> {
        let _mtm = main_thread()?;
        if !bounds.is_valid() {
            return Err(CefError::InvalidRect);
        }
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        if !core.shared.context_ready.load(Ordering::Acquire) {
            return Err(CefError::ContextNotReady);
        }
        let request_context = ensure_profile_context(core, profile)?.context.as_ptr();
        core.profile_contexts
            .get_mut(&profile.id)
            .expect("profile context was just ensured")
            .active_browser_seen = true;
        let parent = core
            .host_windows
            .get(&window)
            .map(|attachment| &attachment.parent_view)
            .ok_or(CefError::ParentViewNotAttached)?;
        let mut window_info = cef150::cef_window_info_t::default();
        window_info.size = core::mem::size_of::<cef150::cef_window_info_t>();
        window_info.bounds = cef_rect(parent, bounds);
        window_info.parent_view = Retained::as_ptr(parent).cast_mut().cast();
        window_info.windowless_rendering_enabled = 0;
        window_info.hidden = 0;
        window_info.runtime_style = cef150::cef_runtime_style_t_CEF_RUNTIME_STYLE_ALLOY;
        let mut browser_settings = cef150::cef_browser_settings_t::default();
        browser_settings.size = core::mem::size_of::<cef150::cef_browser_settings_t>();
        let mut url = Utf16::new(url);
        let cef_url = url.raw();
        // One client per browser: the render handler CEF calls is the only way
        // an accessibility payload can name the page it describes. The C API
        // takes ownership of the client's initial reference for each browser
        // request, including a rejected one.
        let ax = Arc::new(AxTarget::default());
        let client = new_client(core.shared.clone(), ax.clone());
        // The C API owns this extra context reference for the browser request;
        // RuntimeCore keeps the profile's original +1 until shutdown.
        unsafe { app_add_child_ref(&mut (*request_context).base.base) };
        let raw_browser = unsafe {
            (core.api.create_browser_sync)(
                &window_info,
                client,
                &cef_url,
                &browser_settings,
                std::ptr::null_mut(),
                request_context.cast(),
            )
        };
        let browser = OwnedCef::new(raw_browser).ok_or(CefError::BrowserCreationFailed)?;
        let id = browser_id(browser.as_ptr()).ok_or(CefError::BrowserCreationFailed)?;
        let _ = ax.browser.set(id);
        core.shared.register_ax_target(id, ax);
        register_browser_profile(
            &core.shared,
            &core.console_buffers,
            &mut core.browser_profiles,
            id,
            profile,
        );
        core.browser_host_windows.insert(id, window);
        let host = browser
            .as_ref()
            .get_host
            .map(|get_host| unsafe { get_host(browser.as_ptr()) })
            .and_then(OwnedCef::new);
        let Some(host) = host else {
            core.browsers.insert(
                id,
                BrowserNative {
                    cef_browser: browser,
                    view: None,
                },
            );
            let _ = request_close(
                &core.shared,
                id,
                core.browsers.get(&id).expect("browser just inserted"),
            );
            return Err(CefError::BrowserCreationFailed);
        };
        let actual_context = host
            .as_ref()
            .get_request_context
            .map(|get_context| unsafe { get_context(host.as_ptr()) })
            .and_then(OwnedCef::new);
        let context_matches = actual_context
            .as_ref()
            .is_some_and(|actual| request_contexts_match(actual, request_context));
        drop(actual_context);
        if !context_matches {
            core.browsers.insert(
                id,
                BrowserNative {
                    cef_browser: browser,
                    view: None,
                },
            );
            let _ = request_close(
                &core.shared,
                id,
                core.browsers.get(&id).expect("browser just inserted"),
            );
            return Err(CefError::BrowserProfileMismatch(profile.id.clone()));
        }
        eprintln!(
            "crab-cef: profile context verified browser_id={} profile_id={} storage={:?} is_same=true",
            id.0,
            profile.id.as_str(),
            profile.storage
        );
        let window_handle = host
            .as_ref()
            .get_window_handle
            .map(|get_window_handle| unsafe { get_window_handle(host.as_ptr()) })
            .filter(|handle| !handle.is_null())
            .and_then(|handle| unsafe { Retained::<NSView>::retain(handle.cast()) });
        let Some(native_view) = window_handle else {
            drop(host);
            core.browsers.insert(
                id,
                BrowserNative {
                    cef_browser: browser,
                    view: None,
                },
            );
            let _ = request_close(
                &core.shared,
                id,
                core.browsers.get(&id).expect("browser just inserted"),
            );
            return Err(CefError::BrowserCreationFailed);
        };
        native_view.setFrame(native_frame(parent, bounds));
        native_view.setHidden(false);
        let Some(set_accessibility_state) = host.as_ref().set_accessibility_state else {
            core.shared.register_embedded_view(id);
            core.browsers.insert(
                id,
                BrowserNative {
                    cef_browser: browser,
                    view: Some(native_view),
                },
            );
            drop(host);
            let _ = request_close(
                &core.shared,
                id,
                core.browsers.get(&id).expect("browser just inserted"),
            );
            return Err(CefError::Native(
                "CEF browser host accessibility API is unavailable".into(),
            ));
        };
        unsafe { set_accessibility_state(host.as_ptr(), cef150::cef_state_t_STATE_ENABLED) };
        let register_result = core
            .host_windows
            .get_mut(&window)
            .map(|attachment| &mut attachment.accessibility_bridge)
            .ok_or_else(|| {
                CefError::Native("native host window was detached during creation".into())
            })
            .and_then(|bridge| {
                bridge.register_host(&native_view).map_err(|error| {
                    CefError::Native(format!("register CEF accessibility host: {error}"))
                })
            });
        if let Err(error) = register_result {
            if let Some(bridge) = core
                .host_windows
                .get_mut(&window)
                .map(|attachment| &mut attachment.accessibility_bridge)
            {
                let _ = bridge.unregister_host(&native_view);
            }
            core.shared.register_embedded_view(id);
            core.browsers.insert(
                id,
                BrowserNative {
                    cef_browser: browser,
                    view: Some(native_view),
                },
            );
            drop(host);
            let _ = request_close(
                &core.shared,
                id,
                core.browsers.get(&id).expect("browser just inserted"),
            );
            return Err(error);
        }
        core.shared.register_embedded_view(id);
        drop(host);
        let url = unsafe { browser_url_from_shared(&core.shared, browser.as_ptr()) };
        core.browsers.insert(
            id,
            BrowserNative {
                cef_browser: browser,
                view: Some(native_view),
            },
        );
        update_browser_snapshot(&core.shared, id, |state| {
            state.url = url;
            state.closed = false;
        });
        core.shared.schedule_work(0);
        Ok(id)
    }

    /// Create a windowless (off-screen) browser that paints into a frame slot
    /// instead of a native view.
    ///
    /// Unlike [`Self::create_browser_in_window`] this needs no [`HostWindowId`]
    /// and embeds nothing in AppKit, so the windowed path and its accessibility
    /// bridge are untouched. `viewport` supplies the logical size answered by
    /// `GetViewRect` and the device scale reported through `GetScreenInfo`;
    /// resulting BGRA frames are collected with [`Self::take_frame`].
    ///
    /// CEF must have been initialized with
    /// `cef_settings_t::windowless_rendering_enabled` set to 1. [`Self::initialize`]
    /// always sets it, because every connection-owned agent tab is windowless;
    /// this method marks one browser as windowless and does not change global
    /// settings.
    pub fn create_windowless_browser(
        &mut self,
        profile: &ProfileSpec,
        viewport: OsrViewport,
        url: &str,
    ) -> Result<BrowserId, CefError> {
        let _mtm = main_thread()?;
        viewport.validate()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        if !core.shared.context_ready.load(Ordering::Acquire) {
            return Err(CefError::ContextNotReady);
        }
        let request_context = ensure_profile_context(core, profile)?.context.as_ptr();
        core.profile_contexts
            .get_mut(&profile.id)
            .expect("profile context was just ensured")
            .active_browser_seen = true;
        let mut window_info = cef150::cef_window_info_t::default();
        window_info.size = core::mem::size_of::<cef150::cef_window_info_t>();
        let (x, y, width, height) = viewport.view_rect();
        window_info.bounds = cef150::cef_rect_t {
            x,
            y,
            width,
            height,
        };
        window_info.parent_view = std::ptr::null_mut();
        window_info.windowless_rendering_enabled = 1;
        window_info.hidden = 0;
        window_info.runtime_style = cef150::cef_runtime_style_t_CEF_RUNTIME_STYLE_ALLOY;
        let mut browser_settings = cef150::cef_browser_settings_t::default();
        browser_settings.size = core::mem::size_of::<cef150::cef_browser_settings_t>();
        browser_settings.windowless_frame_rate = 30;
        // Off-screen pages paint with a transparent canvas unless asked
        // otherwise. CEF only accepts an alpha of 0x0 or 0xFF; use opaque white
        // so a host that composites the frame gets the same page background a
        // windowed browser would show.
        browser_settings.background_color = 0xFFFF_FFFF;
        // `GetViewRect` may run inside `create_browser_sync`, before the browser
        // ID is known, so publish the viewport for unknown IDs first.
        core.shared.set_pending_osr_viewport(Some(viewport));
        let mut url = Utf16::new(url);
        let cef_url = url.raw();
        // One client per browser, so an accessibility payload can name its page;
        // the C API takes the client's initial reference for this request.
        let ax = Arc::new(AxTarget::default());
        let client = new_client(core.shared.clone(), ax.clone());
        // The C API owns this extra context reference for the browser request;
        // RuntimeCore keeps the profile's original +1 until shutdown.
        unsafe { app_add_child_ref(&mut (*request_context).base.base) };
        let raw_browser = unsafe {
            (core.api.create_browser_sync)(
                &window_info,
                client,
                &cef_url,
                &browser_settings,
                std::ptr::null_mut(),
                request_context.cast(),
            )
        };
        let Some(browser) = OwnedCef::new(raw_browser) else {
            core.shared.set_pending_osr_viewport(None);
            return Err(CefError::BrowserCreationFailed);
        };
        let Some(id) = browser_id(browser.as_ptr()) else {
            core.shared.set_pending_osr_viewport(None);
            return Err(CefError::BrowserCreationFailed);
        };
        let _ = ax.browser.set(id);
        core.shared.register_ax_target(id, ax);
        core.browsers.insert(
            id,
            BrowserNative {
                cef_browser: browser,
                view: None,
            },
        );
        register_browser_profile(
            &core.shared,
            &core.console_buffers,
            &mut core.browser_profiles,
            id,
            profile,
        );
        core.shared.register_osr_browser(id, viewport);
        let host = {
            let browser = core.browsers.get(&id).expect("browser just inserted");
            browser
                .cef_browser
                .as_ref()
                .get_host
                .map(|get_host| unsafe { get_host(browser.cef_browser.as_ptr()) })
                .and_then(OwnedCef::new)
        };
        let Some(host) = host else {
            let browser = core.browsers.get(&id).expect("browser just inserted");
            let _ = request_close(&core.shared, id, browser);
            return Err(CefError::BrowserCreationFailed);
        };
        let actual_context = host
            .as_ref()
            .get_request_context
            .map(|get_context| unsafe { get_context(host.as_ptr()) })
            .and_then(OwnedCef::new);
        let context_matches = actual_context
            .as_ref()
            .is_some_and(|actual| request_contexts_match(actual, request_context));
        drop(actual_context);
        if !context_matches {
            drop(host);
            let browser = core.browsers.get(&id).expect("browser just inserted");
            let _ = request_close(&core.shared, id, browser);
            return Err(CefError::BrowserProfileMismatch(profile.id.clone()));
        }
        drop(host);
        eprintln!(
            "crab-cef: windowless browser created id={} profile_id={} viewport={}x{}@{}",
            id.0,
            profile.id.as_str(),
            viewport.width,
            viewport.height,
            viewport.device_scale
        );
        let url = {
            let browser = core.browsers.get(&id).expect("browser just inserted");
            unsafe { browser_url_from_shared(&core.shared, browser.cef_browser.as_ptr()) }
        };
        update_browser_snapshot(&core.shared, id, |state| {
            state.url = url;
            state.closed = false;
        });
        core.shared.schedule_work(0);
        Ok(id)
    }

    /// Take the newest off-screen frame for `browser`, leaving the slot empty.
    ///
    /// Returns `None` before the first paint, for windowed browsers, and after
    /// a previous call took the frame. A stale frame is never queued behind a
    /// newer one: `OnPaint` overwrites the slot in place.
    pub fn take_frame(&mut self, browser: BrowserId) -> Option<OsrFrame> {
        self.core.as_ref()?.shared.take_osr_frame(browser)
    }

    /// The view rectangle a windowless browser paints at, in view DIP.
    ///
    /// This is the same space `GetViewRect` answers and the mouse methods take,
    /// so an OSR screenshot's CSS size and a `click_at` point can share it.
    /// `None` for a windowed browser or an unknown ID.
    pub fn osr_viewport(&self, browser: BrowserId) -> Option<crate::osr::OsrViewport> {
        self.core.as_ref()?.shared.osr_viewport(browser)
    }

    /// Arm the next file chooser in a windowless browser with an absolute path.
    ///
    /// The path is chosen by the app after validating the person's upload inbox;
    /// this layer only refuses a browser that is not windowless or one that
    /// already has an unanswered arm. CEF asks for the dialog handler at chooser
    /// time, so nothing is exposed until an arm exists.
    pub fn arm_osr_upload(&self, browser: BrowserId, path: PathBuf) -> Result<(), CefError> {
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        if !core.browsers.contains_key(&browser) {
            return Err(CefError::UnknownBrowser(browser));
        }
        core.shared.arm_osr_upload(browser, path)
    }

    /// Drop a windowless browser's arm and any unread chooser answer.
    pub fn disarm_osr_upload(&self, browser: BrowserId) {
        if let Some(core) = self.core.as_ref() {
            core.shared.disarm_osr_upload(browser);
        }
    }

    /// The answer from an armed chooser, or `None` while it is still open.
    pub fn osr_upload_outcome(&self, browser: BrowserId) -> Option<OsrUploadOutcome> {
        self.core.as_ref()?.shared.osr_upload_outcome(browser)
    }

    /// Resize a windowless browser's view and ask CEF to repaint it.
    ///
    /// `viewport.width`/`height` are view DIP and become the answer to
    /// `GetViewRect`; the device scale continues to size `OnPaint` only. The
    /// new viewport is stored before `WasResized`, because CEF can call
    /// `GetViewRect` synchronously from inside it. Repeating the current
    /// viewport is a no-op, so a layout pass may call this every frame.
    pub fn resize_osr(
        &mut self,
        browser: BrowserId,
        viewport: OsrViewport,
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        viewport.validate()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let host = osr_browser_host(core, browser)?;
        if core.shared.osr_viewport(browser) == Some(viewport) {
            return Ok(());
        }
        let previous = core.shared.set_osr_viewport(browser, viewport);
        if previous.is_some_and(|previous| previous.device_scale != viewport.device_scale) {
            // A screen-info change re-reads GetScreenInfo, which is where the
            // device scale lives; WasResized alone would keep the old paint
            // size on a window moved between displays.
            if let Some(notify) = host.as_ref().notify_screen_info_changed {
                unsafe { notify(host.as_ptr()) };
            }
        }
        if let Some(was_resized) = host.as_ref().was_resized {
            unsafe { was_resized(host.as_ptr()) };
        }
        Ok(())
    }

    /// Ask CEF to paint the windowless view on its next frame.
    ///
    /// Used when a Rune pane starts drawing again after a cover was removed:
    /// its last frame was dropped, and an idle page would otherwise stay blank
    /// until it painted for another reason.
    pub fn osr_invalidate(&mut self, browser: BrowserId) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let host = osr_browser_host(core, browser)?;
        let Some(invalidate) = host.as_ref().invalidate else {
            return Err(CefError::Native(
                "CEF windowless paint API is unavailable".into(),
            ));
        };
        unsafe { invalidate(host.as_ptr(), cef150::cef_paint_element_type_t_PET_VIEW) };
        Ok(())
    }

    /// Send a mouse move in view DIP. `mouse_leave` ends the page's hover state.
    pub fn osr_mouse_move(
        &mut self,
        browser: BrowserId,
        event: OsrMouseEvent,
        mouse_leave: bool,
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let host = osr_browser_host(core, browser)?;
        let Some(send) = host.as_ref().send_mouse_move_event else {
            return Err(CefError::Native(
                "CEF windowless mouse API is unavailable".into(),
            ));
        };
        let event = cef_mouse_event(event);
        unsafe { send(host.as_ptr(), &event, i32::from(mouse_leave)) };
        Ok(())
    }

    /// Send a mouse press (`mouse_up == false`) or release in view DIP.
    ///
    /// `click_count` follows AppKit's `clickCount`: 1 for a single click, 2 for
    /// the second press of a double click. A zero or negative count is a single
    /// click, which is what CEF and Blink expect.
    pub fn osr_mouse_click(
        &mut self,
        browser: BrowserId,
        event: OsrMouseEvent,
        button: OsrMouseButton,
        mouse_up: bool,
        click_count: i32,
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let host = osr_browser_host(core, browser)?;
        let Some(send) = host.as_ref().send_mouse_click_event else {
            return Err(CefError::Native(
                "CEF windowless mouse API is unavailable".into(),
            ));
        };
        let type_ = match button {
            OsrMouseButton::Left => cef150::cef_mouse_button_type_t_MBT_LEFT,
            OsrMouseButton::Middle => cef150::cef_mouse_button_type_t_MBT_MIDDLE,
            OsrMouseButton::Right => cef150::cef_mouse_button_type_t_MBT_RIGHT,
        };
        let event = cef_mouse_event(event);
        unsafe {
            send(
                host.as_ptr(),
                &event,
                type_,
                i32::from(mouse_up),
                click_count.max(1),
            )
        };
        Ok(())
    }

    /// Send a wheel event in view DIP with CEF's native wheel values.
    ///
    /// `SendMouseWheelEvent` follows the platform wheel sign, where positive
    /// moves content up and left. The agent `scroll` path converts a DOM/CSS
    /// delta with [`crate::osr::wheel_delta`]; the Rune pane passes its own
    /// deltas through unchanged.
    pub fn osr_mouse_wheel(
        &mut self,
        browser: BrowserId,
        event: OsrMouseEvent,
        delta_x: i32,
        delta_y: i32,
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        send_osr_wheel(core, browser, event, delta_x, delta_y)
    }

    /// Send one key input to a windowless browser.
    ///
    /// Typing is `Down` (raw key down) followed by `Char` and then `Up`; CEF
    /// documents `KEYEVENT_CHAR` as the event that inserts text. An event with
    /// neither a key code nor a character is rejected instead of being sent as
    /// a keyless no-op.
    pub fn osr_key(
        &mut self,
        browser: BrowserId,
        phase: OsrKeyPhase,
        event: OsrKeyEvent,
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        if event.is_empty() || (phase == OsrKeyPhase::Char && event.character == 0) {
            return Err(CefError::Native(
                "CEF key event has no key code or character".into(),
            ));
        }
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let host = osr_browser_host(core, browser)?;
        let Some(send) = host.as_ref().send_key_event else {
            return Err(CefError::Native(
                "CEF windowless key API is unavailable".into(),
            ));
        };
        let event = cef_key_event(event, phase);
        unsafe { send(host.as_ptr(), &event) };
        Ok(())
    }

    /// Set the IME composition (`ImeSetComposition`) on a windowless page.
    ///
    /// `text` and both selection offsets are UTF-16 code units, the unit
    /// `cef_string_t` and `cef_range_t` use: an astral scalar is two units, so
    /// `"😀"` with the caret after it is `(2, 2)`. The selection must lie
    /// inside the text and may not run backwards, or the call is refused before
    /// CEF sees it. No underlines are sent: they restyle marked text, which is
    /// not needed to prove or use the composition.
    ///
    /// The browser must be off-screen; a windowed browser has a native view and
    /// its own input method, so it is rejected rather than half-driven. CEF
    /// answers the next composition report with
    /// [`Self::osr_ime_range`], which is where the candidate window goes.
    pub fn osr_ime_set_composition(
        &mut self,
        browser: BrowserId,
        text: &str,
        selection_start: u32,
        selection_end: u32,
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let composition =
            crate::osr::OsrComposition::with_selection(text, selection_start, selection_end);
        composition
            .validate()
            .map_err(|error| CefError::Native(error.to_string()))?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let host = osr_browser_host(core, browser)?;
        let Some(set_composition) = host.as_ref().ime_set_composition else {
            return Err(CefError::Native(
                "CEF windowless IME API is unavailable".into(),
            ));
        };
        let mut text = Utf16::new(&composition.text);
        let mut text_raw = text.raw();
        let selection = cef150::cef_range_t {
            from: composition.selection.0,
            to: composition.selection.1,
        };
        // `UINT32_MAX..UINT32_MAX` is the "no replacement" sentinel CEF's own
        // OSR clients pass: a null pointer becomes `{0, 0}`, which is a valid
        // empty range and makes Blink treat the composition as replacing the
        // text at offset 0.
        let replacement = cef150::cef_range_t {
            from: u32::MAX,
            to: u32::MAX,
        };
        unsafe {
            set_composition(
                host.as_ptr(),
                &mut text_raw,
                0,
                std::ptr::null(),
                &replacement,
                &selection,
            )
        };
        Ok(())
    }

    /// Commit `text` to the focused editable element in one measured call.
    ///
    /// This is `ImeCommitText`, not a pair of `KEYEVENT_CHAR`s: `text` is UTF-16
    /// and may contain astral scalars, which one commit delivers intact while
    /// two surrogate CHAR events would not be a character at all. The
    /// replacement range is the `UINT32_MAX..UINT32_MAX` "no replacement"
    /// sentinel (a null pointer arrives as `{0, 0}`, a valid range at offset 0),
    /// and the cursor lands after the committed text, as an input method's
    /// commit does.
    ///
    /// The browser must be off-screen; see [`Self::osr_ime_set_composition`].
    pub fn osr_ime_commit_text(&mut self, browser: BrowserId, text: &str) -> Result<(), CefError> {
        self.ime_commit_text_range(browser, text, None)
    }

    /// Commit `text`, replacing the field's UTF-16 range `from..to`.
    ///
    /// This is the windowless equivalent of a windowed `select_all` followed by
    /// a commit: one trusted IME call replaces the whole value instead of
    /// relying on a Command-A accelerator, which CEF's OSR key path does not
    /// deliver to Blink. `from..to` counts UTF-16 code units, the unit
    /// `cef_range_t` uses, and must not collide with the invalid-range
    /// sentinel. The browser must be off-screen.
    pub fn osr_ime_commit_text_replacing(
        &mut self,
        browser: BrowserId,
        text: &str,
        from: u32,
        to: u32,
    ) -> Result<(), CefError> {
        if from > to || to == u32::MAX {
            return Err(CefError::Native(
                "CEF IME replacement range is outside its valid UTF-16 range".into(),
            ));
        }
        self.ime_commit_text_range(browser, text, Some((from, to)))
    }

    fn ime_commit_text_range(
        &mut self,
        browser: BrowserId,
        text: &str,
        replacement_range: Option<(u32, u32)>,
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        if text.contains('\0') {
            return Err(CefError::Native(
                "CEF commit text contains a NUL character".into(),
            ));
        }
        if crate::osr::utf16_units(text) as usize > crate::osr::MAX_COMMIT_UNITS {
            return Err(CefError::Native(
                "CEF commit text exceeds its UTF-16 unit limit".into(),
            ));
        }
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let host = osr_browser_host(core, browser)?;
        let Some(commit) = host.as_ref().ime_commit_text else {
            return Err(CefError::Native(
                "CEF windowless IME API is unavailable".into(),
            ));
        };
        let mut text = Utf16::new(text);
        let mut text_raw = text.raw();
        let replacement = match replacement_range {
            Some((from, to)) => cef150::cef_range_t { from, to },
            None => cef150::cef_range_t {
                from: u32::MAX,
                to: u32::MAX,
            },
        };
        unsafe { commit(host.as_ptr(), &mut text_raw, &replacement, -1) };
        Ok(())
    }

    /// End the composition, keeping (`true`) or dropping its selection.
    ///
    /// `ImeFinishComposingText` leaves the composed text in the field; a commit
    /// is what usually precedes it. The browser must be off-screen.
    pub fn osr_ime_finish_composing(
        &mut self,
        browser: BrowserId,
        keep_selection: bool,
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let host = osr_browser_host(core, browser)?;
        let Some(finish) = host.as_ref().ime_finish_composing_text else {
            return Err(CefError::Native(
                "CEF windowless IME API is unavailable".into(),
            ));
        };
        unsafe { finish(host.as_ptr(), i32::from(keep_selection)) };
        Ok(())
    }

    /// Discard the composition (`ImeCancelComposition`).
    ///
    /// Used when focus leaves the page mid-composition, so marked text cannot
    /// linger in the renderer and be committed by a later keystroke. The
    /// browser must be off-screen.
    pub fn osr_ime_cancel_composition(&mut self, browser: BrowserId) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let host = osr_browser_host(core, browser)?;
        let Some(cancel) = host.as_ref().ime_cancel_composition else {
            return Err(CefError::Native(
                "CEF windowless IME API is unavailable".into(),
            ));
        };
        unsafe { cancel(host.as_ptr()) };
        Ok(())
    }

    /// The newest composition range CEF reported for a windowless browser.
    ///
    /// `None` before the first report, for a windowed browser, and after the
    /// browser was closed. Bounds are view DIP; the selection counts UTF-16
    /// code units of the composition. This is a read of the last callback, not
    /// a CEF call, so it needs no message pump of its own.
    pub fn osr_ime_range(&self, browser: BrowserId) -> Option<crate::osr::OsrImeRange> {
        self.core.as_ref()?.shared.osr_ime_range(browser)
    }

    /// Give a windowless browser the page's keyboard focus, or take it away.
    ///
    /// This is `CefBrowserHost::SetFocus` alone: there is no native view and no
    /// first responder to hand off to.
    pub fn osr_focus(&mut self, browser: BrowserId, focused: bool) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let host = osr_browser_host(core, browser)?;
        let Some(set_focus) = host.as_ref().set_focus else {
            return Err(CefError::Native(
                "CEF windowless focus API is unavailable".into(),
            ));
        };
        unsafe { set_focus(host.as_ptr(), i32::from(focused)) };
        Ok(())
    }

    /// Enable CEF accessibility for one browser and start capturing its tree
    /// updates.
    ///
    /// Windowless browsers switch to CEF's TreeOnly mode: renderer
    /// accessibility is computed, `CefAccessibilityHandler` receives the tree,
    /// and no platform accessibility objects are created. Capture stays off
    /// until this is called, and only for this browser, so windowed pages keep
    /// CEF's default platform implementation.
    pub fn enable_accessibility(&mut self, browser: BrowserId) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let target = core
            .shared
            .ax_target(browser)
            .ok_or(CefError::UnknownBrowser(browser))?;
        let host = {
            let browser = core
                .browsers
                .get(&browser)
                .ok_or(CefError::UnknownBrowser(browser))?;
            browser
                .cef_browser
                .as_ref()
                .get_host
                .map(|get_host| unsafe { get_host(browser.cef_browser.as_ptr()) })
                .and_then(OwnedCef::new)
        }
        .ok_or_else(|| CefError::Native("CEF browser host is unavailable".into()))?;
        let Some(set_accessibility_state) = host.as_ref().set_accessibility_state else {
            return Err(CefError::Native(
                "CEF browser host accessibility API is unavailable".into(),
            ));
        };
        // Capture before enabling so the initial full tree update is recorded.
        target.enabled.store(true, Ordering::Release);
        unsafe {
            set_accessibility_state(host.as_ptr(), cef150::cef_state_t_STATE_ENABLED);
        }
        Ok(())
    }

    /// Stop capturing one browser's accessibility tree and take CEF out of
    /// TreeOnly mode for it. Updates already queued for it are dropped, so a
    /// closed or re-navigated page cannot deliver a stale tree.
    pub fn disable_accessibility(&mut self, browser: BrowserId) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let Some(target) = core.shared.ax_target(browser) else {
            return Ok(());
        };
        target.enabled.store(false, Ordering::Release);
        core.shared.drop_ax_updates(browser);
        let host = {
            let browser = core
                .browsers
                .get(&browser)
                .ok_or(CefError::UnknownBrowser(browser))?;
            browser
                .cef_browser
                .as_ref()
                .get_host
                .map(|get_host| unsafe { get_host(browser.cef_browser.as_ptr()) })
                .and_then(OwnedCef::new)
        }
        .ok_or_else(|| CefError::Native("CEF browser host is unavailable".into()))?;
        let Some(set_accessibility_state) = host.as_ref().set_accessibility_state else {
            return Err(CefError::Native(
                "CEF browser host accessibility API is unavailable".into(),
            ));
        };
        unsafe {
            set_accessibility_state(host.as_ptr(), cef150::cef_state_t_STATE_DISABLED);
        }
        Ok(())
    }

    /// Take the accessibility tree updates captured since the last call, each
    /// with the browser it describes.
    ///
    /// Empty unless [`Self::enable_accessibility`] was called. The queue keeps
    /// the newest [`MAX_AX_QUEUED_UPDATES`] updates and at most
    /// [`MAX_AX_QUEUED_NODES`] nodes, dropping the oldest first.
    pub fn take_accessibility_updates(
        &mut self,
        browser: Option<BrowserId>,
    ) -> Vec<(BrowserId, AxTreeUpdate)> {
        self.core
            .as_ref()
            .map(|core| core.shared.take_ax_updates(browser))
            .unwrap_or_default()
    }

    /// Take the location-only changes captured since the last call.
    ///
    /// Empty unless [`Self::enable_accessibility`] was called. Each payload is a
    /// batch (a scroll moves many nodes at once) and keeps at most
    /// [`MAX_AX_LOCATIONS`] entries; the queue keeps the newest
    /// [`MAX_AX_QUEUED_LOCATIONS`] payloads.
    pub fn take_accessibility_locations(
        &mut self,
        browser: Option<BrowserId>,
    ) -> Vec<(BrowserId, Vec<AxLocationChange>)> {
        self.core
            .as_ref()
            .map(|core| core.shared.take_ax_locations(browser))
            .unwrap_or_default()
    }

    /// Return the immutable profile assignment after a browser closes. Persistent
    /// assignments remain available for download history; private assignments
    /// are forgotten when their last browser and request context are retired.
    pub fn browser_profile(&self, id: BrowserId) -> Result<ProfileSpec, CefError> {
        self.core
            .as_ref()
            .ok_or(CefError::NotInitialized)?
            .browser_profiles
            .get(&id)
            .cloned()
            .ok_or(CefError::UnknownProfile(id))
    }

    /// Read one browser's oldest-first, bounded page console history.
    ///
    /// `level` accepts only `debug`, `info`, `warning`, or `error`. `limit`
    /// bounds the returned matching entries; a removed/closed browser returns
    /// `UnknownBrowser`.
    pub fn console_messages(
        &self,
        browser: BrowserId,
        level: Option<&str>,
        limit: Option<usize>,
    ) -> Result<ConsoleSnapshot, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        if !core.browsers.contains_key(&browser) {
            return Err(CefError::UnknownBrowser(browser));
        }
        console_snapshot_from_buffers(&core.console_buffers, browser, level, limit)
    }

    /// List the browser's current CEF frames, bounded to at most 128 entries.
    pub fn frames(&self, browser: BrowserId, limit: usize) -> Result<FrameSnapshot, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let native = core
            .browsers
            .get(&browser)
            .ok_or(CefError::UnknownBrowser(browser))?;
        let browser_ptr = native.cef_browser.as_ptr();
        let browser_ref = native.cef_browser.as_ref();
        let Some(get_identifiers) = browser_ref.get_frame_identifiers else {
            return Err(CefError::Native(
                "CEF browser get_frame_identifiers is unavailable".into(),
            ));
        };
        let Some(get_frame) = browser_ref.get_frame_by_identifier else {
            return Err(CefError::Native(
                "CEF browser get_frame_by_identifier is unavailable".into(),
            ));
        };
        let Some(get_size) = browser_ref.get_frame_count else {
            return Err(CefError::Native(
                "CEF browser get_frame_count is unavailable".into(),
            ));
        };
        let max = limit.clamp(1, 128);
        let identifiers = unsafe { (core.api.string_list_alloc)() };
        if identifiers.is_null() {
            return Err(CefError::Native(
                "CEF could not allocate a frame identifier list".into(),
            ));
        }
        unsafe { get_identifiers(browser_ptr, identifiers) };
        let count = unsafe { (core.api.string_list_size)(identifiers) };
        let expected_count = unsafe { get_size(browser_ptr) };
        let mut frames = Vec::with_capacity(count.min(max));
        let result = (|| {
            for index in 0..count.min(max) {
                let mut raw_id = cef150::cef_string_t::default();
                if unsafe { (core.api.string_list_value)(identifiers, index, &mut raw_id) } == 0 {
                    continue;
                }
                let frame_id = bounded_cef_string(&raw_id, 512);
                if let Some(dtor) = raw_id.dtor {
                    unsafe { dtor(raw_id.str_) };
                }
                if frame_id.is_empty() {
                    continue;
                }
                let mut native_id = Utf16::new(&frame_id);
                let native_id = native_id.raw();
                let Some(frame) = OwnedCef::new(unsafe { get_frame(browser_ptr, &native_id) })
                else {
                    continue;
                };
                let frame_ref = frame.as_ref();
                let get_url = frame_ref.get_url;
                let url = get_url.map(|get| unsafe {
                    read_userfree_string(core.shared.free_userfree_string, get(frame.as_ptr()))
                });
                let get_name = frame_ref.get_name;
                let name = get_name
                    .map(|get| unsafe {
                        read_userfree_string(core.shared.free_userfree_string, get(frame.as_ptr()))
                    })
                    .filter(|name| !name.is_empty());
                let parent = frame_ref
                    .get_parent
                    .and_then(|get| OwnedCef::new(unsafe { get(frame.as_ptr()) }));
                let parent_frame_id = parent.and_then(|parent| {
                    parent
                        .as_ref()
                        .get_identifier
                        .map(|get| unsafe {
                            read_userfree_string(
                                core.shared.free_userfree_string,
                                get(parent.as_ptr()),
                            )
                        })
                        .filter(|id| !id.is_empty())
                });
                let is_main = frame_ref
                    .is_main
                    .map(|is_main| unsafe { is_main(frame.as_ptr()) != 0 })
                    .unwrap_or(parent_frame_id.is_none());
                frames.push(FrameInfo {
                    frame_id,
                    parent_frame_id,
                    name,
                    url: url.filter(|url| !url.is_empty()),
                    is_main,
                });
            }
            Ok::<_, CefError>(FrameSnapshot {
                frames,
                truncated: expected_count > max,
            })
        })();
        unsafe { (core.api.string_list_free)(identifiers) };
        result
    }

    pub fn load_url(&mut self, id: BrowserId, url: &str) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        invalidate_dialogs_for_navigation(&core.shared, id);
        let browser = core.browsers.get(&id).ok_or(CefError::UnknownBrowser(id))?;
        let browser_ref = browser.cef_browser.as_ref();
        let frame = browser_ref
            .get_main_frame
            .map(|get_main_frame| unsafe { get_main_frame(browser.cef_browser.as_ptr()) })
            .and_then(NonNull::new)
            .ok_or(CefError::UnknownBrowser(id))?;
        let frame_ref = unsafe { frame.as_ref() };
        let Some(load_url) = frame_ref.load_url else {
            unsafe { release_base(&mut (*frame.as_ptr()).base) };
            return Err(CefError::Native("CEF frame load_url is unavailable".into()));
        };
        begin_document_navigation(&core.shared, id);
        let mut url = Utf16::new(url);
        let cef_url = url.raw();
        unsafe { load_url(frame.as_ptr(), &cef_url) };
        unsafe { release_base(&mut (*frame.as_ptr()).base) };
        Ok(())
    }

    pub fn back(&mut self, id: BrowserId) -> Result<(), CefError> {
        if !self.browser_state(id)?.can_go_back {
            return Ok(());
        }
        self.invalidate_dialogs_for_navigation(id)?;
        self.begin_navigation(id)?;
        self.browser_action(id, |browser| {
            if let Some(action) = browser.go_back {
                unsafe { action(browser as *const _ as *mut _) };
            }
        })
    }

    pub fn forward(&mut self, id: BrowserId) -> Result<(), CefError> {
        if !self.browser_state(id)?.can_go_forward {
            return Ok(());
        }
        self.invalidate_dialogs_for_navigation(id)?;
        self.begin_navigation(id)?;
        self.browser_action(id, |browser| {
            if let Some(action) = browser.go_forward {
                unsafe { action(browser as *const _ as *mut _) };
            }
        })
    }

    pub fn reload(&mut self, id: BrowserId) -> Result<(), CefError> {
        self.invalidate_dialogs_for_navigation(id)?;
        self.begin_navigation(id)?;
        self.browser_action(id, |browser| {
            if let Some(action) = browser.reload {
                unsafe { action(browser as *const _ as *mut _) };
            }
        })
    }

    pub fn resize(&mut self, id: BrowserId, bounds: Rect) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        if !bounds.is_valid() {
            return Err(CefError::InvalidRect);
        }
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let host_window = browser_host_window(&core.browser_host_windows, id)?;
        let parent = core
            .host_windows
            .get(&host_window)
            .map(|attachment| &attachment.parent_view)
            .ok_or(CefError::ParentViewNotAttached)?;
        let browser = core.browsers.get(&id).ok_or(CefError::UnknownBrowser(id))?;
        if expected_detached_view(&core.shared, id, browser.view.is_some()) {
            return Ok(());
        }
        let view = browser
            .view
            .as_ref()
            .ok_or(CefError::BrowserCreationFailed)?;
        view.setFrame(native_frame(parent, bounds));
        Ok(())
    }

    pub fn set_visible(&mut self, id: BrowserId, visible: bool) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        if core.shared.is_osr_browser(id) {
            // A windowless browser has no native view to show or hide, and its
            // pane is drawn only while the Rune element exists. CEF frame-rate
            // throttling for a hidden windowless tab is OSR-7's work; the
            // native accessibility bridge below must not run for it.
            return Ok(());
        }
        let host_window = browser_host_window(&core.browser_host_windows, id)?;
        let browser = core.browsers.get(&id).ok_or(CefError::UnknownBrowser(id))?;
        if expected_detached_view(&core.shared, id, browser.view.is_some()) {
            return Ok(());
        }
        let view = browser
            .view
            .as_ref()
            .ok_or(CefError::BrowserCreationFailed)?;
        core.host_windows
            .get_mut(&host_window)
            .map(|attachment| &mut attachment.accessibility_bridge)
            .ok_or_else(|| CefError::Native("native accessibility bridge is not installed".into()))?
            .set_host_visible(view, visible)
            .map_err(|error| {
                CefError::Native(format!("update CEF native view visibility: {error}"))
            })?;
        core.shared.set_browser_hidden(id, !visible);
        Ok(())
    }

    /// Set a browser's page zoom as a multiplicative factor (1.0 is 100%).
    pub fn set_zoom_factor(&mut self, id: BrowserId, factor: f64) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        if !factor.is_finite() || factor <= 0.0 {
            return Err(CefError::Native(
                "browser zoom factor must be finite and positive".into(),
            ));
        }
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let browser = core.browsers.get(&id).ok_or(CefError::UnknownBrowser(id))?;
        let host = browser
            .cef_browser
            .as_ref()
            .get_host
            .map(|get_host| unsafe { get_host(browser.cef_browser.as_ptr()) })
            .and_then(NonNull::new)
            .ok_or(CefError::UnknownBrowser(id))?;
        let host_ref = unsafe { host.as_ref() };
        let Some(set_zoom_level) = host_ref.set_zoom_level else {
            unsafe { release_base(&mut (*host.as_ptr()).base) };
            return Err(CefError::Native("CEF zoom control is unavailable".into()));
        };
        let level = factor.ln() / 1.2_f64.ln();
        unsafe { set_zoom_level(host.as_ptr(), level) };
        unsafe { release_base(&mut (*host.as_ptr()).base) };
        Ok(())
    }

    pub fn focus(&mut self, id: BrowserId, focused: bool) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        if core.shared.is_osr_browser(id) {
            // A windowless browser has no first responder. `SetFocus` is the
            // whole focus handoff; the AppKit responder dance below is for a
            // native child view and would fail here.
            let host = osr_browser_host(core, id)?;
            let Some(set_focus) = host.as_ref().set_focus else {
                return Err(CefError::Native(
                    "CEF windowless focus API is unavailable".into(),
                ));
            };
            unsafe { set_focus(host.as_ptr(), i32::from(focused)) };
            eprintln!(
                "crab-cef: osr focus_handoff browser_id={} focused={focused}",
                id.0
            );
            return Ok(());
        }
        let host_window = browser_host_window(&core.browser_host_windows, id)?;
        let browser = core.browsers.get(&id).ok_or(CefError::UnknownBrowser(id))?;
        let browser_ref = browser.cef_browser.as_ref();
        let host = browser_ref
            .get_host
            .map(|get_host| unsafe { get_host(browser.cef_browser.as_ptr()) })
            .and_then(NonNull::new)
            .ok_or(CefError::UnknownBrowser(id))?;
        let host_ref = unsafe { host.as_ref() };
        if let Some(set_focus) = host_ref.set_focus {
            unsafe { set_focus(host.as_ptr(), i32::from(focused)) };
        }
        unsafe { release_base(&mut (*host.as_ptr()).base) };
        if focused {
            // Let CEF choose its embedded text/edit responder. Making the
            // outer browser host view first responder here overwrites it.
            let view = browser
                .view
                .as_ref()
                .ok_or(CefError::BrowserCreationFailed)?;
            let native_page_focused = view.window().and_then(|window| {
                window
                    .firstResponder()
                    .map(|responder| responder_is_within(view, &responder))
            });
            eprintln!(
                "crab-cef: focus_handoff browser_id={} target=cef_page native_page_focused={native_page_focused:?}",
                id.0
            );
        } else {
            let parent = core
                .host_windows
                .get(&host_window)
                .map(|attachment| &attachment.parent_view)
                .ok_or(CefError::ParentViewNotAttached)?;
            let window = parent.window().ok_or_else(|| {
                CefError::Native("Rune root NSView is not attached to an AppKit window".into())
            })?;
            let accepted = window.makeFirstResponder(Some(&**parent));
            eprintln!(
                "crab-cef: focus_handoff browser_id={} target=rune_root accepted={}",
                id.0, accepted
            );
            if !accepted {
                return Err(CefError::Native(
                    "AppKit refused to focus the Rune root NSView".into(),
                ));
            }
        }
        Ok(())
    }

    pub fn native_page_focused(&self, id: BrowserId) -> Result<Option<bool>, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let browser = core.browsers.get(&id).ok_or(CefError::UnknownBrowser(id))?;
        let Some(view) = browser.view.as_ref() else {
            // A windowless browser has no AppKit view; focus is tracked by the
            // shell, which owns the Rune pane and calls `osr_focus`.
            return Ok(None);
        };
        let Some(window) = view.window() else {
            return Ok(None);
        };
        let Some(first_responder) = window.firstResponder() else {
            return Ok(None);
        };
        if !first_responder.isKindOfClass(NSView::class()) {
            return Ok(Some(false));
        }
        let responder_view = unsafe { &*(Retained::as_ptr(&first_responder).cast::<NSView>()) };
        Ok(Some(
            std::ptr::eq(responder_view, &**view) || responder_view.isDescendantOf(view),
        ))
    }

    pub fn browser_state(&self, id: BrowserId) -> Result<BrowserSnapshot, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let mut snapshot = core
            .shared
            .snapshots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&id)
            .cloned()
            .ok_or(CefError::UnknownBrowser(id))?;
        if snapshot.closed {
            return Ok(snapshot);
        }
        let browser = core.browsers.get(&id).ok_or(CefError::UnknownBrowser(id))?;
        let get_host = browser
            .cef_browser
            .as_ref()
            .get_host
            .ok_or(CefError::BrowserCreationFailed)?;
        let host = OwnedCef::new(unsafe { get_host(browser.cef_browser.as_ptr()) })
            .ok_or(CefError::BrowserCreationFailed)?;
        let (is_muted, zoom_factor) = observe_cef_host(host.as_ref(), host.as_ptr())?;
        snapshot.is_muted = is_muted;
        snapshot.zoom_factor = zoom_factor;
        Ok(snapshot)
    }

    /// Start a bounded asynchronous read of the browser's current top document.
    pub fn begin_page_text(
        &mut self,
        request: PageTextRequest,
    ) -> Result<PageTextRequestId, CefError> {
        let _mtm = main_thread()?;
        if !page_text::validate_request(&request) {
            return Err(CefError::InvalidPageTextRequest);
        }
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let browser = core
            .browsers
            .get(&request.browser)
            .ok_or(CefError::UnknownBrowser(request.browser))?;
        let snapshot = core
            .shared
            .snapshots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&request.browser)
            .cloned()
            .ok_or(CefError::UnknownBrowser(request.browser))?;
        if snapshot.closed {
            return Err(CefError::UnknownBrowser(request.browser));
        }
        if core
            .shared
            .close_requested
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .contains(&request.browser)
            || core.shared.is_close_ready(request.browser)
        {
            return Err(CefError::PageBrowserClosing(request.browser));
        }
        let get_main_frame = browser
            .cef_browser
            .as_ref()
            .get_main_frame
            .ok_or(CefError::BrowserCreationFailed)?;
        let frame = OwnedCef::new(unsafe { get_main_frame(browser.cef_browser.as_ptr()) })
            .ok_or(CefError::BrowserCreationFailed)?;
        let frame_ref = frame.as_ref();
        if frame_ref
            .is_valid
            .is_none_or(|is_valid| unsafe { is_valid(frame.as_ptr()) } == 0)
            || frame_ref
                .is_main
                .is_none_or(|is_main| unsafe { is_main(frame.as_ptr()) } == 0)
        {
            return Err(CefError::BrowserCreationFailed);
        }
        let (start_url, start_frame_identifier) =
            unsafe { frame_identity(&core.shared, frame.as_ptr()) }
                .ok_or(CefError::BrowserCreationFailed)?;
        if snapshot.loading {
            return Err(CefError::PageBrowserLoading(request.browser));
        }
        let id = PageTextRequestId(
            core.shared
                .next_page_text_id
                .fetch_add(1, Ordering::Relaxed),
        );
        let nonce = format!(
            "{:x}-{:x}-{:x}",
            std::process::id(),
            request.browser.0,
            id.0
        );
        let script = page_text::script(&nonce, &request);
        let mut script = Utf16::new(&script);
        let mut source = Utf16::new("crab-cef-internal://page-text");
        let mut script_raw = script.raw();
        let mut source_raw = source.raw();
        let pending = PendingPageText {
            id,
            request: request.clone(),
            start_url,
            start_frame_identifier,
            document_version: snapshot.document_version,
            deadline: Instant::now() + request.timeout,
        };
        core.shared
            .page_text_pending
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(nonce.clone(), pending);
        core.shared
            .page_text_ids
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(id, nonce.clone());
        let Some(execute) = frame_ref.execute_java_script else {
            core.shared
                .page_text_pending
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .remove(&nonce);
            core.shared
                .page_text_ids
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .remove(&id);
            return Err(CefError::BrowserCreationFailed);
        };
        unsafe { execute(frame.as_ptr(), &mut script_raw, &mut source_raw, 1) };
        core.shared.schedule_work(0);
        Ok(id)
    }

    /// Return a completed read, or `None` while CEF/renderer is still working.
    pub fn poll_page_text(
        &mut self,
        id: PageTextRequestId,
    ) -> Result<Option<PageTextResult>, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        expire_page_text_requests(&core.shared, Instant::now());
        if let Some(result) = core
            .shared
            .page_text_results
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id)
        {
            return result.map(Some);
        }
        if core
            .shared
            .page_text_ids
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .contains_key(&id)
        {
            return Ok(None);
        }
        Err(CefError::UnknownPageTextRequest(id))
    }

    /// Cancel one pending read. Any later console report is swallowed and ignored.
    pub fn cancel_page_text(&mut self, id: PageTextRequestId) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let nonce = core
            .shared
            .page_text_ids
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
        if let Some(nonce) = nonce {
            core.shared
                .page_text_pending
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .remove(&nonce);
            return Ok(());
        }
        if core
            .shared
            .page_text_results
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id)
            .is_some()
        {
            return Ok(());
        }
        Err(CefError::UnknownPageTextRequest(id))
    }

    /// Start a bounded native read of addressable elements in the current top document.
    pub fn begin_element_handles(
        &mut self,
        request: ElementHandlesRequest,
    ) -> Result<ElementHandlesRequestId, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        runtime_interaction::begin_handles(core, request)
    }

    /// Return a completed element report, or `None` while CEF/renderer is still working.
    pub fn poll_element_handles(
        &mut self,
        id: ElementHandlesRequestId,
    ) -> Result<Option<ElementHandlesResult>, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        runtime_interaction::expire(&core.shared, Instant::now());
        runtime_interaction::poll_handles(&core.shared, id)
    }

    /// Cancel one pending element report. Any late renderer report is ignored.
    pub fn cancel_element_handles(&mut self, id: ElementHandlesRequestId) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        runtime_interaction::cancel_handles(&core.shared, id)
    }

    /// Start one bounded scripted page action in a windowless agent tab.
    ///
    /// Only `select_option` and `scroll_into_view` are accepted; `click`, `fill`
    /// and `press_key` resolve a handle and send trusted native input in
    /// `crab-app`. A windowed browser is refused: the CDP page-action path was
    /// removed in R10 OSR-8a.
    pub fn begin_page_action(
        &mut self,
        request: PageActionRequest,
    ) -> Result<PageActionRequestId, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        runtime_interaction::begin_action(core, request)
    }

    /// Return a completed page action, or `None` while CEF/renderer is working.
    pub fn poll_page_action(
        &mut self,
        id: PageActionRequestId,
    ) -> Result<Option<PageActionResult>, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        runtime_interaction::expire(&core.shared, Instant::now());
        runtime_interaction::poll_action(core, id)
    }

    /// Cancel one pending page action. A late renderer report is ignored.
    pub fn cancel_page_action(&mut self, id: PageActionRequestId) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        runtime_interaction::cancel_action(core, id)
    }

    /// Windowed PNG capture is removed with CDP (R10 OSR-8a).
    ///
    /// Off-screen agent tabs capture from their latest OSR frame in `crab-app`;
    /// there is no renderer-side capture left to drive. This entry point stays
    /// so the `BrowserCore` adapter still compiles, and it refuses every request
    /// instead of reopening a DevTools session.
    pub fn begin_screenshot(
        &mut self,
        request: ScreenshotRequest,
    ) -> Result<ScreenshotRequestId, CefError> {
        let _mtm = main_thread()?;
        let _core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        Err(CefError::ScreenshotUnavailable(request.browser))
    }

    /// Always `UnknownScreenshot`: [`Self::begin_screenshot`] refuses every id.
    pub fn poll_screenshot(
        &mut self,
        id: ScreenshotRequestId,
    ) -> Result<Option<ScreenshotResult>, CefError> {
        let _mtm = main_thread()?;
        let _core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        Err(CefError::UnknownScreenshot(id))
    }

    /// Always `UnknownScreenshot`: [`Self::begin_screenshot`] refuses every id.
    pub fn cancel_screenshot(&mut self, id: ScreenshotRequestId) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let _core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        Err(CefError::UnknownScreenshot(id))
    }

    /// Start one bounded wheel scroll in an owned tab.
    pub fn begin_page_scroll(
        &mut self,
        request: ScrollRequest,
    ) -> Result<ScrollRequestId, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        runtime_interaction::begin_scroll(core, request)
    }

    /// Return a completed scroll, or `None` while CEF/renderer is working.
    pub fn poll_page_scroll(
        &mut self,
        id: ScrollRequestId,
    ) -> Result<Option<ScrollResult>, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        runtime_interaction::expire(&core.shared, Instant::now());
        runtime_interaction::poll_scroll(core, id)
    }

    /// Cancel one pending scroll. A late renderer report is ignored.
    pub fn cancel_page_scroll(&mut self, id: ScrollRequestId) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        runtime_interaction::cancel_scroll(core, id)
    }

    pub fn start_find(
        &mut self,
        browser_id: BrowserId,
        query: &str,
        forward: bool,
        match_case: bool,
    ) -> Result<FindRequestId, CefError> {
        let _mtm = main_thread()?;
        if query.is_empty() || query.len() > 1024 {
            return Err(CefError::InvalidFindQuery);
        }
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let browser = core
            .browsers
            .get(&browser_id)
            .ok_or(CefError::UnknownBrowser(browser_id))?;
        let prior_identifier = core
            .shared
            .finds
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&browser_id)
            .and_then(|active| active.active_identifier)
            .or_else(|| {
                core.shared
                    .last_find_identifier
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .get(&browser_id)
                    .copied()
            });
        if core
            .shared
            .finds
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&browser_id)
            .is_some_and(|active| active.active_identifier.is_none())
        {
            return Err(CefError::FindOperationPending(browser_id));
        }
        let document_version = core
            .shared
            .snapshots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&browser_id)
            .ok_or(CefError::UnknownBrowser(browser_id))?
            .document_version;
        let get_host = browser
            .cef_browser
            .as_ref()
            .get_host
            .ok_or(CefError::BrowserCreationFailed)?;
        let host = OwnedCef::new(unsafe { get_host(browser.cef_browser.as_ptr()) })
            .ok_or(CefError::BrowserCreationFailed)?;
        let find = host.as_ref().find.ok_or(CefError::BrowserCreationFailed)?;
        let id = FindRequestId(core.shared.next_find_id.fetch_add(1, Ordering::Relaxed));
        core.shared
            .find_results
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .retain(|result| result.browser_id != browser_id);
        core.shared
            .finds
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(
                browser_id,
                ActiveFind {
                    id,
                    query: query.to_owned(),
                    match_case,
                    document_version,
                    previous_identifier: prior_identifier,
                    active_identifier: None,
                    awaiting_new_identifier: true,
                    followup_in_flight: false,
                    followup_traced: false,
                },
            );
        let mut text = Utf16::new(query);
        let mut cef_text = text.raw();
        unsafe {
            find(
                host.as_ptr(),
                &mut cef_text,
                i32::from(forward),
                i32::from(match_case),
                0,
            )
        };
        core.shared.schedule_work(0);
        Ok(id)
    }

    pub fn find_next(
        &mut self,
        browser_id: BrowserId,
        forward: bool,
    ) -> Result<FindRequestId, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let mut active = core
            .shared
            .finds
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&browser_id)
            .cloned()
            .ok_or(CefError::NoActiveFind(browser_id))?;
        let browser = core
            .browsers
            .get(&browser_id)
            .ok_or(CefError::UnknownBrowser(browser_id))?;
        let get_host = browser
            .cef_browser
            .as_ref()
            .get_host
            .ok_or(CefError::BrowserCreationFailed)?;
        let host = OwnedCef::new(unsafe { get_host(browser.cef_browser.as_ptr()) })
            .ok_or(CefError::BrowserCreationFailed)?;
        let find = host.as_ref().find.ok_or(CefError::BrowserCreationFailed)?;
        if active.active_identifier.is_some() {
            active.awaiting_new_identifier = false;
            active.followup_in_flight = true;
            active.followup_traced = false;
        }
        core.shared
            .finds
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(browser_id, active.clone());
        let mut text = Utf16::new(&active.query);
        let mut cef_text = text.raw();
        unsafe {
            find(
                host.as_ptr(),
                &mut cef_text,
                i32::from(forward),
                i32::from(active.match_case),
                1,
            )
        };
        core.shared.schedule_work(0);
        Ok(active.id)
    }

    pub fn stop_find(
        &mut self,
        browser_id: BrowserId,
        clear_selection: bool,
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let browser = core
            .browsers
            .get(&browser_id)
            .ok_or(CefError::UnknownBrowser(browser_id))?;
        let get_host = browser
            .cef_browser
            .as_ref()
            .get_host
            .ok_or(CefError::BrowserCreationFailed)?;
        let host = OwnedCef::new(unsafe { get_host(browser.cef_browser.as_ptr()) })
            .ok_or(CefError::BrowserCreationFailed)?;
        let stop = host
            .as_ref()
            .stop_finding
            .ok_or(CefError::BrowserCreationFailed)?;
        core.shared
            .finds
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&browser_id);
        core.shared
            .find_results
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .retain(|result| result.browser_id != browser_id);
        unsafe { stop(host.as_ptr(), i32::from(clear_selection)) };
        Ok(())
    }

    pub fn take_find_results(&mut self) -> Result<Vec<FindResult>, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let results = core
            .shared
            .find_results
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .drain(..)
            .collect::<Vec<_>>();
        let finds = core
            .shared
            .finds
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        Ok(results
            .into_iter()
            .filter(|result| {
                finds.get(&result.browser_id).is_some_and(|active| {
                    active.id == result.request_id
                        && active.document_version == result.document_version
                })
            })
            .collect())
    }

    /// Returns all pending page dialogs in stable ID order. Merely observing a
    /// request does not focus its tab or invoke its callback.
    pub fn pending_dialogs(&self) -> Result<Vec<PendingPageDialog>, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        Ok(core.shared.dialogs.snapshots())
    }

    /// Pending native CEF permission requests in newest-first arrival order.
    /// Merely listing a request does not answer or focus the originating tab.
    pub fn pending_permissions(&self) -> Result<Vec<PendingPermission>, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        Ok(core.shared.permissions.snapshots())
    }

    /// Pending HTTP authentication challenges in newest-first arrival order.
    /// The projection contains challenge metadata only, never credentials.
    pub fn pending_auth_challenges(&self) -> Result<Vec<PendingAuthChallenge>, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let mut result = Vec::new();
        for metadata in core.shared.auth_challenges.snapshots() {
            let current = core
                .shared
                .snapshots
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .get(&metadata.browser_id)
                .is_some_and(|snapshot| {
                    !snapshot.closed && snapshot.document_version == metadata.document_version
                });
            let active_profile = core
                .shared
                .auth_profiles
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .get(&metadata.browser_id)
                == Some(&metadata.profile);
            if !current || !active_profile {
                if let Some(record) = core.shared.auth_challenges.take(metadata.id) {
                    cancel_auth_record(record, "stale_projection");
                }
                continue;
            }
            result.push(PendingAuthChallenge {
                id: metadata.id,
                browser_id: metadata.browser_id,
                profile: metadata.profile,
                document_version: metadata.document_version,
                origin_url: metadata.origin_url,
                is_proxy: metadata.is_proxy,
                host: metadata.host,
                port: metadata.port,
                realm: metadata.realm,
                scheme: metadata.scheme,
            });
        }
        Ok(result)
    }

    /// Resolve exactly one challenge for the document and profile that opened
    /// it. Credentials are passed only to CEF and are never logged or stored.
    pub fn resolve_auth_challenge(
        &mut self,
        id: AuthChallengeId,
        resolution: AuthResolution,
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let metadata = core
            .shared
            .auth_challenges
            .get(id)
            .ok_or(CefError::UnknownAuthChallenge(id))?;
        let current = core
            .shared
            .snapshots
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .get(&metadata.browser_id)
            .is_some_and(|snapshot| {
                !snapshot.closed && snapshot.document_version == metadata.document_version
            });
        let active_profile = core
            .shared
            .auth_profiles
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .get(&metadata.browser_id)
            == Some(&metadata.profile);
        if !current || !active_profile {
            if let Some(record) = core.shared.auth_challenges.take(id) {
                cancel_auth_record(record, "stale_resolution");
            }
            return Err(CefError::StaleAuthChallenge(id));
        }
        if let AuthResolution::Provide { username, password } = &resolution {
            if username.encode_utf16().count() > MAX_AUTH_CREDENTIAL_UNITS
                || password.encode_utf16().count() > MAX_AUTH_CREDENTIAL_UNITS
            {
                return Err(CefError::InvalidAuthCredentials);
            }
        }
        let record = core
            .shared
            .auth_challenges
            .take(id)
            .ok_or(CefError::UnknownAuthChallenge(id))?;
        match resolution {
            AuthResolution::Cancel => {
                eprintln!(
                    "crab-cef: auth challenge resolved id={} browser_id={} profile_id={} document_version={} resolution=cancel",
                    id.0,
                    metadata.browser_id.0,
                    metadata.profile.id.as_str(),
                    metadata.document_version
                );
                record.callback.cancel();
            }
            AuthResolution::Provide { username, password } => {
                eprintln!(
                    "crab-cef: auth challenge resolved id={} browser_id={} profile_id={} document_version={} resolution=provide",
                    id.0,
                    metadata.browser_id.0,
                    metadata.profile.id.as_str(),
                    metadata.document_version
                );
                record.callback.continue_with(&username, &password);
            }
        }
        core.shared.schedule_work(0);
        Ok(())
    }

    /// Answer one exact permission request. Before an allow, the owning browser,
    /// document, origin and (for media requests) frame are revalidated.
    pub fn resolve_permission(
        &mut self,
        id: PermissionRequestId,
        decision: PermissionDecision,
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let projection = core
            .shared
            .permissions
            .get(id)
            .ok_or(CefError::UnknownPermission(id))?;
        let current = core
            .shared
            .snapshots
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .get(&projection.browser_id)
            .cloned();
        let document_valid = current.as_ref().is_some_and(|snapshot| {
            !snapshot.closed && snapshot.document_version == projection.document_version
        });
        let identity_valid = match projection.kind {
            PermissionKind::Geolocation => current
                .as_ref()
                .is_some_and(|snapshot| same_origin(&snapshot.url, &projection.origin)),
            PermissionKind::Camera
            | PermissionKind::Microphone
            | PermissionKind::CameraAndMicrophone => {
                projection
                    .frame_id
                    .as_deref()
                    .is_some_and(|frame_id| !frame_id.is_empty())
                    && projection.is_main_frame.is_some()
                    && permission_frame_is_current(core, &projection)
            }
        };
        let valid = document_valid && identity_valid;
        if !valid {
            if let Some(record) = core.shared.permissions.take(id) {
                let stale_decision = if projection.kind == PermissionKind::Geolocation {
                    PermissionDecision::Dismiss
                } else {
                    PermissionDecision::Deny
                };
                record
                    .callback
                    .resolve(stale_decision, projection.requested_mask);
            }
            return Err(CefError::StalePermission(id));
        }
        let record = core
            .shared
            .permissions
            .take(id)
            .ok_or(CefError::UnknownPermission(id))?;
        eprintln!(
            "crab-cef: permission resolved request_id={} browser_id={} kind={:?} decision={:?}",
            id.0, projection.browser_id.0, projection.kind, decision
        );
        record.callback.resolve(decision, projection.requested_mask);
        core.shared.schedule_work(0);
        Ok(())
    }

    /// Download progress from this isolated CEF runtime. Completed paths are
    /// exposed only when the private store still validates the regular file.
    pub fn downloads(&self) -> Result<Vec<crate::downloads::DownloadSnapshot>, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        let state = core
            .shared
            .downloads
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .clone()
            .ok_or_else(|| {
                CefError::DownloadStoreUnavailable("runtime store was not initialized".into())
            })?;
        let Some(store) = state.store.as_ref() else {
            return Err(CefError::DownloadStoreUnavailable(
                state
                    .store_error
                    .clone()
                    .unwrap_or_else(|| "private download directory could not be created".into()),
            ));
        };
        let mut snapshots = state
            .ledger
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .snapshots();
        let errors = core
            .shared
            .download_errors
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        for snapshot in &mut snapshots {
            if let Some(error) = errors.get(&snapshot.key) {
                snapshot.error = Some(error.clone());
            }
            if matches!(snapshot.phase, crate::downloads::DownloadPhase::Complete) {
                snapshot.destination = store.validated_existing_file(snapshot.key);
            }
        }
        Ok(snapshots)
    }

    /// Request cancellation of one active download. The ledger records intent
    /// until CEF confirms a terminal callback; failure to obtain a live CEF
    /// cancellation callback rolls the intent back.
    pub fn cancel_download(&mut self, key: crate::downloads::DownloadKey) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let state = core
            .shared
            .downloads
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .clone()
            .ok_or_else(|| {
                CefError::DownloadStoreUnavailable("runtime store was not initialized".into())
            })?;
        if state.store.is_none() {
            return Err(CefError::DownloadStoreUnavailable(
                state
                    .store_error
                    .clone()
                    .unwrap_or_else(|| "private download directory could not be created".into()),
            ));
        }
        let changed = state
            .ledger
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .request_cancel(key);
        if !changed {
            return Err(CefError::UnknownDownload(key));
        }
        let callback = core
            .shared
            .download_callbacks
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .get(&key)
            .map(RetainedDownloadCallback::clone_ref);
        let Some(callback) = callback else {
            state
                .ledger
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .cancel_request_rejected(key);
            return Err(CefError::DownloadCancellationUnavailable(key));
        };
        if !callback.cancel() {
            state
                .ledger
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .cancel_request_rejected(key);
            return Err(CefError::DownloadCancellationUnavailable(key));
        }
        eprintln!(
            "crab-cef: download cancel requested browser_id={} download_id={}",
            key.browser_id, key.download_id
        );
        core.shared.wake();
        Ok(())
    }

    /// Resolve one exact dialog ID after explicit host review. Kind mismatches
    /// and stale IDs leave all current requests untouched.
    pub fn resolve_dialog(
        &mut self,
        id: PendingDialogId,
        decision: PageDialogDecision,
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let projection = core
            .shared
            .dialogs
            .get(id)
            .ok_or(CefError::UnknownDialog(id))?;
        let answer = dialog_answer(id, projection.kind, decision)?;
        let record = core
            .shared
            .dialogs
            .take(id)
            .ok_or(CefError::UnknownDialog(id))?;

        if answer.stay_before_unload {
            // Clear the one-shot latch before CEF can synchronously reenter
            // through cont(false), making an explicit retry possible.
            core.shared
                .clear_close_request(projection.browser_id, false);
        }
        eprintln!(
            "crab-cef: page dialog resolved dialog_id={} browser_id={} accepted={}",
            id.0, projection.browser_id.0, answer.success
        );
        record
            .callback
            .continue_with(answer.success, answer.prompt_text.as_deref());
        core.shared.schedule_work(0);
        drop(record);
        Ok(())
    }

    /// Drain asynchronous close cancellations caused by CEF resetting a
    /// pending before-unload dialog. A Stay resolved through `resolve_dialog`
    /// is synchronous and does not generate an entry here.
    pub fn take_cancelled_close_requests(&mut self) -> Result<Vec<BrowserId>, CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_ref().ok_or(CefError::NotInitialized)?;
        Ok(core.shared.take_cancelled_close_requests())
    }

    pub fn context_ready(&self) -> bool {
        self.core
            .as_ref()
            .is_some_and(|core| core.shared.context_ready.load(Ordering::Acquire))
    }

    /// Request a non-forced close once. CEF may delay or cancel the request for
    /// JavaScript before-unload handling. Stay clears the close-request latch
    /// before continuing CEF; asynchronous resets are exposed through
    /// `take_cancelled_close_requests`. Shutdown polling never repeats a prompt.
    /// Removes one profile's on-disk cache. Best effort: while the profile's
    /// browsers are still closing, files can remain open; startup purges any
    /// directory no live profile addresses.
    pub fn remove_profile_cache(&mut self, profile: &ProfileId) -> Result<bool, CefError> {
        let Some(core) = self.core.as_ref() else {
            return Err(CefError::ContextNotReady);
        };
        crate::profiles::remove_profile_cache(&core.profile_cache_root, profile.as_str())
            .map_err(|error| CefError::ProfileStorage(error.to_string()))
    }

    /// Deletes cache directories that no live profile addresses. Run after the
    /// workspace has loaded, when the live set is authoritative.
    pub fn purge_unused_profile_caches(
        &mut self,
        live: &[ProfileId],
    ) -> Result<Vec<String>, CefError> {
        let Some(core) = self.core.as_ref() else {
            return Err(CefError::ContextNotReady);
        };
        let ids = live
            .iter()
            .map(|profile| profile.as_str().to_owned())
            .collect::<Vec<_>>();
        crate::profiles::purge_profile_caches(&core.profile_cache_root, &ids)
            .map_err(|error| CefError::ProfileStorage(error.to_string()))
    }

    pub fn close(&mut self, id: BrowserId) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let closed = core
            .shared
            .snapshots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&id)
            .is_some_and(|snapshot| snapshot.closed);
        if closed {
            return Ok(());
        }
        dismiss_permission_records(core.shared.permissions.cancel_browser(id));
        let browser = core.browsers.get(&id).ok_or(CefError::UnknownBrowser(id))?;
        request_close(&core.shared, id, browser)
    }

    pub fn request_close_all(&mut self) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let snapshots = core
            .shared
            .snapshots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone();
        for (id, browser) in &core.browsers {
            if snapshots.get(id).is_some_and(|snapshot| snapshot.closed) {
                continue;
            }
            dismiss_permission_records(core.shared.permissions.cancel_browser(*id));
            request_close(&core.shared, *id, browser)?;
        }
        Ok(())
    }

    fn invalidate_dialogs_for_navigation(&mut self, id: BrowserId) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        if !core.browsers.contains_key(&id) {
            return Err(CefError::UnknownBrowser(id));
        }
        invalidate_dialogs_for_navigation(&core.shared, id);
        Ok(())
    }

    pub fn pump(&mut self) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        *core
            .shared
            .scheduled_work
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = None;
        unsafe { (core.api.do_message_loop_work)() };
        expire_page_text_requests(&core.shared, Instant::now());
        runtime_interaction::expire(&core.shared, Instant::now());
        detach_ready_browser_views(core);
        release_closed_browsers(core);
        Ok(())
    }

    pub fn next_work_delay(&self) -> Duration {
        let Some(core) = self.core.as_ref() else {
            return Duration::from_millis(250);
        };
        let scheduled = core
            .shared
            .scheduled_work
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .map(|deadline| deadline.saturating_duration_since(Instant::now()));
        let page_text_deadline = core
            .shared
            .page_text_pending
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .values()
            .map(|pending| pending.deadline.saturating_duration_since(Instant::now()))
            .min();
        let interaction_deadline = runtime_interaction::next_delay(&core.shared, Instant::now());
        scheduled
            .into_iter()
            .chain(page_text_deadline)
            .chain(interaction_deadline)
            .min()
            .unwrap_or(Duration::from_millis(250))
            .min(Duration::from_millis(250))
    }

    pub fn set_waker(&mut self, waker: Waker) {
        if let Some(core) = self.core.as_mut() {
            *core
                .shared
                .waker
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(waker.clone());
            crate::macos_application::set_mainloop_waker(Some(waker));
        }
    }

    /// Shut CEF down only after every `on_before_close` callback has removed its
    /// browser. Returns `false` while at least one browser remains open. The
    /// first poll issues one non-forced close per browser; repeated polls do not
    /// reissue requests while CEF handles before-unload. The dialog callback
    /// family reports Stay/reset cancellation and clears that one-shot latch.
    pub fn try_shutdown(&mut self) -> Result<bool, CefError> {
        let _mtm = main_thread()?;
        let Some(core) = self.core.as_mut() else {
            return Ok(true);
        };
        let live = core
            .shared
            .snapshots
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .values()
            .filter(|state| !state.closed)
            .count();
        if live > 0 {
            let snapshots = core
                .shared
                .snapshots
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .clone();
            for (id, browser) in &core.browsers {
                if snapshots.get(id).is_some_and(|snapshot| snapshot.closed) {
                    continue;
                }
                request_close(&core.shared, *id, browser)?;
            }
            return Ok(false);
        }
        cancel_auth_records(core.shared.auth_challenges.begin_shutdown(), "shutdown");
        release_closed_browsers(core);
        if !core.browsers.is_empty() {
            return Ok(false);
        }
        let host_windows = std::mem::take(&mut core.host_windows);
        let mut host_window_cleanup_error = None;
        for (window, attachment) in host_windows {
            if let Err(error) = remove_host_window_attachment(window, attachment) {
                host_window_cleanup_error.get_or_insert(error);
            }
        }
        if let Some(error) = host_window_cleanup_error {
            return Err(error);
        }
        // Contexts own profile handlers and CEF cache state. Release them only
        // after every browser has completed on_before_close, and before CEF
        // tears down its request-context manager.
        core.profile_contexts.clear();
        eprintln!("crab-cef: shutdown begin live_browsers=0 retained_browser_owners=0");
        unsafe { (core.api.shutdown)() };
        eprintln!("crab-cef: shutdown complete");
        core.initialized = false;
        unsafe {
            release_base(&mut (*core.application.as_ptr()).base);
        }
        crate::macos_application::set_mainloop_waker(None);
        crate::macos_application::set_host_window_number(None);
        self.core.take();
        Ok(true)
    }
}

fn request_contexts_match(
    actual: &OwnedCef<cef150::_cef_request_context_t>,
    requested: *mut cef150::_cef_request_context_t,
) -> bool {
    let Some(is_same) = actual.as_ref().is_same else {
        return false;
    };
    // CEF's C-to-C++ conversion consumes a transferred +1 for refcounted
    // "other" parameters (the same rule as browser creation). Protect the
    // profile registry's owned reference with a per-call transfer reference.
    unsafe { app_add_child_ref(&mut (*requested).base.base) };
    unsafe { is_same(actual.as_ptr(), requested) != 0 }
}

impl CefRuntime {
    fn browser_action(
        &mut self,
        id: BrowserId,
        action: impl FnOnce(&cef150::cef_browser_t),
    ) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        let browser = core.browsers.get(&id).ok_or(CefError::UnknownBrowser(id))?;
        action(browser.cef_browser.as_ref());
        Ok(())
    }

    fn begin_navigation(&mut self, id: BrowserId) -> Result<(), CefError> {
        let _mtm = main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        if !core.browsers.contains_key(&id) {
            return Err(CefError::UnknownBrowser(id));
        }
        begin_document_navigation(&core.shared, id);
        Ok(())
    }
}

impl Drop for CefRuntime {
    fn drop(&mut self) {
        if let Some(core) = self.core.take() {
            if core.initialized {
                // Dropping an active runtime would unload CEF while it still owns
                // callbacks and AppKit views. Leak the owner safely if a caller
                // violates the explicit close/`try_shutdown` lifecycle.
                std::mem::forget(core);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    struct AuthCallbackCounters {
        references: AtomicUsize,
        released: AtomicUsize,
        continued: AtomicUsize,
        cancelled: AtomicUsize,
    }

    impl AuthCallbackCounters {
        const fn new() -> Self {
            Self {
                references: AtomicUsize::new(0),
                released: AtomicUsize::new(0),
                continued: AtomicUsize::new(0),
                cancelled: AtomicUsize::new(0),
            }
        }
    }

    static AUTH_COUNTERS: AuthCallbackCounters = AuthCallbackCounters::new();
    static AUTH_TEST_LOCK: Mutex<()> = Mutex::new(());

    unsafe extern "C" fn unused_console_string_free(_: cef150::cef_string_userfree_t) {}

    fn console_message(value: &str) -> (Vec<u16>, cef150::cef_string_t) {
        let mut units = value.encode_utf16().collect::<Vec<_>>();
        let raw = cef150::cef_string_t {
            str_: units.as_mut_ptr(),
            length: units.len(),
            dtor: None,
        };
        (units, raw)
    }

    #[test]
    fn navigation_clears_only_the_selected_browser_console_history() {
        let shared = RuntimeShared::new(unused_console_string_free, None);
        let first = BrowserId(811);
        let second = BrowserId(812);
        {
            let mut buffers = shared.console_buffers.lock().unwrap();
            buffers
                .entry(first)
                .or_default()
                .push("info", "old", None, None);
            buffers
                .entry(second)
                .or_default()
                .push("warning", "other-tab", None, None);
        }

        begin_document_navigation(&shared, first);
        let first_snapshot =
            console_snapshot_from_buffers(&shared.console_buffers, first, None, None).unwrap();
        let second_snapshot =
            console_snapshot_from_buffers(&shared.console_buffers, second, None, None).unwrap();
        assert!(first_snapshot.entries.is_empty());
        assert_eq!(second_snapshot.entries[0].message, "other-tab");
    }

    #[test]
    fn close_removes_the_buffer_and_other_browser_ids_cannot_read_it() {
        let buffers = Mutex::new(HashMap::<BrowserId, ConsoleBuffer>::new());
        let first = BrowserId(821);
        let second = BrowserId(822);
        {
            let mut buffers = buffers.lock().unwrap();
            buffers
                .entry(first)
                .or_default()
                .push("info", "first-only", None, None);
            buffers
                .entry(second)
                .or_default()
                .push("error", "second-only", None, None);
        }
        assert_eq!(
            console_snapshot_from_buffers(&buffers, second, None, None)
                .unwrap()
                .entries[0]
                .message,
            "second-only"
        );

        remove_console_buffer(&buffers, first);
        assert_eq!(
            console_snapshot_from_buffers(&buffers, first, None, None),
            Err(CefError::UnknownBrowser(first))
        );
        assert_eq!(
            console_snapshot_from_buffers(&buffers, second, None, None)
                .unwrap()
                .entries[0]
                .message,
            "second-only"
        );
    }

    #[test]
    fn page_text_and_interaction_sentinels_are_not_page_console_messages() {
        let shared = RuntimeShared::new(unused_console_string_free, None);
        for (message, expected) in [
            (
                "__crab_page_text__nonce:{\"text\":\"private report\"}",
                ConsoleMessageKind::PageTextSentinel,
            ),
            (
                "__crab_page_diff__nonce:{\"elements\":[]}",
                ConsoleMessageKind::InteractionSentinel,
            ),
            ("page-authored console.log()", ConsoleMessageKind::Page),
        ] {
            let (_units, raw) = console_message(message);
            assert_eq!(
                classify_console_message(&shared, std::ptr::null_mut(), BrowserId(831), &raw,),
                expected,
                "message: {message}"
            );
        }
    }

    #[test]
    fn host_window_primary_is_stable_and_ids_are_hashable() {
        let primary = HostWindowId::PRIMARY;
        let secondary = HostWindowId(7);
        let mut windows = HashSet::new();
        windows.insert(primary);
        windows.insert(secondary);

        assert_eq!(primary, HostWindowId(0));
        assert!(windows.contains(&HostWindowId::PRIMARY));
        assert!(windows.contains(&HostWindowId(7)));
        assert_eq!(windows.len(), 2);
    }

    #[test]
    fn browser_host_ownership_is_independent_of_cef_initialization() {
        let primary = HostWindowId::PRIMARY;
        let secondary = HostWindowId(1);
        let first = BrowserId(101);
        let second = BrowserId(202);
        let mut owners = HashMap::from([(first, primary), (second, secondary)]);

        assert!(host_window_has_browsers(&owners, primary));
        assert!(host_window_has_browsers(&owners, secondary));
        assert_eq!(browser_host_window(&owners, first), Ok(primary));

        owners.remove(&first);
        assert!(!host_window_has_browsers(&owners, primary));
        assert!(host_window_has_browsers(&owners, secondary));
        assert_eq!(
            browser_host_window(&owners, first),
            Err(CefError::UnknownBrowser(first))
        );
    }

    #[repr(C)]
    struct FakeAuthCallback {
        interface: cef150::_cef_auth_callback_t,
        references: AtomicUsize,
        counters: &'static AuthCallbackCounters,
    }

    unsafe extern "C" fn fake_auth_release(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
        let pointer = base.cast::<FakeAuthCallback>();
        let fake = unsafe { &*pointer };
        let remaining = fake.references.fetch_sub(1, Ordering::SeqCst) - 1;
        if remaining == 0 {
            let fake = unsafe { Box::from_raw(pointer) };
            fake.counters.references.fetch_sub(1, Ordering::SeqCst);
            fake.counters.released.fetch_add(1, Ordering::SeqCst);
            1
        } else {
            0
        }
    }

    unsafe extern "C" fn fake_auth_continue(
        self_: *mut cef150::_cef_auth_callback_t,
        _username: *const cef150::cef_string_t,
        _password: *const cef150::cef_string_t,
    ) {
        unsafe { &*self_.cast::<FakeAuthCallback>() }
            .counters
            .continued
            .fetch_add(1, Ordering::SeqCst);
    }

    unsafe extern "C" fn fake_auth_cancel(self_: *mut cef150::_cef_auth_callback_t) {
        unsafe { &*self_.cast::<FakeAuthCallback>() }
            .counters
            .cancelled
            .fetch_add(1, Ordering::SeqCst);
    }

    fn fake_auth_callback() -> *mut cef150::_cef_auth_callback_t {
        AUTH_COUNTERS.references.fetch_add(1, Ordering::SeqCst);
        let mut fake = Box::new(FakeAuthCallback {
            interface: cef150::_cef_auth_callback_t::default(),
            references: AtomicUsize::new(1),
            counters: &AUTH_COUNTERS,
        });
        fake.interface.base.size = core::mem::size_of::<cef150::_cef_auth_callback_t>();
        fake.interface.base.release = Some(fake_auth_release);
        fake.interface.cont = Some(fake_auth_continue);
        fake.interface.cancel = Some(fake_auth_cancel);
        Box::into_raw(fake).cast()
    }

    fn pending_auth_record(
        browser_id: BrowserId,
        document_version: u64,
    ) -> PendingAuthChallengeRecord {
        PendingAuthChallengeRecord {
            metadata: AuthChallengeMetadata {
                id: next_auth_challenge_id().unwrap(),
                browser_id,
                profile: ProfileSpec {
                    id: ProfileId::new("auth-test-profile").unwrap(),
                    storage: ProfileStorage::Persistent,
                },
                document_version,
                origin_url: "https://auth.example.test".into(),
                is_proxy: false,
                host: "auth.example.test".into(),
                port: 443,
                realm: Some("private area".into()),
                scheme: Some("basic".into()),
            },
            callback: PendingAuthCallback::new(fake_auth_callback()).unwrap(),
        }
    }

    #[test]
    fn profile_ids_reject_path_syntax_and_storage_mode_is_immutable() {
        for bad in [
            "",
            ".",
            "..",
            ".hidden",
            "a/b",
            "a\\b",
            "é",
            &"x".repeat(65),
        ] {
            assert!(
                ProfileId::new(bad).is_err(),
                "accepted invalid profile ID {bad:?}"
            );
        }
        let profile = ProfileId::new("work-profile.2").unwrap();
        assert_eq!(profile.as_str(), "work-profile.2");
        assert!(validate_profile_storage(
            &profile,
            ProfileStorage::Persistent,
            ProfileStorage::Persistent
        )
        .is_ok());
        assert_eq!(
            validate_profile_storage(
                &profile,
                ProfileStorage::Persistent,
                ProfileStorage::InMemory
            ),
            Err(CefError::ProfileModeConflict {
                profile,
                existing: ProfileStorage::Persistent,
                requested: ProfileStorage::InMemory,
            })
        );
    }

    #[test]
    fn in_memory_retirement_does_not_allow_profile_storage_mode_changes() {
        let profile = ProfileId::new("private-session").unwrap();
        let mut modes = BTreeMap::new();
        register_profile_storage_mode(&mut modes, &profile, ProfileStorage::InMemory).unwrap();
        // The live context is retired, but the runtime-lifetime mode registry
        // remains authoritative for this profile ID.
        assert!(
            validate_profile_storage(&profile, modes[&profile], ProfileStorage::Persistent)
                .is_err()
        );
        assert!(
            register_profile_storage_mode(&mut modes, &profile, ProfileStorage::InMemory).is_ok()
        );
    }

    #[test]
    fn auth_callback_is_resolved_once_and_released_once() {
        let _guard = AUTH_TEST_LOCK.lock().unwrap();
        let continued_before = AUTH_COUNTERS.continued.load(Ordering::SeqCst);
        let cancelled_before = AUTH_COUNTERS.cancelled.load(Ordering::SeqCst);
        let released_before = AUTH_COUNTERS.released.load(Ordering::SeqCst);
        let callback = PendingAuthCallback::new(fake_auth_callback()).unwrap();
        callback.continue_with("user", "secret");
        drop(callback);
        assert_eq!(
            AUTH_COUNTERS.continued.load(Ordering::SeqCst) - continued_before,
            1
        );
        assert_eq!(
            AUTH_COUNTERS.cancelled.load(Ordering::SeqCst) - cancelled_before,
            0
        );
        assert_eq!(
            AUTH_COUNTERS.released.load(Ordering::SeqCst) - released_before,
            1
        );
    }

    #[test]
    fn auth_document_invalidation_rejects_late_io_arrival_without_second_callback() {
        let _guard = AUTH_TEST_LOCK.lock().unwrap();
        let store = PendingAuthStore::default();
        let browser = BrowserId(901);
        store.register_browser(browser, 0);
        let first = pending_auth_record(browser, 0);
        let first_id = first.metadata.id;
        assert!(store.insert(first).is_ok());
        let cancel_before = AUTH_COUNTERS.cancelled.load(Ordering::SeqCst);
        let invalidated = store.cancel_before_document(browser, 1);
        assert_eq!(invalidated.len(), 1);
        cancel_auth_records(invalidated, "test_navigation");
        assert_eq!(
            AUTH_COUNTERS.cancelled.load(Ordering::SeqCst) - cancel_before,
            1
        );
        assert!(store.get(first_id).is_none());

        let late = pending_auth_record(browser, 0);
        let late_callback_releases = AUTH_COUNTERS.released.load(Ordering::SeqCst);
        let rejected = store
            .insert(late)
            .expect_err("old document challenge was accepted");
        drop(rejected);
        assert_eq!(
            AUTH_COUNTERS.cancelled.load(Ordering::SeqCst) - cancel_before,
            1
        );
        assert_eq!(
            AUTH_COUNTERS.released.load(Ordering::SeqCst) - late_callback_releases,
            1
        );
    }

    #[test]
    fn auth_close_and_shutdown_gates_reject_late_callbacks() {
        let _guard = AUTH_TEST_LOCK.lock().unwrap();
        let store = PendingAuthStore::default();
        let browser = BrowserId(902);
        store.register_browser(browser, 0);
        store.set_closing(browser, true);
        let before = AUTH_COUNTERS.cancelled.load(Ordering::SeqCst);
        let rejected = store
            .insert(pending_auth_record(browser, 0))
            .expect_err("closing browser accepted new auth challenge");
        drop(rejected);
        assert_eq!(AUTH_COUNTERS.cancelled.load(Ordering::SeqCst), before);

        store.set_closing(browser, false);
        store.begin_shutdown();
        let rejected = store
            .insert(pending_auth_record(browser, 0))
            .expect_err("shutting-down runtime accepted new auth challenge");
        drop(rejected);
    }

    #[test]
    fn only_used_in_memory_profiles_retire_after_the_last_browser_closes() {
        assert!(!should_retire_profile_context(
            ProfileStorage::InMemory,
            false,
            false
        ));
        assert!(!should_retire_profile_context(
            ProfileStorage::InMemory,
            true,
            true
        ));
        assert!(should_retire_profile_context(
            ProfileStorage::InMemory,
            true,
            false
        ));
        assert!(!should_retire_profile_context(
            ProfileStorage::Persistent,
            true,
            false
        ));
    }

    #[repr(C)]
    struct FakeRequestContext {
        base: cef150::cef_base_ref_counted_t,
        releases: Arc<AtomicUsize>,
    }

    unsafe extern "C" fn fake_context_release(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
        let context = unsafe { Box::from_raw(base.cast::<FakeRequestContext>()) };
        context.releases.fetch_add(1, Ordering::SeqCst);
        1
    }

    unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}

    #[repr(C)]
    struct FakeContextForIdentity {
        interface: cef150::_cef_request_context_t,
        refs: AtomicUsize,
        identity: usize,
    }

    static PROFILE_CONTEXT_RELEASES: AtomicUsize = AtomicUsize::new(0);

    fn fake_identity_context(
        identity: usize,
        is_same: Option<
            unsafe extern "C" fn(
                *mut cef150::_cef_request_context_t,
                *mut cef150::_cef_request_context_t,
            ) -> i32,
        >,
    ) -> OwnedCef<cef150::_cef_request_context_t> {
        let mut context = Box::new(FakeContextForIdentity {
            interface: cef150::_cef_request_context_t::default(),
            refs: AtomicUsize::new(1),
            identity,
        });
        context.interface.base.base.add_ref = Some(fake_profile_context_add_ref);
        context.interface.base.base.release = Some(fake_profile_context_release);
        context.interface.is_same = is_same;
        OwnedCef::new(Box::into_raw(context).cast()).unwrap()
    }

    unsafe extern "C" fn fake_profile_context_add_ref(base: *mut cef150::cef_base_ref_counted_t) {
        unsafe { &*base.cast::<FakeContextForIdentity>() }
            .refs
            .fetch_add(1, Ordering::SeqCst);
    }

    unsafe extern "C" fn fake_profile_context_release(
        base: *mut cef150::cef_base_ref_counted_t,
    ) -> i32 {
        let context = unsafe { &*base.cast::<FakeContextForIdentity>() };
        if context.refs.fetch_sub(1, Ordering::SeqCst) == 1 {
            drop(unsafe { Box::from_raw(base.cast::<FakeContextForIdentity>()) });
            PROFILE_CONTEXT_RELEASES.fetch_add(1, Ordering::SeqCst);
            1
        } else {
            0
        }
    }

    unsafe extern "C" fn fake_profile_context_is_same(
        self_: *mut cef150::_cef_request_context_t,
        other: *mut cef150::_cef_request_context_t,
    ) -> i32 {
        let same = unsafe { &*self_.cast::<FakeContextForIdentity>() }.identity
            == unsafe { &*other.cast::<FakeContextForIdentity>() }.identity;
        // Model the pinned CAPI's transferred +1 for a refcounted "other".
        unsafe { release_base(&mut (*other).base.base) };
        i32::from(same)
    }

    #[test]
    fn request_context_identity_check_preserves_registry_reference() {
        PROFILE_CONTEXT_RELEASES.store(0, Ordering::SeqCst);
        let actual = fake_identity_context(17, Some(fake_profile_context_is_same));
        let requested = fake_identity_context(17, None);
        assert!(request_contexts_match(&actual, requested.as_ptr()));
        assert_eq!(
            unsafe { &*requested.as_ptr().cast::<FakeContextForIdentity>() }
                .refs
                .load(Ordering::SeqCst),
            1,
            "the CEF is_same transfer must not consume the profile-owned reference"
        );
        drop(actual);
        drop(requested);
        assert_eq!(PROFILE_CONTEXT_RELEASES.load(Ordering::SeqCst), 2);
    }

    #[test]
    fn request_context_initialized_callback_marks_ready_wakes_and_releases_argument() {
        let shared = Arc::new(RuntimeShared::new(unused_free, None));
        let wake_count = Arc::new(AtomicUsize::new(0));
        let wake_count_for_callback = wake_count.clone();
        *shared.waker.lock().unwrap() = Some(Arc::new(move || {
            wake_count_for_callback.fetch_add(1, Ordering::SeqCst);
        }));
        let (handler, readiness) = new_profile_context_handler(shared);
        let releases = Arc::new(AtomicUsize::new(0));
        let context = Box::new(FakeRequestContext {
            base: cef150::cef_base_ref_counted_t {
                release: Some(fake_context_release),
                ..Default::default()
            },
            releases: releases.clone(),
        });
        let context = Box::into_raw(context).cast::<cef150::_cef_request_context_t>();
        unsafe { on_request_context_initialized(handler, context) };
        assert!(readiness.ready.load(Ordering::Acquire));
        assert_eq!(wake_count.load(Ordering::SeqCst), 1);
        assert_eq!(releases.load(Ordering::SeqCst), 1);
        unsafe { release_base(handler.cast()) };
    }

    #[test]
    fn permission_masks_are_exact_and_requests_list_newest_first() {
        assert_eq!(media_permission_kind(1), Some(PermissionKind::Microphone));
        assert_eq!(media_permission_kind(2), Some(PermissionKind::Camera));
        assert_eq!(
            media_permission_kind(3),
            Some(PermissionKind::CameraAndMicrophone)
        );
        assert_eq!(media_permission_kind(4), None);
        assert_eq!(media_permission_kind(5), None);
        assert_eq!(
            origin_key("HTTPS://Example.Test/path?q=1"),
            Some("https://example.test".into())
        );
        assert_eq!(origin_key("file:///tmp/a"), None);
        assert!(!same_origin("opaque:", "opaque:"));

        unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}
        let shared = RuntimeShared::new(unused_free, None);
        for (id, origin) in [
            (PermissionRequestId(41), "https://old.test"),
            (PermissionRequestId(42), "https://new.test"),
        ] {
            assert!(shared
                .permissions
                .insert(PendingPermissionRecord {
                    projection: PendingPermission {
                        id,
                        browser_id: BrowserId(8),
                        document_version: 3,
                        origin: origin.into(),
                        kind: PermissionKind::Geolocation,
                        prompt_id: Some(id.0),
                        frame_id: None,
                        is_main_frame: None,
                        requested_mask: CEF_PERMISSION_TYPE_GEOLOCATION,
                    },
                    callback: test_permission_callback(),
                })
                .is_ok());
        }
        // The store owns callbacks too; drain them to release the fake objects.
        let listed = shared.permissions.snapshots();
        assert_eq!(
            listed.iter().map(|item| item.id).collect::<Vec<_>>(),
            vec![PermissionRequestId(42), PermissionRequestId(41)]
        );
        for value in 43..49 {
            assert!(shared
                .permissions
                .insert(PendingPermissionRecord {
                    projection: PendingPermission {
                        id: PermissionRequestId(value),
                        browser_id: BrowserId(8),
                        document_version: 3,
                        origin: "https://new.test".into(),
                        kind: PermissionKind::Geolocation,
                        prompt_id: Some(value),
                        frame_id: None,
                        is_main_frame: None,
                        requested_mask: CEF_PERMISSION_TYPE_GEOLOCATION
                    },
                    callback: test_permission_callback(),
                })
                .is_ok());
        }
        let over_limit = PendingPermissionRecord {
            projection: PendingPermission {
                id: PermissionRequestId(49),
                browser_id: BrowserId(8),
                document_version: 3,
                origin: "https://new.test".into(),
                kind: PermissionKind::Geolocation,
                prompt_id: Some(49),
                frame_id: None,
                is_main_frame: None,
                requested_mask: CEF_PERMISSION_TYPE_GEOLOCATION,
            },
            callback: test_permission_callback(),
        };
        assert!(shared.permissions.insert(over_limit).is_err());
        assert_eq!(shared.permissions.snapshots().len(), 8);
        drop(shared.permissions.cancel_browser(BrowserId(8)));
    }

    #[repr(C)]
    struct TestPermissionCallback {
        interface: cef150::_cef_permission_prompt_callback_t,
        refs: AtomicUsize,
    }

    impl TestPermissionCallback {
        fn new() -> Self {
            let mut value = Self {
                interface: cef150::_cef_permission_prompt_callback_t::default(),
                refs: AtomicUsize::new(1),
            };
            value.interface.base.release = Some(test_permission_release);
            value.interface.base.add_ref = Some(test_permission_add_ref);
            value.interface.base.has_one_ref = Some(test_permission_has_one_ref);
            value.interface.base.has_at_least_one_ref = Some(test_permission_has_refs);
            value.interface.cont = Some(test_permission_continue);
            value
        }
    }

    static TEST_PERMISSION_RESULT: AtomicUsize = AtomicUsize::new(usize::MAX);
    static TEST_PERMISSION_CONTINUES: AtomicUsize = AtomicUsize::new(0);
    static TEST_PERMISSION_RELEASES: AtomicUsize = AtomicUsize::new(0);
    /// These tests share process-wide callback counters and run in parallel by
    /// default; serialise only the ones that reset and assert on them.
    static TEST_PERMISSION_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
    fn test_permission_callback() -> PermissionCallback {
        let raw = Box::into_raw(Box::new(TestPermissionCallback::new()))
            .cast::<cef150::_cef_permission_prompt_callback_t>();
        PermissionCallback::Geolocation(NonNull::new(raw).unwrap())
    }
    unsafe extern "C" fn test_permission_add_ref(base: *mut cef150::cef_base_ref_counted_t) {
        unsafe { &*base.cast::<TestPermissionCallback>() }
            .refs
            .fetch_add(1, Ordering::SeqCst);
    }
    unsafe extern "C" fn test_permission_release(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
        let object = unsafe { &*base.cast::<TestPermissionCallback>() };
        if object.refs.fetch_sub(1, Ordering::SeqCst) == 1 {
            drop(unsafe { Box::from_raw(base.cast::<TestPermissionCallback>()) });
            TEST_PERMISSION_RELEASES.fetch_add(1, Ordering::SeqCst);
            1
        } else {
            0
        }
    }
    unsafe extern "C" fn test_permission_has_one_ref(
        base: *mut cef150::cef_base_ref_counted_t,
    ) -> i32 {
        i32::from(
            unsafe { &*base.cast::<TestPermissionCallback>() }
                .refs
                .load(Ordering::SeqCst)
                == 1,
        )
    }
    unsafe extern "C" fn test_permission_has_refs(
        base: *mut cef150::cef_base_ref_counted_t,
    ) -> i32 {
        i32::from(
            unsafe { &*base.cast::<TestPermissionCallback>() }
                .refs
                .load(Ordering::SeqCst)
                >= 1,
        )
    }
    unsafe extern "C" fn test_permission_continue(
        _: *mut cef150::_cef_permission_prompt_callback_t,
        result: cef150::cef_permission_request_result_t,
    ) {
        TEST_PERMISSION_RESULT.store(result as usize, Ordering::SeqCst);
        TEST_PERMISSION_CONTINUES.fetch_add(1, Ordering::SeqCst);
    }

    #[test]
    fn permission_callback_is_consumed_once_with_expected_decision() {
        let _guard = TEST_PERMISSION_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        TEST_PERMISSION_RESULT.store(usize::MAX, Ordering::SeqCst);
        TEST_PERMISSION_CONTINUES.store(0, Ordering::SeqCst);
        TEST_PERMISSION_RELEASES.store(0, Ordering::SeqCst);
        test_permission_callback()
            .resolve(PermissionDecision::Dismiss, CEF_PERMISSION_TYPE_GEOLOCATION);
        assert_eq!(
            TEST_PERMISSION_RESULT.load(Ordering::SeqCst),
            cef150::cef_permission_request_result_t_CEF_PERMISSION_RESULT_DISMISS as usize
        );
        assert_eq!(TEST_PERMISSION_CONTINUES.load(Ordering::SeqCst), 1);
        assert_eq!(TEST_PERMISSION_RELEASES.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn explicit_invalidation_dismisses_once_but_engine_dismiss_only_releases() {
        let _guard = TEST_PERMISSION_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        TEST_PERMISSION_RESULT.store(usize::MAX, Ordering::SeqCst);
        TEST_PERMISSION_CONTINUES.store(0, Ordering::SeqCst);
        TEST_PERMISSION_RELEASES.store(0, Ordering::SeqCst);
        let store = PendingPermissionStore::default();
        let make_record = |id, prompt_id| PendingPermissionRecord {
            projection: PendingPermission {
                id: PermissionRequestId(id),
                browser_id: BrowserId(25),
                document_version: 1,
                origin: "https://example.test".into(),
                kind: PermissionKind::Geolocation,
                prompt_id: Some(prompt_id),
                frame_id: None,
                is_main_frame: None,
                requested_mask: CEF_PERMISSION_TYPE_GEOLOCATION,
            },
            callback: test_permission_callback(),
        };
        assert!(store.insert(make_record(81, 901)).is_ok());
        let invalidated = store.cancel_browser(BrowserId(25));
        for record in invalidated {
            record.callback.resolve(
                PermissionDecision::Dismiss,
                record.projection.requested_mask,
            );
        }
        assert!(store.dismiss_prompt(BrowserId(25), 901).is_none());
        assert_eq!(TEST_PERMISSION_CONTINUES.load(Ordering::SeqCst), 1);
        assert_eq!(TEST_PERMISSION_RELEASES.load(Ordering::SeqCst), 1);

        assert!(store.insert(make_record(82, 902)).is_ok());
        drop(store.dismiss_prompt(BrowserId(25), 902));
        assert_eq!(
            TEST_PERMISSION_CONTINUES.load(Ordering::SeqCst),
            1,
            "native CEF dismissal must not complete twice"
        );
        assert_eq!(TEST_PERMISSION_RELEASES.load(Ordering::SeqCst), 2);
    }

    static UNSUPPORTED_PERMISSION_RELEASES: AtomicUsize = AtomicUsize::new(0);
    static UNSUPPORTED_PERMISSION_CANCELS: AtomicUsize = AtomicUsize::new(0);
    #[repr(C)]
    struct FakePermissionBrowser {
        interface: cef150::cef_browser_t,
    }
    #[repr(C)]
    struct FakePermissionFrame {
        interface: cef150::cef_frame_t,
    }
    #[repr(C)]
    struct FakeMediaCallback {
        interface: cef150::_cef_media_access_callback_t,
    }
    unsafe extern "C" fn release_fake_permission_browser(
        base: *mut cef150::cef_base_ref_counted_t,
    ) -> i32 {
        drop(unsafe { Box::from_raw(base.cast::<FakePermissionBrowser>()) });
        UNSUPPORTED_PERMISSION_RELEASES.fetch_add(1, Ordering::SeqCst);
        1
    }
    unsafe extern "C" fn release_fake_permission_frame(
        base: *mut cef150::cef_base_ref_counted_t,
    ) -> i32 {
        drop(unsafe { Box::from_raw(base.cast::<FakePermissionFrame>()) });
        UNSUPPORTED_PERMISSION_RELEASES.fetch_add(1, Ordering::SeqCst);
        1
    }
    unsafe extern "C" fn release_fake_media_callback(
        base: *mut cef150::cef_base_ref_counted_t,
    ) -> i32 {
        drop(unsafe { Box::from_raw(base.cast::<FakeMediaCallback>()) });
        UNSUPPORTED_PERMISSION_RELEASES.fetch_add(1, Ordering::SeqCst);
        1
    }
    unsafe extern "C" fn fake_permission_has_one(_: *mut cef150::cef_base_ref_counted_t) -> i32 {
        1
    }
    unsafe extern "C" fn fake_permission_has_refs(_: *mut cef150::cef_base_ref_counted_t) -> i32 {
        1
    }
    unsafe extern "C" fn fake_permission_browser_id(_: *mut cef150::cef_browser_t) -> i32 {
        17
    }
    unsafe extern "C" fn fake_media_cancel(_: *mut cef150::_cef_media_access_callback_t) {
        UNSUPPORTED_PERMISSION_CANCELS.fetch_add(1, Ordering::SeqCst);
    }

    #[test]
    fn unsupported_media_mask_cancels_and_releases_all_transferred_callback_args() {
        unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}
        UNSUPPORTED_PERMISSION_RELEASES.store(0, Ordering::SeqCst);
        UNSUPPORTED_PERMISSION_CANCELS.store(0, Ordering::SeqCst);
        let shared = Arc::new(RuntimeShared::new(unused_free, None));
        let mut owner = PermissionObject {
            interface: cef150::_cef_permission_handler_t::default(),
            refs: AtomicUsize::new(1),
            shared,
        };
        let mut browser = Box::new(FakePermissionBrowser {
            interface: cef150::cef_browser_t::default(),
        });
        browser.interface.base.release = Some(release_fake_permission_browser);
        browser.interface.base.has_one_ref = Some(fake_permission_has_one);
        browser.interface.base.has_at_least_one_ref = Some(fake_permission_has_refs);
        browser.interface.get_identifier = Some(fake_permission_browser_id);
        let mut frame = Box::new(FakePermissionFrame {
            interface: cef150::cef_frame_t::default(),
        });
        frame.interface.base.release = Some(release_fake_permission_frame);
        frame.interface.base.has_one_ref = Some(fake_permission_has_one);
        frame.interface.base.has_at_least_one_ref = Some(fake_permission_has_refs);
        let mut callback = Box::new(FakeMediaCallback {
            interface: cef150::_cef_media_access_callback_t::default(),
        });
        callback.interface.base.release = Some(release_fake_media_callback);
        callback.interface.base.has_one_ref = Some(fake_permission_has_one);
        callback.interface.base.has_at_least_one_ref = Some(fake_permission_has_refs);
        callback.interface.cancel = Some(fake_media_cancel);

        let result = unsafe {
            on_request_media_permission(
                &mut owner.interface,
                Box::into_raw(browser).cast(),
                Box::into_raw(frame).cast(),
                std::ptr::null(),
                1 << 5,
                Box::into_raw(callback).cast(),
            )
        };
        assert_eq!(result, 1);
        assert_eq!(UNSUPPORTED_PERMISSION_CANCELS.load(Ordering::SeqCst), 1);
        assert_eq!(UNSUPPORTED_PERMISSION_RELEASES.load(Ordering::SeqCst), 3);
    }

    #[test]
    fn duplicate_download_terminal_cannot_cleanup_a_completed_file() {
        use std::fs;
        let root = std::env::temp_dir().join(format!(
            "crab-cef-download-terminal-{}-{}",
            std::process::id(),
            NEXT_PERMISSION_REQUEST_ID.fetch_add(1, Ordering::Relaxed)
        ));
        let store = crate::downloads::DownloadStore::new(&root).unwrap();
        let state = DownloadRuntimeState {
            store: Some(store),
            ledger: Mutex::new(crate::downloads::DownloadLedger::new()),
            store_error: None,
        };
        let key = crate::downloads::DownloadKey {
            browser_id: 17,
            download_id: 5,
        };
        let path = state
            .store
            .as_ref()
            .unwrap()
            .destination(key, "result.txt")
            .unwrap();
        fs::write(&path, b"completed").unwrap();
        {
            let mut ledger = state.ledger.lock().unwrap();
            ledger.observe(key, "result.txt", 9, Some(9));
            ledger.set_destination(key, path.clone());
        }
        assert_eq!(
            apply_download_terminal(
                &state,
                key,
                "result.txt".into(),
                9,
                Some(9),
                crate::downloads::DownloadTerminal::Complete
            ),
            Some(None)
        );
        assert_eq!(
            apply_download_terminal(
                &state,
                key,
                "result.txt".into(),
                0,
                Some(9),
                crate::downloads::DownloadTerminal::Canceled
            ),
            None
        );
        assert_eq!(
            apply_download_terminal(
                &state,
                key,
                "result.txt".into(),
                0,
                Some(9),
                crate::downloads::DownloadTerminal::Canceled
            ),
            None
        );
        assert_eq!(fs::read(&path).unwrap(), b"completed");
        drop(state);
        let _ = fs::remove_dir_all(root);
    }
    use std::sync::atomic::{AtomicUsize, Ordering};

    #[derive(Default)]
    struct DialogCallbackCounters {
        references: AtomicUsize,
        released: AtomicUsize,
        continued: AtomicUsize,
        last_success: AtomicBool,
    }

    #[repr(C)]
    struct FakeJsDialogCallback {
        interface: cef150::_cef_jsdialog_callback_t,
        references: AtomicUsize,
        counters: &'static DialogCallbackCounters,
    }

    unsafe extern "C" fn fake_dialog_add_ref(base: *mut cef150::cef_base_ref_counted_t) {
        let fake = unsafe { &*base.cast::<FakeJsDialogCallback>() };
        fake.references.fetch_add(1, Ordering::SeqCst);
        fake.counters.references.fetch_add(1, Ordering::SeqCst);
    }

    unsafe extern "C" fn fake_dialog_release(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
        let pointer = base.cast::<FakeJsDialogCallback>();
        let fake = unsafe { &*pointer };
        let remaining = fake.references.fetch_sub(1, Ordering::SeqCst) - 1;
        fake.counters.references.fetch_sub(1, Ordering::SeqCst);
        if remaining == 0 {
            let fake = unsafe { Box::from_raw(pointer) };
            fake.counters.released.fetch_add(1, Ordering::SeqCst);
            1
        } else {
            0
        }
    }

    unsafe extern "C" fn fake_dialog_has_one_ref(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
        i32::from(
            unsafe { &*base.cast::<FakeJsDialogCallback>() }
                .references
                .load(Ordering::SeqCst)
                == 1,
        )
    }

    unsafe extern "C" fn fake_dialog_has_refs(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
        i32::from(
            unsafe { &*base.cast::<FakeJsDialogCallback>() }
                .references
                .load(Ordering::SeqCst)
                >= 1,
        )
    }

    unsafe extern "C" fn fake_dialog_continue(
        self_: *mut cef150::_cef_jsdialog_callback_t,
        success: i32,
        _user_input: *const cef150::cef_string_t,
    ) {
        let fake = unsafe { &*self_.cast::<FakeJsDialogCallback>() };
        fake.counters
            .last_success
            .store(success != 0, Ordering::SeqCst);
        fake.counters.continued.fetch_add(1, Ordering::SeqCst);
    }

    fn fake_dialog_callback(
        counters: &'static DialogCallbackCounters,
    ) -> *mut cef150::_cef_jsdialog_callback_t {
        counters.references.fetch_add(1, Ordering::SeqCst);
        let mut fake = Box::new(FakeJsDialogCallback {
            interface: cef150::_cef_jsdialog_callback_t::default(),
            references: AtomicUsize::new(1),
            counters,
        });
        fake.interface.base.add_ref = Some(fake_dialog_add_ref);
        fake.interface.base.release = Some(fake_dialog_release);
        fake.interface.base.has_one_ref = Some(fake_dialog_has_one_ref);
        fake.interface.base.has_at_least_one_ref = Some(fake_dialog_has_refs);
        fake.interface.cont = Some(fake_dialog_continue);
        Box::into_raw(fake).cast()
    }

    fn fake_pending_dialog(
        browser_id: BrowserId,
        kind: PageDialogKind,
        counters: &'static DialogCallbackCounters,
    ) -> PendingDialogRecord {
        PendingDialogRecord {
            projection: PendingPageDialog {
                id: next_pending_dialog_id().unwrap(),
                browser_id,
                kind,
                origin: "https://example.test/".into(),
                message: "Leave page?".into(),
                default_prompt_text: String::new(),
            },
            callback: PendingJsDialogCallback::take_owned(
                OwnedCef::new(fake_dialog_callback(counters)).unwrap(),
            ),
        }
    }

    #[test]
    fn safe_storage_policy_only_adds_mock_keychain_for_disposable_profile() {
        let args = vec!["CrabRustBrowser".into(), "--profile=disposable".into()];
        assert_eq!(
            apply_safe_storage_policy(&args, SafeStoragePolicy::SystemKeychain),
            args
        );

        let mock = apply_safe_storage_policy(&args, SafeStoragePolicy::DisposableMockKeychain);
        assert_eq!(mock.len(), args.len() + 1);
        assert_eq!(mock.last().unwrap(), "--use-mock-keychain");

        let explicitly_set = vec!["CrabRustBrowser".into(), "--use-mock-keychain".into()];
        assert_eq!(
            apply_safe_storage_policy(&explicitly_set, SafeStoragePolicy::DisposableMockKeychain),
            explicitly_set
        );
    }

    #[test]
    fn dialog_answers_are_kind_specific_and_stay_is_a_cancellable_close() {
        let id = PendingDialogId(19);
        assert!(
            dialog_answer(id, PageDialogKind::Alert, PageDialogDecision::Acknowledge)
                .unwrap()
                .success
        );
        assert!(dialog_answer(id, PageDialogKind::Alert, PageDialogDecision::Dismiss).is_err());
        assert!(dialog_answer(
            id,
            PageDialogKind::Confirm,
            PageDialogDecision::SubmitPrompt("x".into())
        )
        .is_err());
        assert!(dialog_answer(id, PageDialogKind::Prompt, PageDialogDecision::Accept).is_err());
        let prompt = dialog_answer(
            id,
            PageDialogKind::Prompt,
            PageDialogDecision::SubmitPrompt("draft answer".into()),
        )
        .unwrap();
        assert!(prompt.success);
        assert_eq!(prompt.prompt_text.as_deref(), Some("draft answer"));
        let stay = dialog_answer(
            id,
            PageDialogKind::BeforeUnload { is_reload: false },
            PageDialogDecision::Stay,
        )
        .unwrap();
        assert!(!stay.success);
        assert!(stay.stay_before_unload);
    }

    #[test]
    fn pending_dialog_callback_is_retained_then_consumed_or_cancelled_exactly_once() {
        static CALLBACKS: DialogCallbackCounters = DialogCallbackCounters {
            references: AtomicUsize::new(0),
            released: AtomicUsize::new(0),
            continued: AtomicUsize::new(0),
            last_success: AtomicBool::new(false),
        };
        CALLBACKS.references.store(0, Ordering::SeqCst);
        CALLBACKS.released.store(0, Ordering::SeqCst);
        CALLBACKS.continued.store(0, Ordering::SeqCst);
        CALLBACKS.last_success.store(false, Ordering::SeqCst);

        let store = PendingDialogStore::default();
        let browser = BrowserId(47);
        let record = fake_pending_dialog(
            browser,
            PageDialogKind::BeforeUnload { is_reload: false },
            &CALLBACKS,
        );
        let id = record.projection.id;
        store.insert(record);
        assert_eq!(CALLBACKS.references.load(Ordering::SeqCst), 1);
        assert_eq!(CALLBACKS.references.load(Ordering::SeqCst), 1);

        assert!(dialog_answer(
            id,
            PageDialogKind::BeforeUnload { is_reload: false },
            PageDialogDecision::Accept
        )
        .is_err());
        assert!(
            store.get(id).is_some(),
            "a mismatched answer must not consume the request"
        );

        let record = store.take(id).unwrap();
        record.callback.continue_with(false, None);
        drop(record);
        assert!(
            store.take(id).is_none(),
            "one-shot IDs cannot be resolved twice"
        );
        assert_eq!(CALLBACKS.continued.load(Ordering::SeqCst), 1);
        assert!(!CALLBACKS.last_success.load(Ordering::SeqCst));
        assert_eq!(CALLBACKS.references.load(Ordering::SeqCst), 0);
        assert_eq!(CALLBACKS.released.load(Ordering::SeqCst), 1);

        let record = fake_pending_dialog(BrowserId(48), PageDialogKind::Prompt, &CALLBACKS);
        store.insert(record);
        let cancelled = store.cancel_browser(BrowserId(48));
        assert_eq!(cancelled.len(), 1);
        drop(cancelled); // Reset/close releases its ref without stale completion.
        assert_eq!(CALLBACKS.continued.load(Ordering::SeqCst), 1);
        assert_eq!(CALLBACKS.references.load(Ordering::SeqCst), 0);
        assert_eq!(CALLBACKS.released.load(Ordering::SeqCst), 2);
    }

    #[test]
    fn before_unload_reset_clears_close_latch_and_emits_one_async_cancellation() {
        unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}
        static CALLBACKS: DialogCallbackCounters = DialogCallbackCounters {
            references: AtomicUsize::new(0),
            released: AtomicUsize::new(0),
            continued: AtomicUsize::new(0),
            last_success: AtomicBool::new(false),
        };
        CALLBACKS.references.store(0, Ordering::SeqCst);
        CALLBACKS.released.store(0, Ordering::SeqCst);
        CALLBACKS.continued.store(0, Ordering::SeqCst);
        CALLBACKS.last_success.store(false, Ordering::SeqCst);
        let shared = RuntimeShared::new(unused_free, None);
        let browser = BrowserId(91);
        assert!(shared.begin_close_request(browser));
        let record = fake_pending_dialog(
            browser,
            PageDialogKind::BeforeUnload { is_reload: false },
            &CALLBACKS,
        );
        let dialog_id = record.projection.id;
        shared.dialogs.insert(record);

        cancel_pending_dialogs(&shared, browser, true);
        assert!(shared.dialogs.get(dialog_id).is_none());
        assert_eq!(shared.take_cancelled_close_requests(), vec![browser]);
        assert!(
            shared.begin_close_request(browser),
            "reset must allow a future close attempt"
        );
        assert!(shared.take_cancelled_close_requests().is_empty());
        assert_eq!(CALLBACKS.continued.load(Ordering::SeqCst), 0);
        assert_eq!(CALLBACKS.references.load(Ordering::SeqCst), 0);
        assert_eq!(CALLBACKS.released.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn rect_validation_rejects_nonfinite_and_empty_viewports() {
        assert!(Rect {
            x: 0.0,
            y: 0.0,
            width: 1.0,
            height: 1.0
        }
        .is_valid());
        assert!(!Rect {
            x: f64::NAN,
            ..Rect::default()
        }
        .is_valid());
        assert!(!Rect {
            y: f64::INFINITY,
            ..Rect::default()
        }
        .is_valid());
        assert!(!Rect {
            width: 0.0,
            ..Rect::default()
        }
        .is_valid());
        assert!(!Rect {
            height: -1.0,
            ..Rect::default()
        }
        .is_valid());
    }

    #[test]
    fn appkit_child_frame_respects_parent_origin_and_flip_direction() {
        let parent_bounds = (31.0, 47.0, 800.0, 600.0);
        let rune_rect = (20.0, 30.0, 300.0, 200.0);
        assert_eq!(appkit_origin(parent_bounds, true, rune_rect), (51.0, 77.0));
        assert_eq!(
            appkit_origin(parent_bounds, false, rune_rect),
            (51.0, 417.0)
        );
        assert_eq!(rune_rect.2, 300.0);
        assert_eq!(rune_rect.3, 200.0);
    }

    #[test]
    fn callback_owned_cef_argument_is_released_on_drop() {
        #[repr(C)]
        struct FakeCefObject {
            base: cef150::cef_base_ref_counted_t,
            releases: &'static AtomicUsize,
        }
        unsafe extern "C" fn release(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
            let object = unsafe { Box::from_raw(base.cast::<FakeCefObject>()) };
            object.releases.fetch_add(1, Ordering::SeqCst);
            1
        }

        static RELEASES: AtomicUsize = AtomicUsize::new(0);
        RELEASES.store(0, Ordering::SeqCst);
        let mut object = Box::new(FakeCefObject {
            base: cef150::cef_base_ref_counted_t::default(),
            releases: &RELEASES,
        });
        object.base.release = Some(release);
        let owned = OwnedCef::new(Box::into_raw(object)).unwrap();
        drop(owned);
        assert_eq!(RELEASES.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn transferred_ref_does_not_consume_runtime_owned_root() {
        unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}
        let shared = Arc::new(RuntimeShared::new(unused_free, None));
        let process = new_browser_process(shared);
        let base = unsafe { &mut (*process).interface.base };
        unsafe { process_add_ref(base) }; // CEF argument transfer +1
        assert_eq!(unsafe { process_release(base) }, 0); // simulated CEF consumption
        assert_eq!(unsafe { process_has_one_ref(base) }, 1); // RuntimeCore still owns +1
        assert_eq!(unsafe { process_release(base) }, 1); // RuntimeCore teardown
    }

    #[test]
    fn osr_frame_slot_is_latest_wins_and_is_cleared_on_take_and_close() {
        use crate::osr::frame_size;

        let shared = RuntimeShared::new(unused_console_string_free, None);
        let viewport = OsrViewport::new(4, 2, 2.0).unwrap();
        let browser = BrowserId(77);

        // A paint for a browser that is not windowless is ignored.
        shared.store_osr_frame(browser, 8, 4, &[1; 128]);
        assert!(shared.take_osr_frame(browser).is_none());

        shared.register_osr_browser(browser, viewport);
        assert_eq!(shared.osr_viewport(browser), Some(viewport));
        assert_eq!(frame_size(viewport), Ok(128));
        shared.store_osr_frame(browser, 8, 4, &[1; 128]);
        shared.store_osr_frame(browser, 8, 4, &[2; 128]);
        let frame = shared.take_osr_frame(browser).expect("painted frame");
        assert_eq!(frame.width, 8);
        assert_eq!(frame.height, 4);
        assert_eq!(frame.stride, 32);
        assert!(frame.bgra.iter().all(|byte| *byte == 2));
        assert!(shared.take_osr_frame(browser).is_none());

        // A paint of the wrong length, or for a bad size, is dropped.
        shared.store_osr_frame(browser, 8, 4, &[3; 127]);
        shared.store_osr_frame(browser, 0, 4, &[3; 128]);
        assert!(shared.take_osr_frame(browser).is_none());

        // Closing drops the slot, the viewport and the windowless marker.
        shared.store_osr_frame(browser, 8, 4, &[4; 128]);
        shared.finish_close(browser);
        assert!(shared.take_osr_frame(browser).is_none());
        assert_eq!(shared.osr_viewport(browser), None);
        assert!(!shared.is_osr_browser(browser));
    }

    #[test]
    fn osr_popup_paint_is_composed_over_the_view_and_dropped_on_hide() {
        let shared = RuntimeShared::new(unused_console_string_free, None);
        let viewport = OsrViewport::new(4, 2, 2.0).unwrap();
        let browser = BrowserId(79);
        shared.register_osr_browser(browser, viewport);

        // The popup rect is view DIP (1, 0, 2, 2); at 2x it lands at pixel
        // (2, 0) and its 4x4 paint covers columns 2..6 of the 8x4 view.
        shared.set_osr_popup_shown(browser, true);
        shared.store_osr_popup_size(browser, crate::osr::OsrRect::new(1, 0, 2, 2));
        shared.store_osr_popup_frame(browser, 4, 4, &[9; 64]);
        shared.store_osr_frame(browser, 8, 4, &[1; 128]);
        let frame = shared.take_osr_frame(browser).expect("composed frame");
        for y in 0..4usize {
            for x in 0..8usize {
                let expected = if (2..6).contains(&x) { 9 } else { 1 };
                assert_eq!(
                    frame.bgra[y * frame.stride + x * 4],
                    expected,
                    "pixel ({x}, {y})"
                );
            }
        }

        // Hiding drops the popup, so the next view paint stays untouched.
        shared.set_osr_popup_shown(browser, false);
        shared.store_osr_frame(browser, 8, 4, &[2; 128]);
        let frame = shared.take_osr_frame(browser).expect("plain frame");
        assert!(frame.bgra.iter().all(|byte| *byte == 2));
    }

    #[test]
    fn osr_ime_ranges_are_latest_wins_and_windowless_only() {
        let shared = RuntimeShared::new(unused_console_string_free, None);
        let browser = BrowserId(78);
        let first =
            crate::osr::OsrImeRange::new((0, 1), vec![crate::osr::OsrRect::new(1, 2, 3, 4)]);
        let second =
            crate::osr::OsrImeRange::new((1, 1), vec![crate::osr::OsrRect::new(5, 6, 7, 8)]);

        // A report arriving for a browser that is not windowless is ignored:
        // that browser's input method belongs to its native view.
        shared.store_osr_ime_range(browser, first.clone());
        assert_eq!(shared.osr_ime_range(browser), None);

        shared.register_osr_browser(browser, OsrViewport::new(4, 2, 2.0).unwrap());
        shared.store_osr_ime_range(browser, first.clone());
        assert_eq!(shared.osr_ime_range(browser), Some(first));
        // Latest wins rather than merging: the older range never resurfaces.
        shared.store_osr_ime_range(browser, second.clone());
        assert_eq!(shared.osr_ime_range(browser), Some(second));

        // Closing drops the range with the rest of the browser's OSR state.
        shared.finish_close(browser);
        assert_eq!(shared.osr_ime_range(browser), None);
    }

    #[test]
    fn osr_pending_viewport_answers_before_the_browser_id_is_known() {
        let shared = RuntimeShared::new(unused_console_string_free, None);
        let viewport = OsrViewport::new(640, 480, 1.0).unwrap();

        shared.set_pending_osr_viewport(Some(viewport));
        assert_eq!(shared.osr_viewport(BrowserId(5)), Some(viewport));
        shared.register_osr_browser(BrowserId(5), viewport);
        assert_eq!(shared.osr_viewport(BrowserId(5)), Some(viewport));
        // Registering consumed the pending value: unknown browsers get nothing.
        assert_eq!(shared.osr_viewport(BrowserId(6)), None);
    }

    #[test]
    fn osr_resize_updates_the_viewport_that_get_view_rect_answers() {
        let shared = RuntimeShared::new(unused_console_string_free, None);
        let browser = BrowserId(79);
        let first = OsrViewport::new(400, 300, 2.0).unwrap();
        shared.register_osr_browser(browser, first);
        assert_eq!(shared.osr_viewport(browser), Some(first));

        let second = OsrViewport::new(800, 600, 2.0).unwrap();
        assert_eq!(shared.set_osr_viewport(browser, second), Some(first));
        assert_eq!(shared.osr_viewport(browser), Some(second));
        assert_eq!(
            shared.osr_viewport(browser).unwrap().view_rect(),
            (0, 0, 800, 600)
        );

        // A close drops the resized viewport with the browser.
        shared.finish_close(browser);
        assert_eq!(shared.osr_viewport(browser), None);
    }

    #[test]
    fn osr_key_layout_maps_phase_and_character() {
        let down = OsrKeyEvent::new(0x41, crate::osr::modifiers::SHIFT);
        let layout = cef_key_event(down, OsrKeyPhase::Down);
        assert_eq!(layout.size, core::mem::size_of::<cef150::cef_key_event_t>());
        assert_eq!(
            layout.type_,
            cef150::cef_key_event_type_t_KEYEVENT_RAWKEYDOWN
        );
        assert_eq!(layout.windows_key_code, 0x41);
        assert_eq!(layout.modifiers, crate::osr::modifiers::SHIFT);
        assert_eq!(layout.character, 0);
        assert_eq!(layout.is_system_key, 0);
        assert_eq!(layout.focus_on_editable_field, 0);

        let editable = OsrKeyEvent {
            focus_on_editable_field: true,
            ..down
        };
        assert_eq!(
            cef_key_event(editable, OsrKeyPhase::Down).focus_on_editable_field,
            1
        );

        let typed = OsrKeyEvent::character('A', 0x41, crate::osr::modifiers::SHIFT).unwrap();
        let layout = cef_key_event(typed, OsrKeyPhase::Char);
        assert_eq!(layout.type_, cef150::cef_key_event_type_t_KEYEVENT_CHAR);
        assert_eq!(layout.character, b'A' as u16);
        assert_eq!(layout.unmodified_character, b'A' as u16);

        let layout = cef_key_event(down, OsrKeyPhase::Up);
        assert_eq!(layout.type_, cef150::cef_key_event_type_t_KEYEVENT_KEYUP);
    }

    #[test]
    fn osr_mouse_layout_stays_in_view_dip() {
        let event = OsrMouseEvent::new(123, 456).with_modifiers(crate::osr::modifiers::LEFT_BUTTON);
        let layout = cef_mouse_event(event);
        assert_eq!(layout.x, 123);
        assert_eq!(layout.y, 456);
        assert_eq!(layout.modifiers, crate::osr::modifiers::LEFT_BUTTON);
    }

    #[test]
    fn osr_browser_completes_close_without_an_embedded_view() {
        let shared = RuntimeShared::new(unused_console_string_free, None);
        let browser = BrowserId(78);
        assert!(!shared.mark_close_ready(browser));
        shared.register_osr_browser(browser, OsrViewport::new(8, 8, 1.0).unwrap());
        assert!(shared.mark_close_ready(browser));
        assert!(shared.is_close_ready(browser));
    }

    #[test]
    fn do_close_readiness_persists_until_before_close_and_deduplicates_views() {
        unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}
        let shared = RuntimeShared::new(unused_free, None);
        let first = BrowserId(3);
        let second = BrowserId(8);
        assert!(shared.begin_close_request(first));
        assert!(!shared.begin_close_request(first));
        assert!(!shared.mark_close_ready(first));
        shared.register_embedded_view(first);
        shared.register_embedded_view(second);
        assert!(shared.mark_close_ready(second));
        assert!(shared.mark_close_ready(first));
        assert!(shared.mark_close_ready(first));
        assert_eq!(shared.close_ready_ids(), vec![first, second]);
        assert!(shared.is_close_ready(first));
        assert!(expected_detached_view(&shared, first, false));
        assert!(!expected_detached_view(&shared, first, true));
        assert!(!expected_detached_view(&shared, BrowserId(99), false));

        shared.finish_close(first);
        assert!(!shared.is_close_ready(first));
        assert!(!expected_detached_view(&shared, first, false));
        assert_eq!(shared.close_ready_ids(), vec![second]);
    }

    #[test]
    fn loading_observation_uses_only_measured_callback_values() {
        let mut snapshot = BrowserSnapshot {
            progress: 0.73,
            ..BrowserSnapshot::default()
        };
        apply_load_failure(
            &mut snapshot,
            -105,
            "name not resolved".into(),
            "https://offline.example/".into(),
        );
        assert!(apply_loading_progress(&mut snapshot, 0.42));
        assert_eq!(snapshot.progress, 0.42);

        for invalid in [f64::NAN, f64::INFINITY, -0.01, 1.01] {
            assert!(!apply_loading_progress(&mut snapshot, invalid));
            assert_eq!(snapshot.progress, 0.42);
        }

        apply_loading_state(&mut snapshot, true, true, false);
        assert_eq!(snapshot.progress, 0.0);
        assert_eq!(snapshot.failure, None);
        assert_eq!(snapshot.error, None);
        assert!(snapshot.loading);
        assert!(snapshot.can_go_back);
        assert!(!snapshot.can_go_forward);

        assert!(apply_loading_progress(&mut snapshot, 0.91));
        apply_loading_state(&mut snapshot, false, true, true);
        assert_eq!(snapshot.progress, 0.91);
        assert!(!snapshot.loading);
        assert!(snapshot.can_go_forward);
    }

    #[test]
    fn main_frame_failure_projection_preserves_cef_code_text_and_url() {
        let mut snapshot = BrowserSnapshot::default();
        apply_load_failure(
            &mut snapshot,
            -105,
            "name not resolved".into(),
            "https://offline.example/page".into(),
        );
        assert_eq!(snapshot.error.as_deref(), Some("name not resolved"));
        assert_eq!(
            snapshot.failure,
            Some(BrowserFailure {
                code: -105,
                message: "name not resolved".into(),
                url: "https://offline.example/page".into(),
            })
        );
    }

    #[test]
    fn on_load_error_ignores_aborted_handoff_but_keeps_real_main_frame_failure() {
        static RELEASES: AtomicUsize = AtomicUsize::new(0);
        #[repr(C)]
        struct FakeBrowser {
            interface: cef150::_cef_browser_t,
        }
        #[repr(C)]
        struct FakeFrame {
            interface: cef150::_cef_frame_t,
        }
        unsafe extern "C" fn release_browser(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
            drop(unsafe { Box::from_raw(base.cast::<FakeBrowser>()) });
            RELEASES.fetch_add(1, Ordering::SeqCst);
            1
        }
        unsafe extern "C" fn release_frame(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
            drop(unsafe { Box::from_raw(base.cast::<FakeFrame>()) });
            RELEASES.fetch_add(1, Ordering::SeqCst);
            1
        }
        unsafe extern "C" fn browser_identifier(_: *mut cef150::_cef_browser_t) -> i32 {
            321
        }
        unsafe extern "C" fn main_frame(_: *mut cef150::_cef_frame_t) -> i32 {
            1
        }
        unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}
        fn args() -> (*mut cef150::_cef_browser_t, *mut cef150::_cef_frame_t) {
            let mut browser = Box::new(FakeBrowser {
                interface: cef150::_cef_browser_t::default(),
            });
            browser.interface.base.release = Some(release_browser);
            browser.interface.get_identifier = Some(browser_identifier);
            let mut frame = Box::new(FakeFrame {
                interface: cef150::_cef_frame_t::default(),
            });
            frame.interface.base.release = Some(release_frame);
            frame.interface.is_main = Some(main_frame);
            (Box::into_raw(browser).cast(), Box::into_raw(frame).cast())
        }
        fn cef_string(value: &str) -> (Vec<u16>, cef150::cef_string_t) {
            let mut units = value.encode_utf16().collect::<Vec<_>>();
            let raw = cef150::cef_string_t {
                str_: units.as_mut_ptr(),
                length: units.len(),
                dtor: None,
            };
            (units, raw)
        }

        RELEASES.store(0, Ordering::SeqCst);
        let shared = Arc::new(RuntimeShared::new(unused_free, None));
        let id = BrowserId(321);
        let initial = BrowserSnapshot {
            url: "https://page.test/".into(),
            title: "Page A".into(),
            document_version: 7,
            error: None,
            failure: None,
            ..BrowserSnapshot::default()
        };
        shared.snapshots.lock().unwrap().insert(id, initial.clone());
        let load = Box::new(LoadObject {
            interface: cef150::cef_load_handler_t::default(),
            refs: AtomicUsize::new(1),
            shared: shared.clone(),
        });
        let load_ptr = Box::into_raw(load);
        let (browser, frame) = args();
        let (_error_units, mut error_text) = cef_string("net::ERR_ABORTED");
        let (_failed_units, mut failed_url) = cef_string("https://download.test/file.bin");
        unsafe {
            on_load_error(
                &mut (*load_ptr).interface,
                browser,
                frame,
                cef150::cef_errorcode_t_ERR_ABORTED,
                &mut error_text,
                &mut failed_url,
            );
        }
        assert_eq!(shared.snapshots.lock().unwrap().get(&id), Some(&initial));
        assert_eq!(
            RELEASES.load(Ordering::SeqCst),
            2,
            "ignored error still releases both CEF callback references"
        );

        let (browser, frame) = args();
        let (_error_units, mut error_text) = cef_string("name not resolved");
        let (_failed_units, mut failed_url) = cef_string("https://offline.test/");
        unsafe {
            on_load_error(
                &mut (*load_ptr).interface,
                browser,
                frame,
                -105,
                &mut error_text,
                &mut failed_url,
            );
        }
        let state = shared.snapshots.lock().unwrap().get(&id).cloned().unwrap();
        assert_eq!(
            state.failure.as_ref().map(|failure| failure.code),
            Some(-105)
        );
        assert_eq!(state.url, "https://offline.test/");
        assert_eq!(RELEASES.load(Ordering::SeqCst), 4);
        drop(unsafe { Box::from_raw(load_ptr) });
    }

    #[test]
    fn host_observation_projects_measured_mute_and_zoom_values() {
        unsafe extern "C" fn muted(_: *mut cef150::_cef_browser_host_t) -> i32 {
            1
        }
        unsafe extern "C" fn zoom_level(_: *mut cef150::_cef_browser_host_t) -> f64 {
            2.0
        }

        let mut host = cef150::_cef_browser_host_t::default();
        host.is_audio_muted = Some(muted);
        host.get_zoom_level = Some(zoom_level);
        let host_pointer = (&host as *const cef150::_cef_browser_host_t).cast_mut();
        let measured = observe_cef_host(&host, host_pointer).unwrap();
        assert!(measured.0);
        assert!((measured.1.unwrap() - 1.44).abs() < 1e-12);

        host.is_audio_muted = None;
        assert!(matches!(
            observe_cef_host(&host, host_pointer),
            Err(CefError::BrowserCreationFailed)
        ));
    }

    #[test]
    fn zoom_level_conversion_rejects_unrepresentable_factors() {
        assert_eq!(zoom_factor_from_level(0.0), Some(1.0));
        assert_eq!(zoom_factor_from_level(1.0), Some(1.2));
        assert!((zoom_factor_from_level(-1.0).unwrap() - 1.0 / 1.2).abs() < 1e-12);
        assert_eq!(zoom_factor_from_level(f64::NAN), None);
        assert_eq!(zoom_factor_from_level(f64::INFINITY), None);
        assert_eq!(zoom_factor_from_level(10_000.0), None);
    }

    fn test_page_request(browser: BrowserId) -> PageTextRequest {
        PageTextRequest {
            browser,
            max_bytes: 16,
            offset: 0,
            mutation_gen: None,
            include_option_lists: false,
            timeout: Duration::from_secs(1),
        }
    }

    fn insert_test_page_request(
        shared: &RuntimeShared,
        browser: BrowserId,
        id: PageTextRequestId,
        nonce: &str,
        deadline: Instant,
    ) {
        shared.snapshots.lock().unwrap().insert(
            browser,
            BrowserSnapshot {
                url: "https://fixture.invalid/page".into(),
                title: "fixture".into(),
                document_version: 3,
                ..BrowserSnapshot::default()
            },
        );
        shared
            .page_text_ids
            .lock()
            .unwrap()
            .insert(id, nonce.into());
        shared.page_text_pending.lock().unwrap().insert(
            nonce.into(),
            PendingPageText {
                id,
                request: test_page_request(browser),
                start_url: "https://fixture.invalid/page".into(),
                start_frame_identifier: "main-frame".into(),
                document_version: 3,
                deadline,
            },
        );
    }

    #[test]
    fn page_text_timeout_is_one_shot_and_removes_nonce_routing() {
        unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}
        let shared = RuntimeShared::new(unused_free, None);
        let browser = BrowserId(301);
        let request_id = PageTextRequestId(41);
        insert_test_page_request(
            &shared,
            browser,
            request_id,
            "late-timeout",
            Instant::now() - Duration::from_millis(1),
        );

        expire_page_text_requests(&shared, Instant::now());
        assert!(!shared
            .page_text_pending
            .lock()
            .unwrap()
            .contains_key("late-timeout"));
        assert!(!shared
            .page_text_ids
            .lock()
            .unwrap()
            .contains_key(&request_id));
        assert_eq!(
            shared.page_text_results.lock().unwrap().remove(&request_id),
            Some(Err(CefError::PageTextTimedOut(request_id)))
        );
        finish_page_text_nonce(
            &shared,
            browser,
            "late-timeout",
            Ok(page_text::ParsedPageText {
                total_bytes: 2,
                offset: 0,
                mutation_gen: 0,
                text: "ok".into(),
            }),
        );
        assert!(shared.page_text_results.lock().unwrap().is_empty());
    }

    #[test]
    fn navigation_cancels_pending_page_text_and_late_report_is_ignored() {
        unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}
        let shared = RuntimeShared::new(unused_free, None);
        let browser = BrowserId(302);
        let request_id = PageTextRequestId(42);
        insert_test_page_request(
            &shared,
            browser,
            request_id,
            "cancel-on-nav",
            Instant::now() + Duration::from_secs(5),
        );
        begin_document_navigation(&shared, browser);
        assert!(!shared
            .page_text_pending
            .lock()
            .unwrap()
            .contains_key("cancel-on-nav"));
        assert_eq!(
            shared.page_text_results.lock().unwrap().remove(&request_id),
            Some(Err(CefError::PageDocumentChanged(request_id)))
        );
        finish_page_text_nonce(
            &shared,
            browser,
            "cancel-on-nav",
            Ok(page_text::ParsedPageText {
                total_bytes: 4,
                offset: 0,
                mutation_gen: 0,
                text: "late".into(),
            }),
        );
        assert!(shared.page_text_results.lock().unwrap().is_empty());
    }

    #[test]
    fn close_request_cancels_pending_page_text_once() {
        unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}
        let shared = RuntimeShared::new(unused_free, None);
        let browser = BrowserId(304);
        let request_id = PageTextRequestId(44);
        insert_test_page_request(
            &shared,
            browser,
            request_id,
            "cancel-on-close",
            Instant::now() + Duration::from_secs(5),
        );
        cancel_page_text_for_browser(&shared, browser, CefError::PageTextCancelled);
        assert_eq!(
            shared.page_text_results.lock().unwrap().remove(&request_id),
            Some(Err(CefError::PageTextCancelled(request_id)))
        );
        cancel_page_text_for_browser(&shared, browser, CefError::PageTextCancelled);
        finish_page_text_nonce(
            &shared,
            browser,
            "cancel-on-close",
            Ok(page_text::ParsedPageText {
                total_bytes: 5,
                offset: 0,
                mutation_gen: 0,
                text: "later".into(),
            }),
        );
        assert!(shared.page_text_results.lock().unwrap().is_empty());
    }

    #[test]
    fn page_text_reply_refuses_changed_document_or_url_and_preserves_utf8_budget() {
        unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}
        let shared = RuntimeShared::new(unused_free, None);
        let browser = BrowserId(303);
        let request_id = PageTextRequestId(43);
        insert_test_page_request(
            &shared,
            browser,
            request_id,
            "doc-change",
            Instant::now() + Duration::from_secs(5),
        );
        shared
            .snapshots
            .lock()
            .unwrap()
            .get_mut(&browser)
            .unwrap()
            .url = "https://fixture.invalid/other".into();
        finish_page_text_nonce(
            &shared,
            browser,
            "doc-change",
            Ok(page_text::ParsedPageText {
                total_bytes: 5,
                offset: 0,
                mutation_gen: 0,
                text: "ééé".into(),
            }),
        );
        assert_eq!(
            shared.page_text_results.lock().unwrap().remove(&request_id),
            Some(Err(CefError::PageDocumentChanged(request_id)))
        );

        let capped = page_text::cap_utf8("ééé", 5);
        assert_eq!(capped, "éé");
        assert_eq!(capped.len(), 4);
    }

    #[test]
    fn find_identifier_gate_discards_prior_query_and_tracks_followups() {
        let mut active = ActiveFind {
            id: FindRequestId(1),
            query: "first".into(),
            match_case: false,
            document_version: 4,
            previous_identifier: None,
            active_identifier: None,
            awaiting_new_identifier: true,
            followup_in_flight: false,
            followup_traced: false,
        };
        assert!(accept_find_identifier(&mut active, 10, false));
        active.id = FindRequestId(2);
        active.query = "second".into();
        active.previous_identifier = active.active_identifier;
        active.active_identifier = None;
        active.awaiting_new_identifier = true;
        assert!(!accept_find_identifier(&mut active, 10, false));
        assert!(accept_find_identifier(&mut active, 11, true));
        active.awaiting_new_identifier = false;
        active.followup_in_flight = true;
        assert!(accept_find_identifier(&mut active, 11, false));
        assert!(active.followup_in_flight);
        assert!(accept_find_identifier(&mut active, 12, true));
        assert_eq!(active.active_identifier, Some(12));
        assert!(!active.followup_in_flight);
        assert!(!accept_find_identifier(&mut active, 11, false));
        assert!(!accept_find_identifier(&mut active, 10, false));
    }

    #[test]
    fn find_handler_refcount_releases_cef_transfer_and_runtime_owner_once() {
        unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}
        let shared = Arc::new(RuntimeShared::new(unused_free, None));
        let mut find = Box::new(FindObject {
            interface: cef150::_cef_find_handler_t::default(),
            refs: AtomicUsize::new(1),
            shared,
        });
        unsafe {
            setup_ref_base(
                &mut find.interface.base,
                core::mem::size_of::<cef150::_cef_find_handler_t>(),
                find_add_ref,
                find_release,
                find_has_one_ref,
                find_has_at_least_one_ref,
            );
        }
        let raw = Box::into_raw(find);
        let base = unsafe { &mut (*raw).interface.base };
        unsafe { find_add_ref(base) }; // cef_client.get_find_handler() transfer.
        assert_eq!(unsafe { find_has_at_least_one_ref(base) }, 1);
        assert_eq!(unsafe { find_release(base) }, 0); // CEF releases transferred +1.
        assert_eq!(unsafe { find_has_one_ref(base) }, 1); // Runtime client retains +1.
        assert_eq!(unsafe { find_release(base) }, 1); // Client teardown releases owner.
    }

    #[test]
    fn find_callback_releases_incoming_browser_ref_and_projects_current_search() {
        unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}
        static BROWSER_RELEASES: AtomicUsize = AtomicUsize::new(0);

        #[repr(C)]
        struct FakeBrowser {
            interface: cef150::_cef_browser_t,
            refs: AtomicUsize,
        }
        unsafe extern "C" fn browser_add_ref(base: *mut cef150::cef_base_ref_counted_t) {
            unsafe { &*base.cast::<FakeBrowser>() }
                .refs
                .fetch_add(1, Ordering::SeqCst);
        }
        unsafe extern "C" fn browser_release(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
            let fake = unsafe { &*base.cast::<FakeBrowser>() };
            let remaining = fake.refs.fetch_sub(1, Ordering::SeqCst) - 1;
            if remaining == 0 {
                drop(unsafe { Box::from_raw(base.cast::<FakeBrowser>()) });
                BROWSER_RELEASES.fetch_add(1, Ordering::SeqCst);
                1
            } else {
                0
            }
        }
        unsafe extern "C" fn browser_has_one(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
            i32::from(
                unsafe { &*base.cast::<FakeBrowser>() }
                    .refs
                    .load(Ordering::SeqCst)
                    == 1,
            )
        }
        unsafe extern "C" fn browser_has_refs(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
            i32::from(
                unsafe { &*base.cast::<FakeBrowser>() }
                    .refs
                    .load(Ordering::SeqCst)
                    >= 1,
            )
        }
        unsafe extern "C" fn browser_identifier(_: *mut cef150::_cef_browser_t) -> i32 {
            77
        }

        BROWSER_RELEASES.store(0, Ordering::SeqCst);
        let shared = Arc::new(RuntimeShared::new(unused_free, None));
        let browser_id = BrowserId(77);
        shared.snapshots.lock().unwrap().insert(
            browser_id,
            BrowserSnapshot {
                document_version: 9,
                ..BrowserSnapshot::default()
            },
        );
        shared.finds.lock().unwrap().insert(
            browser_id,
            ActiveFind {
                id: FindRequestId(12),
                query: "fixture".into(),
                match_case: false,
                document_version: 9,
                previous_identifier: None,
                active_identifier: Some(4),
                awaiting_new_identifier: false,
                followup_in_flight: false,
                followup_traced: false,
            },
        );
        let mut handler = Box::new(FindObject {
            interface: cef150::_cef_find_handler_t::default(),
            refs: AtomicUsize::new(1),
            shared: shared.clone(),
        });
        unsafe {
            setup_ref_base(
                &mut handler.interface.base,
                core::mem::size_of::<cef150::_cef_find_handler_t>(),
                find_add_ref,
                find_release,
                find_has_one_ref,
                find_has_at_least_one_ref,
            );
        }
        let handler = Box::into_raw(handler);
        let mut browser = Box::new(FakeBrowser {
            interface: cef150::_cef_browser_t::default(),
            refs: AtomicUsize::new(2), // Runtime owner + CEF callback argument.
        });
        unsafe {
            setup_ref_base(
                &mut browser.interface.base,
                core::mem::size_of::<cef150::_cef_browser_t>(),
                browser_add_ref,
                browser_release,
                browser_has_one,
                browser_has_refs,
            );
        }
        browser.interface.get_identifier = Some(browser_identifier);
        let browser = Box::into_raw(browser);

        unsafe {
            on_find_result(
                &mut (*handler).interface,
                &mut (*browser).interface,
                4,
                3,
                std::ptr::null(),
                2,
                1,
            )
        };
        assert_eq!(unsafe { (*browser).refs.load(Ordering::SeqCst) }, 1);
        let results = shared.find_results.lock().unwrap();
        assert_eq!(results.len(), 1);
        assert_eq!(results[0].request_id, FindRequestId(12));
        assert_eq!(results[0].count, 3);
        assert_eq!(results[0].active_ordinal, 2);
        assert!(results[0].final_update);
        drop(results);

        unsafe { browser_release(&mut (*browser).interface.base) };
        assert_eq!(BROWSER_RELEASES.load(Ordering::SeqCst), 1);
        unsafe { find_release(&mut (*handler).interface.base) };
    }

    #[test]
    fn focus_handler_vetoes_hidden_browser_releases_callback_ref_and_allows_visible() {
        unsafe extern "C" fn unused_free(_: cef150::cef_string_userfree_t) {}
        static BROWSER_RELEASES: AtomicUsize = AtomicUsize::new(0);
        #[repr(C)]
        struct FakeBrowser {
            interface: cef150::_cef_browser_t,
            refs: AtomicUsize,
        }
        unsafe extern "C" fn browser_add_ref(base: *mut cef150::cef_base_ref_counted_t) {
            unsafe { &*base.cast::<FakeBrowser>() }
                .refs
                .fetch_add(1, Ordering::SeqCst);
        }
        unsafe extern "C" fn browser_release(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
            let browser = unsafe { &*base.cast::<FakeBrowser>() };
            if browser.refs.fetch_sub(1, Ordering::SeqCst) == 1 {
                BROWSER_RELEASES.fetch_add(1, Ordering::SeqCst);
                1
            } else {
                0
            }
        }
        unsafe extern "C" fn browser_has_one(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
            i32::from(
                unsafe { &*base.cast::<FakeBrowser>() }
                    .refs
                    .load(Ordering::SeqCst)
                    == 1,
            )
        }
        unsafe extern "C" fn browser_has_refs(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
            i32::from(
                unsafe { &*base.cast::<FakeBrowser>() }
                    .refs
                    .load(Ordering::SeqCst)
                    >= 1,
            )
        }
        unsafe extern "C" fn browser_identifier(_: *mut cef150::_cef_browser_t) -> i32 {
            88
        }

        BROWSER_RELEASES.store(0, Ordering::SeqCst);
        let shared = Arc::new(RuntimeShared::new(unused_free, None));
        let mut focus = Box::new(FocusObject {
            interface: cef150::_cef_focus_handler_t::default(),
            refs: AtomicUsize::new(1),
            shared: shared.clone(),
        });
        let mut browser = Box::new(FakeBrowser {
            interface: cef150::_cef_browser_t::default(),
            refs: AtomicUsize::new(1), // Runtime owner reference.
        });
        unsafe {
            setup_ref_base(
                &mut browser.interface.base,
                core::mem::size_of::<cef150::_cef_browser_t>(),
                browser_add_ref,
                browser_release,
                browser_has_one,
                browser_has_refs,
            );
            setup_ref_base(
                &mut focus.interface.base,
                core::mem::size_of::<cef150::_cef_focus_handler_t>(),
                focus_add_ref,
                focus_release,
                focus_has_one_ref,
                focus_has_at_least_one_ref,
            );
        }
        focus.interface.on_set_focus = Some(on_set_focus);
        browser.interface.get_identifier = Some(browser_identifier);
        let focus = Box::into_raw(focus);
        let browser = Box::into_raw(browser);
        let browser_id = BrowserId(88);

        unsafe { browser_add_ref(&mut (*browser).interface.base) };
        assert_eq!(
            unsafe {
                on_set_focus(
                    &mut (*focus).interface,
                    &mut (*browser).interface,
                    cef150::cef_focus_source_t_FOCUS_SOURCE_SYSTEM,
                )
            },
            0,
            "ordinary active browser focus is allowed"
        );
        assert_eq!(unsafe { (*browser).refs.load(Ordering::SeqCst) }, 1);

        shared.set_browser_hidden(browser_id, true);
        unsafe { browser_add_ref(&mut (*browser).interface.base) };
        assert_eq!(
            unsafe {
                on_set_focus(
                    &mut (*focus).interface,
                    &mut (*browser).interface,
                    cef150::cef_focus_source_t_FOCUS_SOURCE_SYSTEM,
                )
            },
            1,
            "a concealed tab cannot take the window responder"
        );
        assert_eq!(unsafe { (*browser).refs.load(Ordering::SeqCst) }, 1);

        shared.set_browser_hidden(browser_id, false);
        assert!(!shared.should_cancel_focus(browser_id));

        shared.set_browser_hidden(browser_id, true);
        shared.finish_close(browser_id);
        assert!(!shared.hidden_browsers.lock().unwrap().contains(&browser_id));
        unsafe {
            browser_release(&mut (*browser).interface.base);
            focus_release(&mut (*focus).interface.base);
        }
        assert_eq!(BROWSER_RELEASES.load(Ordering::SeqCst), 1);
    }

    static DIALOG_TEST_LOCK: Mutex<()> = Mutex::new(());
    static UPLOAD_DIALOG_CONTINUES: AtomicUsize = AtomicUsize::new(0);
    static UPLOAD_DIALOG_CANCELS: AtomicUsize = AtomicUsize::new(0);
    static UPLOAD_DIALOG_RELEASES: AtomicUsize = AtomicUsize::new(0);
    static CAPTURED_UPLOAD_FILES: Mutex<Vec<Vec<String>>> = Mutex::new(Vec::new());

    #[repr(C)]
    struct UploadDialogBrowser {
        interface: cef150::cef_browser_t,
        id: i32,
    }
    #[repr(C)]
    struct UploadFileDialogCallback {
        interface: cef150::_cef_file_dialog_callback_t,
    }

    unsafe extern "C" fn upload_dialog_list_alloc() -> cef150::cef_string_list_t {
        Box::into_raw(Box::new(Vec::<Vec<u16>>::new())).cast()
    }
    unsafe extern "C" fn upload_dialog_list_append(
        list: cef150::cef_string_list_t,
        value: *const cef150::cef_string_t,
    ) {
        let Some(list) = (unsafe { list.cast::<Vec<Vec<u16>>>().as_mut() }) else {
            return;
        };
        let Some(value) = (unsafe { value.as_ref() }) else {
            return;
        };
        if value.str_.is_null() {
            list.push(Vec::new());
            return;
        }
        // SAFETY: the test caller builds `value` from a live `Utf16`.
        list.push(unsafe { std::slice::from_raw_parts(value.str_, value.length) }.to_vec());
    }
    unsafe extern "C" fn upload_dialog_list_free(list: cef150::cef_string_list_t) {
        drop(unsafe { Box::from_raw(list.cast::<Vec<Vec<u16>>>()) });
    }
    unsafe extern "C" fn upload_dialog_browser_release(
        base: *mut cef150::cef_base_ref_counted_t,
    ) -> i32 {
        drop(unsafe { Box::from_raw(base.cast::<UploadDialogBrowser>()) });
        UPLOAD_DIALOG_RELEASES.fetch_add(1, Ordering::SeqCst);
        1
    }
    unsafe extern "C" fn upload_dialog_callback_release(
        base: *mut cef150::cef_base_ref_counted_t,
    ) -> i32 {
        drop(unsafe { Box::from_raw(base.cast::<UploadFileDialogCallback>()) });
        UPLOAD_DIALOG_RELEASES.fetch_add(1, Ordering::SeqCst);
        1
    }
    unsafe extern "C" fn upload_dialog_has_one(_: *mut cef150::cef_base_ref_counted_t) -> i32 {
        1
    }
    unsafe extern "C" fn upload_dialog_has_refs(_: *mut cef150::cef_base_ref_counted_t) -> i32 {
        1
    }
    unsafe extern "C" fn upload_dialog_browser_id(browser: *mut cef150::cef_browser_t) -> i32 {
        // SAFETY: the handler only receives the fake for these tests.
        unsafe { browser.cast::<UploadDialogBrowser>().as_ref() }.map_or(0, |browser| browser.id)
    }
    unsafe extern "C" fn upload_dialog_continue(
        _: *mut cef150::_cef_file_dialog_callback_t,
        files: cef150::cef_string_list_t,
    ) {
        UPLOAD_DIALOG_CONTINUES.fetch_add(1, Ordering::SeqCst);
        let captured = if files.is_null() {
            Vec::new()
        } else {
            // SAFETY: the handler builds this list with the fake allocator.
            unsafe { &*files.cast::<Vec<Vec<u16>>>() }
                .iter()
                .map(|units| String::from_utf16_lossy(units))
                .collect()
        };
        CAPTURED_UPLOAD_FILES.lock().unwrap().push(captured);
    }
    unsafe extern "C" fn upload_dialog_cancel(_: *mut cef150::_cef_file_dialog_callback_t) {
        UPLOAD_DIALOG_CANCELS.fetch_add(1, Ordering::SeqCst);
    }

    fn upload_file_dialog_callback() -> *mut UploadFileDialogCallback {
        let mut callback = Box::new(UploadFileDialogCallback {
            interface: cef150::_cef_file_dialog_callback_t::default(),
        });
        callback.interface.base.size = core::mem::size_of::<cef150::_cef_file_dialog_callback_t>();
        callback.interface.base.release = Some(upload_dialog_callback_release);
        callback.interface.base.has_one_ref = Some(upload_dialog_has_one);
        callback.interface.base.has_at_least_one_ref = Some(upload_dialog_has_refs);
        callback.interface.cont = Some(upload_dialog_continue);
        callback.interface.cancel = Some(upload_dialog_cancel);
        Box::into_raw(callback)
    }

    fn upload_dialog_browser(id: i32) -> *mut UploadDialogBrowser {
        let mut browser = Box::new(UploadDialogBrowser {
            interface: cef150::cef_browser_t::default(),
            id,
        });
        browser.interface.base.size = core::mem::size_of::<cef150::cef_browser_t>();
        browser.interface.base.release = Some(upload_dialog_browser_release);
        browser.interface.base.has_one_ref = Some(upload_dialog_has_one);
        browser.interface.base.has_at_least_one_ref = Some(upload_dialog_has_refs);
        browser.interface.get_identifier = Some(upload_dialog_browser_id);
        Box::into_raw(browser)
    }

    fn dialog_test_shared() -> Arc<RuntimeShared> {
        let shared = Arc::new(RuntimeShared::new(unused_free, None));
        shared.set_string_list_api(StringListApi {
            alloc: upload_dialog_list_alloc,
            append: upload_dialog_list_append,
            free: upload_dialog_list_free,
        });
        shared
    }

    fn reset_dialog_counters() {
        UPLOAD_DIALOG_CONTINUES.store(0, Ordering::SeqCst);
        UPLOAD_DIALOG_CANCELS.store(0, Ordering::SeqCst);
        UPLOAD_DIALOG_RELEASES.store(0, Ordering::SeqCst);
        CAPTURED_UPLOAD_FILES.lock().unwrap().clear();
    }

    #[test]
    fn dialog_handler_stays_hidden_until_an_upload_is_armed() {
        let _guard = DIALOG_TEST_LOCK.lock().unwrap();
        reset_dialog_counters();
        let shared = dialog_test_shared();
        let client = new_client(shared.clone(), Arc::new(AxTarget::default()));
        assert!(
            unsafe { get_dialog_handler(client) }.is_null(),
            "an unarmed runtime keeps CEF's default, person-owned chooser"
        );
        unsafe { release_base(&mut (*client).base) };

        // Only a windowless browser may be armed.
        assert_eq!(
            shared.arm_osr_upload(BrowserId(41), PathBuf::from("/tmp/report.pdf")),
            Err(CefError::UploadRequiresWindowless(BrowserId(41)))
        );
        shared.register_osr_browser(
            BrowserId(41),
            crate::osr::OsrViewport::new(100, 100, 1.0).unwrap(),
        );
        shared
            .arm_osr_upload(BrowserId(41), PathBuf::from("/tmp/report.pdf"))
            .unwrap();
        assert!(shared.osr_upload_armed());

        let client = new_client(shared.clone(), Arc::new(AxTarget::default()));
        let handler = unsafe { get_dialog_handler(client) };
        assert!(!handler.is_null(), "an armed upload exposes the handler");
        unsafe { release_base(&mut (*handler).base) };
        shared.disarm_osr_upload(BrowserId(41));
        assert!(unsafe { get_dialog_handler(client) }.is_null());
        unsafe { release_base(&mut (*client).base) };
    }

    #[test]
    fn an_armed_upload_continues_the_chooser_with_its_absolute_path() {
        let _guard = DIALOG_TEST_LOCK.lock().unwrap();
        reset_dialog_counters();
        let shared = dialog_test_shared();
        shared.register_osr_browser(
            BrowserId(41),
            crate::osr::OsrViewport::new(100, 100, 1.0).unwrap(),
        );
        shared
            .arm_osr_upload(BrowserId(41), PathBuf::from("/tmp/report.pdf"))
            .unwrap();
        let client = new_client(shared.clone(), Arc::new(AxTarget::default()));
        let handler = unsafe { get_dialog_handler(client) };
        assert!(!handler.is_null());
        let result = unsafe {
            on_file_dialog(
                handler,
                upload_dialog_browser(41).cast(),
                cef150::cef_file_dialog_mode_t_FILE_DIALOG_OPEN,
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                upload_file_dialog_callback().cast(),
            )
        };
        assert_eq!(result, 1);
        assert_eq!(UPLOAD_DIALOG_CONTINUES.load(Ordering::SeqCst), 1);
        assert_eq!(UPLOAD_DIALOG_CANCELS.load(Ordering::SeqCst), 0);
        assert_eq!(
            CAPTURED_UPLOAD_FILES.lock().unwrap().as_slice(),
            [vec!["/tmp/report.pdf".to_string()]]
        );
        assert_eq!(
            shared.osr_upload_outcome(BrowserId(41)),
            Some(OsrUploadOutcome::Continued {
                files: vec!["/tmp/report.pdf".into()]
            })
        );
        assert!(!shared.osr_upload_armed(), "the arm is one-shot");
        unsafe { release_base(&mut (*handler).base) };
        unsafe { release_base(&mut (*client).base) };
    }

    #[test]
    fn an_armed_chooser_for_another_browser_uses_the_default_dialog() {
        let _guard = DIALOG_TEST_LOCK.lock().unwrap();
        reset_dialog_counters();
        let shared = dialog_test_shared();
        shared.register_osr_browser(
            BrowserId(41),
            crate::osr::OsrViewport::new(100, 100, 1.0).unwrap(),
        );
        shared
            .arm_osr_upload(BrowserId(41), PathBuf::from("/tmp/report.pdf"))
            .unwrap();
        let mut owner = DialogObject {
            interface: cef150::_cef_dialog_handler_t::default(),
            refs: AtomicUsize::new(1),
            shared: shared.clone(),
        };
        // Browser 42 has no arm, so the handler declines and CEF keeps the
        // default chooser; browser 41's arm is untouched.
        let result = unsafe {
            on_file_dialog(
                &mut owner.interface,
                upload_dialog_browser(42).cast(),
                cef150::cef_file_dialog_mode_t_FILE_DIALOG_OPEN,
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                upload_file_dialog_callback().cast(),
            )
        };
        assert_eq!(result, 0, "a different browser keeps its default dialog");
        assert_eq!(UPLOAD_DIALOG_CONTINUES.load(Ordering::SeqCst), 0);
        assert!(shared.osr_upload_armed());

        let result = unsafe {
            on_file_dialog(
                &mut owner.interface,
                upload_dialog_browser(41).cast(),
                cef150::cef_file_dialog_mode_t_FILE_DIALOG_OPEN,
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                upload_file_dialog_callback().cast(),
            )
        };
        assert_eq!(result, 1, "browser 41's armed chooser was answered");
        assert_eq!(UPLOAD_DIALOG_CONTINUES.load(Ordering::SeqCst), 1);
        assert!(!shared.osr_upload_armed());
    }

    #[test]
    fn an_unexpected_chooser_mode_is_cancelled_not_continued() {
        let _guard = DIALOG_TEST_LOCK.lock().unwrap();
        reset_dialog_counters();
        let shared = dialog_test_shared();
        shared.register_osr_browser(
            BrowserId(41),
            crate::osr::OsrViewport::new(100, 100, 1.0).unwrap(),
        );
        shared
            .arm_osr_upload(BrowserId(41), PathBuf::from("/tmp/report.pdf"))
            .unwrap();
        let mut owner = DialogObject {
            interface: cef150::_cef_dialog_handler_t::default(),
            refs: AtomicUsize::new(1),
            shared: shared.clone(),
        };
        let result = unsafe {
            on_file_dialog(
                &mut owner.interface,
                upload_dialog_browser(41).cast(),
                cef150::cef_file_dialog_mode_t_FILE_DIALOG_SAVE,
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                upload_file_dialog_callback().cast(),
            )
        };
        assert_eq!(result, 1);
        assert_eq!(UPLOAD_DIALOG_CONTINUES.load(Ordering::SeqCst), 0);
        assert_eq!(UPLOAD_DIALOG_CANCELS.load(Ordering::SeqCst), 1);
        assert_eq!(
            shared.osr_upload_outcome(BrowserId(41)),
            Some(OsrUploadOutcome::Cancelled)
        );
    }

    fn ax_update(browser_id: i32, nodes: usize) -> (BrowserId, AxTreeUpdate) {
        let nodes = (0..nodes)
            .map(|id| AxNodeData {
                id: id as i32,
                role: "genericContainer".into(),
                ..Default::default()
            })
            .collect();
        (
            BrowserId(browser_id),
            AxTreeUpdate {
                ax_tree_id: "tree".into(),
                root_id: Some(1),
                nodes,
                ..Default::default()
            },
        )
    }

    #[test]
    fn ax_updates_keep_the_newest_and_name_the_browser() {
        let shared = RuntimeShared::new(unused_console_string_free, None);
        for index in 0..(MAX_AX_QUEUED_UPDATES as i32 + 5) {
            shared.push_ax_update(BrowserId(index), ax_update(index, 1).1);
        }
        let updates = shared.take_ax_updates(None);
        assert_eq!(updates.len(), MAX_AX_QUEUED_UPDATES);
        assert_eq!(updates.first().map(|(id, _)| id.0), Some(5));
        assert_eq!(
            updates.last().map(|(id, _)| id.0),
            Some(MAX_AX_QUEUED_UPDATES as i32 + 4)
        );
        assert!(shared.take_ax_updates(None).is_empty(), "take drains");
    }

    #[test]
    fn ax_updates_drop_the_oldest_when_a_document_would_pin_memory() {
        let shared = RuntimeShared::new(unused_console_string_free, None);
        let node_count = MAX_AX_QUEUED_NODES / 2 + 1;
        for index in 0..3 {
            shared.push_ax_update(
                BrowserId(index as i32),
                ax_update(index as i32, node_count).1,
            );
        }
        let updates = shared.take_ax_updates(None);
        assert_eq!(
            updates.len(),
            1,
            "two half-budget documents already exceed the node bound"
        );
        assert_eq!(updates[0].0, BrowserId(2), "the newest is the one kept");
    }

    #[test]
    fn ax_locations_keep_the_newest_payloads() {
        let shared = RuntimeShared::new(unused_console_string_free, None);
        for index in 0..(MAX_AX_QUEUED_LOCATIONS as i32 + 3) {
            shared.push_ax_locations(
                BrowserId(index),
                vec![AxLocationChange {
                    id: index,
                    bounds: AxRect {
                        x: f64::from(index),
                        y: 0.0,
                        width: 1.0,
                        height: 1.0,
                    },
                    ..Default::default()
                }],
            );
        }
        let taken = shared.take_ax_locations(None);
        assert_eq!(taken.len(), MAX_AX_QUEUED_LOCATIONS);
        assert_eq!(taken[0].0, BrowserId(3), "the oldest payloads fall off");
    }

    #[test]
    fn forgetting_a_browser_drops_its_locations_too() {
        let shared = RuntimeShared::new(unused_console_string_free, None);
        shared.register_ax_target(BrowserId(4), Arc::new(AxTarget::default()));
        shared.push_ax_locations(
            BrowserId(4),
            vec![AxLocationChange {
                id: 9,
                ..Default::default()
            }],
        );
        shared.push_ax_locations(
            BrowserId(5),
            vec![AxLocationChange {
                id: 10,
                ..Default::default()
            }],
        );
        shared.drop_ax_updates(BrowserId(4));
        let rest = shared.take_ax_locations(None);
        assert_eq!(rest.len(), 1);
        assert_eq!(rest[0].0, BrowserId(5));
        assert!(
            shared.ax_target(BrowserId(4)).is_some(),
            "the target survives a re-graft"
        );
    }

    #[test]
    fn taking_one_browser_leaves_another_browser_untouched() {
        let shared = RuntimeShared::new(unused_console_string_free, None);
        shared.push_ax_update(BrowserId(7), ax_update(7, 1).1);
        shared.push_ax_update(BrowserId(8), ax_update(8, 1).1);
        let only_seven = shared.take_ax_updates(Some(BrowserId(7)));
        assert_eq!(only_seven.len(), 1);
        assert_eq!(only_seven[0].0, BrowserId(7));
        let rest = shared.take_ax_updates(None);
        assert_eq!(rest.len(), 1);
        assert_eq!(rest[0].0, BrowserId(8));
    }

    #[test]
    fn dropping_one_browsers_updates_keeps_its_target_and_others_queue() {
        let shared = RuntimeShared::new(unused_console_string_free, None);
        shared.register_ax_target(BrowserId(7), Arc::new(AxTarget::default()));
        shared.push_ax_update(BrowserId(7), ax_update(7, 1).1);
        shared.push_ax_update(BrowserId(8), ax_update(8, 1).1);
        shared.drop_ax_updates(BrowserId(7));
        assert!(
            shared.ax_target(BrowserId(7)).is_some(),
            "a re-graft can capture again"
        );
        let rest = shared.take_ax_updates(None);
        assert_eq!(rest.len(), 1);
        assert_eq!(rest[0].0, BrowserId(8));
        shared.forget_ax(BrowserId(7));
        assert!(
            shared.ax_target(BrowserId(7)).is_none(),
            "a closed browser is forgotten"
        );
    }
}
