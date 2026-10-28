import Foundation
import Testing

@testable import CefKit

@MainActor
@Suite("Persistent CEF profiles retain their isolation")
struct CefProfileCompatibilityTests {
    @Test("named profile storage is a direct child accepted by the Chrome runtime")
    func persistentCachePathIsAValidChromeProfile() throws {
        let root = URL(fileURLWithPath: "/tmp/crab-profile-test", isDirectory: true)
        let agent = try #require(CefProfile.cachePath(for: .persistent(name: "crab-agent"), rootCachePath: root))
        #expect(agent.path == "/tmp/crab-profile-test/crab-agent")
        #expect(agent.deletingLastPathComponent() == root)
    }

    @Test("profile names cannot escape the cache root")
    func profileNameCannotTraverseDirectories() throws {
        let root = URL(fileURLWithPath: "/tmp/crab-profile-test", isDirectory: true)
        for name in ["../../etc", "a/b", "a\\b", "...", ""] {
            let profile = try #require(CefProfile.cachePath(for: .persistent(name: name), rootCachePath: root))
            #expect(profile.deletingLastPathComponent() == root)
            #expect(profile != root)
        }
    }

    @Test("missing root is an error for an isolated persistent context, never a global nil context")
    func missingRootFailsClosed() throws {
        // Unit tests intentionally do not initialize CEF. This failure occurs before any CEF call.
        let profile = CefProfile.persistent(name: "crab-agent")
        do {
            _ = try profile.makeRequestContext()
            Issue.record("an isolated persistent profile must not return the global nil context")
        } catch CefProfileError.missingCacheRoot {
            // Expected.
        }
    }

    @Test("only an explicitly global profile supplies the nil global context")
    func explicitGlobalContextIsUnchanged() throws {
        #expect(try CefProfile.default.makeRequestContext() == nil)
    }

    @Test("persistent native browser creation waits for profile initialization")
    func onlyPersistentProfilesNeedAsynchronousCreation() {
        #expect(CefProfile.persistent(name: "crab-agent").requiresAsynchronousBrowserCreation)
        #expect(!CefProfile.default.requiresAsynchronousBrowserCreation)
        #expect(!CefProfile.incognito().requiresAsynchronousBrowserCreation)
    }
}
