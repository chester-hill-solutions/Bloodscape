//! The bounded own-tab action/read seam. This contains no browser engine or workspace duplicate.

use crab_protocol::grant::{Capability, EngineProfileId, SessionGrant, Transport};
use crab_protocol::tool::{ToolProvenance, ToolResult};
use serde::Serialize;
use serde_json::{Map, Value};
use std::collections::BTreeMap;
use std::sync::Mutex;
use std::time::Duration;
use url::Url;

const PAGE_TEXT_DEFAULT: usize = 8_192;
const PAGE_TEXT_MAX: usize = 32_768;
const PAGE_OFFSET_MAX: usize = 1_000_000;
const DOM_OUTLINE_DEFAULT_NODES: u64 = 400;
const DOM_OUTLINE_MAX_NODES: u64 = 2_000;
const NAVIGATION_TIMEOUT_DEFAULT_MS: u64 = 30_000;
const NAVIGATION_TIMEOUT_MAX_MS: u64 = 120_000;
const URL_MAX_BYTES: usize = 8_192;

/// Least authority for open/navigate plus the one page read in this slice.
pub fn own_tab_grant(profile_id: EngineProfileId, transport: Transport) -> SessionGrant {
    SessionGrant {
        capabilities: [
            Capability::ReadSidebar,
            Capability::ReadPage,
            Capability::ActTabsOwn,
        ]
        .into_iter()
        .collect(),
        profile_id,
        transport,
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum JourneyRequest {
    OpenTab {
        url: Option<String>,
        space_id: Option<String>,
    },
    Navigate {
        tab_id: String,
        url: String,
        wait_for: String,
    },
    WaitForNavigation {
        tab_id: String,
        timeout: Duration,
    },
    PageText {
        tab_id: String,
        limit: usize,
        offset: usize,
        mutation_gen: Option<u64>,
        include_option_lists: bool,
    },
    DomOutline {
        tab_id: String,
        max_nodes: usize,
        frame_id: Option<String>,
    },
}

impl JourneyRequest {
    pub fn parse(tool: &str, args: &Map<String, Value>) -> Result<Self, JourneyError> {
        match tool {
            "open_tab" => {
                let url = optional_text(args, "url")?;
                if let Some(url) = &url {
                    validate_web_url("url", url)?;
                }
                let space_id = optional_text(args, "space_id")?;
                if let Some(id) = &space_id {
                    require_prefix("space_id", id, &["sp_"])?;
                }
                Ok(Self::OpenTab { url, space_id })
            }
            "navigate" => {
                let tab_id = required_id(args, "tab_id", &["si_", "tb_"])?;
                let url = required_text(args, "url")?;
                validate_web_url("url", &url)?;
                let wait_for = optional_text(args, "wait_for")?.unwrap_or_else(|| "load".into());
                match wait_for.as_str() {
                    "load" => {}
                    "content_quiet" => {
                        return Err(JourneyError::Unavailable {
                            field: "wait_for".into(),
                            reason:
                                "content_quiet navigation wait is not implemented in this preview"
                                    .into(),
                        })
                    }
                    _ => {
                        return Err(JourneyError::UnknownValue {
                            field: "wait_for".into(),
                            value: wait_for,
                        })
                    }
                }
                Ok(Self::Navigate {
                    tab_id,
                    url,
                    wait_for,
                })
            }
            "wait_for_navigation" => {
                let tab_id = required_id(args, "tab_id", &["si_", "tb_"])?;
                let timeout =
                    optional_uint(args, "timeout_ms")?.unwrap_or(NAVIGATION_TIMEOUT_DEFAULT_MS);
                if !(1..=NAVIGATION_TIMEOUT_MAX_MS).contains(&timeout) {
                    return Err(JourneyError::OutOfRange {
                        field: "timeout_ms".into(),
                        value: timeout.to_string(),
                        min: 1,
                        max: NAVIGATION_TIMEOUT_MAX_MS,
                    });
                }
                Ok(Self::WaitForNavigation {
                    tab_id,
                    timeout: Duration::from_millis(timeout),
                })
            }
            "get_page_text" => {
                let tab_id = required_id(args, "tab_id", &["si_", "tb_"])?;
                if let Some(frame) = optional_text(args, "frame_id")? {
                    return Err(JourneyError::Unavailable { field: "frame_id".into(), reason: format!("frame {frame} is not supported; this slice reads the top document only") });
                }
                let limit =
                    optional_uint(args, "limit")?.unwrap_or(PAGE_TEXT_DEFAULT as u64) as usize;
                if !(1..=PAGE_TEXT_MAX).contains(&limit) {
                    return Err(JourneyError::OutOfRange {
                        field: "limit".into(),
                        value: limit.to_string(),
                        min: 1,
                        max: PAGE_TEXT_MAX as u64,
                    });
                }
                let offset = optional_uint(args, "offset")?.unwrap_or(0) as usize;
                if offset > PAGE_OFFSET_MAX {
                    return Err(JourneyError::OutOfRange {
                        field: "offset".into(),
                        value: offset.to_string(),
                        min: 0,
                        max: PAGE_OFFSET_MAX as u64,
                    });
                }
                let mutation_gen = optional_uint(args, "mutation_gen")?;
                if offset > 0 && mutation_gen.is_none() {
                    return Err(JourneyError::Missing("mutation_gen"));
                }
                let include_option_lists =
                    optional_bool(args, "include_option_lists")?.unwrap_or(false);
                Ok(Self::PageText {
                    tab_id,
                    limit,
                    offset,
                    mutation_gen,
                    include_option_lists,
                })
            }
            "get_dom_outline" => {
                let tab_id = required_id(args, "tab_id", &["si_", "tb_"])?;
                let max_nodes =
                    optional_uint(args, "max_nodes")?.unwrap_or(DOM_OUTLINE_DEFAULT_NODES);
                if !(1..=DOM_OUTLINE_MAX_NODES).contains(&max_nodes) {
                    return Err(JourneyError::OutOfRange {
                        field: "max_nodes".into(),
                        value: max_nodes.to_string(),
                        min: 1,
                        max: DOM_OUTLINE_MAX_NODES,
                    });
                }
                let frame_id = optional_text(args, "frame_id")?;
                if frame_id.is_some() {
                    return Err(JourneyError::Unavailable {
                        field: "frame_id".into(),
                        reason: "frame-scoped DOM outlines are not implemented in this slice"
                            .into(),
                    });
                }
                Ok(Self::DomOutline {
                    tab_id,
                    max_nodes: max_nodes as usize,
                    frame_id,
                })
            }
            _ => Err(JourneyError::Unavailable {
                field: "tool".into(),
                reason: format!("{tool} is outside the own-tab journey slice"),
            }),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{JourneyError, JourneyRequest};
    use serde_json::json;

    #[test]
    fn dom_outline_parser_defaults_bounds_and_refuses_non_top_frames() {
        let args = json!({"tab_id":"si_outline"});
        assert_eq!(
            JourneyRequest::parse("get_dom_outline", args.as_object().unwrap()).unwrap(),
            JourneyRequest::DomOutline {
                tab_id: "si_outline".into(),
                max_nodes: 400,
                frame_id: None,
            }
        );

        let args = json!({"tab_id":"si_outline", "max_nodes":2000});
        assert_eq!(
            JourneyRequest::parse("get_dom_outline", args.as_object().unwrap()).unwrap(),
            JourneyRequest::DomOutline {
                tab_id: "si_outline".into(),
                max_nodes: 2000,
                frame_id: None,
            }
        );

        for max_nodes in [0, 2001] {
            let args = json!({"tab_id":"si_outline", "max_nodes":max_nodes});
            assert!(matches!(
                JourneyRequest::parse("get_dom_outline", args.as_object().unwrap()),
                Err(JourneyError::OutOfRange { field, .. }) if field == "max_nodes"
            ));
        }

        let args = json!({"tab_id":"si_outline", "frame_id":"fr_child"});
        assert!(matches!(
            JourneyRequest::parse("get_dom_outline", args.as_object().unwrap()),
            Err(JourneyError::Unavailable { field, .. }) if field == "frame_id"
        ));
    }
}

fn scalar(value: &Value) -> Option<String> {
    match value {
        Value::String(value) => Some(value.clone()),
        Value::Number(value) => Some(value.to_string()),
        Value::Bool(value) => Some(value.to_string()),
        Value::Null | Value::Array(_) | Value::Object(_) => None,
    }
}

fn optional_text(
    args: &Map<String, Value>,
    field: &'static str,
) -> Result<Option<String>, JourneyError> {
    let Some(value) = args.get(field) else {
        return Ok(None);
    };
    let Some(value) = scalar(value) else {
        return Err(JourneyError::UnknownValue {
            field: field.into(),
            value: value.to_string(),
        });
    };
    let value = value.trim();
    if value.is_empty() {
        return Ok(None);
    }
    Ok(Some(value.to_owned()))
}

fn required_text(args: &Map<String, Value>, field: &'static str) -> Result<String, JourneyError> {
    optional_text(args, field)?.ok_or(JourneyError::Missing(field))
}

fn required_id(
    args: &Map<String, Value>,
    field: &'static str,
    prefixes: &[&str],
) -> Result<String, JourneyError> {
    let value = required_text(args, field)?;
    require_prefix(field, &value, prefixes)?;
    Ok(value)
}

fn require_prefix(field: &'static str, value: &str, prefixes: &[&str]) -> Result<(), JourneyError> {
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

fn optional_uint(
    args: &Map<String, Value>,
    field: &'static str,
) -> Result<Option<u64>, JourneyError> {
    let Some(value) = args.get(field) else {
        return Ok(None);
    };
    let raw = scalar(value).ok_or_else(|| JourneyError::UnknownValue {
        field: field.into(),
        value: value.to_string(),
    })?;
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Ok(None);
    }
    let parsed = trimmed
        .parse::<i128>()
        .map_err(|_| JourneyError::UnknownValue {
            field: field.into(),
            value: trimmed.into(),
        })?;
    if parsed < 0 {
        return Err(JourneyError::OutOfRange {
            field: field.into(),
            value: trimmed.into(),
            min: 0,
            max: u64::MAX,
        });
    }
    u64::try_from(parsed)
        .map(Some)
        .map_err(|_| JourneyError::UnknownValue {
            field: field.into(),
            value: trimmed.into(),
        })
}

fn optional_bool(
    args: &Map<String, Value>,
    field: &'static str,
) -> Result<Option<bool>, JourneyError> {
    let Some(value) = args.get(field) else {
        return Ok(None);
    };
    match value {
        Value::Bool(value) => Ok(Some(*value)),
        _ => match scalar(value).as_deref().map(str::trim) {
            Some("true") => Ok(Some(true)),
            Some("false") => Ok(Some(false)),
            Some(value) => Err(JourneyError::UnknownValue {
                field: field.into(),
                value: value.into(),
            }),
            None => Err(JourneyError::UnknownValue {
                field: field.into(),
                value: value.to_string(),
            }),
        },
    }
}

fn validate_web_url(field: &'static str, raw: &str) -> Result<(), JourneyError> {
    let parsed = Url::parse(raw).ok();
    let allowed = parsed.as_ref().is_some_and(|url| {
        matches!(url.scheme(), "http" | "https")
            && url.host().is_some()
            && url.username().is_empty()
            && url.password().is_none()
    });
    if !allowed || raw.as_bytes().len() > URL_MAX_BYTES || raw.chars().any(char::is_whitespace) {
        return Err(JourneyError::UnknownValue {
            field: field.into(),
            value: raw.into(),
        });
    }
    Ok(())
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum JourneyError {
    Missing(&'static str),
    NotAnId {
        field: String,
        value: String,
    },
    UnknownValue {
        field: String,
        value: String,
    },
    OutOfRange {
        field: String,
        value: String,
        min: u64,
        max: u64,
    },
    Unavailable {
        field: String,
        reason: String,
    },
    ForeignSession {
        item_id: String,
    },
    AlreadyOwned {
        item_id: String,
    },
    UnvalidatedPageRead,
}

impl JourneyError {
    pub fn code(&self) -> &'static str {
        match self {
            Self::Missing(_) => "missing",
            Self::NotAnId { .. } => "not_an_id",
            Self::UnknownValue { .. } => "unknown_value",
            Self::OutOfRange { .. } => "out_of_range",
            Self::Unavailable { .. } => "unavailable",
            Self::ForeignSession { .. } => "foreign_item",
            Self::AlreadyOwned { .. } => "already_owned",
            Self::UnvalidatedPageRead => "unvalidated_page_read",
        }
    }
}

impl std::fmt::Display for JourneyError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Missing(field) => write!(f, "Supply required argument {field}."),
            Self::NotAnId { field, value } => write!(f, "Send a well-formed id for {field}; the caller sent {value}."),
            Self::UnknownValue { field, value } => write!(f, "Send a value {field} accepts; the caller sent {value}."),
            Self::OutOfRange { field, value, min, max } => write!(f, "{field} must be between {min} and {max}; the caller sent {value}."),
            Self::Unavailable { field, reason } => write!(f, "{field} is unavailable: {reason}"),
            Self::ForeignSession { item_id } => write!(f, "The tab {item_id} is outside this session's own tabs."),
            Self::AlreadyOwned { item_id } => write!(f, "Tab {item_id} already has an owner."),
            Self::UnvalidatedPageRead => f.write_str("Page output is withheld until document identity and session ownership are validated."),
        }
    }
}
impl std::error::Error for JourneyError {}

/// Ephemeral authority metadata only. WorkspaceDocument remains the sole topology/state owner.
#[derive(Default)]
pub struct TabOwnership {
    owners: Mutex<BTreeMap<String, String>>,
}

impl TabOwnership {
    pub fn new() -> Self {
        Self::default()
    }
    pub fn claim_new(&self, session_id: &str, item_id: &str) -> Result<(), JourneyError> {
        let mut owners = self
            .owners
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if owners.contains_key(item_id) {
            return Err(JourneyError::AlreadyOwned {
                item_id: item_id.into(),
            });
        }
        owners.insert(item_id.into(), session_id.into());
        Ok(())
    }
    pub fn require_owner(&self, session_id: &str, item_id: &str) -> Result<(), JourneyError> {
        let owners = self
            .owners
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if owners.get(item_id).is_some_and(|owner| owner == session_id) {
            Ok(())
        } else {
            Err(JourneyError::ForeignSession {
                item_id: item_id.into(),
            })
        }
    }
    /// Release one item's authority when its tab is closed by its owner.
    ///
    /// Returns whether `session_id` actually held the claim; another session's
    /// claim is never removed.
    pub fn release(&self, session_id: &str, item_id: &str) -> bool {
        let mut owners = self
            .owners
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if owners.get(item_id).is_some_and(|owner| owner == session_id) {
            owners.remove(item_id);
            true
        } else {
            false
        }
    }
    /// For the engine's idle reaper only, after it has closed the supplied tabs.
    /// Client-initiated closes must use the owner-checked `release` instead.
    pub fn forget_reclaimed(&self, closed: &[String]) {
        let mut owners = self
            .owners
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        for id in closed {
            owners.remove(id);
        }
    }
    /// Detaches authority while leaving WorkspaceDocument items and engine browsers untouched.
    pub fn detach_session(&self, session_id: &str) -> Vec<String> {
        let mut owners = self
            .owners
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let detached = owners
            .iter()
            .filter(|(_, owner)| owner.as_str() == session_id)
            .map(|(item, _)| item.clone())
            .collect::<Vec<_>>();
        for item in &detached {
            owners.remove(item);
        }
        detached
    }
}

#[derive(Serialize)]
struct ActionData<'a> {
    tab_id: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    url: Option<&'a str>,
}

pub fn action_result(tool: &str, item_id: &str, url: Option<&str>, note: &str) -> ToolResult {
    let data = serde_json::to_value(ActionData {
        tab_id: item_id,
        url,
    })
    .expect("action payload serializes");
    ToolResult {
        tool: tool.into(),
        provenance: ToolProvenance::AppState,
        data: serde_json::to_string(&data).expect("action JSON serializes"),
        note: Some(note.into()),
        call_id: None,
        outcome: None,
        change: None,
        injection_signal: None,
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct NavigationObservation {
    pub url: Option<String>,
    pub title: String,
    pub is_loading: bool,
    pub timed_out: bool,
    /// Already formatted ISO-8601 timestamp from the owner that observed the navigation.
    pub observed_at: String,
}

#[derive(Serialize)]
struct NavigationData<'a> {
    tab_id: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    url: Option<&'a str>,
    title: &'a str,
    is_loading: bool,
    timed_out: bool,
    observed_at: &'a str,
}

pub fn navigation_wait_result(item_id: &str, observation: &NavigationObservation) -> ToolResult {
    let data = serde_json::to_value(NavigationData {
        tab_id: item_id,
        url: observation.url.as_deref(),
        title: &observation.title,
        is_loading: observation.is_loading,
        timed_out: observation.timed_out,
        observed_at: &observation.observed_at,
    })
    .expect("navigation payload serializes");
    let note = if observation.timed_out {
        "The tab was still loading when the budget ran out; the fields below are the state at that moment."
    } else {
        "The tab is not loading. The wait returned as soon as it settled, or immediately if it already had."
    };
    ToolResult {
        tool: "wait_for_navigation".into(),
        provenance: ToolProvenance::PageContent,
        data: serde_json::to_string(&data).expect("navigation JSON serializes"),
        note: Some(note.into()),
        call_id: None,
        outcome: None,
        change: None,
        injection_signal: None,
    }
}

/// Values from the browser owner after it has verified the item/session lease and the captured
/// document identity. `identity_validated` is mandatory so callers cannot silently emit a false
/// stale/document-change signal from an unverified default.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ValidatedPageText {
    pub identity_validated: bool,
    pub title: String,
    pub url: Option<String>,
    pub text: String,
    pub truncated: bool,
    pub offset: usize,
    pub next_offset: usize,
    pub total_bytes: usize,
    pub mutation_gen: u64,
    pub status: String,
    pub challenge: Option<Value>,
    pub stale_authority: bool,
    pub document_changed: bool,
    pub note: String,
}

pub fn page_text_result(
    item_id: &str,
    page: &ValidatedPageText,
) -> Result<ToolResult, JourneyError> {
    if !page.identity_validated {
        return Err(JourneyError::UnvalidatedPageRead);
    }
    let mut data = Map::from_iter([
        ("tab_id".into(), Value::String(item_id.into())),
        ("title".into(), Value::String(page.title.clone())),
        ("text".into(), Value::String(page.text.clone())),
        ("bytes".into(), Value::from(page.text.len())),
        ("truncated".into(), Value::Bool(page.truncated)),
        ("offset".into(), Value::from(page.offset)),
        ("next_offset".into(), Value::from(page.next_offset)),
        ("total_bytes".into(), Value::from(page.total_bytes)),
        ("mutation_gen".into(), Value::from(page.mutation_gen)),
        ("status".into(), Value::String(page.status.clone())),
        ("stale_authority".into(), Value::Bool(page.stale_authority)),
        (
            "document_changed".into(),
            Value::Bool(page.document_changed),
        ),
    ]);
    if let Some(url) = &page.url {
        data.insert("url".into(), Value::String(url.clone()));
    }
    if let Some(challenge) = &page.challenge {
        data.insert("challenge".into(), challenge.clone());
    }
    Ok(ToolResult {
        tool: "get_page_text".into(),
        provenance: ToolProvenance::PageContent,
        data: serde_json::to_string(&Value::Object(data)).expect("page text JSON serializes"),
        note: Some(page.note.clone()),
        call_id: None,
        outcome: None,
        change: None,
        injection_signal: None,
    })
}
