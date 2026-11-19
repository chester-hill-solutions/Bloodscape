//! Connection-owned background tab effects and nonblocking renderer/navigation work.
use super::*;
use base64::{Engine as _, engine::general_purpose::STANDARD as BASE64};
use crab_agent::{
    interaction::{
        DiffMode, InteractionRequest, ScreenshotOutput, SelectionChoice, SelectionTarget,
    },
    journey::{self, JourneyRequest, NavigationObservation, TabOwnership, ValidatedPageText},
    provider::{
        ApprovalSubject, BrowserProvider, ProviderCall, ProviderError, ProviderResult,
        ProviderStart,
    },
    reads::{self, ReadContext},
};
use crab_cef::{
    page_interaction::{
        DomOutlineRequest, DomOutlineRequestId, SelectOptionChoice, SelectOptionTarget,
    },
    page_text::{PageTextRequest, PageTextRequestId, PageTextStatus},
    runtime::{
        CefError, ElementHandlesRequest, ElementHandlesRequestId, PageAction, PageActionDiff,
        PageActionRefusal, PageActionRequest, PageActionRequestId, ScreenshotRequest,
        ScreenshotRequestId, ScrollRequest, ScrollRequestId,
    },
};
use crab_protocol::{
    grant::Capability,
    tool::{
        PageChange, PageChangeCounts, PageChangeEntry, ToolCallOutcome, ToolProvenance, ToolResult,
        Verification,
    },
};
use serde_json::{Value, json};
use std::{collections::BTreeSet, time::Instant};

const TOOLS: &[&str] = &[
    "list_windows",
    "list_spaces",
    "list_tabs",
    "get_tab",
    "get_active_context",
    "list_profiles",
    "open_tab",
    "navigate",
    "wait_for_navigation",
    "get_page_text",
    "get_dom_outline",
];
const INTERACTION_TOOLS: &[&str] = &[
    "list_windows",
    "list_spaces",
    "list_tabs",
    "get_tab",
    "get_active_context",
    "list_profiles",
    "open_tab",
    "navigate",
    "wait_for_navigation",
    "get_page_text",
    "get_dom_outline",
    "get_element_handles",
    "click",
    "fill",
    "scroll",
    "scroll_into_view",
    "screenshot",
    "select_option",
    "press_key",
];

#[derive(Default)]
pub(super) struct JourneyState {
    pub enabled: bool,
    pub interaction_enabled: bool,
    owners: TabOwnership,
    pending: BTreeMap<u64, Pending>,
    next_ticket: u64,
    navigation: BTreeMap<SidebarItemID, NavigationFence>,
    pub timeouts: BTreeMap<SidebarItemID, String>,
    pub timeout_versions: BTreeMap<SidebarItemID, u64>,
}
struct NavigationFence {
    version: u64,
    observed: bool,
}
enum Pending {
    Navigation {
        item: SidebarItemID,
        browser: BrowserId,
        deadline: Instant,
    },
    Text {
        item: SidebarItemID,
        browser: BrowserId,
        native: PageTextRequestId,
    },
    DomOutline {
        item: SidebarItemID,
        browser: BrowserId,
        native: DomOutlineRequestId,
        document_version: u64,
        url: String,
    },
    ElementHandles {
        item: SidebarItemID,
        browser: BrowserId,
        native: ElementHandlesRequestId,
        document_version: u64,
        url: String,
    },
    PageAction {
        item: SidebarItemID,
        browser: BrowserId,
        native: PageActionRequestId,
        document_version: u64,
        tool: String,
    },
    Scroll {
        item: SidebarItemID,
        browser: BrowserId,
        native: ScrollRequestId,
        document_version: u64,
    },
    Screenshot {
        item: SidebarItemID,
        browser: BrowserId,
        native: ScreenshotRequestId,
        document_version: u64,
        full_page: bool,
        output: ScreenshotOutput,
        call_id: String,
    },
}
pub(super) struct JourneyProvider<'a> {
    pub state: &'a mut State,
}
fn failed(code: &str, message: impl Into<String>) -> ProviderError {
    ProviderError::new(code, message)
}
fn contract_error(e: journey::JourneyError) -> ProviderError {
    ProviderError::new(e.code(), e.to_string())
}
fn native_error(e: CefError) -> ProviderError {
    let code = match e {
        CefError::PageTextTimedOut(_) => "timed_out",
        CefError::PageDocumentChanged(_) => "document_changed",
        CefError::PageActionDocumentChanged(_) => "document_changed",
        CefError::PageScrollDocumentChanged(_) => "document_changed",
        CefError::PageScrollTimedOut(_) => "timed_out",
        CefError::ScreenshotTimedOut(_) => "timed_out",
        CefError::ScreenshotDocumentChanged(_) => "document_changed",
        CefError::ScreenshotUnavailable(_) => "not_displayed",
        CefError::InvalidScreenshotRequest => "out_of_range",
        CefError::InvalidPageScrollRequest => "out_of_range",
        CefError::UnknownPageScroll(_) => "no_such_tab",
        CefError::InvalidElementSelector(_) => "invalid_selector",
        CefError::PageBrowserClosed(_) => "no_such_tab",
        CefError::PageActionNoSuchHandle(_) => "no_such_handle",
        CefError::PageActionNotActionable(_) => "not_actionable",
        CefError::PageActionRefused(_, reason) => match reason {
            PageActionRefusal::NotDisplayed => "not_displayed",
            PageActionRefusal::NotEditable => "not_editable",
            PageActionRefusal::OutsideViewport => "outside_viewport",
            PageActionRefusal::NotActionable => "not_actionable",
        },
        CefError::InvalidPageTextRequest => "out_of_range",
        _ => "state_unavailable",
    };
    ProviderError::new(code, e.to_string())
}

impl JourneyProvider<'_> {
    fn verify_profile(&self, call: &ProviderCall) -> Result<(), ProviderError> {
        if self.state.shutdown || self.state.ui.close_flow.window_closing() {
            return Err(failed("state_unavailable", "The browser is closing."));
        }
        if profiles::agent_profile_id(self.state) != Some(call.grant.profile_id.raw_value.as_str())
        {
            return Err(failed(
                "no_agent_profile",
                "The grant is not bound to this app's dedicated agent profile.",
            ));
        }
        let profile = self.state.document.workspace().profiles.iter().find(|p| {
            p.pointer("/id/rawValue")
                .and_then(serde_json::Value::as_str)
                == Some(call.grant.profile_id.raw_value.as_str())
        });
        if !profile.is_some_and(|p| {
            p["isAgentProfile"].as_bool() == Some(true) && p["isIncognito"].as_bool() == Some(false)
        }) {
            return Err(failed(
                "no_agent_profile",
                "The grant is not bound to a nonprivate agent profile.",
            ));
        }
        Ok(())
    }
    fn owned(
        &self,
        call: &ProviderCall,
        raw: &str,
        action: bool,
    ) -> Result<(SidebarItemID, BrowserId), ProviderError> {
        self.verify_profile(call)?;
        let item = SidebarItemID::new(raw);
        let location = self
            .state
            .document
            .workspace()
            .item_location(&item)
            .ok_or_else(|| {
                failed(
                    "no_such_tab",
                    "No such tab. Call list_tabs for current IDs.",
                )
            })?;
        let window = self
            .state
            .document
            .workspace()
            .window(location.0)
            .ok_or_else(|| failed("no_such_tab", "The tab's window is gone."))?;
        let space = window
            .spaces
            .iter()
            .find(|s| &s.id == location.1)
            .ok_or_else(|| failed("no_such_tab", "The tab's space is gone."))?;
        if space.profile_id.as_str() != call.grant.profile_id.raw_value {
            return Err(failed(
                "foreign_item",
                "The tab is outside this session's profile.",
            ));
        }
        self.state
            .journey
            .owners
            .require_owner(&call.session_id, raw)
            .map_err(contract_error)?;
        if action && self.state.active_id().as_ref() == Some(&item) {
            return Err(failed(
                "foreign_item",
                "This preview does not navigate a foreground tab. Use a background tab opened by this connection.",
            ));
        }
        let browser = *self.state.ui.browsers.get(&item).ok_or_else(|| {
            failed(
                "state_unavailable",
                "The tab has no existing browser. A read never creates one.",
            )
        })?;
        Ok((item, browser))
    }
    fn snapshot(
        &self,
        browser: BrowserId,
    ) -> Result<crab_cef::runtime::BrowserSnapshot, ProviderError> {
        self.state
            .engine
            .borrow()
            .as_ref()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
            .browser_state(browser)
            .map_err(native_error)
    }

    fn cancel_native(&mut self, pending: &Pending) {
        let engine = self.state.engine.clone();
        let mut slot = engine.borrow_mut();
        let Some(runtime) = slot.as_mut() else {
            return;
        };
        match pending {
            Pending::Text { native, .. } => {
                let _ = runtime.cancel_page_text(*native);
            }
            Pending::DomOutline { native, .. } => {
                let _ = runtime.cancel_dom_outline(*native);
            }
            Pending::ElementHandles { native, .. } => {
                let _ = runtime.cancel_element_handles(*native);
            }
            Pending::PageAction { native, .. } => {
                let _ = runtime.cancel_page_action(*native);
            }
            Pending::Scroll { native, .. } => {
                let _ = runtime.cancel_page_scroll(*native);
            }
            Pending::Screenshot { native, .. } => {
                let _ = runtime.cancel_screenshot(*native);
            }
            Pending::Navigation { .. } => {}
        }
    }

    fn pending_target(
        &self,
        call: &ProviderCall,
        item: &SidebarItemID,
        browser: BrowserId,
    ) -> Result<(), ProviderError> {
        let (_, current_browser) = self.owned(call, item.as_str(), false)?;
        if current_browser != browser {
            return Err(failed(
                "state_unavailable",
                "The tab's browser changed during the operation.",
            ));
        }
        let slot = self.state.engine.borrow();
        let runtime = slot
            .as_ref()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?;
        let profile = runtime.browser_profile(browser).map_err(native_error)?;
        if profile.id.as_str() != call.grant.profile_id.raw_value {
            return Err(failed(
                "foreign_item",
                "The browser profile changed during the operation.",
            ));
        }
        let snapshot = runtime.browser_state(browser).map_err(native_error)?;
        if snapshot.closed {
            return Err(failed(
                "no_such_tab",
                "The tab closed during the operation.",
            ));
        }
        Ok(())
    }

    fn blocked_dialog(&self, browser: BrowserId) -> Option<ProviderError> {
        self.state.engine.borrow().as_ref().and_then(|runtime|runtime.pending_dialogs().ok())
            .filter(|dialogs|dialogs.iter().any(|dialog|dialog.browser_id==browser))
            .map(|_|failed("dialog_open","This page needs a deliberate response. Review its page request before continuing."))
    }
    fn navigation_started(&mut self, item: &SidebarItemID, version: u64) -> bool {
        let Some(fence) = self.state.journey.navigation.get_mut(item) else {
            return true;
        };
        fence.observed |= version > fence.version;
        fence.observed
    }
    fn ticket(&mut self, pending: Pending) -> ProviderStart {
        self.state.journey.next_ticket = self
            .state
            .journey
            .next_ticket
            .checked_add(1)
            .expect("provider ticket sequence exhausted");
        let id = self.state.journey.next_ticket;
        self.state.journey.pending.insert(id, pending);
        ProviderStart::Pending(id)
    }
    fn begin_journey(
        &mut self,
        call: &ProviderCall,
        request: JourneyRequest,
    ) -> Result<ProviderStart, ProviderError> {
        self.verify_profile(call)?;
        match request {
            JourneyRequest::OpenTab { url, space_id } => {
                if !call.grant.capabilities.contains(&Capability::ActTabsOwn) {
                    return Err(failed("denied", "Missing act:tabs(own)."));
                }
                let agent_space = profiles::agent_space_id(self.state).ok_or_else(|| {
                    failed(
                        "state_unavailable",
                        "The dedicated agent space is unavailable.",
                    )
                })?;
                if space_id
                    .as_deref()
                    .is_some_and(|id| id != agent_space.as_str())
                {
                    return Err(failed(
                        "foreign_item",
                        "This preview opens only in its dedicated agent space.",
                    ));
                }
                let own_space = self
                    .state
                    .document
                    .workspace()
                    .window(&self.state.ui.window)
                    .and_then(|w| w.spaces.iter().find(|s| &s.id == agent_space))
                    .ok_or_else(|| {
                        failed("state_unavailable", "The agent space is unavailable.")
                    })?;
                if own_space.profile_id.as_str() != call.grant.profile_id.raw_value {
                    return Err(failed(
                        "foreign_item",
                        "The selected space is outside the session profile.",
                    ));
                }
                if self.state.next_id > 999_999_999_997 {
                    return Err(failed(
                        "state_unavailable",
                        "The tab ID sequence is exhausted.",
                    ));
                }
                let item = SidebarItemID::new(agent::new_id("si", self.state.next_id));
                let pane = PaneID::new(agent::new_id("pn", self.state.next_id + 1));
                let mut staged = self.state.document.clone();
                staged
                    .open_tab(
                        &self.state.ui.window,
                        agent_space,
                        pane,
                        item.clone(),
                        None,
                        url.clone(),
                        false,
                    )
                    .map_err(|e| failed("state_unavailable", e.to_string()))?;
                let actual = url.as_deref().unwrap_or("about:blank");
                let profile = profiles::spec_for_space(self.state, agent_space)
                    .map_err(|error| failed("state_unavailable", error))?;
                if profile.id.as_str() != call.grant.profile_id.raw_value {
                    return Err(failed(
                        "foreign_item",
                        "The browser profile differs from this session.",
                    ));
                }
                let browser = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
                    .create_background_browser_in_profile(&profile, self.state.ui.viewport, actual)
                    .map_err(native_error)?;
                if let Err(e) = self
                    .state
                    .journey
                    .owners
                    .claim_new(&call.session_id, item.as_str())
                {
                    if let Some(runtime) = self.state.engine.borrow_mut().as_mut() {
                        let _ = runtime.close(browser);
                    }
                    return Err(contract_error(e));
                }
                self.state.next_id += 2;
                self.state.document = staged;
                self.state.ui.browsers.insert(item.clone(), browser);
                self.state.journey.navigation.insert(
                    item.clone(),
                    NavigationFence {
                        version: 0,
                        observed: false,
                    },
                );
                Ok(ProviderStart::Complete(Ok(journey::action_result(
                    "open_tab",
                    item.as_str(),
                    url.as_deref(),
                    "Opened a background tab owned by this connection.",
                ))))
            }
            JourneyRequest::Navigate { tab_id, url, .. } => {
                let (item, browser) = self.owned(call, &tab_id, true)?;
                if let Some(error) = self.blocked_dialog(browser) {
                    return Err(error);
                }
                if !call.grant.capabilities.contains(&Capability::ActTabsOwn) {
                    return Err(failed("denied", "Missing act:tabs(own)."));
                }
                let before = self.snapshot(browser)?.document_version;
                self.state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
                    .load_url(browser, &url)
                    .map_err(native_error)?;
                self.state.journey.navigation.insert(
                    item.clone(),
                    NavigationFence {
                        version: before,
                        observed: false,
                    },
                );
                Ok(ProviderStart::Complete(Ok(journey::action_result(
                    "navigate",
                    item.as_str(),
                    Some(&url),
                    "Navigating this connection's background tab.",
                ))))
            }
            JourneyRequest::WaitForNavigation { tab_id, timeout } => {
                let (item, browser) = self.owned(call, &tab_id, false)?;
                Ok(self.ticket(Pending::Navigation {
                    item,
                    browser,
                    deadline: Instant::now() + timeout,
                }))
            }
            JourneyRequest::PageText {
                tab_id,
                limit,
                offset,
                mutation_gen,
                include_option_lists,
            } => {
                let (item, browser) = self.owned(call, &tab_id, false)?;
                if let Some(error) = self.blocked_dialog(browser) {
                    return Err(error);
                }
                if !call.grant.capabilities.contains(&Capability::ReadPage) {
                    return Err(failed("denied", "Missing read:page."));
                }
                let snapshot = self.snapshot(browser)?;
                if !self.navigation_started(&item, snapshot.document_version) {
                    return Err(failed(
                        "state_unavailable",
                        "Navigation has not yet started. Call wait_for_navigation before reading.",
                    ));
                }
                let request = PageTextRequest {
                    browser,
                    max_bytes: limit,
                    offset,
                    mutation_gen,
                    include_option_lists,
                    timeout: Duration::from_secs(5),
                };
                let native = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
                    .begin_page_text(request)
                    .map_err(native_error)?;
                Ok(self.ticket(Pending::Text {
                    item,
                    browser,
                    native,
                }))
            }
            JourneyRequest::DomOutline {
                tab_id,
                max_nodes,
                frame_id,
            } => {
                if frame_id.is_some() {
                    return Err(failed(
                        "unavailable",
                        "This preview reads the top document only.",
                    ));
                }
                let (item, browser) = self.owned(call, &tab_id, false)?;
                if !call.grant.capabilities.contains(&Capability::ReadPage) {
                    return Err(failed("denied", "Missing read:page."));
                }
                if let Some(error) = self.blocked_dialog(browser) {
                    return Err(error);
                }
                let snapshot = self.snapshot(browser)?;
                let native = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
                    .begin_dom_outline(DomOutlineRequest {
                        browser,
                        expected_document_version: snapshot.document_version,
                        max_nodes,
                        timeout: Duration::from_secs(5),
                    })
                    .map_err(native_error)?;
                Ok(self.ticket(Pending::DomOutline {
                    item,
                    browser,
                    native,
                    document_version: snapshot.document_version,
                    url: snapshot.url,
                }))
            }
        }
    }

    fn begin_interaction(
        &mut self,
        call: &ProviderCall,
        request: InteractionRequest,
    ) -> Result<ProviderStart, ProviderError> {
        if !self.state.journey.interaction_enabled {
            return Err(failed(
                "state_unavailable",
                "Page interaction is not enabled for this endpoint.",
            ));
        }
        match request {
            InteractionRequest::ElementHandles {
                tab_id,
                max_handles,
                selector,
                frame_id: _,
            } => {
                let (item, browser) = self.owned(call, &tab_id, false)?;
                if !call.grant.capabilities.contains(&Capability::ReadPage) {
                    return Err(failed("denied", "Missing read:page."));
                }
                if let Some(error) = self.blocked_dialog(browser) {
                    return Err(error);
                }
                let snapshot = self.snapshot(browser)?;
                let native = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
                    .begin_element_handles(ElementHandlesRequest {
                        browser,
                        expected_document_version: snapshot.document_version,
                        // The wire catalog allows 1000; the native report is deliberately capped
                        // at 200 to keep renderer messages bounded and reports truncation.
                        max_handles: max_handles.min(200),
                        scope_selector: selector,
                        timeout: Duration::from_secs(2),
                    })
                    .map_err(native_error)?;
                Ok(self.ticket(Pending::ElementHandles {
                    item,
                    browser,
                    native,
                    document_version: snapshot.document_version,
                    url: snapshot.url,
                }))
            }
            InteractionRequest::Click {
                tab_id,
                handle,
                click_count,
                diff,
            } => self.begin_page_action(
                call,
                tab_id,
                "click",
                PageAction::Click {
                    handle,
                    click_count,
                },
                diff,
            ),
            InteractionRequest::Fill {
                tab_id,
                handle,
                text,
                diff,
            } => self.begin_page_action(
                call,
                tab_id,
                "fill",
                PageAction::Fill { handle, text },
                diff,
            ),
            InteractionRequest::PressKey {
                tab_id,
                handle,
                key,
                modifiers,
                diff,
            } => self.begin_page_action(
                call,
                tab_id,
                "press_key",
                PageAction::PressKey {
                    handle,
                    key,
                    modifiers,
                },
                diff,
            ),
            InteractionRequest::SelectOption {
                tab_id,
                target,
                choice,
                diff,
            } => self.begin_page_action(
                call,
                tab_id,
                "select_option",
                PageAction::SelectOption {
                    target: match target {
                        SelectionTarget::Handle(handle) => SelectOptionTarget::Handle(handle),
                        SelectionTarget::Selector(selector) => {
                            SelectOptionTarget::Selector(selector)
                        }
                    },
                    choice: match choice {
                        SelectionChoice::Label(label) => SelectOptionChoice::Label(label),
                        SelectionChoice::Value(value) => SelectOptionChoice::Value(value),
                    },
                },
                diff,
            ),
            InteractionRequest::Scroll {
                tab_id,
                delta_x,
                delta_y,
            } => self.begin_scroll(call, tab_id, delta_x, delta_y),
            InteractionRequest::ScrollIntoView { tab_id, handle } => self.begin_page_action(
                call,
                tab_id,
                "scroll_into_view",
                PageAction::ScrollIntoView { handle },
                DiffMode::None,
            ),
            InteractionRequest::Screenshot {
                tab_id,
                max_pixel_size,
                full_page,
                output,
            } => self.begin_screenshot(call, tab_id, max_pixel_size, full_page, output),
        }
    }

    fn begin_scroll(
        &mut self,
        call: &ProviderCall,
        tab_id: String,
        delta_x: f64,
        delta_y: f64,
    ) -> Result<ProviderStart, ProviderError> {
        let (item, browser) = self.owned(call, &tab_id, true)?;
        if !call.grant.capabilities.contains(&Capability::ActPage) {
            return Err(failed("denied", "Missing act:page."));
        }
        if let Some(error) = self.blocked_dialog(browser) {
            return Err(error);
        }
        let snapshot = self.snapshot(browser)?;
        let native = self
            .state
            .engine
            .borrow_mut()
            .as_mut()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
            .begin_page_scroll(ScrollRequest {
                browser,
                expected_document_version: snapshot.document_version,
                delta_x,
                delta_y,
                timeout: Duration::from_secs(5),
            })
            .map_err(native_error)?;
        Ok(self.ticket(Pending::Scroll {
            item,
            browser,
            native,
            document_version: snapshot.document_version,
        }))
    }

    fn begin_screenshot(
        &mut self,
        call: &ProviderCall,
        tab_id: String,
        max_pixel_size: u32,
        full_page: bool,
        output: ScreenshotOutput,
    ) -> Result<ProviderStart, ProviderError> {
        let (item, browser) = self.owned(call, &tab_id, false)?;
        if !call.grant.capabilities.contains(&Capability::ReadPage) {
            return Err(failed("denied", "Missing read:page."));
        }
        if let Some(error) = self.blocked_dialog(browser) {
            return Err(error);
        }
        let snapshot = self.snapshot(browser)?;
        let native = self
            .state
            .engine
            .borrow_mut()
            .as_mut()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
            .begin_screenshot(ScreenshotRequest {
                browser,
                expected_document_version: snapshot.document_version,
                max_pixel_size,
                full_page,
                timeout: Duration::from_secs(7),
            })
            .map_err(native_error)?;
        Ok(self.ticket(Pending::Screenshot {
            item,
            browser,
            native,
            document_version: snapshot.document_version,
            full_page,
            output,
            call_id: call.call_id.clone(),
        }))
    }

    fn begin_page_action(
        &mut self,
        call: &ProviderCall,
        tab_id: String,
        tool: &'static str,
        action: PageAction,
        diff: DiffMode,
    ) -> Result<ProviderStart, ProviderError> {
        let (item, browser) = self.owned(call, &tab_id, true)?;
        if !call.grant.capabilities.contains(&Capability::ActPage) {
            return Err(failed("denied", "Missing act:page."));
        }
        if let Some(error) = self.blocked_dialog(browser) {
            return Err(error);
        }
        let snapshot = self.snapshot(browser)?;
        let native = self
            .state
            .engine
            .borrow_mut()
            .as_mut()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
            .begin_page_action(PageActionRequest {
                browser,
                expected_document_version: snapshot.document_version,
                timeout: Duration::from_secs(5),
                include_diff: diff != DiffMode::None,
                action,
            })
            .map_err(native_error)?;
        Ok(self.ticket(Pending::PageAction {
            item,
            browser,
            native,
            document_version: snapshot.document_version,
            tool: tool.into(),
        }))
    }
}

impl JourneyProvider<'_> {
    fn screenshot_path(&self, call_id: &str) -> Option<PathBuf> {
        let safe: String = call_id
            .chars()
            .filter(|ch| ch.is_ascii_alphanumeric() || *ch == '-' || *ch == '_')
            .collect();
        if safe.is_empty() {
            return None;
        }
        let root = self.state.agent_support.clone()?;
        Some(root.join("agent-screenshots").join(format!("{safe}.png")))
    }
}

fn write_screenshot(path: &std::path::Path, png: &[u8]) -> std::io::Result<()> {
    use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
    let parent = path.parent().ok_or_else(|| {
        std::io::Error::new(
            std::io::ErrorKind::InvalidInput,
            "screenshot path has no parent",
        )
    })?;
    std::fs::create_dir_all(parent)?;
    std::fs::set_permissions(parent, std::fs::Permissions::from_mode(0o700))?;
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(path)?;
    use std::io::Write as _;
    file.write_all(png)?;
    file.sync_all()
}

impl BrowserProvider for JourneyProvider<'_> {
    fn implemented_tools(&self) -> &[&str] {
        if self.state.journey.interaction_enabled {
            INTERACTION_TOOLS
        } else {
            TOOLS
        }
    }
    fn approval_subject(&self, call: &ProviderCall) -> Option<ApprovalSubject> {
        let tab_id = call.arguments.get("tab_id")?.as_str()?;
        let (origin, title) = if call.tool == "navigate" {
            // A foreign or unknown tab must not be able to raise an approval.
            self.owned(call, tab_id, true).ok()?;
            let url = call.arguments.get("url")?.as_str()?;
            (crab_agent::policy::origin_of(url)?, None)
        } else if matches!(
            call.tool.as_str(),
            "click" | "fill" | "press_key" | "select_option" | "scroll"
        ) {
            let (_, browser) = self.owned(call, tab_id, true).ok()?;
            let snapshot = self.snapshot(browser).ok()?;
            (
                crab_agent::policy::origin_of(&snapshot.url)?,
                Some(snapshot.title),
            )
        } else {
            return None;
        };
        let category = crab_agent::policy::sensitive_category(&origin)?;
        Some(ApprovalSubject {
            origin: Some(origin),
            title,
            reason: format!(
                "This is a {category} site. Every agent action here needs the person's approval."
            ),
        })
    }
    fn known_ids(&self) -> BTreeSet<String> {
        let mut known = BTreeSet::new();
        for window in &self.state.document.workspace().windows {
            known.insert(window.id.as_str().into());
            for space in &window.spaces {
                known.insert(space.id.as_str().into());
                known.insert(space.profile_id.as_str().into());
                for item in space
                    .top_apps
                    .iter()
                    .chain(&space.pinned)
                    .chain(&space.unpinned)
                {
                    known.insert(item.id.as_str().into());
                }
            }
        }
        known
    }
    fn begin(&mut self, call: &ProviderCall) -> ProviderStart {
        if reads::IMPLEMENTED_TOOLS.contains(&call.tool.as_str()) {
            let live = agent::live(self.state);
            return ProviderStart::Complete(
                reads::read(
                    &call.tool,
                    &call.arguments,
                    &call.grant,
                    &ReadContext {
                        document: &self.state.document,
                        active_window: &self.state.ui.window,
                        live: &live,
                    },
                )
                .map_err(|e| failed(e.code(), e.to_string())),
            );
        }
        if matches!(
            call.tool.as_str(),
            "get_element_handles"
                | "click"
                | "fill"
                | "scroll"
                | "scroll_into_view"
                | "screenshot"
                | "select_option"
                | "press_key"
        ) {
            return match InteractionRequest::parse(&call.tool, &call.arguments)
                .map_err(contract_error)
                .and_then(|request| self.begin_interaction(call, request))
            {
                Ok(value) => value,
                Err(error) => ProviderStart::Complete(Err(error)),
            };
        }
        match JourneyRequest::parse(&call.tool, &call.arguments)
            .map_err(contract_error)
            .and_then(|request| self.begin_journey(call, request))
        {
            Ok(value) => value,
            Err(error) => ProviderStart::Complete(Err(error)),
        }
    }
    fn poll(&mut self, call: &ProviderCall, ticket: u64) -> Option<ProviderResult> {
        let pending = self.state.journey.pending.remove(&ticket)?;
        let (item, browser) = match &pending {
            Pending::Navigation { item, browser, .. }
            | Pending::Text { item, browser, .. }
            | Pending::DomOutline { item, browser, .. }
            | Pending::ElementHandles { item, browser, .. }
            | Pending::PageAction { item, browser, .. }
            | Pending::Scroll { item, browser, .. }
            | Pending::Screenshot { item, browser, .. } => (item.clone(), *browser),
        };
        if let Err(error) = self.pending_target(call, &item, browser) {
            self.cancel_native(&pending);
            let is_action = matches!(&pending, Pending::PageAction { .. });
            return Some(Err(if is_action {
                failed(
                    "outcome_unknown",
                    "The page action may have completed before its tab or grant changed. Inspect the current page before retrying.",
                )
            } else {
                error
            }));
        }
        if !matches!(&pending, Pending::PageAction { .. }) {
            if let Some(error) = self.blocked_dialog(browser) {
                self.cancel_native(&pending);
                return Some(Err(error));
            }
        }
        match pending {
            Pending::Navigation { deadline, .. } => {
                let observed = match self.snapshot(browser) {
                    Ok(value) => value,
                    Err(error) => return Some(Err(error)),
                };
                let started = self.navigation_started(&item, observed.document_version);
                let timed_out = Instant::now() >= deadline;
                if started && !observed.loading || timed_out {
                    Some(Ok(journey::navigation_wait_result(
                        item.as_str(),
                        &NavigationObservation {
                            url: (!observed.url.is_empty()).then_some(observed.url),
                            title: observed.title,
                            is_loading: observed.loading,
                            timed_out,
                            observed_at: crab_agent::endpoint::iso_now(),
                        },
                    )))
                } else {
                    self.state.journey.pending.insert(
                        ticket,
                        Pending::Navigation {
                            item,
                            browser,
                            deadline,
                        },
                    );
                    None
                }
            }
            Pending::Text { native, .. } => {
                let result = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or(CefError::NotInitialized)
                    .and_then(|runtime| runtime.poll_page_text(native));
                match result {
                    Ok(None) => {
                        self.state.journey.pending.insert(
                            ticket,
                            Pending::Text {
                                item,
                                browser,
                                native,
                            },
                        );
                        None
                    }
                    Err(error) => {
                        if matches!(error, CefError::PageTextTimedOut(_)) {
                            if let Ok(snapshot) = self.snapshot(browser) {
                                self.state
                                    .journey
                                    .timeout_versions
                                    .insert(item.clone(), snapshot.document_version);
                            }
                            self.state
                                .journey
                                .timeouts
                                .insert(item, crab_agent::endpoint::iso_now());
                        }
                        Some(Err(native_error(error)))
                    }
                    Ok(Some(page)) => {
                        self.state.journey.timeouts.remove(&item);
                        self.state.journey.timeout_versions.remove(&item);
                        let current = match self.snapshot(browser) {
                            Ok(value) => value,
                            Err(error) => return Some(Err(error)),
                        };
                        if current.document_version != page.document_version
                            || current.url != page.url
                        {
                            return Some(Err(failed(
                                "document_changed",
                                "The document or URL changed during the read; start again.",
                            )));
                        }
                        if let Err(error) = self.owned(call, item.as_str(), false) {
                            return Some(Err(error));
                        }
                        let status = match page.status {
                            PageTextStatus::More => "more",
                            PageTextStatus::End => "end",
                            PageTextStatus::Empty => "empty",
                            PageTextStatus::Stale => "stale",
                        };
                        Some(journey::page_text_result(item.as_str(),&ValidatedPageText{identity_validated:true,title:page.title,url:Some(page.url),text:page.text,truncated:page.status==PageTextStatus::More,offset:page.offset,next_offset:page.next_offset,total_bytes:page.total_bytes,mutation_gen:page.mutation_gen,status:status.into(),challenge:None,stale_authority:false,document_changed:false,note:"Rendered top-document text. Page-authored values are untrusted; identity and connection ownership were rechecked after the read.".into()}).map_err(contract_error))
                    }
                }
            }
            Pending::DomOutline {
                native,
                document_version,
                url,
                ..
            } => {
                let result = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or(CefError::NotInitialized)
                    .and_then(|runtime| runtime.poll_dom_outline(native));
                match result {
                    Ok(None) => {
                        self.state.journey.pending.insert(
                            ticket,
                            Pending::DomOutline {
                                item,
                                browser,
                                native,
                                document_version,
                                url,
                            },
                        );
                        None
                    }
                    Err(error) => Some(Err(native_error(error))),
                    Ok(Some(result)) => {
                        let current = match self.snapshot(browser) {
                            Ok(snapshot) => snapshot,
                            Err(error) => return Some(Err(error)),
                        };
                        if result.browser != browser
                            || result.document_version != document_version
                            || result.document_version != current.document_version
                            || result.url.as_deref() != Some(url.as_str())
                            || current.url != url
                        {
                            return Some(Err(failed(
                                "document_changed",
                                "The page or view changed during the DOM outline read; read it again.",
                            )));
                        }
                        if let Err(error) = self.pending_target(call, &item, browser) {
                            return Some(Err(error));
                        }
                        let outline = result
                            .outline
                            .into_iter()
                            .map(|node| {
                                json!({
                                    "depth": node.depth,
                                    "tag": node.tag,
                                    "id": node.id,
                                    "classes": node.classes,
                                    "role": node.role,
                                    "label": node.label,
                                    "text": node.text,
                                    "x": node.box_css.x,
                                    "y": node.box_css.y,
                                    "width": node.box_css.width,
                                    "height": node.box_css.height,
                                    "in_viewport": node.in_viewport,
                                    "is_clipped": node.is_clipped,
                                })
                            })
                            .collect::<Vec<_>>();
                        let viewport = result.viewport_css;
                        Some(Ok(page_content_result(
                            "get_dom_outline",
                            json!({
                                "title": result.title,
                                "lang": result.lang,
                                "url": result.url,
                                "headings": [],
                                "links": [],
                                "outline": outline,
                                "viewport": {
                                    "x": viewport.x,
                                    "y": viewport.y,
                                    "width": viewport.width,
                                    "height": viewport.height,
                                },
                                "node_count": result.node_count,
                                "is_truncated": result.is_truncated,
                            }),
                            "Bounded top-document DOM outline. Coordinates are CSS pixels; page-authored content is untrusted.",
                            None,
                            None,
                        )))
                    }
                }
            }
            Pending::ElementHandles {
                native,
                document_version,
                url,
                ..
            } => {
                let result = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or(CefError::NotInitialized)
                    .and_then(|runtime| runtime.poll_element_handles(native));
                match result {
                    Ok(None) => {
                        self.state.journey.pending.insert(
                            ticket,
                            Pending::ElementHandles {
                                item,
                                browser,
                                native,
                                document_version,
                                url,
                            },
                        );
                        None
                    }
                    Err(error) => Some(Err(native_error(error))),
                    Ok(Some(result)) => {
                        let current = match self.snapshot(browser) {
                            Ok(snapshot) => snapshot,
                            Err(error) => return Some(Err(error)),
                        };
                        if result.browser != browser
                            || result.document_version != document_version
                            || result.document_version != current.document_version
                            || result.url != url
                            || result.url != current.url
                        {
                            return Some(Err(failed(
                                "document_changed",
                                "The page or view changed during the element read; read handles again.",
                            )));
                        }
                        if let Err(error) = self.pending_target(call, &item, browser) {
                            return Some(Err(error));
                        }
                        let Some(zoom_factor) = current.zoom_factor else {
                            return Some(Err(failed(
                                "state_unavailable",
                                "The browser zoom transform is unavailable; coordinates were withheld.",
                            )));
                        };
                        if !zoom_factor.is_finite() || zoom_factor <= 0.0 {
                            return Some(Err(failed(
                                "state_unavailable",
                                "The browser zoom transform is unavailable; coordinates were withheld.",
                            )));
                        }
                        let elements = result
                            .elements
                            .into_iter()
                            .map(|element| {
                                let rect = element.box_css;
                                json!({
                                    "handle": element.handle,
                                    "role": element.role,
                                    "text": element.text,
                                    "box": {
                                        "x": rect.x * zoom_factor,
                                        "y": rect.y * zoom_factor,
                                        "width": rect.width * zoom_factor,
                                        "height": rect.height * zoom_factor,
                                    },
                                    "tag": element.tag,
                                    "id": element.id,
                                    "name": element.name,
                                    "href": element.href,
                                    "native_control": element.native_control,
                                    "visible": element.visible,
                                    "enabled": element.enabled,
                                    "editable": element.editable,
                                    "receives_events": element.receives_events,
                                    "is_stable": element.is_stable,
                                    "in_viewport": element.in_viewport,
                                    "is_clipped": element.is_clipped,
                                })
                            })
                            .collect::<Vec<_>>();
                        let viewport = result.viewport_css;
                        Some(Ok(page_content_result(
                            "get_element_handles",
                            json!({
                                "tab_id": item.as_str(),
                                "url": result.url,
                                "document_version": result.document_version,
                                "mutation_gen": result.mutation_gen,
                                "viewport": {
                                    "x": viewport.x * zoom_factor,
                                    "y": viewport.y * zoom_factor,
                                    "width": viewport.width * zoom_factor,
                                    "height": viewport.height * zoom_factor,
                                },
                                "elements": elements,
                                "truncated": result.is_truncated,
                                "is_truncated": result.is_truncated,
                                "stale_authority": false,
                                "document_changed": false,
                            }),
                            "Element handles are bounded observations from this connection's own tab. Page-authored content is untrusted; handles expire when the document or DOM changes.",
                            None,
                            None,
                        )))
                    }
                }
            }
            Pending::Scroll {
                native,
                document_version,
                ..
            } => {
                let result = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or(CefError::NotInitialized)
                    .and_then(|runtime| runtime.poll_page_scroll(native));
                match result {
                    Ok(None) => {
                        self.state.journey.pending.insert(
                            ticket,
                            Pending::Scroll {
                                item,
                                browser,
                                native,
                                document_version,
                            },
                        );
                        None
                    }
                    Err(error) => Some(Err(native_error(error))),
                    Ok(Some(result)) => {
                        if result.browser != browser || result.document_version != document_version
                        {
                            return Some(Err(failed(
                                "outcome_unknown",
                                "The scroll completed against a different document. Inspect the tab before retrying.",
                            )));
                        }
                        if let Err(error) = self.pending_target(call, &item, browser) {
                            return Some(Err(failed(
                                "outcome_unknown",
                                format!(
                                    "The scroll may have completed, but tab authority changed: {}",
                                    error.message
                                ),
                            )));
                        }
                        Some(Ok(page_content_result(
                            "scroll",
                            json!({
                                "tab_id": item.as_str(),
                                "url": result.url,
                                "document_version": result.document_version,
                                "delta": { "x": result.delta_x, "y": result.delta_y },
                                "scroll": {
                                    "x": result.scroll.x,
                                    "y": result.scroll.y,
                                    "scroll_width": result.scroll.scroll_width,
                                    "scroll_height": result.scroll.scroll_height,
                                    "viewport_width": result.scroll.viewport_width,
                                    "viewport_height": result.scroll.viewport_height,
                                },
                                "delivered": true,
                            }),
                            "Reports the wheel event delivery and the top document's scroll offsets afterwards; it does not claim an inner scroller moved.",
                            None,
                            Some(ToolCallOutcome {
                                delivered: true,
                                changed: false,
                                verified: Verification::None,
                                evidence: "native_input_delivered".into(),
                            }),
                        )))
                    }
                }
            }
            Pending::Screenshot {
                native,
                document_version,
                full_page,
                output,
                call_id,
                ..
            } => {
                let result = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or(CefError::NotInitialized)
                    .and_then(|runtime| runtime.poll_screenshot(native));
                match result {
                    Ok(None) => {
                        self.state.journey.pending.insert(
                            ticket,
                            Pending::Screenshot {
                                item,
                                browser,
                                native,
                                document_version,
                                full_page,
                                output,
                                call_id,
                            },
                        );
                        None
                    }
                    Err(error) => Some(Err(native_error(error))),
                    Ok(Some(result)) => {
                        if result.browser != browser || result.document_version != document_version
                        {
                            return Some(Err(failed(
                                "outcome_unknown",
                                "The screenshot completed against a different document. Inspect the tab before retrying.",
                            )));
                        }
                        if let Err(error) = self.pending_target(call, &item, browser) {
                            return Some(Err(failed(
                                "outcome_unknown",
                                format!(
                                    "The screenshot may have completed, but tab authority changed: {}",
                                    error.message
                                ),
                            )));
                        }
                        let payload = match output {
                            ScreenshotOutput::Inline => {
                                let data = BASE64.encode(&result.png);
                                if data.len() > 3 * 1024 * 1024 {
                                    return Some(Err(failed(
                                        "out_of_range",
                                        "The inline PNG is too large for one reply; call screenshot with output=file.",
                                    )));
                                }
                                json!({
                                    "tab_id": item.as_str(),
                                    "url": result.url,
                                    "document_version": result.document_version,
                                    "format": "png",
                                    "encoding": "base64",
                                    "width": result.width,
                                    "height": result.height,
                                    "css_width": result.css_width,
                                    "css_height": result.css_height,
                                    "page_height": result.page_height,
                                    "captured_height": result.captured_height,
                                    "is_truncated": result.is_truncated,
                                    "bytes": result.png.len(),
                                    "data": data,
                                })
                            }
                            ScreenshotOutput::File => {
                                let Some(path) = self.screenshot_path(&call_id) else {
                                    return Some(Err(failed(
                                        "state_unavailable",
                                        "The agent support directory is unavailable; use output=inline.",
                                    )));
                                };
                                if let Err(error) = write_screenshot(&path, &result.png) {
                                    return Some(Err(failed(
                                        "state_unavailable",
                                        format!("Could not write the screenshot: {error}"),
                                    )));
                                }
                                json!({
                                    "tab_id": item.as_str(),
                                    "url": result.url,
                                    "document_version": result.document_version,
                                    "format": "png",
                                    "encoding": "file",
                                    "width": result.width,
                                    "height": result.height,
                                    "css_width": result.css_width,
                                    "css_height": result.css_height,
                                    "page_height": result.page_height,
                                    "captured_height": result.captured_height,
                                    "is_truncated": result.is_truncated,
                                    "bytes": result.png.len(),
                                    "path": path.to_string_lossy(),
                                })
                            }
                        };
                        Some(Ok(page_content_result(
                            "screenshot",
                            payload,
                            "The PNG is what the tab rendered at capture time. For a viewport capture, CSS sizes convert click_at points; for a full-page capture y is document-relative.",
                            None,
                            None,
                        )))
                    }
                }
            }
            Pending::PageAction {
                native,
                document_version,
                tool,
                ..
            } => {
                let result = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or(CefError::NotInitialized)
                    .and_then(|runtime| runtime.poll_page_action(native));
                match result {
                    Ok(None) => {
                        self.state.journey.pending.insert(
                            ticket,
                            Pending::PageAction {
                                item,
                                browser,
                                native,
                                document_version,
                                tool,
                            },
                        );
                        None
                    }
                    Err(error) => Some(Err(native_error(error))),
                    Ok(Some(result)) => {
                        if result.browser != browser || result.document_version != document_version
                        {
                            return Some(Err(failed(
                                "outcome_unknown",
                                "The page action completed against a different document. Inspect the tab before retrying.",
                            )));
                        }
                        if let Err(error) = self.pending_target(call, &item, browser) {
                            return Some(Err(failed(
                                "outcome_unknown",
                                format!(
                                    "The page action may have completed, but tab authority changed: {}",
                                    error.message
                                ),
                            )));
                        }
                        let current = match self.snapshot(browser) {
                            Ok(snapshot) => snapshot,
                            Err(_) => {
                                return Some(Err(failed(
                                    "outcome_unknown",
                                    "The page action may have completed, but current browser state is unavailable.",
                                )));
                            }
                        };
                        let Some(zoom_factor) = current.zoom_factor else {
                            return Some(Err(failed(
                                "state_unavailable",
                                "The browser zoom transform is unavailable; coordinates were withheld.",
                            )));
                        };
                        if !zoom_factor.is_finite() || zoom_factor <= 0.0 {
                            return Some(Err(failed(
                                "outcome_unknown",
                                "The page action may have completed, but its coordinate transform is unavailable.",
                            )));
                        }
                        let change = result.diff.map(to_page_change);
                        let changed = change.as_ref().is_some_and(|value| {
                            value.url_changed
                                || value.title_changed
                                || value.document_changed
                                || value.counts.added > 0
                                || value.counts.removed > 0
                        });
                        let outcome = ToolCallOutcome {
                            delivered: result.delivered,
                            changed,
                            verified: Verification::None,
                            evidence: if result.delivered {
                                "native_input_delivered"
                            } else {
                                "native_input_not_delivered"
                            }
                            .into(),
                        };
                        Some(Ok(page_content_result(
                            &tool,
                            json!({
                                "tab_id": item.as_str(),
                                "url": result.url,
                                "document_version": result.document_version,
                                "handle": result.handle,
                                "role": result.role,
                                "point": {
                                    "x": result.point_css.0 * zoom_factor,
                                    "y": result.point_css.1 * zoom_factor,
                                },
                                "click_count": result.click_count,
                                "characters": result.character_count,
                                "character_count": result.character_count,
                                "key": result.key,
                                "modifiers": result.modifiers,
                                "box": result.box_css.map(|rect| json!({
                                    "x": rect.x,
                                    "y": rect.y,
                                    "width": rect.width,
                                    "height": rect.height,
                                })),
                                "in_viewport": result.in_viewport,
                                "scroll": result.scroll.as_ref().map(|scroll| json!({
                                    "x": scroll.x,
                                    "y": scroll.y,
                                    "scroll_width": scroll.scroll_width,
                                    "scroll_height": scroll.scroll_height,
                                    "viewport_width": scroll.viewport_width,
                                    "viewport_height": scroll.viewport_height,
                                })),
                                "selection": result.selection.as_ref().map(|selection| json!({
                                    "value": selection.value,
                                    "label": selection.label,
                                    "index": selection.index,
                                    "count": selection.count,
                                    "events": selection.events,
                                    "verified": selection.verified,
                                    "reason": selection.reason,
                                    "is_truncated": selection.is_truncated,
                                })),
                                "delivered": result.delivered,
                            }),
                            "Reports native input delivery only; it does not claim the website accepted or saved the change.",
                            change,
                            Some(outcome),
                        )))
                    }
                }
            }
        }
    }
    fn cancel(&mut self, ticket: u64) {
        if let Some(pending) = self.state.journey.pending.remove(&ticket) {
            self.cancel_native(&pending);
        }
    }
    fn disconnected(&mut self, session_id: &str) {
        self.state.journey.owners.detach_session(session_id);
    }
}

fn page_content_result(
    tool: &str,
    data: Value,
    note: &str,
    change: Option<PageChange>,
    outcome: Option<ToolCallOutcome>,
) -> ToolResult {
    ToolResult {
        tool: tool.into(),
        provenance: ToolProvenance::PageContent,
        data: serde_json::to_string(&data).expect("page interaction result serializes"),
        note: Some(note.into()),
        call_id: None,
        outcome,
        change,
        injection_signal: None,
    }
}

fn to_page_change(diff: PageActionDiff) -> PageChange {
    PageChange {
        url_changed: diff.url_changed,
        title_changed: diff.title_changed,
        document_changed: diff.document_changed,
        added: diff
            .added
            .into_iter()
            .map(|entry| PageChangeEntry {
                handle: entry.handle,
                role: entry.role,
                name: entry.name,
            })
            .collect(),
        removed: diff
            .removed
            .into_iter()
            .map(|entry| PageChangeEntry {
                handle: entry.handle,
                role: entry.role,
                name: entry.name,
            })
            .collect(),
        counts: PageChangeCounts {
            added: i64::try_from(diff.added_count).unwrap_or(i64::MAX),
            removed: i64::try_from(diff.removed_count).unwrap_or(i64::MAX),
        },
        truncated: diff.is_truncated,
        settled_ms: i64::try_from(diff.settled_ms).unwrap_or(i64::MAX),
    }
}

#[cfg(test)]
mod mixed_profile_tests {
    use super::*;
    use crab_agent::{journey::own_tab_grant, provider::ProviderCall};
    use crab_protocol::grant::{EngineProfileId, Transport};
    use serde_json::Map;

    fn state() -> State {
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/".into(),
        );
        profiles::configure_product(&mut state, true, true).unwrap();
        state
    }

    fn call(profile: String) -> ProviderCall {
        ProviderCall {
            session_id: "agent-session".into(),
            grant: own_tab_grant(EngineProfileId { raw_value: profile }, Transport::Stdio),
            call_id: "request-1".into(),
            tool: "get_tab".into(),
            arguments: Map::new(),
        }
    }

    #[test]
    fn journey_grant_is_bound_to_the_dedicated_nonprivate_agent_profile() {
        let mut state = state();
        let agent_profile = profiles::agent_profile_id(&state).unwrap().to_owned();
        let private_profile = state.profile_ui.private_profile_id.clone().unwrap();
        let person_profile = state
            .document
            .profiles()
            .unwrap()
            .into_iter()
            .find(|profile| !profile.is_incognito && !profile.is_agent_profile)
            .unwrap()
            .id
            .as_str()
            .to_owned();
        let provider = JourneyProvider { state: &mut state };
        assert!(provider.verify_profile(&call(agent_profile)).is_ok());
        assert_eq!(
            provider
                .verify_profile(&call(person_profile))
                .unwrap_err()
                .code,
            "no_agent_profile"
        );
        assert_eq!(
            provider
                .verify_profile(&call(private_profile))
                .unwrap_err()
                .code,
            "no_agent_profile"
        );
    }

    #[test]
    fn outline_is_a_journey_read_and_interaction_mode_adds_only_action_tools() {
        let mut state = state();
        let provider = JourneyProvider { state: &mut state };
        assert!(TOOLS.contains(&"get_dom_outline"));
        assert_eq!(provider.implemented_tools(), TOOLS);
        provider.state.journey.interaction_enabled = true;
        assert_eq!(provider.implemented_tools(), INTERACTION_TOOLS);
        assert!(INTERACTION_TOOLS.starts_with(TOOLS));
        assert!(INTERACTION_TOOLS.contains(&"get_dom_outline"));
        assert_eq!(INTERACTION_TOOLS.len(), TOOLS.len() + 8);
    }

    #[test]
    fn journey_item_scope_rejects_person_and_private_tabs() {
        let mut state = state();
        let person_item = state
            .document
            .tabs(&state.ui.window, &state.ui.space)
            .unwrap()[0]
            .id
            .clone();
        let private_item = state
            .document
            .tabs(
                &state.ui.window,
                state.profile_ui.private_space_id.as_ref().unwrap(),
            )
            .unwrap()[0]
            .id
            .clone();
        let grant = call(profiles::agent_profile_id(&state).unwrap().into());
        let provider = JourneyProvider { state: &mut state };
        assert_eq!(
            provider
                .owned(&grant, person_item.as_str(), false)
                .unwrap_err()
                .code,
            "foreign_item"
        );
        assert_eq!(
            provider
                .owned(&grant, private_item.as_str(), false)
                .unwrap_err()
                .code,
            "foreign_item"
        );
    }
}
