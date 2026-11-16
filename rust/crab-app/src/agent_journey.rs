//! Connection-owned background tab effects and nonblocking renderer/navigation work.
use super::*;
use crab_agent::{
    journey::{self, JourneyRequest, NavigationObservation, TabOwnership, ValidatedPageText},
    provider::{BrowserProvider, ProviderCall, ProviderError, ProviderResult, ProviderStart},
    reads::{self, ReadContext},
};
use crab_cef::{
    page_text::{PageTextRequest, PageTextRequestId, PageTextStatus},
    runtime::CefError,
};
use crab_protocol::grant::Capability;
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
];

#[derive(Default)]
pub(super) struct JourneyState {
    pub enabled: bool,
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
        CefError::PageBrowserClosed(_) => "no_such_tab",
        CefError::InvalidPageTextRequest => "out_of_range",
        _ => "state_unavailable",
    };
    ProviderError::new(code, e.to_string())
}

impl JourneyProvider<'_> {
    fn verify_profile(&self, call: &ProviderCall) -> Result<(), ProviderError> {
        if self.state.shutdown || self.state.close_flow.window_closing() {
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
        let browser = *self.state.browsers.get(&item).ok_or_else(|| {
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
                    .window(&self.state.window)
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
                        &self.state.window,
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
                    .create_background_browser_in_profile(&profile, self.state.viewport, actual)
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
                self.state.browsers.insert(item.clone(), browser);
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
        }
    }
}

impl BrowserProvider for JourneyProvider<'_> {
    fn implemented_tools(&self) -> &[&str] {
        TOOLS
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
                        active_window: &self.state.window,
                        live: &live,
                    },
                )
                .map_err(|e| failed(e.code(), e.to_string())),
            );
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
            Pending::Navigation { item, browser, .. } | Pending::Text { item, browser, .. } => {
                (item.clone(), *browser)
            }
        };
        if let Err(error) = self.owned(call, item.as_str(), false) {
            if let Pending::Text { native, .. } = pending {
                if let Some(runtime) = self.state.engine.borrow_mut().as_mut() {
                    let _ = runtime.cancel_page_text(native);
                }
            }
            return Some(Err(error));
        }
        if let Some(error) = self.blocked_dialog(browser) {
            if let Pending::Text { native, .. } = pending {
                if let Some(runtime) = self.state.engine.borrow_mut().as_mut() {
                    let _ = runtime.cancel_page_text(native);
                }
            }
            return Some(Err(error));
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
        }
    }
    fn cancel(&mut self, ticket: u64) {
        if let Some(Pending::Text { native, .. }) = self.state.journey.pending.remove(&ticket) {
            if let Some(runtime) = self.state.engine.borrow_mut().as_mut() {
                let _ = runtime.cancel_page_text(native);
            }
        }
    }
    fn disconnected(&mut self, session_id: &str) {
        self.state.journey.owners.detach_session(session_id);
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
    fn journey_item_scope_rejects_person_and_private_tabs() {
        let mut state = state();
        let person_item = state.document.tabs(&state.window, &state.space).unwrap()[0]
            .id
            .clone();
        let private_item = state
            .document
            .tabs(
                &state.window,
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
