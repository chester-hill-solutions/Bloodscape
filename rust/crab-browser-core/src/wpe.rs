//! Linux migration build. WebKit objects stay on the thread that owns the GLib context.
//! No Chromium launcher or development protocol is linked into this build.
use super::*;
use crate::{wpe_document, wpe_dom, wpe_forms};
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::ptr::{null_mut, NonNull};

type Ptr = *mut c_void;
type ErrorOut = *mut *mut c_char;
#[repr(C)]
enum Input {
    Click,
    Key,
    Wheel,
}

extern "C" {
    fn crab_runtime_new(headed: c_int, error: ErrorOut) -> Ptr;
    fn crab_runtime_free(runtime: Ptr);
    fn crab_view_new(runtime: Ptr, observer: *const c_char) -> Ptr;
    fn crab_view_free(view: Ptr);
    fn crab_uri(view: Ptr) -> *const c_char;
    fn crab_title(view: Ptr) -> *const c_char;
    fn crab_alive(view: Ptr) -> c_int;
    fn crab_loading(view: Ptr) -> c_int;
    fn g_get_monotonic_time() -> i64;
    fn crab_settled_generation(view: Ptr) -> u64;
    fn crab_navigation_ready(view: Ptr, deadline: i64) -> c_int;
    fn crab_navigation_expired(view: Ptr, deadline: i64);
    fn crab_load(view: Ptr, uri: *const c_char, step: c_int, error: ErrorOut) -> c_int;
    fn crab_eval(
        view: Ptr,
        script: *const c_char,
        prepare_input: c_int,
        payload: *const c_char,
        error: ErrorOut,
    ) -> *mut c_char;
    fn crab_view_input(
        view: Ptr,
        kind: Input,
        x: f64,
        y: f64,
        key: *const c_char,
        dx: f64,
        dy: f64,
        error: ErrorOut,
    ) -> *mut c_char;
    fn crab_snapshot(view: Ptr, size: *mut usize, error: ErrorOut) -> Ptr;
    fn crab_pump();
    fn g_free(data: Ptr);
}

pub(super) struct Runtime(NonNull<c_void>);
pub(super) struct View(NonNull<c_void>);

impl Drop for View {
    fn drop(&mut self) {
        unsafe { crab_view_free(self.0.as_ptr()) }
    }
}
impl Drop for Runtime {
    fn drop(&mut self) {
        unsafe { crab_runtime_free(self.0.as_ptr()) }
    }
}

// Borrowed WebKit strings are copied before the next GLib iteration.
unsafe fn copy_string(p: *const c_char) -> String {
    if p.is_null() {
        String::new()
    } else {
        CStr::from_ptr(p).to_string_lossy().into_owned()
    }
}

fn checked<T>(call: impl FnOnce(ErrorOut) -> T) -> Result<T, String> {
    let mut error = null_mut();
    let result = call(&mut error);
    if error.is_null() {
        Ok(result)
    } else {
        unsafe {
            let message = copy_string(error);
            g_free(error.cast());
            Err(message)
        }
    }
}

fn unavailable(error: impl Into<String>) -> CoreError {
    CoreError::new("state_unavailable", error)
}

fn loopback_only(devices: &str) -> bool {
    let mut names = devices
        .lines()
        .skip(2)
        .map(|line| line.split_once(':').map(|(name, _)| name.trim()));
    names.next() == Some(Some("lo")) && names.next().is_none()
}

fn sandbox_preflight() -> Result<(), String> {
    if unsafe { libc::geteuid() } == 0
        || std::env::var_os("WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS").is_some()
    {
        return Err("WPE requires a non-root account and the WebKit sandbox".into());
    }
    // The network helper does not use the web process's bubblewrap sandbox.
    // Inherit no-new-privileges from the launcher before creating any threads.
    if unsafe { libc::prctl(libc::PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) } != 0 {
        return Err("WPE could not set no-new-privileges".into());
    }
    // This is a prerequisite check. The enclosing VM or network namespace
    // must enforce isolation throughout the lifetime of the service.
    if let Some(policy) = std::env::var_os("CRAB_WPE_NETWORK") {
        if policy != "loopback"
            || !std::fs::read_to_string("/proc/net/dev").is_ok_and(|s| loopback_only(&s))
        {
            return Err("WPE requires a loopback-only network namespace".into());
        }
    }
    // WebKit 2.0 enables its sandbox by default, but some containers prohibit
    // namespace creation. Refuse those hosts before creating a WebKit process.
    let status = std::process::Command::new("/usr/bin/bwrap")
        .args([
            "--unshare-user",
            "--unshare-net",
            "--unshare-pid",
            "--ro-bind",
            "/usr",
            "/usr",
            "--symlink",
            "usr/lib",
            "lib",
            "--symlink",
            "usr/lib64",
            "lib64",
            "/usr/bin/true",
        ])
        .status()
        .map_err(|e| format!("WPE sandbox preflight: {e}"))?;
    if !status.success() {
        return Err("WPE sandbox namespace preflight failed".into());
    }
    Ok(())
}

// Anchor both opens to directory descriptors. Never pass a filesystem path
// to WebKit or follow a link in either the inbox or its leaf.
fn upload_bytes(support: &std::fs::File, name: &str) -> CoreResult<Vec<u8>> {
    use std::io::Read;
    use std::os::fd::{AsRawFd, FromRawFd};
    use std::os::unix::fs::MetadataExt;
    const LIMIT: u64 = 1024 * 1024;
    if name.is_empty()
        || name.len() > 255
        || name != name.trim()
        || name == "."
        || name == ".."
        || name.contains(['/', '\\'])
        || name.chars().any(char::is_control)
    {
        return Err(CoreError::new(
            "out_of_range",
            "Expected a plain inbox file name",
        ));
    }
    let denied = || CoreError::new("no_such_file", "No regular inbox file");
    let open = |dir: &std::fs::File, leaf: &CStr, flags: c_int| {
        let fd = unsafe {
            libc::openat(
                dir.as_raw_fd(),
                leaf.as_ptr(),
                flags
                    | libc::O_RDONLY
                    | libc::O_CLOEXEC
                    | libc::O_NOFOLLOW
                    | libc::O_NONBLOCK
                    | libc::O_NOCTTY,
            )
        };
        if fd < 0 {
            return Err(denied());
        }
        Ok(unsafe { std::fs::File::from_raw_fd(fd) })
    };
    let inbox = open(support, c"agent-uploads", libc::O_DIRECTORY)?;
    let name = CString::new(name).map_err(|_| denied())?;
    let file = open(&inbox, &name, 0)?;
    let meta = file.metadata().map_err(|_| denied())?;
    if !meta.is_file() || meta.nlink() != 1 {
        return Err(denied());
    }
    let too_large = || CoreError::new("out_of_range", "Upload exceeds 1 MiB");
    if meta.len() > LIMIT {
        return Err(too_large());
    }
    let mut bytes = Vec::new();
    file.take(LIMIT + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| denied())?;
    if bytes.len() as u64 > LIMIT {
        return Err(too_large());
    }
    if bytes.len() as u64 != meta.len() {
        return Err(unavailable("Inbox entry changed during read"));
    }
    Ok(bytes)
}

impl View {
    fn load(&self, uri: Option<&str>, step: i32) -> Result<(), String> {
        let uri = uri
            .map(CString::new)
            .transpose()
            .map_err(|_| "Invalid URL")?;
        let raw = uri.as_ref().map_or(std::ptr::null(), |s| s.as_ptr());
        checked(|e| unsafe { crab_load(self.0.as_ptr(), raw, step, e) })?;
        Ok(())
    }
    fn eval(&self, script: &str) -> Result<Value, String> {
        self.evaluate(script, false, None)
    }
    fn evaluate(
        &self,
        script: &str,
        prepare_input: bool,
        payload: Option<&CStr>,
    ) -> Result<Value, String> {
        let script = CString::new(script).map_err(|_| "Invalid script")?;
        let ptr = checked(|e| unsafe {
            crab_eval(
                self.0.as_ptr(),
                script.as_ptr(),
                prepare_input.into(),
                payload.map_or(std::ptr::null(), CStr::as_ptr),
                e,
            )
        })?;
        Self::take_json(ptr)
    }
    fn take_json(ptr: *mut c_char) -> Result<Value, String> {
        if ptr.is_null() {
            return Err("No WPE result".into());
        }
        unsafe {
            let result = serde_json::from_slice(CStr::from_ptr(ptr).to_bytes());
            g_free(ptr.cast());
            result.map_err(|_| "Invalid WPE result".into())
        }
    }
    fn snapshot(&self) -> Result<Vec<u8>, String> {
        let mut size = 0;
        let ptr = checked(|e| unsafe { crab_snapshot(self.0.as_ptr(), &mut size, e) })?;
        if ptr.is_null() {
            return Err("No viewport image".into());
        }
        unsafe {
            let png = std::slice::from_raw_parts(ptr.cast::<u8>(), size).to_vec();
            g_free(ptr);
            Ok(png)
        }
    }
}

// A poll can observe an idle native view and still run out of time reading
// the DOM. Keep those two facts independent, including on a late reply.
fn navigation_status(
    deadline: Instant,
    mut now: impl FnMut() -> Instant,
    loading: impl FnOnce() -> bool,
    read: impl FnOnce(Duration) -> bool,
) -> Option<(bool, bool)> {
    let budget = deadline.saturating_duration_since(now());
    let complete = !budget.is_zero() && read(budget.min(Duration::from_secs(3)));
    let is_loading = loading();
    let timed_out = now() >= deadline;
    (timed_out || (complete && !is_loading)).then_some((timed_out, is_loading))
}

// Read the DOM as soon as the load settles. Waiting for the first buffer
// before starting this read serializes two independent readiness signals.
// A cached reply belongs to this ticket, view and exact navigation only.
fn document_complete(
    sample: &mut Option<(u64, String)>,
    generation: u64,
    uri: &str,
    read: impl FnOnce() -> bool,
) -> bool {
    if generation != 0
        && sample
            .as_ref()
            .is_some_and(|(g, u)| *g == generation && u == uri)
    {
        return true;
    }
    *sample = None;
    if generation == 0 || !read() {
        return false;
    }
    *sample = Some((generation, uri.to_owned()));
    true
}

#[test]
fn isolated_network_requires_exactly_loopback() {
    let devices = "Inter-| Receive\n face |bytes\n lo: 0 0\n";
    assert!(loopback_only(devices));
    for bad in ["", "a\nb\n", "a\nb\n lo", "a\nb\n eth0: 0"] {
        assert!(!loopback_only(bad));
    }
    assert!(!loopback_only(&format!("{devices} eth0: 0\n")));
}

#[cfg(test)]
mod navigation_tests {
    use super::*;

    #[test]
    fn expired_wait_never_reads_and_reports_native_state() {
        let deadline = Instant::now();
        for instant in [deadline, deadline + Duration::from_micros(1)] {
            for loading in [false, true] {
                assert_eq!(
                    navigation_status(deadline, || instant, || loading, |_| panic!("late read")),
                    Some((true, loading))
                );
            }
        }
    }

    #[test]
    fn read_is_bounded_and_late_completion_cannot_succeed() {
        let start = Instant::now();
        let budget = Duration::from_millis(7);
        let deadline = start + budget;
        for end in [deadline, deadline + Duration::from_millis(1)] {
            let mut clock = [start, end].into_iter();
            let result = navigation_status(
                deadline,
                || clock.next().unwrap(),
                || false,
                |left| {
                    assert_eq!(left, budget);
                    true
                },
            );
            assert_eq!(result, Some((true, false)));
        }
    }

    #[test]
    fn success_needs_both_current_frame_and_same_document_reply() {
        let start = Instant::now();
        let end = start + Duration::from_secs(5);
        assert_eq!(navigation_status(end, || start, || false, |_| false), None);
        assert_eq!(navigation_status(end, || start, || true, |_| true), None);
        assert_eq!(
            navigation_status(
                end,
                || start,
                || false,
                |left| {
                    assert_eq!(left, Duration::from_secs(3));
                    true
                }
            ),
            Some((false, false))
        );
    }

    #[test]
    fn earlier_dom_reply_is_ticket_local_and_invalidated_by_navigation() {
        let mut sample = None;
        assert!(!document_complete(&mut sample, 0, "a", || panic!(
            "not committed"
        )));
        assert!(document_complete(&mut sample, 1, "a", || true));
        assert!(document_complete(&mut sample, 1, "a", || panic!(
            "duplicate"
        )));
        assert!(!document_complete(&mut sample, 2, "a", || false));
        assert!(document_complete(&mut sample, 2, "a", || true));
        assert!(!document_complete(&mut sample, 2, "b", || false));
        assert!(!document_complete(&mut None, 2, "a", || false));
    }
}

impl TabState {
    fn update(&mut self) -> Result<(), String> {
        let view = self.view.0.as_ptr();
        unsafe {
            if crab_alive(view) == 0 {
                return Err("WPE web process terminated".into());
            }
            self.loading = crab_loading(view) != 0;
            self.url = copy_string(crab_uri(view));
            self.title = copy_string(crab_title(view));
        }
        Ok(())
    }
}

impl HeadlessBrowser {
    pub fn start(
        chrome: &Path,
        support: &Path,
        url: &str,
        options: LaunchOptions,
    ) -> Result<Self, String> {
        let id = options.identity;
        if !options.sandbox
            || !chrome.as_os_str().is_empty()
            || id.locale.is_some()
            || id.timezone.is_some()
            || id.user_agent.is_some()
            || id.proxy.is_some()
        {
            return Err("WPE requires sandboxed operation without Chromium options".into());
        }
        sandbox_preflight()?;
        let (profile, document) = workspace(url)?;
        let runtime = checked(|e| unsafe { crab_runtime_new(options.headed.into(), e) })?;
        let mut browser = Self {
            support_dir: {
                use std::os::unix::fs::OpenOptionsExt;
                std::fs::OpenOptions::new()
                    .read(true)
                    .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
                    .open(support)
                    .map_err(|_| "Invalid WPE support directory")?
            },
            runtime: Runtime(NonNull::new(runtime).ok_or("No WPE runtime")?),
            document,
            profile,
            window: WindowID::new(WINDOW),
            space: SpaceID::new(SPACE),
            tabs: BTreeMap::new(),
            active: Some(SidebarItemID::new(FIRST_ITEM)),
            next_id: 2,
        };
        let tab = browser.new_tab(FIRST_ITEM, url)?;
        browser.tabs.insert(FIRST_ITEM.into(), tab);
        Ok(browser)
    }

    fn new_tab(&self, id: &str, url: &str) -> Result<TabState, String> {
        let raw =
            unsafe { crab_view_new(self.runtime.0.as_ptr(), wpe_dom::DOCUMENT_OBSERVER.as_ptr()) };
        let view = View(NonNull::new(raw).ok_or("No WPE view")?);
        view.load(Some(url), 0)?;
        let mut tab = TabState {
            view,
            target: id.into(),
            url: String::new(),
            title: String::new(),
            loading: false,
            last_used: Instant::now(),
        };
        tab.update()?;
        Ok(tab)
    }

    pub fn pump(&mut self) -> Result<(), String> {
        unsafe { crab_pump() };
        for tab in self.tabs.values_mut() {
            tab.update()?;
        }
        Ok(())
    }
    pub fn chrome_alive(&mut self) -> bool {
        self.pump().is_ok()
    }
    pub(super) fn refresh_tab(&mut self, item: &SidebarItemID) {
        if let Some(tab) = self.tabs.get_mut(item.as_str()) {
            let _ = tab.update();
        }
    }
    pub(super) fn evaluate(&mut self, item: &SidebarItemID, script: &str) -> Result<Value, String> {
        self.tabs
            .get(item.as_str())
            .ok_or("Missing WPE tab")?
            .view
            .eval(script)
    }
    pub fn settled_generation(&self, item: &SidebarItemID) -> Option<u64> {
        let tab = self.tabs.get(item.as_str())?;
        let generation = unsafe { crab_settled_generation(tab.view.0.as_ptr()) };
        (generation != 0).then_some(generation)
    }

    /// Return (timed_out, is_loading) when this navigation wait is complete.
    pub fn poll_navigation(
        &mut self,
        item: &SidebarItemID,
        deadline: Instant,
        sample: &mut Option<(u64, String)>,
    ) -> Result<Option<(bool, bool)>, String> {
        let tab = self.tabs.get_mut(item.as_str()).ok_or("Missing WPE tab")?;
        let view = tab.view.0.as_ptr();
        // Sample GLib first. Rounding down and including the intervening
        // work in the budget cannot extend the caller's absolute deadline.
        let base = unsafe { g_get_monotonic_time() };
        let start = Instant::now();
        let result = navigation_status(
            deadline,
            Instant::now,
            || unsafe { crab_loading(view) != 0 },
            |left| {
                let generation = unsafe { crab_settled_generation(view) };
                document_complete(sample, generation, &tab.url, || unsafe {
                    crab_navigation_ready(view, base + left.as_micros() as i64) != 0
                })
            },
        );
        if let Some((timed_out, _)) = result {
            if timed_out {
                let offset = deadline.saturating_duration_since(start).as_micros() as i64
                    - start.saturating_duration_since(deadline).as_micros() as i64;
                unsafe { crab_navigation_expired(view, base + offset) };
            }
            tab.update()?;
        }
        Ok(result)
    }
    pub(super) fn history_step(&mut self, raw: &str, step: i32) -> CoreResult<()> {
        let item = self.resolve(raw)?;
        self.tabs[item.as_str()]
            .view
            .load(None, step)
            .map_err(unavailable)?;
        self.pump().map_err(unavailable)
    }
    pub fn smoke(&mut self, _url: &str, png: Option<&Path>) -> Result<Value, String> {
        let tab = &self.tabs[FIRST_ITEM];
        let mut result = tab.view.eval(&wpe_dom::text(MAX_PAGE_TEXT_BYTES))?;
        result["tab_id"] = json!(FIRST_ITEM);
        if let Some(path) = png {
            let bytes = tab.view.snapshot()?;
            std::fs::write(path, &bytes).map_err(|e| e.to_string())?;
            result["png"] = json!(path);
            result["bytes"] = json!(bytes.len());
        }
        Ok(result)
    }

    pub fn execute(&mut self, call: &Request) -> CoreResult<Value> {
        let args = &call.arguments;
        let string = |key: &str| {
            args.get(key)
                .and_then(Value::as_str)
                .ok_or_else(|| CoreError::new("missing", format!("{key} required")))
        };
        if args.contains_key("frame_id") {
            return Err(unavailable("WPE supports only the main document"));
        }
        if call.tool == "open_tab" {
            if self.tabs.len() >= MAX_TABS {
                return Err(CoreError::new("out_of_range", "Tab limit reached"));
            }
            let url = args
                .get("url")
                .and_then(Value::as_str)
                .unwrap_or("about:blank");
            let id = format!("si_headless_{}", self.next_id);
            let pane = PaneID::new(format!("pn_headless_{}", self.next_id + 1));
            let item = SidebarItemID::new(id.clone());
            let tab = self.new_tab(&id, url).map_err(unavailable)?;
            self.document
                .open_tab(
                    &self.window,
                    &self.space,
                    pane,
                    item.clone(),
                    None,
                    Some(url.to_owned()),
                    true,
                )
                .map_err(|e| unavailable(e.to_string()))?;
            self.next_id += 2;
            self.tabs.insert(id.clone(), tab);
            self.active = Some(item);
            return Ok(json!({"tab_id":id,"window_id":WINDOW,"space_id":SPACE,"url":url}));
        }
        let item = self.resolve(string("tab_id")?)?;
        self.touch_tab_item(&item);
        let id = item.as_str();
        let tab = &self.tabs[id];
        let eval = |script: String| -> CoreResult<Value> {
            let value = tab.view.eval(&script).map_err(unavailable)?;
            if let Some(error) = value["error"].as_str() {
                return Err(CoreError::new(error, "WPE target unavailable"));
            }
            Ok(value)
        };
        if matches!(
            call.tool.as_str(),
            "click" | "click_at" | "fill" | "press_key" | "select_option"
        ) && args
            .get("diff")
            .is_some_and(|v| v != "none" && v != "summary")
        {
            return Err(unavailable("WPE does not support full action diffs"));
        }
        match call.tool.as_str() {
            "navigate" => {
                let url = string("url")?;
                tab.view.load(Some(url), 0).map_err(unavailable)?;
                self.pump().map_err(unavailable)?;
                Ok(json!({"tab_id":id,"url":url}))
            }
            "get_page_text" => {
                if args.get("offset").is_some_and(|v| v.as_u64() != Some(0))
                    || args.contains_key("mutation_gen")
                {
                    return Err(unavailable("WPE text pagination is unavailable"));
                }
                let limit = page_text_limit(args.get("limit"));
                let mut value = eval(wpe_dom::text(limit))?;
                let text = value["text"]
                    .as_str()
                    .ok_or_else(|| unavailable("No page text"))?;
                let mut end = limit.min(text.len());
                while !text.is_char_boundary(end) {
                    end -= 1;
                }
                let more = end < text.len() || value["truncated"] == true;
                value["text"] = json!(&text[..end]);
                value["truncated"] = json!(more);
                value["status"] = json!(if more { "truncated" } else { "end" });
                value["tab_id"] = json!(id);
                value["offset"] = json!(0);
                value["next_offset"] = json!(end);
                Ok(value)
            }
            "get_element_handles" => {
                let limit = args
                    .get("max_handles")
                    .and_then(Value::as_u64)
                    .unwrap_or(200)
                    .clamp(1, 200);
                let selector = args
                    .get("selector")
                    .map(|_| string("selector"))
                    .transpose()?;
                let mut value = eval(wpe_dom::handles(limit as usize, selector))?;
                value["tab_id"] = json!(id);
                value["url"] = json!(tab.url);
                Ok(value)
            }
            "get_dom_outline" => {
                let limit = args
                    .get("max_nodes")
                    .and_then(|n| n.as_u64().or_else(|| n.as_str()?.trim().parse().ok()))
                    .unwrap_or(400);
                let mut result = eval(wpe_document::outline(limit as usize))?;
                result["tab_id"] = json!(id);
                Ok(result)
            }
            "upload_file" => {
                let selector = string("selector")?;
                let name = string("name")?;
                let binding = eval(wpe_forms::bind_file(selector, &tab.url))?;
                let token = binding["token"]
                    .as_str()
                    .ok_or_else(|| unavailable("Missing file input"))?;
                let bytes = upload_bytes(&self.support_dir, name)?;
                let payload = CString::new(base64_encode(&bytes)).expect("base64 contains no NUL");
                let unknown = || {
                    CoreError::new(
                        "outcome_unknown",
                        "File assignment was not confirmed. Inspect the tab before acting again.",
                    )
                };
                let mut receipt = tab
                    .view
                    .evaluate(&wpe_forms::assign_file(token, name), false, Some(&payload))
                    .map_err(|_| unknown())?;
                if let Some(code @ ("stale_handle" | "document_changed")) =
                    receipt["error"].as_str()
                {
                    return Err(CoreError::new(code, "File input changed before assignment"));
                }
                if receipt["verified"] != true || receipt["files"] != json!([name]) {
                    return Err(unknown());
                }
                receipt["tab_id"] = json!(id);
                receipt["selector"] = json!(selector);
                receipt["name"] = json!(name);
                Ok(receipt)
            }
            "fill" | "select_option" | "scroll_into_view" => {
                let opt = |key: &str| args.get(key).and_then(Value::as_str);
                let script = match call.tool.as_str() {
                    "fill" => {
                        let text = string("text")?;
                        if text.len() > MAX_FILL_BYTES {
                            return Err(CoreError::new("out_of_range", "Fill text too long"));
                        }
                        wpe_forms::fill(string("handle")?, text)
                    }
                    "select_option" => wpe_forms::select_option(
                        opt("handle"),
                        opt("selector"),
                        opt("label"),
                        opt("value"),
                    ),
                    _ => wpe_document::scroll_into_view(string("handle")?),
                };
                let mut result = eval(script)?;
                result["tab_id"] = json!(id);
                result["delivered"] = json!(true);
                if let Some(handle) = opt("handle") {
                    result["handle"] = json!(handle);
                }
                Ok(result)
            }
            "click" | "click_at" | "press_key" | "scroll" => {
                let mut result = json!({"tab_id":id,"delivered":true});
                let mut key = None;
                let (mut dx, mut dy) = (0., 0.);
                let (kind, script) = match call.tool.as_str() {
                    "scroll" => {
                        dx = bounded_delta(args, "delta_x")?;
                        dy = bounded_delta(args, "delta_y")?;
                        result["delta"] = json!({"x":dx, "y":dy});
                        result["url"] = json!(tab.url);
                        if dx == 0. && dy == 0. {
                            result["scroll"] = eval(SCROLL_SCRIPT.into())?;
                            result["delivered"] = json!(false);
                            return Ok(result);
                        }
                        (Input::Wheel, wpe_dom::wheel(dx, dy, SCROLL_SCRIPT))
                    }
                    "press_key" => {
                        if args.contains_key("modifiers") {
                            return Err(unavailable("WPE key modifiers are unsupported"));
                        }
                        let handle = string("handle")?;
                        let name = match string("key")? {
                            " " => "Space",
                            other => other,
                        };
                        key = Some(CString::new(name).map_err(|_| unavailable("Invalid key"))?);
                        result["key"] = json!(name);
                        result["modifiers"] = json!(0);
                        result["handle"] = json!(handle);
                        (Input::Key, wpe_dom::key(handle, name))
                    }
                    _ => {
                        if args.get("click_count").is_some_and(|v| v != 1 && v != "1") {
                            return Err(unavailable("WPE supports one primary click"));
                        }
                        result["click_count"] = json!(1);
                        result["dispatched"] = json!(true);
                        let script = if call.tool == "click" {
                            let handle = string("handle")?;
                            result["handle"] = json!(handle);
                            wpe_dom::point(handle)
                        } else {
                            let coord = |key: &str| {
                                args.get(key)
                                    .and_then(Value::as_f64)
                                    .filter(|v| v.is_finite() && *v >= 0.)
                                    .ok_or_else(|| {
                                        CoreError::new(
                                            "out_of_range",
                                            "Invalid viewport coordinate",
                                        )
                                    })
                            };
                            let (x, y) = (coord("x")?, coord("y")?);
                            result["point"] = json!({"x":x,"y":y});
                            wpe_dom::click_at(x, y)
                        };
                        (Input::Click, script)
                    }
                };
                let wheel = matches!(kind, Input::Wheel);
                // All native input must have a presented document before we
                // bind a target and arm the one-shot event observer.
                let body = if wheel {
                    script
                } else {
                    format!("return {script};")
                };
                let point = tab.view.evaluate(&body, true, None).map_err(unavailable)?;
                if let Some(error) = point["error"].as_str() {
                    return Err(CoreError::new(error, "WPE input target unavailable"));
                }
                let coord = |axis: &str| {
                    point[axis]
                        .as_f64()
                        .ok_or_else(|| unavailable("No input point"))
                };
                let (x, y) = (coord("x")?, coord("y")?);
                let ptr = checked(|e| unsafe {
                    crab_view_input(
                        tab.view.0.as_ptr(),
                        kind,
                        x,
                        y,
                        key.as_ref().map_or(std::ptr::null(), |s| s.as_ptr()),
                        dx,
                        dy,
                        e,
                    )
                })
                .map_err(unavailable)?;
                let receipt = View::take_json(ptr).unwrap_or(Value::Null);
                if wheel && receipt["x"].is_number() && receipt["y"].is_number() {
                    result["scroll"] = receipt;
                } else if wheel || receipt != true {
                    let reason = match receipt.as_str() {
                        Some("target") => "Wheel target changed.",
                        Some("position") => "Wheel position differed.",
                        Some("delta") => "Wheel delta differed.",
                        Some("deadline") => "Wheel delivery deadline expired.",
                        _ => "Input delivery could not be confirmed.",
                    };
                    return Err(CoreError::new(
                        "outcome_unknown",
                        format!("{reason} Inspect the tab before acting again."),
                    ));
                }
                Ok(result)
            }
            "screenshot" => {
                if args.get("full_page").is_some_and(|v| v != false) {
                    return Err(unavailable("Only viewport snapshots are available"));
                }
                let limit = args
                    .get("max_pixel_size")
                    .and_then(Value::as_u64)
                    .unwrap_or(1200)
                    .clamp(1, 4000);
                let css = eval("[window.innerWidth,window.innerHeight]".into())?;
                let bytes = tab.view.snapshot().map_err(unavailable)?;
                let (png, width, height) =
                    normalize_png(&bytes, limit as u32).map_err(unavailable)?;
                if png.len() > MAX_SCREENSHOT_BYTES {
                    return Err(CoreError::new("out_of_range", "PNG exceeds 8 MiB"));
                }
                Ok(
                    json!({"tab_id":id,"format":"png","encoding":"base64","width":width,"height":height,
                    "css_width":css[0],"css_height":css[1],"is_truncated":false,"bytes":png.len(),"data":base64_encode(&png)}),
                )
            }
            "close_tab" => {
                self.document
                    .close_tab(&self.window, &self.space, &item, false, 0.0)
                    .map_err(|e| unavailable(e.to_string()))?;
                self.tabs.remove(id);
                if self.active.as_ref() == Some(&item) {
                    self.active = self.tabs.keys().next().cloned().map(SidebarItemID::new);
                    if let Some(active) = &self.active {
                        let _ = self.document.select_item(&self.window, &self.space, active);
                    }
                }
                Ok(json!({"tab_id":id,"closed":true}))
            }
            _ => Err(unavailable("Tool not available in WPE")),
        }
    }
}
