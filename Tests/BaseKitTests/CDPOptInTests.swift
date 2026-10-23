import EngineBridge
import XCTest

@testable import BaseKit

/// `RemoteDebugging` lives on `EngineConfiguration`, and spelling that out at every call site would
/// bury the tests in a prefix.
private typealias RemoteDebugging = EngineConfiguration.RemoteDebugging

/// Whether the unauthenticated DevTools endpoint is exposed, and what has to be true for that.
///
/// These tests exist because the answer used to be "always, in the build a developer runs". An
/// external agent found the published port, read a logged-in session and wrote to a live document
/// with no grant and no capability check. CDP cannot be authenticated (the protocol has no mechanism
/// for it) and cannot be profile-scoped (the port is process-wide and DevTools targets span every
/// request context), so its only boundary is *whether it was switched on* — which makes "off by
/// default, fail closed" the security property, and worth pinning precisely.
final class CDPOptInTests: XCTestCase {

    // MARK: The default is off

    func testNothingAskedForMeansOff() {
        XCTAssertEqual(RemoteDebugging.optedIn(environment: [:], settingsEnabled: false), .disabled)
    }

    func testTheSettingAloneTurnsItOn() {
        XCTAssertEqual(RemoteDebugging.optedIn(environment: [:], settingsEnabled: true), .ephemeral)
    }

    /// An agent-driven run needs to override the persisted value without editing the user's settings,
    /// which is why the environment variable exists and why it wins.
    func testTheEnvironmentVariableOverridesTheSettingInBothDirections() {
        XCTAssertEqual(
            RemoteDebugging.optedIn(environment: ["CRAB_CDP": "on"], settingsEnabled: false), .ephemeral,
            "a one-off run must be able to ask without changing what the user saved"
        )
        XCTAssertEqual(
            RemoteDebugging.optedIn(environment: ["CRAB_CDP": "off"], settingsEnabled: true), .disabled,
            "an explicit off must beat an on that is persisted, or it cannot be used to *stop* it"
        )
    }

    // MARK: Fail closed

    /// A typo must never be the thing that exposes a machine. Every unrecognised value leaves it off,
    /// including values that read like a yes.
    func testUnrecognisedValuesFailClosed() {
        for value in ["yes please", "enabled", "true-ish", "maybe", "2", "-1", "abcdef"] {
            XCTAssertEqual(
                RemoteDebugging.optedIn(environment: ["CRAB_CDP": value], settingsEnabled: false), .disabled,
                "\(value) must not enable an unauthenticated port — but it must still lose to the setting"
            )
        }
    }

    /// A value that reads like a yes *does* win over a persisted off, so the spellings have to be the
    /// ones people actually type.
    func testTheObviousAffirmativesAreAccepted() {
        for value in ["1", "on", "yes", "true", "ephemeral", "ON", "  On  "] {
            XCTAssertEqual(
                RemoteDebugging.optedIn(environment: ["CRAB_CDP": value], settingsEnabled: false), .ephemeral,
                "\(value) is a spelling somebody will use"
            )
        }
    }

    func testEmptyOrBlankIsTreatedAsNotAskedFor() {
        for value in ["", "   "] {
            XCTAssertEqual(RemoteDebugging.optedIn(environment: ["CRAB_CDP": value], settingsEnabled: true),
                           .ephemeral,
                           "a blank variable must not silently mean off when the setting asks for on")
        }
    }

    // MARK: A port may be requested instead

    func testAValidPortIsHonoured() {
        XCTAssertEqual(RemoteDebugging.optedIn(environment: ["CRAB_CDP": "9222"], settingsEnabled: false),
                       .fixed(9222))
    }

    /// CEF documents 1024–65535 for a fixed port and treats 0 as "disabled", so an out-of-range number
    /// is not a port request. Refusing rather than clamping matters: clamping 80 to something valid
    /// would open a port nobody asked for.
    func testAnOutOfRangePortIsRefusedRatherThanClamped() {
        for value in ["0", "80", "1023", "65536", "99999"] {
            XCTAssertEqual(RemoteDebugging.optedIn(environment: ["CRAB_CDP": value], settingsEnabled: false),
                           .disabled, "\(value) is not a port this browser will bind")
        }
    }

    // MARK: It survives a save

    /// The decoder reads each key with `decodeIfPresent`, so a field added without a matching line
    /// would keep its declaration default forever — and a user's "on" would silently revert to "off"
    /// on the next write. That is the failure this pins.
    func testTheOptInSurvivesARoundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-cdp-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("settings.json")

        var settings = BrowserSettings.default
        XCTAssertFalse(settings.remoteDebuggingEnabled, "off is the default and must stay the default")
        settings.remoteDebuggingEnabled = true

        var store = SettingsStore(fileURL: url)
        try store.update(settings)

        XCTAssertTrue(SettingsStore.load(from: url).settings.remoteDebuggingEnabled,
                      "an opt-in that does not survive a relaunch is not an opt-in")
    }

    func testAnOlderSettingsFileWithoutTheKeyStillDecodes() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-cdp-old-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("settings.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        // A file written before this field existed: it must decode, and it must decode as off.
        try Data(#"{"settings":{"searchEngine":"bing","restoreSessionOnLaunch":true}}"#.utf8).write(to: url)
        let loaded = SettingsStore.load(from: url).settings
        XCTAssertEqual(loaded.searchEngine, .bing)
        XCTAssertFalse(loaded.remoteDebuggingEnabled)
    }
}
