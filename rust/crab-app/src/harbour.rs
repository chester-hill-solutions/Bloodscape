//! Fixed logical-point geometry for the first approved Harbour page.
//!
//! The CEF host applies these owner-scoped insets to its actual viewport. Keep
//! them in sync with the native Rune rail, contextual sidebar and chat panel.

use rune::Color;

pub const RAIL_WIDTH: f64 = 56.0;
pub const CONTEXT_WIDTH: f64 = 164.0;
pub const CHAT_WIDTH: f64 = 288.0;
pub const TOOLBAR_HEIGHT: f64 = 48.0;
pub const PAGE_STATUS_HEIGHT: f64 = 26.0;
pub const FIND_ROW_HEIGHT: f64 = 42.0;

pub const VIEWPORT_LEFT: f64 = RAIL_WIDTH + CONTEXT_WIDTH;
pub const VIEWPORT_TOP: f64 = TOOLBAR_HEIGHT + PAGE_STATUS_HEIGHT;
pub const VIEWPORT_RIGHT: f64 = CHAT_WIDTH;
pub const VIEWPORT_BOTTOM: f64 = 0.0;

pub fn viewport_top(find_open: bool) -> f64 {
    VIEWPORT_TOP + if find_open { FIND_ROW_HEIGHT } else { 0.0 }
}

pub fn shell_field_focused(
    harbour_enabled: bool,
    address_focused: bool,
    find_open: bool,
    find_focused: bool,
    chat_focused: bool,
) -> bool {
    address_focused || (find_open && find_focused) || (harbour_enabled && chat_focused)
}

pub struct Palette {
    pub rail: Color,
    pub sidebar: Color,
    pub page: Color,
    /// The quiet backdrop behind the chrome. Nearly neutral, a hair cool, so
    /// thin translucent columns read as panels rather than as a colour wash.
    /// Page content stays opaque, so this never shows through a page.
    pub wall_top: Color,
    pub wall_bottom: Color,
    pub control: Color,
    pub selected: Color,
    pub line: Color,
    pub text: Color,
    pub secondary: Color,
    /// Hover/raised step between `control` and `selected`.
    pub hover: Color,
    /// Pressed step: one more than hover, so a press visibly settles.
    pub pressed: Color,
    pub blue: Color,
    /// The CrabScape mark only (the rail's brand glyph); not an action or state colour.
    pub brand: Color,
    pub focus: Color,
    pub error: Color,
}

pub fn palette() -> Palette {
    Palette {
        rail: rune::color::hex("#17191e").expect("valid Harbour color"),
        wall_top: rune::color::hex("#1c1c22").expect("valid Harbour color"),
        wall_bottom: rune::color::hex("#17181c").expect("valid Harbour color"),
        sidebar: rune::color::hex("#1b1d22").expect("valid Harbour color"),
        page: rune::color::hex("#202228").expect("valid Harbour color"),
        control: rune::color::hex("#262930").expect("valid Harbour color"),
        selected: rune::color::hex("#2c3646").expect("valid Harbour color"),
        line: rune::color::hex("#363a43").expect("valid Harbour color"),
        text: rune::color::hex("#e8eaef").expect("valid Harbour color"),
        secondary: rune::color::hex("#afb5bf").expect("valid Harbour color"),
        hover: rune::color::hex("#2b2e36").expect("valid Harbour color"),
        pressed: rune::color::hex("#33353c").expect("valid Harbour color"),
        blue: rune::color::hex("#2b7cda").expect("valid Harbour color"),
        brand: rune::color::hex("#e15b45").expect("valid Harbour color"),
        focus: rune::color::hex("#78b4ff").expect("valid Harbour color"),
        error: rune::color::hex("#ff8f86").expect("valid Harbour color"),
    }
}

pub fn enabled() -> bool {
    std::env::var("CRAB_RUNE_UI").is_ok_and(|value| value == "harbour")
}

/// Harbour on rune-kit's semantic tokens.
///
/// The kit is the component baseline: every control reads these tokens and nothing else, so a
/// component added later inherits Harbour's surfaces, inks, radii and interaction states instead
/// of re-deciding them. Built once; `Kit` is data, not runtime state.
pub fn kit() -> &'static rune_kit::Kit {
    use rune_kit::kit::{Radius, StateColors};
    static KIT: std::sync::OnceLock<rune_kit::Kit> = std::sync::OnceLock::new();
    KIT.get_or_init(|| {
        let p = palette();
        let mut k = rune_kit::Kit::neutral(true);
        k.c.page = p.page;
        k.c.bg_base = p.sidebar.alpha(0.62);
        k.c.bg_deep = p.rail;
        k.c.layer_01 = p.sidebar;
        k.c.layer_02 = p.control.alpha(0.72);
        k.c.layer_03 = p.selected;
        k.c.layer_04 = p.hover;
        k.c.bg_button_neutral = p.control;
        k.c.bg_contrast = p.blue;
        k.c.bg_icon_button_contrast = p.blue;
        k.c.bg_accent = p.blue;
        k.c.text_base = p.text;
        k.c.text_muted = p.secondary;
        k.c.text_faint = p.secondary.alpha(0.75);
        k.c.text_inverse = p.page;
        k.c.text_contrast = rune::Color::WHITE;
        k.c.text_accent = p.focus;
        k.c.icon_base = p.text;
        k.c.icon_muted = p.secondary;
        k.c.icon_faint = p.secondary.alpha(0.7);
        k.c.icon_inverse = p.page;
        k.c.icon_contrast = rune::Color::WHITE;
        k.c.icon_accent = p.focus;
        k.c.border_muted = rune::Color::WHITE.alpha(0.10);
        k.c.border_base = p.line;
        k.c.border_strong = p.line;
        k.c.border_focus = p.focus;
        k.c.hover = p.hover;
        k.c.pressed = p.pressed;
        k.c.submit_fg = rune::Color::WHITE;
        k.c.submit_highlight = rune::Color::WHITE.alpha(0.18);
        k.c.submit_hover = rune::Color::WHITE.alpha(0.10);
        k.c.surface_base = p.sidebar;
        k.c.surface_weak = p.page;
        k.c.surface_hover = p.hover;
        k.c.surface_raised = p.control;
        k.c.surface_raised_base = p.control;
        k.c.surface_raised_hover = p.selected;
        k.c.surface_float = p.page;
        k.c.surface_disabled = p.control;
        k.c.border_weak = p.line;
        k.c.border_hover = p.line;
        k.c.border_active = p.focus;
        k.c.border_disabled = p.line;
        k.c.text_strong = p.text;
        k.c.text_weak = p.secondary;
        k.c.text_invert_strong = p.page;
        k.c.icon_weaker = p.secondary;
        k.c.std_border = p.line;
        // Gumdrop chrome: controls 10, cards 14, sheets 18 (was 2/4/6/8/10).
        k.radius = Radius {
            xs: 3.0,
            sm: 6.0,
            md: 10.0,
            lg: 14.0,
            xl: 18.0,
        };
        k.c.std_icon = p.secondary;
        k.c.std_icon_invert = p.page;
        k.c.std_icon_strong = p.text;
        k.c.std_text = p.text;
        k.c.danger = StateColors {
            bg: p.error.alpha(0.16),
            fg: p.error,
            border: p.error.alpha(0.45),
            icon: p.error,
        };
        k.radius = Radius {
            xs: 3.0,
            sm: 4.0,
            md: 5.0,
            lg: 6.0,
            xl: 8.0,
        };
        k
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn find_row_is_reserved_only_while_visible() {
        assert_eq!(viewport_top(false), 74.0);
        assert_eq!(viewport_top(true), 116.0);
        assert_eq!(viewport_top(true) - viewport_top(false), FIND_ROW_HEIGHT);
    }

    #[test]
    fn shell_focus_tracks_only_visible_fields() {
        assert!(shell_field_focused(false, true, false, false, false));
        assert!(!shell_field_focused(false, false, false, true, false));
        assert!(shell_field_focused(false, false, true, true, false));
        assert!(!shell_field_focused(false, false, false, false, true));
        assert!(shell_field_focused(true, false, false, false, true));
    }
}
