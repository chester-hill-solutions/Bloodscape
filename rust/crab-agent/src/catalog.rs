//! Checked descriptor surface mirrored from Swift `ToolCatalog.all`.

use crab_protocol::tool::ToolDescriptor;
use serde::Deserialize;
use serde_json::Map;
use std::sync::OnceLock;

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
        assert_eq!(fixture.count, 69, "ToolCatalog all-tool contract");
        fixture.tools
    })
}

/// The complete source-ordered Swift catalogue, including tools not implemented by this backend.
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
