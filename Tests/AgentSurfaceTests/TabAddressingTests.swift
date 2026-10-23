import BaseKit
import XCTest

@testable import AgentSurface

/// Which id addresses a tab, and why it is not obvious.
///
/// A tab has two ids in this codebase and they are not interchangeable:
///
///   * `si_…` — the model's `SidebarItemID`. **Durable.** It exists from the moment a tab appears,
///     survives relaunch, and is what `workspace.json` persists.
///   * `tb_…` — the live engine handle, `EngineTabID`. **Ephemeral.** Minted when a browser is
///     created, and *absent for a restored tab that has not been loaded*.
///
/// So a `get_tab` that accepted only `tb_` would be unable to address exactly the tabs an agent most
/// wants to inspect — the ones sitting in the sidebar with no browser behind them yet — because such
/// a tab has no `tb_` to pass. These tests pin that both are accepted, and that `si_` is the one a
/// caller should keep.
///
/// (`AGENT-SURFACE.md` §3 lists `tab_id tb_…` from before the model settled on `SidebarItem`. The
/// doc is what is out of date there, not the code.)
final class TabAddressingTests: XCTestCase {

    // MARK: Both spellings are accepted

    func testGetTabAcceptsTheDurableModelID() {
        let result = ToolCatalog.validate("get_tab", arguments: ["tab_id": "si_0a1b2c3d"])
        XCTAssertEqual(result, .success(["tab_id": "si_0a1b2c3d"]))
    }

    func testGetTabStillAcceptsTheLiveEngineHandle() {
        let result = ToolCatalog.validate("get_tab", arguments: ["tab_id": "tb_42"])
        XCTAssertEqual(result, .success(["tab_id": "tb_42"]))
    }

    func testGetTabTrimsSurroundingWhitespace() {
        let result = ToolCatalog.validate("get_tab", arguments: ["tab_id": "  si_0a1b2c3d  "])
        XCTAssertEqual(result, .success(["tab_id": "si_0a1b2c3d"]))
    }

    // MARK: And the wrong ones are still refused

    /// A space id passed to a tab tool is the mistake that actually happens, and the caller needs to
    /// hear which one they made rather than being told the tab does not exist.
    func testGetTabStillRefusesASpaceID() {
        guard case .failure(let error) = ToolCatalog.validate("get_tab", arguments: ["tab_id": "sp_abc"]) else {
            return XCTFail("a space id must not be accepted as a tab id")
        }
        XCTAssertEqual(error, .notAnID("tab_id", "sp_abc"))
    }

    func testGetTabStillRefusesAWindowIDAndAProfileID() {
        for wrong in ["ws_abc", "pf_abc"] {
            guard case .failure = ToolCatalog.validate("get_tab", arguments: ["tab_id": wrong]) else {
                return XCTFail("\(wrong) must not be accepted as a tab id")
            }
        }
    }

    /// A prefix with nothing after it names nothing. Accepting it would produce a lookup that can
    /// only fail later, further from the mistake.
    func testBarePrefixesAreNotIdentifiers() {
        for bare in ["si_", "tb_"] {
            guard case .failure = ToolCatalog.validate("get_tab", arguments: ["tab_id": bare]) else {
                return XCTFail("\(bare) is a prefix, not an identifier")
            }
        }
    }

    /// A missing id is `missing`, not `notAnID` — the two call for different fixes at the caller.
    func testMissingIDIsReportedAsMissing() {
        guard case .failure(let error) = ToolCatalog.validate("get_tab", arguments: [:]) else {
            return XCTFail("get_tab without tab_id must fail")
        }
        XCTAssertEqual(error, .missing("tab_id"))
    }

    /// Whitespace-only is absent, not a malformed id.
    func testWhitespaceOnlyIDIsMissing() {
        guard case .failure(let error) = ToolCatalog.validate("get_tab", arguments: ["tab_id": "   "]) else {
            return XCTFail("a blank tab_id must fail")
        }
        XCTAssertEqual(error, .missing("tab_id"))
    }

    // MARK: The advertised schema must not contradict the validator

    /// `tools/list` tells a client what to send. If it said `tb_*` while the validator wanted `si_*`,
    /// a client would follow the schema and be rejected — the failure mode of a lying contract.
    func testSchemaMentionsTheDurableSpelling() throws {
        let descriptor = try XCTUnwrap(ToolCatalog.readOnly.first { $0.name == "get_tab" })
        XCTAssertTrue(descriptor.inputSchema.contains("si_"),
                      "the schema must name the id a caller should actually use")
        XCTAssertTrue(descriptor.inputSchema.contains("tb_"),
                      "…and must not hide the handle, which is still accepted")
    }

    /// `list_tabs` is how a caller discovers ids, and its entries carry titles and URLs — both
    /// page-authored. So the descriptor must say so, or an agent would treat a page-written title as
    /// something it can act on.
    func testListTabsIsMarkedAsCarryingPageContent() throws {
        let descriptor = try XCTUnwrap(ToolCatalog.readOnly.first { $0.name == "list_tabs" })
        XCTAssertTrue(descriptor.returnsPageContent,
                      "tab titles and URLs are page-authored, so this payload is untrusted")
    }
}
