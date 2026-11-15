import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The person-facing bookmark path: ⌘D saves the live page, the star reflects the store, and the
/// saved link outlives the tab by being a suggestion source in its own right.
@MainActor @Suite("Bookmarks from the active page")
struct BookmarkControllerTests {
    private func harness() -> (BrowserController, SidebarItemID, SidebarItemID) {
        let personal = Profile(name: "Personal")
        let first = SidebarItem(content: .tab(.init(url: URL(string: "https://docs.example.org/guide"))))
        let second = SidebarItem(content: .tab(.init(url: URL(string: "https://news.example.org/today"))))
        let space = Space(title: "Reading", profileID: personal.id, unpinned: [first, second],
            content: [ContentPane(itemID: first.id)])
        let window = Window(spaces: [space], activeSpaceID: space.id)
        let controller = BrowserController(
            engine: FakeEngine(),
            workspace: .init(profiles: [personal], windows: [window]),
            windowID: window.id
        )
        return (controller, first.id, second.id)
    }

    @Test("⌘D saves the active page, the star is set, and pressing it again removes the bookmark")
    func toggle() {
        let (controller, first, _) = harness()
        #expect(!controller.isActivePageBookmarked)
        // Through the command, so the ⌘D path is covered rather than only the method behind it.
        controller.perform(CommandID("cmd.addBookmark"))
        #expect(controller.isActivePageBookmarked)
        #expect(controller.bookmarks.bookmarks.count == 1)
        #expect(controller.bookmarks.bookmarks.first?.title == "docs.example.org")
        controller.perform(CommandID("cmd.addBookmark"))
        #expect(!controller.isActivePageBookmarked)
        #expect(controller.bookmarks.bookmarks.isEmpty)
        #expect(controller.activeItem?.id == first)
    }

    @Test("a bookmark outlives the tab: it is still suggested after the tab navigates away")
    func outlivesTheTab() throws {
        let (controller, _, _) = harness()
        controller.toggleBookmarkForActiveTab()
        // The tab is no longer on the bookmarked address. The bookmark must remain a destination.
        controller.navigateActive(to: URL(string: "https://elsewhere.example/other")!)
        #expect(!controller.workspace.allItems.contains { $0.url?.path == "/guide" },
                "precondition: no open tab carries the bookmarked URL")
        controller.omniboxText = "docs"
        let entry = try #require(controller.omniboxSuggestions().first { $0.kind == .bookmark })
        #expect(entry.url.path == "/guide")
    }

    @Test("choosing a bookmark suggestion opens it in a new tab")
    func choosingABookmarkOpensIt() throws {
        let (controller, _, _) = harness()
        controller.toggleBookmarkForActiveTab()
        controller.navigateActive(to: URL(string: "https://elsewhere.example/other")!)
        controller.omniboxText = "docs"
        let entry = try #require(controller.omniboxSuggestions().first { $0.kind == .bookmark })
        let before = controller.workspace.allItems.count
        controller.chooseOmniboxSuggestion(entry)
        #expect(controller.activeItem?.url?.path == "/guide")
        #expect(controller.workspace.allItems.count == before + 1)
    }

    @Test("the Bookmarks panel filters by title and opens a saved page")
    func panel() throws {
        let (controller, _, _) = harness()
        controller.toggleBookmarkForActiveTab()
        controller.perform(CommandID("cmd.viewBookmarks"))
        #expect(controller.isBookmarksPresented)
        controller.bookmarksQuery = "guide"
        let bookmark = try #require(controller.bookmarkResults.first)
        controller.openBookmark(bookmark)
        #expect(!controller.isBookmarksPresented)
        #expect(controller.activeItem?.url?.path == "/guide")
    }
}
