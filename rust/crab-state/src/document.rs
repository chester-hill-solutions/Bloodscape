use crate::model::{
    ContentPane, EngineProfileID, ItemKind, PaneArrangement, PaneID, PaneWidthMode, SidebarItem,
    SidebarItemContent, SidebarItemID, Space, SpaceID, SpaceTheme, Window, WindowID, WindowMode,
    Workspace,
};
use crate::profile::{self, Profile, ProfileError};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

pub const WORKSPACE_SCHEMA_VERSION: i64 = 7;

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum SelectionError {
    UnsupportedSchemaVersion(i64),
    InvalidDocument(String),
    UnknownWindow,
    UnknownSpace,
    SpaceBelongsToAnotherWindow,
    SpaceIsNotActive,
    UnknownItem,
    ItemBelongsToAnotherWindow,
    ItemIsNotInCurrentSpace,
    NoPaneAvailable,
    ItemIsNotOpen,
    DuplicateID,
    ItemIsNotTab,
    ItemIsInFolder,
    ItemIsNotInFolder,
    ItemAlreadyInFolder,
    FolderIsNotTab,
    UnknownFolder,
    DuplicateFolderID,
    FolderTierMismatch,
    EmptySpaceTitle,
    EmptyFolderTitle,
    SpaceWouldBeEmpty,
    TabBelongsToAnotherProfile,
    TopAppIsUnsupported,
    UnknownProfile,
    DuplicateProfileIdentity,
    DuplicateProfileStorage,
    ProfileNameTaken,
    AgentProfileIsNotRemovable,
    LastProfileIsNotRemovable,
    InvalidProfile(ProfileError),
    EmptyArchive,
}

impl std::fmt::Display for SelectionError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::UnsupportedSchemaVersion(version) => {
                write!(f, "workspace schema version {version} is unsupported")
            }
            Self::InvalidDocument(message) => write!(f, "invalid workspace document: {message}"),
            Self::UnknownWindow => f.write_str("window does not exist"),
            Self::UnknownSpace => f.write_str("space does not exist"),
            Self::SpaceBelongsToAnotherWindow => f.write_str("space belongs to a different window"),
            Self::SpaceIsNotActive => f.write_str("item selection is limited to the active space"),
            Self::UnknownItem => f.write_str("sidebar item does not exist"),
            Self::ItemBelongsToAnotherWindow => {
                f.write_str("sidebar item belongs to a different window")
            }
            Self::ItemIsNotInCurrentSpace => f.write_str("sidebar item is not in the active space"),
            Self::NoPaneAvailable => f.write_str("active space has no pane to select into"),
            Self::ItemIsNotOpen => f.write_str("sidebar item is not open in a pane"),
            Self::DuplicateID => f.write_str("stable ID is already in use"),
            Self::ItemIsNotTab => f.write_str("sidebar item is not a tab"),
            Self::ItemIsInFolder => {
                f.write_str("tabs inside folders are not supported by this operation")
            }
            Self::ItemIsNotInFolder => f.write_str("tab is not inside that folder"),
            Self::ItemAlreadyInFolder => f.write_str("tab is already inside a folder"),
            Self::FolderIsNotTab => f.write_str("sidebar folder is not a tab"),
            Self::UnknownFolder => f.write_str("sidebar folder does not exist"),
            Self::DuplicateFolderID => f.write_str("folder ID is already in use"),
            Self::FolderTierMismatch => {
                f.write_str("folder and tab are in different sidebar tiers")
            }
            Self::EmptySpaceTitle => f.write_str("space title cannot be blank"),
            Self::EmptyFolderTitle => f.write_str("folder title cannot be blank"),
            Self::SpaceWouldBeEmpty => f.write_str("the last tab cannot leave its space"),
            Self::TabBelongsToAnotherProfile => {
                f.write_str("tabs cannot move between profiles in this operation")
            }
            Self::TopAppIsUnsupported => {
                f.write_str("top-app items are not supported by this operation")
            }
            Self::UnknownProfile => f.write_str("profile does not exist"),
            Self::DuplicateProfileIdentity => f.write_str("profile identity is already in use"),
            Self::DuplicateProfileStorage => {
                f.write_str("profile storage identity is already in use")
            }
            Self::ProfileNameTaken => f.write_str("a profile with that name already exists"),
            Self::AgentProfileIsNotRemovable => {
                f.write_str("the dedicated agent profile cannot be removed here")
            }
            Self::LastProfileIsNotRemovable => {
                f.write_str("the last person profile cannot be removed")
            }
            Self::InvalidProfile(error) => write!(f, "invalid profile: {error}"),
            Self::EmptyArchive => f.write_str("archive has no restorable tabs"),
        }
    }
}

impl std::error::Error for SelectionError {}

/// Shared error type for workspace state reducers.
pub type StateError = SelectionError;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum CloseWindowOutcome {
    Closed,
    LastWindow,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
struct WorkspaceEnvelope {
    #[serde(rename = "schemaVersion")]
    schema_version: i64,
    document: Workspace,
    #[serde(flatten)]
    extra: Map<String, Value>,
}

/// One in-memory owner for the supported v7 envelope. It performs no file I/O.
///
/// Fields not modeled yet remain in flattened `serde_json::Value` data at
/// workspace/profile, archive/work-item, folder, pane-layout, and item-content
/// boundaries. Selection mutates only typed active-space/pane/item fields.
#[derive(Clone, Debug, PartialEq)]
pub struct WorkspaceDocument {
    envelope: WorkspaceEnvelope,
}

impl WorkspaceDocument {
    /// Creates a disposable v7 browsing document with one profile, window,
    /// space, sidebar tab, and pane. IDs are supplied by the caller so the
    /// application can own its stable-ID policy without a second tab store.
    pub fn bootstrap_single_tab(
        profile_id: EngineProfileID,
        profile_name: impl Into<String>,
        profile_storage_id: impl Into<String>,
        window_id: WindowID,
        space_id: SpaceID,
        pane_id: PaneID,
        item_id: SidebarItemID,
        title: impl Into<String>,
        url: Option<String>,
    ) -> Self {
        let mut profile = serde_json::Map::new();
        profile.insert(
            "id".into(),
            serde_json::json!({"rawValue": profile_id.as_str()}),
        );
        profile.insert("storageID".into(), Value::String(profile_storage_id.into()));
        profile.insert("name".into(), Value::String(profile_name.into()));
        profile.insert("isIncognito".into(), Value::Bool(false));
        profile.insert("isAgentProfile".into(), Value::Bool(false));

        let item = make_tab_item(item_id.clone(), Some(title.into()), url);
        let space = Space {
            id: space_id.clone(),
            title: "Personal".into(),
            profile_id,
            theme: SpaceTheme::default(),
            top_apps: vec![],
            pinned: vec![],
            unpinned: vec![item],
            folders: vec![],
            content: vec![ContentPane {
                id: pane_id.clone(),
                item_id,
                width_mode: PaneWidthMode::Contain,
                custom_width: None,
                share: None,
                extra: Map::new(),
            }],
            active_pane_id: Some(pane_id),
            arrangement: PaneArrangement::Row,
            pane_layout: None,
            extra: Map::new(),
        };
        let window = Window {
            id: window_id,
            mode: WindowMode::Normal,
            spaces: vec![space],
            active_space_id: Some(space_id),
            extra: Map::new(),
        };
        Self {
            envelope: WorkspaceEnvelope {
                schema_version: WORKSPACE_SCHEMA_VERSION,
                document: Workspace {
                    profiles: vec![Value::Object(profile)],
                    windows: vec![window],
                    archive: vec![],
                    work_items: vec![],
                    retained_agent_tab_ids: Default::default(),
                    extra: Map::new(),
                },
                extra: Map::new(),
            },
        }
    }

    /// Opens a normal window with one active space, tab, and pane.
    ///
    /// All identities are checked before the workspace is changed, so a refusal
    /// leaves the document untouched.
    #[allow(clippy::too_many_arguments)]
    pub fn open_window(
        &mut self,
        window_id: WindowID,
        space_id: SpaceID,
        profile_id: EngineProfileID,
        pane_id: PaneID,
        item_id: SidebarItemID,
        title: &str,
        url: Option<String>,
    ) -> Result<(), StateError> {
        if self
            .envelope
            .document
            .windows
            .iter()
            .any(|window| window.id == window_id)
        {
            return Err(SelectionError::DuplicateID);
        }
        if !self
            .profiles()
            .map_err(SelectionError::InvalidProfile)?
            .iter()
            .any(|profile| profile.id == profile_id)
        {
            return Err(SelectionError::UnknownProfile);
        }

        let new_ids = [
            window_id.as_str(),
            space_id.as_str(),
            pane_id.as_str(),
            item_id.as_str(),
        ];
        if new_ids
            .iter()
            .enumerate()
            .any(|(index, id)| new_ids[index + 1..].iter().any(|other| id == other))
            || self.stable_id_is_in_use(space_id.as_str())
            || self.stable_id_is_in_use(pane_id.as_str())
            || self.stable_id_is_in_use(item_id.as_str())
        {
            return Err(SelectionError::DuplicateID);
        }

        let item = make_tab_item(item_id.clone(), Some(title.to_owned()), url);
        let space = Space {
            id: space_id.clone(),
            title: "Personal".into(),
            profile_id,
            theme: SpaceTheme::default(),
            top_apps: vec![],
            pinned: vec![],
            unpinned: vec![item],
            folders: vec![],
            content: vec![ContentPane {
                id: pane_id.clone(),
                item_id,
                width_mode: PaneWidthMode::Contain,
                custom_width: None,
                share: None,
                extra: Map::new(),
            }],
            active_pane_id: Some(pane_id),
            arrangement: PaneArrangement::Row,
            pane_layout: None,
            extra: Map::new(),
        };
        self.envelope.document.windows.push(Window {
            id: window_id,
            mode: WindowMode::Normal,
            spaces: vec![space],
            active_space_id: Some(space_id),
            extra: Map::new(),
        });
        Ok(())
    }

    /// Closes a window unless it is the last one in the workspace.
    pub fn close_window(&mut self, window_id: &WindowID) -> Result<CloseWindowOutcome, StateError> {
        let Some(index) = self
            .envelope
            .document
            .windows
            .iter()
            .position(|window| &window.id == window_id)
        else {
            return Err(SelectionError::UnknownWindow);
        };
        if self.envelope.document.windows.len() == 1 {
            return Ok(CloseWindowOutcome::LastWindow);
        }
        self.envelope.document.windows.remove(index);
        Ok(CloseWindowOutcome::Closed)
    }

    pub fn from_json(input: &str) -> Result<Self, SelectionError> {
        let value: Value = serde_json::from_str(input)
            .map_err(|error| SelectionError::InvalidDocument(error.to_string()))?;
        Self::from_value(value)
    }

    pub fn from_value(value: Value) -> Result<Self, SelectionError> {
        let version = value
            .as_object()
            .and_then(|object| object.get("schemaVersion"))
            .and_then(Value::as_i64)
            .ok_or_else(|| {
                SelectionError::InvalidDocument("schemaVersion is missing or not an integer".into())
            })?;
        if version != WORKSPACE_SCHEMA_VERSION {
            return Err(SelectionError::UnsupportedSchemaVersion(version));
        }
        let mut envelope: WorkspaceEnvelope = serde_json::from_value(value)
            .map_err(|error| SelectionError::InvalidDocument(error.to_string()))?;

        // These are the current Swift decoders' defaults for absent optional
        // selections. Canonical v7 saves include them after a model is loaded.
        for window in &mut envelope.document.windows {
            if window.active_space_id.is_none() {
                window.active_space_id = window.spaces.first().map(|space| space.id.clone());
            }
            for space in &mut window.spaces {
                if space.active_pane_id.is_none() {
                    space.active_pane_id = space.content.first().map(|pane| pane.id.clone());
                }
                // A stored tree is the person's arrangement, so the pane list
                // follows it. A tree that no longer matches the panes is left
                // alone: `effective_pane_layout` repairs it when read.
                if let Some(layout) = space
                    .pane_layout
                    .as_ref()
                    .filter(|layout| layout.is_valid())
                {
                    let ordered: Vec<PaneID> = layout.pane_ids().into_iter().cloned().collect();
                    let current: Vec<PaneID> =
                        space.content.iter().map(|pane| pane.id.clone()).collect();
                    if ordered.len() == current.len() {
                        let mut by_id: std::collections::BTreeMap<PaneID, ContentPane> = space
                            .content
                            .drain(..)
                            .map(|pane| (pane.id.clone(), pane))
                            .collect();
                        if ordered.iter().all(|id| by_id.contains_key(id)) {
                            space.content = ordered
                                .into_iter()
                                .filter_map(|id| by_id.remove(&id))
                                .collect();
                        } else {
                            space.content = by_id.into_values().collect();
                        }
                    }
                }
            }
        }
        Ok(Self { envelope })
    }

    pub fn workspace(&self) -> &Workspace {
        &self.envelope.document
    }

    pub fn to_value(&self) -> Result<Value, SelectionError> {
        serde_json::to_value(&self.envelope)
            .map_err(|error| SelectionError::InvalidDocument(error.to_string()))
    }

    pub fn to_json(&self) -> Result<String, SelectionError> {
        serde_json::to_string_pretty(&self.envelope)
            .map_err(|error| SelectionError::InvalidDocument(error.to_string()))
    }

    /// Opens a Swift-shaped tab: a sidebar item and its pane are added together.
    /// `activate=false` still creates a pane but leaves active-pane selection alone.
    pub fn open_tab(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        pane_id: PaneID,
        item_id: SidebarItemID,
        title: Option<String>,
        url: Option<String>,
        activate: bool,
    ) -> Result<(), SelectionError> {
        let Some(window_index) = self
            .envelope
            .document
            .windows
            .iter()
            .position(|w| &w.id == window_id)
        else {
            return Err(SelectionError::UnknownWindow);
        };
        let Some(space_index) = self.envelope.document.windows[window_index]
            .spaces
            .iter()
            .position(|s| &s.id == space_id)
        else {
            return if self
                .envelope
                .document
                .windows
                .iter()
                .any(|w| w.space(space_id).is_some())
            {
                Err(SelectionError::SpaceBelongsToAnotherWindow)
            } else {
                Err(SelectionError::UnknownSpace)
            };
        };
        if self.envelope.document.item_location(&item_id).is_some()
            || self
                .envelope
                .document
                .retained_agent_tab_ids
                .contains(&item_id)
            || self.envelope.document.archive.iter().any(|entry| {
                entry
                    .get("id")
                    .and_then(|id| id.get("rawValue"))
                    .and_then(Value::as_str)
                    == Some(item_id.as_str())
            })
            || self
                .envelope
                .document
                .windows
                .iter()
                .flat_map(|w| &w.spaces)
                .flat_map(|s| &s.content)
                .any(|p| p.id == pane_id)
        {
            return Err(SelectionError::DuplicateID);
        }
        let space = &mut self.envelope.document.windows[window_index].spaces[space_index];
        space
            .unpinned
            .push(make_tab_item(item_id.clone(), title, url));
        space.content.push(ContentPane {
            id: pane_id.clone(),
            item_id,
            width_mode: PaneWidthMode::Contain,
            custom_width: None,
            share: None,
            extra: Map::new(),
        });
        if activate {
            space.active_pane_id = Some(pane_id);
        }
        Ok(())
    }

    /// Split `source` and open a new tab in the pane beside it.
    ///
    /// Placement only: the pane list, item and browser identities keep their
    /// meaning, and the new pane joins the stored tree as a sibling of `source`.
    #[allow(clippy::too_many_arguments)]
    pub fn split_pane(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        source: &PaneID,
        pane_id: PaneID,
        item_id: SidebarItemID,
        title: Option<String>,
        url: Option<String>,
        arrangement: PaneArrangement,
        leading: bool,
    ) -> Result<(), SelectionError> {
        let base = self
            .envelope
            .document
            .windows
            .iter()
            .find(|window| &window.id == window_id)
            .and_then(|window| window.space(space_id))
            .and_then(|space| space.effective_pane_layout())
            .ok_or(SelectionError::NoPaneAvailable)?;
        let layout = base
            .inserting(source, pane_id.clone(), arrangement, leading)
            .ok_or(SelectionError::NoPaneAvailable)?;
        self.open_tab(window_id, space_id, pane_id, item_id, title, url, true)?;
        if let Some(space) = self
            .envelope
            .document
            .windows
            .iter_mut()
            .find(|w| &w.id == window_id)
            .and_then(|window| window.spaces.iter_mut().find(|s| &s.id == space_id))
        {
            space.pane_layout = Some(layout);
        }
        Ok(())
    }

    /// Set one split's fraction after a divider drag.
    pub fn resize_pane_split(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        split_id: &str,
        fraction: f64,
    ) -> Result<(), SelectionError> {
        let layout = self
            .envelope
            .document
            .windows
            .iter()
            .find(|window| &window.id == window_id)
            .and_then(|window| window.space(space_id))
            .and_then(|space| space.effective_pane_layout())
            .ok_or(SelectionError::NoPaneAvailable)?;
        let resized = layout
            .resizing(split_id, fraction)
            .ok_or(SelectionError::NoPaneAvailable)?;
        if let Some(space) = self
            .envelope
            .document
            .windows
            .iter_mut()
            .find(|window| &window.id == window_id)
            .and_then(|window| window.spaces.iter_mut().find(|space| &space.id == space_id))
        {
            space.pane_layout = Some(resized);
        }
        Ok(())
    }

    /// Move a tab's pane beside another tab's pane.
    pub fn move_pane_beside(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        source: &SidebarItemID,
        target: &SidebarItemID,
        position: crate::pane::PaneDropPosition,
    ) -> Result<(), SelectionError> {
        let space = self
            .envelope
            .document
            .windows
            .iter()
            .find(|window| &window.id == window_id)
            .and_then(|window| window.space(space_id))
            .ok_or(SelectionError::UnknownSpace)?;
        let pane_for = |item: &SidebarItemID| {
            space
                .content
                .iter()
                .find(|pane| &pane.item_id == item)
                .map(|pane| pane.id.clone())
        };
        let source_pane = pane_for(source).ok_or(SelectionError::ItemIsNotOpen)?;
        let target_pane = pane_for(target).ok_or(SelectionError::ItemIsNotOpen)?;
        let layout = space
            .effective_pane_layout()
            .ok_or(SelectionError::NoPaneAvailable)?;
        let moved = layout
            .moving(&source_pane, &target_pane, position)
            .ok_or(SelectionError::NoPaneAvailable)?;
        if let Some(space) = self
            .envelope
            .document
            .windows
            .iter_mut()
            .find(|window| &window.id == window_id)
            .and_then(|window| window.spaces.iter_mut().find(|space| &space.id == space_id))
        {
            space.pane_layout = Some(moved);
        }
        Ok(())
    }

    /// Swap a tab's pane with its neighbour `delta` positions away.
    ///
    /// This is the menu/keyboard form of a placement drag: the two panes exchange
    /// positions and nothing else about the layout changes.
    pub fn move_pane_by(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        item: &SidebarItemID,
        delta: isize,
    ) -> Result<(), SelectionError> {
        let space = self
            .envelope
            .document
            .windows
            .iter()
            .find(|window| &window.id == window_id)
            .and_then(|window| window.space(space_id))
            .ok_or(SelectionError::UnknownSpace)?;
        let source = space
            .content
            .iter()
            .find(|pane| &pane.item_id == item)
            .map(|pane| pane.id.clone())
            .ok_or(SelectionError::ItemIsNotOpen)?;
        let layout = space
            .effective_pane_layout()
            .ok_or(SelectionError::NoPaneAvailable)?;
        let target = layout
            .adjacent(&source, delta)
            .ok_or(SelectionError::NoPaneAvailable)?;
        let moved = layout
            .moving(&source, &target, crate::pane::PaneDropPosition::Center)
            .ok_or(SelectionError::NoPaneAvailable)?;
        if let Some(space) = self
            .envelope
            .document
            .windows
            .iter_mut()
            .find(|window| &window.id == window_id)
            .and_then(|window| window.spaces.iter_mut().find(|space| &space.id == space_id))
        {
            space.pane_layout = Some(moved);
        }
        Ok(())
    }

    /// Give every pane in the space an equal share, keeping the layout.
    pub fn equalize_panes(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
    ) -> Result<(), SelectionError> {
        let layout = self
            .envelope
            .document
            .windows
            .iter()
            .find(|window| &window.id == window_id)
            .and_then(|window| window.space(space_id))
            .and_then(|space| space.effective_pane_layout())
            .ok_or(SelectionError::NoPaneAvailable)?;
        let even = layout.equalized().ok_or(SelectionError::NoPaneAvailable)?;
        if let Some(space) = self
            .envelope
            .document
            .windows
            .iter_mut()
            .find(|window| &window.id == window_id)
            .and_then(|window| window.spaces.iter_mut().find(|space| &space.id == space_id))
        {
            space.pane_layout = Some(even);
        }
        Ok(())
    }

    /// Rotate the group that directly contains `pane` onto the other axis.
    pub fn toggle_pane_orientation(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        pane: &PaneID,
    ) -> Result<(), SelectionError> {
        let layout = self
            .envelope
            .document
            .windows
            .iter()
            .find(|window| &window.id == window_id)
            .and_then(|window| window.space(space_id))
            .and_then(|space| space.effective_pane_layout())
            .ok_or(SelectionError::NoPaneAvailable)?;
        let rotated = layout
            .toggled_group(pane)
            .ok_or(SelectionError::NoPaneAvailable)?;
        if let Some(space) = self
            .envelope
            .document
            .windows
            .iter_mut()
            .find(|window| &window.id == window_id)
            .and_then(|window| window.spaces.iter_mut().find(|space| &space.id == space_id))
        {
            space.pane_layout = Some(rotated);
        }
        Ok(())
    }

    /// Closes a tab's pane using `Workspace.closePane` model semantics. The UI
    /// applies any last-visible-pane rule; this reducer permits an empty space.
    /// Swift `Date`'s default JSON encoding is seconds since 2001-01-01 UTC.
    pub fn close_tab(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        item_id: &SidebarItemID,
        archive: bool,
        archived_at_since_2001: f64,
    ) -> Result<bool, SelectionError> {
        let Some(window_index) = self
            .envelope
            .document
            .windows
            .iter()
            .position(|w| &w.id == window_id)
        else {
            return Err(SelectionError::UnknownWindow);
        };
        let Some(space_index) = self.envelope.document.windows[window_index]
            .spaces
            .iter()
            .position(|s| &s.id == space_id)
        else {
            return if self
                .envelope
                .document
                .windows
                .iter()
                .any(|w| w.space(space_id).is_some())
            {
                Err(SelectionError::SpaceBelongsToAnotherWindow)
            } else {
                Err(SelectionError::UnknownSpace)
            };
        };
        let space = &mut self.envelope.document.windows[window_index].spaces[space_index];
        // Attribution travels with the archived row so removing the profile can
        // purge its archived tabs instead of leaving a restorable copy behind.
        let archived_profile = space.profile_id.as_str().to_owned();
        let Some(item) = space.item(item_id) else {
            return match self.envelope.document.item_location(item_id) {
                Some((other_window, _)) if other_window != window_id => {
                    Err(SelectionError::ItemBelongsToAnotherWindow)
                }
                Some((_, other_space)) if other_space != space_id => {
                    Err(SelectionError::ItemIsNotInCurrentSpace)
                }
                Some(_) => Err(SelectionError::ItemIsNotOpen),
                None => Err(SelectionError::UnknownItem),
            };
        };
        if item.content.kind != ItemKind::Tab {
            return Err(SelectionError::ItemIsNotTab);
        }
        let Some(pane_index) = space
            .content
            .iter()
            .position(|pane| &pane.item_id == item_id)
        else {
            return Err(SelectionError::ItemIsNotOpen);
        };
        let pane = space.content.remove(pane_index);
        if space.active_pane_id.as_ref() == Some(&pane.id) {
            space.active_pane_id = space.content.last().map(|pane| pane.id.clone());
        }
        if !space.content.iter().any(|other| other.item_id == *item_id) {
            let Some(closed) = remove_item(space, item_id) else {
                return Err(SelectionError::UnknownItem);
            };
            if archive {
                self.envelope.document.archive.push(serde_json::json!({
                    "id": {"rawValue": item_id.as_str()},
                    "profileID": {"rawValue": archived_profile},
                    "windowID": {"rawValue": window_id.as_str()},
                    "spaceID": {"rawValue": space_id.as_str()},
                    "paneID": {"rawValue": pane.id.as_str()},
                    "item": closed,
                    "archivedAt": archived_at_since_2001
                }));
            }
        }
        Ok(true)
    }

    /// Restores the newest archived tab into a new pane in the addressed space.
    ///
    /// The archive row is validated before any workspace state is changed.
    pub fn restore_last_closed_tab(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        pane_id: PaneID,
    ) -> Result<SidebarItemID, StateError> {
        let Some(window_index) = self
            .envelope
            .document
            .windows
            .iter()
            .position(|window| &window.id == window_id)
        else {
            return Err(SelectionError::UnknownWindow);
        };
        let Some(space_index) = self.envelope.document.windows[window_index]
            .spaces
            .iter()
            .position(|space| &space.id == space_id)
        else {
            return Err(SelectionError::UnknownSpace);
        };

        let Some(entry) = self.envelope.document.archive.last() else {
            return Err(SelectionError::EmptyArchive);
        };
        let archived_id = entry
            .get("id")
            .and_then(|id| id.get("rawValue"))
            .and_then(Value::as_str)
            .filter(|id| !id.is_empty())
            .map(SidebarItemID::new)
            .ok_or_else(|| {
                SelectionError::InvalidDocument("archived tab has no stable ID".into())
            })?;
        let archived_item: Value = entry
            .get("item")
            .cloned()
            .ok_or_else(|| SelectionError::InvalidDocument("archive entry has no item".into()))?;
        let mut item: SidebarItem = serde_json::from_value(archived_item).map_err(|error| {
            SelectionError::InvalidDocument(format!("archived item is malformed: {error}"))
        })?;
        if item.id != archived_id {
            return Err(SelectionError::InvalidDocument(
                "archive entry ID does not match its item".into(),
            ));
        }
        if item.content.kind != ItemKind::Tab {
            return Err(SelectionError::InvalidDocument(
                "archive entry is not a tab".into(),
            ));
        }
        if self.envelope.document.item_location(&archived_id).is_some()
            || self
                .envelope
                .document
                .retained_agent_tab_ids
                .contains(&archived_id)
            || self.envelope.document.windows.iter().any(|window| {
                window.spaces.iter().any(|space| {
                    space.folders.iter().any(|folder| {
                        folder_id_value(folder) == Some(archived_id.as_str())
                            || folder_contains_item(folder, &archived_id)
                    })
                })
            })
            || self
                .envelope
                .document
                .windows
                .iter()
                .flat_map(|window| &window.spaces)
                .flat_map(|space| &space.content)
                .any(|pane| pane.id == pane_id)
        {
            return Err(SelectionError::DuplicateID);
        }

        item.is_archived = false;
        let space = &mut self.envelope.document.windows[window_index].spaces[space_index];
        space.unpinned.push(item);
        space.content.push(ContentPane {
            id: pane_id.clone(),
            item_id: archived_id.clone(),
            width_mode: PaneWidthMode::Contain,
            custom_width: None,
            share: None,
            extra: Map::new(),
        });
        space.active_pane_id = Some(pane_id);
        self.envelope.document.archive.pop();
        Ok(archived_id)
    }

    /// Updates the stored URL on the typed tab item; no engine/browser state is
    /// created or retained by this model operation.
    /// Records a tab's current URL. Returns whether the stored value changed:
    /// a settled page reports the same URL on every poll, and a poll that
    /// rewrote the document each time would redraw and re-persist for nothing.
    pub fn update_tab_url(
        &mut self,
        item_id: &SidebarItemID,
        url: Option<String>,
    ) -> Result<bool, SelectionError> {
        for window in &mut self.envelope.document.windows {
            for space in &mut window.spaces {
                if let Some(item) = find_item_mut(space, item_id) {
                    if item.content.kind != ItemKind::Tab {
                        return Err(SelectionError::ItemIsNotTab);
                    }
                    if let Some(url) = url {
                        let value = item.content.value.as_object_mut().ok_or_else(|| {
                            SelectionError::InvalidDocument("tab value is not an object".into())
                        })?;
                        let next = Value::String(url);
                        if value.get("url") == Some(&next) {
                            return Ok(false);
                        }
                        value.insert("url".into(), next);
                        return Ok(true);
                    }
                    let cleared = item
                        .content
                        .value
                        .as_object_mut()
                        .and_then(|value| value.remove("url"))
                        .is_some();
                    return Ok(cleared);
                }
            }
        }
        Err(SelectionError::UnknownItem)
    }

    /// Renames a tab in the addressed active space. Whitespace is trimmed and
    /// an absent or blank title clears the custom title.
    pub fn rename_tab(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        item_id: &SidebarItemID,
        title: Option<&str>,
    ) -> Result<bool, SelectionError> {
        let (window_index, space_index, tier, item_index, _in_folder) =
            self.organization_target(window_id, space_id, item_id)?;
        let title = title.map(str::trim).filter(|title| !title.is_empty());
        let items = match tier {
            TabTier::Pinned => {
                &mut self.envelope.document.windows[window_index].spaces[space_index].pinned
            }
            TabTier::Unpinned => {
                &mut self.envelope.document.windows[window_index].spaces[space_index].unpinned
            }
        };
        let normalized = title.map(str::to_owned);
        if items[item_index].custom_title == normalized {
            return Ok(false);
        }
        items[item_index].custom_title = normalized;
        Ok(true)
    }

    /// Moves a supported tab to the start of the requested pinned tier while
    /// keeping its typed item value, panes, and stable ID unchanged.
    pub fn set_tab_pinned(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        item_id: &SidebarItemID,
        pinned: bool,
    ) -> Result<bool, SelectionError> {
        let (window_index, space_index, tier, item_index, in_folder) =
            self.organization_target(window_id, space_id, item_id)?;
        if in_folder {
            return Err(SelectionError::ItemIsInFolder);
        }
        if pinned == (tier == TabTier::Pinned) {
            return Ok(false);
        }
        let space = &mut self.envelope.document.windows[window_index].spaces[space_index];
        let moved = match tier {
            TabTier::Pinned => space.pinned.remove(item_index),
            TabTier::Unpinned => space.unpinned.remove(item_index),
        };
        if pinned {
            space.pinned.insert(0, moved);
        } else {
            space.unpinned.insert(0, moved);
        }
        Ok(true)
    }

    /// Reorders a supported tab inside its current tier. Moving past either
    /// end is an exact no-op.
    pub fn move_tab(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        item_id: &SidebarItemID,
        direction: TabMove,
    ) -> Result<bool, SelectionError> {
        let (window_index, space_index, tier, item_index, in_folder) =
            self.organization_target(window_id, space_id, item_id)?;
        if in_folder {
            return Err(SelectionError::ItemIsInFolder);
        }
        let items = match tier {
            TabTier::Pinned => {
                &mut self.envelope.document.windows[window_index].spaces[space_index].pinned
            }
            TabTier::Unpinned => {
                &mut self.envelope.document.windows[window_index].spaces[space_index].unpinned
            }
        };
        let destination = match direction {
            TabMove::Earlier => item_index.checked_sub(1),
            TabMove::Later => (item_index + 1 < items.len()).then_some(item_index + 1),
        };
        let Some(destination) = destination else {
            return Ok(false);
        };
        items.swap(item_index, destination);
        Ok(true)
    }

    /// Moves a tab to the place another tab holds, within the pair's shared tier:
    /// `after` puts it below the target instead of above it. This is the drop a
    /// pointer drag makes, where [`Self::move_tab`] steps one place per call.
    pub fn move_tab_to(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        item_id: &SidebarItemID,
        target_id: &SidebarItemID,
        after: bool,
    ) -> Result<bool, SelectionError> {
        let (window_index, space_index, tier, item_index, in_folder) =
            self.organization_target(window_id, space_id, item_id)?;
        if in_folder {
            return Err(SelectionError::ItemIsInFolder);
        }
        let (target_window, target_space, target_tier, target_index, target_in_folder) =
            self.organization_target(window_id, space_id, target_id)?;
        // Pinned and unpinned are separate lists: a drop across them lands nowhere.
        if (target_window, target_space, &target_tier) != (window_index, space_index, &tier) {
            return Ok(false);
        }
        if target_in_folder {
            return Err(SelectionError::ItemIsInFolder);
        }
        if item_id == target_id {
            return Ok(false);
        }
        let items = match tier {
            TabTier::Pinned => {
                &mut self.envelope.document.windows[window_index].spaces[space_index].pinned
            }
            TabTier::Unpinned => {
                &mut self.envelope.document.windows[window_index].spaces[space_index].unpinned
            }
        };
        let Some(moved) = (item_index < items.len()).then(|| items.remove(item_index)) else {
            return Err(SelectionError::UnknownItem);
        };
        // The target keeps its own index once the moved tab is out of the list.
        let destination = target_index.saturating_sub(usize::from(item_index < target_index));
        let insert = if after { destination + 1 } else { destination };
        items.insert(insert.min(items.len()), moved);
        Ok(true)
    }

    /// Creates a space in an existing profile with one blank tab. The first tab
    /// is part of the space invariant; callers navigate it afterwards.
    #[allow(clippy::too_many_arguments)]
    pub fn create_space(
        &mut self,
        window_id: &WindowID,
        profile_id: &EngineProfileID,
        space_id: SpaceID,
        pane_id: PaneID,
        item_id: SidebarItemID,
        title: &str,
        activate: bool,
    ) -> Result<(), SelectionError> {
        let title = title.trim();
        if title.is_empty() {
            return Err(SelectionError::EmptySpaceTitle);
        }
        self.open_space_for_profile(
            window_id,
            profile_id,
            space_id,
            pane_id,
            item_id,
            title.to_owned(),
            None,
            Some("about:blank".into()),
            activate,
        )
    }

    /// Renames a space in the addressed window. A blank title is refused; an
    /// unchanged title is an exact no-op.
    pub fn rename_space(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        title: &str,
    ) -> Result<bool, SelectionError> {
        let title = title.trim();
        if title.is_empty() {
            return Err(SelectionError::EmptySpaceTitle);
        }
        let Some(window_index) = self
            .envelope
            .document
            .windows
            .iter()
            .position(|window| &window.id == window_id)
        else {
            return Err(SelectionError::UnknownWindow);
        };
        let Some(space_index) = self.envelope.document.windows[window_index]
            .spaces
            .iter()
            .position(|space| &space.id == space_id)
        else {
            return if self
                .envelope
                .document
                .windows
                .iter()
                .any(|other| other.spaces.iter().any(|space| &space.id == space_id))
            {
                Err(SelectionError::SpaceBelongsToAnotherWindow)
            } else {
                Err(SelectionError::UnknownSpace)
            };
        };
        let space = &mut self.envelope.document.windows[window_index].spaces[space_index];
        if space.title == title {
            return Ok(false);
        }
        space.title = title.to_owned();
        Ok(true)
    }

    /// Creates an empty folder in the active space. Folder records keep their
    /// unknown fields; this writes only the known schema.
    pub fn create_folder(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        folder_id: &SidebarItemID,
        title: &str,
        pinned: bool,
    ) -> Result<(), SelectionError> {
        let title = title.trim();
        if title.is_empty() {
            return Err(SelectionError::EmptyFolderTitle);
        }
        let (window_index, space_index) = self.active_space_indices(window_id, space_id)?;
        if self
            .envelope
            .document
            .windows
            .iter()
            .flat_map(|window| &window.spaces)
            .flat_map(|space| &space.folders)
            .any(|folder| folder_id_value(folder) == Some(folder_id.as_str()))
        {
            return Err(SelectionError::DuplicateFolderID);
        }
        if self.envelope.document.item_location(folder_id).is_some()
            || self
                .envelope
                .document
                .windows
                .iter()
                .flat_map(|window| &window.spaces)
                .any(|space| space.id.as_str() == folder_id.as_str())
            || self
                .envelope
                .document
                .windows
                .iter()
                .flat_map(|window| &window.spaces)
                .flat_map(|space| &space.content)
                .any(|pane| pane.id.as_str() == folder_id.as_str())
        {
            return Err(SelectionError::DuplicateID);
        }
        let folder = serde_json::json!({
            "id": {"rawValue": folder_id.as_str()},
            "title": title,
            "tier": if pinned { "pinned" } else { "unpinned" },
            "itemIDs": [],
            "isCollapsed": false,
        });
        self.envelope.document.windows[window_index].spaces[space_index]
            .folders
            .push(folder);
        Ok(())
    }

    /// Renames a folder in the active space. A blank title is refused.
    pub fn rename_folder(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        folder_id: &SidebarItemID,
        title: &str,
    ) -> Result<bool, SelectionError> {
        let title = title.trim();
        if title.is_empty() {
            return Err(SelectionError::EmptyFolderTitle);
        }
        let (window_index, space_index) = self.active_space_indices(window_id, space_id)?;
        let space = &mut self.envelope.document.windows[window_index].spaces[space_index];
        let Some(folder) = space
            .folders
            .iter_mut()
            .find(|folder| folder_id_value(folder) == Some(folder_id.as_str()))
        else {
            return Err(SelectionError::UnknownFolder);
        };
        if folder.get("title").and_then(Value::as_str) == Some(title) {
            return Ok(false);
        }
        folder["title"] = Value::String(title.to_owned());
        Ok(true)
    }

    /// Adds a tab to a folder without changing its tier or pane. The folder and
    /// tab must be in the same active space and sidebar tier.
    pub fn move_tab_into_folder(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        item_id: &SidebarItemID,
        folder_id: &SidebarItemID,
    ) -> Result<bool, SelectionError> {
        let (window_index, space_index, tier, _, in_folder) =
            self.organization_target(window_id, space_id, item_id)?;
        let space = &mut self.envelope.document.windows[window_index].spaces[space_index];
        let Some(folder_index) = space
            .folders
            .iter()
            .position(|folder| folder_id_value(folder) == Some(folder_id.as_str()))
        else {
            return Err(SelectionError::UnknownFolder);
        };
        let folder = &space.folders[folder_index];
        let folder_tier = match folder_tier_value(folder) {
            Some("pinned") => TabTier::Pinned,
            Some("unpinned") => TabTier::Unpinned,
            _ => {
                return Err(SelectionError::InvalidDocument(
                    "folder has no valid tier".into(),
                ))
            }
        };
        if folder_tier != tier {
            return Err(SelectionError::FolderTierMismatch);
        }
        if in_folder {
            if folder_contains_item(folder, item_id) {
                return Ok(false);
            }
            return Err(SelectionError::ItemAlreadyInFolder);
        }
        let folder = &mut space.folders[folder_index];
        let Some(ids) = folder.get_mut("itemIDs").and_then(Value::as_array_mut) else {
            return Err(SelectionError::InvalidDocument(
                "folder has no itemIDs array".into(),
            ));
        };
        ids.push(serde_json::json!({"rawValue": item_id.as_str()}));
        Ok(true)
    }

    /// Removes a tab from its folder while leaving its tier, order and pane in
    /// place. A tab outside every folder is an exact no-op.
    pub fn move_tab_out_of_folder(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        item_id: &SidebarItemID,
    ) -> Result<bool, SelectionError> {
        let (window_index, space_index, _, _, in_folder) =
            self.organization_target(window_id, space_id, item_id)?;
        if !in_folder {
            return Ok(false);
        }
        let space = &mut self.envelope.document.windows[window_index].spaces[space_index];
        let Some(folder) = space
            .folders
            .iter_mut()
            .find(|folder| folder_contains_item(folder, item_id))
        else {
            return Err(SelectionError::ItemIsNotInFolder);
        };
        let Some(ids) = folder.get_mut("itemIDs").and_then(Value::as_array_mut) else {
            return Err(SelectionError::InvalidDocument(
                "folder has no itemIDs array".into(),
            ));
        };
        ids.retain(|entry| entry.get("rawValue").and_then(Value::as_str) != Some(item_id.as_str()));
        Ok(true)
    }

    /// Moves a tab to another space in the same window and profile. The tab
    /// keeps its stable ID and pinned tier. A pane in the source that showed the
    /// tab is repointed at the source's first remaining tab, so the source keeps
    /// a usable layout; the destination's selection is unchanged.
    pub fn move_tab_to_space(
        &mut self,
        window_id: &WindowID,
        from_space: &SpaceID,
        item_id: &SidebarItemID,
        to_space: &SpaceID,
    ) -> Result<bool, SelectionError> {
        if from_space == to_space {
            return Ok(false);
        }
        let Some(window_index) = self
            .envelope
            .document
            .windows
            .iter()
            .position(|window| &window.id == window_id)
        else {
            return Err(SelectionError::UnknownWindow);
        };
        let window = &self.envelope.document.windows[window_index];
        let Some(from_index) = window
            .spaces
            .iter()
            .position(|space| &space.id == from_space)
        else {
            return Err(SelectionError::UnknownSpace);
        };
        let Some(to_index) = window.spaces.iter().position(|space| &space.id == to_space) else {
            return Err(SelectionError::UnknownSpace);
        };
        if window.active_space().map(|space| &space.id) != Some(from_space) {
            return Err(SelectionError::SpaceIsNotActive);
        }
        let source = &window.spaces[from_index];
        let destination = &window.spaces[to_index];
        if source.profile_id != destination.profile_id {
            return Err(SelectionError::TabBelongsToAnotherProfile);
        }
        if source.top_apps.iter().any(|item| &item.id == item_id) {
            return Err(SelectionError::TopAppIsUnsupported);
        }
        let (pinned, item_index) = if let Some(index) =
            source.pinned.iter().position(|item| &item.id == item_id)
        {
            (true, index)
        } else if let Some(index) = source.unpinned.iter().position(|item| &item.id == item_id) {
            (false, index)
        } else {
            return match self.envelope.document.item_location(item_id) {
                Some((other_window, _)) if other_window != window_id => {
                    Err(SelectionError::ItemBelongsToAnotherWindow)
                }
                Some((_, other_space)) if other_space != from_space => {
                    Err(SelectionError::ItemIsNotInCurrentSpace)
                }
                Some(_) => Err(SelectionError::UnknownItem),
                None => Err(SelectionError::UnknownItem),
            };
        };
        let item = if pinned {
            &source.pinned[item_index]
        } else {
            &source.unpinned[item_index]
        };
        if item.content.kind != ItemKind::Tab {
            return Err(SelectionError::ItemIsNotTab);
        }
        if source
            .folders
            .iter()
            .any(|folder| folder_contains_item(folder, item_id))
        {
            return Err(SelectionError::ItemIsInFolder);
        }
        if source.pinned.len() + source.unpinned.len() <= 1 {
            return Err(SelectionError::SpaceWouldBeEmpty);
        }
        let pane = source
            .content
            .iter()
            .position(|pane| &pane.item_id == item_id);
        let replacement = source
            .pinned
            .iter()
            .chain(&source.unpinned)
            .map(|item| item.id.clone())
            .find(|id| id != item_id && !source.content.iter().any(|pane| &pane.item_id == id));

        let moved = {
            let source = &mut self.envelope.document.windows[window_index].spaces[from_index];
            if pinned {
                source.pinned.remove(item_index)
            } else {
                source.unpinned.remove(item_index)
            }
        };
        {
            let destination = &mut self.envelope.document.windows[window_index].spaces[to_index];
            if pinned {
                destination.pinned.insert(0, moved);
            } else {
                destination.unpinned.insert(0, moved);
            }
        }
        if let Some(pane_index) = pane {
            let source = &mut self.envelope.document.windows[window_index].spaces[from_index];
            match replacement {
                Some(replacement) => {
                    if let Some(pane) = source.content.get_mut(pane_index) {
                        pane.item_id = replacement;
                    }
                }
                None => {
                    let removed = source.content.remove(pane_index);
                    if source.active_pane_id.as_ref() == Some(&removed.id) {
                        source.active_pane_id = source.content.first().map(|pane| pane.id.clone());
                    }
                }
            }
        }
        Ok(true)
    }

    fn active_space_indices(
        &self,
        window_id: &WindowID,
        space_id: &SpaceID,
    ) -> Result<(usize, usize), SelectionError> {
        let Some(window_index) = self
            .envelope
            .document
            .windows
            .iter()
            .position(|window| &window.id == window_id)
        else {
            return Err(SelectionError::UnknownWindow);
        };
        let window = &self.envelope.document.windows[window_index];
        let Some(space_index) = window.spaces.iter().position(|space| &space.id == space_id) else {
            return if self
                .envelope
                .document
                .windows
                .iter()
                .any(|other| other.spaces.iter().any(|space| &space.id == space_id))
            {
                Err(SelectionError::SpaceBelongsToAnotherWindow)
            } else {
                Err(SelectionError::UnknownSpace)
            };
        };
        if window.active_space().map(|space| &space.id) != Some(space_id) {
            return Err(SelectionError::SpaceIsNotActive);
        }
        Ok((window_index, space_index))
    }

    fn organization_target(
        &self,
        window_id: &WindowID,
        space_id: &SpaceID,
        item_id: &SidebarItemID,
    ) -> Result<(usize, usize, TabTier, usize, bool), SelectionError> {
        let Some(window_index) = self
            .envelope
            .document
            .windows
            .iter()
            .position(|window| &window.id == window_id)
        else {
            return Err(SelectionError::UnknownWindow);
        };
        let window = &self.envelope.document.windows[window_index];
        let Some(space_index) = window.spaces.iter().position(|space| &space.id == space_id) else {
            return if self
                .envelope
                .document
                .windows
                .iter()
                .any(|other| other.spaces.iter().any(|space| &space.id == space_id))
            {
                Err(SelectionError::SpaceBelongsToAnotherWindow)
            } else {
                Err(SelectionError::UnknownSpace)
            };
        };
        if window.active_space().map(|space| &space.id) != Some(space_id) {
            return Err(SelectionError::SpaceIsNotActive);
        }
        let space = &window.spaces[space_index];
        if space.folders.iter().any(|folder| {
            folder
                .get("id")
                .and_then(|id| id.get("rawValue"))
                .and_then(Value::as_str)
                == Some(item_id.as_str())
        }) {
            return Err(SelectionError::FolderIsNotTab);
        }
        if space.top_apps.iter().any(|item| &item.id == item_id) {
            return Err(SelectionError::TopAppIsUnsupported);
        }
        let tier_item = space
            .pinned
            .iter()
            .position(|item| &item.id == item_id)
            .map(|index| (TabTier::Pinned, index))
            .or_else(|| {
                space
                    .unpinned
                    .iter()
                    .position(|item| &item.id == item_id)
                    .map(|index| (TabTier::Unpinned, index))
            });
        let Some((tier, item_index)) = tier_item else {
            return match self.envelope.document.item_location(item_id) {
                Some((other_window, _)) if other_window != window_id => {
                    Err(SelectionError::ItemBelongsToAnotherWindow)
                }
                Some((_, other_space)) if other_space != space_id => {
                    Err(SelectionError::ItemIsNotInCurrentSpace)
                }
                Some(_) => Err(SelectionError::UnknownItem),
                None if self.envelope.document.windows.iter().any(|candidate| {
                    candidate.spaces.iter().any(|candidate_space| {
                        candidate_space.folders.iter().any(|folder| {
                            folder
                                .get("id")
                                .and_then(|id| id.get("rawValue"))
                                .and_then(Value::as_str)
                                == Some(item_id.as_str())
                        })
                    })
                }) =>
                {
                    Err(SelectionError::FolderIsNotTab)
                }
                None => Err(SelectionError::UnknownItem),
            };
        };
        let item = match tier {
            TabTier::Pinned => &space.pinned[item_index],
            TabTier::Unpinned => &space.unpinned[item_index],
        };
        if item.content.kind != ItemKind::Tab {
            return Err(SelectionError::ItemIsNotTab);
        }
        let in_folder = space.folders.iter().any(|folder| {
            folder
                .get("itemIDs")
                .and_then(Value::as_array)
                .is_some_and(|ids| {
                    ids.iter().any(|id| {
                        id.get("rawValue").and_then(Value::as_str) == Some(item_id.as_str())
                    })
                })
        });
        Ok((window_index, space_index, tier, item_index, in_folder))
    }

    /// Read-only UI projection in Swift sidebar tier order.
    pub fn tabs(&self, window_id: &WindowID, space_id: &SpaceID) -> Option<Vec<TabProjection>> {
        let window = self.envelope.document.window(window_id)?;
        let space = window.space(space_id)?;
        let active_item_id = space
            .effective_active_pane_id()
            .and_then(|active| space.content.iter().find(|p| &p.id == active))
            .map(|p| &p.item_id);
        Some(
            space
                .top_apps
                .iter()
                .chain(&space.pinned)
                .chain(&space.unpinned)
                .filter(|item| item.content.kind == ItemKind::Tab)
                .map(|item| TabProjection {
                    id: item.id.clone(),
                    title: item.title(),
                    url: item.url().map(str::to_owned),
                    is_active: active_item_id == Some(&item.id),
                    is_pinned: space.pinned.iter().any(|pinned| pinned.id == item.id),
                })
                .collect(),
        )
    }

    pub fn active_item(&self, window_id: &WindowID) -> Option<&SidebarItem> {
        let window = self.envelope.document.window(window_id)?;
        let space = window.active_space()?;
        let pane_id = space.effective_active_pane_id()?;
        let pane = space.content.iter().find(|pane| &pane.id == pane_id)?;
        space.item(&pane.item_id)
    }

    pub fn current_url(&self, window_id: &WindowID) -> Option<&str> {
        self.active_item(window_id)?.url()
    }

    /// Select a space inside the addressed window. A valid repeated selection
    /// is a no-op; a stale/cross-window ID leaves the document untouched.
    pub fn select_space(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
    ) -> Result<bool, SelectionError> {
        let Some(window_index) = self
            .envelope
            .document
            .windows
            .iter()
            .position(|window| &window.id == window_id)
        else {
            return Err(SelectionError::UnknownWindow);
        };
        let window = &self.envelope.document.windows[window_index];
        if !window.spaces.iter().any(|space| &space.id == space_id) {
            if self
                .envelope
                .document
                .windows
                .iter()
                .any(|other| other.spaces.iter().any(|space| &space.id == space_id))
            {
                return Err(SelectionError::SpaceBelongsToAnotherWindow);
            }
            return Err(SelectionError::UnknownSpace);
        }
        if window.active_space_id_for_selection() == Some(space_id) {
            return Ok(false);
        }
        self.envelope.document.windows[window_index].active_space_id = Some(space_id.clone());
        Ok(true)
    }

    /// Select an item in the addressed active space. If another pane already
    /// shows it, that pane becomes active; otherwise the active pane is reused.
    /// No item is duplicated and invalid selections are transactional no-ops.
    pub fn select_item(
        &mut self,
        window_id: &WindowID,
        space_id: &SpaceID,
        item_id: &SidebarItemID,
    ) -> Result<bool, SelectionError> {
        let Some(window_index) = self
            .envelope
            .document
            .windows
            .iter()
            .position(|window| &window.id == window_id)
        else {
            return Err(SelectionError::UnknownWindow);
        };
        let window = &self.envelope.document.windows[window_index];
        if !window.spaces.iter().any(|space| &space.id == space_id) {
            if self
                .envelope
                .document
                .windows
                .iter()
                .any(|other| other.spaces.iter().any(|space| &space.id == space_id))
            {
                return Err(SelectionError::SpaceBelongsToAnotherWindow);
            }
            return Err(SelectionError::UnknownSpace);
        }
        if window.active_space().map(|space| &space.id) != Some(space_id) {
            return Err(SelectionError::SpaceIsNotActive);
        }
        let space = window.space(space_id).expect("space was checked above");
        if !space.contains_item(item_id) {
            match self.envelope.document.item_location(item_id) {
                Some((other_window, _)) if other_window != window_id => {
                    return Err(SelectionError::ItemBelongsToAnotherWindow);
                }
                Some(_) => return Err(SelectionError::ItemIsNotInCurrentSpace),
                None => return Err(SelectionError::UnknownItem),
            }
        }

        let space = self.envelope.document.windows[window_index]
            .space(space_id)
            .expect("space was checked above");
        let Some(active_pane_id) = space.effective_active_pane_id().cloned() else {
            return Err(SelectionError::NoPaneAvailable);
        };

        if let Some(existing_pane) = space
            .content
            .iter()
            .find(|pane| pane.item_id == *item_id && pane.id != active_pane_id)
        {
            let selected_pane_id = existing_pane.id.clone();
            let space = self.envelope.document.windows[window_index]
                .space_mut(space_id)
                .expect("space was checked above");
            if space.active_pane_id.as_ref() == Some(&selected_pane_id) {
                return Ok(false);
            }
            space.active_pane_id = Some(selected_pane_id);
            return Ok(true);
        }

        let space = self.envelope.document.windows[window_index]
            .space_mut(space_id)
            .expect("space was checked above");
        let Some(pane) = space
            .content
            .iter_mut()
            .find(|pane| pane.id == active_pane_id)
        else {
            return Err(SelectionError::NoPaneAvailable);
        };
        if pane.item_id == *item_id && space.active_pane_id.as_ref() == Some(&active_pane_id) {
            return Ok(false);
        }
        pane.item_id = item_id.clone();
        space.active_pane_id = Some(active_pane_id);
        Ok(true)
    }

    /// Every stored profile record, validated as one set.
    pub fn profiles(&self) -> Result<Vec<Profile>, ProfileError> {
        profile::read_and_validate(&self.envelope.document)
    }

    /// Profiles the person may switch to, in document order. The dedicated
    /// agent profile is excluded by [`Profile::is_switchable`].
    pub fn switchable_profiles(&self) -> Result<Vec<Profile>, ProfileError> {
        Ok(self
            .profiles()?
            .into_iter()
            .filter(Profile::is_switchable)
            .collect())
    }

    /// First space belonging to a profile inside the addressed window, which is
    /// the space a switch selects. `None` means the profile has no space there.
    pub fn first_space_for_profile(
        &self,
        window_id: &WindowID,
        profile_id: &EngineProfileID,
    ) -> Option<SpaceID> {
        self.envelope
            .document
            .window(window_id)?
            .spaces
            .iter()
            .find(|space| &space.profile_id == profile_id)
            .map(|space| space.id.clone())
    }

    /// Adds a space and its first tab to an existing profile, which is how a
    /// switch reaches a profile that has no space in this window yet.
    pub fn open_space_for_profile(
        &mut self,
        window_id: &WindowID,
        profile_id: &EngineProfileID,
        space_id: SpaceID,
        pane_id: PaneID,
        item_id: SidebarItemID,
        space_title: String,
        tab_title: Option<String>,
        url: Option<String>,
        activate: bool,
    ) -> Result<(), SelectionError> {
        let Some(window_index) = self
            .envelope
            .document
            .windows
            .iter()
            .position(|window| &window.id == window_id)
        else {
            return Err(SelectionError::UnknownWindow);
        };
        if !self
            .profiles()
            .map_err(SelectionError::InvalidProfile)?
            .iter()
            .any(|profile| &profile.id == profile_id)
        {
            return Err(SelectionError::UnknownProfile);
        }
        self.push_space(
            window_index,
            profile_id.clone(),
            space_id,
            pane_id,
            item_id,
            space_title,
            tab_title,
            url,
            activate,
        )
    }

    /// Adds one profile record and its first space with one tab, optionally
    /// selecting that space. Fails without touching the document if the
    /// identity, storage identity or name is already in use.
    pub fn open_profile(
        &mut self,
        window_id: &WindowID,
        profile: Profile,
        space_id: SpaceID,
        pane_id: PaneID,
        item_id: SidebarItemID,
        space_title: String,
        tab_title: Option<String>,
        url: Option<String>,
        activate: bool,
    ) -> Result<(), SelectionError> {
        let Some(window_index) = self
            .envelope
            .document
            .windows
            .iter()
            .position(|window| &window.id == window_id)
        else {
            return Err(SelectionError::UnknownWindow);
        };
        let name =
            Profile::validated_name(&profile.name).map_err(SelectionError::InvalidProfile)?;
        let existing = self.profiles().map_err(SelectionError::InvalidProfile)?;
        if existing.iter().any(|other| other.id == profile.id) {
            return Err(SelectionError::DuplicateProfileIdentity);
        }
        if existing
            .iter()
            .any(|other| other.storage_id == profile.storage_id)
        {
            return Err(SelectionError::DuplicateProfileStorage);
        }
        if profile::name_in_use(&existing, &name, None) {
            return Err(SelectionError::ProfileNameTaken);
        }
        if !profile::is_safe_storage_id(&profile.storage_id) {
            return Err(SelectionError::InvalidProfile(
                ProfileError::InvalidStorageId(profile.storage_id.clone()),
            ));
        }
        if profile.id.as_str().is_empty() {
            return Err(SelectionError::InvalidProfile(ProfileError::MissingId));
        }
        let mut record = profile.to_value();
        if let Some(object) = record.as_object_mut() {
            object.insert("name".into(), Value::String(name.clone()));
        }
        let profile_id = profile.id.clone();

        self.push_space(
            window_index,
            profile_id,
            space_id,
            pane_id,
            item_id,
            space_title,
            tab_title,
            url,
            activate,
        )?;
        self.envelope.document.profiles.push(record);
        Ok(())
    }

    #[allow(clippy::too_many_arguments)]
    fn push_space(
        &mut self,
        window_index: usize,
        profile_id: EngineProfileID,
        space_id: SpaceID,
        pane_id: PaneID,
        item_id: SidebarItemID,
        space_title: String,
        tab_title: Option<String>,
        url: Option<String>,
        activate: bool,
    ) -> Result<(), SelectionError> {
        if self.space_exists(&space_id)
            || self
                .envelope
                .document
                .windows
                .iter()
                .flat_map(|window| &window.spaces)
                .flat_map(|space| &space.content)
                .any(|pane| pane.id == pane_id)
            || self.envelope.document.item_location(&item_id).is_some()
        {
            return Err(SelectionError::DuplicateID);
        }
        let item = make_tab_item(item_id.clone(), tab_title, url);
        let space = Space {
            id: space_id.clone(),
            title: space_title,
            profile_id,
            theme: SpaceTheme::default(),
            top_apps: vec![],
            pinned: vec![],
            unpinned: vec![item],
            folders: vec![],
            content: vec![ContentPane {
                id: pane_id,
                item_id,
                width_mode: PaneWidthMode::Contain,
                custom_width: None,
                share: None,
                extra: Map::new(),
            }],
            active_pane_id: None,
            arrangement: PaneArrangement::Row,
            pane_layout: None,
            extra: Map::new(),
        };
        let window = &mut self.envelope.document.windows[window_index];
        window.spaces.push(space);
        if activate {
            window.active_space_id = Some(space_id);
        }
        Ok(())
    }

    /// Removes one person profile, every space that belongs to it and archived
    /// copies of its tabs. The agent profile and the last person profile are
    /// refused. Returns the removed space IDs so the caller can move selection
    /// and clear per-space drafts.
    pub fn delete_profile(
        &mut self,
        profile_id: &EngineProfileID,
    ) -> Result<Vec<SpaceID>, SelectionError> {
        let profiles = self.profiles().map_err(SelectionError::InvalidProfile)?;
        let Some(target) = profiles.iter().find(|profile| &profile.id == profile_id) else {
            return Err(SelectionError::UnknownProfile);
        };
        if target.is_agent_profile {
            return Err(SelectionError::AgentProfileIsNotRemovable);
        }
        if !profiles
            .iter()
            .any(|profile| profile.is_switchable() && &profile.id != profile_id)
        {
            return Err(SelectionError::LastProfileIsNotRemovable);
        }

        let mut removed_spaces = Vec::new();
        let mut removed_items = std::collections::BTreeSet::new();
        for window in &self.envelope.document.windows {
            for space in &window.spaces {
                if &space.profile_id != profile_id {
                    continue;
                }
                removed_spaces.push(space.id.clone());
                for item in space
                    .top_apps
                    .iter()
                    .chain(&space.pinned)
                    .chain(&space.unpinned)
                {
                    removed_items.insert(item.id.as_str().to_owned());
                }
                for folder in &space.folders {
                    if let Some(ids) = folder.get("itemIDs").and_then(Value::as_array) {
                        for id in ids {
                            if let Some(id) = id.get("rawValue").and_then(Value::as_str) {
                                removed_items.insert(id.to_owned());
                            }
                        }
                    }
                }
            }
        }

        self.envelope.document.profiles.retain(|value| {
            value
                .get("id")
                .and_then(|id| id.get("rawValue"))
                .and_then(Value::as_str)
                != Some(profile_id.as_str())
        });
        for window in &mut self.envelope.document.windows {
            window
                .spaces
                .retain(|space| !removed_spaces.contains(&space.id));
            if window
                .active_space_id
                .as_ref()
                .is_some_and(|id| removed_spaces.contains(id))
            {
                window.active_space_id = None;
            }
        }
        self.envelope.document.archive.retain(|entry| {
            let archived_profile = entry
                .get("profileID")
                .and_then(|id| id.get("rawValue"))
                .and_then(Value::as_str);
            let archived_item = entry
                .get("id")
                .and_then(|id| id.get("rawValue"))
                .and_then(Value::as_str);
            archived_profile != Some(profile_id.as_str())
                && archived_item.is_none_or(|id| !removed_items.contains(id))
        });
        self.envelope
            .document
            .retained_agent_tab_ids
            .retain(|id| !removed_items.contains(id.as_str()));
        Ok(removed_spaces)
    }

    /// Renames a profile without touching its identity or storage directory, so
    /// a rename never moves cookies to a different profile.
    pub fn rename_profile(
        &mut self,
        profile_id: &EngineProfileID,
        name: &str,
    ) -> Result<(), SelectionError> {
        let name = Profile::validated_name(name).map_err(SelectionError::InvalidProfile)?;
        let existing = self.profiles().map_err(SelectionError::InvalidProfile)?;
        if !existing.iter().any(|profile| &profile.id == profile_id) {
            return Err(SelectionError::UnknownProfile);
        }
        if profile::name_in_use(&existing, &name, Some(profile_id)) {
            return Err(SelectionError::ProfileNameTaken);
        }
        let Some(old_name) = self
            .envelope
            .document
            .profiles
            .iter()
            .find(|value| {
                value
                    .get("id")
                    .and_then(|id| id.get("rawValue"))
                    .and_then(Value::as_str)
                    == Some(profile_id.as_str())
            })
            .and_then(|value| value.get("name").and_then(Value::as_str))
            .map(str::to_owned)
        else {
            return Err(SelectionError::UnknownProfile);
        };
        let Some(record) = self.envelope.document.profiles.iter_mut().find(|value| {
            value
                .get("id")
                .and_then(|id| id.get("rawValue"))
                .and_then(Value::as_str)
                == Some(profile_id.as_str())
        }) else {
            return Err(SelectionError::UnknownProfile);
        };
        if let Some(object) = record.as_object_mut() {
            object.insert("name".into(), Value::String(name.clone()));
        }
        // A space created with its profile carries the profile's name. Keep the
        // pair coherent on rename; a space the person titled themselves is left
        // alone.
        for window in &mut self.envelope.document.windows {
            for space in &mut window.spaces {
                if &space.profile_id == profile_id && space.title == old_name {
                    space.title = name.clone();
                }
            }
        }
        Ok(())
    }

    fn space_exists(&self, space_id: &SpaceID) -> bool {
        self.envelope
            .document
            .windows
            .iter()
            .any(|window| window.spaces.iter().any(|space| &space.id == space_id))
    }

    fn stable_id_is_in_use(&self, raw_id: &str) -> bool {
        let workspace = &self.envelope.document;
        workspace.windows.iter().any(|window| {
            window.id.as_str() == raw_id
                || window.spaces.iter().any(|space| {
                    space.id.as_str() == raw_id
                        || space
                            .top_apps
                            .iter()
                            .chain(&space.pinned)
                            .chain(&space.unpinned)
                            .any(|item| item.id.as_str() == raw_id)
                        || space.content.iter().any(|pane| pane.id.as_str() == raw_id)
                        || space
                            .folders
                            .iter()
                            .any(|folder| folder_id_value(folder) == Some(raw_id))
                })
        }) || workspace
            .retained_agent_tab_ids
            .iter()
            .any(|id| id.as_str() == raw_id)
            || workspace.archive.iter().any(|entry| {
                entry
                    .get("id")
                    .and_then(|id| id.get("rawValue"))
                    .and_then(Value::as_str)
                    == Some(raw_id)
            })
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct TabProjection {
    pub id: SidebarItemID,
    pub title: String,
    pub url: Option<String>,
    pub is_active: bool,
    pub is_pinned: bool,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum TabMove {
    Earlier,
    Later,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum TabTier {
    Pinned,
    Unpinned,
}

fn folder_id_value(folder: &Value) -> Option<&str> {
    folder
        .get("id")
        .and_then(|id| id.get("rawValue"))
        .and_then(Value::as_str)
}

fn folder_tier_value(folder: &Value) -> Option<&str> {
    folder.get("tier").and_then(Value::as_str)
}

fn folder_contains_item(folder: &Value, item_id: &SidebarItemID) -> bool {
    folder
        .get("itemIDs")
        .and_then(Value::as_array)
        .is_some_and(|ids| {
            ids.iter()
                .any(|id| id.get("rawValue").and_then(Value::as_str) == Some(item_id.as_str()))
        })
}

fn make_tab_item(id: SidebarItemID, title: Option<String>, url: Option<String>) -> SidebarItem {
    let mut value = Map::new();
    if let Some(url) = url {
        value.insert("url".into(), Value::String(url));
    }
    value.insert("isAudible".into(), Value::Bool(false));
    SidebarItem {
        id,
        content: SidebarItemContent {
            kind: ItemKind::Tab,
            value: Value::Object(value),
            extra: Map::new(),
        },
        custom_title: title,
        custom_icon_name: None,
        is_archived: false,
        extra: Map::new(),
    }
}

fn find_item_mut<'a>(space: &'a mut Space, id: &SidebarItemID) -> Option<&'a mut SidebarItem> {
    space
        .top_apps
        .iter_mut()
        .chain(&mut space.pinned)
        .chain(&mut space.unpinned)
        .find(|item| &item.id == id)
}

fn remove_item(space: &mut Space, id: &SidebarItemID) -> Option<SidebarItem> {
    let mut removed = None;
    for items in [&mut space.top_apps, &mut space.pinned, &mut space.unpinned] {
        if let Some(index) = items.iter().position(|item| &item.id == id) {
            removed = Some(items.remove(index));
            break;
        }
    }
    if removed.is_some() {
        for folder in &mut space.folders {
            if let Some(item_ids) = folder.get_mut("itemIDs").and_then(Value::as_array_mut) {
                item_ids.retain(|entry| {
                    entry.get("rawValue").and_then(Value::as_str) != Some(id.as_str())
                });
            }
        }
    }
    removed
}
