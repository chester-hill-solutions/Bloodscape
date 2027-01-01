use crab_agent::journey::{
    action_result, own_tab_grant, page_text_result, JourneyError, JourneyRequest,
    NavigationObservation, TabOwnership, ValidatedPageText,
};
use crab_agent::policy::{is_read_only, permits};
use crab_protocol::grant::{Capability, EngineProfileId, Transport};
use crab_protocol::tool::{ToolProvenance, ToolResult};
use serde_json::{json, Map, Value};
use std::time::Duration;

fn profile() -> EngineProfileId {
    EngineProfileId {
        raw_value: "pf_agent_fixture".into(),
    }
}
fn parse(tool: &str, value: Value) -> Result<JourneyRequest, JourneyError> {
    JourneyRequest::parse(tool, value.as_object().unwrap())
}
#[test]
fn grant_contains_only_read_own_tabs_actions_and_page_read() {
    let grant = own_tab_grant(profile(), Transport::Stdio);
    assert!(!is_read_only(&grant));
    assert!(permits(&grant, Capability::ReadSidebar));
    assert!(permits(&grant, Capability::ReadPage));
    assert!(permits(&grant, Capability::ActTabsOwn));
    assert!(!permits(&grant, Capability::ActPage));
    assert!(!permits(&grant, Capability::AskUser));
    let wire = serde_json::to_value(grant).unwrap();
    assert_eq!(
        wire["capabilities"],
        json!(["read:sidebar", "read:page", "act:tabs(own)"])
    );
}

#[test]
fn request_parser_keeps_safe_http_journey_and_exact_defaults() {
    assert_eq!(
        parse("open_tab", json!({})).unwrap(),
        JourneyRequest::OpenTab {
            url: None,
            space_id: None
        }
    );
    assert_eq!(
        parse(
            "open_tab",
            json!({"url":"https://example.test/path","space_id":"sp_agent"})
        )
        .unwrap(),
        JourneyRequest::OpenTab {
            url: Some("https://example.test/path".into()),
            space_id: Some("sp_agent".into())
        }
    );
    assert_eq!(
        parse(
            "navigate",
            json!({"tab_id":"si_example","url":"http://example.test/"})
        )
        .unwrap(),
        JourneyRequest::Navigate {
            tab_id: "si_example".into(),
            url: "http://example.test/".into(),
            wait_for: "load".into()
        }
    );
    assert_eq!(
        parse("wait_for_navigation", json!({"tab_id":"tb_123"})).unwrap(),
        JourneyRequest::WaitForNavigation {
            tab_id: "tb_123".into(),
            timeout: Duration::from_millis(30_000)
        }
    );
    assert_eq!(
        parse("get_page_text", json!({"tab_id":"si_example"})).unwrap(),
        JourneyRequest::PageText {
            tab_id: "si_example".into(),
            limit: 8192,
            offset: 0,
            mutation_gen: None,
            include_option_lists: false
        }
    );
}

#[test]
fn parser_refuses_unsafe_url_unimplemented_wait_and_non_top_frames() {
    for raw in [
        "file:///etc/passwd",
        "javascript:alert(1)",
        "data:text/html,hello",
        "https://user:pass@example.test",
        "ftp://example.test",
    ] {
        assert_eq!(
            parse("open_tab", json!({"url":raw})).unwrap_err().code(),
            "unknown_value",
            "{raw}"
        );
    }
    assert_eq!(
        parse(
            "navigate",
            json!({"tab_id":"si_a","url":"https://example.test","wait_for":"content_quiet"})
        )
        .unwrap_err()
        .code(),
        "unavailable"
    );
    assert_eq!(
        parse(
            "get_page_text",
            json!({"tab_id":"si_a","frame_id":"fr_child"})
        )
        .unwrap_err()
        .code(),
        "unavailable"
    );
}

#[test]
fn page_text_parser_preserves_utf8_cursor_options_and_bounds() {
    assert_eq!(parse("get_page_text", json!({"tab_id":"si_a","offset":5,"mutation_gen":7,"limit":16,"include_option_lists":true})).unwrap(),
        JourneyRequest::PageText { tab_id:"si_a".into(), limit:16, offset:5, mutation_gen:Some(7), include_option_lists:true });
    assert_eq!(
        parse("get_page_text", json!({"tab_id":"si_a","offset":5})).unwrap_err(),
        JourneyError::Missing("mutation_gen")
    );
    assert_eq!(
        parse("get_page_text", json!({"tab_id":"si_a","limit":32769}))
            .unwrap_err()
            .code(),
        "out_of_range"
    );
    assert_eq!(
        parse(
            "wait_for_navigation",
            json!({"tab_id":"si_a","timeout_ms":120001})
        )
        .unwrap_err()
        .code(),
        "out_of_range"
    );
    assert_eq!(
        parse("navigate", json!({"url":"https://example.test"})).unwrap_err(),
        JourneyError::Missing("tab_id")
    );
    assert_eq!(
        parse(
            "navigate",
            json!({"tab_id":"sidebar_item","url":"https://example.test"})
        )
        .unwrap_err()
        .code(),
        "not_an_id"
    );
}

#[test]
fn tab_ownership_is_ephemeral_and_disconnect_does_not_close_or_remove_model_items() {
    let ownership = TabOwnership::new();
    ownership.claim_new("session-a", "si_a").unwrap();
    assert!(ownership.require_owner("session-a", "si_a").is_ok());
    assert_eq!(
        ownership.require_owner("session-b", "si_a").unwrap_err(),
        JourneyError::ForeignSession {
            item_id: "si_a".into()
        }
    );
    assert_eq!(
        ownership.claim_new("session-b", "si_a").unwrap_err(),
        JourneyError::AlreadyOwned {
            item_id: "si_a".into()
        }
    );
    // A close by the owner releases only its own claim.
    assert!(!ownership.release("session-b", "si_a"));
    assert!(ownership.require_owner("session-a", "si_a").is_ok());
    assert!(ownership.release("session-a", "si_a"));
    assert!(!ownership.release("session-a", "si_a"));
    assert_eq!(
        ownership.require_owner("session-a", "si_a").unwrap_err(),
        JourneyError::ForeignSession {
            item_id: "si_a".into()
        }
    );
    ownership.claim_new("session-a", "si_a").unwrap();
    assert_eq!(ownership.detach_session("session-a"), vec!["si_a"]);
    assert_eq!(
        ownership.require_owner("session-a", "si_a").unwrap_err(),
        JourneyError::ForeignSession {
            item_id: "si_a".into()
        }
    );
    // The registry contains only authority metadata; detaching cannot mutate the workspace or browser.
    assert_eq!(ownership.detach_session("session-b"), Vec::<String>::new());
}

#[test]
fn idle_reclamation_forgets_only_the_closed_tabs() {
    let ownership = TabOwnership::new();
    ownership.claim_new("a", "si_idle").unwrap();
    ownership.claim_new("a", "si_live").unwrap();
    ownership.claim_new("b", "si_other").unwrap();
    ownership.forget_reclaimed(&["si_idle".into(), "si_unowned".into()]);
    assert!(ownership.require_owner("a", "si_idle").is_err());
    assert_eq!(ownership.detach_session("a"), vec!["si_live"]);
    assert!(ownership.require_owner("b", "si_other").is_ok());
}

#[test]
fn action_navigation_and_page_result_envelopes_match_swift_fixtures() {
    let open: ToolResult =
        serde_json::from_str(include_str!("fixtures/journey-open-result.json")).unwrap();
    assert_eq!(
        action_result(
            "open_tab",
            "si_fixture",
            Some("https://example.test/"),
            "Opened a tab."
        ),
        open
    );
    assert_eq!(open.provenance, ToolProvenance::AppState);

    let nav: ToolResult =
        serde_json::from_str(include_str!("fixtures/journey-navigation-result.json")).unwrap();
    let observation = NavigationObservation {
        url: Some("https://example.test/".into()),
        title: "Example Domain".into(),
        is_loading: false,
        timed_out: false,
        observed_at: "2026-11-14T12:00:00.000Z".into(),
    };
    assert_eq!(
        crab_agent::journey::navigation_wait_result("si_fixture", &observation),
        nav
    );
    assert_eq!(nav.provenance, ToolProvenance::PageContent);

    let page: ToolResult =
        serde_json::from_str(include_str!("fixtures/journey-page-text-result.json")).unwrap();
    let data: Value = serde_json::from_str(&page.data).unwrap();
    let observation = ValidatedPageText {
        identity_validated: true,
        title: "Example Domain".into(),
        url: Some("https://example.test/".into()),
        text: "é🐚".into(),
        truncated: true,
        offset: 2,
        next_offset: 8,
        total_bytes: 9,
        mutation_gen: 4,
        status: "more".into(),
        challenge: None,
        stale_authority: false,
        document_changed: false,
        note: "More page content is available.".into(),
    };
    assert_eq!(data["bytes"], 6);
    assert_eq!(page_text_result("si_fixture", &observation).unwrap(), page);
    assert_eq!(page.provenance, ToolProvenance::PageContent);
}

#[test]
fn page_result_cannot_claim_clear_identity_without_validation() {
    let unvalidated = ValidatedPageText {
        identity_validated: false,
        title: String::new(),
        url: None,
        text: String::new(),
        truncated: false,
        offset: 0,
        next_offset: 0,
        total_bytes: 0,
        mutation_gen: 0,
        status: "empty".into(),
        challenge: None,
        stale_authority: false,
        document_changed: false,
        note: String::new(),
    };
    assert_eq!(
        page_text_result("si_a", &unvalidated).unwrap_err(),
        JourneyError::UnvalidatedPageRead
    );
}

#[test]
fn fixtures_are_json_objects_and_fixture_provenance_is_documented() {
    let _: Map<String, Value> =
        serde_json::from_str(include_str!("fixtures/journey-open-result.json")).unwrap();
    let provenance = include_str!("fixtures/journey-provenance.md");
    assert!(provenance.contains("BrowserSnapshot.action"));
    assert!(provenance.contains("not from a live browser/profile"));
}
