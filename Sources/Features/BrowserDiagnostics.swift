import BaseKit
import Foundation

/// B5's one support action: gather a redacted archive without leaving the browser.
extension BrowserController {

    /// Writes a diagnostics zip to Downloads and reports where it went.
    ///
    /// Redaction is the service's job, not the view's: settings are reduced to counts and booleans,
    /// agent sessions to id/name/start, and logs are the content-free lines B3 already writes.
    public func exportDiagnostics() async {
        guard let diagnostics else {
            diagnosticsExportMessage = "Diagnostics are unavailable in this build."
            return
        }
        isExportingDiagnostics = true
        defer { isExportingDiagnostics = false }
        // `log show` and `ditto` are blocking subprocesses; keep them off the main actor so the
        // window stays live while a support archive is assembled.
        let currentSettings = settings
        let sessions = agentActivity.sessions
        let version = Self.bundleVersion
        let build = Self.bundleBuild
        do {
            let url = try await Task.detached(priority: .userInitiated) {
                try diagnostics.export(
                    settings: currentSettings,
                    agentSessions: sessions,
                    appVersion: version,
                    build: build
                )
            }.value
            diagnosticsExportURL = url
            diagnosticsExportMessage = "Wrote \(url.lastPathComponent)"
        } catch {
            diagnosticsExportURL = nil
            diagnosticsExportMessage = "Could not export diagnostics: \(error.localizedDescription)"
        }
    }

    /// The app's short version, from the bundle. A support archive that cannot name its build is
    /// not actionable, which is why this is read here rather than assumed.
    static var bundleVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }

    static var bundleBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    }
}
