//! Address-bar suggestions are projections of the current workspace only.
//! Navigation policy remains in the existing address resolver and host.

use super::*;
use crab_state::{AddressKind, History, ItemKind, resolve_address};

const MAX_CANDIDATES: usize = 6;
const SUGGESTION_ROW_HEIGHT: f32 = 40.0;
const SUGGESTION_GAP: f32 = 2.0;
const SUGGESTION_VERTICAL_PADDING: f32 = 4.0;

#[derive(Clone, Debug, Eq, PartialEq)]
enum Target {
    Address(String),
    Tab {
        item: SidebarItemID,
        space: SpaceID,
        profile: String,
    },
    History {
        url: String,
        profile: String,
    },
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) struct Candidate {
    target: Target,
    pub(super) primary: String,
    pub(super) detail: String,
}

#[derive(Clone, Debug, Default)]
pub(super) struct OmniboxState {
    pub(super) open: bool,
    query: String,
    selected: Option<Target>,
}

pub(super) fn open(state: &mut State) {
    if blocked(state) {
        return;
    }
    state.ui.omnibox.open = true;
    state.ui.omnibox.query.clone_from(&state.ui.address.text);
    state.ui.omnibox.selected = Some(Target::Address(state.ui.address.text.clone()));
}

/// Hide the suggestions without replacing the in-progress address draft.
pub(super) fn dismiss(state: &mut State, tx: &mut Tx) {
    if !state.ui.omnibox.open {
        return;
    }
    state.ui.omnibox.open = false;
    state.ui.omnibox.selected = None;
    tx.wake_after(Duration::from_millis(1));
}

/// Called from Rune's post-edit input callback so typing never changes tabs.
pub(super) fn changed(state: &mut State, _tx: &mut Tx) {
    if !state.ui.address.focused || blocked(state) {
        return;
    }
    state.ui.omnibox.open = true;
    if state.ui.omnibox.query != state.ui.address.text {
        state.ui.omnibox.query.clone_from(&state.ui.address.text);
        state.ui.omnibox.selected = Some(Target::Address(state.ui.address.text.clone()));
    }
}

pub(super) fn candidates(state: &State) -> Vec<Candidate> {
    let app = state.app.borrow();
    candidates_for_template(
        &app.document,
        &state.ui.window,
        &state.ui.space,
        &state.ui.address.text,
        &state.ui.observed_titles,
        &app.history,
        &app.settings.search_template,
    )
}

fn candidates_for(
    document: &WorkspaceDocument,
    window_id: &WindowID,
    space_id: &SpaceID,
    query: &str,
    observed_titles: &BTreeMap<SidebarItemID, String>,
    history: &History,
) -> Vec<Candidate> {
    candidates_for_template(
        document,
        window_id,
        space_id,
        query,
        observed_titles,
        history,
        "https://duckduckgo.com/?q=%s",
    )
}

fn candidates_for_template(
    document: &WorkspaceDocument,
    window_id: &WindowID,
    space_id: &SpaceID,
    query: &str,
    observed_titles: &BTreeMap<SidebarItemID, String>,
    history: &History,
    search_template: &str,
) -> Vec<Candidate> {
    let trimmed = query.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }

    let mut rows = Vec::with_capacity(MAX_CANDIDATES);
    if let Some(resolved) = super::resolve_address_with_template(trimmed, search_template) {
        if address_allowed(&resolved.url) {
            let (primary, detail) = match resolved.kind {
                AddressKind::Search => {
                    (format!("Search for {trimmed}"), "Search the web".to_owned())
                }
                AddressKind::Url => (format!("Go to {}", resolved.url), "Address".to_owned()),
            };
            rows.push(Candidate {
                target: Target::Address(query.to_owned()),
                primary,
                detail,
            });
        }
    }

    let workspace = document.workspace();
    let Some(window) = workspace.window(window_id) else {
        return rows;
    };
    let Some(space) = window.space(space_id) else {
        return rows;
    };
    let profile_id = space.profile_id.clone();
    let profile = profile_id.as_str().to_owned();
    let folded_query = trimmed.to_lowercase();
    let Some(tabs) = document.tabs(window_id, space_id) else {
        return rows;
    };
    let mut matches = Vec::new();
    for (order, tab) in tabs.into_iter().enumerate() {
        let Some(item) = space.item(&tab.id) else {
            continue;
        };
        if item.content.kind != ItemKind::Tab {
            continue;
        }
        let custom_title = item
            .custom_title
            .as_deref()
            .filter(|title| !title.trim().is_empty());
        let observed = observed_titles
            .get(&tab.id)
            .map(String::as_str)
            .filter(|title| !title.trim().is_empty());
        let model_title = item.title();
        let url = item.url().unwrap_or_default();
        let primary = super::resolve_tab_title(custom_title, observed, &model_title);
        let observed_display =
            observed.map(|title| super::resolve_tab_title(None, Some(title), &model_title));
        let score = match_score(&folded_query, custom_title, observed, &primary, url);
        let Some(score) = score else {
            continue;
        };
        let mut details = Vec::with_capacity(2);
        if let Some(title) = observed_display.filter(|title| *title != primary) {
            details.push(title);
        }
        if !url.is_empty() {
            details.push(url.to_owned());
        }
        matches.push((
            score,
            order,
            Candidate {
                target: Target::Tab {
                    item: tab.id,
                    space: space_id.clone(),
                    profile: profile.clone(),
                },
                primary,
                detail: details.join(" · "),
            },
        ));
    }
    matches.sort_by_key(|(score, order, _)| (*score, *order));
    rows.extend(
        matches
            .into_iter()
            .take(MAX_CANDIDATES.saturating_sub(rows.len()))
            .map(|(_, _, row)| row),
    );
    // Visits belong to one profile. A private or agent space never suggests
    // them, and another profile's rows are not this person's to see here.
    if rows.len() < MAX_CANDIDATES {
        if let Some(profile) = document
            .profiles()
            .ok()
            .and_then(|profiles| {
                profiles
                    .into_iter()
                    .find(|candidate| candidate.id.as_str() == profile_id.as_str())
            })
            .filter(|profile| !profile.is_incognito && !profile.is_agent_profile)
        {
            let already_open = document
                .tabs(window_id, space_id)
                .unwrap_or_default()
                .into_iter()
                .filter_map(|tab| tab.url)
                .collect::<std::collections::BTreeSet<_>>();
            for entry in history.search_in_profile(&profile.id, trimmed, MAX_CANDIDATES) {
                if rows.len() >= MAX_CANDIDATES {
                    break;
                }
                if already_open.contains(&entry.url) {
                    continue;
                }
                rows.push(Candidate {
                    target: Target::History {
                        url: entry.url.clone(),
                        profile: profile.id.as_str().to_owned(),
                    },
                    primary: if entry.title.trim().is_empty() {
                        entry.url.clone()
                    } else {
                        entry.title.clone()
                    },
                    detail: entry.url.clone(),
                });
            }
        }
    }
    rows
}

fn address_allowed(url: &str) -> bool {
    let scheme = url.split(':').next().unwrap_or("");
    matches!(scheme, "http" | "https" | "file") || url == "about:blank"
}

fn suggestion_height(row_count: usize) -> f32 {
    if row_count == 0 {
        0.0
    } else {
        row_count as f32 * (SUGGESTION_ROW_HEIGHT + SUGGESTION_GAP) - SUGGESTION_GAP
            + SUGGESTION_VERTICAL_PADDING * 2.0
    }
}

fn address_error(query: &str) -> Option<&'static str> {
    if query.trim().is_empty() {
        return None;
    }
    let resolved = resolve_address(query.trim())?;
    (!address_allowed(&resolved.url))
        .then_some("Only http, https, file and about:blank addresses open here.")
}

fn match_score(
    query: &str,
    custom_title: Option<&str>,
    observed_title: Option<&str>,
    model_title: &str,
    url: &str,
) -> Option<u8> {
    let score = |value: &str, base: u8| {
        let value = value.to_lowercase();
        if value.starts_with(query) {
            Some(base)
        } else if value.contains(query) {
            Some(base + 1)
        } else {
            None
        }
    };
    [
        custom_title.and_then(|value| score(value, 0)),
        observed_title.and_then(|value| score(value, 2)),
        score(model_title, 4),
        score(url, 6),
    ]
    .into_iter()
    .flatten()
    .min()
}

pub(super) fn key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
    if !state.ui.omnibox.open {
        return false;
    }
    // Let Rune finish/cancel the active IME composition before interpreting
    // Return, Escape, or arrow keys as picker commands.
    if state.ui.address.is_composing() {
        return false;
    }
    if blocked(state) {
        dismiss(state, tx);
        return false;
    }
    changed(state, tx);
    let rows = candidates(state);
    let selected = state
        .ui
        .omnibox
        .selected
        .as_ref()
        .and_then(|target| rows.iter().position(|row| &row.target == target))
        .unwrap_or(0);
    match &event.key {
        Key::Down if !rows.is_empty() => {
            let index = (selected + 1).min(rows.len() - 1);
            state.ui.omnibox.selected = Some(rows[index].target.clone());
            true
        }
        Key::Up if !rows.is_empty() => {
            let index = selected.saturating_sub(1);
            state.ui.omnibox.selected = Some(rows[index].target.clone());
            true
        }
        Key::Enter if !rows.is_empty() => {
            let target = rows[selected].target.clone();
            activate(state, target, tx);
            true
        }
        Key::Escape => {
            dismiss(state, tx);
            true
        }
        _ => false,
    }
}

fn blocked(state: &State) -> bool {
    state.ui.close_flow.window_closing()
        || state.ui.review.is_some()
        || !state.ui.pending_dialogs.is_empty()
        || state.ui.find.open
        || native_flows::review_open(state)
        || auth_flows::review_open(state)
}

fn target_is_current(
    document: &WorkspaceDocument,
    window_id: &WindowID,
    space_id: &SpaceID,
    query: &str,
    observed_titles: &BTreeMap<SidebarItemID, String>,
    history: &History,
    target: &Target,
) -> bool {
    match target {
        Target::Address(captured_query) => {
            captured_query == query
                && candidates_for(
                    document,
                    window_id,
                    space_id,
                    query,
                    observed_titles,
                    history,
                )
                .iter()
                .any(|candidate| &candidate.target == target)
        }
        Target::Tab {
            item,
            space,
            profile,
        } => {
            let workspace = document.workspace();
            let location = workspace.item_location(item);
            let current_profile = workspace
                .window(window_id)
                .and_then(|window| window.space(space_id))
                .map(|current| current.profile_id.as_str());
            location == Some((window_id, space))
                && space_id == space
                && current_profile == Some(profile.as_str())
                && workspace
                    .window(window_id)
                    .and_then(|window| window.space(space))
                    .and_then(|space| space.item(item))
                    .is_some_and(|item| item.content.kind == ItemKind::Tab)
                && candidates_for(
                    document,
                    window_id,
                    space_id,
                    query,
                    observed_titles,
                    history,
                )
                .iter()
                .any(|candidate| &candidate.target == target)
        }
        Target::History { profile, .. } => {
            let current_profile = document
                .workspace()
                .window(window_id)
                .and_then(|window| window.space(space_id))
                .map(|space| space.profile_id.as_str());
            current_profile == Some(profile.as_str())
                && candidates_for(
                    document,
                    window_id,
                    space_id,
                    query,
                    observed_titles,
                    history,
                )
                .iter()
                .any(|candidate| &candidate.target == target)
        }
    }
}

fn activate(state: &mut State, target: Target, tx: &mut Tx) {
    if blocked(state) {
        dismiss(state, tx);
        return;
    }
    let target_is_current = {
        let app = state.app.borrow();
        target_is_current(
            &app.document,
            &state.ui.window,
            &state.ui.space,
            &state.ui.address.text,
            &state.ui.observed_titles,
            &app.history,
            &target,
        )
    };
    if !target_is_current {
        state.ui.notice = match target {
            Target::Address(_) => "The address changed before the suggestion was selected.".into(),
            Target::Tab { .. } => "That tab is no longer available in this space.".into(),
            Target::History { .. } => "That visit is no longer available in this profile.".into(),
        };
        dismiss(state, tx);
        return;
    }
    match target {
        Target::Address(_) => {
            state.ui.omnibox.open = false;
            state.ui.omnibox.selected = None;
            super::navigate(state, tx);
        }
        Target::Tab { item, .. } => {
            state.ui.omnibox.open = false;
            state.ui.omnibox.selected = None;
            super::select_tab(state, item, tx);
        }
        Target::History { url, .. } => {
            state.ui.omnibox.open = false;
            state.ui.omnibox.selected = None;
            state.ui.address.replace_text(&url);
            super::navigate(state, tx);
        }
    }
}

pub(super) fn view(state: &State) -> El {
    let key = "rust-omnibox-suggestions";
    if !state.ui.omnibox.open || !state.ui.address.focused || blocked(state) {
        return el().key(key).h(0.0);
    }
    let rows = candidates(state);
    if rows.is_empty() {
        let message = address_error(&state.ui.address.text).unwrap_or("Type an address or search");
        return col()
            .key(key)
            .w_full()
            .h(34.0)
            .padding(6.0)
            .fill(harbour::palette().control)
            .child(text(message).color(harbour::palette().secondary));
    }
    let selected = state
        .ui
        .omnibox
        .selected
        .as_ref()
        .and_then(|target| rows.iter().position(|row| &row.target == target))
        .unwrap_or(0);
    let p = harbour::palette();
    col()
        .key(key)
        .w_full()
        .h(suggestion_height(rows.len()))
        .gap(2.0)
        .padding(4.0)
        .fill(p.control)
        .children(rows.into_iter().enumerate().map(|(index, candidate)| {
            let target = candidate.target.clone();
            row()
                .key(format!("rust-omnibox-row-{index}"))
                .role("option")
                .label(if candidate.detail.is_empty() {
                    candidate.primary.clone()
                } else {
                    format!("{} · {}", candidate.primary, candidate.detail)
                })
                .focusable(false)
                .focus_selected(index == selected)
                .w_full()
                .h(SUGGESTION_ROW_HEIGHT)
                .padding(6.0)
                .radius(4.0)
                .fill(if index == selected {
                    p.selected
                } else {
                    p.control
                })
                .on_press_tx(move |state: &mut State, tx| activate(state, target.clone(), tx))
                .child(
                    col()
                        .gap(1.0)
                        .child(text(candidate.primary).color(p.text))
                        .child(text(candidate.detail).color(p.secondary)),
                )
        }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crab_state::{EngineProfileID, PaneID, SidebarItemID};

    fn document() -> (WorkspaceDocument, WindowID, SpaceID, SpaceID) {
        let window = WindowID::new("ws_1");
        let space_a = SpaceID::new("sp_a");
        let space_b = SpaceID::new("sp_b");
        let mut document = WorkspaceDocument::bootstrap_single_tab(
            EngineProfileID::new("pf_a"),
            "A",
            "a-storage",
            window.clone(),
            space_a.clone(),
            PaneID::new("pn_a"),
            SidebarItemID::new("si_a"),
            "A initial",
            Some("https://alpha.example/".into()),
        );
        document
            .open_tab(
                &window,
                &space_a,
                PaneID::new("pn_b"),
                SidebarItemID::new("si_b"),
                Some("Custom Beta".into()),
                Some("https://beta.example/path".into()),
                false,
            )
            .unwrap();
        let other = WorkspaceDocument::bootstrap_single_tab(
            EngineProfileID::new("pf_other"),
            "Other",
            "other-storage",
            window.clone(),
            space_b.clone(),
            PaneID::new("pn_c"),
            SidebarItemID::new("si_c"),
            "Hidden Beta",
            Some("https://hidden.example/".into()),
        );
        let mut value = document.to_value().unwrap();
        let other_value = other.to_value().unwrap();
        value["document"]["profiles"]
            .as_array_mut()
            .unwrap()
            .extend(
                other_value["document"]["profiles"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .cloned(),
            );
        value["document"]["windows"][0]["spaces"]
            .as_array_mut()
            .unwrap()
            .extend(
                other_value["document"]["windows"][0]["spaces"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .cloned(),
            );
        value["document"]["windows"][0]["activeSpaceID"] = serde_json::json!({"rawValue": "sp_a"});
        document = WorkspaceDocument::from_value(value).unwrap();
        (document, window, space_a, space_b)
    }

    #[test]
    fn candidates_are_ranked_capped_and_use_custom_and_observed_titles() {
        let (mut document, window, space, _) = document();
        document
            .rename_tab(&window, &space, &SidebarItemID::new("si_a"), None)
            .unwrap();
        for index in 0..8 {
            document
                .open_tab(
                    &window,
                    &space,
                    PaneID::new(format!("pn_extra_{index}")),
                    SidebarItemID::new(format!("si_extra_{index}")),
                    None,
                    Some(format!("https://beta-{index}.example/")),
                    false,
                )
                .unwrap();
        }
        let observed = BTreeMap::from([
            (SidebarItemID::new("si_a"), "Observed Beta".to_owned()),
            (SidebarItemID::new("si_b"), "Runtime title".to_owned()),
        ]);
        let rows = candidates_for(
            &document,
            &window,
            &space,
            "beta",
            &observed,
            &History::default(),
        );
        assert_eq!(rows.len(), MAX_CANDIDATES);
        assert!(matches!(&rows[0].target, Target::Address(_)));
        assert!(rows.iter().any(|row| row.primary == "Custom Beta"));
        assert!(rows.iter().any(|row| row.primary == "Observed Beta"));
        assert!(rows.iter().all(
            |row| !matches!(&row.target, Target::Tab { item, .. } if item.as_str() == "si_c")
        ));
    }

    #[test]
    fn candidates_are_limited_to_the_current_window_space_and_profile() {
        let (document, window, space_a, space_b) = document();
        let observed = BTreeMap::from([
            (SidebarItemID::new("si_a"), "Beta current".to_owned()),
            (SidebarItemID::new("si_c"), "Beta hidden".to_owned()),
        ]);
        let current = candidates_for(
            &document,
            &window,
            &space_a,
            "beta",
            &observed,
            &History::default(),
        );
        let ids = current
            .iter()
            .filter_map(|row| match &row.target {
                Target::Tab { item, profile, .. } => Some((item.as_str(), profile.as_str())),
                Target::Address(_) | Target::History { .. } => None,
            })
            .collect::<Vec<_>>();
        assert!(
            ids.iter()
                .all(|(id, profile)| *id != "si_c" && *profile == "pf_a")
        );
        let other = candidates_for(
            &document,
            &window,
            &space_b,
            "beta",
            &observed,
            &History::default(),
        );
        assert!(other.iter().any(|row| matches!(&row.target, Target::Tab { item, profile, .. } if item.as_str() == "si_c" && profile == "pf_other")));
    }

    #[test]
    fn suggestion_panel_reserves_rows_gaps_and_vertical_padding() {
        assert_eq!(suggestion_height(0), 0.0);
        assert_eq!(suggestion_height(1), 48.0);
        assert_eq!(suggestion_height(6), 258.0);
    }

    #[test]
    fn blank_tab_candidate_uses_the_sidebar_label_and_custom_title_wins() {
        let (mut document, window, space, _) = document();
        let blank = SidebarItemID::new("si_blank");
        document
            .open_tab(
                &window,
                &space,
                PaneID::new("pn_blank"),
                blank.clone(),
                None,
                Some("about:blank".into()),
                false,
            )
            .unwrap();
        let custom_blank = SidebarItemID::new("si_custom_blank");
        document
            .open_tab(
                &window,
                &space,
                PaneID::new("pn_custom_blank"),
                custom_blank.clone(),
                Some("about:blank".into()),
                Some("about:blank".into()),
                false,
            )
            .unwrap();

        let rows = candidates_for(
            &document,
            &window,
            &space,
            "new tab",
            &BTreeMap::new(),
            &History::default(),
        );
        assert!(rows.iter().any(|row| {
            row.primary == "New Tab"
                && matches!(&row.target, Target::Tab { item, .. } if item == &blank)
        }));

        let rows = candidates_for(
            &document,
            &window,
            &space,
            "about:blank",
            &BTreeMap::new(),
            &History::default(),
        );
        assert!(rows.iter().any(|row| {
            row.primary == "about:blank"
                && matches!(&row.target, Target::Tab { item, .. } if item == &custom_blank)
        }));
    }

    #[test]
    fn candidates_exclude_tabs_in_other_windows() {
        let (document, window, space, _) = document();
        let other_window = WindowID::new("ws_other");
        let other_space = SpaceID::new("sp_other_window");
        let other = WorkspaceDocument::bootstrap_single_tab(
            EngineProfileID::new("pf_other_window"),
            "Other window",
            "other-window-storage",
            other_window,
            other_space,
            PaneID::new("pn_other_window"),
            SidebarItemID::new("si_other_window"),
            "Other window beta",
            Some("https://beta.other-window.example/".into()),
        );
        let mut value = document.to_value().unwrap();
        let other_value = other.to_value().unwrap();
        value["document"]["profiles"]
            .as_array_mut()
            .unwrap()
            .extend(
                other_value["document"]["profiles"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .cloned(),
            );
        value["document"]["windows"].as_array_mut().unwrap().extend(
            other_value["document"]["windows"]
                .as_array()
                .unwrap()
                .iter()
                .cloned(),
        );
        let document = WorkspaceDocument::from_value(value).unwrap();
        let rows = candidates_for(
            &document,
            &window,
            &space,
            "beta",
            &BTreeMap::new(),
            &History::default(),
        );
        assert!(rows.iter().all(|row| !matches!(&row.target, Target::Tab { item, .. } if item.as_str() == "si_other_window")));
    }

    #[test]
    fn selected_tab_target_is_invalid_after_context_switch() {
        let (document, window, space_a, space_b) = document();
        let rows = candidates_for(
            &document,
            &window,
            &space_a,
            "beta",
            &BTreeMap::new(),
            &History::default(),
        );
        let target = rows
            .iter()
            .find(|row| matches!(&row.target, Target::Tab { item, .. } if item.as_str() == "si_b"))
            .unwrap()
            .target
            .clone();
        assert!(target_is_current(
            &document,
            &window,
            &space_a,
            "beta",
            &BTreeMap::new(),
            &History::default(),
            &target
        ));
        assert!(!target_is_current(
            &document,
            &window,
            &space_b,
            "beta",
            &BTreeMap::new(),
            &History::default(),
            &target
        ));
    }

    #[test]
    fn empty_query_has_no_fake_navigation_or_tab_rows() {
        let (document, window, space, _) = document();
        assert!(
            candidates_for(
                &document,
                &window,
                &space,
                "  ",
                &BTreeMap::new(),
                &History::default(),
            )
            .is_empty()
        );
    }

    #[test]
    fn history_suggestions_are_scoped_to_the_space_profile_and_skip_open_tabs() {
        let (document, window, space_a, space_b) = document();
        let mut history = History::new(10);
        history.record(
            "https://mine.example/beta",
            "Beta mine",
            Some(&EngineProfileID::new("pf_a")),
            1.0,
        );
        history.record(
            "https://theirs.example/beta",
            "Beta theirs",
            Some(&EngineProfileID::new("pf_other")),
            2.0,
        );
        let rows = candidates_for(
            &document,
            &window,
            &space_a,
            "beta",
            &BTreeMap::new(),
            &history,
        );
        let history_rows = rows
            .iter()
            .filter(|row| matches!(&row.target, Target::History { .. }))
            .collect::<Vec<_>>();
        assert_eq!(history_rows.len(), 1);
        assert_eq!(
            matches!(&history_rows[0].target, Target::History { url, profile }
                if url == "https://mine.example/beta" && profile == "pf_a"),
            true
        );

        // The other profile's space sees its own visit, never pf_a's.
        let other = candidates_for(
            &document,
            &window,
            &space_b,
            "beta",
            &BTreeMap::new(),
            &history,
        );
        let other_rows = other
            .iter()
            .filter(|row| matches!(&row.target, Target::History { .. }))
            .collect::<Vec<_>>();
        assert_eq!(other_rows.len(), 1);
        assert!(
            matches!(&other_rows[0].target, Target::History { url, profile }
            if url == "https://theirs.example/beta" && profile == "pf_other")
        );
    }

    #[test]
    fn unsupported_address_schemes_are_not_presented_as_go_actions() {
        let (document, window, space, _) = document();
        let rows = candidates_for(
            &document,
            &window,
            &space,
            "javascript:alert(1)",
            &BTreeMap::new(),
            &History::default(),
        );
        assert!(rows.is_empty());
        assert_eq!(
            address_error("javascript:alert(1)"),
            Some("Only http, https, file and about:blank addresses open here.")
        );
        assert!(address_allowed("https://example.test/"));
        assert!(address_allowed("about:blank"));
        assert!(!address_allowed("data:text/html,example"));
    }
}
