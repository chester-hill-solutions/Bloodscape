use crab_protocol::grant::{Capability, SessionGrant, Transport};
use crab_protocol::tool::{
    ToolCallOutcome, ToolDescriptor, ToolProvenance, ToolResult, Verification,
};
use serde_json::Value;
use std::collections::BTreeSet;

fn fixture(name: &str) -> Value {
    let text = match name {
        "tool-models.json" => include_str!("fixtures/tool-models.json"),
        "session-grants.json" => include_str!("fixtures/session-grants.json"),
        "session-grant-capabilities.json" => {
            include_str!("fixtures/session-grant-capabilities.json")
        }
        _ => panic!("unknown fixture"),
    };
    serde_json::from_str(text).expect("valid fixture JSON")
}

fn named_case<'a>(fixture: &'a Value, name: &str) -> &'a Value {
    fixture
        .as_array()
        .unwrap()
        .iter()
        .find(|case| case["name"] == name)
        .unwrap_or_else(|| panic!("fixture case {name} exists"))
}

#[test]
fn tool_results_decode_legacy_and_null_optionals_and_omit_them_on_encode() {
    let source = fixture("tool-models.json");
    let legacy = named_case(&source, "legacy_tool_result");
    let decoded: ToolResult = serde_json::from_value(legacy["wire"].clone()).unwrap();
    assert_eq!(decoded.tool, "get_tab");
    assert_eq!(decoded.provenance, ToolProvenance::PageContent);
    assert_eq!(decoded.note, None);
    assert_eq!(decoded.call_id, None);
    assert_eq!(decoded.outcome, None);
    assert_eq!(decoded.change, None);
    assert_eq!(decoded.injection_signal, None);
    assert_eq!(serde_json::to_value(decoded).unwrap(), legacy["wire"]);

    let explicit_nulls = named_case(&source, "tool_result_with_null_optionals");
    let decoded: ToolResult = serde_json::from_value(explicit_nulls["wire"].clone()).unwrap();
    assert_eq!(decoded.note, None);
    let encoded = serde_json::to_value(decoded).unwrap();
    assert_eq!(encoded["tool"], "list_windows");
    for optional in ["note", "call_id", "outcome", "change", "injection_signal"] {
        assert!(
            encoded.get(optional).is_none(),
            "Swift omits nil key {optional}"
        );
    }
}

#[test]
fn full_tool_result_matches_sanitized_swift_codable_shape() {
    let source = fixture("tool-models.json");
    let case = named_case(&source, "tool_result_with_action_evidence");
    let result: ToolResult = serde_json::from_value(case["wire"].clone()).unwrap();
    let encoded = serde_json::to_value(&result).unwrap();
    assert_eq!(encoded, case["wire"]);
    assert_eq!(result.call_id.as_deref(), Some("call-123"));
    assert_eq!(result.outcome.as_ref().unwrap().verified, Verification::Dom);
    assert_eq!(result.change.as_ref().unwrap().settled_ms, 55);
    assert_eq!(
        result.injection_signal.as_ref().unwrap().pattern_ids,
        ["you-are-now"]
    );
}

#[test]
fn tool_descriptor_camel_case_keys_and_unknown_fields_match_swift() {
    let source = fixture("tool-models.json");
    let case = named_case(&source, "tool_descriptor");
    let descriptor: ToolDescriptor = serde_json::from_value(case["wire"].clone()).unwrap();
    assert_eq!(descriptor.input_schema, case["wire"]["inputSchema"]);
    assert!(descriptor.returns_page_content);
    let encoded = serde_json::to_value(descriptor).unwrap();
    assert_eq!(encoded.get("inputSchema"), case["wire"].get("inputSchema"));
    assert_eq!(
        encoded.get("returnsPageContent"),
        case["wire"].get("returnsPageContent")
    );
    assert!(encoded.get("future_field").is_none());
}

#[test]
fn provenance_and_outcome_verification_use_the_swift_raw_values() {
    let provenance = [
        ("appState", ToolProvenance::AppState),
        ("pageContent", ToolProvenance::PageContent),
        ("agentAuthored", ToolProvenance::AgentAuthored),
    ];
    for (wire, value) in provenance {
        assert_eq!(
            serde_json::from_str::<ToolProvenance>(&format!("\"{wire}\"")).unwrap(),
            value
        );
        assert_eq!(serde_json::to_value(value).unwrap(), wire);
    }

    for (wire, value) in [
        ("none", Verification::None),
        ("dom", Verification::Dom),
        ("server", Verification::Server),
        ("navigation", Verification::Navigation),
    ] {
        assert_eq!(
            serde_json::from_str::<Verification>(&format!("\"{wire}\"")).unwrap(),
            value
        );
        assert_eq!(serde_json::to_value(value).unwrap(), wire);
    }

    let outcome = ToolCallOutcome {
        delivered: true,
        changed: false,
        verified: Verification::None,
        evidence: "input delivered; no DOM change observed".into(),
    };
    let encoded = serde_json::to_value(&outcome).unwrap();
    assert_eq!(encoded["verified"], "none");
    assert!(serde_json::from_value::<Verification>(Value::String("future".into())).is_err());
    assert!(serde_json::from_value::<ToolProvenance>(Value::String("future".into())).is_err());
}

#[test]
fn session_grants_preserve_wire_fields_capability_set_and_transports() {
    let source = fixture("session-grants.json");
    for case in source.as_array().unwrap() {
        let grant: SessionGrant = serde_json::from_value(case["wire"].clone()).unwrap();
        assert_eq!(
            grant.profile_id.raw_value,
            case["wire"]["profileID"]["rawValue"]
        );
        assert_eq!(serde_json::to_value(&grant).unwrap(), case["wire"]);
    }

    for (wire, value) in [
        ("stdio", Transport::Stdio),
        ("http", Transport::Http),
        ("person", Transport::Person),
    ] {
        assert_eq!(
            serde_json::from_str::<Transport>(&format!("\"{wire}\"")).unwrap(),
            value
        );
        assert_eq!(serde_json::to_value(value).unwrap(), wire);
    }

    let duplicate: SessionGrant = serde_json::from_value(serde_json::json!({
        "capabilities": ["read:sidebar", "read:sidebar"],
        "profileID": {"rawValue": "pf_agent"},
        "transport": "stdio"
    }))
    .unwrap();
    assert_eq!(
        duplicate.capabilities,
        BTreeSet::from([Capability::ReadSidebar])
    );
}

#[test]
fn every_capability_raw_value_is_decodable_and_unknown_names_fail_closed() {
    let fixture = fixture("session-grant-capabilities.json");
    let names = fixture["capabilities"].as_array().unwrap();
    assert_eq!(names.len(), 10);
    for name in names {
        let decoded: Capability = serde_json::from_value(name.clone()).unwrap();
        assert_eq!(serde_json::to_value(decoded).unwrap(), *name);
    }

    assert!(serde_json::from_value::<Capability>(Value::String("act:root".into())).is_err());
    assert!(serde_json::from_value::<Transport>(Value::String("socket".into())).is_err());
    assert!(serde_json::from_value::<SessionGrant>(serde_json::json!({
        "capabilities": ["read:sidebar", "act:root"],
        "profileID": {"rawValue": "pf_agent"},
        "transport": "stdio"
    }))
    .is_err());
    // Unlike ToolResult optionals, all SessionGrant fields are required by
    // synthesized Swift Codable and have no backward-compatible defaults.
    assert!(serde_json::from_value::<SessionGrant>(serde_json::json!({
        "capabilities": [], "profileID": {"rawValue": "pf_agent"}
    }))
    .is_err());
}
