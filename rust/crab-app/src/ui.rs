//! The CrabScape component kit.
//!
//! Mirrors the component names and variants of CHS's
//! `@chester-hill-solutions/ui-kit` (Button, ButtonSize, StatusBadge, Empty, PageSection,
//! SearchField, nav rows, toolbar), implemented on the pinned `rune-kit`. One vocabulary across
//! the web products and the desktop browser; the Harbour `Kit` supplies the tokens.
//!
//! Components build an `El`; call sites attach handlers to it, exactly as with `rune-kit`.

use rune::{El, TextEdit, col, el, row, text};
use rune_kit::{Button as KitButton, ButtonVariant as KitVariant, ControlSize, SegmentedControl};

use crate::harbour;

// The sidebar is CHS's `sidebar` component; re-exported so call sites use one vocabulary.
pub use rune_kit::shell::{Sidebar, SidebarRow, SidebarSection};

// ---------------------------------------------------------------------------------------------
// Button
// ---------------------------------------------------------------------------------------------

/// CHS `buttonVariants.variant`.
/// CHS's full button vocabulary. A desktop surface may not use every variant yet; they stay so
/// the two kits name the same set.
#[allow(dead_code)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum ButtonVariant {
    /// The primary action (CHS `default`): the accent fill.
    #[default]
    Default,
    Outline,
    Secondary,
    Ghost,
    Destructive,
    DestructiveOutline,
    Link,
}

/// CHS `buttonVariants.size`, in the same 24 / 28 / 32 / 36 / 44 scale.
#[allow(dead_code)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum ButtonSize {
    Xs,
    Sm,
    #[default]
    Default,
    Lg,
    Touch,
}

pub struct Button {
    label: String,
    variant: ButtonVariant,
    size: ButtonSize,
    enabled: bool,
    pending: bool,
    icon: Option<&'static rune::Icon>,
    width: Option<f32>,
}

impl Button {
    pub fn new(label: impl Into<String>) -> Button {
        Button {
            label: label.into(),
            variant: ButtonVariant::Default,
            size: ButtonSize::Default,
            enabled: true,
            pending: false,
            icon: None,
            width: None,
        }
    }

    pub fn icon(mut self, icon: &'static rune::Icon) -> Button {
        self.icon = Some(icon);
        self
    }

    pub fn variant(mut self, variant: ButtonVariant) -> Button {
        self.variant = variant;
        self
    }

    pub fn size(mut self, size: ButtonSize) -> Button {
        self.size = size;
        self
    }

    pub fn enabled(mut self, enabled: bool) -> Button {
        self.enabled = enabled;
        self
    }

    /// CHS `pending`: a spinner in place of the label's leading space, and no second press.
    #[allow(dead_code)]
    pub fn pending(mut self, pending: bool) -> Button {
        self.pending = pending;
        self
    }

    pub fn width(mut self, width: f32) -> Button {
        self.width = Some(width);
        self
    }

    pub fn build(self) -> El {
        let variant = match self.variant {
            ButtonVariant::Default => KitVariant::Submit,
            ButtonVariant::Outline => KitVariant::Outline,
            ButtonVariant::Secondary => KitVariant::Neutral,
            ButtonVariant::Ghost | ButtonVariant::Link => KitVariant::GhostMuted,
            ButtonVariant::Destructive | ButtonVariant::DestructiveOutline => KitVariant::Danger,
        };
        let mut button = KitButton::new(self.label.clone()).variant(variant);
        if let Some(icon) = self.icon {
            button = button.icon(icon);
        }
        // CHS's heights are 24 / 28 / 32 / 36 / 44. The kit's deprecated Legacy names are exactly
        // that scale (Small 24, Normal 28, Large 32); using them keeps the two kits identical here.
        #[allow(deprecated)]
        {
            button = match self.size {
                ButtonSize::Xs => button.control_size(ControlSize::Regular),
                ButtonSize::Sm => button.control_size(ControlSize::Large),
                ButtonSize::Default => button.size(rune_kit::ButtonSize::Large),
                ButtonSize::Lg => button.control_size(ControlSize::ExtraLarge),
                ButtonSize::Touch => button.control_size(ControlSize::ExtraLarge),
            };
        }
        if self.pending {
            let label = self.label.clone();
            button = button.disabled(true).label_with(move |font, ink| {
                row()
                    .gap(6.0)
                    .center_y()
                    .child(
                        rune_kit::Spinner::new()
                            .size(14.0)
                            .color(ink)
                            .build(harbour::kit()),
                    )
                    .child(text(label).font(font).color(ink))
            });
        } else {
            button = button.disabled(!self.enabled);
        }
        let mut e = button.build(harbour::kit());
        if let Some(width) = self.width {
            e = e.w(width);
        }
        if self.size == ButtonSize::Touch {
            e = e.h(44.0);
        }
        e
    }
}

/// A rail destination: a square icon tile with a selected accent fill.
///
/// The approved mockup's outer rail is this component at 32 pt, blue when its surface is the one
/// showing. It is CHS's icon button with the rail's selected treatment.
pub struct RailItem {
    icon: &'static rune::Icon,
    label: String,
    selected: bool,
    enabled: bool,
}

impl RailItem {
    pub fn new(icon: &'static rune::Icon, label: impl Into<String>) -> RailItem {
        RailItem {
            icon,
            label: label.into(),
            selected: false,
            enabled: true,
        }
    }

    pub fn selected(mut self, selected: bool) -> RailItem {
        self.selected = selected;
        self
    }

    pub fn enabled(mut self, enabled: bool) -> RailItem {
        self.enabled = enabled;
        self
    }

    pub fn build(self) -> El {
        let k = harbour::kit();
        let ink = if self.selected {
            rune::Color::WHITE
        } else {
            k.c.icon_muted
        };
        el().role("button")
            .label(self.label)
            .focusable(self.enabled)
            .focus_ring(2.0, 2.0, k.c.border_focus)
            .size(32.0, 32.0)
            .radius(6.0)
            .center()
            .fill(if self.selected {
                k.c.bg_accent
            } else {
                rune::Color::TRANSPARENT
            })
            .hover(k.c.hover)
            .press(k.c.pressed)
            .disabled(!self.enabled)
            .child(rune::icon(self.icon, 16.0).color(ink).a11y_hidden())
    }
}

// ---------------------------------------------------------------------------------------------
// StatusBadge
// ---------------------------------------------------------------------------------------------

/// CHS `StatusTone`.
#[allow(dead_code)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum StatusTone {
    #[default]
    Muted,
    Ok,
    Warn,
    Danger,
    Action,
    Accent,
}

/// CHS `DEFAULT_STATUS_TONES`, kept in sync with the web kit.
#[allow(dead_code)]
pub fn status_tone(status: &str) -> StatusTone {
    match status.to_ascii_lowercase().as_str() {
        "draft" | "cancelled" | "info" => StatusTone::Muted,
        "planned" | "running" | "open" => StatusTone::Action,
        "provisioning" | "pending" | "in_progress" | "warn" => StatusTone::Warn,
        "blocked" | "failed" | "fail" => StatusTone::Danger,
        "ready_for_handoff" => StatusTone::Accent,
        "launched" | "completed" | "done" | "pass" | "ok" | "ready" => StatusTone::Ok,
        _ => StatusTone::Muted,
    }
}

pub struct StatusBadge {
    label: String,
    tone: StatusTone,
}

impl StatusBadge {
    pub fn new(label: impl Into<String>) -> StatusBadge {
        StatusBadge {
            label: label.into(),
            tone: StatusTone::Muted,
        }
    }

    #[allow(dead_code)]
    pub fn tone(mut self, tone: StatusTone) -> StatusBadge {
        self.tone = tone;
        self
    }

    /// Take the tone from the status string, as CHS's `status` prop does.
    #[allow(dead_code)]
    pub fn status(self, status: &str) -> StatusBadge {
        self.tone(status_tone(status))
    }

    pub fn build(self) -> El {
        let k = harbour::kit();
        let (bg, fg) = match self.tone {
            StatusTone::Muted => (k.c.layer_02, k.c.text_muted),
            StatusTone::Ok => (k.c.success.bg, k.c.success.fg),
            StatusTone::Warn => (k.c.warning.bg, k.c.warning.fg),
            StatusTone::Danger => (k.c.danger.bg, k.c.danger.fg),
            StatusTone::Action => (k.c.info.bg, k.c.info.fg),
            StatusTone::Accent => (k.c.bg_accent.alpha(0.15), k.c.text_accent),
        };
        row()
            .role("status")
            .label(self.label.clone())
            .h(20.0)
            .px(7.0)
            .radius(4.0)
            .fill(bg)
            .center_y()
            .child(text(self.label).color(fg))
    }
}

// ---------------------------------------------------------------------------------------------
// Empty
// ---------------------------------------------------------------------------------------------

/// CHS `Empty`: a dashed surface with a title, one line of explanation and an optional action.
pub struct Empty {
    title: String,
    description: Option<String>,
    action: Option<El>,
}

impl Empty {
    pub fn new(title: impl Into<String>) -> Empty {
        Empty {
            title: title.into(),
            description: None,
            action: None,
        }
    }

    pub fn description(mut self, description: impl Into<String>) -> Empty {
        self.description = Some(description.into());
        self
    }

    #[allow(dead_code)]
    pub fn action(mut self, action: El) -> Empty {
        self.action = Some(action);
        self
    }

    pub fn build(self) -> El {
        let k = harbour::kit();
        let mut body = col()
            .w_full()
            .gap(6.0)
            .padding(20.0)
            .radius(8.0)
            .border(1.0, k.c.border_muted)
            .center()
            .child(text(self.title).color(k.c.text_base));
        if let Some(description) = self.description {
            body = body.child(
                text(description)
                    .color(k.c.text_muted)
                    .w_full()
                    .wrap()
                    .center(),
            );
        }
        if let Some(action) = self.action {
            body = body.child(action);
        }
        body
    }
}

// ---------------------------------------------------------------------------------------------
// PageSection
// ---------------------------------------------------------------------------------------------

/// CHS `PageSection.variant`.
#[allow(dead_code)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum SectionVariant {
    #[default]
    Plain,
    Card,
    Divided,
}

#[allow(dead_code)]
pub struct PageSection {
    title: Option<String>,
    description: Option<String>,
    variant: SectionVariant,
    children: Vec<El>,
}

#[allow(dead_code)]
impl PageSection {
    pub fn new() -> PageSection {
        PageSection {
            title: None,
            description: None,
            variant: SectionVariant::Plain,
            children: Vec::new(),
        }
    }

    pub fn title(mut self, title: impl Into<String>) -> PageSection {
        self.title = Some(title.into());
        self
    }

    pub fn description(mut self, description: impl Into<String>) -> PageSection {
        self.description = Some(description.into());
        self
    }

    pub fn variant(mut self, variant: SectionVariant) -> PageSection {
        self.variant = variant;
        self
    }

    pub fn child(mut self, child: El) -> PageSection {
        self.children.push(child);
        self
    }

    pub fn build(self) -> El {
        let k = harbour::kit();
        let mut section = col().w_full().gap(6.0);
        if let Some(title) = self.title {
            section = section.child(
                text(title)
                    .role("heading")
                    .font(k.ty.ui_medium)
                    .color(k.c.text_base),
            );
        }
        if let Some(description) = self.description {
            section = section.child(text(description).color(k.c.text_muted).wrap());
        }
        for child in self.children {
            section = section.child(child);
        }
        match self.variant {
            SectionVariant::Plain => section,
            SectionVariant::Card => section
                .padding(12.0)
                .radius(6.0)
                .fill(k.c.layer_02)
                .border(1.0, k.c.border_muted),
            SectionVariant::Divided => section
                .padding(0.0)
                .border(1.0, k.c.border_muted)
                .radius(0.0),
        }
    }
}

impl Default for PageSection {
    fn default() -> Self {
        Self::new()
    }
}

// ---------------------------------------------------------------------------------------------
// SearchField / Field
// ---------------------------------------------------------------------------------------------

/// CHS `SearchField`: a field with the search glyph and a clear action.
#[allow(dead_code)]
pub fn search_field(
    edit: &TextEdit,
    label: impl Into<String>,
    placeholder: impl Into<String>,
) -> El {
    let k = harbour::kit();
    rune_kit::TextInput::new(edit)
        .label(label)
        .placeholder(placeholder)
        .leading_icon(k.glyph.search)
        .clear_button()
        .width(None)
        .build(k)
}

/// CHS `Field`: the plain labelled input.
#[allow(dead_code)]
pub fn field(edit: &TextEdit, label: impl Into<String>, placeholder: impl Into<String>) -> El {
    rune_kit::TextInput::new(edit)
        .label(label)
        .placeholder(placeholder)
        .width(None)
        .build(harbour::kit())
}

// ---------------------------------------------------------------------------------------------
// Navigation
// ---------------------------------------------------------------------------------------------

/// A CHS-style navigation row: transparent, left-aligned, hover fill, selected accent.
pub struct NavItem {
    label: String,
    selected: bool,
    enabled: bool,
    icon: Option<&'static rune::Icon>,
    width: Option<f32>,
}

impl NavItem {
    pub fn new(label: impl Into<String>) -> NavItem {
        NavItem {
            label: label.into(),
            selected: false,
            enabled: true,
            icon: None,
            width: None,
        }
    }

    #[allow(dead_code)]
    pub fn icon(mut self, icon: &'static rune::Icon) -> NavItem {
        self.icon = Some(icon);
        self
    }

    #[allow(dead_code)]
    pub fn selected(mut self, selected: bool) -> NavItem {
        self.selected = selected;
        self
    }

    pub fn enabled(mut self, enabled: bool) -> NavItem {
        self.enabled = enabled;
        self
    }

    pub fn width(mut self, width: f32) -> NavItem {
        self.width = Some(width);
        self
    }

    pub fn build(self) -> El {
        let k = harbour::kit();
        let ink = if self.selected {
            k.c.text_accent
        } else {
            k.c.text_muted
        };
        let mut e = row()
            .role("button")
            .label(self.label.clone())
            .focusable(self.enabled)
            .focus_ring(2.0, 2.0, k.c.border_focus)
            .h(32.0)
            .px(8.0)
            .gap(8.0)
            .center_y()
            .justify_start()
            .radius(5.0)
            .fill(if self.selected {
                k.c.layer_03
            } else {
                rune::Color::TRANSPARENT
            })
            .hover(k.c.hover)
            .press(k.c.pressed)
            .disabled(!self.enabled);
        if let Some(icon) = self.icon {
            e = e.child(rune::icon(icon, 15.0).color(ink).a11y_hidden());
        }
        e = e.child(
            text(self.label)
                .color(ink)
                .w(0.0)
                .grow(1.0)
                .min_w(0.0)
                .single_line()
                .truncate(),
        );
        match self.width {
            Some(width) => e.w(width),
            None => e.w_full(),
        }
    }
}

/// CHS `Toolbar`: one row of chrome actions.
pub struct Toolbar {
    children: Vec<El>,
}

impl Toolbar {
    pub fn new() -> Toolbar {
        Toolbar {
            children: Vec::new(),
        }
    }

    pub fn child(mut self, child: El) -> Toolbar {
        self.children.push(child);
        self
    }

    pub fn build(self) -> El {
        let k = harbour::kit();
        let mut row = row()
            .w_full()
            .h(42.0)
            .gap(6.0)
            .center_y()
            .fill(k.c.layer_01.alpha(0.72));
        for child in self.children {
            row = row.child(child);
        }
        row
    }
}

impl Default for Toolbar {
    fn default() -> Self {
        Self::new()
    }
}

// ---------------------------------------------------------------------------------------------
// Tabs
// ---------------------------------------------------------------------------------------------

/// CHS `Tabs`, backed by the kit's segmented control.
pub fn tabs(labels: &[&str], selected: usize, width: Option<f32>) -> SegmentedControl {
    SegmentedControl::new(labels, Some(selected)).width(width)
}
