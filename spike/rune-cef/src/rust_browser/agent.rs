//! Opt-in providers use a separate disposable agent profile/cache from earlier previews.
pub(super) use super::agent_journey::JourneyState;
use super::*;
use crab_agent::{
    endpoint::ReadEndpoint,
    policy::read_only_grant,
    reads::{LiveTab, ReadContext},
};
use crab_protocol::grant::{EngineProfileId, Transport};
use std::path::Path;

pub(super) fn configure(
    state: &mut State,
    support: &Path,
) -> Result<(), Box<dyn std::error::Error>> {
    let journey = std::env::var("CRAB_RUST_AGENT_JOURNEY").as_deref() == Ok("1");
    let window = WindowID::new("ws_rust_agent_preview");
    let space = SpaceID::new(if journey {
        "sp_rust_agent_journey"
    } else {
        "sp_rust_agent_preview"
    });
    let profile = EngineProfileID::new(if journey {
        "pf_rust_agent_journey"
    } else {
        "pf_rust_agent_preview"
    });
    let title = if journey {
        "Agent journey"
    } else {
        "Agent preview"
    };
    let document = WorkspaceDocument::bootstrap_single_tab(
        profile.clone(),
        title,
        if journey {
            "rust-agent-journey-disposable"
        } else {
            "rust-agent-read-disposable"
        },
        window.clone(),
        space.clone(),
        PaneID::new("pn_rust_agent_4"),
        SidebarItemID::new("si_rust_agent_5"),
        title,
        Some(state.initial_url.clone()),
    );
    let mut value = document.to_value()?;
    value["document"]["profiles"][0]["isAgentProfile"] = serde_json::json!(true);
    value["document"]["windows"][0]["spaces"][0]["title"] = serde_json::json!(title);
    state.document = WorkspaceDocument::from_json(&value.to_string())?;
    state.window = window;
    state.space = space;
    state.agent_mode = true;
    state.journey.enabled = journey;
    let profile = EngineProfileId {
        raw_value: profile.as_str().into(),
    };
    state.agent = Some(if journey {
        ReadEndpoint::start_journey(
            support,
            crab_agent::journey::own_tab_grant(profile, Transport::Stdio),
        )?
    } else {
        ReadEndpoint::start(support, read_only_grant(profile, Transport::Stdio))?
    });
    eprintln!("RUST_AGENT_PROVIDER_READY journey={journey} session_only=true");
    Ok(())
}

pub(super) fn new_id(state: &State, kind: &str, counter: u64) -> String {
    if state.agent_mode {
        format!("{kind}_rust_agent_{counter}")
    } else {
        format!("00000000-0000-4000-8000-{counter:012}")
    }
}

pub(super) fn live(state: &State) -> BTreeMap<String, LiveTab> {
    let slot = state.engine.borrow();
    let Some(runtime) = slot.as_ref() else {
        return BTreeMap::new();
    };
    state
        .browsers
        .iter()
        .filter_map(|(item, id)| {
            let observed = runtime.browser_state(*id).ok()?;
            if observed.closed {
                return None;
            }
            Some((
                item.as_str().into(),
                LiveTab {
                    engine_tab_id: None,
                    title: observed.title,
                    url: observed.url,
                    is_loading: observed.loading,
                    can_go_back: observed.can_go_back,
                    can_go_forward: observed.can_go_forward,
                    progress: observed.progress,
                    is_muted: observed.is_muted,
                    zoom_factor: observed.zoom_factor,
                    failure: observed.failure.map(|v| crab_agent::reads::LiveFailure {
                        code: v.code,
                        message: v.message,
                        url: v.url,
                    }),
                    last_page_read_timed_out_at: state.journey.timeouts.get(item).cloned(),
                },
            ))
        })
        .collect()
}

pub(super) fn poll(state: &mut State) -> bool {
    let Some(mut endpoint) = state.agent.take() else {
        return false;
    };
    let recovered = {
        let slot = state.engine.borrow();
        state
            .journey
            .timeouts
            .keys()
            .filter(|item| {
                let snapshot = state.browsers.get(*item).and_then(|id| {
                    slot.as_ref()
                        .and_then(|runtime| runtime.browser_state(*id).ok())
                });
                snapshot.is_none_or(|s| {
                    s.closed
                        || state.journey.timeout_versions.get(*item) != Some(&s.document_version)
                })
            })
            .cloned()
            .collect::<Vec<_>>()
    };
    for item in recovered {
        state.journey.timeouts.remove(&item);
        state.journey.timeout_versions.remove(&item);
    }
    let before = state.agent_clients;
    let before_document = state.document.clone();
    if state.journey.enabled {
        endpoint.poll_provider(&mut super::agent_journey::JourneyProvider { state });
    } else {
        let live = live(state);
        endpoint.poll(&ReadContext {
            document: &state.document,
            active_window: &state.window,
            live: &live,
        });
    }
    state.agent_clients = endpoint.connection_count();
    state.agent = Some(endpoint);
    state.agent_clients != before || state.document != before_document
}

pub(super) fn stop(state: &mut State) {
    if let Some(mut endpoint) = state.agent.take() {
        endpoint.stop_provider(&mut super::agent_journey::JourneyProvider { state });
    }
    state.agent_clients = 0;
}

pub(super) fn status(state: &State) -> String {
    match state.agent.as_ref().map(|_| state.agent_clients) {
        None => "No agent connected".into(),
        Some(0) => {
            if state.journey.enabled {
                "Own-tab agent ready · no clients".into()
            } else {
                "Read endpoint ready · no clients".into()
            }
        }
        Some(n) => format!(
            "{n} {} client{}",
            if state.journey.enabled {
                "own-tab agent"
            } else {
                "read-only"
            },
            if n == 1 { "" } else { "s" }
        ),
    }
}
