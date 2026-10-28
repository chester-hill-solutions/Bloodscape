import AppKit
import BaseKit
import Foundation

extension BrowserController {
    public var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
    }

    public func checkForUpdates() {
        guard !isCheckingUpdates else { return }
        isCheckingUpdates = true
        updateStatus = "Checking for updates…"
        let feed = (Bundle.main.object(forInfoDictionaryKey: "CrabUpdateFeedURL") as? String).flatMap(URL.init(string:))
        AppLog.update.notice("check started current=\(self.currentVersion, privacy: .public) configured=\(feed != nil, privacy: .public)")
        Task { @MainActor in
            defer { isCheckingUpdates = false }
            do {
                availableRelease = try await BrowserUpdateChecker.check(currentVersion: currentVersion, feedURL: feed)
                updateStatus = availableRelease.map { "Version \($0.version) is available." } ?? "You're up to date."
                if let release = availableRelease {
                    AppLog.update.notice("update available version=\(release.version, privacy: .public)")
                } else {
                    AppLog.update.notice("up to date current=\(self.currentVersion, privacy: .public)")
                }
            } catch {
                availableRelease = nil
                updateStatus = String(describing: error)
                let failure = error as NSError
                AppLog.update.error("check failed domain=\(failure.domain, privacy: .public) code=\(failure.code, privacy: .public)")
            }
        }
    }

    public func openReleaseDownload(_ url: URL) {
        guard url.scheme?.lowercased() == "https", url.host != nil else { return }
        NSWorkspace.shared.open(url)
    }
}
