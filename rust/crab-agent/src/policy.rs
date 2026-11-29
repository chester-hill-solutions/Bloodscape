//! Deterministic policy evaluation ported from `Sources/AgentSurface/PolicyEngine.swift`.

use crab_protocol::grant::{Capability, EngineProfileId, SessionGrant, Transport};
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;
use url::Url;

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PolicyRequest {
    pub tool: String,
    pub capability: Capability,
    pub target_profile_id: Option<EngineProfileId>,
    pub target_url: Option<String>,
    pub opens_multiple_tabs: bool,
}

impl PolicyRequest {
    pub fn new(tool: impl Into<String>, capability: Capability) -> Self {
        Self {
            tool: tool.into(),
            capability,
            target_profile_id: None,
            target_url: None,
            opens_multiple_tabs: false,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum PolicyDecision {
    Allow,
    Deny { missing: Capability, reason: String },
    RequireConfirmation { reason: String },
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
enum DecisionKind {
    Allow,
    Deny,
    RequireConfirmation,
}

impl Serialize for PolicyDecision {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        #[derive(Serialize)]
        struct Wire<'a> {
            decision: DecisionKind,
            #[serde(skip_serializing_if = "Option::is_none")]
            missing: Option<Capability>,
            #[serde(skip_serializing_if = "Option::is_none")]
            reason: Option<&'a str>,
        }
        let wire = match self {
            Self::Allow => Wire {
                decision: DecisionKind::Allow,
                missing: None,
                reason: None,
            },
            Self::Deny { missing, reason } => Wire {
                decision: DecisionKind::Deny,
                missing: Some(*missing),
                reason: Some(reason),
            },
            Self::RequireConfirmation { reason } => Wire {
                decision: DecisionKind::RequireConfirmation,
                missing: None,
                reason: Some(reason),
            },
        };
        wire.serialize(serializer)
    }
}

impl<'de> Deserialize<'de> for PolicyDecision {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        #[derive(Deserialize)]
        struct Wire {
            decision: DecisionKind,
            missing: Option<Capability>,
            reason: Option<String>,
        }
        let wire = Wire::deserialize(deserializer)?;
        match wire.decision {
            DecisionKind::Allow => Ok(Self::Allow),
            DecisionKind::Deny => Ok(Self::Deny {
                missing: wire
                    .missing
                    .ok_or_else(|| serde::de::Error::missing_field("missing"))?,
                reason: wire
                    .reason
                    .ok_or_else(|| serde::de::Error::missing_field("reason"))?,
            }),
            DecisionKind::RequireConfirmation => Ok(Self::RequireConfirmation {
                reason: wire
                    .reason
                    .ok_or_else(|| serde::de::Error::missing_field("reason"))?,
            }),
        }
    }
}

pub fn read_only_grant(profile_id: EngineProfileId, transport: Transport) -> SessionGrant {
    SessionGrant {
        capabilities: BTreeSet::from([Capability::ReadSidebar]),
        profile_id,
        transport,
    }
}
pub fn observer_grant(profile_id: EngineProfileId, transport: Transport) -> SessionGrant {
    SessionGrant {
        capabilities: BTreeSet::from([Capability::ReadSidebar, Capability::ReadPage]),
        profile_id,
        transport,
    }
}
pub fn acting_grant(profile_id: EngineProfileId, transport: Transport) -> SessionGrant {
    SessionGrant {
        capabilities: BTreeSet::from([
            Capability::ReadSidebar,
            Capability::ReadPage,
            Capability::ActTabsOwn,
            Capability::ActPage,
            Capability::AskUser,
        ]),
        profile_id,
        transport,
    }
}

pub fn permits(grant: &SessionGrant, capability: Capability) -> bool {
    grant.capabilities.contains(&capability)
}
pub fn is_read_only(grant: &SessionGrant) -> bool {
    grant.capabilities.is_disjoint(&mutating_capabilities())
}

pub fn mutating_capabilities() -> BTreeSet<Capability> {
    [
        Capability::ActTabsOwn,
        Capability::ActPage,
        Capability::AskUser,
        Capability::ActProfile,
        Capability::NavigateFile,
        Capability::ExecuteScript,
        Capability::UseSecret,
        Capability::UploadFile,
    ]
    .into_iter()
    .collect()
}

pub struct PolicyEngine;

impl PolicyEngine {
    pub fn capability_for_tool(tool: &str) -> Option<Capability> {
        TOOL_CAPABILITIES
            .iter()
            .find(|(name, _)| *name == tool)
            .map(|(_, cap)| *cap)
    }

    pub fn required_capability(request: &PolicyRequest) -> Option<Capability> {
        let mapped = Self::capability_for_tool(&request.tool)?;
        if request
            .target_url
            .as_deref()
            .and_then(|s| Url::parse(s).ok())
            .and_then(|u| u.scheme().eq_ignore_ascii_case("file").then_some(()))
            .is_some()
        {
            Some(Capability::NavigateFile)
        } else {
            Some(mapped)
        }
    }

    pub fn evaluate(request: &PolicyRequest, grant: &SessionGrant) -> PolicyDecision {
        if let Some(raw) = request.target_url.as_deref() {
            let parsed = Url::parse(raw).ok();
            let supported = parsed.as_ref().is_some_and(|url| {
                match url.scheme().to_ascii_lowercase().as_str() {
                    "https" | "http" => url.host().is_some(),
                    "file" | "data" => true,
                    "about" => raw.eq_ignore_ascii_case("about:blank"),
                    _ => false,
                }
            });
            if !supported {
                return PolicyDecision::Deny {
                    missing: Capability::ExecuteScript,
                    reason: "The agent surface cannot navigate to this URL scheme.".into(),
                };
            }
        }
        if let Some(required) = Self::required_capability(request) {
            if required != request.capability {
                return PolicyDecision::Deny { missing: required, reason: format!("{} requires '{}', but the request declared '{}'. A capability the caller chooses is not an authorization.", request.tool, cap_wire(required), cap_wire(request.capability)) };
            }
        }
        if !permits(grant, request.capability) {
            return PolicyDecision::Deny {
                missing: request.capability,
                reason: format!(
                    "{} needs '{}', which this session's grant does not hold.",
                    request.tool,
                    cap_wire(request.capability)
                ),
            };
        }
        if let Some(target) = &request.target_profile_id {
            if target != &grant.profile_id {
                return PolicyDecision::Deny { missing: Capability::ActProfile, reason: format!("{} targets profile {}, but this session is bound to {}. A session sees one profile and no other (`AGENT-SURFACE.md` §6), and 'act:profile' is the capability that governs profile authority rather than a key to another profile.", request.tool, target.raw_value, grant.profile_id.raw_value) };
            }
        }
        if matches!(
            request.capability,
            Capability::NavigateFile | Capability::ExecuteScript
        ) {
            return PolicyDecision::RequireConfirmation { reason: format!("{} uses '{}', which `AGENT-SURFACE.md` §12 keeps behind L3 no matter what the grant holds.", request.tool, cap_wire(request.capability)) };
        }
        PolicyDecision::Allow
    }
}

/// A deliberately small, versioned list of origins where an agent action is
/// never routine: banking, government identity and webmail. Matched by exact
/// host or registrable suffix, never by substring.
const SENSITIVE_HOSTS: &[(&str, &str)] = &[
    ("bankofamerica.com", "banking"),
    ("bmo.com", "banking"),
    ("chase.com", "banking"),
    ("citi.com", "banking"),
    ("desjardins.com", "banking"),
    ("rbc.com", "banking"),
    ("scotiabank.com", "banking"),
    ("tangerine.ca", "banking"),
    ("td.com", "banking"),
    ("wellsfargo.com", "banking"),
    ("canada.ca", "government identity"),
    ("gc.ca", "government identity"),
    ("gov.uk", "government identity"),
    ("id.me", "government identity"),
    ("irs.gov", "government identity"),
    ("login.gov", "government identity"),
    ("ssa.gov", "government identity"),
    ("mail.google.com", "webmail"),
    ("mail.proton.me", "webmail"),
    ("mail.yahoo.com", "webmail"),
    ("outlook.live.com", "webmail"),
    ("outlook.office.com", "webmail"),
    ("protonmail.com", "webmail"),
];

/// The origin a person would recognise, without path, query or credentials.
pub fn origin_of(raw: &str) -> Option<String> {
    let url = Url::parse(raw).ok()?;
    let host = url.host_str()?;
    let scheme = url.scheme();
    Some(match url.port() {
        Some(port) => format!("{scheme}://{host}:{port}"),
        None => format!("{scheme}://{host}"),
    })
}

/// `Some(category)` when the URL belongs to a sensitive site.
pub fn sensitive_category(raw: &str) -> Option<&'static str> {
    let url = Url::parse(raw).ok()?;
    let host = url.host_str()?.to_ascii_lowercase();
    SENSITIVE_HOSTS.iter().find_map(|(entry, category)| {
        (host == *entry || host.ends_with(&format!(".{entry}"))).then_some(*category)
    })
}

fn cap_wire(c: Capability) -> &'static str {
    match c {
        Capability::ReadSidebar => "read:sidebar",
        Capability::ReadPage => "read:page",
        Capability::ActTabsOwn => "act:tabs(own)",
        Capability::ActPage => "act:page",
        Capability::AskUser => "ask:user",
        Capability::ActProfile => "act:profile",
        Capability::NavigateFile => "navigate:file",
        Capability::ExecuteScript => "execute:javascript",
        Capability::UseSecret => "use:secret",
        Capability::UploadFile => "upload:file",
    }
}

// Source-derived table: every name in Swift PolicyEngine.toolCapabilities, including acting-only verbs.
const TOOL_CAPABILITIES: &[(&str, Capability)] = &[
    ("list_windows", Capability::ReadSidebar),
    ("list_spaces", Capability::ReadSidebar),
    ("list_tabs", Capability::ReadSidebar),
    ("get_tab", Capability::ReadSidebar),
    ("get_active_context", Capability::ReadSidebar),
    ("list_profiles", Capability::ReadSidebar),
    ("search_history", Capability::ReadSidebar),
    ("list_downloads", Capability::ReadSidebar),
    ("list_bookmarks", Capability::ReadSidebar),
    ("capabilities", Capability::ReadSidebar),
    ("get_journal", Capability::ReadSidebar),
    ("get_cooperation", Capability::ReadSidebar),
    ("list_work", Capability::ReadSidebar),
    ("submit_work", Capability::AskUser),
    ("send_feedback", Capability::AskUser),
    ("select_page_session", Capability::ActPage),
    ("get_person_turns", Capability::AskUser),
    ("answer_turn", Capability::AskUser),
    ("wait_for_navigation", Capability::ReadSidebar),
    ("wait_for_load_state", Capability::ReadSidebar),
    ("open_tab", Capability::ActTabsOwn),
    ("open_split", Capability::ActTabsOwn),
    ("navigate", Capability::ActTabsOwn),
    ("close_tab", Capability::ActTabsOwn),
    ("close_tabs", Capability::ActTabsOwn),
    ("close_split", Capability::ActTabsOwn),
    ("pin_tab", Capability::ActTabsOwn),
    ("move_tab", Capability::ActTabsOwn),
    ("reload", Capability::ActTabsOwn),
    ("stop", Capability::ActTabsOwn),
    ("go_back", Capability::ActTabsOwn),
    ("go_forward", Capability::ActTabsOwn),
    ("set_zoom", Capability::ActTabsOwn),
    ("set_pane_width", Capability::ActTabsOwn),
    ("cycle_pane_width", Capability::ActTabsOwn),
    ("restore_last_closed", Capability::ActTabsOwn),
    ("get_page_text", Capability::ReadPage),
    ("screenshot", Capability::ReadPage),
    ("get_distilled_dom", Capability::ReadPage),
    ("get_dom_outline", Capability::ReadPage),
    ("get_element_handles", Capability::ReadPage),
    ("get_field", Capability::ReadPage),
    ("read_table", Capability::ReadPage),
    ("grep_page", Capability::ReadPage),
    ("get_console", Capability::ReadPage),
    ("get_dialog", Capability::ReadPage),
    ("get_surfaces", Capability::ReadPage),
    ("handle_dialog", Capability::ActPage),
    ("cancel_surface", Capability::ActPage),
    ("select_option", Capability::ActPage),
    ("list_frames", Capability::ReadPage),
    ("wait_for_selector", Capability::ReadPage),
    ("wait_for_content_quiet", Capability::ReadPage),
    ("wait_for_rows", Capability::ReadPage),
    ("click", Capability::ActPage),
    ("type_text", Capability::ActPage),
    ("fill", Capability::ActPage),
    ("set_field", Capability::ActPage),
    ("check", Capability::ActPage),
    ("fill_secret", Capability::UseSecret),
    ("upload_file", Capability::UploadFile),
    ("press_key", Capability::ActPage),
    ("scroll", Capability::ActPage),
    ("scroll_into_view", Capability::ActPage),
    ("element_at_point", Capability::ReadPage),
    ("click_at", Capability::ActPage),
    ("ask_user", Capability::AskUser),
    ("request_permission", Capability::AskUser),
    ("report_activity", Capability::AskUser),
    ("run", Capability::ReadSidebar),
];

#[cfg(test)]
mod sensitive_tests {
    use super::{origin_of, sensitive_category};

    #[test]
    fn sensitive_sites_match_exact_hosts_and_subdomains_only() {
        assert_eq!(
            sensitive_category("https://bank.example/"),
            None,
            "unknown hosts are not gated"
        );
        assert_eq!(
            sensitive_category("https://www.chase.com/login"),
            Some("banking")
        );
        assert_eq!(
            sensitive_category("https://mail.google.com/mail/u/0"),
            Some("webmail")
        );
        assert_eq!(
            sensitive_category("https://notchase.com/"),
            None,
            "suffix matching must not accept a lookalike"
        );
        assert_eq!(
            sensitive_category("https://chase.com.evil.example/"),
            None,
            "the sensitive entry must be the suffix boundary"
        );
    }

    #[test]
    fn origin_drops_path_query_and_keeps_an_explicit_port() {
        assert_eq!(
            origin_of("https://www.chase.com/login?x=1#frag").as_deref(),
            Some("https://www.chase.com")
        );
        assert_eq!(
            origin_of("http://127.0.0.1:8741/fixture").as_deref(),
            Some("http://127.0.0.1:8741")
        );
        assert_eq!(origin_of("not a url"), None);
    }
}
