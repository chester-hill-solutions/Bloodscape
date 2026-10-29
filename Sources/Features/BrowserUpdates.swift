import AppKit
import BaseKit
import Foundation

extension BrowserController {
    public var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
    }

    /// Whether the feed says this build is below its supported floor. Pure and static so the panel
    /// and the status line cannot disagree about "required".
    public static func isUpdateRequired(_ release: BrowserRelease, currentVersion: String) -> Bool {
        guard let current = BrowserVersion(currentVersion),
              let minimum = release.minimumSupportedVersion.flatMap(BrowserVersion.init)
        else { return false }
        return current < minimum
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
                updateStatus = availableRelease.map { release in
                    Self.isUpdateRequired(release, currentVersion: currentVersion)
                        ? "Version \(release.version) is required. This build is no longer supported."
                        : "Version \(release.version) is available."
                } ?? "You're up to date."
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

    /// Opens the release page in the system browser. The fallback for a feed with no digest, and for
    /// an install the app cannot perform (a development build, a read-only location).
    public func openReleaseDownload(_ url: URL) {
        guard url.scheme?.lowercased() == "https", url.host != nil else { return }
        NSWorkspace.shared.open(url)
    }

    /// Downloads, verifies and installs a release, then relaunches into it.
    ///
    /// Every step that could install the wrong thing refuses instead: the bytes must match the
    /// feed's SHA-256, the archive must contain exactly one app, that app must be this bundle id,
    /// newer than the installed version, and signed by this app's Apple team. Only then is it copied
    /// beside the installed app and swapped in atomically.
    ///
    /// A feed without a digest is not an error: it means the publisher has not signed off on the
    /// bytes, so the person gets the download page instead of an install the app cannot verify.
    public func installUpdate(_ release: BrowserRelease) {
        guard !isInstallingUpdate else { return }
        guard release.sha256 != nil else {
            openReleaseDownload(release.downloadURL)
            return
        }

        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension.lowercased() == "app" else {
            updateStatus = String(describing: UpdateInstallError.notRunningFromAnApplication)
            return
        }
        let identifier = Bundle.main.bundleIdentifier
            ?? "com.chesterhillsolutions.crabscape"
        let team = UpdateSignature.teamIdentifier(ofAppAt: appURL)
        let installer = UpdateInstaller(
            currentAppURL: appURL, currentVersion: currentVersion,
            expectedBundleIdentifier: identifier, expectedTeamIdentifier: team
        )

        isInstallingUpdate = true
        updateStatus = "Downloading version \(release.version)…"
        AppLog.update.notice("update install started version=\(release.version, privacy: .public) signed=\(team != nil, privacy: .public)")
        Task { @MainActor in
            defer { isInstallingUpdate = false }
            do {
                let archive = try await UpdateDownloader().download(release)
                defer { archive.discard() }
                updateStatus = "Verifying version \(release.version)…"
                let staged = try installer.stage(archive)
                updateStatus = "Installing version \(release.version)…"
                try installer.install(staged)
                AppLog.update.notice("update installed version=\(release.version, privacy: .public)")
                updateStatus = "Restarting into \(release.version)…"
                if let relaunchApplication {
                    relaunchApplication(appURL)
                } else {
                    Self.relaunch(appURL)
                }
            } catch {
                updateStatus = String(describing: error)
                let failure = error as NSError
                AppLog.update.error(
                    "update install failed domain=\(failure.domain, privacy: .public) code=\(failure.code, privacy: .public)"
                )
            }
        }
    }

    /// Smoke seam for the relaunch step, so a launch test can prove the installed copy comes back
    /// without driving the whole panel. Production reaches the same function from ``installUpdate``.
    public func scheduleRelaunchForUpdate() {
        Self.relaunch(Bundle.main.bundleURL)
    }

    /// Launches the freshly installed copy as a new instance, then quits this one.
    ///
    /// `open -n` rather than `NSWorkspace.openApplication`: the old instance is still running, and
    /// without `-n` LaunchServices would simply activate it — the app would appear to restart into
    /// the version it just replaced.
    ///
    /// The launch is **detached until this process exits**, because the new instance binds the same
    /// agent socket: starting it while the old one still holds `agent.sock` is a bind race that can
    /// leave the fresh copy without an agent surface. A tiny shell waits for this pid to disappear
    /// and then opens the app. It is spawned, not waited on: the old process must be free to quit.
    private static func relaunch(_ appURL: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open -n \"$2\"",
            "crab-relaunch",
            String(ProcessInfo.processInfo.processIdentifier),
            appURL.path,
        ]
        do {
            try process.run()
        } catch {
            let failure = error as NSError
            AppLog.update.error(
                "relaunch failed domain=\(failure.domain, privacy: .public) code=\(failure.code, privacy: .public)"
            )
            return
        }
        AppLog.update.notice("update relaunch scheduled")
        NSApp.terminate(nil)
    }
}
