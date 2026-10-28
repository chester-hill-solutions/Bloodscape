import XCTest

@testable import BaseKit

/// The cheat-sheet's whole promise is that it cannot lie: it is generated from the catalogue, so it
/// lists every key a person can press and no key they cannot. These tests prove both halves by
/// name rather than trusting the generator to have been written correctly.
final class ShortcutSheetTests: XCTestCase {

    /// Nothing advertised by a command may be missing from the sheet — a silently omitted binding is
    /// a key the person never learns exists.
    func testEveryShortcutBearingImplementedCommandAppearsInTheSheet() {
        let sheet = CommandCatalog.shortcutSheet
        let present = Set(sheet.rows.map(\.commandID))

        let expected = CommandCatalog.all
            .filter { $0.shortcut != nil && !CommandCatalog.isUnimplemented($0.id) }
            .map(\.id)

        for id in expected {
            XCTAssertTrue(present.contains(id), "\(id) claims a shortcut but the sheet omits it")
        }
        XCTAssertEqual(present, Set(expected), """
            the sheet and the shortcut-bearing implemented commands must be the same set, or the \
            sheet answers a different question from the one the menu bar does
            """)
    }

    /// The anti-lie rule, and the reason the builder takes the unimplemented set as an argument: a
    /// command that claims a key but does nothing must be excluded **even though it bears a
    /// shortcut**. Asserted against a synthetic catalogue because the real one has no such command
    /// today — an invariant that only holds by luck of the data is not one a test can prove.
    func testTheSheetOmitsACommandStillDeclaredUnimplementedEvenWhenItBearsAShortcut() {
        let dead = Command(
            id: CommandID("cmd.notBuilt"),
            title: "Not Built",
            category: .application,
            symbol: "xmark",
            shortcut: KeyChord("j", .command)
        )
        let live = Command(
            id: CommandID("cmd.built"),
            title: "Built",
            category: .application,
            symbol: "checkmark",
            shortcut: KeyChord("b", .command)
        )

        // The dead command is first, and excluded by name: unimplemented must win over a shortcut
        // however the catalogue is ordered.
        let sheet = ShortcutSheet(commands: [dead, live], excluding: [dead.id])

        XCTAssertEqual(sheet.rows.map(\.commandID), [live.id], """
            a cheat-sheet that lists a key for a command that does nothing is the lie this branch \
            deleted
            """)
    }

    /// A command with no key has nothing to say about keys, so it may not occupy a row.
    func testTheSheetHasNoRowForACommandWithNoShortcut() {
        let sheet = CommandCatalog.shortcutSheet
        let present = Set(sheet.rows.map(\.commandID))

        // Both are real, enabled commands that deliberately claim no key — mute has no convention,
        // and the history overlay is addressed from the menu and the palette.
        for id in [CommandID("cmd.muteTab"), CommandID("cmd.viewHistory")] {
            XCTAssertNil(CommandCatalog.all.first { $0.id == id }?.shortcut,
                         "\(id) was expected to claim no key")
            XCTAssertFalse(present.contains(id), "\(id) claims no key, so it must not take a row")
        }

        // And structurally, so a *new* keyless command cannot slip in either.
        let withShortcuts = Set(CommandCatalog.all.filter { $0.shortcut != nil }.map(\.id))
        XCTAssertTrue(present.isSubset(of: withShortcuts),
                      "every row must correspond to a command that actually has a shortcut")
    }

    /// The order is deterministic and follows the catalogue, so the sheet reads like the menus and
    /// does not reshuffle between derivations.
    func testGroupsFollowTheCatalogueOrderAndAreStable() {
        let sheet = CommandCatalog.shortcutSheet

        XCTAssertEqual(sheet.groups.map(\.category),
                       [.application, .file, .edit, .page, .tab, .space, .agent],
                       "groups must appear in the catalogue's own order, not a dictionary's")
        XCTAssertEqual(sheet.groups.map(\.category.menuOrder),
                       sheet.groups.map(\.category.menuOrder).sorted(),
                       "the sheet's group order must also be menu order")

        for group in sheet.groups {
            let catalogueOrder = CommandCatalog.all
                .filter {
                    $0.category == group.category
                        && $0.shortcut != nil
                        && !CommandCatalog.isUnimplemented($0.id)
                }
                .map(\.id)
            XCTAssertEqual(group.rows.map(\.commandID), catalogueOrder,
                           "\(group.category) rows drifted from catalogue order")
        }

        // Derived twice, byte-for-byte the same: nothing about the shape may depend on run order.
        XCTAssertEqual(CommandCatalog.shortcutSheet, sheet)
    }

    /// A row quotes the command's own strings rather than reformatting them, so the sheet cannot
    /// disagree with the menu bar about *which* key a command has.
    func testEveryRowQuotesTheCommandsOwnShortcutString() {
        for row in CommandCatalog.shortcutSheet.rows {
            let command = CommandCatalog.all.first { $0.id == row.commandID }
            XCTAssertEqual(row.shortcut, command?.shortcut?.displayString)
            XCTAssertEqual(row.title, command?.title)
            XCTAssertEqual(row.summary, command?.summary ?? "")
        }
    }
}
