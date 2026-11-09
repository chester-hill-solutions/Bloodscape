import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// `screenshot` through the whole surface: the schema, the inline base64 form, and the file form that
/// keeps a large capture out of the conversation (`FIELD-NOTES-16.md` §6).
///
/// The file form is the same spill `grep_page` uses — it must land inside the session's own directory,
/// owner-only, and report the size of what was written — so this proves the second caller of that
/// boundary as well as the wire shape.
@MainActor
@Suite("The screenshot tool")
struct ScreenshotToolTests {

    /// A page whose capture the test scripts, recording every request the host built.
    @MainActor
    private final class FakeScreenshotPage: AgentPageReading {
        var shot = AgentPageScreenshot(
            png: Data([0x89, 0x50, 0x4E, 0x47]),
            pixelWidth: 40,
            pixelHeight: 30,
            title: "A page",
            url: nil
        )
        var error: AgentPageReadError?
        private(set) var requests: [(fullPage: Bool, maxPixelSize: Int)] = []

        func agentPageScreenshot(
            itemID: SidebarItemID,
            maxPixelSize: Int,
            timeout: Duration
        ) async throws -> AgentPageScreenshot {
            try await agentPageScreenshot(
                itemID: itemID, fullPage: false, maxPixelSize: maxPixelSize, timeout: timeout
            )
        }

        func agentPageScreenshot(
            itemID: SidebarItemID,
            fullPage: Bool,
            maxPixelSize: Int,
            timeout: Duration
        ) async throws -> AgentPageScreenshot {
            requests.append((fullPage, maxPixelSize))
            if let error { throw error }
            return shot
        }

        func agentPageText(itemID: SidebarItemID, maxBytes: Int, timeout: Duration) async throws -> AgentPageText {
            throw AgentPageReadError.unsupported
        }
        func agentDistilledPage(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDistilledPage {
            throw AgentPageReadError.unsupported
        }
        func agentPageElements(itemID: SidebarItemID, maxHandles: Int, timeout: Duration) async throws -> AgentPageElements {
            throw AgentPageReadError.unsupported
        }
        func agentDOMOutline(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDOMOutline {
            throw AgentPageReadError.unsupported
        }
    }

    @MainActor
    private final class World {
        let page = FakeScreenshotPage()
        var state: AgentSurfaceState
        let directory: URL
        private var cachedHost: AgentSurfaceHost?

        init() {
            var workspace = Workspace.bootstrap(defaultProfileID: .mint())
            let agentProfile = EngineProfileID.mint()
            workspace.profiles.append(
                Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
            )
            var agentSpace = Space(title: "Agent", profileID: agentProfile)
            agentSpace.append(
                SidebarItem(id: SidebarItemID(rawValue: "si_shot"),
                            content: .tab(TabContent(url: URL(string: "https://a.test/doc")))),
                to: .unpinned
            )
            workspace.windows[0].spaces.append(agentSpace)
            state = AgentSurfaceState(
                workspace: workspace,
                history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
                downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
                activeWindowID: workspace.windows[0].id
            )
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("crab-shot-\(UUID().uuidString.prefix(8))")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func host() -> AgentSurfaceHost {
            if let cachedHost { return cachedHost }
            let host = AgentSurfaceHost(
                configuration: .init(supportDirectory: directory,
                                     socketPath: directory.appendingPathComponent("agent.sock").path,
                                     waitForCDPPort: false),
                stateProvider: { self.state },
                pageReader: page
            )
            cachedHost = host
            return host
        }

        func call(
            _ tool: String,
            _ arguments: [String: String],
            sessionID: String = "as_shot"
        ) async throws -> [String: Any] {
            let host = host()
            let reply = try await Task.detached {
                try host.call(tool, arguments: arguments, transport: .stdio, sessionID: sessionID)
            }.value
            return try #require(
                try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
            )
        }
    }

    /// The envelope's `data` is a JSON **string**, so a payload assertion decodes it once more.
    private func payloadData(_ payload: [String: Any]) throws -> [String: Any] {
        let raw = try #require(payload["data"] as? String)
        return try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
    }

    // MARK: Schema and validation

    @Test("the schema declares output as inline or file, defaulting to inline")
    func schema() throws {
        let descriptor = try #require(ToolCatalog.acting.first { $0.name == "screenshot" })
        let root = try #require(
            try JSONSerialization.jsonObject(with: Data(descriptor.inputSchema.utf8)) as? [String: Any]
        )
        #expect(root["required"] as? [String] == ["tab_id"])
        let properties = try #require(root["properties"] as? [String: Any])
        let output = try #require(properties["output"] as? [String: Any])
        #expect(output["enum"] as? [String] == ["inline", "file"])
        #expect(output["default"] as? String == "inline")
    }

    @Test("an omitted output normalises to inline, so dispatch never interprets absence")
    func outputDefaultsToInline() {
        guard case .success(let fields) = ToolCatalog.validate(
            "screenshot", arguments: ["tab_id": "si_1"]
        ) else {
            Issue.record("screenshot must accept its documented happy path")
            return
        }
        #expect(fields["output"] == "inline")
        #expect(fields["max_pixel_size"] == "1200")
        #expect(fields["full_page"] == "false")
    }

    @Test("a near-miss output value is refused rather than silently defaulted")
    func unknownOutputIsRefused() {
        guard case .failure(let error) = ToolCatalog.validate(
            "screenshot", arguments: ["tab_id": "si_1", "output": "to_file"]
        ) else {
            Issue.record("a near-miss output must not fall back to inline")
            return
        }
        #expect(error == .unknownValue("output", "to_file"))
    }

    // MARK: Inline

    @Test("the default form carries the image inline and names the file alternative")
    func inlineFormCarriesBase64() async throws {
        let world = World()
        world.page.shot = AgentPageScreenshot(
            png: Data([1, 2, 3, 4, 5]),
            pixelWidth: 20,
            pixelHeight: 10,
            title: "Inline",
            url: nil
        )

        let payload = try await world.call("screenshot", ["tab_id": "si_shot"])
        let data = try payloadData(payload)
        #expect(data["image_base64"] as? String == Data([1, 2, 3, 4, 5]).base64EncodedString())
        #expect(data["path"] == nil, "the inline form writes no file")
        #expect(data["bytes"] as? Int == 5)
        #expect(data["width"] as? Int == 20)
        #expect(data["format"] as? String == "png")

        let note = try #require(payload["note"] as? String)
        #expect(note.contains("output=file"), "the inline note must name the way out of the context cost")
    }

    // MARK: File form

    @Test("output=file writes inside the session's directory, owner-only, and returns path and bytes")
    func fileFormWritesOwnerOnly() async throws {
        let world = World()
        let png = Data(repeating: 0x42, count: 321)
        world.page.shot = AgentPageScreenshot(
            png: png,
            pixelWidth: 40,
            pixelHeight: 30,
            title: "File",
            url: nil,
            pageHeight: 30_000,
            capturedHeight: 20_000,
            isTruncated: true,
            cssWidth: 1_280,
            cssHeight: 20_000
        )

        let payload = try await world.call(
            "screenshot", ["tab_id": "si_shot", "output": "file", "full_page": "true"]
        )
        let data = try payloadData(payload)

        let path = try #require(data["path"] as? String)
        #expect(path.hasPrefix("/"), "the path a caller receives is absolute")
        #expect(path.hasSuffix(".png"))

        let base = AgentOutSpill.root(support: world.directory).resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        #expect(resolved.hasPrefix(base + "/"), "page pixels are written inside agent-out and nowhere else")
        #expect(resolved.hasPrefix(base + "/as_shot/"), "and inside this session's own directory")

        let file = try FileManager.default.attributesOfItem(atPath: path)
        #expect((file[.posixPermissions] as? NSNumber)?.intValue == 0o600, "a page image must not be world-readable")
        let directory = try FileManager.default.attributesOfItem(
            atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path
        )
        #expect((directory[.posixPermissions] as? NSNumber)?.intValue == 0o700)

        let written = try Data(contentsOf: URL(fileURLWithPath: path))
        #expect(written == png, "the file holds the same PNG the inline form would have sent")
        #expect(data["bytes"] as? Int == png.count, "bytes is the size of what was written")
        #expect(data["image_base64"] == nil, "the file form must not also send the image inline")
        #expect(data["truncated"] == nil, "the screenshot contract uses is_truncated, not grep's truncated key")
        #expect(data["is_truncated"] as? Bool == true)
        #expect(data["page_height"] as? Int == 30_000)
        #expect(data["captured_height"] as? Int == 20_000)
        #expect(data["css_width"] as? Int == 1_280)

        let note = try #require(payload["note"] as? String)
        #expect(note.contains("deleted when this session ends"), "the note must state the file's lifetime")
    }

    @Test("a capture refusal arrives as a typed failure, not an empty image")
    func refusalIsTyped() async throws {
        let world = World()
        world.page.error = .noPixels(SidebarItemID(rawValue: "si_shot"))

        do {
            _ = try await world.call("screenshot", ["tab_id": "si_shot", "output": "file"])
            Issue.record("expected noPixels")
        } catch let error as AgentPageReadError {
            #expect(error == .noPixels(SidebarItemID(rawValue: "si_shot")))
        }
    }
}
