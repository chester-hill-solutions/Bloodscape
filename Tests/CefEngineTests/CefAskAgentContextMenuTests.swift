import CefKit
import EngineBridge
import Foundation
import Testing

@testable import CefEngine

@Suite("Ask agent uses only the offered native context")
struct CefAskAgentContextMenuTests {
    private let request = EngineContextMenuRequest(viewportPoint: .init(x: 12, y: 34),
                                                   selectionText: "chosen 🦀", isEditable: true)

    @Test("CEF coordinates remain in viewport space with the original link and selection")
    func contextSnapshot() {
        let link = URL(string: "https://example.invalid/path?q=selection")!
        let value = CefAskAgentContextMenu.request(from: .init(x: 12, y: 34, linkURL: link,
                                                               selectionText: "chosen 🦀", isEditable: true))
        #expect(value.viewportPoint == .init(x: 12, y: 34))
        #expect(value.linkURL == link)
        #expect(value.selectionText == "chosen 🦀")
        #expect(value.isEditable)
        #expect((CefMenuModel.userCommandIDFirst...CefMenuModel.userCommandIDLast).contains(CefAskAgentContextMenu.commandID))
    }

    @Test("opt-out, invalid coordinates and dismissed menus cannot produce an ask")
    func refusedOrDismissed() {
        var menu = CefAskAgentContextMenu()
        let refused = menu.offer(request, allowed: false)
        #expect(!refused)
        let refusedSelection = menu.takeRequest(commandID: 26_501, matching: request)
        #expect(refusedSelection == nil)
        let invalidPoint = menu.offer(.init(viewportPoint: .init(x: -.infinity, y: 0)), allowed: true)
        #expect(!invalidPoint)
        let offered = menu.offer(request, allowed: true)
        #expect(offered)
        menu.dismiss()
        let dismissedSelection = menu.takeRequest(commandID: 26_501, matching: request)
        #expect(dismissedSelection == nil)
    }

    @Test("an unrelated default command leaves the offered ask intact, which is consumed once")
    func commandIdentity() {
        var menu = CefAskAgentContextMenu()
        let offered = menu.offer(request, allowed: true)
        #expect(offered)
        let unrelatedCommand = menu.takeRequest(commandID: 100, matching: request)
        #expect(unrelatedCommand == nil)
        let selected = menu.takeRequest(commandID: 26_501, matching: request)
        #expect(selected == request)
        let duplicateSelection = menu.takeRequest(commandID: 26_501, matching: request)
        #expect(duplicateSelection == nil)
        let offeredAgain = menu.offer(request, allowed: true)
        #expect(offeredAgain)
        var changed = request
        changed.viewportPoint.y += 1
        let changedSelection = menu.takeRequest(commandID: 26_501, matching: changed)
        #expect(changedSelection == nil)
    }
}
