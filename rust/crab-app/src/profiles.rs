//! Profile identity: durable person profiles, one session-only private space
//! and the dedicated agent profile.
//!
//! The workspace document remains the source of truth. Switching a profile
//! selects a space in that profile; it never relabels the current space, which
//! would move the person's existing tabs into another cookie jar. This module
//! owns presentation state only: per-space drafts, the switcher's edit fields
//! and the live private/agent identities.

use super::*;
use crab_cef::runtime::{ProfileId, ProfileSpec, ProfileStorage};
use crab_state::{EngineProfileID, Profile, ProfileError, SelectionError, WorkspaceDocument};
use serde_json::json;

const WINDOW_ID: &str = "ws_rust_profiles";
const DEFAULT_PROFILE_NAME: &str = "Personal";
const DEFAULT_SPACE_TITLE: &str = "Personal";
const DEFAULT_SPACE_ID: &str = "sp_rust_personal";
const DEFAULT_PANE_ID: &str = "00000000-0000-4000-8000-000000000006";
const DEFAULT_ITEM_ID: &str = "00000000-0000-4000-8000-000000000005";
const PRIVATE_PROFILE_NAME: &str = "Private";
const PRIVATE_SPACE_TITLE: &str = "Private · Session only";
const AGENT_PROFILE_ID: &str = "pf_rust_agent_profile";
const AGENT_SPACE_ID: &str = "sp_rust_agent_profile";
const AGENT_PROFILE_NAME: &str = "Agent session";
const AGENT_SPACE_TITLE: &str = "Agent session";
const AGENT_STORAGE: &str = "crab-agent";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum FocusField {
    NewName,
}

#[derive(Default)]
pub(super) struct Switcher {
    open: bool,
    name: TextEdit,
    rename: TextEdit,
    error: Option<String>,
    /// A delete needs a second, deliberate press naming the profile.
    confirm_delete: Option<String>,
    /// The field is rendered one frame after the panel opens. Focus is skipped
    /// on the first poll and asserted once Rune has committed the row, the same
    /// handshake the Find row uses for Cmd-F arriving mid-poll.
    deferred_focus: Option<FocusField>,
    defer_focus_once: bool,
}

#[derive(Default)]
pub(super) struct ProfileUi {
    pub(super) enabled: bool,
    /// Per-space chat drafts survive a profile switch and stay in memory only.
    drafts: BTreeMap<SpaceID, String>,
    pub(super) private_preview: bool,
    pub(super) private_profile_id: Option<String>,
    pub(super) private_space_id: Option<SpaceID>,
    pub(super) agent_enabled: bool,
    pub(super) agent_profile_id: Option<String>,
    pub(super) agent_space_id: Option<SpaceID>,
}

pub(super) fn enabled(state: &State) -> bool {
    state.app.borrow().profile_ui.enabled
}

/// Whether the profile switcher is presented. Chrome focus and Escape routing
/// consult this so a page never keeps input while the panel is open.
pub(super) fn switcher_open(state: &State) -> bool {
    state.ui.profile_switcher.open
}

/// First run: one durable person profile with one space and tab. A restored
/// document replaces this by the ordinary store path; nothing here is preview
/// scaffolding, so the identity and storage key are minted once and kept.
pub(super) fn configure(state: &mut State) -> Result<(), String> {
    let token = fresh_token()?;
    let document = WorkspaceDocument::bootstrap_single_tab(
        EngineProfileID::new(format!("pf_{token}")),
        DEFAULT_PROFILE_NAME,
        format!("st-{token}"),
        WindowID::new(WINDOW_ID),
        SpaceID::new(DEFAULT_SPACE_ID),
        PaneID::new(DEFAULT_PANE_ID),
        SidebarItemID::new(DEFAULT_ITEM_ID),
        DEFAULT_SPACE_TITLE,
        Some(state.app.borrow_mut().initial_url.clone()),
    );
    state.app.borrow_mut().document = document;
    state.ui.window = WindowID::new(WINDOW_ID);
    state.ui.space = SpaceID::new(DEFAULT_SPACE_ID);
    state.app.borrow_mut().profile_ui.enabled = true;
    state.ui.profile_switcher = Switcher::default();
    let document = state.app.borrow().document.clone();
    validate_product_document(state, &document)
}

/// Product topology: person profiles plus, when asked for, one session-only
/// private space and the dedicated agent profile.
pub(super) fn configure_product(
    state: &mut State,
    include_private: bool,
    include_agent: bool,
) -> Result<(), String> {
    configure(state)?;
    state.app.borrow_mut().profile_ui.private_preview = include_private;
    state.app.borrow_mut().profile_ui.agent_enabled = include_agent;
    if include_private {
        let (document, initial_url) = {
            let app = state.app.borrow();
            (app.document.clone(), app.initial_url.clone())
        };
        let document = append_fresh_private_entries(state, document, initial_url)?;
        state.app.borrow_mut().document = document;
    }
    if include_agent {
        let document = state.app.borrow().document.clone();
        let document = append_agent_entries(state, document, true)?;
        state.app.borrow_mut().document = document;
    }
    let document = state.app.borrow().document.clone();
    validate_product_document(state, &document)
}

pub(super) fn agent_profile_id(state: &State) -> Option<String> {
    state.app.borrow().profile_ui.agent_profile_id.clone()
}

pub(super) fn agent_space_id(state: &State) -> Option<SpaceID> {
    state.app.borrow().profile_ui.agent_space_id.clone()
}

pub(super) fn is_private_active(state: &State) -> bool {
    state
        .app
        .borrow_mut()
        .profile_ui
        .private_space_id
        .as_ref()
        .is_some_and(|space| &state.ui.space == space)
}

pub(super) fn is_agent_active(state: &State) -> bool {
    state
        .app
        .borrow_mut()
        .profile_ui
        .agent_space_id
        .as_ref()
        .is_some_and(|space| &state.ui.space == space)
}

/// A live document must keep one profile per space, at least one person
/// profile, and the agent profile when agent mode is on. Private identity is
/// session-only, so it may be absent after a restart.
pub(super) fn validate_product_document(
    state: &State,
    document: &WorkspaceDocument,
) -> Result<(), String> {
    let workspace = document.workspace();
    if workspace.windows.is_empty()
        || workspace
            .windows
            .iter()
            .any(|window| window.mode != crab_state::WindowMode::Normal)
    {
        return Err(
            "This Rust profile workspace has an unsupported topology; the file was preserved."
                .into(),
        );
    }
    let profiles = document.profiles().map_err(|error| error.to_string())?;
    if !profiles.iter().any(Profile::is_switchable) {
        return Err("This workspace has no person profile; the file was preserved.".into());
    }
    if let Some(agent) = profiles.iter().find(|profile| profile.is_agent_profile) {
        if agent.id.as_str() != AGENT_PROFILE_ID {
            return Err("The dedicated agent profile has the wrong identity".into());
        }
        if state.app.borrow().profile_ui.agent_enabled
            && workspace
                .windows
                .iter()
                .all(|window| window.space(&SpaceID::new(AGENT_SPACE_ID)).is_none())
        {
            return Err("The agent profile space is missing".into());
        }
    } else if state.app.borrow().profile_ui.agent_enabled {
        return Err("The dedicated agent profile is missing".into());
    }
    Ok(())
}

/// The restored document is the person's store, so it may not contain private
/// or agent records: the store projects those out. Anything else is structural
/// damage and is refused rather than repaired silently.
pub(super) fn validate_product_persisted_document(
    document: &WorkspaceDocument,
) -> Result<(), String> {
    let workspace = document.workspace();
    if workspace.windows.is_empty()
        || workspace
            .windows
            .iter()
            .any(|window| window.mode != crab_state::WindowMode::Normal)
    {
        return Err(
            "This Rust profile workspace has an unsupported topology; the file was preserved."
                .into(),
        );
    }
    let profiles = document.profiles().map_err(|error| error.to_string())?;
    if !profiles.iter().any(Profile::is_switchable) {
        return Err("This workspace has no person profile; the file was preserved.".into());
    }
    if profiles.iter().any(|profile| profile.is_incognito) {
        return Err(
            "The saved workspace contains session-only profiles; the file was preserved.".into(),
        );
    }
    if let Some(agent) = profiles.iter().find(|profile| profile.is_agent_profile) {
        if agent.id.as_str() != AGENT_PROFILE_ID || agent.storage_id != AGENT_STORAGE {
            return Err(
                "The saved workspace has a foreign agent profile; the file was preserved.".into(),
            );
        }
    }
    Ok(())
}

/// Restored person profiles plus the session-only identities this launch runs
/// with. The caller has already set `state.space` from the saved selection.
pub(super) fn restore_product_document(
    state: &mut State,
    mut document: WorkspaceDocument,
) -> Result<WorkspaceDocument, String> {
    validate_product_persisted_document(&document)?;
    let (agent_enabled, private_preview) = {
        let app = state.app.borrow();
        (app.profile_ui.agent_enabled, app.profile_ui.private_preview)
    };
    if agent_enabled {
        document = append_agent_entries(state, document, true)?;
    }
    if private_preview {
        if let Some(space) = first_private_space(&document) {
            adopt_private_space(state, &document, space)?;
        } else {
            document = append_fresh_private_entries(state, document, "about:blank".into())?;
        }
    }
    validate_product_document(state, &document)?;
    Ok(document)
}

fn first_private_space(document: &WorkspaceDocument) -> Option<SpaceID> {
    let workspace = document.workspace();
    let private_profile = workspace
        .profiles
        .iter()
        .filter_map(|value| Profile::from_value(value).ok())
        .find(|profile| profile.is_incognito && !profile.is_agent_profile)?;
    workspace
        .windows
        .iter()
        .flat_map(|window| &window.spaces)
        .find(|space| space.profile_id == private_profile.id)
        .map(|space| space.id.clone())
}

fn adopt_private_space(
    state: &mut State,
    document: &WorkspaceDocument,
    space: SpaceID,
) -> Result<(), String> {
    let profile_id = document
        .workspace()
        .window(&state.ui.window)
        .and_then(|window| window.space(&space))
        .map(|space| space.profile_id.as_str().to_owned())
        .ok_or_else(|| "The private space is missing from the window".to_owned())?;
    state.app.borrow_mut().profile_ui.private_profile_id = Some(profile_id);
    state.app.borrow_mut().profile_ui.private_space_id = Some(space);
    Ok(())
}

fn append_fresh_private_entries(
    state: &mut State,
    document: WorkspaceDocument,
    initial_url: String,
) -> Result<WorkspaceDocument, String> {
    // Reuse the existing session profile (there is at most one) or make one.
    let profiles = document.profiles().map_err(|error| error.to_string())?;
    let existing = profiles
        .into_iter()
        .find(|profile| profile.is_incognito && !profile.is_agent_profile);
    let (profile, known) = match existing {
        Some(profile) => (profile, true),
        None => {
            let token = fresh_token()?;
            (
                Profile::from_value(&json!({
                    "id": {"rawValue": format!("pf_{token}")},
                    "storageID": format!("st-{token}"),
                    "name": PRIVATE_PROFILE_NAME,
                    "isIncognito": true,
                    "isAgentProfile": false
                }))
                .map_err(|error| error.to_string())?,
                false,
            )
        }
    };
    let window_id = document
        .workspace()
        .windows
        .first()
        .map(|window| window.id.clone())
        .unwrap_or_else(|| state.ui.window.clone());
    if let Some(space) = document.first_space_for_profile(&window_id, &profile.id) {
        state.app.borrow_mut().profile_ui.private_profile_id = Some(profile.id.as_str().to_owned());
        state.app.borrow_mut().profile_ui.private_space_id = Some(space);
        return Ok(document);
    }
    let token = fresh_token()?;
    let space = SpaceID::new(format!("sp_{token}"));
    let pane = PaneID::new(format!("pn_{token}"));
    let item = SidebarItemID::new(format!("si_{token}"));
    let mut document = document;
    if known {
        document
            .open_space_for_profile(
                &window_id,
                &profile.id,
                space.clone(),
                pane,
                item,
                PRIVATE_SPACE_TITLE.into(),
                Some("Private tab".into()),
                Some(initial_url),
                false,
            )
            .map_err(|error| error.to_string())?;
    } else {
        document
            .open_profile(
                &window_id,
                profile.clone(),
                space.clone(),
                pane,
                item,
                PRIVATE_SPACE_TITLE.into(),
                Some("Private tab".into()),
                Some(initial_url),
                false,
            )
            .map_err(|error| error.to_string())?;
    }
    state.app.borrow_mut().profile_ui.private_profile_id = Some(profile.id.as_str().to_owned());
    state.app.borrow_mut().profile_ui.private_space_id = Some(space);
    Ok(document)
}

fn append_agent_entries(
    state: &mut State,
    mut document: WorkspaceDocument,
    fresh_tab: bool,
) -> Result<WorkspaceDocument, String> {
    let window_id = document
        .workspace()
        .windows
        .first()
        .map(|window| window.id.clone())
        .unwrap_or_else(|| state.ui.window.clone());
    let profiles = document.profiles().map_err(|error| error.to_string())?;
    let agent_profile = profiles
        .iter()
        .find(|profile| profile.id.as_str() == AGENT_PROFILE_ID)
        .cloned();
    let agent_space_present = document
        .first_space_for_profile(&window_id, &EngineProfileID::new(AGENT_PROFILE_ID))
        .is_some();

    if agent_profile.is_none() {
        let profile = Profile::from_value(&json!({
            "id": {"rawValue": AGENT_PROFILE_ID},
            "storageID": AGENT_STORAGE,
            "name": AGENT_PROFILE_NAME,
            "isIncognito": false,
            "isAgentProfile": true
        }))
        .map_err(|error| error.to_string())?;
        let token = fresh_token()?;
        document
            .open_profile(
                &window_id,
                profile,
                SpaceID::new(AGENT_SPACE_ID),
                PaneID::new(format!("pn_agent_{token}")),
                SidebarItemID::new(format!("si_agent_{token}")),
                AGENT_SPACE_TITLE.into(),
                Some("Agent tab".into()),
                Some("about:blank".into()),
                false,
            )
            .map_err(|error| error.to_string())?;
    } else if !agent_space_present {
        let token = fresh_token()?;
        document
            .open_space_for_profile(
                &window_id,
                &EngineProfileID::new(AGENT_PROFILE_ID),
                SpaceID::new(AGENT_SPACE_ID),
                PaneID::new(format!("pn_agent_{token}")),
                SidebarItemID::new(format!("si_agent_{token}")),
                AGENT_SPACE_TITLE.into(),
                Some("Agent tab".into()),
                Some("about:blank".into()),
                false,
            )
            .map_err(|error| error.to_string())?;
    } else if fresh_tab {
        let token = fresh_token()?;
        document
            .open_tab(
                &window_id,
                &SpaceID::new(AGENT_SPACE_ID),
                PaneID::new(format!("pn_agent_{token}")),
                SidebarItemID::new(format!("si_agent_{token}")),
                Some("Agent tab".into()),
                Some("about:blank".into()),
                false,
            )
            .map_err(|error| error.to_string())?;
    }

    let agent = document
        .profiles()
        .map_err(|error| error.to_string())?
        .into_iter()
        .find(|profile| profile.id.as_str() == AGENT_PROFILE_ID)
        .ok_or_else(|| "Agent profile metadata is missing".to_owned())?;
    if !agent.is_agent_profile || agent.storage_id != AGENT_STORAGE {
        return Err("Agent profile metadata is malformed".into());
    }
    state.app.borrow_mut().profile_ui.agent_profile_id = Some(AGENT_PROFILE_ID.into());
    state.app.borrow_mut().profile_ui.agent_space_id = Some(SpaceID::new(AGENT_SPACE_ID));
    Ok(document)
}

fn fresh_token() -> Result<String, String> {
    use std::io::Read;
    let mut bytes = [0u8; 16];
    if std::fs::File::open("/dev/urandom")
        .and_then(|mut file| file.read_exact(&mut bytes))
        .is_ok()
    {
        return Ok(bytes.iter().map(|byte| format!("{byte:02x}")).collect());
    }
    // Correctness does not depend on secrecy, only on not repeating an identity.
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_err(|error| error.to_string())?
        .as_nanos();
    Ok(format!("{nanos:x}-{}", std::process::id()))
}

fn spec_for_profile(state: &State, id: &str) -> Result<ProfileSpec, String> {
    let profile = state
        .app
        .borrow_mut()
        .document
        .profiles()
        .map_err(|error| error.to_string())?
        .into_iter()
        .find(|profile| profile.id.as_str() == id)
        .ok_or_else(|| "Profile metadata is missing".to_owned())?;
    let id = ProfileId::new(id).map_err(|error| error.to_string())?;
    Ok(ProfileSpec {
        id,
        storage: if profile.is_incognito {
            ProfileStorage::InMemory
        } else {
            ProfileStorage::Persistent
        },
    })
}

pub(super) fn spec_for_space(state: &State, space_id: &SpaceID) -> Result<ProfileSpec, String> {
    let profile_id = {
        let app = state.app.borrow();
        app.document
            .workspace()
            .windows
            .iter()
            .flat_map(|window| &window.spaces)
            .find(|space| &space.id == space_id)
            .map(|space| space.profile_id.as_str().to_owned())
    }
    .ok_or_else(|| "Space metadata is missing".to_owned())?;
    spec_for_profile(state, &profile_id)
}

pub(super) fn spec_for_item(state: &State, item: &SidebarItemID) -> Result<ProfileSpec, String> {
    let space_id = {
        let app = state.app.borrow();
        app.document
            .workspace()
            .item_location(item)
            .map(|(_, space)| space.clone())
            .ok_or_else(|| "Tab metadata is missing".to_owned())?
    };
    spec_for_space(state, &space_id)
}

fn current_profile(state: &State) -> Option<Profile> {
    let app = state.app.borrow();
    let workspace = app.document.workspace();
    let profile_id = workspace
        .window(&state.ui.window)?
        .space(&state.ui.space)?
        .profile_id
        .clone();
    app.document
        .profiles()
        .ok()?
        .into_iter()
        .find(|profile| profile.id == profile_id)
}

/// Deliberate page-request Review can select the exact request's space while a
/// multi-tab close is queued. Ordinary profile controls stay disabled then.
pub(super) fn select_for_review(
    state: &mut State,
    item: &SidebarItemID,
    tx: &mut Tx,
) -> Result<(), String> {
    if !enabled(state)
        || state.ui.review.is_some()
        || native_flows::review_open(state)
        || auth_flows::review_open(state)
    {
        return Err("Profile selection is unavailable while another review is open".into());
    }
    let space = {
        let app = state.app.borrow();
        let (window, space) = app
            .document
            .workspace()
            .item_location(item)
            .ok_or_else(|| "Requested tab is no longer in the workspace".to_owned())?;
        if window != &state.ui.window {
            return Err("Requested tab belongs to another window".into());
        }
        space.clone()
    };
    select_profile_space_internal(state, space, tx, true)
}

/// Person-facing space selection through the same draft/focus/browser path the
/// Profile menu uses.
pub(super) fn select_space(
    state: &mut State,
    space_id: SpaceID,
    tx: &mut Tx,
) -> Result<(), String> {
    select_profile_space_internal(state, space_id, tx, true)
}

fn select_profile_space_internal(
    state: &mut State,
    space_id: SpaceID,
    tx: &mut Tx,
    allow_window_close: bool,
) -> Result<(), String> {
    if !enabled(state)
        || state.ui.review.is_some()
        || state.ui.find.open
        || native_flows::review_open(state)
        || auth_flows::review_open(state)
        || (!allow_window_close && state.ui.close_flow.window_closing())
    {
        return Err("Profile selection is unavailable right now".into());
    }
    if state.ui.space == space_id {
        return Ok(());
    }
    tab_menu::settle(state, tx);
    omnibox::dismiss(state, tx);
    let belongs = state
        .app
        .borrow()
        .document
        .workspace()
        .window(&state.ui.window)
        .is_some_and(|window| window.spaces.iter().any(|space| space.id == space_id));
    if !belongs {
        return Err("Profile window is missing".into());
    }

    state
        .app
        .borrow_mut()
        .profile_ui
        .drafts
        .insert(state.ui.space.clone(), state.ui.draft.text.clone());
    if let Err(error) = state
        .app
        .borrow_mut()
        .document
        .select_space(&state.ui.window, &space_id)
    {
        return Err(error.to_string());
    }
    state.ui.space = space_id.clone();
    native_flows::profile_changed(state);
    auth_flows::profile_changed(state);
    if !allow_window_close {
        state.ui.pending_dialogs.clear();
    }
    let next_url = state
        .app
        .borrow_mut()
        .document
        .current_url(&state.ui.window)
        .unwrap_or("about:blank")
        .to_owned();
    let next_draft = state
        .app
        .borrow_mut()
        .profile_ui
        .drafts
        .get(&space_id)
        .cloned()
        .unwrap_or_default();
    clear_address_validation_error(state);
    state.ui.address.replace_text(next_url);
    state.ui.draft.replace_text(next_draft);
    state.ui.address.focused = false;
    state.ui.draft.focused = false;
    state.ui.dialog_prompt.focused = false;
    state.ui.chrome_focused = false;
    if !allow_window_close {
        state.sync_browsers();
    }
    tx.wake_after(Duration::from_millis(1));
    Ok(())
}

fn switcher_blocked(state: &State) -> bool {
    state.ui.close_flow.window_closing()
        || state.ui.review.is_some()
        || state.ui.find.open
        || native_flows::review_open(state)
        || auth_flows::review_open(state)
}

/// Opens the switcher, clears its drafts and arms the new-profile field so
/// "New Profile" is one keystroke away rather than two clicks.
pub(super) fn open_switcher(state: &mut State, tx: &mut Tx) {
    if switcher_blocked(state) {
        return;
    }
    tab_menu::settle(state, tx);
    let current_name = current_profile(state)
        .map(|profile| profile.name)
        .unwrap_or_default();
    let switcher = &mut state.ui.profile_switcher;
    switcher.open = true;
    switcher.error = None;
    switcher.confirm_delete = None;
    switcher.name.replace_text("");
    switcher.rename.replace_text(&current_name);
    switcher.name.focused = true;
    switcher.deferred_focus = Some(FocusField::NewName);
    switcher.defer_focus_once = true;
    state.ui.address.focused = false;
    state.ui.draft.focused = false;
    state.ui.chrome_focused = true;
    if let (Some(browser), Some(runtime)) =
        (state.active_browser(), state.engine.borrow_mut().as_mut())
    {
        let _ = runtime.focus(browser, false);
    }
}

pub(super) fn close_switcher(state: &mut State, tx: &mut Tx) {
    let switcher = &mut state.ui.profile_switcher;
    if !switcher.open {
        return;
    }
    switcher.open = false;
    switcher.confirm_delete = None;
    switcher.name.focused = false;
    switcher.rename.focused = false;
    switcher.deferred_focus = None;
    switcher.defer_focus_once = false;
    switcher.error = None;
    state.ui.chrome_focused = false;
    if let Some(browser) = state.active_browser() {
        if let Some(runtime) = state.engine.borrow_mut().as_mut() {
            let _ = runtime.focus(browser, true);
        }
    }
    tx.blur();
}

const SWITCHER_NAME_KEY: &str = "rust-profile-name";
const SWITCHER_RENAME_KEY: &str = "rust-profile-rename";

/// Creates a profile with its own durable storage identity and space, then
/// selects that space. Validation mirrors the shipped Swift copy.
fn create_profile(state: &mut State, tx: &mut Tx) -> bool {
    let name = state.ui.profile_switcher.name.text.clone();
    match add_profile(state, &name, tx) {
        Ok(()) => {
            state.ui.profile_switcher.name.replace_text("");
            close_switcher(state, tx);
            true
        }
        Err(error) => {
            state.ui.profile_switcher.error = Some(error);
            false
        }
    }
}

/// Adds one person profile with its own durable storage identity and a space
/// in this window, then selects that space. The shared entry point for the
/// switcher and for tests that need a second profile.
pub(super) fn add_profile(state: &mut State, name: &str, _tx: &mut Tx) -> Result<(), String> {
    let name = name.trim().to_owned();
    if name.is_empty() {
        return Err("A profile needs a name.".into());
    }
    let token = fresh_token().map_err(|_| "Could not create a profile.".to_owned())?;
    let profile = Profile::from_value(&json!({
        "id": {"rawValue": format!("pf_{token}")},
        "storageID": format!("st-{token}"),
        "name": name,
        "isIncognito": false,
        "isAgentProfile": false
    }))
    .map_err(|error| profile_error_copy(&error))?;
    let (pane, item) =
        next_tab_ids(state).ok_or_else(|| "Workspace ID sequence is exhausted".to_owned())?;
    let space = SpaceID::new(format!("sp_{token}"));
    let initial_url = state.app.borrow().initial_url.clone();
    state
        .app
        .borrow_mut()
        .document
        .open_profile(
            &state.ui.window,
            profile,
            space.clone(),
            pane,
            item,
            name.clone(),
            Some("New tab".into()),
            Some(initial_url),
            true,
        )
        .map_err(|error| selection_error_copy(&error, &name))?;
    state.ui.space = space;
    state.ui.notice = format!("Created profile {name}");
    state.sync_browsers();
    Ok(())
}

/// Switches to a profile by selecting one of its spaces, creating the space
/// when the profile has none in this window. Never relabels the current space.
fn switch_to_profile(state: &mut State, profile_id: &EngineProfileID, tx: &mut Tx) {
    if switcher_blocked(state) {
        return;
    }
    let Ok(profiles) = state.app.borrow().document.switchable_profiles() else {
        state.ui.profile_switcher.error = Some("This workspace's profiles cannot be read.".into());
        return;
    };
    let Some(profile) = profiles
        .into_iter()
        .find(|profile| &profile.id == profile_id)
    else {
        return;
    };
    let space = state
        .app
        .borrow()
        .document
        .first_space_for_profile(&state.ui.window, &profile.id);
    if let Some(space) = space {
        let _ = select_profile_space_internal(state, space, tx, false);
    } else {
        if let Some(space) = open_space_for(state, &profile) {
            let _ = select_profile_space_internal(state, space, tx, false);
        }
    }
    close_switcher(state, tx);
    state.ui.notice = format!("Switched to {}", profile.name);
}

fn open_space_for(state: &mut State, profile: &Profile) -> Option<SpaceID> {
    let token = fresh_token().ok()?;
    let (pane, item) = next_tab_ids(state)?;
    let space = SpaceID::new(format!("sp_{token}"));
    let initial_url = state.app.borrow().initial_url.clone();
    let opened = state.app.borrow_mut().document.open_space_for_profile(
        &state.ui.window,
        &profile.id,
        space.clone(),
        pane,
        item,
        profile.name.clone(),
        Some("New tab".into()),
        Some(initial_url),
        true,
    );
    match opened {
        Ok(()) => Some(space),
        Err(error) => {
            state.ui.profile_switcher.error = Some(selection_error_copy(&error, &profile.name));
            None
        }
    }
}

fn rename_current_profile(state: &mut State) -> bool {
    let Some(profile) = current_profile(state) else {
        state.ui.profile_switcher.error = Some("The current profile is missing.".into());
        return false;
    };
    let name = state.ui.profile_switcher.rename.text.trim().to_owned();
    match state
        .app
        .borrow_mut()
        .document
        .rename_profile(&profile.id, &name)
    {
        Ok(()) => {
            state.ui.profile_switcher.error = None;
            state.ui.notice = format!("Renamed profile to {name}");
            true
        }
        Err(error) => {
            state.ui.profile_switcher.error = Some(selection_error_copy(&error, &name));
            false
        }
    }
}

/// Opens one session-only private space per window, reusing the existing one
/// exactly as the shipped behaviour does.
pub(super) fn open_private_space(state: &mut State, tx: &mut Tx) {
    if switcher_blocked(state) {
        return;
    }
    let private_space = state.app.borrow().profile_ui.private_space_id.clone();
    if let Some(space) = private_space {
        let _ = select_profile_space_internal(state, space, tx, false);
        state.ui.notice = "Private space — history and tabs are not saved".into();
        close_switcher(state, tx);
        return;
    }
    let initial_url = state.app.borrow_mut().initial_url.clone();
    let document = state.app.borrow_mut().document.clone();
    match append_fresh_private_entries(state, document, initial_url) {
        Ok(document) => {
            state.app.borrow_mut().document = document;
            let private_space = state.app.borrow().profile_ui.private_space_id.clone();
            if let Some(space) = private_space {
                let _ = select_profile_space_internal(state, space, tx, false);
                state.ui.notice = "Private space — history and tabs are not saved".into();
            }
            close_switcher(state, tx);
        }
        Err(error) => {
            state.ui.profile_switcher.error = Some(error);
        }
    }
}

fn next_tab_ids(state: &mut State) -> Option<(PaneID, SidebarItemID)> {
    if state.app.borrow_mut().next_id > 999_999_999_997 {
        return None;
    }
    let item = SidebarItemID::new(format!(
        "00000000-0000-4000-8000-{:012}",
        state.app.borrow_mut().next_id
    ));
    state.app.borrow_mut().next_id += 1;
    let pane = PaneID::new(format!(
        "00000000-0000-4000-8000-{:012}",
        state.app.borrow_mut().next_id
    ));
    state.app.borrow_mut().next_id += 1;
    Some((pane, item))
}

fn profile_error_copy(error: &ProfileError) -> String {
    match error {
        ProfileError::InvalidName(reason) => format!("A profile name is invalid: {reason}."),
        other => format!("Could not create a profile: {other}."),
    }
}

fn selection_error_copy(error: &SelectionError, name: &str) -> String {
    match error {
        SelectionError::ProfileNameTaken => {
            format!("A profile named {name} already exists.")
        }
        SelectionError::LastProfileIsNotRemovable => "The last profile cannot be deleted.".into(),
        SelectionError::AgentProfileIsNotRemovable => {
            "The agent profile cannot be deleted here.".into()
        }
        SelectionError::InvalidProfile(profile_error) => profile_error_copy(profile_error),
        other => format!("Could not update profiles: {other}."),
    }
}

/// Deletes the current person profile: its browsers are closed, its spaces,
/// tabs and archived copies leave the document, and its cache directory is
/// removed when Chromium has released the files (startup purges the rest).
fn delete_current_profile(state: &mut State, tx: &mut Tx) -> bool {
    let Some(profile) = current_profile(state) else {
        state.ui.profile_switcher.error = Some("The current profile is missing.".into());
        return false;
    };
    if profile.is_agent_profile || profile.is_incognito {
        state.ui.profile_switcher.error = Some("Only a stored profile can be deleted.".into());
        return false;
    }
    let removed_items = {
        let app = state.app.borrow();
        app.document
            .workspace()
            .windows
            .iter()
            .flat_map(|window| &window.spaces)
            .filter(|space| space.profile_id == profile.id)
            .flat_map(|space| {
                space
                    .top_apps
                    .iter()
                    .chain(&space.pinned)
                    .chain(&space.unpinned)
            })
            .map(|item| item.id.clone())
            .collect::<std::collections::BTreeSet<_>>()
    };
    let mut browsers = Vec::new();
    for item in &removed_items {
        if let Some(browser) = state.ui.browsers.remove(item) {
            state.ui.observed_titles.remove(item);
            state.ui.osr_surfaces.remove(item);
            browsers.push(browser);
        }
    }
    if !browsers.is_empty() {
        state
            .ui
            .pending_dialogs
            .retain(|request| !browsers.contains(&request.browser_id));
        if let Some(runtime) = state.engine.borrow_mut().as_mut() {
            for browser in browsers {
                let _ = runtime.close(browser);
            }
        }
    }
    let old_space = state.ui.space.clone();
    let removed_spaces = match state.app.borrow_mut().document.delete_profile(&profile.id) {
        Ok(spaces) => spaces,
        Err(error) => {
            state.ui.profile_switcher.error = Some(selection_error_copy(&error, &profile.name));
            return false;
        }
    };
    for space in &removed_spaces {
        state.app.borrow_mut().profile_ui.drafts.remove(space);
    }
    // Deleting a profile must not leave its visits in the person's log or in
    // another profile's suggestions.
    state.app.borrow_mut().history.remove_profile(&profile.id);
    state.app.borrow_mut().bookmarks.remove_profile(&profile.id);
    state.app.borrow_mut().downloads.remove_profile(&profile.id);
    let deleting_private_profile =
        state.app.borrow().profile_ui.private_profile_id.as_deref() == Some(profile.id.as_str());
    if deleting_private_profile {
        state.app.borrow_mut().profile_ui.private_profile_id = None;
        state.app.borrow_mut().profile_ui.private_space_id = None;
    }
    if removed_spaces.contains(&old_space) {
        let next = state
            .app
            .borrow_mut()
            .document
            .switchable_profiles()
            .ok()
            .and_then(|profiles| {
                profiles
                    .into_iter()
                    .find(|candidate| !candidate.is_incognito)
            });
        if let Some(next) = next {
            let space = state
                .app
                .borrow()
                .document
                .first_space_for_profile(&state.ui.window, &next.id);
            let space = space.or_else(|| open_space_for(state, &next));
            if let Some(space) = space {
                let _ = select_profile_space_internal(state, space, tx, false);
            }
        }
        // Selection re-records the departing space's draft key; it is gone.
        state.app.borrow_mut().profile_ui.drafts.remove(&old_space);
    }
    if let Ok(id) = ProfileId::new(profile.id.as_str()) {
        if let Some(runtime) = state.engine.borrow_mut().as_mut() {
            let _ = runtime.remove_profile_cache(&id);
        }
    }
    state.ui.profile_switcher.confirm_delete = None;
    close_switcher(state, tx);
    state.ui.notice = format!("Deleted profile {}", profile.name);
    state.sync_browsers();
    true
}

/// Switcher keys travel through the same global handler as every other chrome
/// surface. Escape closes; the chords match the shipped menu where one exists.
pub(super) fn key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
    if !enabled(state) || state.ui.close_flow.window_closing() {
        return false;
    }
    let composing = state.ui.profile_switcher.name.is_composing()
        || state.ui.profile_switcher.rename.is_composing();
    if composing {
        return false;
    }
    if state.ui.profile_switcher.open && event.key == Key::Escape {
        close_switcher(state, tx);
        return true;
    }
    if event.is_command('p') && event.mods.shift {
        open_switcher(state, tx);
        return true;
    }
    if event.is_command('n') && event.mods.shift {
        open_private_space(state, tx);
        return true;
    }
    false
}

pub(super) fn bar(state: &State) -> El {
    if !enabled(state) {
        return el().h(0.0);
    }
    let current = current_profile(state);
    let private_active = is_private_active(state);
    let agent_active = is_agent_active(state);
    let name = current
        .as_ref()
        .map(|profile| profile.name.clone())
        .unwrap_or_else(|| "Profile".into());
    let label = if private_active {
        "Profile · Private".to_owned()
    } else if agent_active {
        "Profile · Agent".to_owned()
    } else {
        format!("Profile · {name}")
    };
    let blocked = switcher_blocked(state);
    let trigger = ui::NavItem::new(label)
        .enabled(!blocked)
        .width(138.0)
        .build()
        .key("rust-profile-open")
        .label(format!("Profiles, currently {name}"))
        .on_press_tx(|state: &mut State, tx| {
            if state.ui.profile_switcher.open {
                close_switcher(state, tx);
            } else {
                open_switcher(state, tx);
            }
        });
    trigger
}

/// The switcher as a context surface. The CEF page is a native subview above Rune, so a popover
/// cannot paint over it; the column widens instead and the page stays visible beside it.
pub(super) fn sidebar(state: &State) -> El {
    let k = harbour::kit();
    let p = harbour::palette();
    let header = row()
        .w_full()
        .h(42.0)
        .gap(6.0)
        .center_y()
        .child(text("Profiles").font(k.ty.ui_medium).color(p.text))
        .child(el().w(0.0).grow(1.0))
        .child(
            rune_kit::IconButton::new(&icons::CLOSE)
                .variant(rune_kit::IconButtonVariant::GhostMuted)
                .control_size(rune_kit::ControlSize::Regular)
                .label("Close profiles")
                .on_press_tx(|state: &mut State, tx: &mut Tx| close_switcher(state, tx))
                .build(k)
                .key("rust-profile-close"),
        );
    col()
        .key("rust-context")
        .w(CONTEXT_WIDTH)
        .min_w(CONTEXT_WIDTH)
        .h_full()
        .padding(10.0)
        .gap(8.0)
        .fill(p.sidebar)
        .child(header)
        .child(
            text("Each profile has its own cookies, history and sign-ins. Switching changes which space is active; it does not move the tabs you already have.")
                .w_full()
                .wrap()
                .color(p.secondary),
        )
        .child(switcher_panel(state))
}

fn switcher_panel(state: &State) -> El {
    let p = harbour::palette();
    let switcher = &state.ui.profile_switcher;
    let profiles = state
        .app
        .borrow_mut()
        .document
        .switchable_profiles()
        .unwrap_or_default();
    let current = current_profile(state);
    let current_id = current.as_ref().map(|profile| profile.id.clone());
    let blocked = switcher_blocked(state);

    let rows = profiles.iter().map(|profile| {
        let is_current = Some(&profile.id) == current_id.as_ref();
        let detail = if profile.is_incognito {
            "Private — storage is not kept"
        } else {
            "Stored on this Mac"
        };
        let mut row = col()
            .key(format!("rust-profile-row-{}", profile.id.as_str()))
            .w_full()
            .gap(2.0)
            .padding(6.0)
            .radius(5.0)
            .fill(if is_current { p.selected } else { p.control })
            .child(
                text(profile.name.clone())
                    .w_full()
                    .wrap()
                    .color(if is_current { p.focus } else { p.text }),
            )
            .child(text(detail).w_full().wrap().color(p.secondary));
        if is_current {
            row = row.child(text("Current").color(p.secondary));
        } else {
            let id = profile.id.clone();
            row = row.child(
                ui::Button::new("Switch")
                    .variant(ui::ButtonVariant::Ghost)
                    .size(ui::ButtonSize::Xs)
                    .enabled(!blocked)
                    .build()
                    .w_full()
                    .key(format!("rust-profile-switch-{}", profile.id.as_str()))
                    .label(format!("Switch to {}", profile.name))
                    .on_press_tx(move |state: &mut State, tx| switch_to_profile(state, &id, tx)),
            );
        }
        row
    });

    let stored_profiles = profiles
        .iter()
        .filter(|profile| !profile.is_incognito)
        .count();
    let deletable = current
        .as_ref()
        .is_some_and(|profile| !profile.is_agent_profile && !profile.is_incognito)
        && stored_profiles > 1;
    let mut delete_block = col().key("rust-profile-delete-block").w_full().gap(4.0);
    if let Some(profile) = current.as_ref().filter(|_| deletable) {
        if switcher.confirm_delete.as_deref() == Some(profile.id.as_str()) {
            delete_block = delete_block
                .child(
                    text(format!(
                        "Delete {}? Its tabs, archived copies and saved data are removed.",
                        profile.name
                    ))
                    .w_full()
                    .wrap()
                    .color(p.error),
                )
                .child(
                    ui::Button::new("Delete profile")
                        .variant(ui::ButtonVariant::Destructive)
                        .size(ui::ButtonSize::Xs)
                        .build()
                        .w_full()
                        .key("rust-profile-delete-confirm")
                        .label(format!("Confirm deleting {}", profile.name))
                        .on_press_tx(|state: &mut State, tx| {
                            delete_current_profile(state, tx);
                        }),
                )
                .child(
                    ui::Button::new("Cancel")
                        .variant(ui::ButtonVariant::Ghost)
                        .size(ui::ButtonSize::Xs)
                        .build()
                        .w_full()
                        .key("rust-profile-delete-cancel")
                        .label("Keep this profile")
                        .on_press_tx(|state: &mut State, _tx| {
                            state.ui.profile_switcher.confirm_delete = None;
                        }),
                );
        } else {
            let id = profile.id.as_str().to_owned();
            let name = profile.name.clone();
            delete_block = delete_block.child(
                ui::Button::new("Delete this profile")
                    .variant(ui::ButtonVariant::DestructiveOutline)
                    .size(ui::ButtonSize::Xs)
                    .enabled(!blocked)
                    .build()
                    .w_full()
                    .key("rust-profile-delete")
                    .label(format!("Delete profile {name}"))
                    .on_press_tx(move |state: &mut State, _tx| {
                        state.ui.profile_switcher.confirm_delete = Some(id.clone());
                    }),
            );
        }
    }

    let create_enabled = !blocked && !switcher.name.text.trim().is_empty();
    // The list scrolls inside a bounded height so many profiles never push the
    // tab list or the create/rename controls out of the context column. A row
    // with a Switch action is name + detail + button + padding.
    let row_height = 96.0;
    let list_height = (profiles.len() as f32 * row_height).clamp(row_height, 288.0);
    let mut panel = col()
        .key("rust-profile-switcher")
        .role("region")
        .w_full()
        .gap(6.0)
        .child(
            col()
                .key("rust-profile-list")
                .w_full()
                .h(list_height)
                .gap(4.0)
                .scroll(rune::ScrollSpec {
                    stick_bottom: false,
                })
                .children(rows),
        )
        .child(text("New profile").color(p.secondary))
        .child(
            rune_kit::TextInput::new(&switcher.name)
                .label("New profile name")
                .width(None)
                .placeholder("Name")
                .on_edit(|state: &mut State| &mut state.ui.profile_switcher.name)
                .on_submit(|state: &mut State, tx: &mut Tx| {
                    create_profile(state, tx);
                })
                .on_key(key)
                .build(harbour::kit())
                .key(SWITCHER_NAME_KEY),
        )
        .child(
            ui::Button::new("Create")
                .variant(ui::ButtonVariant::Outline)
                .size(ui::ButtonSize::Xs)
                .enabled(create_enabled)
                .build()
                .w_full()
                .key("rust-profile-create")
                .label("Create profile")
                .on_press_tx(|state: &mut State, tx| {
                    create_profile(state, tx);
                }),
        )
        .child(text("Rename current profile").color(p.secondary))
        .child(
            rune_kit::TextInput::new(&switcher.rename)
                .label("Current profile name")
                .width(None)
                .placeholder("Name")
                .on_edit(|state: &mut State| &mut state.ui.profile_switcher.rename)
                .on_submit(|state: &mut State, _tx: &mut Tx| {
                    rename_current_profile(state);
                })
                .on_key(key)
                .build(harbour::kit())
                .key(SWITCHER_RENAME_KEY),
        )
        .child(
            ui::Button::new("Rename")
                .variant(ui::ButtonVariant::Outline)
                .size(ui::ButtonSize::Xs)
                .enabled(!blocked)
                .build()
                .w_full()
                .key("rust-profile-rename")
                .label("Rename profile")
                .on_press_tx(|state: &mut State, _tx| {
                    rename_current_profile(state);
                }),
        )
        .child(delete_block)
        .child(
            ui::Button::new("New private space")
                .variant(ui::ButtonVariant::Outline)
                .size(ui::ButtonSize::Xs)
                .enabled(!blocked)
                .build()
                .w_full()
                .key("rust-profile-private")
                .label("New private space")
                .on_press_tx(|state: &mut State, tx| open_private_space(state, tx)),
        );
    if let Some(error) = &switcher.error {
        panel = panel.child(text(error.clone()).w_full().wrap().color(p.error));
    }
    panel.child(
        ui::Button::new("Close")
            .variant(ui::ButtonVariant::Ghost)
            .size(ui::ButtonSize::Xs)
            .build()
            .w_full()
            .key("rust-profile-close")
            .label("Close profiles")
            .on_press_tx(|state: &mut State, tx| close_switcher(state, tx)),
    )
}

/// Profiles keep only session drafts. Workspace selection itself is persisted
/// by the existing WorkspaceFileStore owned in `persistence.rs`.
pub(super) fn poll(state: &mut State, tx: &mut Tx) -> bool {
    if !enabled(state) {
        return false;
    }
    let mut focused = false;
    if let Some(field) = state.ui.profile_switcher.deferred_focus {
        if state.ui.profile_switcher.defer_focus_once {
            state.ui.profile_switcher.defer_focus_once = false;
            tx.wake_after(Duration::from_millis(1));
            focused = true;
        } else {
            let key = match field {
                FocusField::NewName => SWITCHER_NAME_KEY,
            };
            tx.focus(key, true);
            state.ui.profile_switcher.deferred_focus = None;
            focused = true;
        }
    }
    let mut requests = state
        .ui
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
            .ui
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
            .ui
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
    let changed = state.ui.pending_response_profiles != visible_profiles;
    state.ui.pending_response_profiles = visible_profiles;
    changed || focused
}

#[cfg(test)]
mod tests_support {
    use super::*;

    pub(super) fn fresh_state() -> State {
        State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/".into(),
        )
    }

    pub(super) fn profile_names(state: &State) -> Vec<String> {
        state
            .app
            .borrow_mut()
            .document
            .switchable_profiles()
            .unwrap()
            .into_iter()
            .map(|profile| profile.name)
            .collect()
    }

    fn switch_to(state: &mut State, name: &str) {
        let profile = state
            .app
            .borrow_mut()
            .document
            .switchable_profiles()
            .unwrap()
            .into_iter()
            .find(|profile| profile.name == name)
            .unwrap();
        switch_to_profile(state, &profile.id, &mut Tx::default());
    }

    #[test]
    fn first_run_has_one_durable_person_profile() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        let document = state.app.borrow().document.clone();
        validate_product_document(&state, &document).unwrap();
        let (profile_count, space_count) = {
            let app = state.app.borrow();
            let workspace = app.document.workspace();
            (workspace.profiles.len(), workspace.windows[0].spaces.len())
        };
        assert_eq!(profile_count, 1);
        assert_eq!(space_count, 1);
        assert_eq!(profile_names(&state), vec![DEFAULT_PROFILE_NAME.to_owned()]);
        let profile = state
            .app
            .borrow_mut()
            .document
            .profiles()
            .unwrap()
            .remove(0);
        assert!(profile.storage_id.starts_with("st-"));
        assert_eq!(
            spec_for_space(&state, &state.ui.space).unwrap().id.as_str(),
            profile.id.as_str()
        );
    }

    #[test]
    fn product_validation_accepts_multiple_normal_windows_only() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        let mut document = state.app.borrow().document.clone();
        let profile = document.profiles().unwrap()[0].id.clone();
        document
            .open_window(
                WindowID::new("00000000-0000-4000-8000-000000007001"),
                SpaceID::new("00000000-0000-4000-8000-000000007002"),
                profile,
                PaneID::new("00000000-0000-4000-8000-000000007003"),
                SidebarItemID::new("00000000-0000-4000-8000-000000007004"),
                "Second",
                None,
            )
            .unwrap();
        validate_product_document(&state, &document).unwrap();

        let mut empty = document.to_value().unwrap();
        empty["document"]["windows"] = serde_json::json!([]);
        let empty = WorkspaceDocument::from_value(empty).unwrap();
        assert!(validate_product_document(&state, &empty).is_err());

        let mut non_normal = document.to_value().unwrap();
        non_normal["document"]["windows"][1]["mode"] = serde_json::json!("incognito");
        let non_normal = WorkspaceDocument::from_value(non_normal).unwrap();
        assert!(validate_product_document(&state, &non_normal).is_err());
    }

    #[test]
    fn restoring_session_spaces_uses_the_saved_primary_window_id() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        state.app.borrow_mut().profile_ui.agent_enabled = true;
        state.app.borrow_mut().profile_ui.private_preview = true;
        let primary = WindowID::new("00000000-0000-4000-8000-000000007101");
        let mut value = state.app.borrow().document.to_value().unwrap();
        value["document"]["windows"][0]["id"]["rawValue"] = serde_json::json!(primary.as_str());
        let saved = WorkspaceDocument::from_value(value).unwrap();
        state.ui.window = primary.clone();

        let restored = restore_product_document(&mut state, saved).unwrap();
        let window = restored.workspace().window(&primary).unwrap();
        assert!(window.space(&agent_space_id(&state).unwrap()).is_some());
        assert!(
            window
                .space(
                    state
                        .app
                        .borrow()
                        .profile_ui
                        .private_space_id
                        .as_ref()
                        .unwrap()
                )
                .is_some()
        );
    }

    #[test]
    fn product_topology_keeps_person_private_and_agent_profiles_separate() {
        let mut state = fresh_state();
        configure_product(&mut state, true, true).unwrap();
        let document = state.app.borrow().document.clone();
        validate_product_document(&state, &document).unwrap();
        let profiles = state.app.borrow_mut().document.profiles().unwrap();
        assert_eq!(profiles.len(), 3);
        assert_eq!(
            profiles
                .iter()
                .filter(|profile| profile.is_incognito)
                .count(),
            1
        );
        assert_eq!(
            profiles
                .iter()
                .filter(|profile| profile.is_agent_profile)
                .count(),
            1
        );
        let agent_spec = spec_for_space(&state, &agent_space_id(&state).unwrap()).unwrap();
        assert_eq!(agent_spec.storage, ProfileStorage::Persistent);
        let private_space = state
            .app
            .borrow()
            .profile_ui
            .private_space_id
            .clone()
            .unwrap();
        assert_eq!(
            spec_for_space(&state, &private_space).unwrap().storage,
            ProfileStorage::InMemory
        );
        // The agent profile is never offered as a person profile.
        assert!(
            state
                .app
                .borrow_mut()
                .document
                .switchable_profiles()
                .unwrap()
                .iter()
                .all(|profile| !profile.is_agent_profile)
        );
    }

    #[test]
    fn creating_a_profile_adds_a_space_and_selects_it() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        open_switcher(&mut state, &mut Tx::default());
        state.ui.profile_switcher.name.replace_text("  Work  ");
        assert!(create_profile(&mut state, &mut Tx::default()));
        assert_eq!(
            profile_names(&state),
            vec![DEFAULT_PROFILE_NAME.to_owned(), "Work".to_owned()]
        );
        let current = current_profile(&state).unwrap();
        assert_eq!(current.name, "Work");
        assert!(current.storage_id.starts_with("st-"));
        let profile_space = state
            .app
            .borrow_mut()
            .document
            .first_space_for_profile(&state.ui.window, &current.id)
            .unwrap();
        assert_eq!(state.ui.space, profile_space);
        assert_eq!(
            state
                .app
                .borrow_mut()
                .document
                .tabs(&state.ui.window, &profile_space)
                .unwrap()
                .len(),
            1
        );
        assert!(!state.ui.profile_switcher.open);
    }

    #[test]
    fn a_duplicate_name_is_refused_with_the_shipped_copy() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        open_switcher(&mut state, &mut Tx::default());
        state.ui.profile_switcher.name.replace_text("personal");
        assert!(!create_profile(&mut state, &mut Tx::default()));
        assert_eq!(
            state.ui.profile_switcher.error.as_deref(),
            Some("A profile named personal already exists.")
        );
        assert_eq!(profile_names(&state).len(), 1);
    }

    #[test]
    fn an_empty_name_is_refused_with_the_shipped_copy() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        open_switcher(&mut state, &mut Tx::default());
        state.ui.profile_switcher.name.replace_text("   ");
        assert!(!create_profile(&mut state, &mut Tx::default()));
        assert_eq!(
            state.ui.profile_switcher.error.as_deref(),
            Some("A profile needs a name.")
        );
    }

    #[test]
    fn switching_keeps_drafts_and_never_relabels_the_source_space() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        open_switcher(&mut state, &mut Tx::default());
        state.ui.profile_switcher.name.replace_text("Work");
        assert!(create_profile(&mut state, &mut Tx::default()));
        state.ui.draft.replace_text("work draft");
        let work_space = state.ui.space.clone();
        switch_to(&mut state, DEFAULT_PROFILE_NAME);
        assert_eq!(state.ui.draft.text, "");
        assert_ne!(state.ui.space, work_space);
        switch_to(&mut state, "Work");
        assert_eq!(state.ui.draft.text, "work draft");
        let app = state.app.borrow();
        let workspace = app.document.workspace();
        let personal = workspace
            .windows
            .iter()
            .flat_map(|window| &window.spaces)
            .find(|space| space.title == DEFAULT_SPACE_TITLE)
            .unwrap();
        assert_eq!(personal.profile_id.as_str(), {
            workspace
                .profiles
                .iter()
                .filter_map(|value| Profile::from_value(value).ok())
                .find(|profile| profile.name == DEFAULT_PROFILE_NAME)
                .unwrap()
                .id
                .as_str()
                .to_owned()
        });
    }

    #[test]
    fn switching_creates_a_space_when_the_profile_has_none() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        // Drop the only space by removing it from the window directly, which is
        // the state a person reaches by closing a profile's last space.
        let mut value = state.app.borrow_mut().document.to_value().unwrap();
        value["document"]["windows"][0]["spaces"] = json!([]);
        value["document"]["windows"][0]["activeSpaceID"] = serde_json::Value::Null;
        state.app.borrow_mut().document = WorkspaceDocument::from_value(value).unwrap();

        switch_to(&mut state, DEFAULT_PROFILE_NAME);
        let profile = state
            .app
            .borrow_mut()
            .document
            .profiles()
            .unwrap()
            .remove(0);
        let space = state
            .app
            .borrow()
            .document
            .first_space_for_profile(&state.ui.window, &profile.id)
            .unwrap();
        assert_eq!(state.ui.space, space);
        assert_eq!(
            state
                .app
                .borrow()
                .document
                .tabs(&state.ui.window, &space)
                .unwrap()
                .len(),
            1
        );
    }

    #[test]
    fn renaming_changes_the_profile_and_matching_space_title_only() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        open_switcher(&mut state, &mut Tx::default());
        state.ui.profile_switcher.rename.replace_text(" Home ");
        assert!(rename_current_profile(&mut state));
        let profile = state
            .app
            .borrow_mut()
            .document
            .profiles()
            .unwrap()
            .remove(0);
        assert_eq!(profile.name, "Home");
        assert!(profile.storage_id.starts_with("st-"));
        let app = state.app.borrow();
        let space = app
            .document
            .workspace()
            .window(&state.ui.window)
            .unwrap()
            .space(&state.ui.space)
            .unwrap();
        assert_eq!(space.title, "Home");
    }

    #[test]
    fn a_private_space_is_reused_and_is_session_only() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        open_private_space(&mut state, &mut Tx::default());
        let first = state
            .app
            .borrow_mut()
            .profile_ui
            .private_space_id
            .clone()
            .unwrap();
        assert_eq!(state.ui.space, first);
        assert!(is_private_active(&state));
        open_private_space(&mut state, &mut Tx::default());
        assert_eq!(
            state
                .app
                .borrow_mut()
                .profile_ui
                .private_space_id
                .as_ref()
                .unwrap(),
            &first
        );
        let profiles = state.app.borrow_mut().document.profiles().unwrap();
        assert_eq!(
            profiles
                .iter()
                .filter(|profile| profile.is_incognito && !profile.is_agent_profile)
                .count(),
            1
        );
    }

    #[test]
    fn a_restored_private_space_is_fresh_memory_only_identity() {
        let mut state = fresh_state();
        configure_product(&mut state, true, false).unwrap();
        let original_private = state
            .app
            .borrow_mut()
            .profile_ui
            .private_profile_id
            .clone()
            .unwrap();
        let original_space = state
            .app
            .borrow_mut()
            .profile_ui
            .private_space_id
            .clone()
            .unwrap();

        // What the store writes is the person-only projection.
        let stored = WorkspaceDocument::from_value({
            let mut value = state.app.borrow_mut().document.to_value().unwrap();
            value["document"]["profiles"]
                .as_array_mut()
                .unwrap()
                .retain(|profile| profile["isIncognito"] != json!(true));
            value["document"]["windows"][0]["spaces"]
                .as_array_mut()
                .unwrap()
                .retain(|space| space["title"] != json!(PRIVATE_SPACE_TITLE));
            value["document"]["windows"][0]["activeSpaceID"] =
                json!({"rawValue": DEFAULT_SPACE_ID});
            value
        })
        .unwrap();
        validate_product_persisted_document(&stored).unwrap();

        let mut startup = fresh_state();
        configure_product(&mut startup, true, false).unwrap();
        let restored = restore_product_document(&mut startup, stored).unwrap();
        startup.app.borrow_mut().document = restored;
        let fresh = startup
            .app
            .borrow_mut()
            .profile_ui
            .private_space_id
            .clone()
            .unwrap();
        assert_ne!(fresh, original_space);
        assert_ne!(
            startup
                .app
                .borrow_mut()
                .profile_ui
                .private_profile_id
                .clone()
                .unwrap(),
            original_private
        );
        assert_eq!(
            startup
                .app
                .borrow_mut()
                .document
                .tabs(&startup.ui.window, &fresh)
                .unwrap()[0]
                .url
                .as_deref(),
            Some("about:blank")
        );
    }

    #[test]
    fn a_saved_workspace_with_duplicate_storage_is_refused() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        let mut value = state.app.borrow_mut().document.to_value().unwrap();
        let mut profile = value["document"]["profiles"][0].clone();
        profile["id"] = json!({"rawValue": "pf_second"});
        profile["name"] = json!("Second");
        value["document"]["profiles"]
            .as_array_mut()
            .unwrap()
            .push(profile);
        let document = WorkspaceDocument::from_value(value).unwrap();
        assert!(validate_product_persisted_document(&document).is_err());
    }

    #[test]
    fn profile_binding_follows_the_selected_space_and_item() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        open_switcher(&mut state, &mut Tx::default());
        state.ui.profile_switcher.name.replace_text("Work");
        assert!(create_profile(&mut state, &mut Tx::default()));
        let work = state.ui.space.clone();
        let work_spec = spec_for_space(&state, &work).unwrap();
        assert_eq!(work_spec.storage, ProfileStorage::Persistent);
        let item = state
            .app
            .borrow_mut()
            .document
            .tabs(&state.ui.window, &work)
            .unwrap()[0]
            .id
            .clone();
        assert_eq!(spec_for_item(&state, &item).unwrap(), work_spec);

        switch_to(&mut state, DEFAULT_PROFILE_NAME);
        assert_ne!(spec_for_space(&state, &state.ui.space).unwrap(), work_spec);
    }

    #[test]
    fn privacy_flags_drive_the_engine_context_kind() {
        let state = fresh_state();
        let item = state.active_id().unwrap();
        assert_eq!(
            spec_for_item(&state, &item).unwrap().storage,
            ProfileStorage::Persistent
        );

        let mut value = state.app.borrow_mut().document.to_value().unwrap();
        value["document"]["profiles"][0]["isIncognito"] = json!(true);
        state.app.borrow_mut().document = WorkspaceDocument::from_value(value).unwrap();
        assert_eq!(
            spec_for_item(&state, &item).unwrap().storage,
            ProfileStorage::InMemory
        );

        let mut malformed = state.app.borrow_mut().document.to_value().unwrap();
        malformed["document"]["profiles"][0]
            .as_object_mut()
            .unwrap()
            .remove("isIncognito");
        state.app.borrow_mut().document = WorkspaceDocument::from_value(malformed).unwrap();
        assert!(spec_for_item(&state, &item).is_err());
    }

    #[test]
    fn escape_closes_the_switcher_before_the_page_sees_it() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        let mut tx = Tx::default();
        open_switcher(&mut state, &mut tx);
        assert!(state.ui.profile_switcher.open);
        let escape = KeyEvent {
            key: Key::Escape,
            mods: Default::default(),
        };
        assert!(key(&mut state, &escape, &mut tx));
        assert!(!state.ui.profile_switcher.open);
    }
}

#[cfg(test)]
mod delete_tests {
    use super::tests_support::*;
    use super::*;

    #[test]
    fn deleting_the_second_profile_moves_selection_to_the_first() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        let mut tx = Tx::default();
        add_profile(&mut state, "Work", &mut tx).unwrap();
        let work_space = state.ui.space.clone();
        state.ui.draft.replace_text("work draft");
        state.ui.profile_switcher.confirm_delete =
            Some(current_profile(&state).unwrap().id.as_str().to_owned());

        assert!(delete_current_profile(&mut state, &mut tx));
        let (profile_count, profile_name, work_space_exists) = {
            let app = state.app.borrow();
            let workspace = app.document.workspace();
            (
                workspace.profiles.len(),
                workspace.profiles[0]["name"].clone(),
                workspace.windows[0].space(&work_space).is_some(),
            )
        };
        assert_eq!(profile_count, 1);
        assert_eq!(profile_name, "Personal");
        assert!(!work_space_exists);
        assert_eq!(state.ui.space.as_str(), DEFAULT_SPACE_ID);
        assert!(
            !state
                .app
                .borrow_mut()
                .profile_ui
                .drafts
                .contains_key(&work_space)
        );
        assert!(state.ui.profile_switcher.confirm_delete.is_none());
        assert!(state.ui.notice.contains("Deleted profile Work"));
    }

    #[test]
    fn the_last_profile_is_refused_with_the_shipped_copy() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        state.ui.profile_switcher.confirm_delete =
            Some(current_profile(&state).unwrap().id.as_str().to_owned());
        assert!(!delete_current_profile(&mut state, &mut Tx::default()));
        assert_eq!(
            state.ui.profile_switcher.error.as_deref(),
            Some("The last profile cannot be deleted.")
        );
        assert_eq!(
            state.app.borrow_mut().document.workspace().profiles.len(),
            1
        );
    }

    #[test]
    fn a_private_profile_is_not_deleted_through_the_switcher() {
        let mut state = fresh_state();
        configure(&mut state).unwrap();
        open_private_space(&mut state, &mut Tx::default());
        assert!(!delete_current_profile(&mut state, &mut Tx::default()));
        assert_eq!(
            state.ui.profile_switcher.error.as_deref(),
            Some("Only a stored profile can be deleted.")
        );
        assert!(is_private_active(&state));
    }
}
