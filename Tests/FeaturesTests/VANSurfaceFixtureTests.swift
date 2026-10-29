import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The VAN-shaped procedure at the controller seam: create, read, write, verify and delete a hidden
/// 15 KB model and its visible fields, with no CDP. The live counterpart is
/// `scripts/van-surface-smoke.sh`, which runs the same procedure through the real MCP socket.
@MainActor
@Suite("VAN-shaped surface fixture")
struct VANSurfaceFixtureTests {

    private struct Harness {
        var controller: BrowserController
        var tab: FakeEngineTab
        var itemID: SidebarItemID
    }

    private func makeHarness() -> Harness {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )
        let item = SidebarItem(content: .tab(TabContent(url: nil)))
        let space = Space(
            title: "Agent",
            profileID: agentProfile,
            unpinned: [item],
            content: [ContentPane(itemID: item.id)]
        )
        workspace.windows[0].spaces.append(space)
        workspace.windows[0].activeSpaceID = space.id

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        _ = controller.makeTab(for: item.id, in: NSView(), bounds: .zero)
        return Harness(controller: controller, tab: engine.createdTabs.last!, itemID: item.id)
    }

    private func box(_ x: Double) -> EngineElementHandles.Box {
        EngineElementHandles.Box(x: x, y: 10, width: 40, height: 20)
    }

    @Test("create, read, write, verify and delete over the page verbs")
    func fullProcedure() async throws {
        let harness = makeHarness()
        let tab = harness.tab
        let payload = String(repeating: "x", count: 15_000)

        // The page's three buttons, each at a distinct point. `onClick` models the fixture's JS.
        tab.elementHandles = EngineElementHandles(
            elements: [
                .init(handle: "eh_create", role: "button", text: "Create message", box: box(5)),
                .init(handle: "eh_save", role: "button", text: "Save", box: box(15)),
                .init(handle: "eh_delete", role: "button", text: "Delete", box: box(25)),
            ],
            isTruncated: false
        )
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "button", box: box(5)),
            EngineElementBoxSlot(found: true, role: "button", box: box(15)),
            EngineElementBoxSlot(found: true, role: "button", box: box(25)),
        ]

        tab.fieldReports["#model"] = EngineFieldReport(
            status: .ok, selector: "#model", tag: "textarea", value: "", valueLength: 0
        )
        tab.fieldReports["#subject"] = EngineFieldReport(
            status: .ok, selector: "#subject", tag: "input", type: "text", value: "", valueLength: 0
        )
        tab.fieldReports["#body"] = EngineFieldReport(
            status: .ok, selector: "#body", tag: "textarea", value: "", valueLength: 0
        )
        tab.fieldReports["#state"] = EngineFieldReport(
            status: .ok, selector: "#state", tag: "input", type: "text", value: "idle", valueLength: 4
        )
        for selector in ["#model", "#subject", "#body"] {
            tab.fieldWriteReports[selector] = EngineFieldWriteReport(
                status: .written, selector: selector, tag: "textarea",
                valueLength: 0, events: ["input", "change"], verified: true
            )
        }

        tab.onClick = { point in
            switch point.x {
            case 25:
                let model = #"{"subject":"Initial subject","body":"Initial body","payload":"\#(payload)"}"#
                tab.fieldReports["#model"]?.value = model
                tab.fieldReports["#model"]?.valueLength = model.utf8.count
                tab.fieldReports["#subject"]?.value = "Initial subject"
                tab.fieldReports["#state"]?.value = "created"
            case 35:
                tab.fieldReports["#state"]?.value = "saved:Edited subject"
            case 45:
                tab.fieldReports["#model"]?.value = ""
                tab.fieldReports["#model"]?.valueLength = 0
                tab.fieldReports["#subject"]?.value = ""
                tab.fieldReports["#state"]?.value = "deleted"
            default:
                break
            }
        }

        // Create.
        _ = try await harness.controller.agentClick(
            itemID: harness.itemID, handle: "eh_create", clickCount: 1
        )
        let created = try await harness.controller.agentPageField(
            itemID: harness.itemID, selector: "#model", maxBytes: 20_000, timeout: .seconds(1)
        )
        #expect(created.valueLength > 15_000)
        #expect(created.value.contains("Initial subject"))

        // Read the visible subject.
        let subject = try await harness.controller.agentPageField(
            itemID: harness.itemID, selector: "#subject", maxBytes: 100, timeout: .seconds(1)
        )
        #expect(subject.value == "Initial subject")

        // Write the hidden model and the visible fields.
        let edited = #"{"subject":"Edited subject","body":"Edited body","payload":"\#(payload)"}"#
        let write = try await harness.controller.agentSetField(
            itemID: harness.itemID, selector: "#model", value: edited, timeout: .seconds(1)
        )
        #expect(write.verified)
        #expect(write.events == ["input", "change"])

        // Verify through the page's Save button, which reads the model.
        _ = try await harness.controller.agentClick(
            itemID: harness.itemID, handle: "eh_save", clickCount: 1
        )
        let saved = try await harness.controller.agentPageField(
            itemID: harness.itemID, selector: "#state", maxBytes: 100, timeout: .seconds(1)
        )
        #expect(saved.value == "saved:Edited subject")

        // Delete.
        _ = try await harness.controller.agentClick(
            itemID: harness.itemID, handle: "eh_delete", clickCount: 1
        )
        let deleted = try await harness.controller.agentPageField(
            itemID: harness.itemID, selector: "#model", maxBytes: 20_000, timeout: .seconds(1)
        )
        #expect(deleted.value.isEmpty)
        let state = try await harness.controller.agentPageField(
            itemID: harness.itemID, selector: "#state", maxBytes: 100, timeout: .seconds(1)
        )
        #expect(state.value == "deleted")
    }
}
