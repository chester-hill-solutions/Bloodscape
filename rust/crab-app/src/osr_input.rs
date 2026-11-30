//! Rune pointer and key events as the CEF input a windowless page takes.
//!
//! CEF's `CefRenderHandler::GetViewRect` reports the view rectangle in DIP, and
//! the mouse methods (`SendMouseClickEvent`, `SendMouseMoveEvent`,
//! `SendMouseWheelEvent`) take coordinates relative to that same view. Rune
//! pane points are also DIP, and `page_surface` draws the surface unscaled at
//! one texel per device pixel, so a pane point is already a view DIP. Nothing
//! here multiplies by the device scale; only `OnPaint` is in device pixels.
//!
//! This module is pure: it maps values and never calls CEF, so the coordinate
//! and key rules are testable without a framework or a window. IME, dead keys
//! and astral text are OSR-4's work: one BMP character is what OSR-3 sends.

use crab_cef::osr::modifiers;
use crab_cef::{OsrKeyEvent, OsrKeyPhase, OsrMouseEvent};
use rune::{Key, KeyEvent, Mods};

/// A Rune point coordinate as whole view DIP.
///
/// Pane layout can report fractions of a point; CEF's mouse structs take
/// integers. Values outside `i32` (and NaN) cannot describe a pointer in a
/// window and clamp rather than wrap.
pub(super) fn dip(points: f32) -> i32 {
    let rounded = points.round();
    if rounded.is_nan() {
        return 0;
    }
    if rounded <= i32::MIN as f32 {
        i32::MIN
    } else if rounded >= i32::MAX as f32 {
        i32::MAX
    } else {
        rounded as i32
    }
}

/// One mouse point in view DIP, with the modifier bits CEF should see.
pub(super) fn mouse_event(x: f32, y: f32, mods: u32) -> OsrMouseEvent {
    OsrMouseEvent::new(dip(x), dip(y)).with_modifiers(mods)
}

/// CEF event-flag bits for the modifiers Rune reports.
///
/// On macOS Command is its own flag; elsewhere the primary shortcut modifier is
/// Control, so `cmd` maps to Control there.
pub(super) fn key_modifiers(mods: Mods) -> u32 {
    let mut flags = modifiers::NONE;
    if mods.shift {
        flags |= modifiers::SHIFT;
    }
    if mods.ctrl {
        flags |= modifiers::CONTROL;
    }
    if mods.alt {
        flags |= modifiers::ALT;
    }
    if cfg!(target_os = "macos") {
        if mods.cmd || mods.logo {
            flags |= modifiers::COMMAND;
        }
    } else if mods.cmd || mods.logo {
        flags |= modifiers::CONTROL;
    }
    flags
}

/// The Windows virtual-key code CEF and Blink use for a Rune key.
///
/// Rune gives logical keys, not native key codes, so `native_key_code` stays 0;
/// CEF documents that field as optional. A character with no virtual-key code
/// still types through the `Char` event below.
pub(super) fn windows_key_code(key: &Key) -> i32 {
    match key {
        Key::Text(text) => text.chars().next().map(char_key_code).unwrap_or(0),
        Key::Enter => 0x0D,
        Key::Backspace => 0x08,
        Key::Delete => 0x2E,
        Key::Left => 0x25,
        Key::Right => 0x27,
        Key::Up => 0x26,
        Key::Down => 0x28,
        Key::Home => 0x24,
        Key::End => 0x23,
        Key::PageUp => 0x21,
        Key::PageDown => 0x22,
        Key::Insert => 0x2D,
        Key::PrintScreen => 0x2C,
        Key::ScrollLock => 0x91,
        Key::Pause => 0x13,
        Key::Escape => 0x1B,
        Key::Tab => 0x09,
        Key::Command(character) => char_key_code(*character),
        Key::Function(number) if (1..=24).contains(number) => 0x6F + i32::from(*number),
        Key::ContextMenu => 0x5D,
        _ => 0,
    }
}

/// The text one key press inserts, when it is a single BMP character.
///
/// A Command or Control chord is a shortcut, not text, on every platform. A
/// multi-character `Text` is IME composition and is left to OSR-4 rather than
/// truncated to its first character.
pub(super) fn text_character(event: &KeyEvent) -> Option<u16> {
    if event.mods.cmd || event.mods.ctrl {
        return None;
    }
    let Key::Text(text) = &event.key else {
        return None;
    };
    let mut characters = text.chars();
    let character = characters.next()?;
    if characters.next().is_some() {
        return None;
    }
    u16::try_from(u32::from(character)).ok()
}

/// One Rune key press or release as the CEF event for `phase`.
///
/// `None` means there is nothing CEF can act on: an unmapped modifier, a
/// multi-character composition, or a key with neither a virtual-key code nor a
/// BMP character. A `Char` phase additionally requires text.
pub(super) fn key_event(event: &KeyEvent, phase: OsrKeyPhase) -> Option<OsrKeyEvent> {
    let windows_key_code = windows_key_code(&event.key);
    let character = text_character(event);
    let character = match phase {
        OsrKeyPhase::Char => character?,
        OsrKeyPhase::Down | OsrKeyPhase::Up => character.unwrap_or(0),
    };
    if windows_key_code == 0 && character == 0 {
        return None;
    }
    Some(OsrKeyEvent {
        windows_key_code,
        native_key_code: 0,
        character,
        modifiers: key_modifiers(event.mods),
        is_system_key: false,
        focus_on_editable_field: false,
    })
}

/// The VK_* code for a printable character, using the unshifted key.
///
/// Shared with the agent's `press_key` mapping so both pointer paths name the
/// same key for the same character.
pub(super) fn char_key_code(character: char) -> i32 {
    match character {
        'a'..='z' | 'A'..='Z' => character.to_ascii_uppercase() as i32,
        '0'..='9' => character as i32,
        ' ' => 0x20,
        ';' | ':' => 0xBA,
        '=' | '+' => 0xBB,
        ',' | '<' => 0xBC,
        '-' | '_' => 0xBD,
        '.' | '>' => 0xBE,
        '/' | '?' => 0xBF,
        '`' | '~' => 0xC0,
        '[' | '{' => 0xDB,
        '\\' | '|' => 0xDC,
        ']' | '}' => 0xDD,
        '\'' | '"' => 0xDE,
        _ => 0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn event(key: Key, mods: Mods) -> KeyEvent {
        KeyEvent { key, mods }
    }

    #[test]
    fn pane_points_round_to_view_dip_without_a_device_scale() {
        assert_eq!(dip(0.0), 0);
        assert_eq!(dip(10.4), 10);
        assert_eq!(dip(10.6), 11);
        assert_eq!(dip(-3.5), -4);
        assert_eq!(dip(f32::NAN), 0);
        assert_eq!(dip(f32::INFINITY), i32::MAX);
        assert_eq!(dip(f32::NEG_INFINITY), i32::MIN);
        // A Retina pane at 2x still sends its point coordinate: CEF takes DIP.
        assert_eq!(
            mouse_event(400.2, 300.5, modifiers::LEFT_BUTTON),
            OsrMouseEvent::new(400, 301).with_modifiers(modifiers::LEFT_BUTTON)
        );
    }

    #[test]
    fn modifier_bits_follow_the_platform_primary_modifier() {
        let shift = key_modifiers(Mods {
            shift: true,
            ..Mods::default()
        });
        assert_eq!(shift, modifiers::SHIFT);
        assert_eq!(
            key_modifiers(Mods {
                ctrl: true,
                alt: true,
                ..Mods::default()
            }),
            modifiers::CONTROL | modifiers::ALT
        );
        let command = key_modifiers(Mods {
            cmd: true,
            logo: true,
            ..Mods::default()
        });
        if cfg!(target_os = "macos") {
            assert_eq!(command, modifiers::COMMAND);
        } else {
            assert_eq!(command, modifiers::CONTROL);
        }
    }

    #[test]
    fn printable_keys_map_to_windows_virtual_key_codes() {
        assert_eq!(windows_key_code(&Key::Text("a".into())), 0x41);
        assert_eq!(windows_key_code(&Key::Text("Z".into())), 0x5A);
        assert_eq!(windows_key_code(&Key::Text("7".into())), 0x37);
        assert_eq!(windows_key_code(&Key::Text(" ".into())), 0x20);
        assert_eq!(windows_key_code(&Key::Text(":".into())), 0xBA);
        assert_eq!(windows_key_code(&Key::Text("/".into())), 0xBF);
        assert_eq!(windows_key_code(&Key::Function(1)), 0x70);
        assert_eq!(windows_key_code(&Key::Function(24)), 0x87);
    }

    #[test]
    fn special_keys_use_the_same_codes_blink_expects() {
        for (key, code) in [
            (Key::Enter, 0x0D),
            (Key::Backspace, 0x08),
            (Key::Delete, 0x2E),
            (Key::Escape, 0x1B),
            (Key::Tab, 0x09),
            (Key::Left, 0x25),
            (Key::Right, 0x27),
            (Key::Up, 0x26),
            (Key::Down, 0x28),
            (Key::Home, 0x24),
            (Key::End, 0x23),
            (Key::PageUp, 0x21),
            (Key::PageDown, 0x22),
        ] {
            assert_eq!(windows_key_code(&key), code, "{key:?}");
        }
    }

    #[test]
    fn typed_text_is_one_bmp_character_and_shortcuts_are_not_text() {
        let plain = event(Key::Text("q".into()), Mods::default());
        assert_eq!(text_character(&plain), Some(b'q' as u16));

        let shifted = event(
            Key::Text("Q".into()),
            Mods {
                shift: true,
                ..Mods::default()
            },
        );
        assert_eq!(text_character(&shifted), Some(b'Q' as u16));

        for mods in [
            Mods {
                cmd: true,
                ..Mods::default()
            },
            Mods {
                ctrl: true,
                ..Mods::default()
            },
        ] {
            assert_eq!(
                text_character(&event(Key::Text("q".into()), mods)),
                None,
                "a command chord must not type"
            );
        }

        // Enter has a key code but no CHAR event; the key down performs it.
        assert_eq!(text_character(&event(Key::Enter, Mods::default())), None);
        // Non-BMP text is IME work, not half a surrogate pair.
        assert_eq!(
            text_character(&event(Key::Text("😀".into()), Mods::default())),
            None
        );
        assert_eq!(
            text_character(&event(Key::Text("ab".into()), Mods::default())),
            None
        );
    }

    #[test]
    fn key_events_carry_phase_character_and_modifiers() {
        let shifted = event(
            Key::Text("A".into()),
            Mods {
                shift: true,
                ..Mods::default()
            },
        );

        let down = key_event(&shifted, OsrKeyPhase::Down).unwrap();
        assert_eq!(down.windows_key_code, 0x41);
        assert_eq!(down.character, b'A' as u16);
        assert_eq!(down.modifiers, modifiers::SHIFT);

        let typed = key_event(&shifted, OsrKeyPhase::Char).unwrap();
        assert_eq!(typed.character, b'A' as u16);
        assert_eq!(typed.windows_key_code, 0x41);

        let up = key_event(&shifted, OsrKeyPhase::Up).unwrap();
        assert_eq!(up.windows_key_code, 0x41);

        // A CHAR phase without text has nothing to insert.
        assert_eq!(
            key_event(&event(Key::Enter, Mods::default()), OsrKeyPhase::Char),
            None
        );
        // A modifier key alone is not a page input.
        assert_eq!(
            key_event(
                &event(
                    Key::Modifier {
                        modifier: rune::Modifier::ShiftLeft,
                        pressed: true,
                    },
                    Mods {
                        shift: true,
                        ..Mods::default()
                    },
                ),
                OsrKeyPhase::Down
            ),
            None
        );
    }

    #[test]
    fn a_command_chord_still_maps_to_a_key_down_for_the_page() {
        // Cmd chords are filtered by the pane router before this point, but a
        // Ctrl chord on macOS is the page's (Ctrl+A is select-all in a field).
        let control = event(
            Key::Text("a".into()),
            Mods {
                ctrl: true,
                ..Mods::default()
            },
        );
        let down = key_event(&control, OsrKeyPhase::Down).unwrap();
        assert_eq!(down.windows_key_code, 0x41);
        assert_eq!(down.character, 0);
        assert_eq!(down.modifiers, modifiers::CONTROL);
    }
}
