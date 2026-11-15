# State fixture provenance

`workspace-v7.json` is a sanitized, source-derived shape, not a personal-state
file or live capture. Its envelope and topology follow `WorkspaceStore.swift`,
`Workspace.swift`, `Window.swift`, `Space.swift`, `SidebarItem.swift`, and
`SidebarItemCoding.swift`. The stable IDs and representative three sidebar tiers
are based on `WorkspaceTests.makeWorkspace`; pane fields and `customWidth`-era
layout keys follow `ContentPane` and the v7 schema notes in `WorkspaceSchema`.

Unknown extension values are deliberate preservation sentinels at modeled and
unported boundaries. They are fixtures for checking the flatten/opaque-value
behavior, not claims that the current Swift app emits those future keys. Profiles,
work items, archive entries, folders, nested pane layouts, and nested item payloads
remain opaque JSON until their Rust models are implemented.

`workspace-v7-swift-encoded.json` is an oracle emitted with the actual
`BaseKit` Swift `JSONEncoder` and v7 model sources by the parent task in a
temporary fixture-generation directory. Its random UUIDs were replaced with a
deterministic fixture prefix and numeric timestamps with `0`; Codable field
presence, value shapes, enum encodings, and defaults were left as emitted.
This is a sanitized generated oracle, not a live capture. The Rust contract
test compares its decoded/re-encoded JSON value with the original oracle so
omitted fields, `rawValue` identifier wrappers, and nested Swift encodings
remain visible as compatibility requirements.
