import BaseKit
import Foundation

extension BrowserController {
    public var quickSwitchResults: [BrowserQuickSearchEntry] {
        guard let profileID = activeSpace?.profileID,
              let window = workspace.windows.first(where: { $0.id == windowID }) else { return [] }
        var entries: [BrowserQuickSearchEntry] = []
        var openURLs = Set<URL>()
        for space in window.spaces where space.profileID == profileID {
            for tier in SidebarTier.allCases {
                for item in space.items(in: tier) {
                    guard case .tab = item.content, let url = live(item.id).url ?? item.url else { continue }
                    openURLs.insert(url)
                    entries.append(.init(id: item.id.rawValue, title: displayTitle(for: item), url: url,
                        detail: space.title, kind: .tab, itemID: item.id))
                }
            }
        }
        if let active = activeItem?.id, let index = entries.firstIndex(where: { $0.itemID == active }) {
            entries.insert(entries.remove(at: index), at: 0)
        }
        if workspace.profile(profileID)?.isIncognito == false {
            entries += history.entries.filter { $0.profileID == profileID && !openURLs.contains($0.url) }.map {
                .init(id: $0.id.uuidString, title: $0.title.isEmpty ? $0.url.absoluteString : $0.title,
                      url: $0.url, detail: "History", kind: .history)
            }
        }
        return BrowserQuickSearch.search(quickSwitchQuery, entries: entries)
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
