//! Checked Swift descriptor surface plus the Rust desktop-only bookmark extension.

use crab_protocol::tool::ToolDescriptor;
use serde::Deserialize;
use serde_json::Map;

#[derive(Deserialize)]
struct CatalogFixture {
    count: usize,
    tools: Vec<ToolDescriptor>,
}

static CATALOG: OnceLock<Vec<ToolDescriptor>> = OnceLock::new();

fn all() -> &'static [ToolDescriptor] {
    CATALOG.get_or_init(|| {
        let fixture: CatalogFixture =
            serde_json::from_str(include_str!("../tests/fixtures/catalog.json"))
                .expect("checked ToolCatalog fixture parses");
        assert_eq!(
            fixture.count,
            fixture.tools.len(),
            "ToolCatalog fixture count"
        );
        assert_eq!(fixture.count, 70, "ToolCatalog all-tool contract");
        fixture.tools
    })
}

/// The source-ordered catalog, including tools not implemented by every backend.
pub fn descriptors() -> Vec<ToolDescriptor> {
    all().to_vec()
}

/// One exact descriptor by canonical tool name.
pub fn descriptor(name: &str) -> Option<ToolDescriptor> {
    all().iter().find(|tool| tool.name == name).cloned()
}

/// Validate the subset of descriptors currently dispatched by the Rust read service.
pub fn validate_read(
    name: &str,
    arguments: &Map<String, serde_json::Value>,
) -> Result<(), crate::reads::ReadError> {
    crate::reads::validate_arguments(name, arguments)
}

// --- What each backend implements -------------------------------------------
//
// One list, read by every backend, so a tool cannot exist on one transport and
// be missing from another by accident. The CEF path is the product path: it
// advertises the journey reads, every interaction verb, and the tools that used
// to need CDP (`wait_for_selector`, `wait_for_content_quiet`, `click_at`,
// `close_tab`, `upload_file`). There is no CDP-only list left.
//
// `crab-headless` is the CI adapter on a different engine. It implements the
// same browser verbs and has no shell stores, so its list is the CEF list minus
// `SHELL_STORE_TOOLS`; a test below keeps that subset honest.

use std::sync::OnceLock;

/// Reads and navigation a journey may use before any page action is granted.
pub const JOURNEY_TOOLS: &[&str] = &[
    "list_windows",
    "list_spaces",
    "list_tabs",
    "get_tab",
    "get_active_context",
    "list_profiles",
    "search_history",
    "list_downloads",
    "list_bookmarks",
    "open_tab",
    "navigate",
    "wait_for_navigation",
    "get_page_text",
    "get_dom_outline",
    "get_console",
    "list_frames",
];

/// The journey list plus every page action the interaction grant admits.
pub const INTERACTION_TOOLS: &[&str] = &[
    "list_windows",
    "list_spaces",
    "list_tabs",
    "get_tab",
    "get_active_context",
    "list_profiles",
    "search_history",
    "list_downloads",
    "list_bookmarks",
    "open_tab",
    "navigate",
    "wait_for_navigation",
    "get_page_text",
    "get_dom_outline",
    "get_console",
    "list_frames",
    "get_element_handles",
    "click",
    "fill",
    "scroll",
    "scroll_into_view",
    "screenshot",
    "select_option",
    "press_key",
];

/// Tools the windowless agent path carries that the journey list leaves out.
///
/// Every connection-owned agent tab is windowless (R10 OSR-8a), so these are
/// always advertised; there is no windowed agent list any more.
pub const OSR_ONLY_TOOLS: &[&str] = &[
    "wait_for_selector",
    "wait_for_content_quiet",
    "click_at",
    "close_tab",
    "upload_file",
];

/// Tools the shell's own document answers. A bare engine has no bookmarks or
/// history store, so these are the only names the headless adapter omits.
pub const SHELL_STORE_TOOLS: &[&str] = &["search_history", "list_bookmarks"];

/// The tools a desktop journey may call: the journey reads plus the tab it may
/// close, which needs only `act:tabs(own)`.
pub fn cef_journey_tools() -> &'static [&'static str] {
    static LIST: OnceLock<Vec<&'static str>> = OnceLock::new();
    LIST.get_or_init(|| {
        JOURNEY_TOOLS
            .iter()
            .copied()
            .chain(std::iter::once("close_tab"))
            .collect()
    })
}

/// Every tool the desktop CEF backend implements.
pub fn cef_tools() -> &'static [&'static str] {
    static LIST: OnceLock<Vec<&'static str>> = OnceLock::new();
    LIST.get_or_init(|| {
        INTERACTION_TOOLS
            .iter()
            .copied()
            .chain(OSR_ONLY_TOOLS.iter().copied())
            .collect()
    })
}

/// Every tool the headless engine implements: the CEF list without the shell's
/// own stores.
pub fn headless_tools() -> &'static [&'static str] {
    static LIST: OnceLock<Vec<&'static str>> = OnceLock::new();
    LIST.get_or_init(|| {
        cef_tools()
            .iter()
            .copied()
            .filter(|tool| !SHELL_STORE_TOOLS.contains(tool))
            .collect()
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_headless_list_is_a_subset_of_the_cef_list() {
        let cef = cef_tools();
        for tool in headless_tools() {
            assert!(
                cef.contains(tool),
                "{tool} is implemented headlessly but not by CEF"
            );
        }
        assert_eq!(cef.len(), headless_tools().len() + SHELL_STORE_TOOLS.len());
    }

    #[test]
    fn every_advertised_tool_exists_in_the_catalog() {
        for tool in cef_tools().iter().chain(headless_tools()) {
            assert!(
                descriptor(tool).is_some(),
                "{tool} is advertised but not in the checked catalogue"
            );
        }
    }

    #[test]
    fn the_tools_that_needed_cdp_are_on_the_cef_path() {
        // The five that used to be CDP-only (rune-cef-osr §5.2) are now OSR
        // tools; nothing is left that only one transport can run.
        for tool in [
            "click_at",
            "wait_for_selector",
            "wait_for_content_quiet",
            "upload_file",
            "close_tab",
        ] {
            assert!(
                cef_tools().contains(&tool),
                "{tool} must be on the CEF path"
            );
            assert!(
                headless_tools().contains(&tool),
                "{tool} must be on the headless path"
            );
        }
    }

    #[test]
    fn the_journey_list_is_the_reads_plus_close_tab() {
        assert_eq!(
            cef_journey_tools().len(),
            JOURNEY_TOOLS.len() + 1,
            "only close_tab is added"
        );
        assert!(cef_journey_tools().contains(&"close_tab"));
        for tool in JOURNEY_TOOLS {
            assert!(cef_tools().contains(tool), "{tool} must also be a CEF tool");
        }
    }

    #[test]
    fn the_interaction_list_extends_the_journey_list() {
        assert!(INTERACTION_TOOLS.starts_with(JOURNEY_TOOLS));
        assert_eq!(INTERACTION_TOOLS.len(), JOURNEY_TOOLS.len() + 8);
    }
}
