//! Agent page actions on a windowless browser, without CDP.
//!
//! A windowed agent tab delivers `click`, `fill` and `press_key` through
//! `crab-cef`'s page-action path, which uses `Input.dispatch*`. A windowless
//! agent tab has no DevTools session in this slice, so the journey resolves the
//! element through the same CEF JavaScript element handles and then sends
//! trusted native input: `SendMouseClickEvent` for the pointer and
//! `SendKeyEvent`/`ImeCommitText` for text.
//!
//! This module is pure: it decides which verbs the slice supports, maps an
//! element observation to the same refusals the windowed path reports, and
//! maps one key request to CEF key events. Nothing here calls CEF, so the rules
//! are testable without a framework, a window, or a live browser.
//!
//! `press_key` targets the page's current focus because this slice has no
//! focus-by-handle path. An editable target is clicked at its center first (a
//! safe way to give an input focus); a non-editable target is not clicked,
//! because clicking would activate it before the key arrived.
//!
//! `fill` also clicks to focus, then replaces an input or textarea's value with
//! one `ImeCommitText` over the field's UTF-16 range. A Command-A/Ctrl-A chord
//! is a browser accelerator: a live windowless probe saw the keydown reach the
//! DOM with its modifier but produce no selection, so the replacement range is
//! the trusted native equivalent of select-all + commit. Contenteditable hosts
//! are refused for now rather than partly cleared.
//!
//! `scroll_into_view` and `select_option` do not need native input: they reuse
//! the windowed CEF JavaScript reports, which run with `execute_java_script`
//! and answer over `console.log`, so they are CDP-free on a windowless tab.
//! `scroll_into_view` asks the owning document to scroll the handle into view,
//! then re-derives its box and scroll position. `select_option` validates the
//! requested label or value against the select's options, selects the unique
//! match, dispatches `input`/`change` and verifies the result - the same
//! deliberate trusted-input deviation the windowed CEF backend already makes,
//! because a native `<select>` popup is `PET_POPUP`, which OSR does not
//! compose: a trusted click would open an unpainted popup whose keyboard
//! commit cannot be observed, and Enter can submit the owning form.

use crab_cef::osr::{OsrKeyEvent, OsrKeyPhase, modifiers};
use crab_cef::page_interaction::ElementHandle;
use crab_cef::runtime::PageAction;
use std::path::{Path, PathBuf};

/// The headless upload inbox bound, repeated here because this backend reads the
/// same person-owned directory and must refuse the same oversized entries.
pub(super) const MAX_UPLOAD_BYTES: u64 = 1024 * 1024;
const MAX_UPLOAD_NAME_BYTES: usize = 255;

/// The element facts the refusal order needs, in one small value.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Target {
    pub visible: bool,
    pub in_viewport: bool,
    pub enabled: bool,
    pub native_control: bool,
    pub receives_events: bool,
    pub is_stable: bool,
    pub editable: bool,
}

/// Whether the OSR path can deliver this verb without CDP.
///
/// Every page-action verb now has a windowless path: `click`, `fill` and
/// `press_key` resolve a handle and send native input, while `scroll_into_view`
/// and `select_option` run the same CEF JavaScript reports the windowed path
/// uses. (`scroll` is a wheel request, not a `PageAction`, and is covered by
/// `begin_scroll`.) The gate stays so a new `PageAction` variant cannot fall
/// through to the CDP page-action path by accident.
pub(super) fn supports(action: &PageAction) -> bool {
    native_input(action)
        || matches!(
            action,
            PageAction::ScrollIntoView { .. } | PageAction::SelectOption { .. }
        )
}

/// Whether the verb needs a resolved element and trusted native input.
///
/// The two JavaScript verbs take the shared CEF page-action path instead: they
/// reuse its handle resolution, option validation and result shape.
pub(super) fn native_input(action: &PageAction) -> bool {
    matches!(
        action,
        PageAction::Click { .. } | PageAction::Fill { .. } | PageAction::PressKey { .. }
    )
}

/// The refusal the windowed action path would report, with its provider code.
///
/// The order matches `runtime_interaction`: not displayed, outside the
/// viewport, then not actionable, and only a non-click/non-key action also
/// requires an editable target.
pub(super) fn refusal(
    action: &PageAction,
    target: &Target,
) -> Option<(&'static str, &'static str)> {
    if !target.visible {
        return Some(("not_displayed", "The element is not displayed."));
    }
    if !target.in_viewport {
        return Some((
            "outside_viewport",
            "The element is outside the visible view; scroll it into view first.",
        ));
    }
    if !target.enabled || target.native_control || !target.receives_events || !target.is_stable {
        return Some((
            "not_actionable",
            "The element cannot take trusted input at its center.",
        ));
    }
    if matches!(action, PageAction::Fill { .. }) && !target.editable {
        return Some(("not_editable", "The element is not an editable field."));
    }
    None
}

/// The view-DIP point for an element center in CSS pixels.
///
/// CEF's mouse methods take view DIP; a page zoom of `zoom` makes one CSS pixel
/// `zoom` DIP. The windowed result reports its point in the same space, so the
/// two paths describe the same click point.
pub(super) fn view_point(center_x: f64, center_y: f64, zoom: f64) -> (i32, i32) {
    let scale = |value: f64| {
        let value = value * zoom;
        super::osr_input::dip(value as f32)
    };
    (scale(center_x), scale(center_y))
}

/// Validate a `click_at` point against the view rectangle.
///
/// `click_at` takes view DIP, the same space `GetViewRect` reports and
/// `SendMouseClickEvent` consumes. A point on or beyond the far edge is
/// outside the view; a rounded point is clamped to the last addressable DIP so
/// a fractional 1279.7 in a 1280-wide view cannot round past the edge.
pub(super) fn click_at_point(
    x: f64,
    y: f64,
    view_width: i32,
    view_height: i32,
) -> Result<(i32, i32), (&'static str, &'static str)> {
    if !x.is_finite() || !y.is_finite() || x < 0.0 || y < 0.0 {
        return Err((
            "out_of_range",
            "x and y must be finite, non-negative view-DIP coordinates.",
        ));
    }
    if view_width <= 0 || view_height <= 0 {
        return Err((
            "state_unavailable",
            "The off-screen view has no usable size.",
        ));
    }
    if x >= f64::from(view_width) || y >= f64::from(view_height) {
        return Err((
            "outside_viewport",
            "The point is outside the off-screen view.",
        ));
    }
    let point = |value: f64, limit: i32| super::osr_input::dip(value as f32).clamp(0, limit - 1);
    Ok((point(x, view_width), point(y, view_height)))
}

/// The headless upload inbox rules, shared by the windowless agent path.
///
/// A name is a plain file directly in `<support>/agent-uploads`; the path never
/// comes from the caller. Symlinks and directories are refused rather than
/// followed, and the file is capped at [`MAX_UPLOAD_BYTES`]. The returned path
/// is absolute because CEF's file dialog requires one.
pub(super) fn upload_path(
    support: &Path,
    name: &str,
) -> Result<PathBuf, (&'static str, &'static str)> {
    if name.is_empty()
        || name.len() > MAX_UPLOAD_NAME_BYTES
        || name.contains('/')
        || name.contains('\\')
        || name == "."
        || name == ".."
        || name.chars().any(char::is_control)
    {
        return Err(("out_of_range", "name must be a plain file name"));
    }
    let inbox = support.join("agent-uploads");
    std::fs::create_dir_all(&inbox)
        .map_err(|_| ("state_unavailable", "The upload inbox is unavailable."))?;
    let inbox = std::path::absolute(&inbox).unwrap_or(inbox);
    let path = inbox.join(name);
    let metadata = std::fs::symlink_metadata(&path)
        .map_err(|_| ("no_such_file", "The upload file is not in the inbox."))?;
    if metadata.file_type().is_symlink() || !metadata.is_file() {
        return Err(("no_such_file", "The upload entry is not a regular file."));
    }
    if metadata.len() > MAX_UPLOAD_BYTES {
        return Err(("out_of_range", "Upload files are limited to 1 MiB."));
    }
    Ok(path)
}

/// Pick the one file input a scoped handle report matched.
///
/// The report only contains displayed elements matching the caller's selector.
/// Zero matches and a non-file control use the headless backend's
/// `no_such_handle`; more than one match is refused as an ambiguous selector
/// instead of silently taking the first, because the catalog promises exactly
/// one file input. A file input is a native control by design, so the ordinary
/// `not_actionable` native-picker refusal does not apply here: the trusted click
/// is what opens the chooser this backend answers.
pub(super) fn upload_target(
    elements: &[ElementHandle],
) -> Result<&ElementHandle, (&'static str, &'static str)> {
    if elements.len() > 1 {
        return Err((
            "invalid_selector",
            "The selector matches more than one element; name one file input.",
        ));
    }
    let Some(element) = elements.first() else {
        return Err((
            "no_such_handle",
            "The selector does not match one file input.",
        ));
    };
    if element.native_control.as_deref() != Some("file") {
        return Err((
            "no_such_handle",
            "The selector does not match one file input.",
        ));
    }
    if !element.visible {
        return Err(("not_displayed", "The file input is not displayed."));
    }
    if !element.in_viewport {
        return Err((
            "outside_viewport",
            "The file input is outside the visible view; scroll it into view first.",
        ));
    }
    if !element.enabled || !element.receives_events || !element.is_stable {
        return Err((
            "not_actionable",
            "The file input cannot take a trusted click at its center.",
        ));
    }
    Ok(element)
}

/// Whether the input kept the file this call chose, as the page reports it.
///
/// This is the same evidence the headless backend calls `verified`: the input's
/// own `files` list, not a claim that the website accepted an upload.
pub(super) fn upload_verified(element: &ElementHandle, name: &str) -> bool {
    element.native_control.as_deref() == Some("file")
        && element.file_count > 0
        && element.file_names.iter().any(|reported| reported == name)
}

/// The UTF-16 value range `fill` replaces for an input or textarea.
///
/// `value_length` is the field's `value.length` (UTF-16 code units). A
/// contenteditable host has no such value range in this slice, so it returns
/// `None` and `fill` refuses instead of leaving mixed text behind.
pub(super) fn fill_range(tag: Option<&str>, value_length: usize) -> Option<(u32, u32)> {
    match tag {
        Some("input") | Some("textarea") => Some((
            0,
            u32::try_from(value_length)
                .unwrap_or(u32::MAX - 1)
                .min(u32::MAX - 1),
        )),
        _ => None,
    }
}

/// CEF event flags for the action protocol's modifier bits.
///
/// The protocol uses DevTools' bits (Alt=1, Ctrl=2, Meta=4, Shift=8). On macOS
/// Meta is Command; elsewhere the primary shortcut modifier is Control, the
/// same mapping the pane input path uses.
pub(super) fn modifier_flags(bits: u32) -> u32 {
    let mut flags = modifiers::NONE;
    if bits & 0b0001 != 0 {
        flags |= modifiers::ALT;
    }
    if bits & 0b0010 != 0 {
        flags |= modifiers::CONTROL;
    }
    if bits & 0b0100 != 0 {
        flags |= if cfg!(target_os = "macos") {
            modifiers::COMMAND
        } else {
            modifiers::CONTROL
        };
    }
    if bits & 0b1000 != 0 {
        flags |= modifiers::SHIFT;
    }
    flags
}

/// The parts of one key press CEF's legacy event needs.
///
/// On macOS CEF builds a synthetic `NSEvent` from these fields: `native` is the
/// physical key code, and a zero `character` makes the event a modifier change
/// rather than a key press. Editing keys therefore need both a native code and
/// the control character they produce, and a shortcut still needs its letter.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct KeyShape {
    windows_key_code: i32,
    native_key_code: i32,
    character: char,
    insert: Option<char>,
}

/// The macOS physical key code (`kVK_*`) for a printable character's key.
fn mac_native_key_code(character: char) -> Option<i32> {
    // Shifted punctuation shares the physical key of its unshifted form.
    let base = unshifted(character).to_ascii_lowercase();
    Some(match base {
        'a' => 0,
        's' => 1,
        'd' => 2,
        'f' => 3,
        'h' => 4,
        'g' => 5,
        'z' => 6,
        'x' => 7,
        'c' => 8,
        'v' => 9,
        'b' => 11,
        'q' => 12,
        'w' => 13,
        'e' => 14,
        'r' => 15,
        'y' => 16,
        't' => 17,
        '1' => 18,
        '2' => 19,
        '3' => 20,
        '4' => 21,
        '6' => 22,
        '5' => 23,
        '=' => 24,
        '9' => 25,
        '7' => 26,
        '-' => 27,
        '8' => 28,
        '0' => 29,
        ']' => 30,
        'o' => 31,
        'u' => 32,
        '[' => 33,
        'i' => 34,
        'p' => 35,
        'l' => 37,
        'j' => 38,
        '\'' => 39,
        'k' => 40,
        ';' => 41,
        '\\' => 42,
        ',' => 43,
        '/' => 44,
        'n' => 45,
        'm' => 46,
        '.' => 47,
        ' ' => 49,
        '`' => 50,
        _ => return None,
    })
}

/// The unshifted key a printable character shares a physical key with.
fn unshifted(character: char) -> char {
    match character {
        '!' => '1',
        '@' => '2',
        '#' => '3',
        '$' => '4',
        '%' => '5',
        '^' => '6',
        '&' => '7',
        '*' => '8',
        '(' => '9',
        ')' => '0',
        '{' => '[',
        '}' => ']',
        ':' => ';',
        '"' => '\'',
        '<' => ',',
        '>' => '.',
        '?' => '/',
        '|' => '\\',
        '_' => '-',
        '+' => '=',
        '~' => '`',
        other => other,
    }
}

/// The macOS native code for a functional key, or zero elsewhere.
fn mac_function_key_code(key: &str) -> i32 {
    if !cfg!(target_os = "macos") {
        return 0;
    }
    match key {
        "Enter" => 36,
        "Tab" => 48,
        "Backspace" => 51,
        "Escape" => 53,
        "ArrowLeft" => 123,
        "ArrowRight" => 124,
        "ArrowDown" => 125,
        "ArrowUp" => 126,
        "Home" => 115,
        "End" => 119,
        "PageUp" => 116,
        "PageDown" => 121,
        " " => 49,
        _ => 0,
    }
}

/// The key identity and text insertion for one `press_key`.
///
/// A named key carries the control/function character CEF needs to treat it as
/// a key press rather than a modifier change, but no text insertion. A
/// printable key inserts its character unless Control or Command makes it a
/// shortcut.
fn key_shape(key: &str, bits: u32) -> Option<KeyShape> {
    let named = match key {
        "Enter" => Some(('\r', 0x0D)),
        "Tab" => Some(('\t', 0x09)),
        "Escape" => Some(('\u{1B}', 0x1B)),
        "Backspace" => Some(('\u{7F}', 0x08)),
        "ArrowUp" => Some(('\u{F700}', 0x26)),
        "ArrowDown" => Some(('\u{F701}', 0x28)),
        "ArrowLeft" => Some(('\u{F702}', 0x25)),
        "ArrowRight" => Some(('\u{F703}', 0x27)),
        "Home" => Some(('\u{F729}', 0x24)),
        "End" => Some(('\u{F72B}', 0x23)),
        "PageUp" => Some(('\u{F72C}', 0x21)),
        "PageDown" => Some(('\u{F72D}', 0x22)),
        " " => Some((' ', 0x20)),
        _ => None,
    };
    if let Some((character, windows_key_code)) = named {
        return Some(KeyShape {
            windows_key_code,
            native_key_code: mac_function_key_code(key),
            character,
            insert: (key == " ").then_some(character),
        });
    }
    let mut characters = key.chars();
    let character = characters.next()?;
    if characters.next().is_some() {
        return None;
    }
    let base = unshifted(character).to_ascii_lowercase();
    let windows_key_code = super::osr_input::char_key_code(base);
    if windows_key_code == 0 {
        return None;
    }
    let native_key_code = if cfg!(target_os = "macos") {
        mac_native_key_code(base)?
    } else {
        0
    };
    let produced = if bits & 0b1000 != 0 && character.is_ascii_alphabetic() {
        character.to_ascii_uppercase()
    } else {
        character
    };
    Some(KeyShape {
        windows_key_code,
        native_key_code,
        character: produced,
        insert: (bits & 0b0110 == 0).then_some(produced),
    })
}

/// One key press as the events CEF's key input takes.
///
/// The raw key down carries the key identity and, for printable text, the
/// character; a separate `Char` event inserts it. A Control/Command chord is a
/// shortcut, so it carries no inserted text, matching the windowed path.
pub(super) fn key_events(
    key: &str,
    bits: u32,
    editable: bool,
) -> Option<Vec<(OsrKeyPhase, OsrKeyEvent)>> {
    let shape = key_shape(key, bits)?;
    let modifiers = modifier_flags(bits);
    let base = OsrKeyEvent {
        windows_key_code: shape.windows_key_code,
        native_key_code: shape.native_key_code,
        character: u16::try_from(u32::from(shape.character)).ok()?,
        modifiers,
        focus_on_editable_field: editable,
        ..OsrKeyEvent::default()
    };
    let mut events = Vec::with_capacity(3);
    events.push((OsrKeyPhase::Down, base));
    if let Some(insert) = shape.insert {
        events.push((
            OsrKeyPhase::Char,
            OsrKeyEvent {
                windows_key_code: shape.windows_key_code,
                native_key_code: shape.native_key_code,
                character: u16::try_from(u32::from(insert)).ok()?,
                modifiers,
                focus_on_editable_field: editable,
                ..OsrKeyEvent::default()
            },
        ));
    }
    events.push((OsrKeyPhase::Up, base));
    Some(events)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn click() -> PageAction {
        PageAction::Click {
            handle: "eh_test_1".into(),
            click_count: 1,
        }
    }

    fn fill() -> PageAction {
        PageAction::Fill {
            handle: "eh_test_1".into(),
            text: "Ada".into(),
        }
    }

    fn press() -> PageAction {
        PageAction::PressKey {
            handle: "eh_test_1".into(),
            key: "Enter".into(),
            modifiers: 0,
        }
    }

    fn target() -> Target {
        Target {
            visible: true,
            in_viewport: true,
            enabled: true,
            native_control: false,
            receives_events: true,
            is_stable: true,
            editable: true,
        }
    }

    #[test]
    fn every_page_action_has_an_off_screen_path_without_cdp() {
        assert!(supports(&click()));
        assert!(supports(&fill()));
        assert!(supports(&press()));
        assert!(supports(&PageAction::ScrollIntoView {
            handle: "eh_test_1".into(),
        }));
        assert!(supports(&PageAction::SelectOption {
            target: crab_cef::page_interaction::SelectOptionTarget::Handle("eh_test_1".into()),
            choice: crab_cef::page_interaction::SelectOptionChoice::Label("One".into()),
        }));

        // Only the three input verbs resolve a handle and send native input;
        // the two JavaScript verbs take the shared CEF report path.
        assert!(native_input(&click()));
        assert!(native_input(&fill()));
        assert!(native_input(&press()));
        assert!(!native_input(&PageAction::ScrollIntoView {
            handle: "eh_test_1".into(),
        }));
        assert!(!native_input(&PageAction::SelectOption {
            target: crab_cef::page_interaction::SelectOptionTarget::Selector("#choice".into()),
            choice: crab_cef::page_interaction::SelectOptionChoice::Value("two".into()),
        }));
    }

    #[test]
    fn refusals_follow_the_windowed_order_and_codes() {
        let mut hidden = target();
        hidden.visible = false;
        assert_eq!(refusal(&click(), &hidden).unwrap().0, "not_displayed");

        let mut outside = target();
        outside.in_viewport = false;
        assert_eq!(refusal(&click(), &outside).unwrap().0, "outside_viewport");

        for target in [
            Target {
                enabled: false,
                ..target()
            },
            Target {
                native_control: true,
                ..target()
            },
            Target {
                receives_events: false,
                ..target()
            },
            Target {
                is_stable: false,
                ..target()
            },
        ] {
            assert_eq!(refusal(&click(), &target).unwrap().0, "not_actionable");
        }

        let plain = Target {
            editable: false,
            ..target()
        };
        assert!(refusal(&click(), &plain).is_none(), "a button is clickable");
        assert!(
            refusal(&press(), &plain).is_none(),
            "keys need no editable target"
        );
        assert_eq!(refusal(&fill(), &plain).unwrap().0, "not_editable");
        assert!(refusal(&fill(), &target()).is_none());
    }

    #[test]
    fn fill_replaces_inputs_and_textareas_by_their_utf16_value_length() {
        assert_eq!(fill_range(Some("input"), 12), Some((0, 12)));
        assert_eq!(fill_range(Some("textarea"), 0), Some((0, 0)));
        assert_eq!(fill_range(Some("div"), 12), None);
        assert_eq!(fill_range(None, 12), None);
        assert_eq!(
            fill_range(Some("input"), usize::MAX),
            Some((0, u32::MAX - 1))
        );
    }

    #[test]
    fn click_at_accepts_points_inside_the_view_and_clamps_the_edge() {
        assert_eq!(click_at_point(0.0, 0.0, 1280, 800), Ok((0, 0)));
        assert_eq!(click_at_point(10.4, 20.6, 1280, 800), Ok((10, 21)));
        assert_eq!(click_at_point(1279.6, 799.6, 1280, 800), Ok((1279, 799)));
        assert_eq!(
            click_at_point(1280.0, 0.0, 1280, 800).unwrap_err().0,
            "outside_viewport"
        );
        assert_eq!(
            click_at_point(0.0, 800.0, 1280, 800).unwrap_err().0,
            "outside_viewport"
        );
        assert_eq!(
            click_at_point(-1.0, 0.0, 1280, 800).unwrap_err().0,
            "out_of_range"
        );
        assert_eq!(
            click_at_point(f64::NAN, 0.0, 1280, 800).unwrap_err().0,
            "out_of_range"
        );
        assert_eq!(
            click_at_point(f64::INFINITY, 0.0, 1280, 800).unwrap_err().0,
            "out_of_range"
        );
        assert_eq!(
            click_at_point(0.0, 0.0, 0, 800).unwrap_err().0,
            "state_unavailable"
        );
    }

    #[test]
    fn element_centers_convert_from_css_pixels_to_view_dip() {
        assert_eq!(view_point(10.2, 5.0, 1.0), (10, 5));
        assert_eq!(view_point(10.2, 5.6, 1.0), (10, 6));
        assert_eq!(view_point(10.2, 5.0, 2.0), (20, 10));
        assert_eq!(view_point(-3.0, 0.0, 1.0), (-3, 0));
        assert_eq!(view_point(f64::NAN, 0.0, 1.0), (0, 0));
    }

    #[test]
    fn modifier_bits_become_cef_event_flags() {
        assert_eq!(modifier_flags(0), modifiers::NONE);
        assert_eq!(modifier_flags(0b0001), modifiers::ALT);
        assert_eq!(modifier_flags(0b0010), modifiers::CONTROL);
        assert_eq!(modifier_flags(0b1000), modifiers::SHIFT);
        assert_eq!(
            modifier_flags(0b1011),
            modifiers::ALT | modifiers::CONTROL | modifiers::SHIFT
        );
        let meta = modifier_flags(0b0100);
        if cfg!(target_os = "macos") {
            assert_eq!(meta, modifiers::COMMAND);
        } else {
            assert_eq!(meta, modifiers::CONTROL);
        }
    }

    #[test]
    fn printable_keys_type_their_character_once() {
        let events = key_events("q", 0, false).unwrap();
        assert_eq!(events.len(), 3);
        assert_eq!(events[0].0, OsrKeyPhase::Down);
        assert_eq!(events[0].1.windows_key_code, 0x51);
        assert_eq!(events[0].1.character, b'q' as u16);
        assert_eq!(events[1].0, OsrKeyPhase::Char);
        assert_eq!(events[1].1.character, b'q' as u16);
        assert_eq!(events[2].0, OsrKeyPhase::Up);
        assert_eq!(events[2].1.character, b'q' as u16);

        let shifted = key_events("a", 0b1000, false).unwrap();
        assert_eq!(shifted[0].1.character, b'A' as u16);
        assert_eq!(shifted[0].1.modifiers, modifiers::SHIFT);
        assert_eq!(shifted[0].1.windows_key_code, 0x41);

        // A shortcut keeps its letter (macOS needs it to identify the key) but
        // inserts no text.
        let chord = key_events("a", 0b0010, false).unwrap();
        assert_eq!(chord.len(), 2);
        assert_eq!(chord[0].0, OsrKeyPhase::Down);
        assert_eq!(chord[1].0, OsrKeyPhase::Up);
        assert_eq!(chord[0].1.windows_key_code, 0x41);
        assert_eq!(chord[0].1.character, b'a' as u16);
        assert_eq!(chord[0].1.modifiers, modifiers::CONTROL);

        // Punctuation uses the VK Blink expects, not its ASCII code.
        let slash = key_events("/", 0, false).unwrap();
        assert_eq!(slash[0].1.windows_key_code, 0xBF);
        assert_eq!(slash[0].1.character, b'/' as u16);

        // A shifted punctuation key shares the physical key of its base.
        let bang = key_events("!", 0b1000, false).unwrap();
        assert_eq!(bang[0].1.windows_key_code, 0x31);
        assert_eq!(bang[0].1.character, b'!' as u16);
        if cfg!(target_os = "macos") {
            assert_eq!(bang[0].1.native_key_code, 18);
        }
    }

    #[test]
    fn named_keys_carry_their_control_or_function_character() {
        for (key, code, character) in [
            ("Enter", 0x0D, '\r'),
            ("Tab", 0x09, '\t'),
            ("Escape", 0x1B, '\u{1B}'),
            ("Backspace", 0x08, '\u{7F}'),
            ("ArrowUp", 0x26, '\u{F700}'),
            ("ArrowDown", 0x28, '\u{F701}'),
            ("ArrowLeft", 0x25, '\u{F702}'),
            ("ArrowRight", 0x27, '\u{F703}'),
            ("Home", 0x24, '\u{F729}'),
            ("End", 0x23, '\u{F72B}'),
            ("PageUp", 0x21, '\u{F72C}'),
            ("PageDown", 0x22, '\u{F72D}'),
        ] {
            let events = key_events(key, 0, false).unwrap();
            assert_eq!(events.len(), 2, "{key} is a key down and up");
            assert_eq!(events[0].0, OsrKeyPhase::Down, "{key}");
            assert_eq!(events[1].0, OsrKeyPhase::Up, "{key}");
            assert_eq!(events[0].1.windows_key_code, code, "{key}");
            assert_eq!(
                events[0].1.character,
                u16::try_from(u32::from(character)).unwrap(),
                "{key} carries its key character"
            );
        }
        let space = key_events(" ", 0, false).unwrap();
        assert_eq!(space.len(), 3);
        assert_eq!(space[0].1.windows_key_code, 0x20);
        assert_eq!(space[0].1.character, b' ' as u16);
        assert_eq!(space[1].0, OsrKeyPhase::Char);
    }

    #[test]
    fn editable_targets_mark_keys_for_the_renderer() {
        assert!(
            key_events("a", 0, true).unwrap()[0]
                .1
                .focus_on_editable_field
        );
        assert!(
            !key_events("a", 0, false).unwrap()[0]
                .1
                .focus_on_editable_field
        );
    }

    #[test]
    fn mac_physical_codes_cover_functional_and_printable_keys() {
        if !cfg!(target_os = "macos") {
            return;
        }
        assert_eq!(mac_function_key_code("Backspace"), 51);
        assert_eq!(mac_function_key_code("Enter"), 36);
        assert_eq!(mac_function_key_code(" "), 49);
        assert_eq!(mac_native_key_code('a'), Some(0));
        assert_eq!(mac_native_key_code('z'), Some(6));
        assert_eq!(mac_native_key_code('1'), Some(18));
        assert_eq!(mac_native_key_code('/'), Some(44));
        assert_eq!(mac_native_key_code('?'), Some(44));
        assert_eq!(mac_native_key_code('😀'), None);
    }

    #[test]
    fn unknown_or_multi_character_keys_have_no_mapping() {
        assert!(key_events("F13", 0, false).is_none());
        assert!(key_events("ab", 0, false).is_none());
        assert!(key_events("", 0, false).is_none());
        assert!(key_events("😀", 0, false).is_none());
    }

    #[test]
    fn upload_names_are_plain_files_and_never_paths() {
        let root = std::env::temp_dir();
        for name in [
            "",
            ".",
            "..",
            "notes/report.pdf",
            "notes\\report.pdf",
            "../agent-uploads/report.pdf",
            "line\nbreak.pdf",
        ] {
            assert_eq!(
                upload_path(&root, name).unwrap_err().0,
                "out_of_range",
                "{name:?} must not become a path"
            );
        }
        assert_eq!(
            upload_path(&root, &"x".repeat(256)).unwrap_err().0,
            "out_of_range"
        );
    }

    #[test]
    fn upload_inbox_accepts_one_regular_file_and_refuses_the_rest() {
        use std::os::unix::fs::symlink;
        let root = std::env::temp_dir().join(format!(
            "crab-app-upload-inbox-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let inbox = root.join("agent-uploads");
        std::fs::create_dir_all(&inbox).unwrap();
        std::fs::write(inbox.join("report.pdf"), b"pdf").unwrap();
        std::fs::create_dir(inbox.join("folder")).unwrap();
        let outside = root.join("outside.pdf");
        std::fs::write(&outside, b"outside").unwrap();
        symlink(&outside, inbox.join("link.pdf")).unwrap();
        std::fs::write(
            inbox.join("large.bin"),
            vec![0u8; MAX_UPLOAD_BYTES as usize + 1],
        )
        .unwrap();

        let path = upload_path(&root, "report.pdf").unwrap();
        assert!(path.is_absolute());
        assert_eq!(std::fs::read(&path).unwrap(), b"pdf");
        assert_eq!(
            upload_path(&root, "missing.pdf").unwrap_err().0,
            "no_such_file"
        );
        assert_eq!(upload_path(&root, "folder").unwrap_err().0, "no_such_file");
        assert_eq!(
            upload_path(&root, "link.pdf").unwrap_err().0,
            "no_such_file"
        );
        assert_eq!(
            upload_path(&root, "large.bin").unwrap_err().0,
            "out_of_range"
        );

        std::fs::remove_dir_all(&root).unwrap();
    }

    fn upload_element() -> ElementHandle {
        ElementHandle {
            handle: "eh_upload_1".into(),
            role: "textbox".into(),
            text: String::new(),
            box_css: crab_cef::runtime::Rect {
                x: 10.0,
                y: 20.0,
                width: 100.0,
                height: 30.0,
            },
            tag: Some("input".into()),
            id: Some("attachment".into()),
            name: None,
            href: None,
            native_control: Some("file".into()),
            visible: true,
            enabled: true,
            editable: false,
            receives_events: true,
            is_stable: true,
            in_viewport: true,
            is_clipped: false,
            value_length: 0,
            file_count: 0,
            file_names: Vec::new(),
        }
    }

    #[test]
    fn upload_selector_must_match_one_actionable_file_input() {
        let one = upload_element();
        assert!(upload_target(std::slice::from_ref(&one)).is_ok());

        assert_eq!(upload_target(&[]).unwrap_err().0, "no_such_handle");
        assert_eq!(
            upload_target(&[one.clone(), one.clone()]).unwrap_err().0,
            "invalid_selector"
        );
        let mut text = upload_element();
        text.native_control = None;
        assert_eq!(upload_target(&[text]).unwrap_err().0, "no_such_handle");

        for broken in [
            ElementHandle {
                visible: false,
                ..upload_element()
            },
            ElementHandle {
                in_viewport: false,
                ..upload_element()
            },
            ElementHandle {
                enabled: false,
                ..upload_element()
            },
            ElementHandle {
                receives_events: false,
                ..upload_element()
            },
            ElementHandle {
                is_stable: false,
                ..upload_element()
            },
        ] {
            let code = upload_target(&[broken]).unwrap_err().0;
            assert!(
                matches!(
                    code,
                    "not_displayed" | "outside_viewport" | "not_actionable"
                ),
                "unexpected refusal {code}"
            );
        }
    }

    #[test]
    fn upload_verification_needs_the_input_to_hold_the_named_file() {
        let mut element = upload_element();
        assert!(!upload_verified(&element, "report.pdf"));
        element.file_count = 1;
        element.file_names = vec!["other.pdf".into()];
        assert!(!upload_verified(&element, "report.pdf"));
        element.file_names = vec!["report.pdf".into()];
        assert!(upload_verified(&element, "report.pdf"));

        let mut text = upload_element();
        text.native_control = None;
        text.file_count = 1;
        text.file_names = vec!["report.pdf".into()];
        assert!(!upload_verified(&text, "report.pdf"));
    }
}
