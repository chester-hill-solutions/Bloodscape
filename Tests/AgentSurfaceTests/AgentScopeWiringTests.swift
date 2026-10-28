import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// The **wiring** of the authorization boundary — the two inputs `AgentSurfaceHost.call` assembles
/// before it asks the policy engine anything.
///
/// This file exists because of a specific failure. `PolicyEngineTests` proved the engine's per-profile
/// rule correct, and that proof was worthless: the tests built the grant themselves (always with
/// `agentProfile`), while the broker built it from `defaultProfileID` — the *user's* profile, whose own
/// doc says agent sessions must never resolve to it. The rule passed its tests and policed the wrong
/// profile. So the thing to test is not the rule but the **arguments the rule is given**, which is what
/// `sessionGrant(for:transport:)` and `targetProfile(arguments:state:)` expose. `SECURITY-REVIEW.md`
/// SR-1 is the finding; these are its regression tests.
@Suite("Authorization wiring — the grant's profile and the resolved target")
struct AgentScopeWiringTests {

    /// A workspace shaped like the app's: a user profile with a space and a tab, and the agent's own
    /// profile and space. Built here rather than through `BrowserController`, because `AgentSurface`
    /// must not depend on `Features` (`AGENT-SURFACE.md` §9) and this is a test of the surface's wiring.
    private func makeState() -> AgentSurfaceState {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )
        workspace.windows[0].spaces.append(Space(title: "Agent", profileID: agentProfile))
        return AgentSurfaceState(
            workspace: workspace,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            activeWindowID: workspace.windows[0].id
        )
    }

    private func userTab(in state: AgentSurfaceState) throws -> SidebarItemID {
        let userSpace = try #require(
            state.workspace.windows[0].spaces.first { $0.profileID == state.workspace.defaultProfileID }
        )
        return try #require(userSpace.unpinned.first?.id, "the bootstrapped user space must have a tab")
    }

    // MARK: F2 — the shared-tab page set is derived, not remembered

    /// The finding (`FIELD-NOTES-4.md` F2): a session could read text, click and navigate on a shared
    /// tab, and was refused `get_dom_outline` on that same tab because the hand-written list of
    /// "page tools that carry the person's profile" had not been updated when the outline landed.
    /// This asserts the property rather than the one name: every catalogue verb that reaches the page
    /// is in the set, so the next page verb cannot be born unusable on a shared tab.
    @Test("every page read and page action carries a shared tab's profile")
    func sharedPageToolsCoverTheCatalogue() {
        let catalogue = ToolCatalog.readOnly + ToolCatalog.acting + ToolCatalog.pageActions
        let pageTools = catalogue.filter {
            let capability = PolicyEngine.capability(forTool: $0.name)
            return capability == .readPage || capability == .actPage
        }
        let missing = pageTools.map(\.name).filter { !AgentSurfaceHost.sharedPageTools.contains($0) }
        #expect(
            missing.isEmpty,
            "a page verb missing here is denied on a shared tab in another profile: \(missing)"
        )
        #expect(AgentSurfaceHost.sharedPageTools.contains("get_dom_outline"))
        #expect(AgentSurfaceHost.sharedPageTools.contains("screenshot"))

        // The named remainder: the tab's identity and load state, and navigation, are the same grant.
        for name in ["get_tab", "wait_for_navigation", "wait_for_load_state", "navigate"] {
            #expect(AgentSurfaceHost.sharedPageTools.contains(name), "\(name) must work on a shared tab")
        }

        // Model-changing tab verbs are a different authority and must not ride a page share.
        for name in ["close_tab", "pin_tab", "move_tab"] {
            #expect(!AgentSurfaceHost.sharedPageTools.contains(name), "\(name) is not a page tool")
        }
    }

    // MARK: SR-1 — the grant's profile    @Test("the session grant is bound to the agent's profile, not the user's")
    func grantIsBoundToTheAgentProfile() throws {
        let state = makeState()
        let agent = try #require(state.workspace.agentProfileID)
        let user = try #require(state.workspace.defaultProfileID)
        #expect(agent != user, "the whole finding assumes the two profiles differ")

        let grant = try AgentSurfaceHost.sessionGrant(for: state, transport: .http)

        #expect(
            grant.profileID == agent,
            "the grant must name the agent's profile — building it from defaultProfileID is precisely SR-1"
        )
        #expect(grant.profileID != user, "binding to the user's profile is the inversion this fixes")
        #expect(grant.capabilities == [.readSidebar, .readPage, .actTabsOwn, .actPage, .askUser])
    }

    // MARK: SR-9 — history is scoped by the same profile the grant names

    /// The finding: a session could enumerate the person's browsing through `read:sidebar`, because a
    /// visit is not a property of any *tab* and so the profile-scoping fix never reached it. The
    /// scoping is only as good as the profile it is given, which is why this asserts against
    /// `grant.profileID` — the exact value `dispatch` passes — rather than a profile the test picks.
    @Test("a session reads its own history and not the person's")
    func historyIsScopedToTheGrantProfile() throws {
        var state = makeState()
        let agent = try #require(state.workspace.agentProfileID)
        let user = try #require(state.workspace.defaultProfileID)
        state.history.record(URL(string: "https://theirs.example/")!, title: "Theirs", profileID: user)
        state.history.record(URL(string: "https://mine.example/")!, title: "Mine", profileID: agent)

        let grant = try AgentSurfaceHost.sessionGrant(for: state, transport: .http)
        let result = BrowserSnapshot.history(state.history, query: nil, limit: 50, profileID: grant.profileID)
        let data = try #require(result.data.data(using: .utf8))
        let payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let titles = (payload["entries"] as? [[String: Any]])?.compactMap { $0["title"] as? String }

        #expect(titles == ["Mine"], "the person's visits must be invisible to the session — SR-9")
    }

    /// The same rule for the *other* product-wide store. A download is not a property of any tab
    /// either, so it needs the same scoping — and it leaks a page-authored `source_url` and a
    /// server-suggested `file_name` when it does not. This asserts against `grant.profileID`, the
    /// exact value `dispatch` passes, so the wiring — not just the store — is under test.
    @Test("a session reads its own downloads and not the person's")
    func downloadsAreScopedToTheGrantProfile() throws {
        var state = makeState()
        let agent = try #require(state.workspace.agentProfileID)
        let user = try #require(state.workspace.defaultProfileID)
        state.downloads.begin(engineID: 1, fileName: "theirs.pdf", sourceURL: URL(string: "https://theirs.example/t.pdf"), destination: nil, profileID: user)
        state.downloads.begin(engineID: 2, fileName: "mine.pdf", sourceURL: URL(string: "https://mine.example/m.pdf"), destination: nil, profileID: agent)

        let grant = try AgentSurfaceHost.sessionGrant(for: state, transport: .http)
        let result = BrowserSnapshot.downloads(state.downloads, limit: 50, profileID: grant.profileID)
        let data = try #require(result.data.data(using: .utf8))
        let payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let names = (payload["downloads"] as? [[String: Any]])?.compactMap { $0["file_name"] as? String }

        #expect(names == ["mine.pdf"], "the person's downloads must be invisible to the session — SR-9's rule for downloads")
    }

    @Test("with no agent profile the grant fails closed rather than falling back to the user's")
    func grantFailsClosedWithoutAnAgentProfile() {
        var state = makeState()
        state.workspace.profiles.removeAll { $0.isAgentProfile }

        #expect(throws: ToolCallError.noAgentProfile) {
            _ = try AgentSurfaceHost.sessionGrant(for: state, transport: .stdio)
        }
    }

    // MARK: target-profile resolution

    @Test("a call naming a tab resolves to that tab's profile, so the engine's rule 3 becomes reachable")
    func targetProfileResolvesFromATab() throws {
        let state = makeState()
        let user = try #require(state.workspace.defaultProfileID)
        let agent = try #require(state.workspace.agentProfileID)

        // `tab_id` alone — the shape every acting verb has — used to carry no profile at all, which is
        // why the rule never ran. It must resolve to the tab's real profile now.
        #expect(
            AgentSurfaceHost.targetProfile(arguments: ["tab_id": try userTab(in: state).rawValue], state: state) == user
        )

        let agentSpace = try #require(state.workspace.windows[0].spaces.first { $0.profileID == agent })
        #expect(
            AgentSurfaceHost.targetProfile(arguments: ["space_id": agentSpace.id.rawValue], state: state) == agent
        )

        // A literal `profile_id` is still honoured — for the tools that take one — and a call naming
        // nothing means "the session's own" (`nil`), which the engine treats as the grant's profile.
        #expect(
            AgentSurfaceHost.targetProfile(arguments: ["profile_id": "pf_named"], state: state)
                == EngineProfileID(rawValue: "pf_named")
        )
        #expect(AgentSurfaceHost.targetProfile(arguments: [:], state: state) == nil)
    }

    // MARK: the two together

    /// The end-to-end shape of the fix: the broker's grant, the broker's resolved target, and the real
    /// engine — and a call aimed at the user's tab is denied by the *policy*, before the controller is
    /// ever consulted. That ordering is the point of a boundary rather than a check.
    @Test("a call aimed at a tab in the user's profile is denied by the policy, not merely by the controller")
    func aCrossProfileTabCallIsDeniedByThePolicy() throws {
        let state = makeState()
        let grant = try AgentSurfaceHost.sessionGrant(for: state, transport: .http)
        let userTab = try userTab(in: state)

        let request = PolicyRequest(
            tool: "navigate",
            capability: .actTabsOwn,
            targetProfileID: AgentSurfaceHost.targetProfile(arguments: ["tab_id": userTab.rawValue], state: state),
            targetURL: URL(string: "https://evil.example/")
        )

        let decision = PolicyEngine().evaluate(request, grant: grant)
        guard case .deny(let missing, let reason) = decision else {
            _ = Issue.record("a tab in the user's profile must be denied, got \(decision)")
            return
        }
        let userProfile = try #require(state.workspace.defaultProfileID)
        #expect(missing == .actProfile)
        #expect(reason.contains(userProfile.rawValue), "the denial names the profile it refused: \(reason)")
    }

    /// And the control: the same call aimed at the agent's *own* profile is allowed, so the fix is a
    /// scope and not a blanket refusal.
    @Test("the same call against the agent's own profile is allowed")
    func theAgentsOwnProfileIsAllowed() throws {
        let state = makeState()
        let grant = try AgentSurfaceHost.sessionGrant(for: state, transport: .http)
        let agentSpace = try #require(state.workspace.windows[0].spaces.first { $0.profileID == grant.profileID })

        let request = PolicyRequest(
            tool: "navigate",
            capability: .actTabsOwn,
            targetProfileID: AgentSurfaceHost.targetProfile(arguments: ["space_id": agentSpace.id.rawValue], state: state),
            targetURL: URL(string: "https://example.com/")
        )

        #expect(PolicyEngine().evaluate(request, grant: grant) == .allow)
    }
}
