import XCTest

@testable import AgentSurface

/// Tool names are published API. A client hard-codes them, and a rename that simply deletes the old
/// name fails on the other side as "tool not found" — which reads as a transport fault, not a
/// breaking change. The manifest is the set of names clients may already depend on; a name may leave
/// the catalogue only by becoming an alias with a removal date.
final class ToolNameContractTests: XCTestCase {

    private func publishedNames() throws -> Set<String> {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/tool-name-contract.txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        return Set(
            text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        )
    }

    /// The lint's main rule. A name that was published and is neither in the catalogue nor an alias
    /// is a silent breaking change.
    func testAPublishedNameCannotDisappearWithoutAnAlias() throws {
        let published = try publishedNames()
        let current = Set(ToolCatalog.all.map(\.name))
        let aliased = Set(ToolCatalog.aliases.keys)
        XCTAssertEqual(
            published.subtracting(current).subtracting(aliased), [],
            "a published tool name disappeared without an alias; add one to ToolCatalog.aliases with a canonical target, a removal date and a reason"
        )
    }

    /// The other direction: a new tool must be recorded now, or a later rename of it would not be
    /// caught because it was never on the published list.
    func testTheManifestRecordsEveryCurrentName() throws {
        let published = try publishedNames()
        let current = Set(ToolCatalog.all.map(\.name))
        XCTAssertEqual(
            current.subtracting(published), [],
            "a new tool is not in Fixtures/tool-name-contract.txt; add it so a later rename has to keep it"
        )
    }

    /// An alias must point at a current tool, be marked deprecated, and still be inside its stated
    /// life. Empty today; the rules are here so the first rename cannot invent weaker ones.
    func testEveryAliasIsCurrentAndInDate() throws {
        let current = Set(ToolCatalog.all.map(\.name))
        for (alias, entry) in ToolCatalog.aliases {
            XCTAssertTrue(current.contains(entry.canonical),
                          "\(alias) aliases '\\(entry.canonical)', which is not a current tool")
            XCTAssertGreaterThan(entry.removeAfter, Date(),
                                 "\(alias) is past its removal date; remove it from the alias table")
            let descriptor = ToolCatalog.descriptors.first { $0.name == alias }
            XCTAssertNotNil(descriptor, "\(alias) is not advertised")
            XCTAssertTrue(descriptor?.summary.hasPrefix("Deprecated alias of") == true,
                          "\(alias) is advertised without saying it is deprecated")
        }
    }

    /// The builder is proven without shipping a rename: an alias keeps the canonical schema, names
    /// its target, and carries the reason and the removal date in the description.
    func testTheAliasDescriptorIsMarkedDeprecatedAndKeepsTheSchema() {
        let canonical = ToolDescriptor(
            name: "new_name", title: "New name", summary: "Does the thing.",
            inputSchema: #"{"type":"object"}"#, returnsPageContent: false
        )
        let entry = ToolCatalog.ToolAlias(
            canonical: "new_name",
            removeAfter: Date(timeIntervalSince1970: 4_102_444_800),
            reason: "renamed for clarity"
        )
        let alias = ToolCatalog.aliasDescriptor("old_name", canonical: canonical, entry: entry)
        XCTAssertEqual(alias.name, "old_name")
        XCTAssertEqual(alias.inputSchema, canonical.inputSchema, "an alias must accept the same arguments")
        XCTAssertTrue(alias.summary.hasPrefix("Deprecated alias of new_name"))
        XCTAssertTrue(alias.summary.contains("renamed for clarity"))
        XCTAssertTrue(alias.summary.contains("Removed after"))
    }
}
