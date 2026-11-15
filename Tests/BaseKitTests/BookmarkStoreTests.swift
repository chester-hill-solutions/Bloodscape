import BaseKit
import EngineBridge
import Foundation
import Testing

@Suite("Bookmarks are a durable, de-duplicated store")
struct BookmarkStoreTests {
    private func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }

    @Test("adding a URL saves it once and re-adding updates the title rather than duplicating")
    func dedupeByURL() {
        var store = BookmarkStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        let first = store.add(url("a"), title: "First")
        let second = store.add(url("a"), title: "Better title")
        #expect(first && second)
        #expect(store.bookmarks.count == 1)
        #expect(store.bookmarks.first?.title == "Better title")
        #expect(store.contains(url("a")))
    }

    @Test("non-navigable URLs are refused")
    func refusesPlaceholders() {
        var store = BookmarkStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        let blank = store.add(URL(string: "about:blank")!, title: "Blank")
        let file = store.add(URL(string: "file:///etc/hosts")!, title: "Hosts")
        #expect(!blank && !file)
        #expect(store.bookmarks.isEmpty)
    }

    @Test("removal works by URL and by id, and reports whether anything changed")
    func removal() throws {
        var store = BookmarkStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        store.add(url("a"), title: "A")
        store.add(url("b"), title: "B")
        let removed = try #require(store.bookmarks.first { $0.url == url("a") })
        let firstRemove = store.remove(id: removed.id)
        let secondRemove = store.remove(id: removed.id)
        let thirdRemove = store.remove(url: url("b"))
        let fourthRemove = store.remove(url: url("b"))
        #expect(firstRemove && !secondRemove && thirdRemove && !fourthRemove)
        #expect(store.bookmarks.isEmpty)
    }

    @Test("search ranks a title hit above a URL hit and is case/diacritic folded")
    func search() {
        var store = BookmarkStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        store.add(URL(string: "https://example.com/topic")!, title: "Unrelated")
        store.add(URL(string: "https://other.example/x")!, title: "Topic page")
        #expect(store.search("topic").map(\.title) == ["Topic page", "Unrelated"])
        store.add(URL(string: "https://cafe.example/")!, title: "Crème")
        #expect(store.search("creme").map(\.title) == ["Crème"])
    }

    @Test("the list is bounded newest-first")
    func boundedNewestFirst() throws {
        var store = BookmarkStore(fileURL: URL(fileURLWithPath: "/dev/null"), limit: 3)
        for index in 0..<5 {
            store.add(url("p\(index)"), title: "P\(index)",
                      at: Date(timeIntervalSince1970: TimeInterval(index)))
        }
        #expect(store.bookmarks.count == 3)
        #expect(store.bookmarks.map(\.title) == ["P4", "P3", "P2"])
    }

    @Test("round-trips through disk and tolerates a corrupt file")
    func persistence() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bookmarks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("bookmarks.json")

        var store = BookmarkStore(fileURL: file)
        store.add(url("a"), title: "A")
        try store.save()

        let loaded = BookmarkStore.load(from: file)
        #expect(loaded.bookmarks.map(\.title) == ["A"])

        try Data("not json".utf8).write(to: file)
        #expect(BookmarkStore.load(from: file).bookmarks.isEmpty)
    }

    @Test("saving after a corrupt load preserves the original bytes for recovery")
    func corruptOriginalIsPreserved() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bookmarks-recovery-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("bookmarks.json")
        let original = Data("{damaged original bookmarks".utf8)
        try original.write(to: file)
        var loaded = BookmarkStore.load(from: file)
        #expect(loaded.loadError != nil)
        #expect(loaded.recoveryURL != nil)
        #expect(try Data(contentsOf: file) == original, "loading never replaces the original")
        loaded.add(url("new"), title: "New bookmark")
        try loaded.save()

        let backups = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("bookmarks.recovery-") }
        #expect(backups.count == 1)
        if let backup = backups.first { #expect(try Data(contentsOf: backup) == original) }
        #expect(BookmarkStore.load(from: file).bookmarks.map(\.title) == ["New bookmark"])
        #expect(BookmarkStore.load(from: file).loadError == nil)
    }

    @Test("an unreadable bookmark location blocks replacement saves")
    func unreadableOriginalBlocksSaving() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bookmarks-unreadable-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var loaded = BookmarkStore.load(from: root)
        #expect(loaded.loadError != nil)
        loaded.add(url("new"), title: "New")
        #expect(throws: StoreError.self) { try loaded.save() }
        #expect(try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
    }

    @Test("profile remapping re-points saved rows, like history")
    func profileRemap() throws {
        var store = BookmarkStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        let old = EngineProfileID(rawValue: "pf_old")
        let fresh = EngineProfileID(rawValue: "pf_new")
        store.add(url("a"), title: "A", profileID: old)
        let changed = store.remapProfiles([old: fresh])
        #expect(changed == 1)
        #expect(store.bookmarks.first?.profileID == fresh)
        #expect(store.recent(limit: 10, inProfile: fresh).count == 1)
        #expect(store.recent(limit: 10, inProfile: old).isEmpty)
    }
}
