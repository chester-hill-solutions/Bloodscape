import EngineBridge
import XCTest

@testable import BaseKit

/// M2's rationale is that one registry drives every surface, so the registry itself has to be
/// trustworthy. These tests cover the invariants that are otherwise *silent* — a duplicate ID or
/// a colliding shortcut does not crash, it just quietly behaves wrong when someone presses a key.
final class CommandRegistryTests: XCTestCase {

    // MARK: Surface projections

    /// A menu is a map of what a person can do now. The remaining unimplemented catalogue entries are the
    /// roadmap, and drawing them made the File menu two-thirds grey.
    func testMenusProjectOnlyImplementedCommands() {
        let registry = CommandCatalog.registry
        for category in CommandCategory.allCases {
            let menu = registry.menuCommands(in: category)
            XCTAssertTrue(menu.allSatisfy { !CommandCatalog.isUnimplemented($0.id) },
                          "\(category) menu still contains an unbuilt command")
            XCTAssertEqual(menu, registry.commands(in: category)
                .filter { !CommandCatalog.isUnimplemented($0.id) })
        }
        XCTAssertTrue(registry.menuCommands(in: .boosts).isEmpty,
                      "Boosts has nothing implemented; its menu must not be drawn at all")
        XCTAssertEqual(
            Set(registry.menuCommands(in: .profile).map(\.id)),
            [CommandID("cmd.newProfile"), CommandID("cmd.changeProfile")],
            "Profile has two implemented commands and must draw exactly those"
        )
    }

    /// The palette's resting list is what a person sees before typing — it must not be a roadmap,
    /// and it must not silently drop commands. It used to stop at 40 in catalogue order; the
    /// catalogue reached 64 implemented commands, so a quarter of the browser was unreachable until
    /// you already knew its name. Every implemented command must be listed.
    func testPaletteRestingListShowsEveryImplementedCommand() {
        let registry = CommandCatalog.registry
        let resting = registry.paletteCommands(matching: "")
        XCTAssertFalse(resting.isEmpty)
        XCTAssertTrue(resting.allSatisfy { !CommandCatalog.isUnimplemented($0.id) })
        let implemented = Set(registry.commands.map(\.id).filter { !CommandCatalog.isUnimplemented($0) })
        XCTAssertEqual(Set(resting.map(\.id)), implemented,
                       "a command nobody can find in the resting list is not really available")
    }

    /// Usage decides the resting order, because a list of 64 things invoked by name is only usable
    /// if the top of it is what this person actually does.
    func testPaletteRestingListLeadsWithWhatThePersonUses() {
        let registry = CommandCatalog.registry
        var usage = CommandUsage()
        let now = Date()
        for offset in 0..<6 {
            usage.record(CommandID("cmd.takeOverTab"), at: now.addingTimeInterval(Double(-offset) * 60))
        }
        let resting = registry.paletteCommands(matching: "", usage: usage, now: now)
        XCTAssertEqual(resting.first?.id, CommandID("cmd.takeOverTab"),
                       "the most-used command must lead the resting list")
        XCTAssertEqual(resting.count, registry.paletteCommands(matching: "").count,
                       "ordering must never cost reachability")
    }

    /// A habit is a tie-break, not an override. Built from synthetic commands so the score
    /// difference is unambiguous: an exact title match (1000) must stay above a word-prefix match
    /// (800) no matter how often the latter is used.
    func testUsageNeverOutranksRelevance() {
        let exact = Command(id: CommandID("cmd.testExact"), title: "Alpha",
                            category: .tab, symbol: "a")
        let partial = Command(id: CommandID("cmd.testPartial"), title: "Beta Alpha",
                              category: .tab, symbol: "b")
        let registry = CommandRegistry([partial, exact])
        var usage = CommandUsage()
        for _ in 0..<50 { usage.record(partial.id) }

        let hits = registry.paletteCommands(matching: "alpha", usage: usage)
        XCTAssertEqual(hits.first?.id, exact.id,
                       "relevance decides what a query returns; usage only breaks ties")
        XCTAssertEqual(hits.map(\.id), [exact.id, partial.id])
    }

    /// Usage must not resurrect a command that does not match the query at all.
    func testUsageDoesNotWidenAQuery() {
        let registry = CommandCatalog.registry
        var usage = CommandUsage()
        usage.record(CommandID("cmd.newTab"))
        let hits = registry.paletteCommands(matching: "history", usage: usage)
        XCTAssertFalse(hits.contains { $0.id == CommandID("cmd.newTab") })
    }

    /// Two people with the same habits must get the same list, and a fresh install must be stable.
    func testPaletteOrderingIsDeterministic() {
        let registry = CommandCatalog.registry
        let usage = CommandUsage()
        XCTAssertEqual(
            registry.paletteCommands(matching: "").map(\.id),
            registry.paletteCommands(matching: "").map(\.id)
        )
        XCTAssertEqual(
            registry.paletteCommands(matching: "", usage: usage).map(\.id),
            registry.paletteCommands(matching: "").map(\.id),
            "no usage must reproduce catalogue order exactly"
        )
    }

    /// The ledger is empty, and that is an assertion rather than a fact to discover later.
    ///
    /// It emptied one entry at a time: New Window, Little Window, then the Library row was removed
    /// because there is no Library content to show. A new entry is allowed, but only with a written
    /// reason — and this test makes adding one a deliberate edit instead of a silent greyed row.
    func testUnimplementedLedgerIsEmpty() {
        XCTAssertTrue(CommandCatalog.unimplemented.isEmpty,
                      "every catalogued command is built or removed; a new entry needs an owner")
        let little = CommandCatalog.registry.paletteCommands(matching: "little window")
        XCTAssertTrue(little.contains { $0.id == CommandID("cmd.newLittleWindow") },
                      "the built little window must still be findable by its old search words")
        XCTAssertTrue(little.allSatisfy { !CommandCatalog.isUnimplemented($0.id) },
                      "searching a built feature must not surface a disabled row")
    }

    /// The E10 removals are real removals: no menu row, no palette row, and no unimplemented entry
    /// left pointing at a command the catalogue no longer declares.
    func testRemovedLibraryExtrasAreAbsentEverywhere() {
        let registry = CommandCatalog.registry
        for id in ["cmd.newBoost", "cmd.boostGallery", "cmd.viewBoosts",
                   "cmd.newNote", "cmd.newEasel", "cmd.editSpaceTheme"] {
            let command = CommandID(id)
            XCTAssertNil(registry.command(command), "\(id) must be removed from the catalogue")
            XCTAssertFalse(CommandCatalog.isUnimplemented(command), "\(id) must not remain as a disabled command")
            XCTAssertTrue(registry.paletteCommands(matching: id).isEmpty, "\(id) must not appear in the palette")
        }
        XCTAssertTrue(registry.menuCommands(in: .boosts).isEmpty)
    }

    /// The cooperation model's three real actions were panel-only until they became commands, which is
    /// what lets them appear in ⌘K, the Agent menu, the shortcut sheet and the agent surface at once.
    func testAgentActionsAreCommands() {
        let registry = CommandCatalog.registry
        let agent = Set(registry.menuCommands(in: .agent).map(\.id))
        for expected in ["cmd.agentWork", "cmd.shareTabWithAgent",
                         "cmd.takeOverTab", "cmd.toggleAgentPause"] {
            XCTAssertTrue(agent.contains(CommandID(expected)), "\(expected) must live in the Agent menu")
        }
        XCTAssertEqual(registry.menuCommands(in: .agent).count, 4)
        XCTAssertNotNil(registry.command(CommandID("cmd.agentWork"))?.shortcut,
                        "the panel people open most needs a key, not just a menu row")
    }

    /// "Take Over" is meaningless unless an agent holds the tab, and the menu must say so rather than
    /// offering a click that does nothing.
    func testTakeOverExplainsItselfWhenNoAgentDrivesTheTab() {
        let command = CommandCatalog.registry.command(CommandID("cmd.takeOverTab"))
        XCTAssertNotNil(command)
        XCTAssertTrue(command?.requirements.contains(.agentDrivenTab) == true)
        XCTAssertFalse(command?.isEnabled(in: CommandContext(hasActiveTab: true)) ?? true)
        XCTAssertTrue(command?.isEnabled(in: CommandContext(hasActiveTab: true, hasAgentDrivenTab: true)) ?? false)
    }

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

    /// ⌘W closes the active **tab**, and both halves are pinned together: the shortcut belongs to
    /// `cmd.archiveTab`, and `cmd.closeWindow` — which used to hold ⌘W while doing nothing — is now
    /// disabled like any other command that can only fail.
    ///
    /// This is asserted rather than commented because the key is **load-bearing**. If ⌘W stops being
    /// claimed by an enabled command placed in the File menu, SwiftUI's own "Close" takes the key and
    /// closes the *window*; with `cmd.newWindow` unimplemented, that strands the app with no way back.
    /// The window-loss defect is live (`ROADMAP.md`), so the difference between "archives a tab" and
    /// "destroys the only window" is one shortcut row.
    func testCommandWArchivesTheActiveTabInsteadOfClosingTheWindow() {
        let archive = CommandCatalog.all.first { $0.id == CommandID("cmd.archiveTab") }
        XCTAssertEqual(archive?.shortcut, KeyChord("w", .command),
                       "⌘W must be claimed by the archiving command, or it falls through to Close")
        // Asserted as *placement* — ⌘W belongs in the File menu because that is where someone looks for
        // closing a tab. Deliberately not asserted for key precedence: an earlier version of this comment
        // claimed precedence was the mechanism, and measurement disproved it (plain ⌘W reaches the item
        // wherever it sits). The window it "closed" was being destroyed by the close path itself.
        XCTAssertEqual(archive?.category, .file,
                       "⌘W belongs in the File menu, where a person looks for closing a tab")
        XCTAssertFalse(CommandCatalog.isUnimplemented(CommandID("cmd.archiveTab")),
                       "the command holding ⌘W must be enabled, or the key does nothing again")

        XCTAssertNil(CommandCatalog.all.first { $0.id == CommandID("cmd.closeWindow") }?.shortcut,
                     "⌘W no longer belongs to Close Window, which now closes the window explicitly")
        XCTAssertFalse(CommandCatalog.isUnimplemented(CommandID("cmd.closeWindow")),
                       "Close Window is implemented as a separate, explicit window command")
    }

    /// ⌃⌘F is implemented again, and claims its key.
    ///
    /// The command was disabled when the old implementation targeted `NSApp.keyWindow` and lost the
    /// only window. The fix binds the command to the controller's own window and a live smoke
    /// (`FullScreenSmoke`) asserts the round trip; the shortcut is back because it now has a
    /// deterministic target.
    func testFullScreenIsImplementedAndClaimsItsShortcut() {
        let command = CommandCatalog.all.first { $0.id == CommandID("cmd.toggleFullScreen") }

        XCTAssertNotNil(command, "the item stays in the File menu")
        XCTAssertEqual(command?.shortcut, KeyChord("f", [.control, .command]))
        XCTAssertFalse(CommandCatalog.isUnimplemented(CommandID("cmd.toggleFullScreen")))
    }

    /// **No** command claims a shortcut it cannot honour — this set has now reached zero.
    ///
    /// It was written as "the set should only ever shrink", and it has emptied: find's three keys (⌘F,
    /// ⌘G, ⇧⌘G) were the last entries, and implementing find released them. The assertion is kept rather
    /// than deleted because the *empty* set is the invariant from here on: a new command that advertises
    /// a key nothing performs must **fail this test**, which a removed test could not do. The expectation
    /// is by *name* for the same reason as before — a name says which key regressed, where a count would
    /// only say the number moved.
    func testShortcutBearingUnimplementedCommandsAreKnownByName() {
        let expected: Set<String> = []
        let actual = Set(CommandCatalog.all.filter {
            CommandCatalog.isUnimplemented($0.id) && $0.shortcut != nil
        }.map { "\($0.title) (\($0.shortcut!.displayString))" })

        XCTAssertEqual(actual, expected, """
            A dead shortcut was added. Every entry here is a key that does nothing when pressed, and \
            the set was empty: any key that appears is a command advertising a shortcut it cannot \
            honour. Release the key, or implement the command.
            """)
    }

    // MARK: The commands this build wired up

    /// ⌘1–⌘9 select a tab, and the nine keys must exist *and* still be wired. Asserted by name
    /// rather than by count: a dropped row would otherwise only show up as a key that does nothing,
    /// which is the exact failure the dead-shortcut test above exists to catch. That ⌘9 is "last,
    /// not ninth" is the controller's behaviour, and is proven in `TabSelectionTests`.
    func testTabSelectionCommandsClaimCommandOneThroughNine() {
        for ordinal in 1...9 {
            let id = CommandID("cmd.selectTab\(ordinal)")
            let command = CommandCatalog.all.first { $0.id == id }
            XCTAssertNotNil(command, "cmd.selectTab\(ordinal) must exist")
            XCTAssertEqual(command?.shortcut, KeyChord("\(ordinal)", .command),
                           "⌘\(ordinal) must be the shortcut for tab \(ordinal)")
            XCTAssertFalse(CommandCatalog.isUnimplemented(id),
                           "a performed command must not still be declared unimplemented")
        }
    }

    /// The ledger is hand-kept, and its only value is that it *shrinks* as work lands. These were
    /// performed by the slices that deleted their rows; leaving any behind would draw a working
    /// command greyed out — the failure the maintenance rule warns about.
    func testPerformedCommandsHaveLeftTheUnimplementedLedger() {
        for id in [
            "cmd.selectTab1", "cmd.selectTab9", "cmd.clearUnpinnedTabs",
            "cmd.revealCurrentTab", "cmd.toggleToolbar",
        ] {
            XCTAssertFalse(CommandCatalog.isUnimplemented(CommandID(id)),
                           "\(id) is performed, so it must not be declared unimplemented")
        }
    }

    /// "New Incognito Window" is a private **space** in this single-window build. The historical id
    /// is kept (`CommandID` is a contract) while the title tells the truth, and the command must not
    /// still be declared unimplemented.
    func testPrivateSpaceIsImplementedUnderTheHistoricalIncognitoID() {
        let id = CommandID("cmd.newIncognitoWindow")
        let command = CommandCatalog.all.first { $0.id == id }

        XCTAssertEqual(command?.title, "New Private Space")
        XCTAssertEqual(command?.category, .space)
        XCTAssertEqual(command?.shortcut, KeyChord("n", [.command, .shift]))
        XCTAssertFalse(CommandCatalog.isUnimplemented(id),
                       "the command is performed, so it must not be declared unimplemented")
    }

    /// Mute is a real command with no keyboard convention, so it deliberately claims no key.
    ///
    /// Asserted because "no shortcut" is a *decision* here, not an omission: a later hand adding one
    /// would re-create exactly the dead-key risk the find slice just removed from this catalogue.
    func testMuteTabIsWiredWithNoShortcut() throws {
        let command = try XCTUnwrap(CommandCatalog.all.first { $0.id == CommandID("cmd.muteTab") })
        XCTAssertEqual(command.title, "Mute Tab")
        XCTAssertEqual(command.category, .tab)
        XCTAssertEqual(command.requirements, [.activeTab])
        XCTAssertNil(command.shortcut, "mute claims no key: there is no convention for tab mute")
        XCTAssertFalse(CommandCatalog.isUnimplemented(CommandID("cmd.muteTab")))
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
        // Two claims, and the first is the one this comment used to make *without checking it*: every
        // declared requirement must be used by some command, and every used one must be satisfiable by some
        // reachable state. A requirement nothing uses is a wording that can never be shown, which is exactly
        // how `editableTextFocus` survived carrying a "Needs a text field" string nobody could ever see.
        let used = Set(CommandCatalog.all.flatMap(\.requirements))
        XCTAssertFalse(used.isEmpty)
        XCTAssertEqual(
            used, Set(CommandRequirement.allCases),
            "declared but used by no command: \(Set(CommandRequirement.allCases).subtracting(used).map(\.rawValue))"
        )

        // Note the shape here: a *single* all-true context cannot work, because `isLoading` and
        // `isNotLoading` are deliberately mutually exclusive. So satisfiability is checked
        // across representative states instead — which is also how the real app behaves.
        let idle = CommandContext(
            hasActiveTab: true, canGoBack: true, canGoForward: true,
            isLoading: false, archiveCount: 1, hasEditableTextFocus: false, supportsSplitView: true
        )
        let busy = CommandContext(
            hasActiveTab: true, canGoBack: true, canGoForward: true,
            isLoading: true, archiveCount: 1, hasEditableTextFocus: false, supportsSplitView: true
        )
        // A history with both directions available — reachable after one undo.
        let withHistory = CommandContext(
            hasActiveTab: true, archiveCount: 1, canUndo: true, canRedo: true
        )
        // An agent holding the active tab — the state "Take Over This Tab" exists for.
        let agentDriven = CommandContext(hasActiveTab: true, hasAgentDrivenTab: true)
        let states = [idle, busy, withHistory, agentDriven]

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
