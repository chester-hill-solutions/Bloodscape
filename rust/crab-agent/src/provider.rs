//! Main-thread provider boundary. CEF and the workspace never enter transport workers.
use crate::reads::{self, ReadContext};
use crab_protocol::{grant::SessionGrant, tool::ToolResult};
use serde_json::{Map, Value};
use std::collections::BTreeSet;

#[derive(Clone, Debug)]
pub struct ProviderCall {
    pub session_id: String,
    pub grant: SessionGrant,
    pub call_id: String,
    pub tool: String,
    pub arguments: Map<String, Value>,
}

#[derive(Clone, Debug)]
pub struct ProviderError {
    pub code: String,
    pub message: String,
    pub retryable: bool,
    pub target: Option<String>,
}
impl ProviderError {
    pub fn new(code: impl Into<String>, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
            retryable: false,
            target: None,
        }
    }
}
pub type ProviderResult = Result<ToolResult, ProviderError>;
pub enum ProviderStart {
    Complete(ProviderResult),
    Pending(u64),
}

/// What the browser knows about an action the person must approve before it runs.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ApprovalSubject {
    /// `scheme://host[:port]`; `None` for a request that is not tied to one origin.
    pub origin: Option<String>,
    pub title: Option<String>,
    /// One sentence naming why this call is gated.
    pub reason: String,
}

impl ApprovalSubject {
    pub fn new(reason: impl Into<String>) -> Self {
        Self {
            origin: None,
            title: None,
            reason: reason.into(),
        }
    }
}

/// Implementations validate current profile/ownership before effects and again after async reads.
/// Pending IDs are provider-local; cancellation must make late results unusable.
pub trait BrowserProvider {
    /// A stop can arrive while a synchronous browser call is pumping events.
    /// Do not publish its result or start another operation after that point.
    fn stop_requested(&self) -> bool {
        false
    }
    fn implemented_tools(&self) -> &[&str];
    fn known_ids(&self) -> BTreeSet<String>;
    fn begin(&mut self, call: &ProviderCall) -> ProviderStart;
    fn poll(&mut self, call: &ProviderCall, ticket: u64) -> Option<ProviderResult>;
    fn cancel(&mut self, ticket: u64);
    fn disconnected(&mut self, session_id: &str);
    /// A subject when this exact call must be approved in the browser first.
    /// The default is "no approval"; only providers that can resolve the
    /// target's origin override it.
    fn approval_subject(&self, _call: &ProviderCall) -> Option<ApprovalSubject> {
        None
    }
}

pub(crate) struct SnapshotProvider<'a, 'b> {
    pub context: &'a ReadContext<'b>,
}
impl BrowserProvider for SnapshotProvider<'_, '_> {
    fn implemented_tools(&self) -> &[&str] {
        reads::IMPLEMENTED_TOOLS
    }
    fn known_ids(&self) -> BTreeSet<String> {
        let mut known = BTreeSet::new();
        for observed in self.context.live.values() {
            if let Some(id) = &observed.engine_tab_id {
                known.insert(id.clone());
            }
        }
        for window in &self.context.document.workspace().windows {
            known.insert(window.id.as_str().into());
            for space in &window.spaces {
                known.insert(space.id.as_str().into());
                known.insert(space.profile_id.as_str().into());
                for item in space
                    .top_apps
                    .iter()
                    .chain(&space.pinned)
                    .chain(&space.unpinned)
                {
                    known.insert(item.id.as_str().into());
                }
            }
        }
        known
    }
    fn begin(&mut self, call: &ProviderCall) -> ProviderStart {
        ProviderStart::Complete(
            reads::read(&call.tool, &call.arguments, &call.grant, self.context)
                .map_err(|e| ProviderError::new(e.code(), e.to_string())),
        )
    }
    fn poll(&mut self, _: &ProviderCall, _: u64) -> Option<ProviderResult> {
        None
    }
    fn cancel(&mut self, _: u64) {}
    fn disconnected(&mut self, _: &str) {}
}
