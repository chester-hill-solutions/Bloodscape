use crab_agent::{
    catalog,
    reads::{self, LiveTab, ReadContext},
};
use crab_protocol::{
    grant::{Capability, EngineProfileId, SessionGrant, Transport},
    tool::{ToolProvenance, ToolResult},
};
use crab_state::{EngineProfileID, PaneID, SidebarItemID, SpaceID, WindowID, WorkspaceDocument};
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, BTreeSet};

fn document() -> WorkspaceDocument {
    let doc = WorkspaceDocument::bootstrap_single_tab(
        EngineProfileID::new("pf_agent"),
        "Agent",
        "agent-store",
        WindowID::new("ws_main"),
        SpaceID::new("sp_main"),
        PaneID::new("pn_main"),
        SidebarItemID::new("si_tab"),
        "Model title",
        Some("https://model.invalid/".into()),
    );
    let mut value = doc.to_value().unwrap();
    value["document"]["profiles"][0]["isAgentProfile"] = json!(true);
    value["document"]["windows"][0]["spaces"][0]["unpinned"][0]["customTitle"] =
        json!("Pinned label");
    WorkspaceDocument::from_value(value).unwrap()
}

fn document_without_custom_title() -> WorkspaceDocument {
    let mut value = document().to_value().unwrap();
    value["document"]["windows"][0]["spaces"][0]["unpinned"][0]
        .as_object_mut()
        .unwrap()
        .remove("customTitle");
    WorkspaceDocument::from_value(value).unwrap()
}

fn grant(profile: &str) -> SessionGrant {
    SessionGrant {
        capabilities: BTreeSet::from([Capability::ReadSidebar]),
        profile_id: EngineProfileId {
            raw_value: profile.into(),
        },
        transport: Transport::Stdio,
    }
}

fn read(
    tool: &str,
    args: Value,
    doc: &WorkspaceDocument,
    live: &BTreeMap<String, LiveTab>,
) -> Result<ToolResult, reads::ReadError> {
    let args = args.as_object().cloned().unwrap_or_default();
    let active = WindowID::new("ws_main");
    reads::read(
        tool,
        &args,
        &grant("pf_agent"),
        &ReadContext {
            document: doc,
            active_window: &active,
            live,
        },
    )
}

fn assert_subset(actual: &Value, expected: &Value) {
    match expected {
        Value::Object(expected) => {
            let actual = actual.as_object().expect("expected object in projection");
            for (key, value) in expected {
                assert_subset(
                    actual
                        .get(key)
                        .unwrap_or_else(|| panic!("missing projection key {key}")),
                    value,
                );
            }
        }
        Value::Array(expected) => {
            let actual = actual.as_array().expect("expected array in projection");
            assert!(
                actual.len() >= expected.len(),
                "projection array shorter than fixture"
            );
            for (index, value) in expected.iter().enumerate() {
                assert_subset(&actual[index], value);
            }
        }
        _ => assert_eq!(actual, expected),
    }
}

fn assert_fixture(tool: &str, result: &ToolResult, expected: &str) {
    assert_eq!(result.tool, tool);
    let actual: Value = serde_json::from_str(&result.data).unwrap();
    let expected: Value = serde_json::from_str(expected).unwrap();
    assert_subset(&actual, &expected);
}

#[test]
fn catalog_is_complete_and_keeps_the_swift_read_contract() {
    let descriptors = catalog::descriptors();
    assert_eq!(descriptors.len(), 69);
    assert_eq!(
        descriptors
            .iter()
            .map(|d| d.name.as_str())
            .collect::<BTreeSet<_>>()
            .len(),
        69
    );
    for descriptor in &descriptors {
        let schema: Value =
            serde_json::from_str(&descriptor.input_schema).unwrap_or_else(|error| {
                panic!("{} inputSchema is invalid JSON: {error}", descriptor.name)
            });
        assert!(
            schema.is_object(),
            "{} inputSchema is not an object",
            descriptor.name
        );
    }
    let get_tab = catalog::descriptor("get_tab").unwrap();
    assert_eq!(get_tab.title, "Get tab");
    assert!(get_tab
        .input_schema
        .contains("si_*` id (preferred) or a live `tb_*"));
    assert!(get_tab.returns_page_content);
}

#[test]
fn read_family_projects_model_and_live_state_with_custom_title_priority() {
    let doc = document();
    let live = BTreeMap::from([(
        "si_tab".into(),
        LiveTab {
            engine_tab_id: Some("tb_live".into()),
            title: "CEF title".into(),
            url: "https://live.invalid/path".into(),
            is_loading: false,
            can_go_back: true,
            can_go_forward: false,
            progress: 1.0,
            is_muted: false,
            zoom_factor: Some(1.1),
            last_page_read_timed_out_at: None,
            failure: None,
        },
    )]);

    let windows = read("list_windows", json!({}), &doc, &live).unwrap();
    assert_eq!(windows.provenance, ToolProvenance::PageContent);
    assert_fixture(
        "list_windows",
        &windows,
        include_str!("fixtures/read-list-windows.json"),
    );

    let spaces = read("list_spaces", json!({"window_id":"ws_main"}), &doc, &live).unwrap();
    assert_fixture(
        "list_spaces",
        &spaces,
        include_str!("fixtures/read-list-spaces.json"),
    );

    let tabs = read("list_tabs", json!({}), &doc, &live).unwrap();
    assert_fixture(
        "list_tabs",
        &tabs,
        include_str!("fixtures/read-list-tabs.json"),
    );

    let tab = read("get_tab", json!({"tab_id":"si_tab"}), &doc, &live).unwrap();
    assert_fixture("get_tab", &tab, include_str!("fixtures/read-get-tab.json"));
    let tab: Value = serde_json::from_str(&tab.data).unwrap();
    assert_eq!(tab["live"]["can_go_back"], true);
    assert_eq!(tab["live"]["unresponsive"], false);
    assert!(tab.get("live").is_some());

    let context = read("get_active_context", json!({}), &doc, &live).unwrap();
    assert_fixture(
        "get_active_context",
        &context,
        include_str!("fixtures/read-get-active-context.json"),
    );
}

#[test]
fn model_title_is_used_when_live_snapshot_is_absent_and_foreign_scope_fails_closed() {
    let doc = document();
    let no_live = BTreeMap::new();
    let tab = read("get_tab", json!({"tab_id":"si_tab"}), &doc, &no_live).unwrap();
    let tab: Value = serde_json::from_str(&tab.data).unwrap();
    assert_eq!(tab["tab"]["title"], "Pinned label");
    assert!(tab.get("live").is_none());

    let doc = document_without_custom_title();
    let with_live_title = BTreeMap::from([(
        "si_tab".into(),
        LiveTab {
            engine_tab_id: None,
            title: "CEF title".into(),
            url: "https://live.invalid/".into(),
            is_loading: false,
            can_go_back: false,
            can_go_forward: false,
            progress: 1.0,
            is_muted: false,
            zoom_factor: None,
            last_page_read_timed_out_at: None,
            failure: None,
        },
    )]);
    let tab = read(
        "get_tab",
        json!({"tab_id":"si_tab"}),
        &doc,
        &with_live_title,
    )
    .unwrap();
    assert_eq!(
        serde_json::from_str::<Value>(&tab.data).unwrap()["tab"]["title"],
        "CEF title"
    );

    let args = Map::from_iter([("profile_id".into(), json!("pf_other"))]);
    let active = WindowID::new("ws_main");
    let error = reads::read(
        "list_tabs",
        &args,
        &grant("pf_agent"),
        &ReadContext {
            document: &doc,
            active_window: &active,
            live: &no_live,
        },
    )
    .unwrap_err();
    assert_eq!(error.code(), "foreign_item");

    let private = grant("pf_private");
    let error = reads::read(
        "list_profiles",
        &Map::new(),
        &private,
        &ReadContext {
            document: &doc,
            active_window: &active,
            live: &no_live,
        },
    )
    .unwrap_err();
    assert_eq!(error.code(), "state_unavailable");
}

#[test]
fn schema_validators_use_swift_argument_error_codes() {
    assert_eq!(
        catalog::validate_read("get_tab", &Map::new())
            .unwrap_err()
            .code(),
        "missing"
    );
    let malformed = Map::from_iter([("tab_id".into(), json!("not-an-id"))]);
    assert_eq!(
        catalog::validate_read("get_tab", &malformed)
            .unwrap_err()
            .code(),
        "not_an_id"
    );
    let invalid_pin = Map::from_iter([("pinned".into(), json!("maybe"))]);
    assert_eq!(
        catalog::validate_read("list_tabs", &invalid_pin)
            .unwrap_err()
            .code(),
        "unknown_value"
    );
    assert!(catalog::validate_read(
        "list_windows",
        &Map::from_iter([("extra".into(), json!(1))])
    )
    .is_ok());
}
