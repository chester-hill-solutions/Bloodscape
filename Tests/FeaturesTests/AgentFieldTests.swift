import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Reading and writing one form field through the controller's page seams.
///
/// The engine is the fake, so this covers the gate, the byte cap and the honest `verified` flag —
/// the parts that are the browser's decision. The page script's own behaviour (a hidden textarea, a
/// framework listener) can only be measured against a real renderer, and is verified live.
@MainActor
@Suite("Form fields")
struct AgentFieldTests {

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
        let tab = engine.createdTabs.last!
        return Harness(controller: controller, tab: tab, itemID: item.id)
    }

    private let selector = #"textarea[name="messageContent.DragAndDropJson"]"#

    @Test("a hidden 15 KB field reads back byte for byte")
    func readsAHiddenField() async throws {
        let harness = makeHarness()
        let value = String(repeating: "{\"template\":\"x\"},", count: 900)
        harness.tab.fieldReport = EngineFieldReport(
            status: .ok,
            selector: selector,
            tag: "textarea",
            type: nil,
            value: value,
            valueLength: value.utf8.count,
            isTruncated: false
        )

        let field = try await harness.controller.agentPageField(
            itemID: harness.itemID, selector: selector, maxBytes: 65_536, timeout: .seconds(1)
        )
        #expect(field.value == value)
        #expect(field.valueLength == value.utf8.count)
        #expect(field.isTruncated == false)
        #expect(field.tag == "textarea")
        #expect(harness.tab.requestedFieldSelectors == [selector])
    }

    @Test("a capped read says it is a prefix and keeps the field's whole length")
    func reportsTruncation() async throws {
        let harness = makeHarness()
        let value = "abcdefghijklmnopqrstuvwxyz"
        harness.tab.fieldReport = EngineFieldReport(
            status: .ok, selector: selector, tag: "input", type: "text",
            value: value, valueLength: value.utf8.count
        )
        let field = try await harness.controller.agentPageField(
            itemID: harness.itemID, selector: selector, maxBytes: 10, timeout: .seconds(1)
        )
        #expect(field.value == "abcdefghij")
        #expect(field.valueLength == 26)
        #expect(field.isTruncated)
    }

    @Test("a password field is refused")
    func refusesPassword() async throws {
        let harness = makeHarness()
        harness.tab.fieldReport = EngineFieldReport(
            status: .refused, selector: selector, tag: "input", type: "password",
            reason: "password and file inputs are never read"
        )
        await #expect(throws: AgentPageReadError.self) {
            _ = try await harness.controller.agentPageField(
                itemID: harness.itemID, selector: selector, maxBytes: 100, timeout: .seconds(1)
            )
        }
    }

    @Test("an ambiguous selector names the count")
    func refusesAmbiguity() async throws {
        let harness = makeHarness()
        harness.tab.fieldReport = EngineFieldReport(
            status: .ambiguousField, count: 3, selector: selector
        )
        do {
            _ = try await harness.controller.agentPageField(
                itemID: harness.itemID, selector: selector, maxBytes: 100, timeout: .seconds(1)
            )
            Issue.record("expected ambiguousField")
        } catch let error as AgentPageReadError {
            #expect(error == .ambiguousField(selector, 3))
        }
    }

    @Test("a write reaches the engine with the exact selector and value, and reports verified")
    func writesAField() async throws {
        let harness = makeHarness()
        harness.tab.fieldWriteReport = EngineFieldWriteReport(
            status: .written, selector: selector, tag: "textarea", type: nil,
            valueLength: 5, events: ["input", "change"], verified: true
        )
        let write = try await harness.controller.agentSetField(
            itemID: harness.itemID, selector: selector, value: "hello", timeout: .seconds(1)
        )
        #expect(write.verified)
        #expect(write.events == ["input", "change"])
        #expect(harness.tab.requestedFieldWrites.count == 1)
        #expect(harness.tab.requestedFieldWrites.first?.selector == selector)
        #expect(harness.tab.requestedFieldWrites.first?.value == "hello")
    }

    @Test("a page that rewrites the field yields verified false, not a success")
    func reportsAnUnverifiedWrite() async throws {
        let harness = makeHarness()
        harness.tab.fieldWriteReport = EngineFieldWriteReport(
            status: .written, selector: selector, tag: "input", type: "text",
            valueLength: 5, events: ["input", "change"], verified: false,
            reason: "the page rewrote the field after input/change"
        )
        let write = try await harness.controller.agentSetField(
            itemID: harness.itemID, selector: selector, value: "hello", timeout: .seconds(1)
        )
        #expect(write.verified == false)
        #expect(write.reason?.contains("rewrote") == true)
    }

    @Test("an oversized value is refused before the page is touched")
    func refusesOversizedWrite() async throws {
        let harness = makeHarness()
        let huge = String(repeating: "x", count: 256 * 1024 + 1)
        await #expect(throws: AgentPageActionError.self) {
            _ = try await harness.controller.agentSetField(
                itemID: harness.itemID, selector: selector, value: huge, timeout: .seconds(1)
            )
        }
        #expect(harness.tab.requestedFieldWrites.isEmpty)
    }
}
