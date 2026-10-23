import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The `(own)` in `act:tabs(own)`, as an executable claim.
///
/// `AGENT-SURFACE.md` §6 records a gap in prose: *"the tools are not scoped to the agent's profile …
/// a session can read and drive the user's tabs"*. Prose does not fail a build, so this file is that
/// sentence turned into a test — the shape this project already uses for a bug it has decided not to
/// fix yet.
///
/// Each case asserts the **desired** boundary — that an agent's verb refused a tab in the user's
/// space — and is wrapped in `withKnownIssue`, because today the controller checks only that the tab
/// *exists* (`BrowserController.agentNavigate` and friends). So the assertion fails, the failure is
/// recorded as a known issue, and the suite stays green.
///
/// **That wrapper is a ratchet, not a shrug.** swift-testing reports a known issue that does *not*
/// fire as a failure, so the moment the boundary is enforced these tests go red until the
/// `withKnownIssue` blocks are unwrapped into plain `#expect(throws:)`. Fixing the bug must delete the
/// marker; forgetting to would be caught, not silently tolerated. `SECURITY-REVIEW.md` SR-2 is the
/// finding these encode.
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

        withKnownIssue("act:tabs(own) is not enforced — the controller checks a tab exists, not that it is the agent's (SECURITY-REVIEW.md SR-2)") {
            #expect(throws: AgentActionError.self) {
                try controller.agentNavigate(itemID: userTab, to: URL(string: "https://evil.example/")!)
            }
        }
    }

    @Test("an agent cannot close — i.e. archive — a tab in the user's space")
    func cannotCloseTheUsersTab() throws {
        let controller = makeController()
        let (userTab, _) = try userTabAndAgentSpace(controller)
        let userSpace = try #require(controller.workspace.spaceContaining(item: userTab)?.id)

        // A second user tab, so the *last-pane* rule is not what refuses this. Without it the close
        // is rejected for an unrelated reason (`lastTab`), the assertion passes, and the known issue
        // never records — a test that went green for the wrong reason, which is the exact failure mode
        // this suite exists to avoid. It did on the first run.
        controller.openTab(url: URL(string: "https://user.example/second"), spaceID: userSpace)

        withKnownIssue("act:tabs(own) is not enforced — close_tab archives whatever tab_id it is given (SECURITY-REVIEW.md SR-2)") {
            #expect(throws: AgentActionError.self) {
                try controller.agentCloseTab(itemID: userTab)
            }
        }
    }

    @Test("an agent cannot pin a tab in the user's space")
    func cannotPinTheUsersTab() throws {
        let controller = makeController()
        let (userTab, _) = try userTabAndAgentSpace(controller)

        withKnownIssue("act:tabs(own) is not enforced — pin_tab moves whatever tab_id it is given (SECURITY-REVIEW.md SR-2)") {
            #expect(throws: AgentActionError.self) {
                try controller.agentSetPinned(itemID: userTab, pinned: true)
            }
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
}
