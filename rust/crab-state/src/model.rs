use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::collections::BTreeSet;
use url::Url;

macro_rules! stable_id {
    ($name:ident) => {
        #[derive(Clone, Debug, Deserialize, Eq, Hash, Ord, PartialEq, PartialOrd, Serialize)]
        pub struct $name {
            #[serde(rename = "rawValue")]
            pub raw_value: String,
        }

        impl $name {
            pub fn new(raw_value: impl Into<String>) -> Self {
                Self {
                    raw_value: raw_value.into(),
                }
            }

            pub fn as_str(&self) -> &str {
                &self.raw_value
            }
        }
    };
}

stable_id!(WindowID);
stable_id!(SpaceID);
stable_id!(SidebarItemID);
stable_id!(PaneID);
stable_id!(EngineProfileID);

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum WindowMode {
    Normal,
    Incognito,
    Little,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub enum PaneWidthMode {
    #[serde(rename = "contain")]
    Contain,
    #[serde(rename = "1024")]
    Wide1024,
    #[serde(rename = "1280")]
    Wide1280,
    #[serde(rename = "1440")]
    Wide1440,
}

impl Default for PaneWidthMode {
    fn default() -> Self {
        Self::Contain
    }
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum PaneArrangement {
    Row,
    Column,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Workspace {
    /// Profile values remain opaque until their full model and defaults are ported.
    pub profiles: Vec<Value>,
    pub windows: Vec<Window>,
    #[serde(default)]
    pub archive: Vec<Value>,
    #[serde(default)]
    pub work_items: Vec<Value>,
    #[serde(
        rename = "retainedAgentTabIDs",
        default,
        skip_serializing_if = "BTreeSet::is_empty"
    )]
    pub retained_agent_tab_ids: BTreeSet<SidebarItemID>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

impl Workspace {
    pub fn window(&self, id: &WindowID) -> Option<&Window> {
        self.windows.iter().find(|window| &window.id == id)
    }

    pub fn window_mut(&mut self, id: &WindowID) -> Option<&mut Window> {
        self.windows.iter_mut().find(|window| &window.id == id)
    }

    pub fn item_location(&self, id: &SidebarItemID) -> Option<(&WindowID, &SpaceID)> {
        self.windows.iter().find_map(|window| {
            window
                .spaces
                .iter()
                .find_map(|space| space.item(id).map(|_| (&window.id, &space.id)))
        })
    }
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Window {
    pub id: WindowID,
    pub mode: WindowMode,
    pub spaces: Vec<Space>,
    #[serde(rename = "activeSpaceID")]
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub active_space_id: Option<SpaceID>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

impl Window {
    /// Mirrors `Window.activeSpace`: an absent or stale id displays the first
    /// space. The stored id remains available for exact selection semantics.
    pub fn active_space(&self) -> Option<&Space> {
        self.active_space_id
            .as_ref()
            .and_then(|id| self.spaces.iter().find(|space| &space.id == id))
            .or_else(|| self.spaces.first())
    }

    pub fn active_space_id_for_selection(&self) -> Option<&SpaceID> {
        self.active_space_id
            .as_ref()
            .or_else(|| self.spaces.first().map(|space| &space.id))
    }

    pub fn space(&self, id: &SpaceID) -> Option<&Space> {
        self.spaces.iter().find(|space| &space.id == id)
    }

    pub fn space_mut(&mut self, id: &SpaceID) -> Option<&mut Space> {
        self.spaces.iter_mut().find(|space| &space.id == id)
    }
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Space {
    pub id: SpaceID,
    pub title: String,
    #[serde(rename = "profileID")]
    pub profile_id: EngineProfileID,
    #[serde(default)]
    pub theme: SpaceTheme,
    #[serde(default)]
    pub top_apps: Vec<SidebarItem>,
    #[serde(default)]
    pub pinned: Vec<SidebarItem>,
    #[serde(default)]
    pub unpinned: Vec<SidebarItem>,
    /// Folder schemas are preserved as JSON until their reducers are ported;
    /// sidebar items and panes are typed in this slice.
    #[serde(default)]
    pub folders: Vec<Value>,
    #[serde(default)]
    pub content: Vec<ContentPane>,
    #[serde(rename = "activePaneID")]
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub active_pane_id: Option<PaneID>,
    #[serde(default)]
    pub arrangement: PaneArrangement,
    #[serde(
        default,
        rename = "paneLayout",
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::pane::de_lenient"
    )]
    pub pane_layout: Option<crate::pane::PaneLayout>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

impl Space {
    pub fn item(&self, id: &SidebarItemID) -> Option<&SidebarItem> {
        self.top_apps
            .iter()
            .chain(&self.pinned)
            .chain(&self.unpinned)
            .find(|item| &item.id == id)
    }

    pub fn contains_item(&self, id: &SidebarItemID) -> bool {
        self.item(id).is_some()
    }

    /// The placement tree for this space's panes, migrated from the flat
    /// arrangement when the space predates the tree or the tree no longer fits.
    pub fn effective_pane_layout(&self) -> Option<crate::pane::PaneLayout> {
        self.pane_layout
            .as_ref()
            .filter(|layout| layout.is_valid())
            .and_then(|layout| layout.reconciled(&self.content, self.arrangement))
            .or_else(|| crate::pane::PaneLayout::flat(&self.content, self.arrangement))
    }

    pub fn effective_active_pane_id(&self) -> Option<&PaneID> {
        self.active_pane_id
            .as_ref()
            .filter(|id| self.content.iter().any(|pane| &pane.id == *id))
            .or_else(|| self.content.first().map(|pane| &pane.id))
    }
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SpaceTheme {
    pub identifier: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub accent_hex: Option<String>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

impl Default for SpaceTheme {
    fn default() -> Self {
        Self {
            identifier: "default".into(),
            accent_hex: None,
            extra: Map::new(),
        }
    }
}

impl Default for PaneArrangement {
    fn default() -> Self {
        Self::Row
    }
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SidebarItem {
    pub id: SidebarItemID,
    pub content: SidebarItemContent,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub custom_title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub custom_icon_name: Option<String>,
    pub is_archived: bool,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

impl SidebarItem {
    pub fn url(&self) -> Option<&str> {
        if self.content.kind != ItemKind::Tab {
            return None;
        }
        self.content.value.get("url").and_then(Value::as_str)
    }

    pub fn title(&self) -> String {
        if let Some(title) = self
            .custom_title
            .as_deref()
            .filter(|title| !title.is_empty())
        {
            return title.to_owned();
        }
        if self.content.kind == ItemKind::Tab {
            if let Some(raw) = self.url() {
                if let Some(host) = Url::parse(raw)
                    .ok()
                    .and_then(|url| url.host_str().map(str::to_owned))
                {
                    return host;
                }
                return raw.to_owned();
            }
            return "New Tab".to_owned();
        }
        self.content
            .value
            .get("title")
            .and_then(Value::as_str)
            .unwrap_or("New Tab")
            .to_owned()
    }
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum ItemKind {
    Tab,
    Easel,
    Document,
    SharedObject,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
pub struct SidebarItemContent {
    pub kind: ItemKind,
    pub value: Value,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ContentPane {
    pub id: PaneID,
    #[serde(rename = "itemID")]
    pub item_id: SidebarItemID,
    #[serde(default)]
    pub width_mode: PaneWidthMode,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub custom_width: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub share: Option<f64>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}
