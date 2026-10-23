import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The `(own)` in `act:tabs(own)`, as an executable claim.
///
/// `AGENT-SURFACE.md` §6 used to record a gap in prose: *"the tools are not scoped to the agent's
/// profile … a session can read and drive the user's tabs"*. Prose does not fail a build, so this file
/// began as that sentence turned into `withKnownIssue` cases — the shape this project uses for a bug it
/// has decided not to fix *yet* — and `SECURITY-REVIEW.md` SR-2 is the finding they encoded.
///
/// **The boundary is now in force and the wrappers are gone.** That is the ratchet working in the
/// direction it is meant to: swift-testing fails a known issue that does *not* fire, so fixing SR-2
/// forced these to become plain `#expect(throws:)`. Each case asserts the same thing it always did —
/// that an agent's verb refuses a tab in the user's **space**, with `foreignItem` specifically, so a
/// refusal for an unrelated reason cannot pass as a scope fix — plus a control that the same verbs
/// still work on the agent's own tab, because a boundary that banned everything would satisfy the
/// negative cases and be useless.
@MainActor
@Suite("Agent scope — the (own) in act:tabs(own)")
struct AgentScopeTests {

    /// A fresh controller on a bootstrapped workspace with an agent profile and space, and no store,
    /// so nothing is persisted. Mirrors `ProfileAlignmentTests.makeController`.
    private func makeController() -> BrowserController {
        BrowserController.make(
            engine: FakeEngine(),
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
    }

    /// The user's own space and one of their tabs, and the agent's space — with the two asserted
    /// different, so a controller that had stopped creating the agent's own space would fail here
    /// rather than quietly make these tests vacuous.
    private func userTabAndAgentSpace(
        _ controller: BrowserController
    ) throws -> (userTab: SidebarItemID, agentSpace: SpaceID) {
        let userSpace = try #require(controller.activeSpace?.id)
        let agentSpace = try #require(controller.agentSpaceID)
        #expect(userSpace != agentSpace, "the user's space and the agent's must be different")
        let userTab = try #require(
            controller.workspace.space(userSpace)?.unpinned.first?.id,
            "the bootstrapped user space must have a tab"
        )
        #expect(
            controller.workspace.spaceContaining(item: userTab)?.id == userSpace,
            "the tab under test must be the user's, not the agent's"
        )
        return (userTab, agentSpace)
    }

    @Test("an agent cannot navigate a tab in the user's space")
    func cannotNavigateTheUsersTab() throws {
        let controller = makeController()
        let (userTab, _) = try userTabAndAgentSpace(controller)

        // The boundary is in force — SR-2 fixed — so these are plain assertions now. The `withKnownIssue`
        // wrappers they used to carry are gone *because the code changed*, which is what those wrappers
        // were for: swift-testing fails a known issue that does not fire, so the fix had to delete them.
        #expect(throws: AgentActionError.foreignItem(userTab)) {
            try controller.agentNavigate(itemID: userTab, to: URL(string: "https://evil.example/")!)
        }
    }

    @Test("an agent cannot close — i.e. archive — a tab in the user's space")
    func cannotCloseTheUsersTab() throws {
        let controller = makeController()
        let (userTab, _) = try userTabAndAgentSpace(controller)
        let userSpace = try #require(controller.workspace.spaceContaining(item: userTab)?.id)

        // A second user tab, so the *last-pane* rule is not what refuses this: the assertion must hold
        // for the *scope*, not for an unrelated precondition that happens to bite first.
        controller.openTab(url: URL(string: "https://user.example/second"), spaceID: userSpace)

        #expect(throws: AgentActionError.foreignItem(userTab)) {
            try controller.agentCloseTab(itemID: userTab)
        }
    }

    @Test("an agent cannot pin a tab in the user's space")
    func cannotPinTheUsersTab() throws {
        let controller = makeController()
        let (userTab, _) = try userTabAndAgentSpace(controller)

        #expect(throws: AgentActionError.foreignItem(userTab)) {
            try controller.agentSetPinned(itemID: userTab, pinned: true)
        }
    }

    @Test("an agent cannot move a tab in the user's space")
    func cannotMoveTheUsersTab() throws {
        let controller = makeController()
        let (userTab, _) = try userTabAndAgentSpace(controller)

        #expect(throws: AgentActionError.foreignItem(userTab)) {
            try controller.agentMoveTab(itemID: userTab, to: .pinned)
        }
    }

    /// An unknown id and someone else's tab are **different answers** — "not there" versus "not
    /// yours" — and a caller that cannot tell them apart retries the wrong thing forever. The scope
    /// check must not swallow the not-found case.
    @Test("an unknown id is still 'no such tab', not 'not yours'")
    func unknownIDIsStillNotFound() throws {
        let controller = makeController()
        let ghost = SidebarItemID(rawValue: "tb_not-a-real-tab")

        #expect(throws: AgentActionError.noSuchItem(ghost)) {
            try controller.agentNavigate(itemID: ghost, to: URL(string: "https://example.com/")!)
        }
    }

    /// The control: the *same* verbs must keep working on a tab the agent opened. A boundary that
    /// refused everything would pass the three tests above and be useless, so the positive case is
    /// asserted next to them rather than assumed.
    @Test("and the same verbs still work on a tab the agent opened — the boundary is a scope, not a ban")
    func theAgentsOwnTabStillWorks() throws {
        let controller = makeController()
        let created = try controller.agentOpenTab(url: URL(string: "https://agent.example/"), spaceID: nil)

        #expect(throws: Never.self) {
            try controller.agentNavigate(itemID: created, to: URL(string: "https://agent.example/next")!)
        }
        #expect(throws: Never.self) {
            try controller.agentSetPinned(itemID: created, pinned: true)
        }
    }

    /// The read verb carries the same scope, because `read:page` is bound to a profile too. The
    /// refusal has to be `foreignItem`, not `notAPage`/`noBrowser`: the tab is a real page, and saying
    /// otherwise would send a caller off to "navigate it first" — which it also cannot do.
    @Test("an agent cannot read the page of a tab in the user's space")
    func cannotReadTheUsersPage() async throws {
        let controller = makeController()
        let (userTab, _) = try userTabAndAgentSpace(controller)

        await #expect(throws: AgentPageReadError.foreignItem(userTab)) {
            try await controller.agentPageText(itemID: userTab, maxBytes: 1024, timeout: .seconds(1))
        }
    }
}
