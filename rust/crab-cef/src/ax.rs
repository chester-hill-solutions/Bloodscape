//! Full `OnAccessibilityTreeChange` payload model.
//!
//! CEF serializes Chromium's `AXUpdatesAndEvents` in
//! `libcef/browser/osr/osr_accessibility_util.cc`:
//!
//! ```text
//! { "ax_tree_id": str,
//!   "updates": [ { "has_tree_data"?, "tree_data"?, "node_id_to_clear"?,
//!                  "root_id"?, "nodes": [node] } ],
//!   "events":  [ { "event_type"?, "id"?, "event_from"?, "action_request_id"? } ] }
//! node = { "id"?, "role", "state": [str], "offset_container_id"?,
//!          "location": {x,y,width,height}, "transform"?, "child_ids"?: [int],
//!          "actions"?: [str], "attributes": {name: value} }
//! ```
//!
//! Bounds are Chromium AX coordinates: CSS pixels relative to
//! `offset_container_id`, or to the viewport's scroll origin for the root.
//! Node ids are renderer-local and may be negative for text leaves.

use std::collections::BTreeMap;

/// Most nodes kept from one CEF update. A larger tree is truncated, not split.
pub const MAX_AX_UPDATE_NODES: usize = 8_192;
/// Most attribute entries kept per node.
pub const MAX_AX_NODE_ATTRIBUTES: usize = 64;
/// Most updates retained between takes; the oldest is dropped past this.
pub const MAX_AX_QUEUED_UPDATES: usize = 32;
/// Most nodes retained across queued updates; the oldest update is dropped past
/// this so one huge document cannot pin memory.
pub const MAX_AX_QUEUED_NODES: usize = 24_000;
/// Longest string kept from one string attribute (a name, a value, a URL).
pub const MAX_AX_STRING_BYTES: usize = 4_096;

/// One `AXTreeUpdate` from a CEF accessibility payload.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct AxTreeUpdate {
    /// CEF's renderer tree id; every update in one payload shares it.
    pub ax_tree_id: String,
    /// Root of the update, when CEF declares one.
    pub root_id: Option<i32>,
    /// Nodes this update removed before applying the rest.
    pub node_id_to_clear: Option<i32>,
    /// Document data, present on a full tree.
    pub tree_data: Option<AxTreeData>,
    pub nodes: Vec<AxNodeData>,
    /// True when `nodes` stopped at [`MAX_AX_UPDATE_NODES`].
    pub truncated: bool,
}

/// The document-level half of an update (`AXTreeData`).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AxTreeData {
    pub url: Option<String>,
    pub title: Option<String>,
    pub doctype: Option<String>,
    pub mimetype: Option<String>,
    pub loaded: bool,
    pub focus_id: Option<i32>,
}

/// One `AXNodeData` from an update.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct AxNodeData {
    /// Chromium object id; `0` when CEF omitted it, negative for text leaves.
    pub id: i32,
    /// Chromium role string, for example `"rootWebArea"` or `"button"`.
    pub role: String,
    /// State strings, for example `"focusable"`, `"focused"`, `"editable"`.
    pub states: Vec<String>,
    /// Bounds in Chromium AX coordinates.
    pub bounds: AxRect,
    /// Node whose coordinates `bounds` are relative to.
    pub offset_container_id: Option<i32>,
    /// Serialized transform, when the node has a non-identity one.
    pub transform: Option<String>,
    pub child_ids: Vec<i32>,
    /// Actions Chromium reports the node as supporting.
    pub actions: Vec<String>,
    /// Typed attributes; `name`, `value` and `checked` live here.
    pub attributes: BTreeMap<String, AxValue>,
}

impl AxNodeData {
    /// One string attribute, for example `name`.
    pub fn attribute(&self, key: &str) -> Option<&str> {
        match self.attributes.get(key) {
            Some(AxValue::Text(text)) => Some(text),
            _ => None,
        }
    }

    /// One integer attribute, for example `hierarchicalLevel`.
    pub fn int_attribute(&self, key: &str) -> Option<i64> {
        match self.attributes.get(key) {
            Some(AxValue::Int(value)) => Some(*value),
            _ => None,
        }
    }

    /// One boolean attribute.
    pub fn bool_attribute(&self, key: &str) -> Option<bool> {
        match self.attributes.get(key) {
            Some(AxValue::Bool(value)) => Some(*value),
            _ => None,
        }
    }

    pub fn has_state(&self, state: &str) -> bool {
        self.states.iter().any(|candidate| candidate == state)
    }

    pub fn has_action(&self, action: &str) -> bool {
        self.actions.iter().any(|candidate| candidate == action)
    }
}

/// One attribute value, in the type CEF serialized it.
#[derive(Clone, Debug, PartialEq)]
pub enum AxValue {
    Int(i64),
    Bool(bool),
    Float(f64),
    Text(String),
    /// A list attribute; CEF only emits string lists here (`markerTypes`, and
    /// the text-style list).
    List(Vec<String>),
}

/// Chromium AX bounds in CSS pixels.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct AxRect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl AxRect {
    pub fn is_finite(&self) -> bool {
        self.x.is_finite()
            && self.y.is_finite()
            && self.width.is_finite()
            && self.height.is_finite()
    }

    /// The rectangle with a non-negative extent, as the platform adapters want.
    pub fn normalized(&self) -> Self {
        let x = if self.width < 0.0 {
            self.x + self.width
        } else {
            self.x
        };
        let y = if self.height < 0.0 {
            self.y + self.height
        } else {
            self.y
        };
        Self {
            x,
            y,
            width: self.width.abs(),
            height: self.height.abs(),
        }
    }

    pub fn center(&self) -> (f64, f64) {
        let rect = self.normalized();
        (rect.x + rect.width / 2.0, rect.y + rect.height / 2.0)
    }
}

/// Most location-only changes kept from one payload.
pub const MAX_AX_LOCATIONS: usize = 512;
/// Most location payloads retained between takes; the oldest falls off.
pub const MAX_AX_QUEUED_LOCATIONS: usize = 16;

/// One node whose position changed without its content changing.
///
/// CEF sends these from `AXLocationAndScrollUpdates` as a list of
/// `{ "id", "ax_tree_id", "new_location": { "bounds", "offset_container_id"? } }`.
/// A scroll is usually a batch of them. The host keeps each node's full data,
/// because the accessibility adapter needs a whole node, not a rectangle.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct AxLocationChange {
    pub ax_tree_id: String,
    pub id: i32,
    pub bounds: AxRect,
    pub offset_container_id: Option<i32>,
}
