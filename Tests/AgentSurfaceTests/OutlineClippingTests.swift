import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// `get_dom_outline`'s payload after `WS-R2`: the two viewport flags on every node.
///
/// The outline payload is built in `AgentSurfaceHost` rather than in `BrowserSnapshot`, so the key set
/// is pinned here — through the whole surface (catalogue, dispatch, payload) — rather than against a
/// private type. What the test is for is the *wire*: a client codes against these key names, and a
/// rename or a dropped flag fails here instead of quietly reading as "no opinion" in a client.
@MainActor
@Suite("The get_dom_outline payload")
struct OutlineClippingTests {

    /// A page whose outline the test scripts.
    @MainActor
    private final class FakeOutlinePage: AgentPageReading {
        var outline = AgentDOMOutline(nodes: [], nodeCount: 0, isTruncated: false, title: "", url: nil)

        func agentDOMOutline(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDOMOutline {
            outline
        }

        func agentPageText(itemID: SidebarItemID, maxBytes: Int, timeout: Duration) async throws -> AgentPageText {
            throw AgentPageReadError.unsupported
        }
        func agentDistilledPage(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDistilledPage {
            throw AgentPageReadError.unsupported
        }
        func agentPageElements(itemID: SidebarItemID, maxHandles: Int, timeout: Duration) async throws -> AgentPageElements {
            throw AgentPageReadError.unsupported
        }
        func agentPageScreenshot(itemID: SidebarItemID, maxPixelSize: Int, timeout: Duration) async throws -> AgentPageScreenshot {
            throw AgentPageReadError.unsupported
        }
    }

    @MainActor
    private final class World {
        let page = FakeOutlinePage()
        var state: AgentSurfaceState
        let directory: URL
        private var cachedHost: AgentSurfaceHost?

        init() {
            var workspace = Workspace.bootstrap(defaultProfileID: .mint())
            let agentProfile = EngineProfileID.mint()
            workspace.profiles.append(
                Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
            )
            var agentSpace = Space(title: "Agent", profileID: agentProfile)
            agentSpace.append(
                SidebarItem(id: SidebarItemID(rawValue: "si_outline"),
                            content: .tab(TabContent(url: URL(string: "https://a.test/outline")))),
                to: .unpinned
            )
            workspace.windows[0].spaces.append(agentSpace)
            state = AgentSurfaceState(
                workspace: workspace,
                history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
                downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
                activeWindowID: workspace.windows[0].id
            )
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("crab-outline-\(UUID().uuidString.prefix(8))")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func host() -> AgentSurfaceHost {
            if let cachedHost { return cachedHost }
            let host = AgentSurfaceHost(
                configuration: .init(supportDirectory: directory,
                                     socketPath: directory.appendingPathComponent("agent.sock").path,
                                     waitForCDPPort: false),
                stateProvider: { self.state },
                pageReader: page
            )
            cachedHost = host
            return host
        }

        func call(_ tool: String, _ arguments: [String: String]) async throws -> [String: Any] {
            let host = host()
            let reply = try await Task.detached {
                try host.call(tool, arguments: arguments, transport: .stdio, sessionID: "as_outline")
            }.value
            return try #require(
                try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
            )
        }
    }

    /// The envelope's `data` is a JSON **string**, so a payload assertion decodes it once more.
    private func payload(_ reply: [String: Any]) throws -> [String: Any] {
        let raw = try #require(reply["data"] as? String)
        return try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
    }

    /// Every node carries `in_viewport` and `is_clipped`, named exactly so, beside the box they describe,
    /// and the result carries the **viewport they were judged against** once — not per row. A caller that
    /// knew an element was clipped but not of what could not act on the flag.
    ///
    /// The outline's viewport is in **CSS pixels**, like the `x`/`y`/`width`/`height` beside it: the
    /// distilled read is delivered unconverted. The element list's is in content-view points. Each rect is
    /// in its own report's space, and this test pins the outline's half of that asymmetry.
    @Test("every outline node carries in_viewport and is_clipped, and the viewport rides once on the result")
    func nodesCarryTheViewportFlags() async throws {
        let world = World()
        world.page.outline = AgentDOMOutline(
            nodes: [
                .init(depth: 0, tag: "body", x: 0, y: 0, width: 1440, height: 900,
                      inViewport: true, isClipped: false),
                .init(depth: 1, tag: "button", id: "menu", classes: "menu-toggle", role: "button",
                      label: "Menu", text: "⋮", x: 1400, y: 20, width: 40, height: 24,
                      inViewport: false, isClipped: true),
            ],
            nodeCount: 2,
            isTruncated: false,
            title: "Fixture",
            url: "https://a.test/outline",
            viewport: EngineViewport(width: 1440, height: 900)
        )

        let body = try payload(try await world.call("get_dom_outline", ["tab_id": "si_outline"]))
        let nodes = try #require(body["nodes"] as? [[String: Any]])
        #expect(nodes.count == 2)

        #expect(nodes[0]["in_viewport"] as? Bool == true)
        #expect(nodes[0]["is_clipped"] as? Bool == false)
        #expect(nodes[1]["in_viewport"] as? Bool == false)
        #expect(nodes[1]["is_clipped"] as? Bool == true)
        #expect(nodes[1]["id"] as? String == "menu")

        #expect(
            Set(nodes[1].keys) == Set([
                "depth", "tag", "id", "classes", "role", "label", "text",
                "x", "y", "width", "height", "in_viewport", "is_clipped",
            ]),
            "a node row is this set and no more; a row never carries the result's viewport"
        )

        let viewport = try #require(body["viewport"] as? [String: Any])
        #expect(viewport["width"] as? Double == 1440)
        #expect(viewport["height"] as? Double == 900)
        #expect(Set(viewport.keys) == Set(["width", "height"]), "a viewport is a size, not a rect")
    }

    /// A read that reported no viewport must **omit** the key rather than send `0×0`. The two are
    /// different claims: `0×0` would say every element on the page is clipped, which is exactly the lie
    /// the flags exist to prevent.
    @Test("an unreported viewport is omitted, not zeroed")
    func anAbsentViewportIsOmitted() async throws {
        let world = World()
        world.page.outline = AgentDOMOutline(
            nodes: [.init(depth: 0, tag: "body")],
            nodeCount: 1, isTruncated: false, title: "Fixture", url: nil
        )

        let body = try payload(try await world.call("get_dom_outline", ["tab_id": "si_outline"]))
        #expect(body["viewport"] == nil, "a page that reported no viewport says nothing rather than 0×0")
        #expect(body.keys.contains("nodes"), "and the rest of the answer is still there")
    }

    /// The limit is stated where a client will meet it: v1 is viewport intersection only, so a flag of
    /// `false` means "outside the viewport", never "fully analysed for clipping".
    @Test("the note says the flags are viewport intersection only")
    func theNoteStatesTheLimit() async throws {
        let world = World()
        world.page.outline = AgentDOMOutline(
            nodes: [.init(depth: 0, tag: "body")],
            nodeCount: 1, isTruncated: false, title: "Fixture", url: nil
        )

        let reply = try await world.call("get_dom_outline", ["tab_id": "si_outline"])
        let note = try #require(reply["note"] as? String)
        #expect(note.contains("viewport intersection only"))
        #expect(note.contains("inner scroll container"))
    }
}
