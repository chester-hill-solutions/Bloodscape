use crab_agent::{catalog, policy::PolicyEngine, wire};
use crab_protocol::grant::Capability;
use crab_protocol::tool::{ToolProvenance, ToolResult};
use serde_json::{json, Value};

#[test]
fn revision_negotiation_matches_swift_date_fallbacks() {
    for (requested, expected) in [
        (None, "2024-11-05"),
        (Some(""), "2024-11-05"),
        (Some("latest"), "2024-11-05"),
        (Some("v2"), "2024-11-05"),
        (Some("2025-1-01"), "2024-11-05"),
        (Some("2024-01-01"), "2024-11-05"),
        (Some("2024-11-05"), "2024-11-05"),
        (Some("2025-03-26"), "2025-03-26"),
        (Some("2025-04-01"), "2025-03-26"),
        (Some("2025-06-18"), "2025-06-18"),
        (Some("2025-07-01"), "2025-06-18"),
        (Some("2025-11-25"), "2025-11-25"),
        (Some("2026-07-28"), "2025-11-25"),
    ] {
        assert_eq!(
            wire::negotiate_revision(requested),
            expected,
            "requested {requested:?}"
        );
    }
}

#[test]
fn tools_list_has_all_source_descriptors_and_revision_gates() {
    let descriptors = catalog::descriptors();
    assert_eq!(descriptors.len(), 69);
    let floor = wire::tools_list("2024-11-05");
    let march = wire::tools_list("2025-03-26");
    let modern = wire::tools_list("2025-11-25");
    for list in [&floor, &march, &modern] {
        assert_eq!(list["tools"].as_array().unwrap().len(), 69);
    }

    for (index, descriptor) in descriptors.iter().enumerate() {
        for list in [&floor, &march, &modern] {
            let entry = &list["tools"][index];
            assert_eq!(entry["name"], descriptor.name);
            assert_eq!(entry["description"], descriptor.summary);
            assert_eq!(
                entry["inputSchema"],
                serde_json::from_str::<Value>(&descriptor.input_schema).unwrap()
            );
        }
        assert!(floor["tools"][index].get("annotations").is_none());
        assert!(floor["tools"][index].get("outputSchema").is_none());
        assert!(march["tools"][index].get("title").is_none());
        assert!(march["tools"][index].get("outputSchema").is_none());
        let entry = &modern["tools"][index];
        assert!(entry.get("title").is_some());
        assert_eq!(entry["title"], descriptor.title);
        assert_eq!(entry["outputSchema"], wire::output_schema());

        let capability = PolicyEngine::capability_for_tool(&descriptor.name).unwrap();
        let read_only = matches!(capability, Capability::ReadSidebar | Capability::ReadPage)
            && descriptor.name != "run";
        let destructive = matches!(
            descriptor.name.as_str(),
            "close_tab" | "close_tabs" | "close_split"
        );
        let open_world = matches!(descriptor.name.as_str(), "open_tab" | "navigate" | "run");
        assert_eq!(
            entry["annotations"],
            json!({
                "readOnlyHint": read_only,
                "destructiveHint": destructive,
                "idempotentHint": read_only,
                "openWorldHint": open_world,
            }),
            "annotations for {}",
            descriptor.name
        );
    }
}

#[test]
fn include_meta_is_limited_to_current_five_core_tools() {
    let list = wire::tools_list("2025-11-25");
    let marked = list["tools"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|entry| entry.get("_meta").is_some())
        .map(|entry| entry["name"].as_str().unwrap())
        .collect::<Vec<_>>();
    let mut marked_sorted = marked.clone();
    marked_sorted.sort_unstable();
    let mut expected = [
        "get_cooperation",
        "list_tabs",
        "get_page_text",
        "get_element_handles",
        "click",
    ];
    expected.sort_unstable();
    assert_eq!(marked_sorted, expected);
    for entry in list["tools"].as_array().unwrap() {
        if marked.contains(&entry["name"].as_str().unwrap()) {
            assert_eq!(entry["_meta"]["anthropic/alwaysLoad"], true);
        }
    }
}

#[test]
fn success_reply_text_and_structured_content_match_by_revision() {
    let envelope = ToolResult {
        tool: "list_tabs".into(),
        provenance: ToolProvenance::PageContent,
        data: "{\"tabs\":[]}".into(),
        note: Some("fixture".into()),
        call_id: Some("call_abc".into()),
        outcome: None,
        change: None,
        injection_signal: None,
    };
    let old = wire::success(&envelope, "2025-03-26");
    assert!(old.get("structuredContent").is_none());
    let modern = wire::success(&envelope, "2025-06-18");
    let text = modern["content"][0]["text"].as_str().unwrap();
    let parsed: Value = serde_json::from_str(text).unwrap();
    assert_eq!(parsed, modern["structuredContent"]);
    assert_eq!(parsed["provenance"], "pageContent");
    assert_eq!(parsed["call_id"], "call_abc");
}
