import Foundation

/// The MCP revisions this build can speak, and the one rule for choosing between them.
///
/// `MCPServer` used to report a single constant, documented as "reported rather than negotiated" on
/// the reasoning that a server with one revision has nothing to negotiate. The reasoning was sound
/// and the premise stopped holding: `tools/list` has carried fields since 2025-03 that a client
/// pinned to the old revision will never look for, so the constant quietly withheld the catalogue's
/// own metadata from every caller.
///
/// Negotiation does not weaken the honesty the constant was protecting. A protocol *revision* is a
/// compatibility claim, not a feature claim — features are what `capabilities` advertises, and that
/// object still names only what is implemented (`tools`, and nothing else). A revision here means
/// "this build speaks this revision's shapes and will ignore fields it does not use", which is what
/// every implementation of a dated protocol means by it.
///
/// ISO-8601 dates sort lexicographically, so "newer" needs no calendar and no parsing.
public enum MCPProtocolRevision: String, CaseIterable, Sendable {
    case november2025 = "2025-11-25"
    case june2025 = "2025-06-18"
    case march2025 = "2025-03-26"
    case november2024 = "2024-11-05"

    /// Newest first, which is also the order ``negotiate(requested:)`` searches.
    public static let ordered: [Self] = [.november2025, .june2025, .march2025, .november2024]

    public static var newest: Self { ordered[0] }
    public static var floor: Self { ordered[ordered.count - 1] }

    /// The revision to answer a client with.
    ///
    /// Three cases, and the middle one is the whole point:
    ///
    /// - A revision we name: echo it.
    /// - A revision we do not name but which is newer than one we do: the newest we speak that is
    ///   not newer than the request. A 2026 client therefore gets `2025-11-25` rather than being
    ///   told this build is two years old.
    /// - A request older than the floor, or no request at all: the floor. A missing version is not a
    ///   modern client; it is a client that told us nothing, and the honest answer to that is the
    ///   least we can promise to keep.
    public static func negotiate(requested: String?) -> Self {
        guard let requested, !requested.isEmpty else { return floor }
        if let exact = Self(rawValue: requested) { return exact }
        // Anything that is not a dated revision is not a claim about what the client understands.
        // Comparing "latest" or "v2" lexicographically would silently read as newer than a date,
        // which is exactly the guess this function exists to avoid.
        guard isDated(requested) else { return floor }
        return ordered.first { $0.rawValue <= requested } ?? floor
    }

    /// `YYYY-MM-DD`, exactly. No parsing: the comparison above is lexicographic, which is only sound
    /// for a fixed-width date.
    private static func isDated(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2 else {
            return false
        }
        return parts.allSatisfy { $0.allSatisfy(\.isNumber) }
    }

    /// Tool `title` — the display name a host shows a person in an approval prompt — arrived in
    /// 2025-06. Before that a client had only the machine name.
    var advertisesToolTitle: Bool {
        self == .november2025 || self == .june2025
    }

    /// Tool `annotations` arrived in 2025-03 and are the reason a client pinned to 2024-11-05 cannot
    /// tell a read from a close.
    var advertisesToolAnnotations: Bool {
        self != .november2024
    }

    /// Structured tool output — `outputSchema` plus a matching `structuredContent` — arrived in
    /// 2025-06-18. Declaring the schema without emitting the content would be a promise the result
    /// breaks, so both are gated by this one property.
    var advertisesToolOutputSchema: Bool {
        self == .november2025 || self == .june2025
    }
}
