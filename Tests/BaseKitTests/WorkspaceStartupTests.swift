import BaseKit
import EngineBridge
import Foundation
import Testing

@Suite("Workspace startup preserves durable data and rejected originals")
struct WorkspaceStartupTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("crab-startup-" + UUID().uuidString)
    }

    @Test("disabling tab restore preserves saved work, profiles, pins and documents")
    func freshTabsKeepDurableWorkspace() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = Profile(name: "Default")
        let privateProfile = Profile(name: "Private", isIncognito: true)
        let favorite = SidebarItem(content: .tab(.init(url: URL(string: "https://favorite.example"))))
        let pinned = SidebarItem(content: .tab(.init(url: URL(string: "https://pinned.example"))))
        let ordinary = SidebarItem(content: .tab(.init(url: URL(string: "https://ordinary.example"))))
        let secret = SidebarItem(content: .tab(.init(url: URL(string: "https://private.example"))))
        let document = SidebarItem(content: .easel(.init(title: "Saved canvas")))
        let personal = Space(title: "Personal", profileID: profile.id, topApps: [favorite], pinned: [pinned],
                             unpinned: [ordinary, document], content: [.init(itemID: ordinary.id)])
        let privateSpace = Space(title: "Private", profileID: privateProfile.id, unpinned: [secret],
                                 content: [.init(itemID: secret.id)])
        var saved = Workspace(profiles: [profile, privateProfile],
                              windows: [Window(spaces: [personal, privateSpace], activeSpaceID: privateSpace.id)])
        let work = try saved.submitWork(sessionID: "author", title: "Kept answer", summary: "Durable evidence")
        let store = WorkspaceStore(url: root.appendingPathComponent("workspace.json"))
        try store.save(saved)

        let startup = WorkspaceStartup.load(store: store, restoringTabs: false)
        let result = startup.workspace
        #expect(result.workItems == [work])
        #expect(result.profiles == saved.profiles)
        let restored = try #require(result.space(personal.id))
        #expect(restored.topApps == [favorite])
        #expect(restored.pinned == [pinned])
        #expect(restored.unpinned.contains(document))
        #expect(!restored.unpinned.contains { $0.id == ordinary.id })
        #expect(result.archive.map(\.id).contains(ordinary.id))
        #expect(!result.archive.map(\.id).contains(secret.id))
        #expect(result.space(privateSpace.id)?.content.isEmpty == true)
        #expect(restored.content.count == 1)
        let freshItem = try #require(restored.content.first.flatMap { result.item($0.itemID) })
        #expect(freshItem.url == nil)
        #expect(startup.isFreshStart)
        #expect(startup.recoveryURL == nil)
    }

    @Test("an unsupported original remains byte-for-byte intact while new work uses recovery")
    func rejectedOriginalUsesSeparateStore() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = WorkspaceStore(url: root.appendingPathComponent("workspace.json"))
        let original = Data(#"{"schemaVersion":999,"document":{"sentinel":"future data"}}"#.utf8)
        try original.write(to: store.url)

        let startup = WorkspaceStartup.load(store: store, restoringTabs: true)
        let recovery = try #require(startup.store)
        #expect(recovery.url != store.url)
        #expect(startup.recoveryURL == recovery.url)
        try recovery.save(startup.workspace)
        #expect(try Data(contentsOf: store.url) == original)
        #expect(try recovery.load() == startup.workspace)
    }

    @Test("restart chooses the newest valid recovery and skips a newer corrupt candidate")
    func newestValidRecoverySurvivesAnotherLaunch() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = WorkspaceStore(url: root.appendingPathComponent("workspace.json"))
        let original = Data("unreadable original".utf8)
        try original.write(to: store.url)
        var expected: WorkItem?
        for (name, timestamp, valid) in [("old", 1_000.0, true), ("latest", 2_000.0, true), ("corrupt", 3_000.0, false)] {
            let recovery = WorkspaceStore(url: root.appendingPathComponent("workspace.recovery-" + name + ".json"))
            if valid {
                var workspace = Workspace.bootstrap(defaultProfileID: .mint())
                let work = try workspace.submitWork(sessionID: "author", title: name, summary: "Saved in recovery")
                try recovery.save(workspace)
                if name == "latest" { expected = work }
            } else { try Data("corrupt recovery".utf8).write(to: recovery.url) }
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: timestamp)],
                                                   ofItemAtPath: recovery.url.path)
        }
        let startup = WorkspaceStartup.load(store: store, restoringTabs: true)
        let expectedWork = try #require(expected)
        #expect(startup.workspace.workItems == [expectedWork])
        #expect(startup.store?.url.lastPathComponent == "workspace.recovery-latest.json")
        #expect(try Data(contentsOf: store.url) == original)
    }

    @Test("repairing a saved workspace without windows does not discard its durable work")
    func missingWindowsKeepSavedWork() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        var saved = Workspace(profiles: [Profile(name: "Default")])
        let work = try saved.submitWork(sessionID: "author", title: "Existing review", summary: "Keep me")
        let store = WorkspaceStore(url: root.appendingPathComponent("workspace.json"))
        try store.save(saved)
        let startup = WorkspaceStartup.load(store: store, restoringTabs: true)
        #expect(startup.workspace.workItems == [work])
        #expect(!startup.workspace.windows.isEmpty)
        #expect(startup.workspace.profiles == saved.profiles)
    }
}
