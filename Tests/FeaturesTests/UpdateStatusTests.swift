import BaseKit
import Foundation
import Testing

@testable import Features

/// The update panel's two states are driven by one pure predicate, so the status line and the
/// "required" warning cannot disagree. A required update must still be offered — an earlier
/// implementation threw from the checker and left the person told to update with no button.
@MainActor
@Suite("Update status")
struct UpdateStatusTests {
    private func release(
        version: String, minimum: String?
    ) throws -> BrowserRelease {
        try BrowserRelease(
            version: version,
            downloadURL: URL(string: "https://example.test/CrabScape.zip")!,
            minimumSupportedVersion: minimum
        )
    }

    @Test("a build below the feed's floor is required, and the boundary is inclusive")
    func requiredBelowFloor() throws {
        let update = try release(version: "3.0", minimum: "2.0")

        #expect(BrowserController.isUpdateRequired(update, currentVersion: "1.0"))
        #expect(BrowserController.isUpdateRequired(update, currentVersion: "1.9.9"))
        #expect(!BrowserController.isUpdateRequired(update, currentVersion: "2.0"),
                "the floor build itself is supported")
        #expect(!BrowserController.isUpdateRequired(update, currentVersion: "2.1"))
    }

    @Test("a feed with no floor never marks an update required")
    func noFloorIsOptional() throws {
        let update = try release(version: "3.0", minimum: nil)

        #expect(!BrowserController.isUpdateRequired(update, currentVersion: "1.0"))
    }

    @Test("an unreadable current version is treated as optional, never as required")
    func invalidCurrentVersionIsNotRequired() throws {
        let update = try release(version: "3.0", minimum: "2.0")

        #expect(!BrowserController.isUpdateRequired(update, currentVersion: "development"))
    }
}
