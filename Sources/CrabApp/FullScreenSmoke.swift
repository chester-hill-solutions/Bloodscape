#if DEBUG
import AppKit
import BaseKit
import Features
import Foundation

/// Live regression for the full-screen window loss.
///
/// The original fault was measured as `1 → 2 → 0` windows: toggling full screen lost the only
/// window and macOS saved that state. A unit test cannot enter full screen without a window server,
/// so this runs inside the app and asserts the one fact the unit tests cannot see: the same window
/// is still visible after a round trip.
///
/// Enabled with `CRAB_FULLSCREEN_SMOKE=1`; writes `fullscreen-smoke.json` into the support directory
/// and terminates. DEBUG only, like the other smoke drivers.
enum FullScreenSmoke {
    static func startIfRequested(controller: BrowserController, supportDirectory: URL) {
        guard ProcessInfo.processInfo.environment["CRAB_FULLSCREEN_SMOKE"] == "1" else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard let window = controller.hostWindow else {
                write(["ok": false, "reason": "no host window"], to: supportDirectory)
                NSApp.terminate(nil)
                return
            }

            // A full-screen transition is only defined for the active app.
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(1))

            // A previous run may have left macOS's saved state in full screen. Start from the
            // ordinary state so the round trip is the thing under test.
            if window.styleMask.contains(.fullScreen) {
                controller.perform(CommandID("cmd.toggleFullScreen"))
                try? await Task.sleep(for: .seconds(2))
            }

            let before = countContentWindows()
            controller.perform(CommandID("cmd.toggleFullScreen"))
            try? await Task.sleep(for: .seconds(2))
            let entered = window.styleMask.contains(.fullScreen)
            let during = countContentWindows()

            controller.perform(CommandID("cmd.toggleFullScreen"))
            try? await Task.sleep(for: .seconds(2))
            let exited = !window.styleMask.contains(.fullScreen)
            let after = countContentWindows()
            let survived = window.isVisible && NSApp.windows.contains { $0 === window }

            let ok = entered && exited && survived && before == 1 && during == 1 && after == 1
            write([
                "ok": ok,
                "before": before,
                "during": during,
                "after": after,
                "enteredFullScreen": entered,
                "exitedFullScreen": exited,
                "sameWindowVisible": survived,
            ], to: supportDirectory)
            NSApp.terminate(nil)
        }
    }

    /// The window a person means by "the window": titled, visible, and not one of AppKit's
    /// full-screen transition helpers or the status item.
    @MainActor
    private static func countContentWindows() -> Int {
        NSApp.windows.filter {
            $0.isVisible && $0.level == .normal && !($0 is NSPanel) && $0.title == "CrabScape"
        }.count
    }

    private static func write(_ result: [String: Any], to directory: URL) {
        let url = directory.appendingPathComponent("fullscreen-smoke.json")
        guard let data = try? JSONSerialization.data(
            withJSONObject: result, options: [.prettyPrinted, .sortedKeys]
        ) else { return }
        try? data.write(to: url, options: .atomic)
        FileHandle.standardError.write(Data(("FULLSCREEN-SMOKE \(String(decoding: data, as: UTF8.self))\n").utf8))
    }
}
#endif
