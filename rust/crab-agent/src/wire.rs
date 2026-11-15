//! Revision-negotiated MCP tools/list and success reply compatibility.

use crate::{catalog, policy::PolicyEngine};
use crab_protocol::tool::ToolResult;
use serde_json::{json, Map, Value};

pub const NEWEST_REVISION: &str = "2025-11-25";
pub const FLOOR_REVISION: &str = "2024-11-05";
const OUTPUT_SCHEMA: &str = r#"{"type":"object","properties":{"tool":{"type":"string"},"provenance":{"type":"string"},"data":{"type":"string"},"note":{"type":"string"},"call_id":{"type":"string"}},"required":["tool","provenance","data"],"additionalProperties":true}"#;

const CORE_NAMES: &[&str] = &[
    "get_cooperation",
    "list_tabs",
    "get_page_text",
    "get_element_handles",
    "click",
];

/// Match Swift `MCPProtocolRevision.negotiate`: exact revisions are echoed; valid later dated
/// revisions receive the newest supported revision no newer than requested; everything else gets
/// the conservative floor.
pub fn negotiate_revision(requested: Option<&str>) -> &'static str {
    let Some(requested) = requested.filter(|value| !value.is_empty()) else {
        return FLOOR_REVISION;
    };
    if !is_dated_revision(requested) {
        return FLOOR_REVISION;
    }
    for supported in ["2025-11-25", "2025-06-18", "2025-03-26", FLOOR_REVISION] {
        if supported == requested || supported < requested {
            return supported;
        }
    }
    FLOOR_REVISION
}

fn is_dated_revision(value: &str) -> bool {
    let parts = value.split('-').collect::<Vec<_>>();
    parts.len() == 3
        && parts[0].len() == 4
        && parts[1].len() == 2
        && parts[2].len() == 2
        && parts
            .iter()
            .all(|part| part.bytes().all(|byte| byte.is_ascii_digit()))
}

fn advertises_annotations(revision: &str) -> bool {
    revision >= "2025-03-26"
}
fn advertises_title_or_schema(revision: &str) -> bool {
    revision >= "2025-06-18"
}

/// Full source-ordered descriptor list, with only fields named by the negotiated revision.
pub fn tools_list(revision: &str) -> Value {
    let annotations = advertises_annotations(revision);
    let modern = advertises_title_or_schema(revision);
    let tools = catalog::descriptors()
        .into_iter()
        .map(|tool| {
            let input_schema: Value = serde_json::from_str(&tool.input_schema)
                .expect("source catalog inputSchema is a JSON value");
            let mut entry = Map::from_iter([
                ("name".into(), Value::String(tool.name.clone())),
                ("description".into(), Value::String(tool.summary)),
                ("inputSchema".into(), input_schema),
            ]);
            if modern {
                entry.insert("title".into(), Value::String(tool.title));
            }
            if annotations {
                let capability = PolicyEngine::capability_for_tool(&tool.name)
                    .expect("every source catalog tool has policy mapping");
                let reads = matches!(
                    capability,
                    crab_protocol::grant::Capability::ReadSidebar
                        | crab_protocol::grant::Capability::ReadPage
                ) && tool.name != "run";
                let destructive = matches!(
                    tool.name.as_str(),
                    "close_tab" | "close_tabs" | "close_split"
                );
                let open_world = matches!(tool.name.as_str(), "open_tab" | "navigate" | "run");
                entry.insert(
                    "annotations".into(),
                    json!({
                        "readOnlyHint": reads,
                        "destructiveHint": destructive,
                        "idempotentHint": reads,
                        "openWorldHint": open_world,
                    }),
                );
            }
            if modern {
                entry.insert(
                    "outputSchema".into(),
                    serde_json::from_str(OUTPUT_SCHEMA)
                        .expect("static output schema is valid JSON"),
                );
            }
            if CORE_NAMES.contains(&tool.name.as_str()) {
                entry.insert("_meta".into(), json!({"anthropic/alwaysLoad": true}));
            }
            Value::Object(entry)
        })
        .collect::<Vec<_>>();
    json!({"tools": tools})
}

/// MCP success response payload (the caller adds JSON-RPC envelope/id). `structuredContent` is
/// exactly the parsed `ToolResult` represented by the content text, and appears from June 2025 on.
pub fn success(envelope: &ToolResult, revision: &str) -> Value {
    let envelope_value = serde_json::to_value(envelope).expect("ToolResult is serializable");
    // Value maps are sorted by serde_json, matching Swift's sorted-key JSONEncoder output.
    let text =
        serde_json::to_string(&envelope_value).expect("ToolResult JSON value is serializable");
    let mut result = Map::from_iter([("content".into(), json!([{"type":"text","text":text}]))]);
    if advertises_title_or_schema(revision) && envelope_value.is_object() {
        result.insert("structuredContent".into(), envelope_value);
    }
    Value::Object(result)
}

pub fn output_schema() -> Value {
    serde_json::from_str(OUTPUT_SCHEMA).expect("static output schema is valid JSON")
}
