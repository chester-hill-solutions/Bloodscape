//! Codable-compatible tool result and descriptor wire values from Swift's
//! `ToolCatalog.swift`, `BrowserSnapshot.swift`, and `InjectionSignal.swift`.

use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum ToolProvenance {
    AppState,
    PageContent,
    AgentAuthored,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct ToolResult {
    pub tool: String,
    pub provenance: ToolProvenance,
    pub data: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub note: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub call_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub outcome: Option<ToolCallOutcome>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub change: Option<PageChange>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub injection_signal: Option<InjectionSignal>,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct ToolDescriptor {
    pub name: String,
    pub title: String,
    pub summary: String,
    #[serde(rename = "inputSchema")]
    pub input_schema: String,
    #[serde(rename = "returnsPageContent")]
    pub returns_page_content: bool,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct ToolCallOutcome {
    pub delivered: bool,
    pub changed: bool,
    pub verified: Verification,
    pub evidence: String,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Verification {
    None,
    Dom,
    Server,
    Navigation,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct PageChange {
    pub url_changed: bool,
    pub title_changed: bool,
    pub document_changed: bool,
    pub added: Vec<PageChangeEntry>,
    pub removed: Vec<PageChangeEntry>,
    pub counts: PageChangeCounts,
    pub truncated: bool,
    pub settled_ms: i64,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct PageChangeEntry {
    pub role: String,
    pub name: String,
    pub handle: String,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct PageChangeCounts {
    pub added: i64,
    pub removed: i64,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct InjectionSignal {
    pub level: String,
    pub pattern_ids: Vec<String>,
}
