#if DEBUG
import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation

/// An opt-in integration probe for a disposable loopback download fixture, never a production path.
///
/// It exists because `FIELD-NOTES-10.md` §4 reports Drive downloads landing as extensionless
/// `~/Downloads/.com.chesterhillsolutions.crabscape.*` temp files. This probe exercises the
/// ordinary case — a person-profile tab, a `Content-Disposition: attachment` response, an explicit
/// destination chosen by `BrowserController` — and records what actually reached disk. If the temp
/// name reproduces, the artifact names the file; if not, the Drive path is different and the note
/// stays an open site-specific measurement.
@MainActor
enum DownloadSmoke {
    private static var started = false

    static func startIfRequested(controller: BrowserController, supportDirectory: URL) {
        let environment = ProcessInfo.processInfo.environment
        guard let rawURL = environment["CRAB_DOWNLOAD_SMOKE_URL"] else { return }
        guard !started else { log("ignored duplicate start request"); return }
        guard let url = URL(string: rawURL),
              url.scheme == "http", url.host() == "127.0.0.1", url.port != nil,
              url.path == "/index.html", url.query == nil, url.fragment == nil,
              url.user == nil, url.password == nil else {
            log("refused: fixture must be http://127.0.0.1:<port>/index.html without credentials, query, or fragment")
            return
        }
        guard let rawSupport = environment["CRAB_SUPPORT_DIR"], rawSupport.hasPrefix("/") else {
            log("refused: CRAB_SUPPORT_DIR must name an absolute disposable directory")
            return
        }
        let support = supportDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let requested = URL(fileURLWithPath: rawSupport).standardizedFileURL.resolvingSymlinksInPath()
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let sharedTemporary = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        guard requested.path == support.path else {
            log("refused: effective support directory differs from CRAB_SUPPORT_DIR")
            return
        }
        guard support.path.hasPrefix(sharedTemporary + "/") || support.path.hasPrefix(temporary + "/") else {
            log("refused: effective support directory is outside disposable temporary roots")
            return
        }
        started = true
        log("guard passed; scheduling probe in \(support.path)")
        Task { @MainActor in await Probe(controller: controller, support: support, url: url).run() }
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data(("download smoke: " + message + "\n").utf8))
    }

    private struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    @MainActor
    private final class Probe {
        let controller: BrowserController
        let support: URL
        let url: URL

        init(controller: BrowserController, support: URL, url: URL) {
            self.controller = controller
            self.support = support
            self.url = url
        }

        func run() async {
            let downloads = support.appendingPathComponent("downloads", isDirectory: true)
            var result: [String: Any] = ["status": "started"]
            do {
                try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
                controller.settings.downloadsDirectory = downloads
                DownloadSmoke.log("downloads directory \(downloads.path)")

                let before = Set(controller.activeSpace?.allItems.map(\.id) ?? [])
                controller.openTab(url: url)
                guard let item = controller.activeSpace?.allItems.first(where: { !before.contains($0.id) }),
                      let tab = controller.ensureTab(for: item.id) else {
                    throw Failure("the fixture tab was not created")
                }
                _ = try await page(tab, containing: "Download")

                guard await tab.beginProgrammaticInput(timeout: Duration.seconds(2)) else {
                    throw Failure("the renderer did not acknowledge programmatic input activation")
                }
                try await click(tab, selector: "#download")
                DownloadSmoke.log("clicked the Content-Disposition link")
                try await waitForDownloads(count: 1)
                try await click(tab, selector: "#download-blob")
                DownloadSmoke.log("clicked the blob link")
                try await waitForDownloads(count: 2)

                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .seconds(10))
                while clock.now < deadline,
                      controller.downloads.items.contains(where: { $0.state == .inProgress }) {
                    try await Task.sleep(for: .milliseconds(50))
                }
                let contents = (try? FileManager.default.contentsOfDirectory(atPath: downloads.path).sorted()) ?? []
                let items: [[String: Any]] = controller.downloads.items.map { download in
                    [
                        "file_name": download.fileName,
                        "destination": download.destination?.path ?? "",
                        "exists": download.destination.map {
                            FileManager.default.fileExists(atPath: $0.path)
                        } ?? false,
                        "state": download.state.rawValue,
                    ]
                }
                let complete = controller.downloads.items.allSatisfy { $0.state == .completed }
                result = [
                    "status": complete ? "completed" : "incomplete",
                    "items": items,
                    "contents": contents,
                    "count": controller.downloads.items.count,
                ]
            } catch {
                result = ["status": "failed", "error": "\(error)"]
            }
            let data = try? JSONSerialization.data(
                withJSONObject: result, options: [.prettyPrinted, .sortedKeys]
            )
            try? data?.write(to: support.appendingPathComponent("download-smoke.json"))
            FileHandle.standardError.write(Data(
                ("DOWNLOAD-SMOKE " + String(decoding: data ?? Data(), as: UTF8.self) + "\n").utf8
            ))
        }

        private func click(_ tab: any EngineTab, selector: String) async throws {
            guard let match = await tab.requestSelectorMatch(
                      selector: selector, timeout: Duration.seconds(2)
                  ),
                  let handle = match.match.handle,
                  let element = await tab.requestElementBox(
                      handle: handle, timeout: Duration.seconds(2)
                  )?.slot.element,
                  element.isActionable else {
                throw Failure("\(selector) was not actionable")
            }
            tab.sendClick(
                at: EnginePoint(
                    x: element.box.x + element.box.width / 2,
                    y: element.box.y + element.box.height / 2
                ),
                clickCount: 1
            )
        }

        private func waitForDownloads(count: Int) async throws {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(10))
            while clock.now < deadline {
                if controller.downloads.items.count >= count,
                   controller.downloads.items.allSatisfy({ $0.state != .inProgress }) {
                    return
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw Failure("expected \(count) completed downloads; store held \(controller.downloads.items.count)")
        }

        private func page(_ tab: any EngineTab, containing expected: String) async throws -> String {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(10))
            var last = "no page response"
            while clock.now < deadline {
                if let report = await tab.requestPageText(maxBytes: 8_192, timeout: .milliseconds(500)) {
                    last = report.text
                    if report.text.contains(expected) && !tab.state.isLoading { return report.text }
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw Failure("expected \(expected); observed \(last)")
        }
    }
}
#endif
