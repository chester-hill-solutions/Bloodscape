import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@MainActor @Suite("Cooperation settings and site decisions")
struct CooperationSettingsTests {
    private func makeController(persistent: Bool = false) -> (BrowserController, FakeEngine) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine = FakeEngine()
        let controller = BrowserController.make(engine: engine, store: nil,
            history: HistoryStore(fileURL: root.appendingPathComponent("history.json")),
            downloads: DownloadStore(fileURL: root.appendingPathComponent("downloads.json")),
            settings: SettingsStore(fileURL: root.appendingPathComponent("settings.json"),
                settings: BrowserSettings(persistAgentSessions: persistent)))
        return (controller, engine)
    }

    @Test("persistent agent authentication is opt-in and uses a separate engine profile")
    func agentPersistenceIsExplicit() throws {
        let (temporary, engine1) = makeController()
        #expect(temporary.workspace.profiles.first { $0.isAgentProfile }?.isIncognito == true)
        #expect(engine1.profileRequests.contains(.init(name: "Agent", incognito: true)))
        let (persistent, engine2) = makeController(persistent: true)
        #expect(persistent.workspace.profiles.first { $0.isAgentProfile }?.isIncognito == false)
        #expect(engine2.profileRequests.contains(.init(name: "Agent", incognito: false)))
        #expect(persistent.workspace.agentProfileID != persistent.workspace.defaultProfileID)
    }

    @Test("older settings default to temporary agent storage and no site permissions")
    func olderSettingsAreSafe() throws {
        let settings = try JSONDecoder().decode(BrowserSettings.self, from: Data("{}".utf8))
        #expect(!settings.persistAgentSessions)
        #expect(settings.sitePermissions.isEmpty)
        let roundTrip = BrowserSettings(persistAgentSessions: true, sitePermissions: ["personal|https://example.com:443|camera": true])
        #expect(try JSONDecoder().decode(BrowserSettings.self, from: JSONEncoder().encode(roundTrip)) == roundTrip)
    }

    @Test("site decisions require matching origins and an explicit person choice")
    func siteDecisionIsScoped() throws {
        let (controller, engine) = makeController()
        let item = try #require(controller.activeItem)
        _ = controller.makeTab(for: item.id, in: .init(), bounds: .zero)
        let tab = try #require(engine.createdTabs.first)
        tab.state = .init(url: URL(string: "https://example.com/form"))
        let request = EnginePermissionRequest(permission: .camera, requestingOrigin: URL(string: "https://example.com"))
        #expect(controller.engineTab(tab, decidePermission: request) == .prompt)
        let notice = try #require(controller.pendingSitePermissions.first)
        controller.decideSitePermission(notice, allowed: true)
        #expect(controller.engineTab(tab, decidePermission: request) == .grant)
        #expect(controller.engineTab(tab, decidePermission: .init(permission: .camera, requestingOrigin: URL(string: "https://other.example"))) == .deny)
        #expect(controller.engineTab(tab, decidePermission: .init(permission: .microphone, requestingOrigin: URL(string: "https://example.com"))) == .prompt)
    }

    @Test("a personal media permission never authorizes an agent-controlled page")
    func mediaDoesNotCrossIntoAgentControl() throws {
        let (controller, engine) = makeController()
        controller.settings.sitePermissions["personal|https://example.com:443|camera"] = true
        let itemID = try controller.agentOpenTab(url: URL(string: "https://example.com"), spaceID: nil)
        let tab = try #require(controller.tab(for: itemID) as? FakeEngineTab)
        tab.state = .init(url: URL(string: "https://example.com"))
        #expect(controller.engineTab(tab, decidePermission: .init(permission: .camera, requestingOrigin: URL(string: "https://example.com"))) == .deny)
        #expect(controller.pendingSitePermissions.isEmpty)
        #expect(!engine.createdTabs.isEmpty)
    }
}
