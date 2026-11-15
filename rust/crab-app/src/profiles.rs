//! Disposable two-profile preview UI and workspace validation.
//!
//! The workspace document remains the source of truth for profile and space
//! selection. This module keeps only session-only draft presentation state.

use super::*;
use crab_cef::runtime::{ProfileId, ProfileSpec, ProfileStorage};
use serde_json::{Value, json};

const WINDOW_ID: &str = "ws_rust_profiles";
const PROFILE_A_ID: &str = "pf_rust_profile_a";
const PROFILE_B_ID: &str = "pf_rust_profile_b";
const SPACE_A_ID: &str = "sp_rust_profile_a";
const SPACE_B_ID: &str = "sp_rust_profile_b";
const PROFILE_A_STORAGE: &str = "rust-profile-a-disposable";
const PROFILE_B_STORAGE: &str = "rust-profile-b-disposable";
const PRIVATE_STORAGE: &str = "rust-private-session";
const AGENT_PROFILE_ID: &str = "pf_rust_agent_profile";
const AGENT_SPACE_ID: &str = "sp_rust_agent_profile";
const AGENT_STORAGE: &str = "rust-agent-profile";

#[derive(Default)]
pub(super) struct ProfileUi {
    pub(super) enabled: bool,
    drafts: BTreeMap<SpaceID, String>,
    pending_response_profiles: std::collections::BTreeSet<String>,
    pub(super) private_preview: bool,
    pub(super) private_profile_id: Option<String>,
    pub(super) private_space_id: Option<SpaceID>,
    pub(super) agent_enabled: bool,
    pub(super) agent_profile_id: Option<String>,
    pub(super) agent_space_id: Option<SpaceID>,
}

pub(super) fn enabled(state: &State) -> bool {
    state.profile_ui.enabled
}

/// Replace the bootstrap document with the preview's two isolated, nonprivate
/// profiles. Both spaces receive their own initial tab and URL.
pub(super) fn configure(state: &mut State) -> Result<(), String> {
    let profile_a = EngineProfileID::new(PROFILE_A_ID);
    let space_a = SpaceID::new(SPACE_A_ID);
    let document = WorkspaceDocument::bootstrap_single_tab(
        profile_a,
        "Profile A",
        PROFILE_A_STORAGE,
        WindowID::new(WINDOW_ID),
        space_a,
        PaneID::new("00000000-0000-4000-8000-000000000006"),
        SidebarItemID::new("00000000-0000-4000-8000-000000000005"),
        "Profile A tab",
        Some(state.initial_url.clone()),
    );
    let mut value = document.to_value().map_err(|error| error.to_string())?;
    let workspace = value
        .get_mut("document")
        .and_then(Value::as_object_mut)
        .ok_or_else(|| "Profile preview workspace is malformed".to_owned())?;
    let profiles = workspace
        .get_mut("profiles")
        .and_then(Value::as_array_mut)
        .ok_or_else(|| "Profile preview list is malformed".to_owned())?;
    profiles[0]["name"] = json!("Profile A");
    profiles.push(profile_record(PROFILE_B_ID, PROFILE_B_STORAGE, "Profile B"));

    let window = workspace
        .get_mut("windows")
        .and_then(Value::as_array_mut)
        .and_then(|windows| windows.first_mut())
        .and_then(Value::as_object_mut)
        .ok_or_else(|| "Profile preview window is malformed".to_owned())?;
    let spaces = window
        .get_mut("spaces")
        .and_then(Value::as_array_mut)
        .ok_or_else(|| "Profile preview spaces are malformed".to_owned())?;
    let mut profile_b_space = spaces
        .first()
        .cloned()
        .ok_or_else(|| "Profile preview has no initial space".to_owned())?;
    profile_b_space["id"] = json!({"rawValue": SPACE_B_ID});
    profile_b_space["title"] = json!("Profile B");
    profile_b_space["profileID"] = json!({"rawValue": PROFILE_B_ID});
    profile_b_space["activePaneID"] = json!({"rawValue": "00000000-0000-4000-8000-000000000008"});
    if let Some(pane) = profile_b_space
        .get_mut("content")
        .and_then(Value::as_array_mut)
        .and_then(|panes| panes.first_mut())
    {
        pane["id"] = json!({"rawValue": "00000000-0000-4000-8000-000000000008"});
        pane["itemID"] = json!({"rawValue": "00000000-0000-4000-8000-000000000007"});
    } else {
        return Err("Profile B pane is malformed".into());
    }
    let tab = profile_b_space
        .get_mut("unpinned")
        .and_then(Value::as_array_mut)
        .and_then(|tabs| tabs.first_mut())
        .ok_or_else(|| "Profile B tab is malformed".to_owned())?;
    tab["id"] = json!({"rawValue": "00000000-0000-4000-8000-000000000007"});
    tab["customTitle"] = json!("Profile B tab");
    spaces.push(profile_b_space);
    window["activeSpaceID"] = json!({"rawValue": SPACE_A_ID});

    state.document = WorkspaceDocument::from_value(value).map_err(|error| error.to_string())?;
    state.window = WindowID::new(WINDOW_ID);
    state.space = SpaceID::new(SPACE_A_ID);
    state.next_id = 9;
    state.address.replace_text(&state.initial_url);
    state.draft.replace_text("");
    state.profile_ui.enabled = true;
    state.profile_ui.drafts.clear();
    state.profile_ui.pending_response_profiles.clear();
    state.profile_ui.private_preview = false;
    state.profile_ui.private_profile_id = None;
    state.profile_ui.private_space_id = None;
    state.profile_ui.agent_enabled = false;
    state.profile_ui.agent_profile_id = None;
    state.profile_ui.agent_space_id = None;
    validate_document(&state.document)
}

/// Configure the product profile topology without replacing normal profiles.
/// Agent tabs use a dedicated nonprivate profile and are projected out by the
/// store unless explicitly retained. Private identity is always session-only.
pub(super) fn configure_product(
    state: &mut State,
    include_private: bool,
    include_agent: bool,
) -> Result<(), String> {
    configure(state)?;
    state.profile_ui.private_preview = include_private;
    state.profile_ui.agent_enabled = include_agent;
    if include_private {
        state.document =
            append_fresh_private_entries(state, state.document.clone(), state.initial_url.clone())?;
    }
    if include_agent {
        state.document = append_agent_entries(state, state.document.clone(), true)?;
    }
    validate_product_document(state, &state.document)
}

/// Enable the dedicated private-profile preview on top of the unchanged V23
/// two-profile topology. Private tabs are held only in memory and are projected
/// out by the existing WorkspaceFileStore.
pub(super) fn configure_private(state: &mut State) -> Result<(), String> {
    configure(state)?;
    state.profile_ui.private_preview = true;
    state.document =
        append_fresh_private_entries(state, state.document.clone(), state.initial_url.clone())?;
    validate_private_document(&state.document)
}

pub(super) fn agent_enabled(state: &State) -> bool {
    state.profile_ui.agent_enabled
}

pub(super) fn agent_profile_id(state: &State) -> Option<&str> {
    state.profile_ui.agent_profile_id.as_deref()
}

pub(super) fn agent_space_id(state: &State) -> Option<&SpaceID> {
    state.profile_ui.agent_space_id.as_ref()
}

pub(super) fn validate_product_document(
    state: &State,
    document: &WorkspaceDocument,
) -> Result<(), String> {
    validate_topology(
        document,
        state.profile_ui.private_preview,
        state.profile_ui.agent_enabled,
        true,
    )
}

pub(super) fn validate_product_persisted_document(
    state: &State,
    document: &WorkspaceDocument,
) -> Result<(), String> {
    validate_topology(document, false, state.profile_ui.agent_enabled, false)
}

fn validate_topology(
    document: &WorkspaceDocument,
    include_private: bool,
    include_agent: bool,
    live: bool,
) -> Result<(), String> {
    let workspace = document.workspace();
    let expected_profiles = 2 + include_private as usize + include_agent as usize;
    let expected_spaces = expected_profiles;
    if workspace.windows.len() != 1
        || workspace.windows[0].id.as_str() != WINDOW_ID
        || workspace.windows[0].mode != crab_state::WindowMode::Normal
        || workspace.profiles.len() != expected_profiles
        || workspace.windows[0].spaces.len() != expected_spaces
    {
        return Err(
            "This Rust profile workspace has an unsupported topology; the file was preserved."
                .into(),
        );
    }
    let base = persistent_projection_for_validation(document)?;
    validate_document(&base)?;

    if include_private {
        let private = workspace
            .profiles
            .iter()
            .find(|profile| {
                profile.get("isIncognito").and_then(Value::as_bool) == Some(true)
                    && profile.get("isAgentProfile").and_then(Value::as_bool) == Some(false)
            })
            .ok_or_else(|| "Private profile metadata is missing".to_owned())?;
        let id = private
            .get("id")
            .and_then(|value| value.get("rawValue"))
            .and_then(Value::as_str)
            .ok_or_else(|| "Private profile identity is missing".to_owned())?;
        if !id.starts_with("pf_rust_private_")
            || profile_storage_id(private) != Some(PRIVATE_STORAGE)
        {
            return Err("Private profile metadata is malformed".into());
        }
        let space = workspace.windows[0]
            .spaces
            .iter()
            .find(|space| space.profile_id.as_str() == id)
            .ok_or_else(|| "Private profile space is missing".to_owned())?;
        if !space.id.as_str().starts_with("sp_rust_private_")
            || space.title != "Private · Session only"
            || (live && space.content.len() != 1)
        {
            return Err("Private profile space is malformed".into());
        }
    }

    if include_agent {
        let agent = workspace
            .profiles
            .iter()
            .find(|profile| {
                profile
                    .get("id")
                    .and_then(|value| value.get("rawValue"))
                    .and_then(Value::as_str)
                    == Some(AGENT_PROFILE_ID)
            })
            .ok_or_else(|| "Agent profile metadata is missing".to_owned())?;
        if profile_storage_id(agent) != Some(AGENT_STORAGE)
            || agent.get("isIncognito").and_then(Value::as_bool) != Some(false)
            || agent.get("isAgentProfile").and_then(Value::as_bool) != Some(true)
        {
            return Err("Agent profile metadata is malformed".into());
        }
        let space = workspace.windows[0]
            .space(&SpaceID::new(AGENT_SPACE_ID))
            .ok_or_else(|| "Agent profile space is missing".to_owned())?;
        if space.profile_id.as_str() != AGENT_PROFILE_ID
            || space.title != "Agent session"
            || (live && space.content.is_empty())
        {
            return Err("Agent profile space is malformed".into());
        }
    }
    Ok(())
}

pub(super) fn restore_product_document(
    state: &mut State,
    mut document: WorkspaceDocument,
) -> Result<WorkspaceDocument, String> {
    validate_product_persisted_document(state, &document)?;
    if state.profile_ui.agent_enabled {
        document = append_agent_entries(state, document, true)?;
    }
    if state.profile_ui.private_preview {
        document = append_fresh_private_entries(state, document, "about:blank".into())?;
    }
    validate_product_document(state, &document)?;
    Ok(document)
}

pub(super) fn private_preview_enabled(state: &State) -> bool {
    state.profile_ui.private_preview
}

pub(super) fn validate_private_document(document: &WorkspaceDocument) -> Result<(), String> {
    let workspace = document.workspace();
    if workspace.windows.len() != 1
        || workspace.windows[0].id.as_str() != WINDOW_ID
        || workspace.windows[0].mode != crab_state::WindowMode::Normal
        || workspace.profiles.len() != 3
    {
        return Err("This private preview can restore only its own A/B plus private workspace; the file was preserved.".into());
    }
    validate_document(&persistent_projection_for_validation(document)?)?;
    let private_profile = workspace.profiles.get(2).expect("profile count checked");
    let private_id = private_profile
        .get("id")
        .and_then(|value| value.get("rawValue"))
        .and_then(Value::as_str)
        .ok_or_else(|| "Private profile identity is missing".to_owned())?;
    if !private_id.starts_with("pf_rust_private_")
        || profile_storage_id(private_profile) != Some(PRIVATE_STORAGE)
        || private_profile.get("isIncognito").and_then(Value::as_bool) != Some(true)
        || private_profile
            .get("isAgentProfile")
            .and_then(Value::as_bool)
            != Some(false)
    {
        return Err("Private profile metadata is malformed".into());
    }
    let window = &workspace.windows[0];
    if window.spaces.len() != 3 {
        return Err("Private preview must have exactly one session-only space".into());
    }
    let private_space = window
        .spaces
        .iter()
        .find(|space| space.profile_id.as_str() == private_id)
        .ok_or_else(|| "Private profile space is missing".to_owned())?;
    if !private_space.id.as_str().starts_with("sp_rust_private_")
        || private_space.title != "Private · Session only"
        || private_space.content.len() != 1
        || private_space
            .item(&private_space.content[0].item_id)
            .is_none()
    {
        return Err("Private profile space is malformed".into());
    }
    Ok(())
}

pub(super) fn validate_private_persisted_document(
    document: &WorkspaceDocument,
) -> Result<(), String> {
    // WorkspaceFileStore removes incognito profiles, spaces, and active-space
    // selection before writing. A loaded private-preview workspace is therefore
    // the unchanged persistent A/B projection.
    validate_document(document)
}

fn persistent_projection_for_validation(
    document: &WorkspaceDocument,
) -> Result<WorkspaceDocument, String> {
    let mut value = document.to_value().map_err(|error| error.to_string())?;
    let workspace = value
        .get_mut("document")
        .and_then(Value::as_object_mut)
        .ok_or_else(|| "Profile preview workspace is malformed".to_owned())?;
    workspace
        .get_mut("profiles")
        .and_then(Value::as_array_mut)
        .ok_or_else(|| "Profile preview list is malformed".to_owned())?
        .retain(|profile| {
            matches!(
                profile
                    .get("id")
                    .and_then(|id| id.get("rawValue"))
                    .and_then(Value::as_str),
                Some(PROFILE_A_ID | PROFILE_B_ID)
            )
        });
    let window = workspace
        .get_mut("windows")
        .and_then(Value::as_array_mut)
        .and_then(|windows| windows.first_mut())
        .and_then(Value::as_object_mut)
        .ok_or_else(|| "Profile preview window is malformed".to_owned())?;
    window
        .get_mut("spaces")
        .and_then(Value::as_array_mut)
        .ok_or_else(|| "Profile preview spaces are malformed".to_owned())?
        .retain(|space| {
            matches!(
                space
                    .get("profileID")
                    .and_then(|id| id.get("rawValue"))
                    .and_then(Value::as_str),
                Some(PROFILE_A_ID | PROFILE_B_ID)
            )
        });
    window["activeSpaceID"] = json!({"rawValue": SPACE_A_ID});
    WorkspaceDocument::from_value(value).map_err(|error| error.to_string())
}

/// Recreate the private context after the store has loaded its A/B-only
/// projection. The caller sets `state.next_id` from that projection first.
pub(super) fn restore_private_document(
    state: &mut State,
    document: WorkspaceDocument,
) -> Result<WorkspaceDocument, String> {
    if !private_preview_enabled(state) {
        return Err("Private profile preview is not enabled".into());
    }
    validate_private_persisted_document(&document)?;
    let document = append_fresh_private_entries(state, document, "about:blank".into())?;
    validate_private_document(&document)?;
    Ok(document)
}

pub(super) fn is_private_active(state: &State) -> bool {
    state
        .profile_ui
        .private_space_id
        .as_ref()
        .is_some_and(|space| &state.space == space)
}

pub(super) fn is_agent_active(state: &State) -> bool {
    state
        .profile_ui
        .agent_space_id
        .as_ref()
        .is_some_and(|space| &state.space == space)
}

fn append_fresh_private_entries(
    state: &mut State,
    document: WorkspaceDocument,
    initial_url: String,
) -> Result<WorkspaceDocument, String> {
    let nonce = fresh_nonce()?;
    let profile_id = format!("pf_rust_private_{nonce}");
    let space_id = SpaceID::new(format!("sp_rust_private_{nonce}"));
    let tab_id = format!("si_rust_private_{nonce}_tab");
    let pane_id = format!("pn_rust_private_{nonce}_pane");
    let private_template = WorkspaceDocument::bootstrap_single_tab(
        EngineProfileID::new(profile_id.clone()),
        "Private",
        PRIVATE_STORAGE,
        WindowID::new(WINDOW_ID),
        space_id.clone(),
        PaneID::new(pane_id.clone()),
        SidebarItemID::new(tab_id.clone()),
        "Private tab",
        Some(initial_url),
    );
    let mut template = private_template
        .to_value()
        .map_err(|error| error.to_string())?;
    let template_workspace = template
        .get_mut("document")
        .and_then(Value::as_object_mut)
        .ok_or_else(|| "Private profile template is malformed".to_owned())?;
    template_workspace["profiles"][0]["name"] = json!("Private");
    template_workspace["profiles"][0]["isIncognito"] = json!(true);
    template_workspace["profiles"][0]["isAgentProfile"] = json!(false);
    template_workspace["windows"][0]["spaces"][0]["title"] = json!("Private · Session only");
    let private_profile = template_workspace["profiles"][0].clone();
    let private_space = template_workspace["windows"][0]["spaces"][0].clone();

    let mut value = document.to_value().map_err(|error| error.to_string())?;
    let workspace = value
        .get_mut("document")
        .and_then(Value::as_object_mut)
        .ok_or_else(|| "Profile preview workspace is malformed".to_owned())?;
    workspace
        .get_mut("profiles")
        .and_then(Value::as_array_mut)
        .ok_or_else(|| "Profile preview list is malformed".to_owned())?
        .push(private_profile);
    let window = workspace
        .get_mut("windows")
        .and_then(Value::as_array_mut)
        .and_then(|windows| windows.first_mut())
        .and_then(Value::as_object_mut)
        .ok_or_else(|| "Profile preview window is malformed".to_owned())?;
    let spaces = window
        .get_mut("spaces")
        .and_then(Value::as_array_mut)
        .ok_or_else(|| "Profile preview spaces are malformed".to_owned())?;
    spaces.push(private_space);

    state.profile_ui.private_profile_id = Some(profile_id);
    state.profile_ui.private_space_id = Some(space_id);
    WorkspaceDocument::from_value(value).map_err(|error| error.to_string())
}

fn append_agent_entries(
    state: &mut State,
    mut document: WorkspaceDocument,
    fresh_tab: bool,
) -> Result<WorkspaceDocument, String> {
    let profile_exists = document
        .workspace()
        .profiles
        .iter()
        .any(|profile| profile_id(profile) == Some(AGENT_PROFILE_ID));
    let space_exists = document
        .workspace()
        .windows
        .iter()
        .any(|window| window.space(&SpaceID::new(AGENT_SPACE_ID)).is_some());

    if !profile_exists || !space_exists {
        let nonce = fresh_nonce()?;
        let tab_id = format!("si_rust_agent_{nonce}_tab");
        let pane_id = format!("pn_rust_agent_{nonce}_pane");
        let template = WorkspaceDocument::bootstrap_single_tab(
            EngineProfileID::new(AGENT_PROFILE_ID),
            "Agent session",
            AGENT_STORAGE,
            WindowID::new(WINDOW_ID),
            SpaceID::new(AGENT_SPACE_ID),
            PaneID::new(pane_id),
            SidebarItemID::new(tab_id),
            "Agent tab",
            Some("about:blank".into()),
        );
        let mut template_value = template.to_value().map_err(|error| error.to_string())?;
        let template_workspace = template_value
            .get_mut("document")
            .and_then(Value::as_object_mut)
            .ok_or_else(|| "Agent profile template is malformed".to_owned())?;
        template_workspace["windows"][0]["spaces"][0]["title"] = json!("Agent session");
        let mut value = document.to_value().map_err(|error| error.to_string())?;
        let workspace = value
            .get_mut("document")
            .and_then(Value::as_object_mut)
            .ok_or_else(|| "Profile preview workspace is malformed".to_owned())?;
        if !profile_exists {
            let mut profile = template_workspace["profiles"][0].clone();
            profile["name"] = json!("Agent session");
            profile["isIncognito"] = json!(false);
            profile["isAgentProfile"] = json!(true);
            workspace
                .get_mut("profiles")
                .and_then(Value::as_array_mut)
                .ok_or_else(|| "Profile preview list is malformed".to_owned())?
                .push(profile);
        }
        if !space_exists {
            let space = template_workspace["windows"][0]["spaces"][0].clone();
            let window = workspace
                .get_mut("windows")
                .and_then(Value::as_array_mut)
                .and_then(|windows| {
                    windows.iter_mut().find(|window| {
                        window
                            .get("id")
                            .and_then(|id| id.get("rawValue"))
                            .and_then(Value::as_str)
                            == Some(WINDOW_ID)
                    })
                })
                .and_then(Value::as_object_mut)
                .ok_or_else(|| "Profile preview window is malformed".to_owned())?;
            window
                .get_mut("spaces")
                .and_then(Value::as_array_mut)
                .ok_or_else(|| "Profile preview spaces are malformed".to_owned())?
                .push(space);
        }
        document = WorkspaceDocument::from_value(value).map_err(|error| error.to_string())?;
    }

    let profile = document
        .workspace()
        .profiles
        .iter()
        .find(|profile| profile_id(profile) == Some(AGENT_PROFILE_ID))
        .ok_or_else(|| "Agent profile metadata is missing".to_owned())?;
    if profile_storage_id(profile) != Some(AGENT_STORAGE)
        || profile.get("isIncognito").and_then(Value::as_bool) != Some(false)
        || profile.get("isAgentProfile").and_then(Value::as_bool) != Some(true)
    {
        return Err("Agent profile metadata is malformed".into());
    }
    if fresh_tab && space_exists {
        let nonce = fresh_nonce()?;
        document
            .open_tab(
                &WindowID::new(WINDOW_ID),
                &SpaceID::new(AGENT_SPACE_ID),
                PaneID::new(format!("pn_rust_agent_{nonce}_pane")),
                SidebarItemID::new(format!("si_rust_agent_{nonce}_tab")),
                Some("Agent tab".into()),
                Some("about:blank".into()),
                true,
            )
            .map_err(|error| error.to_string())?;
    }
    state.profile_ui.agent_profile_id = Some(AGENT_PROFILE_ID.into());
    state.profile_ui.agent_space_id = Some(SpaceID::new(AGENT_SPACE_ID));
    Ok(document)
}

fn fresh_nonce() -> Result<String, String> {
    let token = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_err(|error| error.to_string())?
        .as_nanos();
    Ok(format!("{token:x}-{}", std::process::id()))
}

fn profile_id(profile: &Value) -> Option<&str> {
    profile
        .get("id")
        .and_then(|value| value.get("rawValue"))
        .and_then(Value::as_str)
}

fn profile_record(id: &str, storage_id: &str, name: &str) -> Value {
    json!({
        "id": {"rawValue": id},
        "storageID": storage_id,
        "name": name,
        "isIncognito": false,
        "isAgentProfile": false
    })
}

fn profile_storage_id(profile: &Value) -> Option<&str> {
    profile.get("storageID").and_then(Value::as_str)
}

/// Validate only this preview's dedicated profile topology. It intentionally
/// leaves normal tab counts and titles editable/persistable.
pub(super) fn validate_document(document: &WorkspaceDocument) -> Result<(), String> {
    let workspace = document.workspace();
    let ids = [PROFILE_A_ID, PROFILE_B_ID];
    let stores = [PROFILE_A_STORAGE, PROFILE_B_STORAGE];
    if workspace.windows.len() != 1
        || workspace.windows[0].id.as_str() != WINDOW_ID
        || workspace.windows[0].mode != crab_state::WindowMode::Normal
        || workspace.profiles.len() != 2
    {
        return Err("This profile preview can restore only its own two-profile workspace; the file was preserved.".into());
    }
    for (index, (id, storage)) in ids.into_iter().zip(stores).enumerate() {
        let profile = &workspace.profiles[index];
        if profile
            .get("id")
            .and_then(|v| v.get("rawValue"))
            .and_then(Value::as_str)
            != Some(id)
            || profile_storage_id(profile) != Some(storage)
            || profile.get("isIncognito").and_then(Value::as_bool) != Some(false)
            || profile.get("isAgentProfile").and_then(Value::as_bool) != Some(false)
        {
            return Err("This profile preview can restore only its own two-profile workspace; the file was preserved.".into());
        }
    }
    let window = &workspace.windows[0];
    if window.spaces.len() != 2
        || !window.spaces.iter().any(|space| {
            space.id.as_str() == SPACE_A_ID && space.profile_id.as_str() == PROFILE_A_ID
        })
        || !window.spaces.iter().any(|space| {
            space.id.as_str() == SPACE_B_ID && space.profile_id.as_str() == PROFILE_B_ID
        })
    {
        return Err("This profile preview can restore only its own two-profile workspace; the file was preserved.".into());
    }
    Ok(())
}

pub(super) fn spec_for_space(state: &State, id: &SpaceID) -> Result<ProfileSpec, String> {
    let space = state
        .document
        .workspace()
        .window(&state.window)
        .and_then(|window| window.space(id))
        .ok_or_else(|| "Space does not belong to the profile preview".to_owned())?;
    spec_for_profile(state, space.profile_id.as_str())
}

pub(super) fn spec_for_item(state: &State, item: &SidebarItemID) -> Result<ProfileSpec, String> {
    let workspace = state.document.workspace();
    let (window_id, space_id) = workspace
        .item_location(item)
        .ok_or_else(|| "Tab does not belong to the profile preview".to_owned())?;
    if window_id != &state.window {
        return Err("Tab does not belong to the profile preview window".into());
    }
    spec_for_space(state, space_id)
}

fn spec_for_profile(state: &State, id: &str) -> Result<ProfileSpec, String> {
    let profile = state
        .document
        .workspace()
        .profiles
        .iter()
        .find(|profile| {
            profile
                .get("id")
                .and_then(|value| value.get("rawValue"))
                .and_then(Value::as_str)
                == Some(id)
        })
        .ok_or_else(|| "Profile metadata is missing".to_owned())?;
    if profile_storage_id(profile).is_none() {
        return Err("Profile storage metadata is missing".into());
    }
    let is_incognito = profile
        .get("isIncognito")
        .and_then(Value::as_bool)
        .ok_or_else(|| "Profile privacy metadata is missing or malformed".to_owned())?;
    profile
        .get("isAgentProfile")
        .and_then(Value::as_bool)
        .ok_or_else(|| "Profile agent metadata is missing or malformed".to_owned())?;
    let id = ProfileId::new(id).map_err(|error| error.to_string())?;
    Ok(ProfileSpec {
        id,
        storage: if is_incognito {
            ProfileStorage::InMemory
        } else {
            ProfileStorage::Persistent
        },
    })
}

fn select_profile_space(state: &mut State, space_id: SpaceID, tx: &mut Tx) {
    if !enabled(state)
        || state.review.is_some()
        || state.close_flow.window_closing()
        || state.find.open
        || native_flows::review_open(state)
        || auth_flows::review_open(state)
        || state.space == space_id
    {
        return;
    }
    let _ = select_profile_space_internal(state, space_id, tx, false);
}

/// Deliberate page-request Review can select the exact request's space while a
/// multi-tab close is queued. Ordinary profile controls stay disabled then.
pub(super) fn select_for_review(
    state: &mut State,
    item: &SidebarItemID,
    tx: &mut Tx,
) -> Result<(), String> {
    if !enabled(state)
        || state.review.is_some()
        || native_flows::review_open(state)
        || auth_flows::review_open(state)
    {
        return Err("Profile selection is unavailable while another review is open".into());
    }
    let workspace = state.document.workspace();
    let (window, space) = workspace
        .item_location(item)
        .ok_or_else(|| "Requested tab is no longer in the workspace".to_owned())?;
    if window != &state.window {
        return Err("Requested tab belongs to another window".into());
    }
    select_profile_space_internal(state, space.clone(), tx, true)
}

fn select_profile_space_internal(
    state: &mut State,
    space_id: SpaceID,
    tx: &mut Tx,
    allow_window_close: bool,
) -> Result<(), String> {
    if !enabled(state)
        || state.review.is_some()
        || state.find.open
        || native_flows::review_open(state)
        || auth_flows::review_open(state)
        || (!allow_window_close && state.close_flow.window_closing())
    {
        return Err("Profile selection is unavailable right now".into());
    }
    if state.space == space_id {
        return Ok(());
    }
    organization::close_for_context_change(state);
    omnibox::dismiss(state, tx);
    let Some(window) = state.document.workspace().window(&state.window) else {
        return Err("Profile preview window is missing".into());
    };
    if !window.spaces.iter().any(|space| space.id == space_id) {
        return Err("Space does not belong to the profile preview window".into());
    }

    state
        .profile_ui
        .drafts
        .insert(state.space.clone(), state.draft.text.clone());
    if let Err(error) = state.document.select_space(&state.window, &space_id) {
        return Err(error.to_string());
    }
    state.space = space_id.clone();
    native_flows::profile_changed(state);
    auth_flows::profile_changed(state);
    if !allow_window_close {
        state.pending_dialogs.clear();
    }
    let next_url = state
        .document
        .current_url(&state.window)
        .unwrap_or("about:blank")
        .to_owned();
    let next_draft = state
        .profile_ui
        .drafts
        .get(&space_id)
        .cloned()
        .unwrap_or_default();
    clear_address_validation_error(state);
    state.address.replace_text(next_url);
    state.draft.replace_text(next_draft);
    state.address.focused = false;
    state.draft.focused = false;
    state.dialog_prompt.focused = false;
    state.chrome_focused = false;
    if !allow_window_close {
        state.sync_browsers();
    }
    tx.wake_after(Duration::from_millis(1));
    Ok(())
}

pub(super) fn bar(state: &State) -> El {
    if !enabled(state) {
        return el().h(0.0);
    }
    let p = harbour::palette();
    let mut entries = vec![
        (SpaceID::new(SPACE_A_ID), "Profile A".to_owned(), false),
        (SpaceID::new(SPACE_B_ID), "Profile B".to_owned(), false),
    ];
    if private_preview_enabled(state) {
        if let Some(space) = state.profile_ui.private_space_id.clone() {
            entries.push((space, "Private · Session only".to_owned(), true));
        }
    }
    if agent_enabled(state) {
        if let Some(space) = state.profile_ui.agent_space_id.clone() {
            entries.push((space, "Agent session".to_owned(), false));
        }
    }
    let buttons = entries.into_iter().map(|(space_id, base_label, private)| {
        let id = space_id.as_str().to_owned();
        let selected = state.space == space_id;
        let pending = spec_for_space(state, &space_id)
            .ok()
            .is_some_and(|profile| {
                state
                    .profile_ui
                    .pending_response_profiles
                    .contains(profile.id.as_str())
            });
        let label = if pending {
            format!("{base_label} · Needs response")
        } else {
            base_label
        };
        let key = format!("rust-profile-{id}");
        el().key(key)
            .role("tab")
            .label(label.clone())
            .focusable(true)
            .focus_selected(selected)
            .disabled(
                state.review.is_some()
                    || state.close_flow.window_closing()
                    || state.find.open
                    || native_flows::review_open(state)
                    || auth_flows::review_open(state),
            )
            .h(if private { 44.0 } else { 34.0 })
            .min_h(if private { 44.0 } else { 34.0 })
            .w_full()
            .radius(5.0)
            .fill(if selected { p.selected } else { p.control })
            .child(
                text(label)
                    .w_full()
                    .wrap()
                    .color(if selected { p.focus } else { p.text }),
            )
            .on_press_tx(move |state: &mut State, tx| {
                select_profile_space(state, space_id.clone(), tx)
            })
    });
    col()
        .key("rust-profile-bar")
        .role("tablist")
        .w_full()
        .gap(5.0)
        .children(buttons)
}

/// Profiles keep only session drafts. Workspace selection itself is persisted
/// by the existing WorkspaceFileStore owned in `persistence.rs`.
pub(super) fn poll(state: &mut State, _tx: &mut Tx) -> bool {
    if !enabled(state) {
        return false;
    }
    let mut requests = state
        .pending_dialogs
        .iter()
        .map(|request| request.browser_id)
        .collect::<std::collections::BTreeSet<_>>();
    let permission_requests = {
        let mut slot = state.engine.borrow_mut();
        slot.as_mut()
            .and_then(|runtime| runtime.pending_permissions().ok())
            .unwrap_or_default()
            .into_iter()
            .map(|request| request.browser_id)
            .chain(
                slot.as_ref()
                    .and_then(|runtime| runtime.pending_dialogs().ok())
                    .unwrap_or_default()
                    .into_iter()
                    .map(|request| request.browser_id),
            )
            .collect::<Vec<_>>()
    };
    requests.extend(permission_requests);
    requests.extend(
        state
            .browsers
            .values()
            .copied()
            .filter(|browser| auth_flows::needs_response(state, *browser)),
    );

    let mut visible_profiles = std::collections::BTreeSet::new();
    let mut slot = state.engine.borrow_mut();
    let Some(runtime) = slot.as_mut() else {
        return false;
    };
    for browser in requests {
        let Some((item, _)) = state
            .browsers
            .iter()
            .find(|(_, candidate)| **candidate == browser)
        else {
            continue;
        };
        let Ok(expected) = spec_for_item(state, item) else {
            continue;
        };
        if runtime.browser_profile(browser).ok().as_ref() == Some(&expected) {
            visible_profiles.insert(expected.id.as_str().to_owned());
        }
    }
    let changed = state.profile_ui.pending_response_profiles != visible_profiles;
    state.profile_ui.pending_response_profiles = visible_profiles;
    changed
}

#[cfg(test)]
mod tests {
    use super::*;

    fn state() -> State {
        State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/".into(),
        )
    }

    #[test]
    fn configure_creates_two_separate_nonprivate_profile_spaces() {
        let mut state = state();
        configure(&mut state).unwrap();
        validate_document(&state.document).unwrap();
        let workspace = state.document.workspace();
        assert_eq!(workspace.profiles.len(), 2);
        assert_eq!(workspace.windows[0].spaces.len(), 2);
        assert_eq!(
            workspace.windows[0].spaces[0].profile_id.as_str(),
            PROFILE_A_ID
        );
        assert_eq!(
            workspace.windows[0].spaces[1].profile_id.as_str(),
            PROFILE_B_ID
        );
        assert_eq!(
            state
                .document
                .tabs(&state.window, &SpaceID::new(SPACE_A_ID))
                .unwrap()
                .len(),
            1
        );
        assert_eq!(
            state
                .document
                .tabs(&state.window, &SpaceID::new(SPACE_B_ID))
                .unwrap()
                .len(),
            1
        );
    }

    #[test]
    fn product_topology_keeps_a_b_private_and_dedicated_agent_separate() {
        let mut state = state();
        configure_product(&mut state, true, true).unwrap();
        validate_product_document(&state, &state.document).unwrap();
        let workspace = state.document.workspace();
        assert_eq!(workspace.profiles.len(), 4);
        assert_eq!(workspace.windows[0].spaces.len(), 4);
        assert_eq!(state.space.as_str(), SPACE_A_ID);

        let agent_profile = agent_profile_id(&state).unwrap();
        assert_eq!(agent_profile, AGENT_PROFILE_ID);
        assert_eq!(agent_space_id(&state).unwrap().as_str(), AGENT_SPACE_ID);
        let agent_spec = spec_for_space(&state, agent_space_id(&state).unwrap()).unwrap();
        assert_eq!(agent_spec.id.as_str(), AGENT_PROFILE_ID);
        assert_eq!(agent_spec.storage, ProfileStorage::Persistent);
        let agent_record = workspace
            .profiles
            .iter()
            .find(|profile| profile_id(profile) == Some(AGENT_PROFILE_ID))
            .unwrap();
        assert_eq!(agent_record["isAgentProfile"], true);
        assert_eq!(agent_record["isIncognito"], false);

        let private_space = state.profile_ui.private_space_id.as_ref().unwrap();
        let private_spec = spec_for_space(&state, private_space).unwrap();
        assert_eq!(private_spec.storage, ProfileStorage::InMemory);
        let private_record = workspace
            .profiles
            .iter()
            .find(|profile| profile.get("isIncognito").and_then(Value::as_bool) == Some(true))
            .unwrap();
        assert_eq!(private_record["isAgentProfile"], false);
    }

    #[test]
    fn selecting_profiles_keeps_drafts_separate_and_restores_them() {
        let mut state = state();
        configure(&mut state).unwrap();
        state.draft.replace_text("A private draft");
        select_profile_space(&mut state, SpaceID::new(SPACE_B_ID), &mut Tx::default());
        assert_eq!(state.draft.text, "");
        state.draft.replace_text("B private draft");
        select_profile_space(&mut state, SpaceID::new(SPACE_A_ID), &mut Tx::default());
        assert_eq!(state.draft.text, "A private draft");
        select_profile_space(&mut state, SpaceID::new(SPACE_B_ID), &mut Tx::default());
        assert_eq!(state.draft.text, "B private draft");
    }

    #[test]
    fn profile_validation_rejects_private_or_foreign_storage_and_accepts_active_b() {
        let mut state = state();
        configure(&mut state).unwrap();
        let mut value = state.document.to_value().unwrap();
        value["document"]["windows"][0]["activeSpaceID"] = json!({"rawValue": SPACE_B_ID});
        let restored = WorkspaceDocument::from_value(value).unwrap();
        validate_document(&restored).unwrap();
        assert_eq!(
            restored.workspace().windows[0]
                .active_space_id_for_selection()
                .unwrap()
                .as_str(),
            SPACE_B_ID
        );

        let mut private = restored.to_value().unwrap();
        private["document"]["profiles"][1]["isIncognito"] = json!(true);
        assert!(validate_document(&WorkspaceDocument::from_value(private).unwrap()).is_err());

        let mut foreign = restored.to_value().unwrap();
        foreign["document"]["profiles"][0]["storageID"] = json!("real-user-profile");
        assert!(validate_document(&WorkspaceDocument::from_value(foreign).unwrap()).is_err());
    }

    #[test]
    fn browser_profile_spec_follows_the_selected_space_and_item() {
        let mut state = state();
        configure(&mut state).unwrap();
        let a = spec_for_space(&state, &SpaceID::new(SPACE_A_ID)).unwrap();
        let b = spec_for_space(&state, &SpaceID::new(SPACE_B_ID)).unwrap();
        assert_ne!(a.id, b.id);
        let b_item = state
            .document
            .tabs(&state.window, &SpaceID::new(SPACE_B_ID))
            .unwrap()[0]
            .id
            .clone();
        assert_eq!(spec_for_item(&state, &b_item).unwrap(), b);
    }

    #[test]
    fn generic_profile_projection_requires_privacy_metadata_and_respects_incognito() {
        let mut state = state();
        let item = state.active_id().unwrap();
        let persistent = spec_for_item(&state, &item).unwrap();
        assert_eq!(persistent.storage, ProfileStorage::Persistent);

        let mut agent_value = state.document.to_value().unwrap();
        agent_value["document"]["profiles"][0]["isAgentProfile"] = json!(true);
        state.document = WorkspaceDocument::from_value(agent_value).unwrap();
        assert_eq!(
            spec_for_item(&state, &item).unwrap().storage,
            ProfileStorage::Persistent
        );

        let mut private_value = state.document.to_value().unwrap();
        private_value["document"]["profiles"][0]["isIncognito"] = json!(true);
        state.document = WorkspaceDocument::from_value(private_value).unwrap();
        assert_eq!(
            spec_for_item(&state, &item).unwrap().storage,
            ProfileStorage::InMemory
        );

        let mut malformed_value = state.document.to_value().unwrap();
        malformed_value["document"]["profiles"][0]
            .as_object_mut()
            .unwrap()
            .remove("isIncognito");
        state.document = WorkspaceDocument::from_value(malformed_value).unwrap();
        assert!(spec_for_item(&state, &item).is_err());
    }
}
