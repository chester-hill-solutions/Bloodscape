import Foundation

/// Explicit wire format for ``SidebarItemContent``.
///
/// Swift's *synthesised* `Codable` for an enum with associated values encodes as
/// `{ "tab": { "_0": { … } } }` — the `_0` is a compiler implementation detail leaking into the
/// on-disk format. That is a real liability for us, because this format:
///
///   * **persists** and will be migrated (`WorkspaceSchema` is already at v4), and
///   * will be **read by tooling**, including the agent surface, where a hand-inspectable shape
///     matters.
///
/// Coupling the file format to Swift's synthesis means a compiler change (or a non-Swift reader)
/// can break stored data. So the shape is declared here instead:
///
/// ```json
/// { "kind": "tab", "value": { "url": "https://example.com", "isAudible": false } }
/// ```
///
/// The `kind` discriminator is explicit and greppable, and `SidebarItemKind` is already the
/// stable string form used elsewhere (persistence, agent surface).
extension SidebarItemContent: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind
        case value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(SidebarItemKind.self, forKey: .kind)
        switch kind {
        case .tab:
            self = .tab(try container.decode(TabContent.self, forKey: .value))
        case .easel:
            self = .easel(try container.decode(EaselContent.self, forKey: .value))
        case .document:
            self = .document(try container.decode(DocumentContent.self, forKey: .value))
        case .sharedObject:
            self = .sharedObject(try container.decode(SharedObjectContent.self, forKey: .value))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        switch self {
        case .tab(let content): try container.encode(content, forKey: .value)
        case .easel(let content): try container.encode(content, forKey: .value)
        case .document(let content): try container.encode(content, forKey: .value)
        case .sharedObject(let content): try container.encode(content, forKey: .value)
        }
    }
}
