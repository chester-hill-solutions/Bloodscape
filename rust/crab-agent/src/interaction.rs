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

/// Explicitly broader than `own_tab_grant`; existing journey sessions remain unchanged.
pub fn interaction_grant(profile_id: EngineProfileId, transport: Transport) -> SessionGrant {
    let mut grant = own_tab_grant(profile_id, transport);
    grant.capabilities.insert(Capability::ActPage);
    grant
}

/// Element read and two actions, matching the existing catalog names and wire fields.
#[derive(Clone, Debug, Eq, PartialEq)]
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
            _ => Err(JourneyError::Unavailable {
                field: "tool".into(),
                reason: format!("{tool} is outside the page-interaction slice"),
            }),
        }
    }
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
