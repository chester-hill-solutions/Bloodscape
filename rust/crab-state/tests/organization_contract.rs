use crab_state::{
    EngineProfileID, PaneID, SelectionError, SidebarItemID, SpaceID, TabMove, WindowID,
    WorkspaceDocument,
};
use serde_json::{json, Value};

const V7: &str = include_str!("fixtures/workspace-v7.json");

fn document() -> WorkspaceDocument {
    WorkspaceDocument::from_json(V7).unwrap()
}

fn window() -> WindowID {
    WindowID::new("ws_main")
}

fn home() -> SpaceID {
    SpaceID::new("sp_home")
}

fn tab(raw: &str) -> SidebarItemID {
    SidebarItemID::new(raw)
}

fn tier_ids(value: &Value, tier: &str) -> Vec<String> {
    value["document"]["windows"][0]["spaces"][0][tier]
        .as_array()
        .unwrap()
        .iter()
        .map(|item| item["id"]["rawValue"].as_str().unwrap().to_owned())
        .collect()
}

#[test]
fn rename_tab_trims_unicode_and_blank_or_none_clears_custom_title() {
    let mut doc = document();
    let item = tab("si_a");
    assert!(doc
        .rename_tab(&window(), &home(), &item, Some("  café-日本  "))
        .unwrap());
    assert_eq!(doc.tabs(&window(), &home()).unwrap()[0].title, "café-日本");
    assert!(!doc
        .rename_tab(&window(), &home(), &item, Some("café-日本"))
        .unwrap());

    assert!(doc
        .rename_tab(&window(), &home(), &item, Some(" \n\t "))
        .unwrap());
    assert!(doc.workspace().windows[0].spaces[0].unpinned[0]
        .custom_title
        .is_none());
    assert!(!doc.rename_tab(&window(), &home(), &item, None).unwrap());
}

#[test]
fn pin_and_unpin_move_the_same_item_between_tiers_without_touching_panes() {
    let mut input: Value = serde_json::from_str(V7).unwrap();
    input["document"]["archive"] = json!([{"id":{"rawValue":"si_archived"},"marker":"retain"}]);
    let home_space = &mut input["document"]["windows"][0]["spaces"][0];
    let first = home_space["unpinned"].as_array_mut().unwrap().remove(0);
    home_space["pinned"].as_array_mut().unwrap().push(first);
    let mut doc = WorkspaceDocument::from_value(input).unwrap();
    let original = doc.to_value().unwrap();
    let original_tab_b = original["document"]["windows"][0]["spaces"][0]["unpinned"][0].clone();
    let pane_ids = doc.workspace().windows[0].spaces[0]
        .content
        .iter()
        .map(|pane| pane.id.clone())
        .collect::<Vec<_>>();
    let active_pane = doc.workspace().windows[0].spaces[0].active_pane_id.clone();
    let profile_id = doc.workspace().windows[0].spaces[0].profile_id.clone();

    assert!(doc
        .set_tab_pinned(&window(), &home(), &tab("si_b"), true)
        .unwrap());
    let pinned = doc.to_value().unwrap();
    assert_eq!(tier_ids(&pinned, "pinned"), ["si_b", "si_a"]);
    assert_eq!(tier_ids(&pinned, "unpinned"), ["si_c"]);
    assert!(!doc.tabs(&window(), &home()).unwrap()[0].is_active);
    assert!(doc.tabs(&window(), &home()).unwrap()[0].is_pinned);
    assert_eq!(
        doc.workspace().windows[0].spaces[0]
            .content
            .iter()
            .map(|p| p.id.clone())
            .collect::<Vec<_>>(),
        pane_ids
    );
    assert_eq!(
        doc.workspace().windows[0].spaces[0].active_pane_id,
        active_pane
    );
    assert_eq!(doc.workspace().windows[0].spaces[0].profile_id, profile_id);
    assert_eq!(
        pinned["document"]["archive"],
        original["document"]["archive"]
    );
    assert_eq!(
        pinned["document"]["retainedAgentTabIDs"],
        original["document"]["retainedAgentTabIDs"]
    );
    assert_eq!(
        pinned["document"]["windows"][0]["futureWindowField"],
        "preserve-me"
    );
    assert_eq!(
        pinned["document"]["windows"][0]["spaces"][0]["pinned"][1]["content"]["value"]
            ["futureTabField"],
        "keep"
    );
    assert_eq!(
        pinned["document"]["windows"][0]["spaces"][0]["pinned"][1],
        original["document"]["windows"][0]["spaces"][0]["pinned"][0]
    );
    assert_eq!(
        pinned["document"]["windows"][0]["spaces"][0]["pinned"][0], original_tab_b,
        "pinning preserves the complete serialized item and its URL"
    );
    assert_eq!(
        pinned["document"]["windows"][0]["spaces"][0]["paneLayout"],
        original["document"]["windows"][0]["spaces"][0]["paneLayout"]
    );
    assert_eq!(
        pinned["document"]["windows"][0]["spaces"][0]["futureSpaceField"],
        original["document"]["windows"][0]["spaces"][0]["futureSpaceField"]
    );
    assert_eq!(
        pinned["document"]["windows"][0]["spaces"][0]["content"][0]["paneHint"],
        original["document"]["windows"][0]["spaces"][0]["content"][0]["paneHint"]
    );
    assert!(!doc
        .set_tab_pinned(&window(), &home(), &tab("si_b"), true)
        .unwrap());

    assert!(doc
        .set_tab_pinned(&window(), &home(), &tab("si_b"), false)
        .unwrap());
    assert_eq!(tier_ids(&doc.to_value().unwrap(), "pinned"), ["si_a"]);
    assert_eq!(
        tier_ids(&doc.to_value().unwrap(), "unpinned"),
        ["si_b", "si_c"]
    );
}

#[test]
fn move_tab_reorders_only_inside_its_tier_and_edges_are_exact_noops() {
    let mut doc = document();
    assert!(doc
        .move_tab(&window(), &home(), &tab("si_c"), TabMove::Earlier)
        .unwrap());
    assert_eq!(
        tier_ids(&doc.to_value().unwrap(), "unpinned"),
        ["si_a", "si_c", "si_b"]
    );
    assert!(doc
        .move_tab(&window(), &home(), &tab("si_c"), TabMove::Earlier)
        .unwrap());
    assert_eq!(
        tier_ids(&doc.to_value().unwrap(), "unpinned"),
        ["si_c", "si_a", "si_b"]
    );

    let edge = doc.clone();
    assert!(!doc
        .move_tab(&window(), &home(), &tab("si_c"), TabMove::Earlier)
        .unwrap());
    assert_eq!(doc, edge);
    assert!(doc
        .move_tab(&window(), &home(), &tab("si_c"), TabMove::Later)
        .unwrap());
    assert_eq!(
        tier_ids(&doc.to_value().unwrap(), "unpinned"),
        ["si_a", "si_c", "si_b"]
    );
    let edge = doc.clone();
    assert!(!doc
        .move_tab(&window(), &home(), &tab("si_b"), TabMove::Later)
        .unwrap());
    assert_eq!(doc, edge);

    let round_trip = WorkspaceDocument::from_json(&doc.to_json().unwrap()).unwrap();
    assert_eq!(round_trip, doc);
}

#[test]
fn move_tab_to_drops_a_tab_above_or_below_the_one_under_the_pointer() {
    let mut doc = document();
    // si_c onto si_a's upper half: it takes si_a's place.
    assert!(doc
        .move_tab_to(&window(), &home(), &tab("si_c"), &tab("si_a"), false)
        .unwrap());
    assert_eq!(
        tier_ids(&doc.to_value().unwrap(), "unpinned"),
        ["si_c", "si_a", "si_b"]
    );

    // si_c onto si_b's lower half: below it.
    assert!(doc
        .move_tab_to(&window(), &home(), &tab("si_c"), &tab("si_b"), true)
        .unwrap());
    assert_eq!(
        tier_ids(&doc.to_value().unwrap(), "unpinned"),
        ["si_a", "si_b", "si_c"]
    );

    // A tab dropped on itself, or on the edge it already holds, is an exact no-op.
    let edge = doc.clone();
    assert!(!doc
        .move_tab_to(&window(), &home(), &tab("si_c"), &tab("si_c"), true)
        .unwrap());
    assert_eq!(doc, edge);

    // Pinned and unpinned are separate lists: a drop across them lands nowhere.
    doc.set_tab_pinned(&window(), &home(), &tab("si_a"), true)
        .unwrap();
    let across = doc.clone();
    assert!(!doc
        .move_tab_to(&window(), &home(), &tab("si_a"), &tab("si_b"), true)
        .unwrap());
    assert_eq!(doc, across);
}

#[test]
fn stale_foreign_and_unsupported_targets_refuse_without_mutation() {
    let mut input: Value = serde_json::from_str(V7).unwrap();
    let space = &mut input["document"]["windows"][0]["spaces"][0];
    space["topApps"] = json!([{
        "id":{"rawValue":"si_top"},
        "content":{"kind":"tab","value":{"url":"https://top.example/"}},
        "isArchived":false
    }]);
    space["unpinned"].as_array_mut().unwrap().push(json!({
        "id":{"rawValue":"si_document"},
        "content":{"kind":"document","value":{"title":"Notes"}},
        "isArchived":false
    }));
    space["folders"] = json!([{
        "id":{"rawValue":"fd_docs"},
        "title":"Saved",
        "tier":"unpinned",
        "itemIDs":[{"rawValue":"si_c"}],
        "isCollapsed":false,
        "futureFolderField":{"preserve":true}
    }]);
    let mut doc = WorkspaceDocument::from_value(input).unwrap();

    let cases = [
        (
            window(),
            SpaceID::new("sp_work"),
            tab("si_work"),
            SelectionError::SpaceIsNotActive,
        ),
        (
            window(),
            SpaceID::new("sp_other"),
            tab("si_remote"),
            SelectionError::SpaceBelongsToAnotherWindow,
        ),
        (
            WindowID::new("ws_other"),
            SpaceID::new("sp_other"),
            tab("si_remote"),
            SelectionError::ItemIsNotTab,
        ),
        (
            window(),
            home(),
            tab("si_missing"),
            SelectionError::UnknownItem,
        ),
        (
            window(),
            home(),
            tab("si_top"),
            SelectionError::TopAppIsUnsupported,
        ),
        (
            window(),
            home(),
            tab("si_document"),
            SelectionError::ItemIsNotTab,
        ),
        (
            window(),
            home(),
            tab("si_c"),
            SelectionError::ItemIsInFolder,
        ),
        (
            window(),
            home(),
            tab("fd_docs"),
            SelectionError::FolderIsNotTab,
        ),
    ];
    for (window_id, space_id, target, expected) in cases {
        let before = doc.clone();
        let result = doc.set_tab_pinned(&window_id, &space_id, &target, true);
        assert_eq!(result, Err(expected));
        assert_eq!(doc, before, "refusal must not mutate state");
    }

    for operation in ["rename", "move"] {
        let before = doc.clone();
        let result = if operation == "rename" {
            doc.rename_tab(
                &window(),
                &SpaceID::new("sp_work"),
                &tab("si_work"),
                Some("stale"),
            )
        } else {
            doc.move_tab(
                &window(),
                &SpaceID::new("sp_work"),
                &tab("si_work"),
                TabMove::Earlier,
            )
        };
        assert_eq!(result, Err(SelectionError::SpaceIsNotActive));
        assert_eq!(doc, before, "{operation} refusal must not mutate state");
    }

    let before = doc.clone();
    assert_eq!(
        doc.rename_tab(&window(), &home(), &tab("si_remote"), Some("foreign")),
        Err(SelectionError::ItemBelongsToAnotherWindow)
    );
    assert_eq!(doc, before);

    let before = doc.clone();
    assert_eq!(
        doc.move_tab(&window(), &home(), &tab("si_c"), TabMove::Earlier),
        Err(SelectionError::ItemIsInFolder)
    );
    assert_eq!(doc, before);

    // Renaming a tab inside a folder is safe: it does not change tier or folder membership.
    assert!(doc
        .rename_tab(&window(), &home(), &tab("si_c"), Some("Nested"))
        .unwrap());
    let serialized = doc.to_value().unwrap();
    assert_eq!(
        serialized["document"]["windows"][0]["spaces"][0]["folders"][0]["itemIDs"][0]["rawValue"],
        "si_c"
    );
    assert_eq!(
        serialized["document"]["windows"][0]["spaces"][0]["folders"][0]["futureFolderField"]
            ["preserve"],
        true
    );
}

#[test]
fn spaces_create_and_rename_with_trimmed_titles_and_identity_checks() {
    let mut doc = document();
    let profile = doc.workspace().windows[0].spaces[0].profile_id.clone();
    doc.create_space(
        &window(),
        &profile,
        SpaceID::new("sp_new"),
        PaneID::new("pn_new"),
        tab("si_new"),
        "  Focus  ",
        false,
    )
    .unwrap();
    let created = doc.workspace().windows[0]
        .spaces
        .iter()
        .find(|space| space.id.as_str() == "sp_new")
        .expect("new space");
    assert_eq!(created.title, "Focus");
    assert_eq!(created.profile_id, profile);
    assert_eq!(created.unpinned.len(), 1);
    assert_eq!(created.unpinned[0].id.as_str(), "si_new");
    assert_eq!(created.content[0].id.as_str(), "pn_new");

    assert!(doc
        .rename_space(&window(), &SpaceID::new("sp_new"), "  Deep work ")
        .unwrap());
    assert_eq!(
        doc.workspace().windows[0]
            .space(&SpaceID::new("sp_new"))
            .unwrap()
            .title,
        "Deep work"
    );
    assert!(!doc
        .rename_space(&window(), &SpaceID::new("sp_new"), "Deep work")
        .unwrap());
    assert_eq!(
        doc.rename_space(&window(), &SpaceID::new("sp_new"), "   "),
        Err(SelectionError::EmptySpaceTitle)
    );
    assert_eq!(
        doc.create_space(
            &window(),
            &profile,
            SpaceID::new("sp_new"),
            PaneID::new("pn_other"),
            tab("si_other_new"),
            "Duplicate",
            false,
        ),
        Err(SelectionError::DuplicateID)
    );
    assert_eq!(
        doc.create_space(
            &window(),
            &profile,
            SpaceID::new("sp_blank"),
            PaneID::new("pn_blank"),
            tab("si_blank"),
            "  ",
            false,
        ),
        Err(SelectionError::EmptySpaceTitle)
    );
    assert_eq!(
        doc.create_space(
            &window(),
            &EngineProfileID::new("pf_missing"),
            SpaceID::new("sp_profile"),
            PaneID::new("pn_profile"),
            tab("si_profile"),
            "Unknown profile",
            false,
        ),
        Err(SelectionError::UnknownProfile)
    );
    assert_eq!(
        doc.rename_space(&WindowID::new("ws_missing"), &home(), "x"),
        Err(SelectionError::UnknownWindow)
    );
    assert_eq!(
        doc.rename_space(&window(), &SpaceID::new("sp_missing"), "x"),
        Err(SelectionError::UnknownSpace)
    );
}

#[test]
fn folders_create_rename_and_fence_membership_by_space_and_tier() {
    let mut doc = document();
    let folder = tab("fd_saved");
    doc.create_folder(&window(), &home(), &folder, "  Saved  ", false)
        .unwrap();
    let value = doc.to_value().unwrap();
    let created = &value["document"]["windows"][0]["spaces"][0]["folders"][0];
    assert_eq!(created["id"]["rawValue"], "fd_saved");
    assert_eq!(created["title"], "Saved");
    assert_eq!(created["tier"], "unpinned");
    assert_eq!(created["itemIDs"], json!([]));
    assert_eq!(created["isCollapsed"], false);

    assert!(doc
        .rename_folder(&window(), &home(), &folder, "  Reading ")
        .unwrap());
    assert!(!doc
        .rename_folder(&window(), &home(), &folder, "Reading")
        .unwrap());
    assert_eq!(
        doc.rename_folder(&window(), &home(), &folder, " "),
        Err(SelectionError::EmptyFolderTitle)
    );
    assert_eq!(
        doc.create_folder(&window(), &home(), &folder, "Again", false),
        Err(SelectionError::DuplicateFolderID)
    );
    assert_eq!(
        doc.rename_folder(&window(), &home(), &tab("fd_missing"), "No"),
        Err(SelectionError::UnknownFolder)
    );

    assert!(doc
        .move_tab_into_folder(&window(), &home(), &tab("si_b"), &folder)
        .unwrap());
    assert!(!doc
        .move_tab_into_folder(&window(), &home(), &tab("si_b"), &folder)
        .unwrap());
    let value = doc.to_value().unwrap();
    assert_eq!(
        value["document"]["windows"][0]["spaces"][0]["folders"][0]["itemIDs"],
        json!([{"rawValue": "si_b"}])
    );

    let other = tab("fd_other");
    doc.create_folder(&window(), &home(), &other, "Other", false)
        .unwrap();
    assert_eq!(
        doc.move_tab_into_folder(&window(), &home(), &tab("si_b"), &other),
        Err(SelectionError::ItemAlreadyInFolder)
    );
    let pinned_folder = tab("fd_pinned");
    doc.create_folder(&window(), &home(), &pinned_folder, "Pinned", true)
        .unwrap();
    assert_eq!(
        doc.move_tab_into_folder(&window(), &home(), &tab("si_a"), &pinned_folder),
        Err(SelectionError::FolderTierMismatch)
    );
    assert_eq!(
        doc.move_tab_into_folder(&window(), &home(), &tab("si_a"), &tab("fd_missing")),
        Err(SelectionError::UnknownFolder)
    );

    assert!(doc
        .move_tab_out_of_folder(&window(), &home(), &tab("si_b"))
        .unwrap());
    assert!(!doc
        .move_tab_out_of_folder(&window(), &home(), &tab("si_b"))
        .unwrap());
    let value = doc.to_value().unwrap();
    assert_eq!(
        value["document"]["windows"][0]["spaces"][0]["folders"][0]["itemIDs"],
        json!([])
    );
}

#[test]
fn folder_operations_preserve_unknown_fields_and_item_order() {
    let mut input: Value = serde_json::from_str(V7).unwrap();
    input["document"]["windows"][0]["spaces"][0]["folders"] = json!([{
        "id":{"rawValue":"fd_keep"},
        "title":"Keep",
        "tier":"unpinned",
        "itemIDs":[{"rawValue":"si_c"}],
        "isCollapsed":true,
        "futureFolderField":{"preserve":true}
    }]);
    let mut doc = WorkspaceDocument::from_value(input).unwrap();
    assert!(doc
        .rename_folder(&window(), &home(), &tab("fd_keep"), "Kept")
        .unwrap());
    assert!(doc
        .move_tab_out_of_folder(&window(), &home(), &tab("si_c"))
        .unwrap());
    assert!(doc
        .move_tab_into_folder(&window(), &home(), &tab("si_c"), &tab("fd_keep"))
        .unwrap());
    let value = doc.to_value().unwrap();
    let folder = &value["document"]["windows"][0]["spaces"][0]["folders"][0];
    assert_eq!(folder["title"], "Kept");
    assert_eq!(folder["isCollapsed"], true);
    assert_eq!(folder["futureFolderField"]["preserve"], true);
    assert_eq!(folder["itemIDs"], json!([{"rawValue":"si_c"}]));
}

#[test]
fn tab_move_between_spaces_keeps_identity_tier_and_a_usable_source_pane() {
    let mut doc = document();
    assert!(doc
        .move_tab_to_space(&window(), &home(), &tab("si_a"), &SpaceID::new("sp_work"))
        .unwrap());
    let value = doc.to_value().unwrap();
    assert_eq!(
        value["document"]["windows"][0]["spaces"][1]["unpinned"][0]["id"]["rawValue"],
        "si_a"
    );
    assert_eq!(
        value["document"]["windows"][0]["spaces"][0]["unpinned"]
            .as_array()
            .unwrap()
            .iter()
            .map(|item| item["id"]["rawValue"].as_str().unwrap())
            .collect::<Vec<_>>(),
        ["si_b", "si_c"]
    );
    let home_space = &doc.workspace().windows[0].spaces[0];
    assert_eq!(
        home_space
            .content
            .iter()
            .find(|pane| pane.id.as_str() == "pn_left")
            .unwrap()
            .item_id
            .as_str(),
        "si_c",
        "a source pane is repointed at a remaining tab"
    );
    assert_eq!(
        home_space.active_pane_id.as_ref().unwrap().as_str(),
        "pn_left"
    );

    assert!(doc
        .set_tab_pinned(&window(), &home(), &tab("si_b"), true)
        .unwrap());
    assert!(doc
        .move_tab_to_space(&window(), &home(), &tab("si_b"), &SpaceID::new("sp_work"))
        .unwrap());
    let value = doc.to_value().unwrap();
    assert_eq!(
        value["document"]["windows"][0]["spaces"][1]["pinned"][0]["id"]["rawValue"],
        "si_b"
    );
    assert_eq!(
        doc.workspace().windows[0].spaces[0]
            .content
            .iter()
            .map(|pane| pane.id.as_str())
            .collect::<Vec<_>>(),
        ["pn_left"],
        "a pane whose tab moved and whose tab is already shown elsewhere is removed"
    );

    assert!(!doc
        .move_tab_to_space(&window(), &home(), &tab("si_c"), &home())
        .unwrap());
    assert_eq!(
        doc.move_tab_to_space(
            &window(),
            &SpaceID::new("sp_work"),
            &tab("si_work"),
            &home()
        ),
        Err(SelectionError::SpaceIsNotActive)
    );
    assert_eq!(
        doc.move_tab_to_space(
            &window(),
            &home(),
            &tab("si_c"),
            &SpaceID::new("sp_missing")
        ),
        Err(SelectionError::UnknownSpace)
    );

    assert!(doc
        .rename_space(&window(), &SpaceID::new("sp_work"), "Deep work")
        .unwrap());
    let profile = doc.workspace().windows[0].spaces[0].profile_id.clone();
    doc.create_space(
        &window(),
        &profile,
        SpaceID::new("sp_single"),
        PaneID::new("pn_single"),
        tab("si_single"),
        "Single",
        true,
    )
    .unwrap();
    assert_eq!(
        doc.move_tab_to_space(
            &window(),
            &SpaceID::new("sp_single"),
            &tab("si_single"),
            &home()
        ),
        Err(SelectionError::SpaceWouldBeEmpty)
    );
}

#[test]
fn tab_move_refuses_folder_members_and_cross_profile_targets() {
    let mut doc = document();
    let folder = tab("fd_block");
    doc.create_folder(&window(), &home(), &folder, "Blocked", false)
        .unwrap();
    doc.move_tab_into_folder(&window(), &home(), &tab("si_c"), &folder)
        .unwrap();
    assert_eq!(
        doc.move_tab_to_space(&window(), &home(), &tab("si_c"), &SpaceID::new("sp_work")),
        Err(SelectionError::ItemIsInFolder)
    );

    let mut input: Value = serde_json::from_str(V7).unwrap();
    input["document"]["windows"][0]["spaces"][1]["profileID"]["rawValue"] = json!("pf_other");
    let mut doc = WorkspaceDocument::from_value(input).unwrap();
    assert_eq!(
        doc.move_tab_to_space(&window(), &home(), &tab("si_a"), &SpaceID::new("sp_work")),
        Err(SelectionError::TabBelongsToAnotherProfile)
    );
}
