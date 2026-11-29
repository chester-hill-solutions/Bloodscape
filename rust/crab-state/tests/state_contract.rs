use crab_state::{
    CloseWindowOutcome, EngineProfileID, PaneID, SelectionError, SidebarItemID, SpaceID, WindowID,
    WorkspaceDocument,
};
use serde_json::Value;

const V7: &str = include_str!("fixtures/workspace-v7.json");
const SWIFT_ORACLE_V7: &str = include_str!("fixtures/workspace-v7-swift-encoded.json");

#[test]
fn current_swift_json_encoder_v7_fixture_decodes_and_round_trips() {
    let input: Value = serde_json::from_str(SWIFT_ORACLE_V7).unwrap();
    let document = WorkspaceDocument::from_json(SWIFT_ORACLE_V7).unwrap();

    assert_eq!(document.to_value().unwrap(), input);
    assert_eq!(
        serde_json::from_str::<Value>(&document.to_json().unwrap()).unwrap(),
        input
    );
}

#[test]
fn decodes_and_reencodes_sanitized_v7_without_losing_unported_fields() {
    let input: Value = serde_json::from_str(V7).unwrap();
    let document = WorkspaceDocument::from_json(V7).unwrap();
    assert_eq!(document.to_value().unwrap(), input);
    assert_eq!(document.workspace().windows.len(), 2);
    assert_eq!(document.workspace().windows[0].spaces.len(), 2);

    let serialized = document.to_json().unwrap();
    assert_eq!(serde_json::from_str::<Value>(&serialized).unwrap(), input);
    assert_eq!(
        document.workspace().windows[0].spaces[0].unpinned[0].url(),
        Some("https://a.example/")
    );
    assert_eq!(
        document.workspace().windows[0].spaces[0].unpinned[0].title(),
        "a.example"
    );
}

#[test]
fn refuses_legacy_and_future_schema_versions_before_decoding_documents() {
    for version in [1, 6, 8, 999] {
        let input = serde_json::json!({"schemaVersion": version, "document": {"discard": true}});
        assert_eq!(
            WorkspaceDocument::from_value(input),
            Err(SelectionError::UnsupportedSchemaVersion(version))
        );
    }
    assert!(WorkspaceDocument::from_json("not json").is_err());
}

#[test]
fn selecting_space_and_item_updates_one_rust_owned_document() {
    let mut document = WorkspaceDocument::from_json(V7).unwrap();
    let window = WindowID::new("ws_main");
    let work = SpaceID::new("sp_work");
    let work_item = SidebarItemID::new("si_work_other");

    assert!(document.select_space(&window, &work).unwrap());
    assert!(document.select_item(&window, &work, &work_item).unwrap());

    let state = &document.workspace().windows[0];
    assert_eq!(state.active_space_id.as_ref(), Some(&work));
    assert_eq!(
        state.spaces[1].active_pane_id.as_ref().unwrap().as_str(),
        "pn_work"
    );
    assert_eq!(state.spaces[1].content[0].item_id, work_item);
    assert_eq!(state.spaces[1].content.len(), 1);
    assert_eq!(
        document.to_value().unwrap()["document"]["windows"][0]["futureWindowField"],
        "preserve-me"
    );
}

#[test]
fn selecting_the_already_active_space_is_a_no_op() {
    let mut document = WorkspaceDocument::from_json(V7).unwrap();
    let original = document.clone();
    assert!(!document
        .select_space(&WindowID::new("ws_main"), &SpaceID::new("sp_home"))
        .unwrap());
    assert_eq!(document, original);
}

#[test]
fn selecting_an_item_already_shown_activates_its_existing_pane() {
    let mut document = WorkspaceDocument::from_json(V7).unwrap();
    let changed = document
        .select_item(
            &WindowID::new("ws_main"),
            &SpaceID::new("sp_home"),
            &SidebarItemID::new("si_b"),
        )
        .unwrap();
    assert!(changed);
    let space = &document.workspace().windows[0].spaces[0];
    assert_eq!(space.active_pane_id.as_ref().unwrap().as_str(), "pn_right");
    assert_eq!(
        space.content.len(),
        2,
        "selection must not duplicate an existing item pane"
    );
    assert_eq!(space.content[0].item_id.as_str(), "si_a");
    assert_eq!(space.content[1].item_id.as_str(), "si_b");
}

#[test]
fn selecting_a_new_item_reuses_the_active_pane_and_keeps_other_panes() {
    let mut document = WorkspaceDocument::from_json(V7).unwrap();
    let changed = document
        .select_item(
            &WindowID::new("ws_main"),
            &SpaceID::new("sp_home"),
            &SidebarItemID::new("si_c"),
        )
        .unwrap();
    assert!(changed);
    let space = &document.workspace().windows[0].spaces[0];
    assert_eq!(space.content.len(), 2);
    assert_eq!(space.content[0].id.as_str(), "pn_left");
    assert_eq!(space.content[0].item_id.as_str(), "si_c");
    assert_eq!(space.content[1].item_id.as_str(), "si_b");
}

#[test]
fn stale_cross_window_and_noncurrent_ids_fail_without_mutation() {
    let mut document = WorkspaceDocument::from_json(V7).unwrap();
    let stale = document.clone();
    assert_eq!(
        document.select_space(&WindowID::new("ws_gone"), &SpaceID::new("sp_home")),
        Err(SelectionError::UnknownWindow)
    );
    assert_eq!(document, stale);

    assert_eq!(
        document.select_space(&WindowID::new("ws_main"), &SpaceID::new("sp_other")),
        Err(SelectionError::SpaceBelongsToAnotherWindow)
    );
    assert_eq!(document, stale);

    assert_eq!(
        document.select_item(
            &WindowID::new("ws_main"),
            &SpaceID::new("sp_home"),
            &SidebarItemID::new("si_remote"),
        ),
        Err(SelectionError::ItemBelongsToAnotherWindow)
    );
    assert_eq!(document, stale);

    assert_eq!(
        document.select_item(
            &WindowID::new("ws_main"),
            &SpaceID::new("sp_home"),
            &SidebarItemID::new("si_work"),
        ),
        Err(SelectionError::ItemIsNotInCurrentSpace)
    );
    assert_eq!(document, stale);

    assert_eq!(
        document.select_item(
            &WindowID::new("ws_main"),
            &SpaceID::new("sp_home"),
            &SidebarItemID::new("si_stale"),
        ),
        Err(SelectionError::UnknownItem)
    );
    assert_eq!(document, stale);
}

#[test]
fn selecting_items_in_an_inactive_space_is_refused_transactionally() {
    let mut document = WorkspaceDocument::from_json(V7).unwrap();
    let original = document.clone();
    assert_eq!(
        document.select_item(
            &WindowID::new("ws_main"),
            &SpaceID::new("sp_work"),
            &SidebarItemID::new("si_work"),
        ),
        Err(SelectionError::SpaceIsNotActive)
    );
    assert_eq!(document, original);
}

#[test]
fn selecting_from_swift_displayed_fallback_space_works_when_stored_id_is_stale() {
    let mut input: Value = serde_json::from_str(V7).unwrap();
    input["document"]["windows"][0]["activeSpaceID"] =
        serde_json::json!({"rawValue": "sp_removed"});
    let mut document = WorkspaceDocument::from_value(input).unwrap();

    assert!(document
        .select_item(
            &WindowID::new("ws_main"),
            &SpaceID::new("sp_home"),
            &SidebarItemID::new("si_c"),
        )
        .unwrap());
    assert_eq!(
        document.workspace().windows[0]
            .active_space()
            .unwrap()
            .id
            .as_str(),
        "sp_home"
    );
    assert_eq!(
        document.workspace().windows[0]
            .active_space_id
            .as_ref()
            .unwrap()
            .as_str(),
        "sp_removed"
    );
    assert_eq!(
        document.current_url(&WindowID::new("ws_main")),
        Some("https://c.example/")
    );
}

#[test]
fn item_selection_without_a_pane_is_refused_without_state_change() {
    let mut input: Value = serde_json::from_str(V7).unwrap();
    input["document"]["windows"][0]["spaces"][0]["content"] = Value::Array(vec![]);
    input["document"]["windows"][0]["spaces"][0]["activePaneID"] = Value::Null;
    let mut document = WorkspaceDocument::from_value(input).unwrap();
    let original = document.clone();
    assert_eq!(
        document.select_item(
            &WindowID::new("ws_main"),
            &SpaceID::new("sp_home"),
            &SidebarItemID::new("si_a"),
        ),
        Err(SelectionError::NoPaneAvailable)
    );
    assert_eq!(document, original);
}

#[test]
fn missing_optional_selection_ids_follow_current_swift_decode_defaults() {
    let mut input: Value = serde_json::from_str(V7).unwrap();
    input["document"]["windows"][0]
        .as_object_mut()
        .unwrap()
        .remove("activeSpaceID");
    input["document"]["windows"][0]["spaces"][0]
        .as_object_mut()
        .unwrap()
        .remove("activePaneID");

    let document = WorkspaceDocument::from_value(input).unwrap();
    let window = &document.workspace().windows[0];
    assert_eq!(window.active_space_id.as_ref().unwrap().as_str(), "sp_home");
    assert_eq!(
        window.spaces[0].active_pane_id.as_ref().unwrap().as_str(),
        "pn_left"
    );
}

fn empty_browser() -> WorkspaceDocument {
    WorkspaceDocument::bootstrap_single_tab(
        EngineProfileID::new("pf_demo"),
        "Default",
        "storage-demo",
        WindowID::new("ws_demo"),
        SpaceID::new("sp_demo"),
        PaneID::new("pn_demo"),
        SidebarItemID::new("si_demo"),
        "New Tab",
        None,
    )
}

#[test]
fn bootstrap_is_a_swift_shaped_v7_single_tab_document() {
    let doc = empty_browser();
    let value = doc.to_value().unwrap();
    assert_eq!(value["schemaVersion"], 7);
    assert_eq!(
        value["document"]["profiles"][0]["id"]["rawValue"],
        "pf_demo"
    );
    assert_eq!(value["document"]["windows"][0]["id"]["rawValue"], "ws_demo");
    assert_eq!(
        value["document"]["windows"][0]["spaces"][0]["unpinned"][0]["content"]["kind"],
        "tab"
    );
    assert_eq!(
        value["document"]["windows"][0]["spaces"][0]["unpinned"][0]["content"]["value"]
            ["isAudible"],
        false
    );
    assert_eq!(doc.current_url(&WindowID::new("ws_demo")), None);
    assert_eq!(
        doc.tabs(&WindowID::new("ws_demo"), &SpaceID::new("sp_demo"))
            .unwrap()[0]
            .is_active,
        true
    );
    assert_eq!(WorkspaceDocument::from_value(value).unwrap(), doc);
}

#[test]
fn open_window_adds_a_second_window_for_an_existing_profile() {
    let mut doc = empty_browser();
    doc.open_window(
        WindowID::new("ws_second"),
        SpaceID::new("sp_second"),
        EngineProfileID::new("pf_demo"),
        PaneID::new("pn_second"),
        SidebarItemID::new("si_second"),
        "Second tab",
        Some("https://second.example/".into()),
    )
    .unwrap();

    let windows = &doc.workspace().windows;
    assert_eq!(windows.len(), 2);
    let second = &windows[1];
    assert_eq!(second.mode, crab_state::WindowMode::Normal);
    assert_eq!(
        second.active_space_id.as_ref().unwrap().as_str(),
        "sp_second"
    );
    assert_eq!(second.spaces.len(), 1);
    assert_eq!(second.spaces[0].profile_id.as_str(), "pf_demo");
    assert_eq!(
        second.spaces[0].active_pane_id.as_ref().unwrap().as_str(),
        "pn_second"
    );
    assert_eq!(second.spaces[0].unpinned[0].id.as_str(), "si_second");
    assert_eq!(second.spaces[0].unpinned[0].title(), "Second tab");
    assert_eq!(
        second.spaces[0].unpinned[0].url(),
        Some("https://second.example/")
    );
}

#[test]
fn open_window_refuses_duplicate_ids_and_unknown_profiles_transactionally() {
    let mut doc = empty_browser();
    let original = doc.clone();

    assert_eq!(
        doc.open_window(
            WindowID::new("ws_demo"),
            SpaceID::new("sp_second"),
            EngineProfileID::new("pf_demo"),
            PaneID::new("pn_second"),
            SidebarItemID::new("si_second"),
            "Second tab",
            None,
        ),
        Err(SelectionError::DuplicateID)
    );
    assert_eq!(doc, original);

    assert_eq!(
        doc.open_window(
            WindowID::new("ws_second"),
            SpaceID::new("sp_second"),
            EngineProfileID::new("pf_missing"),
            PaneID::new("pn_second"),
            SidebarItemID::new("si_second"),
            "Second tab",
            None,
        ),
        Err(SelectionError::UnknownProfile)
    );
    assert_eq!(doc, original);

    for (space_id, pane_id, item_id) in [
        ("sp_demo", "pn_second", "si_second"),
        ("sp_second", "pn_demo", "si_second"),
        ("sp_second", "pn_second", "si_demo"),
    ] {
        assert_eq!(
            doc.open_window(
                WindowID::new("ws_second"),
                SpaceID::new(space_id),
                EngineProfileID::new("pf_demo"),
                PaneID::new(pane_id),
                SidebarItemID::new(item_id),
                "Duplicate stable ID",
                None,
            ),
            Err(SelectionError::DuplicateID)
        );
        assert_eq!(doc, original);
    }
}

#[test]
fn open_window_does_not_reuse_an_archived_item_id() {
    let mut doc = empty_browser();
    let window = WindowID::new("ws_demo");
    let space = SpaceID::new("sp_demo");
    let item = SidebarItemID::new("si_demo");
    doc.close_tab(&window, &space, &item, true, 1.0).unwrap();
    let original = doc.clone();

    assert_eq!(
        doc.open_window(
            WindowID::new("ws_second"),
            SpaceID::new("sp_second"),
            EngineProfileID::new("pf_demo"),
            PaneID::new("pn_second"),
            item,
            "Duplicate archived or live item",
            None,
        ),
        Err(SelectionError::DuplicateID)
    );
    assert_eq!(doc, original);
}

#[test]
fn close_window_removes_non_last_window_and_preserves_last_window() {
    let mut doc = empty_browser();
    doc.open_window(
        WindowID::new("ws_second"),
        SpaceID::new("sp_second"),
        EngineProfileID::new("pf_demo"),
        PaneID::new("pn_second"),
        SidebarItemID::new("si_second"),
        "Second tab",
        None,
    )
    .unwrap();

    assert_eq!(
        doc.close_window(&WindowID::new("ws_second")),
        Ok(CloseWindowOutcome::Closed)
    );
    assert_eq!(doc.workspace().windows.len(), 1);

    let last_window = doc.workspace().windows[0].id.clone();
    let before = doc.clone();
    assert_eq!(
        doc.close_window(&last_window),
        Ok(CloseWindowOutcome::LastWindow)
    );
    assert_eq!(doc, before);
    assert_eq!(
        doc.close_window(&WindowID::new("ws_missing")),
        Err(SelectionError::UnknownWindow)
    );
    assert_eq!(doc, before);
}

#[test]
fn two_windows_round_trip_in_the_v7_json_schema() {
    let mut doc = empty_browser();
    doc.open_window(
        WindowID::new("ws_second"),
        SpaceID::new("sp_second"),
        EngineProfileID::new("pf_demo"),
        PaneID::new("pn_second"),
        SidebarItemID::new("si_second"),
        "Second tab",
        Some("https://second.example/".into()),
    )
    .unwrap();

    let value = doc.to_value().unwrap();
    assert_eq!(value["schemaVersion"], 7);
    assert_eq!(value["document"]["windows"].as_array().unwrap().len(), 2);
    assert_eq!(
        WorkspaceDocument::from_value(value.clone())
            .unwrap()
            .to_value()
            .unwrap(),
        value
    );
}

#[test]
fn open_select_update_and_projection_share_the_document_owner() {
    let mut doc = empty_browser();
    let window = WindowID::new("ws_demo");
    let space = SpaceID::new("sp_demo");
    let first = SidebarItemID::new("si_demo");
    let second = SidebarItemID::new("si_two");
    doc.open_tab(
        &window,
        &space,
        PaneID::new("pn_two"),
        second.clone(),
        Some("Second".into()),
        Some("https://two.example/".into()),
        false,
    )
    .unwrap();
    assert_eq!(doc.active_item(&window).unwrap().id, first);
    assert_eq!(doc.current_url(&window), None);
    assert!(doc.select_item(&window, &space, &second).unwrap());
    assert_eq!(doc.active_item(&window).unwrap().id, second);
    assert_eq!(doc.current_url(&window), Some("https://two.example/"));

    doc.update_tab_url(&second, Some("https://updated.example/path".into()))
        .unwrap();
    let tabs = doc.tabs(&window, &space).unwrap();
    assert_eq!(tabs.len(), 2);
    assert_eq!(tabs[1].title, "Second");
    assert_eq!(tabs[1].url.as_deref(), Some("https://updated.example/path"));
    assert!(tabs[1].is_active);
}

#[test]
fn updating_a_tab_url_reports_only_real_changes() {
    let mut doc = empty_browser();
    let space = SpaceID::new("sp_demo");
    let item = SidebarItemID::new("si_demo");
    assert!(doc
        .update_tab_url(&item, Some("https://same.example/".into()))
        .unwrap());
    // A settled page reports the same URL on every poll.
    assert!(!doc
        .update_tab_url(&item, Some("https://same.example/".into()))
        .unwrap());
    assert!(doc
        .update_tab_url(&item, Some("https://next.example/".into()))
        .unwrap());
    assert!(doc.update_tab_url(&item, None).unwrap());
    assert!(!doc.update_tab_url(&item, None).unwrap());
    assert_eq!(
        doc.tabs(&WindowID::new("ws_demo"), &space).unwrap()[0].url,
        None
    );
    assert_eq!(
        doc.update_tab_url(&SidebarItemID::new("si_missing"), None),
        Err(SelectionError::UnknownItem)
    );
}

#[test]
fn close_active_tab_falls_back_and_archives_only_after_last_pane_closes() {
    let mut doc = empty_browser();
    let window = WindowID::new("ws_demo");
    let space = SpaceID::new("sp_demo");
    let first = SidebarItemID::new("si_demo");
    let second = SidebarItemID::new("si_two");
    doc.open_tab(
        &window,
        &space,
        PaneID::new("pn_two"),
        second.clone(),
        Some("Second".into()),
        Some("https://two.example/".into()),
        true,
    )
    .unwrap();

    assert!(doc
        .close_tab(&window, &space, &second, true, 123.5)
        .unwrap());
    assert_eq!(doc.active_item(&window).unwrap().id, first);
    assert_eq!(doc.workspace().archive.len(), 1);
    assert_eq!(doc.workspace().archive[0]["id"]["rawValue"], "si_two");
    assert_eq!(doc.workspace().archive[0]["archivedAt"], 123.5);

    assert!(doc
        .close_tab(&window, &space, &first, false, 999.0)
        .unwrap());
    assert_eq!(doc.workspace().windows[0].spaces[0].content.len(), 0);
    assert_eq!(doc.workspace().windows[0].spaces[0].active_pane_id, None);
    assert_eq!(doc.workspace().archive.len(), 1);
    assert_eq!(doc.active_item(&window), None);
}

#[test]
fn restore_last_closed_tab_preserves_its_id_url_and_title() {
    let mut doc = empty_browser();
    let window = WindowID::new("ws_demo");
    let space = SpaceID::new("sp_demo");
    let item = SidebarItemID::new("si_restore");
    doc.open_tab(
        &window,
        &space,
        PaneID::new("pn_restore"),
        item.clone(),
        Some("Restored page".into()),
        Some("https://restore.example/path".into()),
        true,
    )
    .unwrap();
    doc.close_tab(&window, &space, &item, true, 12.0).unwrap();
    assert_eq!(doc.workspace().archive.len(), 1);

    let restored = doc
        .restore_last_closed_tab(&window, &space, PaneID::new("pn_restored"))
        .unwrap();
    assert_eq!(restored, item);
    assert!(doc.workspace().archive.is_empty());
    let restored_item = doc.workspace().windows[0].spaces[0]
        .item(&restored)
        .unwrap();
    assert_eq!(restored_item.url(), Some("https://restore.example/path"));
    assert_eq!(restored_item.title(), "Restored page");
    assert!(doc.workspace().windows[0].spaces[0]
        .content
        .iter()
        .any(|pane| pane.id.as_str() == "pn_restored" && pane.item_id == restored));
    assert_eq!(
        doc.workspace().windows[0].spaces[0]
            .active_pane_id
            .as_ref()
            .unwrap()
            .as_str(),
        "pn_restored"
    );
}

#[test]
fn restoring_with_an_empty_archive_fails_without_mutation() {
    let mut doc = empty_browser();
    let original = doc.clone();
    assert_eq!(
        doc.restore_last_closed_tab(
            &WindowID::new("ws_demo"),
            &SpaceID::new("sp_demo"),
            PaneID::new("pn_restore"),
        ),
        Err(SelectionError::EmptyArchive)
    );
    assert_eq!(doc, original);
}

#[test]
fn restore_refuses_missing_window_or_space_without_mutating_archive() {
    let mut doc = empty_browser();
    let window = WindowID::new("ws_demo");
    let space = SpaceID::new("sp_demo");
    let item = SidebarItemID::new("si_restore");
    doc.open_tab(
        &window,
        &space,
        PaneID::new("pn_restore"),
        item.clone(),
        Some("Restored page".into()),
        Some("https://restore.example/path".into()),
        true,
    )
    .unwrap();
    doc.close_tab(&window, &space, &item, true, 12.0).unwrap();
    let original = doc.clone();

    assert_eq!(
        doc.restore_last_closed_tab(
            &WindowID::new("ws_missing"),
            &space,
            PaneID::new("pn_restored"),
        ),
        Err(SelectionError::UnknownWindow)
    );
    assert_eq!(doc, original);
    assert_eq!(
        doc.restore_last_closed_tab(
            &window,
            &SpaceID::new("sp_missing"),
            PaneID::new("pn_restored"),
        ),
        Err(SelectionError::UnknownSpace)
    );
    assert_eq!(doc, original);
}

#[test]
fn malformed_last_archive_entry_is_not_removed_or_restored() {
    let mut doc = empty_browser();
    let window = WindowID::new("ws_demo");
    let space = SpaceID::new("sp_demo");
    let item = SidebarItemID::new("si_restore");
    doc.open_tab(
        &window,
        &space,
        PaneID::new("pn_restore"),
        item.clone(),
        Some("Restored page".into()),
        Some("https://restore.example/path".into()),
        true,
    )
    .unwrap();
    doc.close_tab(&window, &space, &item, true, 12.0).unwrap();
    let mut value = doc.to_value().unwrap();
    value["document"]["archive"][0]["item"] = Value::Null;
    let mut doc = WorkspaceDocument::from_value(value).unwrap();
    let original = doc.clone();
    assert!(matches!(
        doc.restore_last_closed_tab(&window, &space, PaneID::new("pn_restored")),
        Err(SelectionError::InvalidDocument(_))
    ));
    assert_eq!(doc, original);
}

#[test]
fn open_tab_does_not_reuse_an_archived_stable_id() {
    let mut doc = empty_browser();
    let window = WindowID::new("ws_demo");
    let space = SpaceID::new("sp_demo");
    let item = SidebarItemID::new("si_demo");
    doc.close_tab(&window, &space, &item, true, 1.0).unwrap();
    let archived = doc.clone();
    assert_eq!(
        doc.open_tab(
            &window,
            &space,
            PaneID::new("pn_reused"),
            item,
            None,
            Some("https://again.example/".into()),
            true,
        ),
        Err(SelectionError::DuplicateID)
    );
    assert_eq!(doc, archived);
}

#[test]
fn close_tab_refuses_non_tab_items_without_mutating_the_document() {
    let mut input: Value = serde_json::from_str(V7).unwrap();
    input["document"]["windows"][0]["spaces"][0]["unpinned"][0]["content"] =
        serde_json::json!({"kind": "easel", "value": {"title": "Board", "revision": 0}});
    let mut document = WorkspaceDocument::from_value(input).unwrap();
    let original = document.clone();
    assert_eq!(
        document.close_tab(
            &WindowID::new("ws_main"),
            &SpaceID::new("sp_home"),
            &SidebarItemID::new("si_a"),
            true,
            1.0,
        ),
        Err(SelectionError::ItemIsNotTab)
    );
    assert_eq!(document, original);
}

#[test]
fn open_and_close_stale_or_cross_window_ids_are_transactional() {
    let mut doc = empty_browser();
    let before = doc.clone();
    assert_eq!(
        doc.open_tab(
            &WindowID::new("ws_demo"),
            &SpaceID::new("sp_missing"),
            PaneID::new("pn_x"),
            SidebarItemID::new("si_x"),
            None,
            None,
            true,
        ),
        Err(SelectionError::UnknownSpace)
    );
    assert_eq!(doc, before);
    assert_eq!(
        doc.close_tab(
            &WindowID::new("ws_other"),
            &SpaceID::new("sp_demo"),
            &SidebarItemID::new("si_demo"),
            true,
            1.0,
        ),
        Err(SelectionError::UnknownWindow)
    );
    assert_eq!(doc, before);
    assert_eq!(
        doc.close_tab(
            &WindowID::new("ws_demo"),
            &SpaceID::new("sp_demo"),
            &SidebarItemID::new("si_stale"),
            true,
            1.0,
        ),
        Err(SelectionError::UnknownItem)
    );
    assert_eq!(doc, before);

    let mut populated = WorkspaceDocument::from_json(V7).unwrap();
    let populated_before = populated.clone();
    assert_eq!(
        populated.close_tab(
            &WindowID::new("ws_main"),
            &SpaceID::new("sp_home"),
            &SidebarItemID::new("si_remote"),
            true,
            1.0,
        ),
        Err(SelectionError::ItemBelongsToAnotherWindow)
    );
    assert_eq!(populated, populated_before);
}

#[test]
fn splitting_a_pane_places_a_new_tab_beside_it() {
    let mut document = WorkspaceDocument::from_json(V7).unwrap();
    let window = document.workspace().windows[0].id.clone();
    let space = document.workspace().windows[0].spaces[0].id.clone();
    let source = document.workspace().windows[0].spaces[0].content[0]
        .id
        .clone();
    let before = document.workspace().windows[0].spaces[0]
        .effective_pane_layout()
        .expect("a layout before the split");
    let before_count = before.pane_ids().len();

    document
        .split_pane(
            &window,
            &space,
            &source,
            PaneID::new("pn_split"),
            SidebarItemID::new("si_split"),
            Some("Split tab".into()),
            None,
            crab_state::PaneArrangement::Row,
            false,
        )
        .expect("split");

    let space_after = &document.workspace().windows[0].spaces[0];
    assert_eq!(space_after.content.len(), before_count + 1);
    let layout = space_after.effective_pane_layout().expect("layout");
    let ids: Vec<&str> = layout.pane_ids().iter().map(|id| id.as_str()).collect();
    assert_eq!(ids.len(), before_count + 1);
    let source_at = ids
        .iter()
        .position(|id| *id == source.as_str())
        .expect("source pane");
    assert_eq!(
        ids[source_at + 1],
        "pn_split",
        "the new pane sits beside its source"
    );
    assert_eq!(
        space_after.active_pane_id.as_ref().map(|id| id.as_str()),
        Some("pn_split")
    );
    assert_eq!(layout.arrangement(), Some(crab_state::PaneArrangement::Row));

    // The new pane is a sibling, so removing it leaves the original panes.
    let shrunk = layout
        .removing(&PaneID::new("pn_split"))
        .expect("remaining");
    assert_eq!(shrunk.pane_ids().len(), before_count);
    assert!(!shrunk.pane_ids().iter().any(|id| id.as_str() == "pn_split"));
}

#[test]
fn rotating_a_pane_group_flips_its_axis() {
    let mut document = WorkspaceDocument::from_json(V7).unwrap();
    let window = document.workspace().windows[0].id.clone();
    let space = document.workspace().windows[0].spaces[0].id.clone();
    let pane = document.workspace().windows[0].spaces[0].content[0]
        .id
        .clone();
    let before = document.workspace().windows[0].spaces[0]
        .effective_pane_layout()
        .expect("layout");
    assert_eq!(before.arrangement(), Some(crab_state::PaneArrangement::Row));

    document
        .toggle_pane_orientation(&window, &space, &pane)
        .expect("toggled");

    let after = document.workspace().windows[0].spaces[0]
        .effective_pane_layout()
        .expect("layout");
    assert_eq!(
        after.arrangement(),
        Some(crab_state::PaneArrangement::Column)
    );
    assert_eq!(
        after.pane_ids().len(),
        before.pane_ids().len(),
        "rotating keeps every pane"
    );
}

#[test]
fn a_single_pane_has_nothing_to_rotate() {
    let mut document = WorkspaceDocument::from_json(V7).unwrap();
    let window = document.workspace().windows[0].id.clone();
    let space_id = document.workspace().windows[0].spaces[0].id.clone();
    let item = document.workspace().windows[0].spaces[0].content[0]
        .item_id
        .clone();
    // Collapse the space to one pane first.
    document
        .close_tab(&window, &space_id, &item, false, 0.0)
        .expect("closed");
    let remaining = document.workspace().windows[0].spaces[0]
        .content
        .first()
        .map(|pane| pane.id.clone());
    let Some(remaining) = remaining else {
        return;
    };
    assert!(document
        .toggle_pane_orientation(&window, &space_id, &remaining)
        .is_err());
}

#[test]
fn a_divider_drag_writes_the_split_fraction() {
    let mut document = WorkspaceDocument::from_json(V7).unwrap();
    let window = document.workspace().windows[0].id.clone();
    let space = document.workspace().windows[0].spaces[0].id.clone();
    let layout = document.workspace().windows[0].spaces[0]
        .effective_pane_layout()
        .expect("layout");
    let split = match &layout {
        crab_state::PaneLayout::Split { id, .. } => id.clone(),
        _ => panic!("the fixture space is a split"),
    };

    document
        .resize_pane_split(&window, &space, &split, 0.7)
        .expect("resized");

    let after = document.workspace().windows[0].spaces[0]
        .effective_pane_layout()
        .expect("layout");
    let crab_state::PaneLayout::Split { fraction, .. } = after else {
        panic!("still a split");
    };
    assert!((fraction - 0.7).abs() < 1e-9, "got {fraction}");
}

#[test]
fn a_divider_drag_outside_the_bounds_is_refused() {
    let mut document = WorkspaceDocument::from_json(V7).unwrap();
    let window = document.workspace().windows[0].id.clone();
    let space = document.workspace().windows[0].spaces[0].id.clone();
    let layout = document.workspace().windows[0].spaces[0]
        .effective_pane_layout()
        .expect("layout");
    let split = match &layout {
        crab_state::PaneLayout::Split { id, .. } => id.clone(),
        _ => panic!("the fixture space is a split"),
    };
    for fraction in [0.0, 1.0, -0.2, 1.4] {
        assert!(document
            .resize_pane_split(&window, &space, &split, fraction)
            .is_err());
    }
    assert!(document
        .resize_pane_split(&window, &space, "no-such-split", 0.4)
        .is_err());
}

#[test]
fn equalizing_panes_evens_the_split_fractions() {
    let mut document = WorkspaceDocument::from_json(V7).unwrap();
    let window = document.workspace().windows[0].id.clone();
    let space = document.workspace().windows[0].spaces[0].id.clone();
    // Three panes: split once more so the tree has two splits.
    let source = document.workspace().windows[0].spaces[0].content[0]
        .id
        .clone();
    document
        .split_pane(
            &window,
            &space,
            &source,
            PaneID::new("pn_even"),
            SidebarItemID::new("si_even"),
            None,
            None,
            crab_state::PaneArrangement::Row,
            false,
        )
        .expect("split");
    document
        .resize_pane_split(
            &window,
            &space,
            "split_00000000-0000-4000-8000-000000000007",
            0.9,
        )
        .ok();

    document.equalize_panes(&window, &space).expect("equalized");

    let layout = document.workspace().windows[0].spaces[0]
        .effective_pane_layout()
        .expect("layout");
    let mut fractions = Vec::new();
    fn collect(layout: &crab_state::PaneLayout, out: &mut Vec<f64>) {
        if let crab_state::PaneLayout::Split {
            fraction,
            first,
            second,
            ..
        } = layout
        {
            out.push(*fraction);
            collect(first, out);
            collect(second, out);
        }
    }
    collect(&layout, &mut fractions);
    assert!(!fractions.is_empty());
    for fraction in &fractions {
        let even = [0.5, 1.0 / 3.0, 2.0 / 3.0]
            .iter()
            .any(|even| (fraction - even).abs() < 1e-9);
        assert!(even, "unexpected fraction {fraction}");
    }
}

#[test]
fn moving_a_tab_beside_another_reorders_the_panes() {
    let mut document = WorkspaceDocument::from_json(V7).unwrap();
    let window = document.workspace().windows[0].id.clone();
    let space = document.workspace().windows[0].spaces[0].id.clone();
    let items: Vec<_> = document.workspace().windows[0].spaces[0]
        .content
        .iter()
        .map(|pane| pane.item_id.clone())
        .collect();
    assert!(items.len() >= 2, "the fixture space has two panes");

    document
        .move_pane_beside(
            &window,
            &space,
            &items[1],
            &items[0],
            crab_state::PaneDropPosition::Left,
        )
        .expect("moved");

    let layout = document.workspace().windows[0].spaces[0]
        .effective_pane_layout()
        .expect("layout");
    let order: Vec<&str> = layout.pane_ids().iter().map(|id| id.as_str()).collect();
    let source_pane = document.workspace().windows[0].spaces[0]
        .content
        .iter()
        .find(|pane| pane.item_id == items[1])
        .map(|pane| pane.id.as_str())
        .expect("source pane");
    assert_eq!(order.first().copied(), Some(source_pane));

    // The same move again is not an edit.
    assert!(document
        .move_pane_beside(
            &window,
            &space,
            &items[1],
            &items[0],
            crab_state::PaneDropPosition::Left,
        )
        .is_err());
}
