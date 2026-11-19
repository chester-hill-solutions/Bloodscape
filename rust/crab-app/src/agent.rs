//! Opt-in providers use a separate disposable agent profile/cache from earlier previews.
pub(super) use super::agent_journey::JourneyState;
use super::config::AgentMode;
use super::*;
use crab_agent::{
    endpoint::ReadEndpoint,
    interaction::interaction_grant,
    policy::read_only_grant,
    reads::{LiveTab, ReadContext},
};
use crab_protocol::grant::{EngineProfileId, Transport};
use std::path::Path;

pub(super) fn configure(
    state: &mut State,
    support: &Path,
    mode: AgentMode,
) -> Result<(), Box<dyn std::error::Error>> {
    state.agent_support = Some(support.to_path_buf());
    state.agent_mode = Some(mode);
    let profile =
        profiles::agent_profile_id(state).ok_or("The dedicated agent profile is not configured")?;
    let profile = EngineProfileId {
        raw_value: profile.into(),
    };
    state.journey.enabled = mode != AgentMode::ReadOnly;
    state.journey.interaction_enabled = mode == AgentMode::Interaction;
    state.agent = Some(match mode {
        AgentMode::ReadOnly => {
            ReadEndpoint::start(support, read_only_grant(profile, Transport::Stdio))?
        }
        AgentMode::Journey => ReadEndpoint::start_journey(
            support,
            crab_agent::journey::own_tab_grant(profile, Transport::Stdio),
        )?,
        AgentMode::Interaction => {
            ReadEndpoint::start_interaction(support, interaction_grant(profile, Transport::Stdio))?
        }
    });
    eprintln!(
        "RUST_AGENT_PROVIDER_READY journey={} interaction={}",
        state.journey.enabled, state.journey.interaction_enabled
    );
    Ok(())
}

pub(super) fn new_id(kind: &str, counter: u64) -> String {
    let nonce = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|duration| duration.as_nanos())
        .unwrap_or_default();
    format!("{kind}_rust_agent_{counter}_{nonce:x}")
}

pub(super) fn live(state: &State) -> BTreeMap<String, LiveTab> {
    let slot = state.engine.borrow();
    let Some(runtime) = slot.as_ref() else {
        return BTreeMap::new();
    };
    state
        .ui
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
                let snapshot = state.ui.browsers.get(*item).and_then(|id| {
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
            active_window: &state.ui.window,
            live: &live,
        });
    }
    state.agent_clients = endpoint.connection_count();
    state.agent_activity = endpoint.activity();
    let requested = endpoint.take_approval_requests();
    if !requested.is_empty() {
        state.approvals.extend(requested);
    }
    let active = endpoint.pending_approval_ids();
    state
        .approvals
        .retain(|request| active.contains(&request.id));
    state.agent = Some(endpoint);
    state.agent_clients != before || state.document != before_document
}

/// Stop the endpoint and disconnect every agent. The launch grant is retained so
/// Resume can publish the same endpoint again.
pub(super) fn pause(state: &mut State) {
    stop(state);
}

pub(super) fn resolve(
    state: &mut State,
    id: u64,
    decision: crab_agent::endpoint::ApprovalDecision,
) -> bool {
    let Some(mut endpoint) = state.agent.take() else {
        return false;
    };
    let mut provider = super::agent_journey::JourneyProvider { state };
    let resolved = endpoint.resolve_approval(id, decision, &mut provider);
    state.agent = Some(endpoint);
    resolved
}

/// Revoke this run's agent authority. Unlike Pause, Resume cannot bring it back;
/// the app must be relaunched with an explicit agent flag.
pub(super) fn end_session(state: &mut State) {
    stop(state);
    state.agent_support = None;
    state.agent_mode = None;
}

pub(super) fn resume(state: &mut State) {
    if state.agent.is_some() {
        return;
    }
    let (Some(support), Some(mode)) = (state.agent_support.clone(), state.agent_mode) else {
        return;
    };
    if let Err(error) = configure(state, &support, mode) {
        state.ui.notice = format!("Could not resume the agent: {error}");
    }
}

pub(super) fn stop(state: &mut State) {
    if let Some(mut endpoint) = state.agent.take() {
        endpoint.stop_provider(&mut super::agent_journey::JourneyProvider { state });
    }
    state.agent_clients = 0;
    state.agent_activity.clear();
    state.approvals.clear();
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
