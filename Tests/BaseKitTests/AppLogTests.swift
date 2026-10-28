import Testing
@testable import BaseKit

/// The logging surface is a contract, not a convention: support reads these categories, and a
/// renamed or merged category silently breaks the first question they ask.
@Suite("Diagnostic logging")
struct AppLogTests {

    @Test("the subsystem and categories are stable")
    func categoriesAreStable() {
        #expect(AppLog.subsystem == "com.chesterhillsolutions.crabscape")
        #expect(AppLog.Category.allCases.map(\.rawValue) == [
            "launch", "engine", "workspace", "agent", "policy", "update",
        ])
    }
}
