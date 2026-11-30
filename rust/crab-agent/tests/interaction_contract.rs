use crab_agent::{
    interaction::{
        interaction_grant, DiffMode, InteractionRequest, ScreenshotOutput, SelectionChoice,
        SelectionTarget,
    },
    journey::own_tab_grant,
};
use crab_protocol::grant::{Capability, EngineProfileId, Transport};
use serde_json::{json, Value};
use std::collections::BTreeSet;

fn profile() -> EngineProfileId {
    EngineProfileId {
        raw_value: "pf_interaction_fixture".into(),
    }
}

fn parse(tool: &str, args: Value) -> Result<InteractionRequest, crab_agent::journey::JourneyError> {
    InteractionRequest::parse(tool, args.as_object().expect("arguments object"))
}

#[test]
fn interaction_grant_adds_only_explicit_page_action_authority() {
    let ordinary = own_tab_grant(profile(), Transport::Stdio);
    assert_eq!(
        ordinary.capabilities,
        BTreeSet::from([
            Capability::ReadSidebar,
            Capability::ReadPage,
            Capability::ActTabsOwn
        ]),
    );
    assert!(!ordinary.capabilities.contains(&Capability::ActPage));
    assert!(!ordinary.capabilities.contains(&Capability::UploadFile));

    let interaction = interaction_grant(profile(), Transport::Stdio);
    assert_eq!(
        interaction.capabilities,
        BTreeSet::from([
            Capability::ReadSidebar,
            Capability::ReadPage,
            Capability::ActTabsOwn,
            Capability::ActPage,
            // The windowless interaction surface advertises upload_file, so the
            // interaction grant carries its capability. Read-only and journey
            // grants stay as they were.
            Capability::UploadFile,
        ]),
    );
    assert!(!interaction.capabilities.contains(&Capability::AskUser));
    assert!(!interaction
        .capabilities
        .contains(&Capability::ExecuteScript));
}

#[test]
fn upload_file_accepts_only_a_plain_inbox_name_and_the_top_document() {
    assert_eq!(
        parse(
            "upload_file",
            json!({"tab_id":"si_tab","selector":"input[name=attachment]","name":"report.pdf"})
        )
        .unwrap(),
        InteractionRequest::UploadFile {
            tab_id: "si_tab".into(),
            selector: "input[name=attachment]".into(),
            name: "report.pdf".into(),
        },
    );

    assert_eq!(
        parse(
            "upload_file",
            json!({"tab_id":"si_tab","selector":"input","name":""})
        )
        .unwrap_err()
        .code(),
        "missing",
        "an empty value is absent, not a file name"
    );
    for name in [".", "..", "dir/report.pdf", "..\\report.pdf"] {
        assert_eq!(
            parse(
                "upload_file",
                json!({"tab_id":"si_tab","selector":"input","name":name})
            )
            .unwrap_err()
            .code(),
            "unknown_value",
            "{name:?} must be refused as a path, not a plain name"
        );
    }
    assert_eq!(
        parse(
            "upload_file",
            json!({"tab_id":"si_tab","selector":"input","name":"x".repeat(256)})
        )
        .unwrap_err()
        .code(),
        "unknown_value",
    );
    assert_eq!(
        parse(
            "upload_file",
            json!({"tab_id":"si_tab","selector":"x".repeat(8193),"name":"a.txt"})
        )
        .unwrap_err()
        .code(),
        "out_of_range",
    );
    assert_eq!(
        parse(
            "upload_file",
            json!({"tab_id":"si_tab","selector":"input","name":"a.txt","frame_id":"fr_child"})
        )
        .unwrap_err()
        .code(),
        "unavailable",
    );
    assert_eq!(
        parse("upload_file", json!({"tab_id":"si_tab","selector":"input"}))
            .unwrap_err()
            .code(),
        "missing",
    );
}

#[test]
fn element_read_defaults_and_validates_own_tab_ids_and_bounds() {
    assert_eq!(
        parse("get_element_handles", json!({"tab_id":"si_tab"})).unwrap(),
        InteractionRequest::ElementHandles {
            tab_id: "si_tab".into(),
            max_handles: 200,
            selector: None,
            frame_id: None,
        },
    );
    assert_eq!(
        parse(
            "get_element_handles",
            json!({"tab_id":"tb_live","max_handles":"1000","selector":" #items > button "})
        )
        .unwrap(),
        InteractionRequest::ElementHandles {
            tab_id: "tb_live".into(),
            max_handles: 1000,
            selector: Some("#items > button".into()),
            frame_id: None,
        },
    );
    assert_eq!(
        parse("get_element_handles", json!({"tab_id":"tab_bad"}))
            .unwrap_err()
            .code(),
        "not_an_id"
    );
    assert_eq!(
        parse("get_element_handles", json!({"tab_id":4}))
            .unwrap_err()
            .code(),
        "unknown_value"
    );
    assert_eq!(
        parse(
            "get_element_handles",
            json!({"tab_id":"si_tab","max_handles":0})
        )
        .unwrap_err()
        .code(),
        "out_of_range"
    );
    assert_eq!(
        parse(
            "get_element_handles",
            json!({"tab_id":"si_tab","max_handles":1001})
        )
        .unwrap_err()
        .code(),
        "out_of_range"
    );
}

#[test]
fn element_selector_is_bounded_and_frame_use_is_explicitly_unavailable() {
    assert!(parse(
        "get_element_handles",
        json!({"tab_id":"si_tab","selector":"x".repeat(8192)})
    )
    .is_ok());
    assert_eq!(
        parse(
            "get_element_handles",
            json!({"tab_id":"si_tab","selector":"x".repeat(8193)})
        )
        .unwrap_err()
        .code(),
        "out_of_range",
    );
    assert_eq!(
        parse(
            "get_element_handles",
            json!({"tab_id":"si_tab","frame_id":"fr_child"})
        )
        .unwrap_err()
        .code(),
        "unavailable",
    );
    assert_eq!(
        parse(
            "get_element_handles",
            json!({"tab_id":"si_tab","frame_id":[]})
        )
        .unwrap_err()
        .code(),
        "unknown_value",
    );
}

#[test]
fn click_defaults_and_scalar_normalization_are_closed_and_bounded() {
    assert_eq!(
        parse("click", json!({"tab_id":"si_tab","handle":"eh_1"})).unwrap(),
        InteractionRequest::Click {
            tab_id: "si_tab".into(),
            handle: "eh_1".into(),
            click_count: 1,
            diff: DiffMode::Summary,
        },
    );
    assert_eq!(
        parse(
            "click",
            json!({"tab_id":"tb_live","handle":"eh_7","click_count":"2","diff":"full"})
        )
        .unwrap(),
        InteractionRequest::Click {
            tab_id: "tb_live".into(),
            handle: "eh_7".into(),
            click_count: 2,
            diff: DiffMode::Full,
        },
    );
    assert_eq!(
        parse("click", json!({"tab_id":"si_tab","handle":"si_not_handle"}))
            .unwrap_err()
            .code(),
        "not_an_id"
    );
    assert_eq!(
        parse(
            "click",
            json!({"tab_id":"si_tab","handle":"eh_1","click_count":3})
        )
        .unwrap_err()
        .code(),
        "out_of_range"
    );
    assert_eq!(
        parse(
            "click",
            json!({"tab_id":"si_tab","handle":"eh_1","diff":"verbose"})
        )
        .unwrap_err()
        .code(),
        "unknown_value"
    );
    assert_eq!(
        parse(
            "click",
            json!({"tab_id":"si_tab","handle":"eh_1","diff":{}})
        )
        .unwrap_err()
        .code(),
        "unknown_value"
    );
}

#[test]
fn fill_preserves_whitespace_allows_clear_and_never_echoes_large_text_in_error() {
    let value = parse(
        "fill",
        json!({"tab_id":"si_tab","handle":"eh_1","text":"  café\n ","diff":"none"}),
    )
    .unwrap();
    assert_eq!(
        value,
        InteractionRequest::Fill {
            tab_id: "si_tab".into(),
            handle: "eh_1".into(),
            text: "  café\n ".into(),
            diff: DiffMode::None,
        }
    );
    assert_eq!(
        parse("fill", json!({"tab_id":"si_tab","handle":"eh_1","text":""})).unwrap(),
        InteractionRequest::Fill {
            tab_id: "si_tab".into(),
            handle: "eh_1".into(),
            text: String::new(),
            diff: DiffMode::Summary,
        }
    );
    assert!(parse(
        "fill",
        json!({"tab_id":"si_tab","handle":"eh_1","text":"é".repeat(16_384)})
    )
    .is_ok());
    let oversized = format!("private-value-{}", "x".repeat(32_768));
    let error = parse(
        "fill",
        json!({"tab_id":"si_tab","handle":"eh_1","text":oversized}),
    )
    .unwrap_err();
    assert_eq!(error.code(), "out_of_range");
    assert!(!error.to_string().contains("private-value"));
    assert_eq!(
        parse("fill", json!({"tab_id":"si_tab","handle":"eh_1"}))
            .unwrap_err()
            .code(),
        "missing"
    );
    assert_eq!(
        parse(
            "fill",
            json!({"tab_id":"si_tab","handle":"eh_1","text":false})
        )
        .unwrap_err()
        .code(),
        "unknown_value"
    );
}

#[test]
fn fill_audit_payload_contains_only_the_argument_digest() {
    use crab_agent::audit::{AuditEntry, AuditOutcome};
    use std::collections::BTreeMap;

    let secret_text = "user-entered-credential-do-not-log";
    let entry = AuditEntry::from_call(
        "2026-11-15T12:00:00.000Z",
        Transport::Stdio,
        "fill",
        &BTreeMap::from([
            ("tab_id".into(), "si_owned".into()),
            ("handle".into(), "eh_12".into()),
            ("text".into(), secret_text.into()),
        ]),
        &BTreeSet::from(["si_owned".into()]),
        AuditOutcome::Allowed,
        Some("call_fixture".into()),
    )
    .unwrap();
    let encoded = serde_json::to_string(&entry).unwrap();
    assert!(!encoded.contains(secret_text));
    assert_eq!(entry.value_digest, None);
    assert_eq!(entry.target_ids, vec!["si_owned"]);
}

#[test]
fn remaining_page_actions_parse_closed_bounded_requests() {
    assert_eq!(
        parse("scroll", json!({"tab_id":"si_tab"})).unwrap(),
        InteractionRequest::Scroll {
            tab_id: "si_tab".into(),
            delta_x: 0.0,
            delta_y: 0.0,
        }
    );
    assert_eq!(
        parse(
            "scroll",
            json!({"tab_id":"si_tab","delta_x":-9_000.0,"delta_y":125.5})
        )
        .unwrap(),
        InteractionRequest::Scroll {
            tab_id: "si_tab".into(),
            delta_x: -5_000.0,
            delta_y: 125.5,
        }
    );
    assert_eq!(
        parse("scroll", json!({"tab_id":"si_tab","delta_y":"20"}))
            .unwrap_err()
            .code(),
        "unknown_value"
    );

    assert_eq!(
        parse("screenshot", json!({"tab_id":"si_tab"})).unwrap(),
        InteractionRequest::Screenshot {
            tab_id: "si_tab".into(),
            max_pixel_size: 1_200,
            full_page: false,
            output: ScreenshotOutput::Inline,
        }
    );
    assert_eq!(
        parse(
            "screenshot",
            json!({"tab_id":"si_tab","max_pixel_size":200,"full_page":true,"output":"file"})
        )
        .unwrap(),
        InteractionRequest::Screenshot {
            tab_id: "si_tab".into(),
            max_pixel_size: 200,
            full_page: true,
            output: ScreenshotOutput::File,
        }
    );
    assert_eq!(
        parse("screenshot", json!({"tab_id":"si_tab","max_pixel_size":0}))
            .unwrap_err()
            .code(),
        "out_of_range"
    );
    assert_eq!(
        parse("screenshot", json!({"tab_id":"si_tab","output":"stream"}))
            .unwrap_err()
            .code(),
        "unknown_value"
    );

    assert_eq!(
        parse(
            "scroll_into_view",
            json!({"tab_id":"si_tab","handle":"eh_9"})
        )
        .unwrap(),
        InteractionRequest::ScrollIntoView {
            tab_id: "si_tab".into(),
            handle: "eh_9".into(),
        }
    );
    assert_eq!(
        parse("scroll_into_view", json!({"tab_id":"si_tab"}))
            .unwrap_err()
            .code(),
        "missing"
    );
    assert_eq!(
        parse(
            "scroll_into_view",
            json!({"tab_id":"si_tab","handle":"btn_9"})
        )
        .unwrap_err()
        .code(),
        "not_an_id"
    );

    assert_eq!(
        parse(
            "select_option",
            json!({"tab_id":"si_tab","handle":"eh_1","label":"Second","diff":"full"})
        )
        .unwrap(),
        InteractionRequest::SelectOption {
            tab_id: "si_tab".into(),
            target: SelectionTarget::Handle("eh_1".into()),
            choice: SelectionChoice::Label("Second".into()),
            diff: DiffMode::Full,
        }
    );
    assert_eq!(
        parse(
            "select_option",
            json!({"tab_id":"si_tab","selector":"#choice","value":"2","frame_id":"fr_child"})
        )
        .unwrap_err()
        .code(),
        "unavailable"
    );
    for args in [
        json!({"tab_id":"si_tab","label":"Second"}),
        json!({"tab_id":"si_tab","handle":"eh_1","selector":"#choice","label":"Second"}),
        json!({"tab_id":"si_tab","handle":"eh_1","label":"Second","value":"2"}),
    ] {
        assert_eq!(
            parse("select_option", args).unwrap_err().code(),
            "unknown_value"
        );
    }
    assert_eq!(
        parse(
            "select_option",
            json!({"tab_id":"si_tab","selector":"#choice","value":"v".repeat(4097)})
        )
        .unwrap_err()
        .code(),
        "out_of_range"
    );

    assert_eq!(
        parse(
            "press_key",
            json!({"tab_id":"si_tab","handle":"eh_1","key":"Space","modifiers":"command,alt,shift"})
        )
        .unwrap(),
        InteractionRequest::PressKey {
            tab_id: "si_tab".into(),
            handle: "eh_1".into(),
            key: " ".into(),
            modifiers: 13,
            diff: DiffMode::Summary,
        }
    );
    assert_eq!(
        parse(
            "press_key",
            json!({"tab_id":"si_tab","handle":"eh_1","key":"x","modifiers":"cmd,ctrl"})
        )
        .unwrap(),
        InteractionRequest::PressKey {
            tab_id: "si_tab".into(),
            handle: "eh_1".into(),
            key: "x".into(),
            modifiers: 6,
            diff: DiffMode::Summary,
        }
    );
    assert_eq!(
        parse(
            "press_key",
            json!({"tab_id":"si_tab","handle":"eh_1","key":"F1"})
        )
        .unwrap_err()
        .code(),
        "unknown_value"
    );
    assert_eq!(
        parse(
            "press_key",
            json!({"tab_id":"si_tab","handle":"eh_1","key":"x","modifiers":"meta"})
        )
        .unwrap_err()
        .code(),
        "unknown_value"
    );
}

#[test]
fn interaction_parser_does_not_expand_into_other_page_tools() {
    assert_eq!(
        parse("click_at", json!({"tab_id":"si_tab","x":1,"y":1}))
            .unwrap_err()
            .code(),
        "unavailable"
    );
    assert_eq!(
        parse("execute_javascript", json!({"script":"alert(1)"}))
            .unwrap_err()
            .code(),
        "unavailable"
    );
}

#[cfg(unix)]
#[test]
fn endpoint_requires_exact_interaction_grant_and_uses_separate_discovery() {
    use crab_agent::endpoint::ReadEndpoint;
    use std::{
        fs,
        path::PathBuf,
        time::{SystemTime, UNIX_EPOCH},
    };

    let root: PathBuf = std::env::temp_dir().join(format!(
        "crab-interaction-endpoint-{}-{}",
        std::process::id(),
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    fs::create_dir(&root).unwrap();
    let interaction = interaction_grant(profile(), Transport::Stdio);
    assert!(ReadEndpoint::start_journey(&root, interaction.clone()).is_err());
    let mut overbroad = interaction.clone();
    overbroad.capabilities.insert(Capability::AskUser);
    assert!(ReadEndpoint::start_interaction(&root, overbroad).is_err());
    let endpoint = ReadEndpoint::start_interaction(&root, interaction.clone())
        .expect("exact grant starts interaction endpoint");
    let discovery: Value =
        serde_json::from_slice(&fs::read(root.join("rust-agent-interaction.json")).unwrap())
            .unwrap();
    assert_eq!(
        discovery["scope"],
        "disposable-agent-profile-interaction-preview"
    );
    assert_eq!(discovery["read_only"], false);
    assert!(!root.join("rust-agent-journey.json").exists());
    drop(endpoint);
    assert!(!root.join("rust-agent-interaction.json").exists());
    // Pause/resume: the same support directory can publish the endpoint again.
    let restarted = ReadEndpoint::start_interaction(&root, interaction)
        .expect("a stopped endpoint can be started again");
    assert!(root.join("rust-agent-interaction.json").exists());
    assert_eq!(restarted.connection_count(), 0);
    drop(restarted);
    fs::remove_dir_all(root).unwrap();
}
