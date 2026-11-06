import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// `get_page_text`'s paging cursor through the whole surface: catalogue, validation, dispatch, payload.
///
/// The engine tests prove the script slices bytes correctly; this proves the *wire contract* a caller
/// pages against — `offset`/`next_offset`, the `mutation_gen` token, and the four statuses. The
/// failure these tests exist for is a caller that reads "empty text, not truncated" as "no more
/// text" when the page had actually re-rendered: every one of those cases is named here.
@MainActor
@Suite("The get_page_text cursor")
struct PageTextCursorTests {

    // MARK: Fixtures

    /// A page whose text and generation the test scripts. The slice arithmetic is the real
    /// `EnginePageTextReport.result`, so the fake models only the page half (encode, boundary,
    /// longest valid prefix) and the cursor rule has one implementation to move.
    @MainActor
    private final class FakePage: AgentPageReading {
        var text = ""
        var generation = 0
        var title = "A page"
        var url: String? = "https://a.test/doc"
        private(set) var offsets: [Int] = []
        private(set) var tokens: [Int?] = []
        private(set) var includeOptionLists: [Bool] = []

        func agentPageText(
            itemID: SidebarItemID,
            maxBytes: Int,
            timeout: Duration
        ) async throws -> AgentPageText {
            try await agentPageText(
                itemID: itemID, frameID: nil, offset: 0, expectedMutationGen: nil,
                maxBytes: maxBytes, timeout: timeout
            )
        }

        func agentPageText(
            itemID: SidebarItemID,
            frameID: String?,
            offset: Int,
            expectedMutationGen: Int?,
            maxBytes: Int,
            includeOptionLists: Bool,
            timeout: Duration
        ) async throws -> AgentPageText {
            self.includeOptionLists.append(includeOptionLists)
            return try await agentPageText(
                itemID: itemID, frameID: frameID, offset: offset,
                expectedMutationGen: expectedMutationGen, maxBytes: maxBytes, timeout: timeout
            )
        }

        func agentPageText(
            itemID: SidebarItemID,
            frameID: String?,
            offset: Int,
            expectedMutationGen: Int?,
            maxBytes: Int,
            timeout: Duration
        ) async throws -> AgentPageText {
            offsets.append(offset)
            tokens.append(expectedMutationGen)

            let bytes = Array(text.utf8)
            let total = bytes.count
            var start = min(max(offset, 0), total)
            while start < total, (bytes[start] & 0xC0) == 0x80 { start += 1 }
            let end = min(total, start + maxBytes + 1)
            var sliceEnd = end
            while sliceEnd > start, String(bytes: bytes[start..<sliceEnd], encoding: .utf8) == nil {
                sliceEnd -= 1
            }
            let slice = String(decoding: bytes[start..<sliceEnd], as: UTF8.self)
            let page = EnginePageTextReport(
                nonce: "fake",
                totalBytes: total,
                offset: start,
                mutationGen: generation,
                text: slice
            ).result(maxBytes: maxBytes, expectedMutationGen: expectedMutationGen)
            return AgentPageText(
                text: page.text,
                isTruncated: page.isTruncated,
                title: title,
                url: url,
                offset: page.offset,
                nextOffset: page.nextOffset,
                totalBytes: page.totalBytes,
                mutationGen: page.mutationGen,
                staleMutationGen: page.staleMutationGen
            )
        }

        func agentDistilledPage(
            itemID: SidebarItemID,
            maxNodes: Int,
            timeout: Duration
        ) async throws -> AgentDistilledPage {
            throw AgentPageReadError.unsupported
        }
        func agentPageElements(
            itemID: SidebarItemID,
            maxHandles: Int,
            timeout: Duration
        ) async throws -> AgentPageElements {
            throw AgentPageReadError.unsupported
        }
        func agentDOMOutline(
            itemID: SidebarItemID,
            maxNodes: Int,
            timeout: Duration
        ) async throws -> AgentDOMOutline {
            throw AgentPageReadError.unsupported
        }
        func agentPageScreenshot(
            itemID: SidebarItemID,
            maxPixelSize: Int,
            timeout: Duration
        ) async throws -> AgentPageScreenshot {
            throw AgentPageReadError.unsupported
        }
    }

    @MainActor
    private final class World {
        let page = FakePage()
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
                SidebarItem(id: SidebarItemID(rawValue: "si_doc"),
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
                .appendingPathComponent("crab-cursor-\(UUID().uuidString.prefix(8))")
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

        func call(_ tool: String, _ arguments: [String: String]) async throws -> [String: Any] {
            let host = host()
            let reply = try await Task.detached {
                try host.call(tool, arguments: arguments, transport: .stdio, sessionID: "as_cursor")
            }.value
            return try #require(
                try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
            )
        }

        /// The envelope's `data` is a JSON **string**, so a payload assertion decodes it once more.
        func payload(_ tool: String, _ arguments: [String: String]) async throws -> [String: Any] {
            let envelope = try await call(tool, arguments)
            let raw = try #require(envelope["data"] as? String)
            return try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        }
    }

    // MARK: Paging

    @Test("get_page_text pages a multi-byte document to completion")
    func pagesAMultiByteDocument() async throws {
        let world = World()
        world.page.text = "Café — déjà vu — 日本語 — 😀é"
        world.page.generation = 5

        var assembled = ""
        var offset = 0
        var token: Int?
        var pages = 0
        while true {
            var arguments: [String: String] = [
                "tab_id": "si_doc", "limit": "4", "offset": String(offset),
            ]
            if let token { arguments["mutation_gen"] = String(token) }
            let payload = try await world.payload("get_page_text", arguments)

            let text = try #require(payload["text"] as? String)
            #expect(text.contains("\u{FFFD}") == false, "page \(pages) must not contain a replacement character")
            #expect(payload["offset"] as? Int == offset)
            assembled += text
            offset = try #require(payload["next_offset"] as? Int)
            token = payload["mutation_gen"] as? Int
            pages += 1

            let status = try #require(payload["status"] as? String)
            if status == "end" { break }
            try #require(pages < 1_000, "the cursor must advance, or the loop never ends")
        }

        #expect(assembled == world.page.text, "the pages must concatenate to the original")
        #expect(offset == world.page.text.utf8.count)
    }

    @Test("a first read omits the token and is never refused as stale")
    func aFirstReadHasNoToken() async throws {
        let world = World()
        world.page.text = "hello"
        world.page.generation = 42

        let payload = try await world.payload("get_page_text", ["tab_id": "si_doc", "limit": "4"])

        #expect(payload["status"] as? String == "more")
        #expect(payload["text"] as? String == "hell")
        #expect(payload["mutation_gen"] as? Int == 42)
        #expect(world.page.tokens == [nil], "a first read carries no token, not 0")
    }

    @Test("a read at the total offset is empty, not truncated, and says it is the end")
    func aReadAtTheEndIsEmpty() async throws {
        let world = World()
        world.page.text = "héllo"
        world.page.generation = 5
        let total = world.page.text.utf8.count

        let payload = try await world.payload(
            "get_page_text",
            ["tab_id": "si_doc", "limit": "4", "offset": String(total), "mutation_gen": "5"]
        )

        #expect(payload["status"] as? String == "end")
        #expect(payload["text"] as? String == "")
        #expect(payload["truncated"] as? Bool == false)
        #expect(payload["next_offset"] as? Int == total)
        #expect(payload["total_bytes"] as? Int == total)
    }

    @Test("an empty page is named empty, not the end and not stale")
    func anEmptyPageIsNamed() async throws {
        let world = World()
        world.page.text = ""
        world.page.generation = 3

        let payload = try await world.payload("get_page_text", ["tab_id": "si_doc"])

        #expect(payload["status"] as? String == "empty")
        #expect(payload["text"] as? String == "")
        #expect(payload["truncated"] as? Bool == false)
        #expect(payload["total_bytes"] as? Int == 0)
    }

    // MARK: The token

    @Test("a stale token is refused with the current offset and generation")
    func aStaleTokenIsRefused() async throws {
        let world = World()
        world.page.text = "0123456789"
        world.page.generation = 4

        let first = try await world.payload(
            "get_page_text",
            ["tab_id": "si_doc", "limit": "4", "offset": "0", "mutation_gen": "4"]
        )
        #expect(first["status"] as? String == "more")
        let next = try #require(first["next_offset"] as? Int)

        // The page re-renders between pages. The old offset still exists numerically, but it no
        // longer names the same bytes — which is exactly the silent shift DEC-22 forbids.
        world.page.generation = 9
        let envelope = try await world.call(
            "get_page_text",
            ["tab_id": "si_doc", "limit": "4", "offset": String(next), "mutation_gen": "4"]
        )
        let raw = try #require(envelope["data"] as? String)
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])

        #expect(payload["status"] as? String == "stale")
        #expect(payload["text"] as? String == "")
        #expect(payload["truncated"] as? Bool == false)
        #expect(payload["mutation_gen"] as? Int == 9, "the refusal names the current generation")
        #expect(payload["offset"] as? Int == next, "and the offset the read was attempted at")
        #expect(payload["next_offset"] as? Int == 0, "a moved document restarts at 0")

        let note = try #require(envelope["note"] as? String)
        #expect(note.contains("9"), "the note names the token to retry with: \(note)")
        #expect(note.contains("offset 0"), "and the safe place to restart: \(note)")
    }

    // MARK: Validation

    @Test("a cursor without its token is refused at the catalogue")
    func aCursorWithoutATokenIsRefused() async throws {
        let world = World()
        await #expect(throws: ToolArgumentError.missing("mutation_gen")) {
            _ = try await world.call("get_page_text", ["tab_id": "si_doc", "offset": "4"])
        }
    }

    @Test("include_option_lists is defaulted off and reaches the page reader when set")
    func includeOptionListsReachesTheReader() async throws {
        let world = World()
        world.page.text = "hello"
        _ = try await world.payload("get_page_text", ["tab_id": "si_doc"])
        _ = try await world.payload(
            "get_page_text", ["tab_id": "si_doc", "include_option_lists": "true"]
        )
        #expect(world.page.includeOptionLists == [false, true])
    }

    @Test("an out-of-range offset is refused with the range it enforced")
    func anOutOfRangeOffsetIsRefused() async throws {
        let world = World()
        await #expect(throws: ToolArgumentError.outOfRange("offset", 1_000_001, 0...1_000_000)) {
            _ = try await world.call("get_page_text", ["tab_id": "si_doc", "offset": "1000001"])
        }
        await #expect(throws: ToolArgumentError.outOfRange("mutation_gen", -1, 0...Int.max)) {
            _ = try await world.call(
                "get_page_text", ["tab_id": "si_doc", "offset": "4", "mutation_gen": "-1"]
            )
        }
    }
}
