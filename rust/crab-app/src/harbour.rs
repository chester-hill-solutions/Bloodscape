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
    pub focus: Color,
    pub error: Color,
}

pub fn palette() -> Palette {
    Palette {
        rail: rune::color::hex("#17191e").expect("valid Harbour color"),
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
        focus: rune::color::hex("#78b4ff").expect("valid Harbour color"),
        error: rune::color::hex("#ff8f86").expect("valid Harbour color"),
    }
}

pub fn enabled() -> bool {
    std::env::var("CRAB_RUNE_UI").is_ok_and(|value| value == "harbour")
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
