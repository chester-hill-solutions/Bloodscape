import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The omnibox's suggestion list is the `BaseKit` ranking applied to the person's own destinations.
/// These tests prove the *scoping* and the *selection* semantics, which is where a suggestion feature
/// usually goes wrong: offering another profile's tab, or duplicating a tab that is already open.
@MainActor @Suite("Omnibox suggestions")
struct OmniboxSuggestionTests {
    private func harness(incognito: Bool = false) -> (BrowserController, SidebarItemID, SidebarItemID) {
        let personal = incognito
            ? Profile(name: "Private", isIncognito: true)
            : Profile(name: "Personal")
        let other = Profile(name: "Other")
        let open = SidebarItem(content: .tab(.init(url: URL(string: "https://docs.example.org/guide"))))
        let foreign = SidebarItem(content: .tab(.init(url: URL(string: "https://hidden.example/docs"))))
        let space = Space(title: "Reading", profileID: personal.id, unpinned: [open],
            content: [ContentPane(itemID: open.id)])
        let window = Window(
            spaces: [space, .init(title: "Other", profileID: other.id, unpinned: [foreign])],
            activeSpaceID: space.id
        )
        var history = HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        history.record(URL(string: "https://docs.example.org/getting-started")!,
                       title: "Getting Started", profileID: personal.id)
        history.record(URL(string: "https://elsewhere.example/page")!,
                       title: "Elsewhere", profileID: other.id)
        let controller = BrowserController(
            engine: FakeEngine(),
            workspace: .init(profiles: [personal, other], windows: [window]),
            windowID: window.id,
            history: history
        )
        return (controller, open.id, foreign.id)
    }

    @Test("typing a few characters surfaces the person's own visited page")
    func suggestsOwnHistory() throws {
        let (controller, _, _) = harness()
        controller.omniboxText = "docs"
        let suggestions = controller.omniboxSuggestions()
        #expect(suggestions.contains { $0.url.path == "/getting-started" },
                "a page visited yesterday should be offered after three characters")
        #expect(suggestions.allSatisfy { $0.url.host() != "hidden.example" },
                "another profile's tab must never appear")
        #expect(suggestions.allSatisfy { $0.url.host() != "elsewhere.example" },
                "another profile's history must never appear")
    }

    @Test("an open tab is offered as a destination and selecting it switches rather than duplicates")
    func selectsAnOpenTab() throws {
        let (controller, openID, _) = harness()
        controller.omniboxText = "guide"
        let entry = try #require(controller.omniboxSuggestions().first { $0.itemID == openID })
        let itemsBefore = controller.workspace.allItems.count
        controller.chooseOmniboxSuggestion(entry)
        #expect(controller.activeItem?.id == openID)
        #expect(controller.workspace.allItems.count == itemsBefore, "an already-open tab is not reopened")
        #expect(!controller.isOmniboxEditing)
    }

    @Test("choosing a history suggestion opens a new tab")
    func opensAHistorySuggestion() throws {
        let (controller, _, _) = harness()
        controller.omniboxText = "getting"
        let entry = try #require(controller.omniboxSuggestions().first { $0.kind == .history })
        let itemsBefore = controller.workspace.allItems.count
        controller.chooseOmniboxSuggestion(entry)
        #expect(controller.workspace.allItems.count == itemsBefore + 1)
        #expect(controller.activeItem?.url?.path == "/getting-started")
        #expect(!controller.isOmniboxEditing)
    }

    @Test("an incognito space offers open tabs but never history")
    func incognitoSuppressesHistory() {
        let (controller, openID, _) = harness(incognito: true)
        controller.omniboxText = "guide"
        let suggestions = controller.omniboxSuggestions()
        #expect(suggestions.contains { $0.itemID == openID })
        #expect(suggestions.allSatisfy { $0.kind != .history },
                "incognito must not surface a durable history row")
    }

    @Test("an empty query has nothing to suggest")
    func emptyQueryYieldsNoSuggestions() {
        let (controller, _, _) = harness()
        controller.omniboxText = "   "
        #expect(controller.omniboxSuggestions().isEmpty)
    }
}
