import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@testable import Features

/// Creating and switching profiles: each one gets a stable storage identity and its own space, and
/// switching selects that space instead of moving the current tabs to another identity.
@MainActor
@Suite("Profiles")
struct ProfileSwitchingTests {

    private func makeController() -> (BrowserController, FakeEngine, EngineProfileID) {
        let defaultProfile = EngineProfileID.mint()
        let workspace = Workspace.bootstrap(defaultProfileID: defaultProfile)
        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        return (controller, engine, defaultProfile)
    }

    @Test("creating a profile uses its storage identity and gives it a space")
    func createsAProfile() {
        let (controller, engine, _) = makeController()
        let before = controller.switchableProfiles.count
        controller.profileDraftName = "Work"
        controller.createProfile()

        #expect(controller.switchableProfiles.count == before + 1)
        let created = controller.switchableProfiles.first { $0.name == "Work" }
        let profile = try? #require(created)
        #expect(profile?.isAgentProfile == false)
        #expect(profile?.storageID.isEmpty == false)
        #expect(controller.activeProfileID == profile?.id)
        #expect(controller.window?.spaces.contains { $0.profileID == profile?.id } == true)
        // The engine is addressed by storageID, never the display name.
        #expect(engine.profileRequests.last?.name == profile?.storageID)
    }

    @Test("a duplicate profile name is refused")
    func refusesDuplicateNames() {
        let (controller, _, _) = makeController()
        controller.profileDraftName = "Work"
        controller.createProfile()
        let count = controller.switchableProfiles.count

        controller.profileDraftName = "work"
        controller.createProfile()
        #expect(controller.switchableProfiles.count == count)
        #expect(controller.profileError?.contains("already exists") == true)
    }

    @Test("switching back selects the default profile's existing space")
    func switchesBack() throws {
        let (controller, _, defaultProfile) = makeController()
        controller.profileDraftName = "Work"
        controller.createProfile()
        #expect(controller.activeProfileID != defaultProfile)

        controller.switchToProfile(defaultProfile)
        #expect(controller.activeProfileID == defaultProfile)
        #expect(controller.isProfileSwitcherPresented == false)
    }

    @Test("alignProfiles addresses the default by name and every other profile by storage identity")
    func alignsByStorageIdentity() {
        let defaultProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: defaultProfile)
        let work = Profile(name: "Work")
        workspace.profiles.append(work)
        let engine = FakeEngine()

        BrowserController.alignProfiles(&workspace, with: engine)

        #expect(engine.profileRequests.map(\.name) == ["Default", work.storageID])
        #expect(engine.profileRequests.allSatisfy { $0.incognito == false })
    }
}
