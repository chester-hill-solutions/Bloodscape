import BaseKit
import Foundation

extension BrowserController {
    /// The person's candidate destinations, in the tie-break order both surfaces use:
    /// **open tabs → bookmarks → history**. Duplicates are dropped by URL, so a page that is both
    /// open and bookmarked appears once, as the tab.
    ///
    /// This is the single source for the omnibox dropdown and the ⌘K palette. Two builders would
    /// drift; one is what makes "the omnibox and the palette suggest the same thing" true.
    ///
    /// History is profile-scoped and suppressed in an incognito space (`SECURITY-REVIEW.md` SR-9).
    /// Bookmarks are the person's explicit saves and are shown in every space, as in Chrome.
    public func suggestionCandidates(limit: Int = 200) -> [BrowserQuickSearchEntry] {
        guard let profileID = activeSpace?.profileID,
              let window = workspace.windows.first(where: { $0.id == windowID }) else { return [] }
        var tabEntries: [BrowserQuickSearchEntry] = []
        var seen = Set<URL>()
        for space in window.spaces where space.profileID == profileID {
            for tier in SidebarTier.allCases {
                for item in space.items(in: tier) {
                    guard case .tab = item.content, let url = live(item.id).url ?? item.url else { continue }
                    seen.insert(url)
                    tabEntries.append(.init(id: item.id.rawValue, title: displayTitle(for: item), url: url,
                        detail: space.title, kind: .tab, itemID: item.id))
                }
            }
        }
        if let active = activeItem?.id, let index = tabEntries.firstIndex(where: { $0.itemID == active }) {
            tabEntries.insert(tabEntries.remove(at: index), at: 0)
        }

        var candidates = tabEntries
        for bookmark in bookmarks.bookmarks where !seen.contains(bookmark.url) {
            seen.insert(bookmark.url)
            candidates.append(.init(id: bookmark.id.uuidString, title: bookmark.displayTitle,
                url: bookmark.url, detail: "Bookmark", kind: .bookmark))
        }
        if workspace.profile(profileID)?.isIncognito == false {
            for entry in history.entries
            where entry.profileID == profileID && !seen.contains(entry.url) {
                seen.insert(entry.url)
                candidates.append(.init(id: entry.id.uuidString,
                    title: entry.title.isEmpty ? entry.url.absoluteString : entry.title,
                    url: entry.url, detail: "History", kind: .history))
            }
        }
        return Array(candidates.prefix(limit))
    }

    /// Omnibox suggestions for the text currently in the field.
    ///
    /// Uses the same ranking as the quick-switch palette so the two surfaces agree, and honours
    /// the query — a match's score is a property of the entry, not of who is asking.
    public func omniboxSuggestions(limit: Int = 8) -> [BrowserQuickSearchEntry] {
        Omnibox.suggest(omniboxText, entries: suggestionCandidates(), limit: limit)
    }

    /// Commits a chosen suggestion. A tab that is already open is selected; a bookmark or history
    /// entry opens a new tab, exactly as the palette does. This is the person's own path — no agent
    /// policy is involved, and the omnibox's own write (the chosen title) follows the same last-write
    /// rules as a typed submission.
    public func chooseOmniboxSuggestion(_ result: BrowserQuickSearchEntry) {
        guard omniboxSuggestions(limit: 1000).contains(where: { $0.id == result.id }) else { return }
        isOmniboxEditing = false
        if let itemID = result.itemID, let space = workspace.spaceContaining(item: itemID) {
            select(space: space.id)
            select(item: itemID)
        } else {
            omniboxText = result.title
            markOmniboxClean(result.title)
            openTab(url: result.url)
        }
        requestOmniboxBlur()
    }

    public var quickSwitchResults: [BrowserQuickSearchEntry] {
        BrowserQuickSearch.search(quickSwitchQuery, entries: suggestionCandidates())
    }

    public func chooseQuickSwitchResult(_ result: BrowserQuickSearchEntry) {
        guard quickSwitchResults.contains(where: { $0.id == result.id }) else { return }
        isQuickSwitchPresented = false
        if let itemID = result.itemID, let space = workspace.spaceContaining(item: itemID) {
            select(space: space.id)
            select(item: itemID)
        } else { openTab(url: result.url) }
    }
}
