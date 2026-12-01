//! CEF accessibility trees grafted into Rune's own tree.
//!
//! A windowless page draws into a Rune surface, so Rune owns the window's
//! accessibility adapter and the page has to appear as a subtree of the pane's
//! element. CEF computes the page tree in TreeOnly mode and hands it over as
//! `AXTreeUpdate` payloads; [`OsrA11y`] mirrors them as AccessKit trees grafted
//! under the pane key, and routes the platform adapter's actions back as CEF
//! off-screen input.
//!
//! CEF runs no accessibility actions itself: its handler is one-way. A click
//! therefore becomes a press and release at the node's reported bounds, which
//! is how Chromium focuses, activates and selects when a real pointer does it.
//!
//! Bounds are used as reported. Root nodes carry page coordinates, but a node
//! with an `offset_container_id` is relative to that container; the ancestors'
//! offsets are not added yet, which is why a nested frame's inner nodes can sit
//! at the wrong place until that is implemented.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::sync::{Arc, Mutex};

use accesskit::{
    Action, ActionRequest, Node as AkNode, NodeId, Rect, Role, Toggled, TreeId, TreeInfo,
    TreeUpdate, Uuid,
};
use crab_cef::runtime::{BrowserId, CefRuntime};
use crab_cef::{AxNodeData, AxRect, AxTreeUpdate, OsrMouseButton, OsrMouseEvent};
use rune::Tx;

use crate::page_surface::page_key;
use crate::{SidebarItemID, State};

/// How far one accessibility scroll action moves the page, in CSS pixels.
const ACTION_SCROLL_STEP: f64 = 100.0;

/// `CRAB_OSR_A11Y_LOG=1`: report grafts, updates and actions on stderr.
///
/// Rune's adapter only talks to the tree while an assistive client listens, so
/// the app's own receipt is what proves a page reached the transaction.
fn log() -> bool {
    static ON: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *ON.get_or_init(|| std::env::var_os("CRAB_OSR_A11Y_LOG").is_some_and(|value| value != "0"))
}

/// The grafted trees for one window, and the actions aimed at them.
#[derive(Default)]
pub(super) struct OsrA11y {
    /// One entry per windowless browser whose tree is grafted.
    trees: BTreeMap<BrowserId, Graft>,
    /// Actions the platform adapter heard, until the next poll applies them.
    actions: Arc<Mutex<Vec<(TreeId, ActionRequest)>>>,
    /// Tree ids the action handler knows, to name the page it should drive.
    by_tree: HashMap<TreeId, BrowserId>,
    /// Set once the runtime carries an action handler.
    handler_installed: bool,
    /// Browsers CEF is already computing a tree for, so the opt-in happens once.
    enabled: BTreeSet<BrowserId>,
    /// The next synthetic tree id, so a new document never reuses one.
    next_tree: u128,
}

/// One page's grafted tree.
struct Graft {
    /// CEF's renderer tree id; a navigation replaces it.
    ax_tree_id: String,
    tree: TreeId,
    root: NodeId,
    /// The node the adapter's focus sits on, so incremental updates can repeat it.
    focus: NodeId,
    /// Where each node is on the page, for action mapping.
    bounds: HashMap<NodeId, AxRect>,
    /// Whether the adapter has the tree's root yet. Only the first update of a
    /// tree may carry `TreeInfo`.
    seeded: bool,
    /// The tree's nodes as CEF last described them. Location-only payloads carry
    /// a rectangle and nothing else, and the adapter takes whole nodes, so the
    /// mirror is what lets a scroll update keep a node's role and name.
    nodes: HashMap<NodeId, AxNodeData>,
}

impl OsrA11y {
    pub(super) fn new() -> Self {
        Self::default()
    }

    /// Mirror every captured update into the pane's graft and apply any actions
    /// the adapter asked for. Returns whether anything reached the tree.
    pub(super) fn poll(
        &mut self,
        browsers: &BTreeMap<SidebarItemID, BrowserId>,
        surfaces: &BTreeMap<SidebarItemID, crate::osr_surface::OsrSurface>,
        runtime: &mut CefRuntime,
        tx: &mut Tx,
    ) -> bool {
        let windowless = browsers
            .iter()
            .filter(|(item, _)| surfaces.contains_key(*item))
            .map(|(item, browser)| (item.clone(), *browser))
            .collect::<BTreeMap<_, _>>();
        let live = windowless.values().copied().collect::<BTreeSet<_>>();

        let mut changed = false;
        // A closed tab's tree is ungrafted before anything else so a later tab
        // with a reused key cannot inherit it.
        let closed = self
            .trees
            .keys()
            .filter(|browser| !live.contains(browser))
            .copied()
            .collect::<Vec<_>>();
        for browser in closed {
            if let Some(graft) = self.trees.remove(&browser) {
                self.by_tree.remove(&graft.tree);
                tx.a11y_ungraft(graft.tree);
                changed = true;
            }
            let _ = runtime.disable_accessibility(browser);
            self.enabled.remove(&browser);
        }

        // CEF computes a page tree only once asked; the graft below is empty
        // until it does. Enabling per browser keeps windowed pages on CEF's
        // default platform accessibility.
        for browser in &live {
            if self.enabled.insert(*browser) {
                if let Err(error) = runtime.enable_accessibility(*browser) {
                    eprintln!(
                        "crab-app: a11y: browser {} cannot capture a tree: {error}",
                        browser.0
                    );
                }
            }
        }

        let updates = runtime.take_accessibility_updates(None);
        for (browser, update) in updates {
            let Some(item) = windowless
                .iter()
                .find(|(_, id)| **id == browser)
                .map(|(item, _)| item.clone())
            else {
                continue;
            };
            if self.graft(browser, &item, &update, tx) {
                changed = true;
            }
        }

        for (browser, changes) in runtime.take_accessibility_locations(None) {
            if self.apply_locations(browser, changes, tx) {
                changed = true;
            }
        }

        if self.apply_actions(runtime) {
            changed = true;
        }
        changed
    }

    /// Patch the nodes a location-only payload moved and hand them to the
    /// adapter again. Returns whether anything was sent.
    fn apply_locations(
        &mut self,
        browser: BrowserId,
        changes: Vec<crab_cef::AxLocationChange>,
        tx: &mut Tx,
    ) -> bool {
        let Some(graft) = self.trees.get_mut(&browser) else {
            return false;
        };
        let mut nodes = Vec::new();
        for change in changes {
            if change.ax_tree_id != graft.ax_tree_id || change.id == 0 {
                continue;
            }
            let id = node_id(change.id);
            let Some(data) = graft.nodes.get_mut(&id) else {
                continue;
            };
            data.bounds = change.bounds;
            data.offset_container_id = change.offset_container_id;
            let data = data.clone();
            let rect = absolute_bounds(&data, &graft.nodes);
            graft.bounds.insert(id, rect);
            nodes.push((id, build_node(&data, &graft.nodes)));
        }
        if nodes.is_empty() {
            return false;
        }
        if log() {
            eprintln!(
                "crab-app: a11y: location browser={} nodes={}",
                browser.0,
                nodes.len()
            );
        }
        tx.a11y_subtree(TreeUpdate {
            nodes,
            tree: None,
            tree_id: graft.tree,
            focus: graft.focus,
        });
        true
    }

    /// Place or feed one page's tree. Returns whether the transaction changed.
    fn graft(
        &mut self,
        browser: BrowserId,
        item: &SidebarItemID,
        update: &AxTreeUpdate,
        tx: &mut Tx,
    ) -> bool {
        if let Some(graft) = self.trees.get(&browser) {
            if graft.ax_tree_id != update.ax_tree_id {
                // A navigation gives the page a new renderer tree; the old one
                // must leave the adapter before the new one arrives.
                let old = self.trees.remove(&browser).expect("just matched");
                self.by_tree.remove(&old.tree);
                tx.a11y_ungraft(old.tree);
            }
        }
        if !self.trees.contains_key(&browser) {
            let Some(root) = update.root_id.filter(|id| *id != 0) else {
                // The first update of a tree always names its root; anything
                // else is an incremental update for a tree we never placed.
                return false;
            };
            self.next_tree = self.next_tree.wrapping_add(1);
            let tree = TreeId(Uuid::from_u128(
                0xC0AB_B000_0000_4000_8000_0000_0000_0000u128.wrapping_add(self.next_tree),
            ));
            let root = node_id(root);
            self.trees.insert(
                browser,
                Graft {
                    ax_tree_id: update.ax_tree_id.clone(),
                    tree,
                    root,
                    focus: root,
                    bounds: HashMap::new(),
                    seeded: false,
                    nodes: HashMap::new(),
                },
            );
            self.by_tree.insert(tree, browser);
            tx.a11y_graft(&page_key(item), tree);
            self.install_handler(tx);
            if log() {
                eprintln!(
                    "crab-app: a11y: graft item={} browser={} ax_tree_id={} tree={:?}",
                    item.as_str(),
                    browser.0,
                    update.ax_tree_id,
                    tree.0
                );
            }
        }

        let Some(graft) = self.trees.get_mut(&browser) else {
            return false;
        };
        if let Some(focus) = update
            .tree_data
            .as_ref()
            .and_then(|data| data.focus_id)
            .map(node_id)
        {
            graft.focus = focus;
        }
        if let Some(cleared) = update.node_id_to_clear {
            prune_mirror(&mut graft.nodes, node_id(cleared));
        }
        for data in &update.nodes {
            if data.id != 0 {
                graft.nodes.insert(node_id(data.id), data.clone());
            }
        }
        if graft.nodes.len() > MAX_MIRRORED_NODES {
            // Tracking removals precisely is not worth it; the next full update
            // refills the mirror, and until then bounds fall back to what CEF
            // reported.
            graft.nodes.clear();
        }
        let (converted, bounds) = convert(update, graft.tree, graft.focus, &graft.nodes);
        for (node, rect) in bounds {
            graft.bounds.insert(node, rect);
        }
        if converted.nodes.is_empty() {
            return false;
        }
        // The first update of a freshly grafted tree carries the tree info; a
        // later one must not repeat it, or the adapter re-roots mid-document.
        let first = !std::mem::replace(&mut graft.seeded, true);
        let converted = TreeUpdate {
            tree: first.then_some(TreeInfo {
                root: graft.root,
                toolkit_name: Some("CEF".into()),
                toolkit_version: None,
            }),
            ..converted
        };
        if log() {
            let labelled = converted
                .nodes
                .iter()
                .filter(|(_, node)| node.label().is_some())
                .count();
            eprintln!(
                "crab-app: a11y: update item={} browser={} nodes={} labelled={} root={} seeded={}",
                page_key(item),
                browser.0,
                converted.nodes.len(),
                labelled,
                graft.root.0,
                first
            );
        }
        tx.a11y_subtree(converted);
        true
    }

    /// Install the one action handler the runtime keeps. It reports the tree it
    /// heard the action on; the poll resolves that to a page.
    fn install_handler(&mut self, tx: &mut Tx) {
        if self.handler_installed {
            return;
        }
        self.handler_installed = true;
        let actions = Arc::clone(&self.actions);
        tx.a11y_action_handler(Box::new(move |tree, request| {
            if log() {
                eprintln!(
                    "crab-app: a11y: heard {:?} on node {} in tree {:?}",
                    request.action, request.target_node.0, tree.0
                );
            }
            actions
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .push((tree, request));
        }));
    }

    /// Apply what the adapter asked for. Returns whether any action was sent.
    fn apply_actions(&mut self, runtime: &mut CefRuntime) -> bool {
        let queued = {
            let mut actions = self
                .actions
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            std::mem::take(&mut *actions)
        };
        let mut sent = false;
        for (tree, request) in queued {
            let Some(browser) = self.by_tree.get(&tree).copied() else {
                if log() {
                    eprintln!(
                        "crab-app: a11y: action tree {:?} is not a live graft",
                        tree.0
                    );
                }
                continue;
            };
            let Some(graft) = self.trees.get(&browser) else {
                continue;
            };
            // CEF reports accessibility bounds in device pixels; its mouse and wheel events
            // take view DIP, which is what the pane lays out (CSS pixels at zoom 1).
            let scale = runtime
                .osr_viewport(browser)
                .map_or(1.0, |viewport| viewport.device_scale);
            let bounds = graft
                .bounds
                .get(&request.target_node)
                .map(|rect| view_rect(rect, scale));
            let delivered = apply(runtime, browser, request.action, bounds);
            if log() {
                eprintln!(
                    "crab-app: a11y: action browser={} node={} {:?} delivered={delivered}",
                    browser.0, request.target_node.0, request.action
                );
            }
            sent |= delivered;
        }
        sent
    }
}

/// Drop a cleared node and everything below it from the mirror.
fn prune_mirror(nodes: &mut HashMap<NodeId, AxNodeData>, cleared: NodeId) {
    let mut stack = vec![cleared];
    while let Some(id) = stack.pop() {
        if let Some(data) = nodes.remove(&id) {
            stack.extend(
                data.child_ids
                    .iter()
                    .filter(|child| **child != 0)
                    .map(|child| node_id(*child)),
            );
        }
    }
}

/// A rect from device pixels to view DIP, which is what CEF's input events take.
fn view_rect(rect: &AxRect, scale: f64) -> AxRect {
    if !(scale.is_finite() && scale > 0.0) || scale == 1.0 {
        return *rect;
    }
    AxRect {
        x: rect.x / scale,
        y: rect.y / scale,
        width: rect.width / scale,
        height: rect.height / scale,
    }
}

/// One adapter action as CEF input. Actions with no honest mapping report false
/// rather than guessing: a screen reader must not hear a control activate when
/// nothing happened.
fn apply(
    runtime: &mut CefRuntime,
    browser: BrowserId,
    action: Action,
    bounds: Option<AxRect>,
) -> bool {
    let bounds = bounds.filter(|rect| rect.is_finite());
    match action {
        // Chromium focuses, activates and selects on press, which is what a
        // pointer does; there is no action channel back into the renderer.
        Action::Click | Action::Focus => {
            let Some(bounds) = bounds else {
                return false;
            };
            click(runtime, browser, bounds)
        }
        Action::ScrollDown | Action::ScrollUp | Action::ScrollLeft | Action::ScrollRight => {
            let Some(bounds) = bounds else {
                return false;
            };
            let (x, y) = bounds.center();
            let (delta_x, delta_y) = match action {
                Action::ScrollDown => (0.0, ACTION_SCROLL_STEP),
                Action::ScrollUp => (0.0, -ACTION_SCROLL_STEP),
                Action::ScrollRight => (ACTION_SCROLL_STEP, 0.0),
                _ => (-ACTION_SCROLL_STEP, 0.0),
            };
            runtime
                .osr_mouse_wheel(
                    browser,
                    OsrMouseEvent::new(x.round() as i32, y.round() as i32),
                    crab_cef::osr::wheel_delta(delta_x, 1.0),
                    crab_cef::osr::wheel_delta(delta_y, 1.0),
                )
                .is_ok()
        }
        // `SetValue` and the text-selection actions need a selection model the
        // mirror does not carry yet; typing reaches the page through the IME
        // path once a field has focus.
        _ => false,
    }
}

fn click(runtime: &mut CefRuntime, browser: BrowserId, bounds: AxRect) -> bool {
    let (x, y) = bounds.center();
    let event = OsrMouseEvent::new(x.round() as i32, y.round() as i32);
    if log() {
        eprintln!("crab-app: a11y: click at ({}, {})", event.x, event.y);
    }
    // A press lands on whatever the page last hovered, so the pointer moves there first, as
    // the agent path does.
    runtime
        .osr_mouse_move(browser, event, false)
        .and_then(|_| runtime.osr_mouse_click(browser, event, OsrMouseButton::Left, false, 1))
        .and_then(|_| runtime.osr_mouse_click(browser, event, OsrMouseButton::Left, true, 1))
        .is_ok()
}

/// CEF node id to AccessKit node id.
///
/// Chromium ids are renderer-local `int32`s and negative for text leaves, so
/// they are zigzagged into `u64`; id 0 is CEF's "unset" and is dropped.
pub(super) fn node_id(id: i32) -> NodeId {
    let id = i64::from(id);
    NodeId(((id << 1) ^ (id >> 63)) as u64)
}

/// One CEF update as an AccessKit update, with the absolute bounds it implies.
///
/// `mirror` holds the tree's nodes so a node whose bounds are relative to an
/// offset container can be resolved against its ancestors.
pub(super) fn convert(
    update: &AxTreeUpdate,
    tree_id: TreeId,
    focus: NodeId,
    mirror: &HashMap<NodeId, AxNodeData>,
) -> (TreeUpdate, Vec<(NodeId, AxRect)>) {
    let mut nodes = Vec::with_capacity(update.nodes.len());
    let mut bounds = Vec::with_capacity(update.nodes.len());
    for data in &update.nodes {
        let Some((id, node)) = convert_node(data, mirror) else {
            continue;
        };
        bounds.push((id, absolute_bounds(data, mirror)));
        nodes.push((id, node));
    }
    (
        TreeUpdate {
            nodes,
            tree: None,
            tree_id,
            focus,
        },
        bounds,
    )
}

/// A node's bounds in the tree's own coordinate space.
///
/// Chromium reports a node relative to its `offset_container_id` when it has
/// one; those offsets are summed up the chain so the adapter gets coordinates
/// it can place under the pane. A missing ancestor, a cycle or a chain deeper
/// than [`MAX_OFFSET_DEPTH`] stops the walk where it is: a best-effort position
/// still beats dropping the node.
pub(super) fn absolute_bounds(data: &AxNodeData, mirror: &HashMap<NodeId, AxNodeData>) -> AxRect {
    let mut rect = data.bounds.normalized();
    let mut container = data.offset_container_id;
    for _ in 0..MAX_OFFSET_DEPTH {
        let Some(container_id) = container else {
            break;
        };
        let Some(parent) = mirror.get(&node_id(container_id)) else {
            break;
        };
        let parent_bounds = parent.bounds.normalized();
        rect.x += parent_bounds.x;
        rect.y += parent_bounds.y;
        container = parent.offset_container_id;
    }
    rect
}

/// How far an `offset_container_id` chain is followed before giving up.
const MAX_OFFSET_DEPTH: usize = 64;

/// Nodes kept per tree; past this the mirror is dropped and the next full
/// update refills it, which is cheaper than tracking eviction precisely.
pub(super) const MAX_MIRRORED_NODES: usize = 20_000;

/// One CEF node as an AccessKit node, or `None` when CEF omitted its id (an
/// unreferenced node nothing can address).
pub(super) fn convert_node(
    data: &AxNodeData,
    mirror: &HashMap<NodeId, AxNodeData>,
) -> Option<(NodeId, AkNode)> {
    if data.id == 0 {
        return None;
    }
    let id = node_id(data.id);
    let node = build_node(data, mirror);
    Some((id, node))
}

/// One CEF node as an AccessKit node, with its resolved bounds.
fn build_node(data: &AxNodeData, mirror: &HashMap<NodeId, AxNodeData>) -> AkNode {
    let role = role(&data.role);
    let mut node = AkNode::new(role);
    // AccessKit puts a text node's content in `value`; `label` is the accessible name, and a
    // static text with only a label leaves the consumer with text it cannot measure.
    let name = data.attribute("name").filter(|name| !name.is_empty());
    if matches!(role, Role::Label | Role::TextRun) {
        if let Some(text) = name {
            node.set_value(text);
        }
    } else if let Some(name) = name {
        node.set_label(name);
    }
    if let Some(description) = data
        .attribute("description")
        .filter(|text| !text.is_empty())
    {
        node.set_description(description);
    }
    if let Some(value) = data.attribute("value") {
        node.set_value(value);
    }
    if let Some(placeholder) = data
        .attribute("placeholder")
        .filter(|text| !text.is_empty())
    {
        node.set_placeholder(placeholder);
    }
    if let Some(level) = data.int_attribute("hierarchicalLevel") {
        if level > 0 {
            node.set_level(level.saturating_sub(1) as usize);
        }
    }
    if let Some(toggled) = data.attribute("checkedState") {
        match toggled {
            "true" => node.set_toggled(Toggled::True),
            "mixed" => node.set_toggled(Toggled::Mixed),
            "false" => node.set_toggled(Toggled::False),
            _ => {}
        }
    }
    if let Some(state) = data.attribute("invalidState") {
        match state {
            "spelling" => node.set_invalid(accesskit::Invalid::Spelling),
            "grammar" => node.set_invalid(accesskit::Invalid::Grammar),
            "true" => node.set_invalid(accesskit::Invalid::True),
            _ => {}
        }
    }
    if data.has_state("disabled") {
        node.set_disabled();
    }
    if data.has_state("invisible") {
        node.set_hidden();
    }
    if data.has_state("selected") || data.bool_attribute("selected") == Some(true) {
        node.set_selected(true);
    }
    if data.has_state("expanded") {
        node.set_expanded(true);
    }
    if data.has_state("busy") {
        node.set_busy();
    }
    let children = data
        .child_ids
        .iter()
        .filter(|id| **id != 0)
        .map(|id| node_id(*id))
        .collect::<Vec<_>>();
    if !children.is_empty() {
        node.set_children(children);
    }
    if data.bounds.is_finite() {
        let rect = absolute_bounds(data, mirror);
        node.set_bounds(Rect::new(
            rect.x,
            rect.y,
            rect.x + rect.width,
            rect.y + rect.height,
        ));
    }
    // Chromium does not list the actions a role implies: a button reports `actions=[]`, so an
    // AT press would find nothing to do. Roles that are pressable by definition get Click,
    // and a node Chromium marks clickable gets it too.
    let implied_press = matches!(
        role,
        Role::Button
            | Role::Link
            | Role::CheckBox
            | Role::RadioButton
            | Role::Switch
            | Role::MenuItem
            | Role::MenuItemCheckBox
            | Role::MenuItemRadio
            | Role::MenuListOption
            | Role::ListBoxOption
            | Role::Tab
            | Role::TreeItem
            | Role::DisclosureTriangle
    ) || data.bool_attribute("clickable") == Some(true);
    if implied_press {
        node.add_action(Action::Click);
    }
    for action in &data.actions {
        let action = match action.as_str() {
            "click" | "doDefault" | "press" | "longClick" => Action::Click,
            "focus" => Action::Focus,
            "setValue" | "replaceSelectedText" => Action::SetValue,
            "scrollUp" => Action::ScrollUp,
            "scrollDown" => Action::ScrollDown,
            "scrollLeft" => Action::ScrollLeft,
            "scrollRight" => Action::ScrollRight,
            "scrollToMakeVisible" => Action::ScrollIntoView,
            "showContextMenu" => Action::ShowContextMenu,
            _ => continue,
        };
        node.add_action(action);
    }
    node
}

/// Chromium's role string as an AccessKit role.
///
/// The names are the strings `ui::ToString(ax::mojom::Role)` returns; an
/// unmapped role becomes a generic container so the subtree below it still
/// reaches the reader.
pub(super) fn role(cef: &str) -> Role {
    match cef {
        "abbr" => Role::Abbr,
        "alert" => Role::Alert,
        "alertDialog" => Role::AlertDialog,
        "application" => Role::Application,
        "article" => Role::Article,
        "audio" => Role::Audio,
        "banner" => Role::Banner,
        "blockquote" => Role::Blockquote,
        "button" => Role::Button,
        "canvas" => Role::Canvas,
        "caption" => Role::Caption,
        "cell" => Role::Cell,
        "checkBox" => Role::CheckBox,
        "columnHeader" => Role::ColumnHeader,
        "comboBoxMenuButton" | "comboBoxSelect" | "popUpButton" => Role::ComboBox,
        "complementary" => Role::Complementary,
        "contentInfo" => Role::ContentInfo,
        "date" => Role::DateInput,
        "definition" => Role::Definition,
        "descriptionList" => Role::DescriptionList,
        "details" => Role::Details,
        "dialog" => Role::Dialog,
        "disclosureTriangle" | "disclosureTriangleGrouped" => Role::DisclosureTriangle,
        "document" | "rootWebArea" => Role::Document,
        "emphasis" => Role::Emphasis,
        "figure" => Role::Figure,
        "figcaption" => Role::FigureCaption,
        "footer" => Role::Footer,
        "form" => Role::Form,
        "genericContainer" => Role::GenericContainer,
        "grid" => Role::Grid,
        "group" => Role::Group,
        "header" => Role::Header,
        "heading" => Role::Heading,
        "iframe" => Role::Iframe,
        "iframePresentational" => Role::IframePresentational,
        "image" | "svgRoot" => Role::Image,
        "imeCandidate" => Role::ImeCandidate,
        // One box per line of a static text. Its text is the parent's `value`, and an
        // AccessKit text run also needs character lengths this mirror does not build, so it
        // stays a transparent container: nothing is read twice and no node is malformed.
        "inlineTextBox" => Role::GenericContainer,
        "labelText" => Role::Label,
        "layoutTable" => Role::LayoutTable,
        "layoutTableCell" => Role::LayoutTableCell,
        "layoutTableRow" => Role::LayoutTableRow,
        "legend" => Role::Legend,
        "lineBreak" => Role::LineBreak,
        "link" => Role::Link,
        "list" => Role::List,
        "listBox" => Role::ListBox,
        "listBoxOption" => Role::ListBoxOption,
        "listItem" => Role::ListItem,
        "listMarker" => Role::ListMarker,
        "main" => Role::Main,
        "mark" => Role::Mark,
        "math" => Role::Math,
        "menu" => Role::Menu,
        "menuBar" => Role::MenuBar,
        "menuItem" => Role::MenuItem,
        "menuItemCheckBox" => Role::MenuItemCheckBox,
        "menuItemRadio" => Role::MenuItemRadio,
        "menuListOption" => Role::MenuListOption,
        "menuListPopup" => Role::MenuListPopup,
        "meter" => Role::Meter,
        "navigation" => Role::Navigation,
        "note" => Role::Note,
        "pane" => Role::Pane,
        "paragraph" => Role::Paragraph,
        "progressIndicator" => Role::ProgressIndicator,
        "radioButton" => Role::RadioButton,
        "region" => Role::Region,
        "row" => Role::Row,
        "rowGroup" => Role::RowGroup,
        "rowHeader" => Role::RowHeader,
        "scrollBar" => Role::ScrollBar,
        "search" => Role::Search,
        "searchBox" => Role::SearchInput,
        "section" => Role::Section,
        "slider" => Role::Slider,
        "spinButton" => Role::SpinButton,
        "staticText" => Role::Label,
        "status" => Role::Status,
        "strong" => Role::Strong,
        "switch" => Role::Switch,
        "tab" => Role::Tab,
        "tabList" => Role::TabList,
        "tabPanel" => Role::TabPanel,
        "table" => Role::Table,
        "term" => Role::Term,
        "textField" => Role::TextInput,
        "textFieldWithComboBox" => Role::EditableComboBox,
        "time" => Role::Time,
        "tooltip" => Role::Tooltip,
        "tree" => Role::Tree,
        "treeGrid" => Role::TreeGrid,
        "treeItem" => Role::TreeItem,
        "video" => Role::Video,
        "window" => Role::Window,
        "none" => Role::GenericContainer,
        _ => {
            log_unknown_role(cef);
            Role::GenericContainer
        }
    }
}

/// Report a Chromium role with no AccessKit counterpart once per process: the
/// fallback keeps the subtree readable, and the line says what to map next.
fn log_unknown_role(cef: &str) {
    static SEEN: std::sync::OnceLock<Mutex<BTreeSet<String>>> = std::sync::OnceLock::new();
    let mut seen = SEEN
        .get_or_init(Default::default)
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if seen.insert(cef.to_owned()) {
        eprintln!(
            "crab-app: a11y: Chromium role {cef:?} has no AccessKit counterpart; generic container"
        );
    }
}

/// Mirror the current panes. Called from the frame poll, after CEF has pumped.
pub(super) fn poll(state: &mut State, runtime: &mut CefRuntime, tx: &mut Tx) -> bool {
    state
        .ui
        .osr_a11y
        .poll(&state.ui.browsers, &state.ui.osr_surfaces, runtime, tx)
}

#[cfg(test)]
mod tests {
    use super::*;
    use accesskit::Role;
    use crab_cef::{AxNodeData, AxTreeData};

    fn node(id: i32, role: &str) -> AxNodeData {
        AxNodeData {
            id,
            role: role.to_owned(),
            ..Default::default()
        }
    }

    #[test]
    fn cef_node_ids_map_to_distinct_accesskit_ids() {
        let ids = [-7, -1, 1, 2, 4096, 1_000_000].map(node_id);
        let mut unique = ids.to_vec();
        unique.sort_by_key(|id| id.0);
        unique.dedup();
        assert_eq!(unique.len(), ids.len(), "the mapping is injective");
        assert_ne!(node_id(0), node_id(1));
    }

    #[test]
    fn a_page_mirrors_roles_names_bounds_and_children() {
        let mut root = node(1, "rootWebArea");
        root.child_ids = vec![2];
        let mut heading = node(2, "heading");
        heading
            .attributes
            .insert("name".into(), crab_cef::AxValue::Text("Welcome".into()));
        heading
            .attributes
            .insert("hierarchicalLevel".into(), crab_cef::AxValue::Int(1));
        heading.child_ids = vec![3];
        heading.bounds = AxRect {
            x: 8.0,
            y: 16.0,
            width: 200.0,
            height: 32.0,
        };
        let mut button = node(3, "button");
        button
            .attributes
            .insert("name".into(), crab_cef::AxValue::Text("Sign in".into()));
        button.actions = vec!["click".into(), "focus".into()];
        button.states = vec!["enabled".into()];
        let update = AxTreeUpdate {
            ax_tree_id: "tree-1".into(),
            root_id: Some(1),
            tree_data: Some(AxTreeData {
                focus_id: Some(3),
                ..Default::default()
            }),
            nodes: vec![root, heading, button],
            ..Default::default()
        };
        let tree = TreeId(Uuid::from_u128(9));
        let mirror = update
            .nodes
            .iter()
            .filter(|node| node.id != 0)
            .map(|node| (node_id(node.id), node.clone()))
            .collect::<HashMap<_, _>>();
        let (converted, bounds) = convert(&update, tree, node_id(3), &mirror);
        assert_eq!(converted.tree_id, tree);
        assert_eq!(converted.focus, node_id(3));
        assert_eq!(converted.nodes.len(), 3);
        let (_, root_node) = &converted.nodes[0];
        assert_eq!(root_node.role(), Role::Document);
        assert_eq!(root_node.children(), [node_id(2)]);
        let (_, heading_node) = &converted.nodes[1];
        assert_eq!(heading_node.role(), Role::Heading);
        assert_eq!(heading_node.label().as_deref(), Some("Welcome"));
        assert_eq!(
            heading_node.level(),
            Some(0),
            "aria-level one is zero-based here"
        );
        assert_eq!(
            heading_node.bounds(),
            Some(Rect::new(8.0, 16.0, 208.0, 48.0))
        );
        let (_, button_node) = &converted.nodes[2];
        assert_eq!(button_node.label().as_deref(), Some("Sign in"));
        assert!(button_node.supports_action(Action::Click));
        assert!(button_node.supports_action(Action::Focus));
        assert_eq!(bounds.len(), 3);
    }

    #[test]
    fn a_toggled_checkbox_and_a_hidden_node_keep_their_state() {
        let mut checkbox = node(4, "checkBox");
        checkbox.attributes.insert(
            "checkedState".into(),
            crab_cef::AxValue::Text("mixed".into()),
        );
        checkbox.states = vec!["focusable".into()];
        let mut hidden = node(5, "staticText");
        hidden.states = vec!["invisible".into()];
        hidden
            .attributes
            .insert("name".into(), crab_cef::AxValue::Text("off screen".into()));
        let (_, checkbox_node) = convert_node(&checkbox, &HashMap::new()).unwrap();
        assert_eq!(checkbox_node.role(), Role::CheckBox);
        assert_eq!(checkbox_node.toggled(), Some(Toggled::Mixed));
        let (_, hidden_node) = convert_node(&hidden, &HashMap::new()).unwrap();
        assert!(hidden_node.is_hidden());
    }

    #[test]
    fn device_pixel_bounds_become_view_dip_for_input() {
        let rect = AxRect {
            x: 73.0,
            y: 154.0,
            width: 57.0,
            height: 21.0,
        };
        let dip = view_rect(&rect, 2.0);
        assert_eq!((dip.x, dip.y), (36.5, 77.0));
        assert_eq!((dip.width, dip.height), (28.5, 10.5));
        assert_eq!(view_rect(&rect, 1.0), rect, "scale 1 is a no-op");
        assert_eq!(
            view_rect(&rect, 0.0),
            rect,
            "a broken scale must not divide by zero"
        );
    }

    #[test]
    fn a_pressable_role_gets_click_even_when_cef_lists_no_actions() {
        let mut button = node(7, "button");
        button
            .attributes
            .insert("name".into(), crab_cef::AxValue::Text("Sign in".into()));
        assert!(
            button.actions.is_empty(),
            "CEF reports no actions for a button"
        );
        let (_, converted) = convert_node(&button, &HashMap::new()).unwrap();
        assert!(
            converted.supports_action(Action::Click),
            "a button is pressable by role"
        );
        let (_, text) = convert_node(&node(8, "staticText"), &HashMap::new()).unwrap();
        assert!(!text.supports_action(Action::Click), "text is not");
    }

    #[test]
    fn a_static_text_puts_its_text_in_value_not_label() {
        let mut text = node(6, "staticText");
        text.attributes
            .insert("name".into(), crab_cef::AxValue::Text("Hello".into()));
        let (_, converted) = convert_node(&text, &HashMap::new()).unwrap();
        assert_eq!(converted.role(), Role::Label);
        assert_eq!(
            converted.value(),
            Some("Hello"),
            "text content belongs in value"
        );
        assert_eq!(
            converted.label(),
            None,
            "a label here would be a second name"
        );
    }

    #[test]
    fn a_node_cef_left_unidentified_is_dropped() {
        assert!(convert_node(&node(0, "genericContainer"), &HashMap::new()).is_none());
    }

    #[test]
    fn bounds_relative_to_an_offset_container_are_summed_up_the_chain() {
        let mut root = node(1, "rootWebArea");
        root.bounds = AxRect {
            x: 0.0,
            y: -120.0,
            width: 800.0,
            height: 600.0,
        };
        let mut scroller = node(2, "genericContainer");
        scroller.bounds = AxRect {
            x: 10.0,
            y: 20.0,
            width: 400.0,
            height: 300.0,
        };
        scroller.offset_container_id = Some(1);
        let mut child = node(3, "button");
        child.bounds = AxRect {
            x: 5.0,
            y: 7.0,
            width: 10.0,
            height: 10.0,
        };
        child.offset_container_id = Some(2);
        let mirror = [root, scroller, child]
            .into_iter()
            .map(|data| (node_id(data.id), data))
            .collect::<HashMap<_, _>>();
        let resolved = absolute_bounds(&mirror[&node_id(3)], &mirror);
        assert_eq!(resolved.x, 15.0);
        assert_eq!(
            resolved.y, -93.0,
            "the scroller and the scrolled root both add"
        );
    }

    #[test]
    fn a_cleared_node_takes_its_descendants_out_of_the_mirror() {
        let mut parent = node(1, "genericContainer");
        parent.child_ids = vec![2];
        let mut child = node(2, "button");
        child.child_ids = vec![3];
        let leaf = node(3, "staticText");
        let mut mirror = [parent, child, leaf]
            .into_iter()
            .map(|data| (node_id(data.id), data))
            .collect::<HashMap<_, _>>();
        prune_mirror(&mut mirror, node_id(1));
        assert!(mirror.is_empty(), "the whole subtree goes");
    }

    #[test]
    fn an_unmapped_role_stays_reachable_as_a_container() {
        assert_eq!(role("rootWebArea"), Role::Document);
        assert_eq!(role("textFieldWithComboBox"), Role::EditableComboBox);
        assert_eq!(role("madeUpRole"), Role::GenericContainer);
    }
}
