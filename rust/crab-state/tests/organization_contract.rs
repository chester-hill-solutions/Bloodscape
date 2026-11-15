use crab_state::{SelectionError, SidebarItemID, SpaceID, TabMove, WindowID, WorkspaceDocument};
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
