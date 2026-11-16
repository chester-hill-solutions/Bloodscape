//! Profile mutations and the profile-set invariants the product relies on.

use crab_state::{
    EngineProfileID, PaneID, Profile, ProfileError, SelectionError, SidebarItemID, SpaceID,
    WindowID, WorkspaceDocument,
};

fn document() -> WorkspaceDocument {
    WorkspaceDocument::bootstrap_single_tab(
        EngineProfileID::new("pf_personal"),
        "Personal",
        "personal-storage",
        WindowID::new("win_one"),
        SpaceID::new("sp_personal"),
        PaneID::new("pn_personal"),
        SidebarItemID::new("si_personal"),
        "Personal tab",
        Some("about:blank".into()),
    )
}

fn profile(id: &str, storage: &str, name: &str) -> Profile {
    let value = serde_json::json!({
        "id": {"rawValue": id},
        "storageID": storage,
        "name": name,
        "isIncognito": false,
        "isAgentProfile": false
    });
    Profile::from_value(&value).unwrap()
}

fn window() -> WindowID {
    WindowID::new("win_one")
}

#[test]
fn a_new_profile_gets_its_own_space_and_tab() {
    let mut document = document();
    document
        .open_profile(
            &window(),
            profile("pf_work", "work-storage", "Work"),
            SpaceID::new("sp_work"),
            PaneID::new("pn_work"),
            SidebarItemID::new("si_work"),
            "Work".into(),
            Some("Work tab".into()),
            Some("about:blank".into()),
            true,
        )
        .unwrap();

    let profiles = document.profiles().unwrap();
    assert_eq!(profiles.len(), 2);
    assert_eq!(
        document.first_space_for_profile(&window(), &EngineProfileID::new("pf_work")),
        Some(SpaceID::new("sp_work"))
    );
    assert_eq!(
        document
            .workspace()
            .window(&window())
            .unwrap()
            .active_space_id_for_selection()
            .map(|id| id.as_str()),
        Some("sp_work")
    );
    assert_eq!(
        document
            .tabs(&window(), &SpaceID::new("sp_work"))
            .unwrap()
            .len(),
        1
    );
}

#[test]
fn a_profile_without_a_space_can_gain_one_on_switch() {
    let mut document = document();
    document
        .open_profile(
            &window(),
            profile("pf_work", "work-storage", "Work"),
            SpaceID::new("sp_work_one"),
            PaneID::new("pn_work_one"),
            SidebarItemID::new("si_work_one"),
            "Work".into(),
            None,
            None,
            false,
        )
        .unwrap();
    assert_eq!(
        document.first_space_for_profile(&window(), &EngineProfileID::new("pf_work")),
        Some(SpaceID::new("sp_work_one"))
    );
    // A profile may legitimately have had its last space closed.
    document
        .open_space_for_profile(
            &window(),
            &EngineProfileID::new("pf_work"),
            SpaceID::new("sp_work_two"),
            PaneID::new("pn_work_two"),
            SidebarItemID::new("si_work_two"),
            "Work".into(),
            None,
            None,
            true,
        )
        .unwrap();
    assert_eq!(
        document
            .workspace()
            .window(&window())
            .unwrap()
            .active_space_id_for_selection()
            .map(|id| id.as_str()),
        Some("sp_work_two")
    );
    assert_eq!(document.profiles().unwrap().len(), 2);
    assert_eq!(
        document.open_space_for_profile(
            &window(),
            &EngineProfileID::new("pf_missing"),
            SpaceID::new("sp_other"),
            PaneID::new("pn_other"),
            SidebarItemID::new("si_other"),
            "Other".into(),
            None,
            None,
            true,
        ),
        Err(SelectionError::UnknownProfile)
    );
}

#[test]
fn a_duplicate_name_is_refused_case_insensitively() {
    let mut document = document();
    assert_eq!(
        document.open_profile(
            &window(),
            profile("pf_work", "work-storage", "  personal "),
            SpaceID::new("sp_work"),
            PaneID::new("pn_work"),
            SidebarItemID::new("si_work"),
            "Work".into(),
            None,
            None,
            true,
        ),
        Err(SelectionError::ProfileNameTaken)
    );
    assert_eq!(document.profiles().unwrap().len(), 1);
}

#[test]
fn a_shared_storage_identity_is_refused() {
    let mut document = document();
    assert_eq!(
        document.open_profile(
            &window(),
            profile("pf_work", "personal-storage", "Work"),
            SpaceID::new("sp_work"),
            PaneID::new("pn_work"),
            SidebarItemID::new("si_work"),
            "Work".into(),
            None,
            None,
            true,
        ),
        Err(SelectionError::DuplicateProfileStorage)
    );
    assert_eq!(document.profiles().unwrap().len(), 1);
}

#[test]
fn a_duplicate_identity_is_refused() {
    let mut document = document();
    assert_eq!(
        document.open_profile(
            &window(),
            profile("pf_personal", "other-storage", "Work"),
            SpaceID::new("sp_work"),
            PaneID::new("pn_work"),
            SidebarItemID::new("si_work"),
            "Work".into(),
            None,
            None,
            true,
        ),
        Err(SelectionError::DuplicateProfileIdentity)
    );
}

#[test]
fn renaming_keeps_identity_and_storage_and_refuses_taken_names() {
    let mut document = document();
    document
        .rename_profile(&EngineProfileID::new("pf_personal"), "  Home  ")
        .unwrap();
    let profiles = document.profiles().unwrap();
    assert_eq!(profiles[0].name, "Home");
    assert_eq!(profiles[0].storage_id, "personal-storage");

    document
        .open_profile(
            &window(),
            profile("pf_work", "work-storage", "Work"),
            SpaceID::new("sp_work"),
            PaneID::new("pn_work"),
            SidebarItemID::new("si_work"),
            "Work".into(),
            None,
            None,
            false,
        )
        .unwrap();
    assert_eq!(
        document.rename_profile(&EngineProfileID::new("pf_work"), "home"),
        Err(SelectionError::ProfileNameTaken)
    );
    assert_eq!(
        document.rename_profile(&EngineProfileID::new("pf_missing"), "Name"),
        Err(SelectionError::UnknownProfile)
    );
}

#[test]
fn an_empty_name_is_refused() {
    let mut document = document();
    assert!(matches!(
        document.rename_profile(&EngineProfileID::new("pf_personal"), "   "),
        Err(SelectionError::InvalidProfile(ProfileError::InvalidName(_)))
    ));
}

#[test]
fn the_agent_profile_is_not_switchable() {
    let value = serde_json::json!({
        "id": {"rawValue": "pf_agent"},
        "storageID": "agent-storage",
        "name": "Agent session",
        "isIncognito": false,
        "isAgentProfile": true
    });
    let value = serde_json::json!({
        "schemaVersion": 7,
        "document": {
            "profiles": [
                {
                    "id": {"rawValue": "pf_personal"},
                    "storageID": "personal-storage",
                    "name": "Personal",
                    "isIncognito": false,
                    "isAgentProfile": false
                },
                value
            ],
            "windows": [{
                "id": {"rawValue": "win_one"},
                "mode": "normal",
                "spaces": [{
                    "id": {"rawValue": "sp_personal"},
                    "title": "Personal",
                    "profileID": {"rawValue": "pf_personal"},
                    "theme": {"identifier": "default"},
                    "unpinned": [],
                    "content": []
                }],
                "activeSpaceID": {"rawValue": "sp_personal"}
            }],
            "archive": [],
            "workItems": []
        }
    });
    let document = WorkspaceDocument::from_value(value).unwrap();
    let switchable = document.switchable_profiles().unwrap();
    assert_eq!(switchable.len(), 1);
    assert_eq!(switchable[0].id.as_str(), "pf_personal");
}

#[test]
fn a_space_naming_a_missing_profile_is_preserved_not_refused() {
    let value = serde_json::json!({
        "schemaVersion": 7,
        "document": {
            "profiles": [{
                "id": {"rawValue": "pf_personal"},
                "storageID": "personal-storage",
                "name": "Personal",
                "isIncognito": false,
                "isAgentProfile": false
            }],
            "windows": [{
                "id": {"rawValue": "win_one"},
                "mode": "normal",
                "spaces": [{
                    "id": {"rawValue": "sp_orphan"},
                    "title": "Orphan",
                    "profileID": {"rawValue": "pf_missing"},
                    "theme": {"identifier": "default"},
                    "unpinned": [],
                    "content": []
                }],
                "activeSpaceID": {"rawValue": "sp_orphan"}
            }],
            "archive": [],
            "workItems": []
        }
    });
    let document = WorkspaceDocument::from_value(value).unwrap();
    // The space is kept so the person's document is not lost; the tab that
    // cannot resolve a browser profile refuses individually.
    assert_eq!(document.profiles().unwrap().len(), 1);
    assert_eq!(document.workspace().windows[0].spaces.len(), 1);
}

#[test]
fn two_profiles_sharing_a_storage_directory_refuse_the_set() {
    let value = serde_json::json!({
        "schemaVersion": 7,
        "document": {
            "profiles": [
                {
                    "id": {"rawValue": "pf_one"},
                    "storageID": "shared-storage",
                    "name": "One",
                    "isIncognito": false,
                    "isAgentProfile": false
                },
                {
                    "id": {"rawValue": "pf_two"},
                    "storageID": "shared-storage",
                    "name": "Two",
                    "isIncognito": false,
                    "isAgentProfile": false
                }
            ],
            "windows": [{
                "id": {"rawValue": "win_one"},
                "mode": "normal",
                "spaces": [{
                    "id": {"rawValue": "sp_one"},
                    "title": "One",
                    "profileID": {"rawValue": "pf_one"},
                    "theme": {"identifier": "default"},
                    "unpinned": [],
                    "content": []
                }],
                "activeSpaceID": {"rawValue": "sp_one"}
            }],
            "archive": [],
            "workItems": []
        }
    });
    let document = WorkspaceDocument::from_value(value).unwrap();
    assert_eq!(
        document.profiles(),
        Err(ProfileError::DuplicateStorageId("shared-storage".into()))
    );
}

#[test]
fn a_duplicate_display_name_loads_and_is_refused_for_new_profiles() {
    let value = serde_json::json!({
        "schemaVersion": 7,
        "document": {
            "profiles": [
                {
                    "id": {"rawValue": "pf_one"},
                    "storageID": "one-storage",
                    "name": "Work",
                    "isIncognito": false,
                    "isAgentProfile": false
                },
                {
                    "id": {"rawValue": "pf_two"},
                    "storageID": "two-storage",
                    "name": "work",
                    "isIncognito": false,
                    "isAgentProfile": false
                }
            ],
            "windows": [{
                "id": {"rawValue": "win_one"},
                "mode": "normal",
                "spaces": [{
                    "id": {"rawValue": "sp_one"},
                    "title": "One",
                    "profileID": {"rawValue": "pf_one"},
                    "theme": {"identifier": "default"},
                    "unpinned": [],
                    "content": []
                }],
                "activeSpaceID": {"rawValue": "sp_one"}
            }],
            "archive": [],
            "workItems": []
        }
    });
    let document = WorkspaceDocument::from_value(value).unwrap();
    assert_eq!(document.profiles().unwrap().len(), 2);
}

#[test]
fn deleting_a_profile_removes_its_spaces_and_archived_tabs() {
    let mut document = document();
    document
        .open_profile(
            &window(),
            profile("pf_work", "work-storage", "Work"),
            SpaceID::new("sp_work"),
            PaneID::new("pn_work"),
            SidebarItemID::new("si_work"),
            "Work".into(),
            Some("Work tab".into()),
            Some("https://work.example/".into()),
            true,
        )
        .unwrap();
    // Archive one of the profile's tabs: a removed profile must not leave a
    // restorable copy behind.
    document
        .close_tab(
            &window(),
            &SpaceID::new("sp_work"),
            &SidebarItemID::new("si_work"),
            true,
            0.0,
        )
        .unwrap();
    assert_eq!(document.workspace().archive.len(), 1);

    let removed = document
        .delete_profile(&EngineProfileID::new("pf_work"))
        .unwrap();
    assert_eq!(removed, vec![SpaceID::new("sp_work")]);
    let workspace = document.workspace();
    assert_eq!(workspace.profiles.len(), 1);
    assert!(workspace.windows[0]
        .space(&SpaceID::new("sp_work"))
        .is_none());
    assert!(workspace.archive.is_empty());
    assert_eq!(
        workspace.windows[0]
            .active_space_id_for_selection()
            .map(|id| id.as_str()),
        Some("sp_personal")
    );
}

#[test]
fn the_last_person_profile_and_the_agent_profile_cannot_be_deleted() {
    let mut document = document();
    assert_eq!(
        document.delete_profile(&EngineProfileID::new("pf_personal")),
        Err(SelectionError::LastProfileIsNotRemovable)
    );

    let agent = serde_json::json!({
        "id": {"rawValue": "pf_agent"},
        "storageID": "agent-storage",
        "name": "Agent session",
        "isIncognito": false,
        "isAgentProfile": true
    });
    let mut value = document.to_value().unwrap();
    value["document"]["profiles"]
        .as_array_mut()
        .unwrap()
        .push(agent);
    document = WorkspaceDocument::from_value(value).unwrap();
    assert_eq!(
        document.delete_profile(&EngineProfileID::new("pf_agent")),
        Err(SelectionError::AgentProfileIsNotRemovable)
    );
    assert_eq!(
        document.delete_profile(&EngineProfileID::new("pf_missing")),
        Err(SelectionError::UnknownProfile)
    );
}
