//! Explicitly opted-in element reads and page actions for connection-owned tabs.
//!
//! This module parses the existing tool contracts only. Browser/DOM execution remains behind
//! `BrowserProvider`; this parser never evaluates caller-supplied JavaScript.

use crate::journey::{own_tab_grant, JourneyError};
use crab_protocol::grant::{Capability, EngineProfileId, SessionGrant, Transport};
use serde_json::{Map, Value};

const DEFAULT_ELEMENT_HANDLES: usize = 200;
const MAX_ELEMENT_HANDLES: usize = 1_000;
const MAX_SELECTOR_BYTES: usize = 8 * 1024;
const MAX_FILL_BYTES: usize = 32_768;
const MAX_SELECTION_BYTES: usize = 4_096;
const MAX_UPLOAD_NAME_BYTES: usize = 255;

/// Explicitly broader than `own_tab_grant`; existing journey sessions remain unchanged.
///
/// `upload:file` is part of the interaction surface because `upload_file` is an
/// interaction tool on windowless agent tabs, and the Interaction endpoint's
/// grant is validated as one exact shape rather than per runtime mode. Agent
/// tabs are always windowless (R10 OSR-8a), so the tool is always available to
/// this grant; the read-only and journey grants remain untouched.
pub fn interaction_grant(profile_id: EngineProfileId, transport: Transport) -> SessionGrant {
    let mut grant = own_tab_grant(profile_id, transport);
    grant.capabilities.insert(Capability::ActPage);
    grant.capabilities.insert(Capability::UploadFile);
    grant
}

/// Headless browser grant: the same interaction surface, kept as its own
/// constructor because the shipped endpoint validates this exact shape and
/// publishes a production discovery label.
pub fn headless_grant(profile_id: EngineProfileId, transport: Transport) -> SessionGrant {
    interaction_grant(profile_id, transport)
}

/// Element reads and bounded page actions, matching the existing catalog names and wire fields.
#[derive(Clone, Debug, PartialEq)]
pub enum InteractionRequest {
    ElementHandles {
        tab_id: String,
        max_handles: usize,
        selector: Option<String>,
        frame_id: Option<String>,
    },
    Click {
        tab_id: String,
        handle: String,
        click_count: u8,
        diff: DiffMode,
    },
    Fill {
        tab_id: String,
        handle: String,
        text: String,
        diff: DiffMode,
    },
    Scroll {
        tab_id: String,
        delta_x: f64,
        delta_y: f64,
    },
    ScrollIntoView {
        tab_id: String,
        handle: String,
    },
    Screenshot {
        tab_id: String,
        max_pixel_size: u32,
        full_page: bool,
        output: ScreenshotOutput,
    },
    SelectOption {
        tab_id: String,
        target: SelectionTarget,
        choice: SelectionChoice,
        diff: DiffMode,
    },
    PressKey {
        tab_id: String,
        handle: String,
        key: String,
        modifiers: u32,
        diff: DiffMode,
    },
    /// Put one plain file from the person's agent-uploads inbox into an
    /// `<input type=file>` selected in the top document.
    UploadFile {
        tab_id: String,
        selector: String,
        name: String,
    },
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum SelectionTarget {
    Handle(String),
    Selector(String),
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum SelectionChoice {
    Label(String),
    Value(String),
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ScreenshotOutput {
    Inline,
    File,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DiffMode {
    None,
    Summary,
    Full,
}

impl InteractionRequest {
    pub fn parse(tool: &str, args: &Map<String, Value>) -> Result<Self, JourneyError> {
        match tool {
            "get_element_handles" => {
                let tab_id = required_string(args, "tab_id")?;
                validate_id("tab_id", &tab_id, &["si_", "tb_"])?;
                let max_handles = optional_scalar(args, "max_handles")?
                    .map(|value| {
                        parse_bounded_int("max_handles", &value, 1, MAX_ELEMENT_HANDLES as u64)
                    })
                    .transpose()?
                    .unwrap_or(DEFAULT_ELEMENT_HANDLES as u64)
                    as usize;
                let selector = optional_string(args, "selector")?;
                if selector
                    .as_ref()
                    .is_some_and(|value| value.as_bytes().len() > MAX_SELECTOR_BYTES)
                {
                    let length = selector.as_ref().map_or(0, |value| value.len());
                    return Err(JourneyError::OutOfRange {
                        field: "selector".into(),
                        value: length.to_string(),
                        min: 0,
                        max: MAX_SELECTOR_BYTES as u64,
                    });
                }
                let frame_id = optional_string(args, "frame_id")?;
                if frame_id.is_some() {
                    return Err(JourneyError::Unavailable {
                        field: "frame_id".into(),
                        reason: "frame-scoped element reads are not implemented in this slice"
                            .into(),
                    });
                }
                Ok(Self::ElementHandles {
                    tab_id,
                    max_handles,
                    selector,
                    frame_id,
                })
            }
            "click" => {
                let tab_id = required_string(args, "tab_id")?;
                validate_id("tab_id", &tab_id, &["si_", "tb_"])?;
                let handle = required_string(args, "handle")?;
                validate_id("handle", &handle, &["eh_"])?;
                let click_count = optional_scalar(args, "click_count")?
                    .map(|value| parse_bounded_int("click_count", &value, 1, 2))
                    .transpose()?
                    .unwrap_or(1) as u8;
                let diff = parse_diff(args)?;
                Ok(Self::Click {
                    tab_id,
                    handle,
                    click_count,
                    diff,
                })
            }
            "fill" => {
                let tab_id = required_string(args, "tab_id")?;
                validate_id("tab_id", &tab_id, &["si_", "tb_"])?;
                let handle = required_string(args, "handle")?;
                validate_id("handle", &handle, &["eh_"])?;
                // Unlike identifiers and enum values, text is content: preserve whitespace and allow
                // an empty value because fill's established behavior is to clear the field.
                let Some(Value::String(text)) = args.get("text") else {
                    return Err(match args.get("text") {
                        None => JourneyError::Missing("text"),
                        _ => JourneyError::UnknownValue {
                            field: "text".into(),
                            value: "expected string".into(),
                        },
                    });
                };
                if text.len() > MAX_FILL_BYTES {
                    return Err(JourneyError::OutOfRange {
                        field: "text".into(),
                        // Never echo caller text in validation errors or audit records.
                        value: text.len().to_string(),
                        min: 0,
                        max: MAX_FILL_BYTES as u64,
                    });
                }
                let diff = parse_diff(args)?;
                Ok(Self::Fill {
                    tab_id,
                    handle,
                    text: text.clone(),
                    diff,
                })
            }
            "scroll" => {
                let tab_id = required_string(args, "tab_id")?;
                validate_id("tab_id", &tab_id, &["si_", "tb_"])?;
                Ok(Self::Scroll {
                    tab_id,
                    delta_x: bounded_delta(args, "delta_x")?,
                    delta_y: bounded_delta(args, "delta_y")?,
                })
            }
            "screenshot" => {
                let tab_id = required_string(args, "tab_id")?;
                validate_id("tab_id", &tab_id, &["si_", "tb_"])?;
                let max_pixel_size = optional_scalar(args, "max_pixel_size")?
                    .map(|value| parse_bounded_int("max_pixel_size", &value, 1, 4_000))
                    .transpose()?
                    .unwrap_or(1_200) as u32;
                let full_page = match optional_scalar(args, "full_page")?.as_deref() {
                    None | Some("false") => false,
                    Some("true") => true,
                    Some(value) => {
                        return Err(JourneyError::UnknownValue {
                            field: "full_page".into(),
                            value: value.into(),
                        })
                    }
                };
                let output = match optional_scalar(args, "output")?.as_deref() {
                    None | Some("inline") => ScreenshotOutput::Inline,
                    Some("file") => ScreenshotOutput::File,
                    Some(value) => {
                        return Err(JourneyError::UnknownValue {
                            field: "output".into(),
                            value: value.into(),
                        })
                    }
                };
                Ok(Self::Screenshot {
                    tab_id,
                    max_pixel_size,
                    full_page,
                    output,
                })
            }
            "scroll_into_view" => {
                let tab_id = required_string(args, "tab_id")?;
                validate_id("tab_id", &tab_id, &["si_", "tb_"])?;
                let handle = required_string(args, "handle")?;
                validate_id("handle", &handle, &["eh_"])?;
                Ok(Self::ScrollIntoView { tab_id, handle })
            }
            "select_option" => {
                let tab_id = required_string(args, "tab_id")?;
                validate_id("tab_id", &tab_id, &["si_", "tb_"])?;
                let targets = ["handle", "selector"]
                    .into_iter()
                    .filter(|key| args.contains_key(*key))
                    .collect::<Vec<_>>();
                let choices = ["label", "value"]
                    .into_iter()
                    .filter(|key| args.contains_key(*key))
                    .collect::<Vec<_>>();
                if targets.len() != 1 || choices.len() != 1 {
                    return Err(JourneyError::UnknownValue {
                        field: "selection".into(),
                        value: "supply one handle or selector and one label or value".into(),
                    });
                }
                let target = match targets[0] {
                    "handle" => {
                        let handle = required_string(args, "handle")?;
                        validate_id("handle", &handle, &["eh_"])?;
                        SelectionTarget::Handle(handle)
                    }
                    "selector" => {
                        let selector = required_string(args, "selector")?;
                        if selector.len() > MAX_SELECTOR_BYTES {
                            return Err(JourneyError::OutOfRange {
                                field: "selector".into(),
                                value: selector.len().to_string(),
                                min: 0,
                                max: MAX_SELECTOR_BYTES as u64,
                            });
                        }
                        SelectionTarget::Selector(selector)
                    }
                    _ => unreachable!(),
                };
                let choice = match choices[0] {
                    "label" => SelectionChoice::Label(selection_choice(args, "label")?),
                    "value" => SelectionChoice::Value(selection_choice(args, "value")?),
                    _ => unreachable!(),
                };
                if let Some(frame_id) = optional_string(args, "frame_id")? {
                    return Err(JourneyError::Unavailable {
                        field: "frame_id".into(),
                        reason: format!(
                            "frame {frame_id} is not supported; select_option addresses the top document only"
                        ),
                    });
                }
                Ok(Self::SelectOption {
                    tab_id,
                    target,
                    choice,
                    diff: parse_diff(args)?,
                })
            }
            "press_key" => {
                let tab_id = required_string(args, "tab_id")?;
                validate_id("tab_id", &tab_id, &["si_", "tb_"])?;
                let handle = required_string(args, "handle")?;
                validate_id("handle", &handle, &["eh_"])?;
                Ok(Self::PressKey {
                    tab_id,
                    handle,
                    key: parse_key(args)?,
                    modifiers: parse_modifiers(args)?,
                    diff: parse_diff(args)?,
                })
            }
            "upload_file" => {
                let tab_id = required_string(args, "tab_id")?;
                validate_id("tab_id", &tab_id, &["si_", "tb_"])?;
                let selector = required_string(args, "selector")?;
                if selector.len() > MAX_SELECTOR_BYTES || selector.chars().any(char::is_control) {
                    return Err(JourneyError::OutOfRange {
                        field: "selector".into(),
                        value: selector.len().to_string(),
                        min: 0,
                        max: MAX_SELECTOR_BYTES as u64,
                    });
                }
                // A name is a plain file in the person's inbox, never a path or
                // an empty string. The filesystem rules (regular file only,
                // 1 MiB) are enforced by the backend against the inbox root.
                let name = required_string(args, "name")?;
                if name.is_empty()
                    || name.len() > MAX_UPLOAD_NAME_BYTES
                    || name.contains('/')
                    || name.contains('\\')
                    || name == "."
                    || name == ".."
                    || name.chars().any(char::is_control)
                {
                    return Err(JourneyError::UnknownValue {
                        field: "name".into(),
                        value: "expected a plain file name".into(),
                    });
                }
                if optional_string(args, "frame_id")?.is_some() {
                    return Err(JourneyError::Unavailable {
                        field: "frame_id".into(),
                        reason: "upload_file addresses the top document only".into(),
                    });
                }
                Ok(Self::UploadFile {
                    tab_id,
                    selector,
                    name,
                })
            }
            _ => Err(JourneyError::Unavailable {
                field: "tool".into(),
                reason: format!("{tool} is outside the page-interaction slice"),
            }),
        }
    }
}

fn selection_choice(
    args: &Map<String, Value>,
    field: &'static str,
) -> Result<String, JourneyError> {
    let Some(Value::String(value)) = args.get(field) else {
        return Err(match args.get(field) {
            None => JourneyError::Missing(field),
            _ => JourneyError::UnknownValue {
                field: field.into(),
                value: "expected string".into(),
            },
        });
    };
    if value.len() > MAX_SELECTION_BYTES {
        return Err(JourneyError::OutOfRange {
            field: field.into(),
            value: value.len().to_string(),
            min: 0,
            max: MAX_SELECTION_BYTES as u64,
        });
    }
    Ok(value.clone())
}

fn bounded_delta(args: &Map<String, Value>, field: &'static str) -> Result<f64, JourneyError> {
    let Some(value) = args.get(field) else {
        return Ok(0.0);
    };
    let Some(value) = value.as_f64().filter(|value| value.is_finite()) else {
        return Err(JourneyError::UnknownValue {
            field: field.into(),
            value: "expected finite number".into(),
        });
    };
    Ok(value.clamp(-5_000.0, 5_000.0))
}

fn parse_key(args: &Map<String, Value>) -> Result<String, JourneyError> {
    let Some(Value::String(raw)) = args.get("key") else {
        return Err(match args.get("key") {
            None => JourneyError::Missing("key"),
            _ => JourneyError::UnknownValue {
                field: "key".into(),
                value: "expected string".into(),
            },
        });
    };
    let key = if raw == " " {
        " ".to_owned()
    } else {
        let key = raw.trim();
        if key == "Space" {
            " ".to_owned()
        } else {
            key.to_owned()
        }
    };
    let named = matches!(
        key.as_str(),
        "Enter"
            | "Tab"
            | "Escape"
            | "Backspace"
            | "ArrowUp"
            | "ArrowDown"
            | "ArrowLeft"
            | "ArrowRight"
            | "Home"
            | "End"
            | "PageUp"
            | "PageDown"
    );
    let printable = key.chars().count() == 1
        && key
            .chars()
            .next()
            .is_some_and(|character| character.is_ascii() && (' '..='~').contains(&character));
    if named || printable {
        Ok(key)
    } else {
        Err(JourneyError::UnknownValue {
            field: "key".into(),
            value: key,
        })
    }
}

fn parse_modifiers(args: &Map<String, Value>) -> Result<u32, JourneyError> {
    let Some(raw) = optional_string(args, "modifiers")? else {
        return Ok(0);
    };
    let mut modifiers = 0;
    let mut saw_modifier = false;
    for token in raw
        .split(',')
        .map(|token| token.trim().to_ascii_lowercase())
    {
        if token.is_empty() {
            continue;
        }
        saw_modifier = true;
        let bit = match token.as_str() {
            "option" | "alt" => 1,
            "control" | "ctrl" => 2,
            "cmd" | "command" => 4,
            "shift" => 8,
            _ => {
                return Err(JourneyError::UnknownValue {
                    field: "modifiers".into(),
                    value: token,
                });
            }
        };
        modifiers |= bit;
    }
    if !saw_modifier {
        return Err(JourneyError::UnknownValue {
            field: "modifiers".into(),
            value: raw,
        });
    }
    Ok(modifiers)
}

fn required_string(args: &Map<String, Value>, field: &'static str) -> Result<String, JourneyError> {
    match args.get(field) {
        None => Err(JourneyError::Missing(field)),
        Some(Value::String(value)) if !value.trim().is_empty() => Ok(value.trim().to_owned()),
        Some(Value::String(_)) => Err(JourneyError::Missing(field)),
        Some(_) => Err(JourneyError::UnknownValue {
            field: field.into(),
            value: "expected string".into(),
        }),
    }
}

fn optional_string(
    args: &Map<String, Value>,
    field: &'static str,
) -> Result<Option<String>, JourneyError> {
    match args.get(field) {
        None => Ok(None),
        Some(Value::String(value)) if value.trim().is_empty() => Ok(None),
        Some(Value::String(value)) => Ok(Some(value.trim().to_owned())),
        Some(_) => Err(JourneyError::UnknownValue {
            field: field.into(),
            value: "expected string".into(),
        }),
    }
}

fn validate_id(field: &'static str, value: &str, prefixes: &[&str]) -> Result<(), JourneyError> {
    if prefixes
        .iter()
        .any(|prefix| value.starts_with(prefix) && value.len() > prefix.len())
        || crate::reads::stable_id_shape(value)
    {
        Ok(())
    } else {
        Err(JourneyError::NotAnId {
            field: field.into(),
            value: value.into(),
        })
    }
}

/// Counts and `diff` retain the pre-existing MCP scalar normalization used by this endpoint.
fn optional_scalar(
    args: &Map<String, Value>,
    field: &'static str,
) -> Result<Option<String>, JourneyError> {
    let Some(value) = args.get(field) else {
        return Ok(None);
    };
    let normalized = match value {
        Value::String(value) => value.clone(),
        Value::Number(value) => value.to_string(),
        Value::Bool(value) => value.to_string(),
        Value::Null | Value::Array(_) | Value::Object(_) => {
            return Err(JourneyError::UnknownValue {
                field: field.into(),
                value: "expected scalar".into(),
            });
        }
    };
    if normalized.trim().is_empty() {
        Ok(None)
    } else {
        Ok(Some(normalized.trim().to_owned()))
    }
}

fn parse_bounded_int(
    field: &'static str,
    value: &str,
    min: u64,
    max: u64,
) -> Result<u64, JourneyError> {
    let parsed = value
        .parse::<u64>()
        .map_err(|_| JourneyError::UnknownValue {
            field: field.into(),
            value: value.into(),
        })?;
    if !(min..=max).contains(&parsed) {
        return Err(JourneyError::OutOfRange {
            field: field.into(),
            value: value.into(),
            min,
            max,
        });
    }
    Ok(parsed)
}

fn parse_diff(args: &Map<String, Value>) -> Result<DiffMode, JourneyError> {
    match optional_scalar(args, "diff")?
        .as_deref()
        .unwrap_or("summary")
    {
        "none" => Ok(DiffMode::None),
        "summary" => Ok(DiffMode::Summary),
        "full" => Ok(DiffMode::Full),
        value => Err(JourneyError::UnknownValue {
            field: "diff".into(),
            value: value.into(),
        }),
    }
}
