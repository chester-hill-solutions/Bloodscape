//! Swift-compatible read projections over the Rust-owned v7 workspace and CEF snapshots.
//!
//! This module is deliberately a value boundary: it neither fetches page text nor performs
//! transport/session lookup. The caller supplies the authenticated session grant and one coherent
//! workspace/live snapshot.

use crab_protocol::grant::{Capability, SessionGrant};
use crab_protocol::tool::{ToolProvenance, ToolResult};
use crab_state::{
    ContentPane, PaneArrangement, SidebarItem, SidebarItemID, Space, Window, WindowID, Workspace,
    WorkspaceDocument,
};
use serde_json::{json, Map, Value};
use std::collections::BTreeMap;

pub const IMPLEMENTED_TOOLS: &[&str] = &[
    "list_windows",
    "list_spaces",
    "list_tabs",
    "get_tab",
    "get_active_context",
    "list_profiles",
];

#[derive(Clone, Debug, PartialEq)]
pub struct LiveTab {
    /// Optional public `tb_*` alias. `BrowserId` itself is not a Swift-compatible tab identifier.
    pub engine_tab_id: Option<String>,
    pub title: String,
    pub url: String,
    pub is_loading: bool,
    pub can_go_back: bool,
    pub can_go_forward: bool,
    pub progress: f64,
    pub is_muted: bool,
    pub zoom_factor: Option<f64>,
    pub failure: Option<LiveFailure>,
    pub last_page_read_timed_out_at: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct LiveFailure {
    pub code: i64,
    pub message: String,
    pub url: String,
}

#[derive(Clone, Copy)]
pub struct ReadContext<'a> {
    pub document: &'a WorkspaceDocument,
    pub active_window: &'a WindowID,
    /// Keyed by durable `si_*` model item ID. Every entry must come from the CEF owner for this
    /// same workspace snapshot; no title, URL, or status is inferred when absent.
    pub live: &'a BTreeMap<String, LiveTab>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum ReadError {
    UnsupportedTool(String),
    MissingReadSidebar,
    AgentProfileUnavailable,
    MissingArgument(&'static str),
    NotAnId { field: &'static str, value: String },
    UnknownValue { field: &'static str, value: String },
    UnknownWindow(String),
    ForeignSpace(String),
    UnknownTab(String),
    ForeignItem(String),
    InvalidWorkspace(String),
}

impl std::fmt::Display for ReadError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::UnsupportedTool(tool) => write!(f, "unsupported read tool: {tool}"),
            Self::MissingReadSidebar => f.write_str("this session does not hold read:sidebar"),
            Self::AgentProfileUnavailable => {
                f.write_str("the session profile is missing or is not a non-private agent profile")
            }
            Self::MissingArgument(field) => write!(f, "Supply required argument {field}."),
            Self::NotAnId { field, value } => write!(
                f,
                "Send a well-formed id for {field}; the caller sent {value}."
            ),
            Self::UnknownValue { field, value } => {
                write!(f, "Send a value {field} accepts; the caller sent {value}.")
            }
            Self::UnknownWindow(id) => write!(
                f,
                "No window with id {id}. Call list_windows to see the ids that exist."
            ),
            Self::ForeignSpace(id) => write!(
                f,
                "The space {id} is outside this session's own profile; omit space_id to use the agent's own spaces."
            ),
            Self::UnknownTab(id) => write!(
                f,
                "No tab with id {id}. Call list_tabs to see the ids that exist."
            ),
            Self::ForeignItem(id) => write!(
                f,
                "The tab {id} is outside this session's own profile; no retry reaches it."
            ),
            Self::InvalidWorkspace(message) => {
                write!(f, "workspace read projection failed: {message}")
            }
        }
    }
}

impl std::error::Error for ReadError {}

impl ReadError {
    pub fn code(&self) -> &'static str {
        match self {
            Self::UnsupportedTool(_)
            | Self::MissingReadSidebar
            | Self::AgentProfileUnavailable
            | Self::InvalidWorkspace(_) => "state_unavailable",
            Self::MissingArgument(_) => "missing",
            Self::NotAnId { .. } => "not_an_id",
            Self::UnknownValue { .. } => "unknown_value",
            Self::UnknownWindow(_) => "no_such_window",
            Self::ForeignSpace(_) => "foreign_space",
            Self::UnknownTab(_) => "no_such_tab",
            Self::ForeignItem(_) => "foreign_item",
        }
    }

    pub fn useful_display(&self) -> String {
        self.to_string()
    }
}

/// Dispatch one of the first five read projections. Unknown tool names are not guessed or aliased.
pub fn read(
    tool: &str,
    args: &Map<String, Value>,
    grant: &SessionGrant,
    context: &ReadContext<'_>,
) -> Result<ToolResult, ReadError> {
    validate_arguments(tool, args)?;
    if !grant.capabilities.contains(&Capability::ReadSidebar) {
        return Err(ReadError::MissingReadSidebar);
    }
    let profile_id = &grant.profile_id.raw_value;
    validate_agent_profile(context.document.workspace(), profile_id)?;
    match tool {
        "list_windows" => list_windows(context.document.workspace(), profile_id, context.live),
        "list_spaces" => list_spaces(context.document.workspace(), args),
        "list_tabs" => list_tabs(context.document.workspace(), args, profile_id, context.live),
        "get_tab" => get_tab(context.document.workspace(), args, profile_id, context.live),
        "get_active_context" => get_active_context(
            context.document.workspace(),
            context.active_window,
            profile_id,
            context.live,
        ),
        "list_profiles" => list_profiles(context.document.workspace()),
        _ => Err(ReadError::UnsupportedTool(tool.into())),
    }
}

/// Match the Swift validators for the currently dispatched read descriptors. Extra keys are
/// intentionally ignored, as in `ToolCatalog.validate`.
pub fn validate_arguments(tool: &str, args: &Map<String, Value>) -> Result<(), ReadError> {
    match tool {
        "list_windows" | "get_active_context" | "list_profiles" => Ok(()),
        "list_spaces" => {
            let _ = optional_id(args, "window_id", "ws_")?;
            Ok(())
        }
        "list_tabs" => {
            let _ = optional_id(args, "space_id", "sp_")?;
            if let Some(value) = args.get("pinned") {
                if !value.is_null() && !value.is_boolean() && !value.is_string() {
                    return Err(ReadError::UnknownValue {
                        field: "pinned",
                        value: json_scalar(value),
                    });
                }
                if let Some(text) = value.as_str() {
                    if !text.trim().is_empty() && !matches!(text.trim(), "true" | "false") {
                        return Err(ReadError::UnknownValue {
                            field: "pinned",
                            value: text.into(),
                        });
                    }
                }
            }
            let _ = optional_id(args, "profile_id", "pf_")?;
            Ok(())
        }
        "get_tab" => {
            let _ = required_id(args, "tab_id", &["si_", "tb_"])?;
            Ok(())
        }
        _ => Err(ReadError::UnsupportedTool(tool.into())),
    }
}

fn json_scalar(value: &Value) -> String {
    value
        .as_str()
        .map(str::to_owned)
        .or_else(|| serde_json::to_string(value).ok())
        .unwrap_or_else(|| "(invalid)".into())
}

fn validate_agent_profile(workspace: &Workspace, profile_id: &str) -> Result<(), ReadError> {
    if !profile_id.starts_with("pf_") {
        return Err(ReadError::AgentProfileUnavailable);
    }
    let Some(profile) = workspace
        .profiles
        .iter()
        .find(|profile| profile.get("id").and_then(raw_id) == Some(profile_id))
    else {
        return Err(ReadError::AgentProfileUnavailable);
    };
    if profile.get("isAgentProfile").and_then(Value::as_bool) != Some(true)
        || profile.get("isIncognito").and_then(Value::as_bool) != Some(false)
    {
        return Err(ReadError::AgentProfileUnavailable);
    }
    Ok(())
}

fn list_windows(
    workspace: &Workspace,
    profile: &str,
    live: &BTreeMap<String, LiveTab>,
) -> Result<ToolResult, ReadError> {
    let mut windows = Vec::with_capacity(workspace.windows.len());
    let mut has_projected_title = false;
    for window in &workspace.windows {
        let active_space = window.active_space();
        let item = active_space.and_then(|space| active_item(window, space));
        let title = match active_space {
            Some(space) if space.profile_id.as_str() == profile => item
                .map(|item| projected_title(item, window, space, live.get(item.id.as_str())))
                .unwrap_or_default(),
            _ => String::new(),
        };
        has_projected_title |= !title.is_empty();
        let panes = active_space
            .map(|space| space.content.iter().map(pane_payload).collect())
            .unwrap_or_default();
        let mut payload = Map::new();
        payload.insert("id".into(), json!(window.id.as_str()));
        payload.insert("mode".into(), json!(mode_name(window)));
        payload.insert("title".into(), json!(title));
        if let Some(space) = active_space {
            payload.insert("active_space_id".into(), json!(space.id.as_str()));
            if let Some(pane) = space.effective_active_pane_id() {
                payload.insert("active_pane_id".into(), json!(pane.as_str()));
            }
            payload.insert("arrangement".into(), json!(space_arrangement(space)));
            let layout = pane_layout_projection(space);
            if let Some(value) = layout.value {
                payload.insert("pane_layout".into(), value);
            }
            if layout.truncated {
                payload.insert("pane_layout_truncated".into(), json!(true));
            }
        }
        payload.insert("space_count".into(), json!(window.spaces.len()));
        payload.insert(
            "pane_count".into(),
            json!(active_space.map_or(0, |space| space.content.len())),
        );
        payload.insert("panes".into(), Value::Array(panes));
        windows.push(Value::Object(payload));
    }
    result("list_windows", if has_projected_title { ToolProvenance::PageContent } else { ToolProvenance::AppState }, json!({"windows":windows,"count":windows.len()}), Some("Window identity, mode and counts; `title` is the active entry's label when that entry is in this session's profile, and empty otherwise. `pane_layout` describes configured groups and ratios; `arrangement` is the root axis and pane `share` is a legacy weight. All layout fields are browser state."))
}

fn list_spaces(workspace: &Workspace, args: &Map<String, Value>) -> Result<ToolResult, ReadError> {
    let window_id = optional_id(args, "window_id", "ws_")?;
    if let Some(id) = &window_id {
        if !workspace
            .windows
            .iter()
            .any(|window| window.id.as_str() == id)
        {
            return Err(ReadError::UnknownWindow(id.clone()));
        }
    }
    let mut spaces = Vec::new();
    for window in workspace.windows.iter().filter(|window| {
        window_id
            .as_deref()
            .is_none_or(|id| window.id.as_str() == id)
    }) {
        for space in &window.spaces {
            let counts = json!({
                "top_apps": space.top_apps.len(),
                "pinned": space.pinned.len(),
                "unpinned": space.unpinned.len(),
            });
            let layout = pane_layout_projection(space);
            let mut payload = Map::new();
            payload.insert("id".into(), json!(space.id.as_str()));
            payload.insert("title".into(), json!(space.title));
            payload.insert("profile_id".into(), json!(space.profile_id.as_str()));
            payload.insert("window_id".into(), json!(window.id.as_str()));
            payload.insert(
                "is_active".into(),
                json!(window
                    .active_space()
                    .is_some_and(|active| active.id == space.id)),
            );
            payload.insert("counts".into(), counts);
            payload.insert(
                "item_count".into(),
                json!(space.top_apps.len() + space.pinned.len() + space.unpinned.len()),
            );
            payload.insert("arrangement".into(), json!(space_arrangement(space)));
            payload.insert("pane_count".into(), json!(space.content.len()));
            payload.insert(
                "panes".into(),
                Value::Array(space.content.iter().map(pane_payload).collect()),
            );
            if let Some(value) = layout.value {
                payload.insert("pane_layout".into(), value);
            }
            if layout.truncated {
                payload.insert("pane_layout_truncated".into(), json!(true));
            }
            spaces.push(Value::Object(payload));
        }
    }
    result("list_spaces", ToolProvenance::AppState, json!({"count":spaces.len(),"spaces":spaces}), Some("Space identity, title, profile, tab counts and configured `pane_layout` groups/ratios — all browser state. `arrangement` is the root axis; pane `share` remains a legacy weight."))
}

fn list_tabs(
    workspace: &Workspace,
    args: &Map<String, Value>,
    own_profile: &str,
    live: &BTreeMap<String, LiveTab>,
) -> Result<ToolResult, ReadError> {
    let space_id = optional_id(args, "space_id", "sp_")?;
    let profile = optional_id(args, "profile_id", "pf_")?;
    if profile
        .as_deref()
        .is_some_and(|requested| requested != own_profile)
    {
        return Err(ReadError::ForeignItem(profile.unwrap_or_default()));
    }
    if let Some(id) = space_id.as_deref() {
        if let Some(space) = workspace
            .windows
            .iter()
            .flat_map(|window| &window.spaces)
            .find(|space| space.id.as_str() == id)
        {
            if space.profile_id.as_str() != own_profile {
                return Err(ReadError::ForeignSpace(id.to_owned()));
            }
        }
    }
    let pinned = match args.get("pinned") {
        None | Some(Value::Null) => None,
        Some(Value::Bool(value)) => Some(*value),
        Some(Value::String(value)) if value.trim().is_empty() => None,
        Some(Value::String(value)) => Some(value.trim() == "true"),
        Some(_) => {
            return Err(ReadError::UnknownValue {
                field: "pinned",
                value: "invalid value".into(),
            })
        }
    };
    let mut tabs = Vec::new();
    for window in &workspace.windows {
        for space in &window.spaces {
            if space.profile_id.as_str() != own_profile
                || space_id
                    .as_deref()
                    .is_some_and(|id| id != space.id.as_str())
            {
                continue;
            }
            for (tier, items) in [
                ("topApp", &space.top_apps),
                ("pinned", &space.pinned),
                ("unpinned", &space.unpinned),
            ] {
                if pinned.is_some_and(|want_pinned| (tier == "pinned") != want_pinned) {
                    continue;
                }
                for item in items {
                    tabs.push(item_payload(
                        item,
                        tier,
                        window,
                        space,
                        live.get(item.id.as_str()),
                    ));
                }
            }
        }
    }
    result(
        "list_tabs",
        ToolProvenance::PageContent,
        json!({"tabs":tabs,"count":tabs.len()}),
        Some(
            "Titles, URLs and icon links are page-authored; tier, order and ids are browser state.",
        ),
    )
}

fn get_tab(
    workspace: &Workspace,
    args: &Map<String, Value>,
    own_profile: &str,
    live: &BTreeMap<String, LiveTab>,
) -> Result<ToolResult, ReadError> {
    let id = required_id(args, "tab_id", &["si_", "tb_"])?;
    let found = workspace.windows.iter().find_map(|window| {
        window.spaces.iter().find_map(|space| {
            let mut all = space
                .top_apps
                .iter()
                .chain(&space.pinned)
                .chain(&space.unpinned);
            all.find(|item| matches_item(item, &id, live))
                .map(|item| (window, space, item))
        })
    });
    let Some((window, space, item)) = found else {
        return Err(ReadError::UnknownTab(id));
    };
    if space.profile_id.as_str() != own_profile {
        return Err(ReadError::ForeignItem(id));
    }
    let observation = live.get(item.id.as_str());
    let tab = item_payload(
        item,
        tier_of(space, &item.id).unwrap_or("unpinned"),
        window,
        space,
        observation,
    );
    let mut data = Map::new();
    data.insert("tab".into(), tab);
    if let Some(observation) = observation {
        data.insert("live".into(), live_payload(observation));
    }
    let note = "One sidebar entry by stable id, plus live engine state when the tab has a browser; title and URL are page-authored. `unresponsive` records a previous page-text timeout; this read performs no health probe.";
    result(
        "get_tab",
        ToolProvenance::PageContent,
        Value::Object(data),
        Some(note),
    )
}

fn get_active_context(
    workspace: &Workspace,
    window_id: &WindowID,
    profile: &str,
    live: &BTreeMap<String, LiveTab>,
) -> Result<ToolResult, ReadError> {
    let window = workspace.window(window_id);
    let mut data = Map::new();
    data.insert("window_id".into(), json!(window_id.as_str()));
    data.insert("found".into(), json!(window.is_some()));
    data.insert("panes".into(), Value::Array(Vec::new()));
    if let Some(window) = window {
        data.insert("window_mode".into(), json!(mode_name(window)));
        if let Some(space) = window.active_space() {
            data.insert("space_id".into(), json!(space.id.as_str()));
            data.insert("space_title".into(), json!(space.title));
            if let Some(pane_id) = space.effective_active_pane_id() {
                data.insert("pane_id".into(), json!(pane_id.as_str()));
            }
            data.insert("arrangement".into(), json!(space_arrangement(space)));
            data.insert(
                "panes".into(),
                Value::Array(space.content.iter().map(pane_payload).collect()),
            );
            let layout = pane_layout_projection(space);
            if let Some(value) = layout.value {
                data.insert("pane_layout".into(), value);
            }
            if layout.truncated {
                data.insert("pane_layout_truncated".into(), json!(true));
            }
            if space.profile_id.as_str() == profile {
                if let Some(item) = active_item(window, space) {
                    if let Some(pane) = tier_of(space, &item.id).map(|tier| {
                        item_payload(item, tier, window, space, live.get(item.id.as_str()))
                    }) {
                        data.insert("tab".into(), pane);
                    }
                }
            }
        }
    }
    let provenance = if data.contains_key("tab") {
        ToolProvenance::PageContent
    } else {
        ToolProvenance::AppState
    };
    result(
        "get_active_context",
        provenance,
        Value::Object(data),
        Some(if provenance == ToolProvenance::PageContent {
            "The active window, space and entry; configured `pane_layout` and optional transient `expanded_pane_id` are browser state, the entry's title and URL are page-authored."
        } else {
            "The active window, space and pane — browser state, including configured `pane_layout` and optional transient `expanded_pane_id`. The active entry's page-authored title and URL are withheld because it is not in this session's profile."
        }),
    )
}

fn list_profiles(workspace: &Workspace) -> Result<ToolResult, ReadError> {
    let default_profile = workspace
        .profiles
        .iter()
        .find(|profile| {
            profile.get("isAgentProfile").and_then(Value::as_bool) == Some(false)
                && profile.get("isIncognito").and_then(Value::as_bool) == Some(false)
        })
        .or_else(|| workspace.profiles.first())
        .and_then(|profile| profile.get("id").and_then(raw_id));
    let mut profiles = Vec::with_capacity(workspace.profiles.len());
    for profile in &workspace.profiles {
        let id = profile
            .get("id")
            .and_then(raw_id)
            .filter(|id| id.starts_with("pf_"))
            .ok_or_else(|| {
                ReadError::InvalidWorkspace("profile id is missing or has the wrong prefix".into())
            })?;
        let name = profile
            .get("name")
            .and_then(Value::as_str)
            .ok_or_else(|| ReadError::InvalidWorkspace("profile name is missing".into()))?;
        let is_incognito = profile
            .get("isIncognito")
            .and_then(Value::as_bool)
            .ok_or_else(|| ReadError::InvalidWorkspace("profile privacy flag is missing".into()))?;
        let is_agent_profile = profile
            .get("isAgentProfile")
            .and_then(Value::as_bool)
            .ok_or_else(|| ReadError::InvalidWorkspace("profile agent flag is missing".into()))?;
        profiles.push(json!({"id":id,"name":name,"is_incognito":is_incognito,"is_agent_profile":is_agent_profile,"is_default":Some(id)==default_profile}));
    }
    result(
        "list_profiles",
        ToolProvenance::AppState,
        json!({"profiles":profiles,"count":profiles.len()}),
        Some("Profile identity, label and isolation flags — all browser state."),
    )
}

fn item_payload(
    item: &SidebarItem,
    tier: &str,
    window: &Window,
    space: &Space,
    live: Option<&LiveTab>,
) -> Value {
    let mut payload = Map::new();
    payload.insert("id".into(), json!(item.id.as_str()));
    if let Some(tab_id) = live
        .and_then(|live| live.engine_tab_id.as_deref())
        .filter(|id| id.starts_with("tb_"))
    {
        payload.insert("tab_id".into(), json!(tab_id));
    }
    payload.insert("kind".into(), json!(item.content.kind));
    let custom_title = item
        .custom_title
        .as_deref()
        .filter(|title| !title.trim().is_empty());
    let live_title = live
        .map(|snapshot| snapshot.title.as_str())
        .filter(|title| !title.is_empty());
    let title = custom_title
        .map(str::to_owned)
        .or_else(|| live_title.map(str::to_owned))
        .unwrap_or_else(|| item.title());
    payload.insert("title".into(), json!(title));
    if let Some(url) = live
        .map(|snapshot| snapshot.url.as_str())
        .filter(|url| !url.is_empty())
        .or_else(|| item.url())
    {
        payload.insert("url".into(), json!(url));
    }
    payload.insert("tier".into(), json!(tier));
    payload.insert("window_id".into(), json!(window.id.as_str()));
    payload.insert("space_id".into(), json!(space.id.as_str()));
    payload.insert("profile_id".into(), json!(space.profile_id.as_str()));
    payload.insert("is_archived".into(), json!(item.is_archived));
    Value::Object(payload)
}

fn projected_title(
    item: &SidebarItem,
    window: &Window,
    space: &Space,
    live: Option<&LiveTab>,
) -> String {
    item_payload(
        item,
        tier_of(space, &item.id).unwrap_or("unpinned"),
        window,
        space,
        live,
    )
    .get("title")
    .and_then(Value::as_str)
    .unwrap_or_default()
    .to_owned()
}

fn live_payload(live: &LiveTab) -> Value {
    let mut value = Map::new();
    value.insert("is_loading".into(), json!(live.is_loading));
    value.insert("can_go_back".into(), json!(live.can_go_back));
    value.insert("can_go_forward".into(), json!(live.can_go_forward));
    value.insert("progress".into(), json!(live.progress));
    if let Some(zoom) = live.zoom_factor.filter(|zoom| zoom.is_finite()) {
        value.insert("zoom_factor".into(), json!(zoom));
    }
    value.insert("is_muted".into(), json!(live.is_muted));
    if let Some(failure) = &live.failure {
        value.insert(
            "failure".into(),
            json!({"code":failure.code,"message":failure.message,"url":failure.url}),
        );
    }
    value.insert(
        "unresponsive".into(),
        json!(live.last_page_read_timed_out_at.is_some()),
    );
    if let Some(timestamp) = &live.last_page_read_timed_out_at {
        value.insert("last_page_read_timed_out_at".into(), json!(timestamp));
    }
    Value::Object(value)
}

fn pane_payload(pane: &ContentPane) -> Value {
    let mut payload = Map::new();
    payload.insert("id".into(), json!(pane.id.as_str()));
    payload.insert("item_id".into(), json!(pane.item_id.as_str()));
    payload.insert("width_mode".into(), json!(pane.width_mode));
    if let Some(width) = pane
        .custom_width
        .filter(|width| width.is_finite() && *width >= i64::MIN as f64 && *width <= i64::MAX as f64)
    {
        payload.insert("width_px".into(), json!(width as i64));
    }
    if let Some(share) = pane.share.filter(|share| share.is_finite()) {
        payload.insert("share".into(), json!(share));
    }
    Value::Object(payload)
}

#[derive(Default)]
struct LayoutProjection {
    value: Option<Value>,
    truncated: bool,
}

fn pane_layout_projection(space: &Space) -> LayoutProjection {
    let Some(raw) = space.pane_layout.as_ref() else {
        return LayoutProjection::default();
    };
    let mut budget = LayoutBudget {
        nodes: 2047,
        identifier_bytes: 131_072,
    };
    match project_layout(raw, &mut budget, 0) {
        Some(value) => LayoutProjection {
            value: Some(value),
            truncated: false,
        },
        None => LayoutProjection {
            value: None,
            truncated: true,
        },
    }
}

struct LayoutBudget {
    nodes: usize,
    identifier_bytes: usize,
}
fn project_layout(raw: &Value, budget: &mut LayoutBudget, depth: usize) -> Option<Value> {
    if depth > 64 || budget.nodes == 0 {
        return None;
    }
    budget.nodes -= 1;
    let kind = raw.get("kind")?.as_str()?;
    let id_value = |key: &str| {
        raw.get(key)
            .and_then(raw_id)
            .or_else(|| raw.get(key).and_then(Value::as_str))
    };
    match kind {
        "pane" => {
            let id = id_value("paneID").or_else(|| id_value("pane_id"))?;
            if !claim_identifier(id, budget) {
                return None;
            }
            Some(json!({"kind":"pane","pane_id":id}))
        }
        "split" => {
            let id = raw.get("id")?.as_str()?;
            let arrangement = raw.get("arrangement")?.as_str()?;
            let fraction = raw.get("fraction")?.as_f64()?;
            if !fraction.is_finite()
                || fraction <= 0.0
                || fraction >= 1.0
                || !claim_identifier(id, budget)
            {
                return None;
            }
            Some(
                json!({"kind":"split","id":id,"arrangement":arrangement,"fraction":fraction,
                "first":project_layout(raw.get("first")?,budget,depth+1)?,
                "second":project_layout(raw.get("second")?,budget,depth+1)?}),
            )
        }
        _ => None,
    }
}
fn claim_identifier(id: &str, budget: &mut LayoutBudget) -> bool {
    let bytes = id.len();
    if bytes == 0 || bytes > 256 || bytes > budget.identifier_bytes {
        return false;
    }
    budget.identifier_bytes -= bytes;
    true
}

fn space_arrangement(space: &Space) -> &'static str {
    if let Some("column") = space
        .pane_layout
        .as_ref()
        .and_then(|layout| layout.get("arrangement"))
        .and_then(Value::as_str)
    {
        "column"
    } else if let Some("row") = space
        .pane_layout
        .as_ref()
        .and_then(|layout| layout.get("arrangement"))
        .and_then(Value::as_str)
    {
        "row"
    } else {
        match space.arrangement {
            PaneArrangement::Column => "column",
            PaneArrangement::Row => "row",
        }
    }
}

fn mode_name(window: &Window) -> &'static str {
    match window.mode {
        crab_state::WindowMode::Normal => "normal",
        crab_state::WindowMode::Incognito => "incognito",
        crab_state::WindowMode::Little => "little",
    }
}

fn active_item<'a>(_window: &Window, space: &'a Space) -> Option<&'a SidebarItem> {
    let pane_id = space.effective_active_pane_id()?;
    let pane = space.content.iter().find(|pane| &pane.id == pane_id)?;
    space.item(&pane.item_id)
}

fn tier_of<'a>(space: &'a Space, id: &SidebarItemID) -> Option<&'static str> {
    if space.top_apps.iter().any(|item| &item.id == id) {
        Some("topApp")
    } else if space.pinned.iter().any(|item| &item.id == id) {
        Some("pinned")
    } else if space.unpinned.iter().any(|item| &item.id == id) {
        Some("unpinned")
    } else {
        None
    }
}

fn matches_item(item: &SidebarItem, requested: &str, live: &BTreeMap<String, LiveTab>) -> bool {
    item.id.as_str() == requested
        || live
            .get(item.id.as_str())
            .and_then(|live| live.engine_tab_id.as_deref())
            == Some(requested)
}

fn raw_id(value: &Value) -> Option<&str> {
    value
        .get("rawValue")
        .and_then(Value::as_str)
        .or_else(|| value.as_str())
}

fn optional_id(
    args: &Map<String, Value>,
    field: &'static str,
    prefix: &'static str,
) -> Result<Option<String>, ReadError> {
    match args.get(field) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(value)) => {
            let value = value.trim();
            if value.starts_with(prefix) && value.len() > prefix.len() {
                Ok(Some(value.into()))
            } else {
                Err(ReadError::NotAnId {
                    field,
                    value: value.into(),
                })
            }
        }
        Some(value) if value.is_null() => Ok(None),
        Some(value) => Err(ReadError::NotAnId {
            field,
            value: json_scalar(value),
        }),
    }
}

/// Product documents use the Swift stable-id shape: lowercase UUID strings such
/// as `00000000-0000-4000-8000-000000000005`. Fixtures use `si_`/`tb_` prefixes.
pub(crate) fn stable_id_shape(value: &str) -> bool {
    let bytes = value.as_bytes();
    value.len() == 36
        && bytes.iter().enumerate().all(|(index, byte)| match index {
            8 | 13 | 18 | 23 => *byte == b'-',
            _ => byte.is_ascii_hexdigit(),
        })
}

fn required_id(
    args: &Map<String, Value>,
    field: &'static str,
    prefixes: &[&str],
) -> Result<String, ReadError> {
    let Some(raw) = args.get(field) else {
        return Err(ReadError::MissingArgument(field));
    };
    let Some(value) = raw.as_str() else {
        return Err(ReadError::NotAnId {
            field,
            value: json_scalar(raw),
        });
    };
    let value = value.trim();
    if prefixes
        .iter()
        .any(|prefix| value.starts_with(prefix) && value.len() > prefix.len())
        || stable_id_shape(value)
    {
        Ok(value.into())
    } else {
        Err(ReadError::NotAnId {
            field,
            value: value.into(),
        })
    }
}

fn result(
    tool: &str,
    provenance: ToolProvenance,
    payload: Value,
    note: Option<&str>,
) -> Result<ToolResult, ReadError> {
    let data = serde_json::to_string(&payload)
        .map_err(|error| ReadError::InvalidWorkspace(error.to_string()))?;
    Ok(ToolResult {
        tool: tool.into(),
        provenance,
        data,
        note: note.map(str::to_owned),
        call_id: None,
        outcome: None,
        change: None,
        injection_signal: None,
    })
}
