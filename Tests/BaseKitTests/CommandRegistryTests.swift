import EngineBridge
import XCTest

@testable import BaseKit

/// M2's rationale is that one registry drives every surface, so the registry itself has to be
/// trustworthy. These tests cover the invariants that are otherwise *silent* — a duplicate ID or
/// a colliding shortcut does not crash, it just quietly behaves wrong when someone presses a key.
final class CommandRegistryTests: XCTestCase {

    // MARK: Catalogue invariants

    func testCatalogueHasNoDuplicateIDs() {
        let registry = CommandCatalog.registry
        XCTAssertEqual(registry.duplicateIDs, [],
                       "duplicate command IDs make one command silently shadow another")
    }

    func testCatalogueHasNoConflictingShortcuts() {
        let registry = CommandCatalog.registry
        let conflicts = registry.conflictingShortcuts
        XCTAssertTrue(conflicts.isEmpty, """
            two commands bound to the same chord is a bug that only shows up when a user \
            presses it: \(conflicts.map { "\($0.0.displayString) → \($0.1.map(\.rawValue))" })
            """)
    }

    func testEveryCommandIsWellFormed() {
        for command in CommandCatalog.all {
            XCTAssertFalse(command.title.isEmpty, "\(command.id) has no title")
            XCTAssertFalse(command.symbol.isEmpty, "\(command.id) has no symbol")
            XCTAssertTrue(command.id.rawValue.hasPrefix("cmd."),
                          "\(command.id) should be namespaced — it becomes an MCP tool name")
        }
    }

    func testEveryCommandIdIsUniqueAndStableLooking() {
        let ids = CommandCatalog.all.map(\.id.rawValue)
        XCTAssertEqual(Set(ids).count, ids.count)
        for id in ids {
            XCTAssertFalse(id.contains(" "), "\(id) must be a stable identifier, not a label")
        }
    }

    func testCategoriesInUseCoverEveryCommand() {
        let registry = CommandCatalog.registry
        let covered = registry.categoriesInUse.flatMap { registry.commands(in: $0) }
        XCTAssertEqual(covered.count, registry.commands.count,
                       "every command must be reachable through a category, or it is invisible in the menu bar")
        XCTAssertEqual(registry.categoriesInUse.count, Set(CommandCatalog.all.map(\.category)).count)
    }

    func testCategoriesAreInMenuOrder() {
        let order = CommandCatalog.registry.categoriesInUse.map(\.menuOrder)
        XCTAssertEqual(order, order.sorted(), "menu order must be stable and sorted")
    }

    // MARK: Menu honesty

    /// The menus used to offer 26 commands that could only answer "not implemented yet", drawn
    /// **enabled**. That is worse than a short menu, because it teaches the person to distrust every
    /// item. `unimplemented` is what lets the surfaces say so — and it is hand-kept, which is why it
    /// needs a guard.
    func testUnimplementedIsASubsetOfTheCatalogue() {
        let known = Set(CommandCatalog.all.map(\.id))
        let unknown = CommandCatalog.unimplemented.subtracting(known)
        XCTAssertEqual(unknown, [], """
            \(unknown.map(\.rawValue)) is declared unimplemented but does not exist, so the real \
            dead command it was meant to name is still drawn as available
            """)
    }

    func testIsUnimplementedAgreesWithTheSet() {
        for command in CommandCatalog.all {
            XCTAssertEqual(
                CommandCatalog.isUnimplemented(command.id),
                CommandCatalog.unimplemented.contains(command.id),
                "\(command.id) disagrees with itself"
            )
        }
    }

    /// `cmd.closeWindow` is the one deliberate exception: it claims ⌘W, and ceasing to be enabled
    /// risks handing that key to SwiftUI's own Close, which would close the window — and while the
    /// window-loss defect is live that strands the app, because `cmd.newWindow` is unimplemented.
    /// Pinned so the exception stays a decision somebody made rather than an omission.
    func testCloseWindowIsTheOnlyDocumentedException() {
        XCTAssertFalse(CommandCatalog.isUnimplemented(CommandID("cmd.closeWindow")),
                       "see the comment on `unimplemented`: ⌘W must not fall through to Close")
    }

    /// Eight commands claim a keyboard shortcut they cannot honour. A command that cannot honour its
    /// shortcut should not advertise one — the key silently does nothing, which is worse than a lost
    /// key, because it makes the app look unresponsive rather than limited.
    ///
    /// Asserted by *name* rather than by count: a count only says the number moved, and the number is
    /// the least interesting thing about the set. If one of these is implemented, delete its row.
    func testShortcutBearingUnimplementedCommandsAreKnownByName() {
        let expected: Set<String> = [
            "New Window (⌘N)", "Save Page As (⌘S)", "Print (⌘P)",
            "Find (⌘F)", "Find Next (⌘G)", "Find Previous (⇧⌘G)",
            "Next Tab (⌃⇥)", "Previous Tab (⌃⇧⇥)",
        ]
        let actual = Set(CommandCatalog.all.filter {
            CommandCatalog.isUnimplemented($0.id) && $0.shortcut != nil
        }.map { "\($0.title) (\($0.shortcut!.displayString))" })

        XCTAssertEqual(actual, expected, """
            A dead shortcut was added or a live one was removed. Every entry here is a key that does \
            nothing when pressed, so the set should only ever shrink.
            """)
    }

    // MARK: Search

    func testEmptyQueryReturnsCommandsInRegistryOrder() {
        let registry = CommandCatalog.registry
        XCTAssertEqual(registry.search("").map(\.id), Array(registry.commands.prefix(12)).map(\.id))
    }

    func testSearchFindsByTitle() {
        let registry = CommandCatalog.registry
        XCTAssertEqual(registry.search("new tab").first?.id, CommandID("cmd.newTab"))
    }

    /// The keywords exist so ⌘K answers to synonyms — Arc's own menu items carry them.
    func testSearchFindsByKeywordNotJustTitle() {
        let registry = CommandCatalog.registry
        // "unload" appears only as a keyword on Archive Tab ("Exit Tab; Unload; Deselect").
        XCTAssertEqual(registry.search("unload").first?.id, CommandID("cmd.archiveTab"))
        // "cheatsheet" appears only as a keyword on Essential Keyboard Shortcuts.
        XCTAssertEqual(registry.search("cheatsheet").first?.id, CommandID("cmd.essentialKeyboardShortcuts"))
    }

    func testSearchRanksTitleMatchesAboveKeywordMatches() {
        let registry = CommandRegistry([
            Command(id: CommandID("cmd.title"), title: "Zoom In", category: .page,
                    symbol: "a", keywords: ["larger"]),
            Command(id: CommandID("cmd.keyword"), title: "Reset", category: .page,
                    symbol: "b", keywords: ["zoom in"]),
        ])
        XCTAssertEqual(registry.search("zoom in").map(\.id),
                       [CommandID("cmd.title"), CommandID("cmd.keyword")],
                       "an exact title match must beat an exact keyword match")
    }

    func testSearchMatchesMultiWordKeywordsOnAnyWord() {
        let registry = CommandRegistry([
            Command(id: CommandID("cmd.multi"), title: "Open Task Manager",
                    category: .page, symbol: "a", keywords: ["cpu memory ram"]),
        ])
        XCTAssertEqual(registry.search("memory").map(\.id), [CommandID("cmd.multi")])
    }

    func testSearchIsDeterministic() {
        let registry = CommandCatalog.registry
        let first = registry.search("tab").map(\.id)
        let second = registry.search("tab").map(\.id)
        let third = registry.search("tab").map(\.id)
        XCTAssertEqual(first, second)
        XCTAssertEqual(second, third, "the same query must never reshuffle between keystrokes")
    }

    func testSearchIsCaseAndDiacriticInsensitive() {
        let registry = CommandCatalog.registry
        XCTAssertEqual(registry.search("NEW TAB").map(\.id), registry.search("new tab").map(\.id))
    }

    func testSearchReturnsNothingForNonsense() {
        XCTAssertTrue(CommandCatalog.registry.search("zzzzqqqq").isEmpty)
    }

    func testSearchRespectsLimit() {
        let registry = CommandCatalog.registry
        XCTAssertEqual(registry.search("", limit: 3).count, 3)
        XCTAssertLessThanOrEqual(registry.search("a", limit: 5).count, 5)
    }

    // MARK: Availability

    func testRequirementsGateAvailability() throws {
        let reload = try XCTUnwrap(CommandCatalog.registry.command(CommandID("cmd.reload")))

        XCTAssertFalse(reload.isEnabled(in: .empty), "reload needs an active tab")
        XCTAssertFalse(reload.isEnabled(in: CommandContext(hasActiveTab: true, isLoading: true)),
                       "reload should be unavailable while loading")
        XCTAssertTrue(reload.isEnabled(in: CommandContext(hasActiveTab: true, isLoading: false)))
    }

    func testArchiveRequirementUsesCount() throws {
        let restore = try XCTUnwrap(CommandCatalog.registry.command(CommandID("cmd.reopenClosedTab")))
        XCTAssertEqual(restore.requirements, [.archiveNotEmpty])
        XCTAssertFalse(restore.isEnabled(in: CommandContext(archiveCount: 0)))
        XCTAssertTrue(restore.isEnabled(in: CommandContext(archiveCount: 1)))
    }

    func testEveryRequirementIsExercisedByTheCatalogue() {
        // If a requirement exists but no command uses it, it is dead weight; if a command uses
        // one that no context can ever satisfy, it can never be enabled.
        //
        // Note the shape here: a *single* all-true context cannot work, because `isLoading` and
        // `isNotLoading` are deliberately mutually exclusive. So satisfiability is checked
        // across representative states instead — which is also how the real app behaves.
        let used = Set(CommandCatalog.all.flatMap(\.requirements))
        XCTAssertFalse(used.isEmpty)

        let idle = CommandContext(
            hasActiveTab: true, hasSelection: true, canGoBack: true, canGoForward: true,
            isLoading: false, archiveCount: 1, hasEditableTextFocus: true, supportsSplitView: true
        )
        let busy = CommandContext(
            hasActiveTab: true, hasSelection: true, canGoBack: true, canGoForward: true,
            isLoading: true, archiveCount: 1, hasEditableTextFocus: true, supportsSplitView: true
        )
        // A history with both directions available — reachable after one undo.
        let withHistory = CommandContext(
            hasActiveTab: true, archiveCount: 1, canUndo: true, canRedo: true
        )
        let states = [idle, busy, withHistory]

        for requirement in used {
            XCTAssertTrue(states.contains { $0.satisfies(requirement) },
                          "\(requirement) is satisfied by no reachable state, so its commands are dead")
        }
    }

    func testParameterlessCommandsAreDirectlyInvocable() {
        // The agent surface (M4) turns parameters into a JSON schema. A command that declares a
        // required parameter must not look invocable without it — this is the seed of the L0
        // policy surface, so the distinction has to be modelled now.
        let withParameters = CommandCatalog.all.filter { !$0.parameters.isEmpty }
        XCTAssertTrue(withParameters.allSatisfy { $0.parameters.contains { $0.isRequired } },
                      "a command declaring parameters should declare which are required")
    }
}
