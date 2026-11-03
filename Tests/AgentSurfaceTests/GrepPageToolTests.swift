import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// `grep_page` through the whole surface: catalogue, validation, dispatch, payload, and the file spill.
///
/// The seam tests prove the controller asks the engine the right question and the script tests prove the
/// search; this proves the *wire shape* a caller receives — the exact keys, the normalised defaults, the
/// literal rule reaching the page unparsed — and, separately and more carefully, the one place this
/// surface writes **page content** to disk: where it goes, who can read it, and how long it lives.
@MainActor
@Suite("The grep_page tool")
struct GrepPageToolTests {

    /// A page whose search the test scripts, recording every query the host built.
    @MainActor
    private final class FakeGrepPage: AgentPageReading {
        var grep = AgentGrep(matches: [], total: 0, isTruncated: false)
        var error: AgentPageReadError?
        private(set) var queries: [EngineGrepQuery] = []

        func agentPageGrep(
            itemID: SidebarItemID,
            query: EngineGrepQuery,
            timeout: Duration
        ) async throws -> AgentGrep {
            queries.append(query)
            if let error { throw error }
            return grep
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
        func agentPageScreenshot(itemID: SidebarItemID, maxPixelSize: Int, timeout: Duration) async throws -> AgentPageScreenshot {
            throw AgentPageReadError.unsupported
        }
    }

    @MainActor
    private final class World {
        let page = FakeGrepPage()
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
                SidebarItem(id: SidebarItemID(rawValue: "si_grep"),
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
                .appendingPathComponent("crab-grep-\(UUID().uuidString.prefix(8))")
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
            sessionID: String = "as_grep"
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

    private func grep(_ matches: [EngineGrepMatch], total: Int? = nil, truncated: Bool = false) -> AgentGrep {
        AgentGrep(matches: matches, total: total ?? matches.count, isTruncated: truncated)
    }

    // MARK: Schema

    @Test("the schema requires tab_id and query, and declares the bounded, defaulted arguments")
    func schema() throws {
        let descriptor = try #require(ToolCatalog.acting.first { $0.name == "grep_page" })
        let root = try #require(
            try JSONSerialization.jsonObject(with: Data(descriptor.inputSchema.utf8)) as? [String: Any]
        )
        #expect(root["required"] as? [String] == ["tab_id", "query"])

        let properties = try #require(root["properties"] as? [String: Any])
        let maxMatches = try #require(properties["max_matches"] as? [String: Any])
        #expect(maxMatches["type"] as? String == "integer")
        #expect(maxMatches["minimum"] as? Int == 1)
        #expect(maxMatches["maximum"] as? Int == 50)
        #expect(maxMatches["default"] as? Int == 20)

        let output = try #require(properties["output"] as? [String: Any])
        #expect(output["enum"] as? [String] == ["inline", "file"])
        #expect(output["default"] as? String == "inline")

        #expect(descriptor.returnsPageContent, "a snippet is the page's own words, so the descriptor must warn")
    }

    // MARK: Validation

    @Test("an absent or blank query is missing, and the defaults are normalised in")
    func validationDefaults() throws {
        #expect(ToolCatalog.validate("grep_page", arguments: ["tab_id": "si_1"]) == .failure(.missing("query")))
        #expect(ToolCatalog.validate("grep_page", arguments: ["tab_id": "si_1", "query": "   "]) == .failure(.missing("query")))
        #expect(
            ToolCatalog.validate("grep_page", arguments: ["tab_id": "si_1", "query": "  need  "])
                == .success(["tab_id": "si_1", "query": "need", "max_matches": "20", "output": "inline"]),
            "the query is trimmed and the two defaulted arguments are filled in, so the host never sees an absent one"
        )
    }

    @Test("a query is capped and the cap is a refusal, never a silent truncation")
    func queryCap() {
        #expect(throws: ToolArgumentError.outOfRange("query", 1_025, 1...1_024)) {
            _ = try ToolCatalog.validate(
                "grep_page", arguments: ["tab_id": "si_1", "query": String(repeating: "a", count: 1_025)]
            ).get()
        }
    }

    @Test("max_matches is its own range, and the failure names it")
    func matchBound() {
        #expect(throws: ToolArgumentError.outOfRange("max_matches", 51, 1...50)) {
            _ = try ToolCatalog.validate(
                "grep_page", arguments: ["tab_id": "si_1", "query": "x", "max_matches": "51"]
            ).get()
        }
        #expect(throws: ToolArgumentError.outOfRange("max_matches", 0, 1...50)) {
            _ = try ToolCatalog.validate(
                "grep_page", arguments: ["tab_id": "si_1", "query": "x", "max_matches": "0"]
            ).get()
        }
    }

    /// A near-miss must not silently fall back to inline: a caller that asked for a file and got a list
    /// would conclude the file form is broken.
    @Test("output is a closed set")
    func outputIsClosed() {
        #expect(throws: ToolArgumentError.unknownValue("output", "file:")) {
            _ = try ToolCatalog.validate(
                "grep_page", arguments: ["tab_id": "si_1", "query": "x", "output": "file:"]
            ).get()
        }
        #expect(
            ToolCatalog.validate("grep_page", arguments: ["tab_id": "si_1", "query": "x", "output": "file"])
                == .success(["tab_id": "si_1", "query": "x", "max_matches": "20", "output": "file"])
        )
    }

    // MARK: The inline payload

    @Test("inline returns the contract's keys and the page's own values")
    func returnsTheContractShape() async throws {
        let world = World()
        world.page.grep = grep(
            [
                EngineGrepMatch(before: "the quick ", match: "brown", after: " fox"),
                EngineGrepMatch(before: "a ", match: "brown", after: " bear"),
            ],
            total: 9,
            truncated: true
        )

        let payload = try await world.call("grep_page", ["tab_id": "si_grep", "query": "brown"])
        let data = try payloadData(payload)

        #expect(data["tab_id"] as? String == "si_grep")
        #expect(data["total"] as? Int == 9)
        #expect(data["truncated"] as? Bool == true)

        let matches = try #require(data["matches"] as? [[String: Any]])
        #expect(matches.count == 2)
        #expect(matches[0]["before"] as? String == "the quick ")
        #expect(matches[0]["match"] as? String == "brown")
        #expect(matches[0]["after"] as? String == " fox")

        // The defaulted arguments reached the reader normalised.
        let query = try #require(world.page.queries.first)
        #expect(query.maxMatches == 20)
        #expect(query.frameID == nil)
        #expect(query.maxBytes == EngineGrep.bodyByteLimit)
    }

    /// The literal rule is the security decision, so it is asserted where a caller meets it: the query
    /// reaches the reader exactly as the caller typed it, with no pattern compilation and no escaping.
    @Test("a regex-looking query reaches the page as literal text")
    func regexLookingQueryIsLiteral() async throws {
        let world = World()
        world.page.grep = grep([EngineGrepMatch(before: "", match: "(a+)+$", after: "")])

        let payload = try await world.call("grep_page", ["tab_id": "si_grep", "query": "(a+)+$"])
        let data = try payloadData(payload)

        #expect(world.page.queries.first?.query == "(a+)+$", "nothing parsed it as a pattern")
        let matches = try #require(data["matches"] as? [[String: Any]])
        #expect(matches[0]["match"] as? String == "(a+)+$", "it matched the literal characters")
    }

    @Test("a truncated list says so in the note and names the page's own count")
    func namesTheTruncation() async throws {
        let world = World()
        world.page.grep = grep([EngineGrepMatch(before: "", match: "x", after: "")], total: 4, truncated: true)

        let payload = try await world.call("grep_page", ["tab_id": "si_grep", "query": "x", "max_matches": "1"])
        let note = try #require(payload["note"] as? String)
        #expect(note.contains("Found 4"), "the count is the page's")
        #expect(note.contains("returned 1"))
        #expect(note.contains("max_matches"))
        #expect(note.contains("literal"), "the note must state the literal rule, because it is a decision")
    }

    @Test("a page with no matches is an empty list, not a failure")
    func noMatches() async throws {
        let world = World()
        world.page.grep = grep([])

        let payload = try await world.call("grep_page", ["tab_id": "si_grep", "query": "absent"])
        let data = try payloadData(payload)
        #expect((data["matches"] as? [Any])?.isEmpty == true)
        #expect(data["total"] as? Int == 0)
        #expect(data["truncated"] as? Bool == false)
    }

    @Test("a reader's refusal arrives as a typed failure, not an empty list")
    func aRefusalIsTyped() async throws {
        let world = World()
        world.page.error = .noSuchItem(SidebarItemID(rawValue: "si_gone"))

        do {
            _ = try await world.call("grep_page", ["tab_id": "si_grep", "query": "x"])
            Issue.record("expected noSuchItem")
        } catch let error as AgentPageReadError {
            #expect(error == .noSuchItem(SidebarItemID(rawValue: "si_gone")))
        }
    }

    // MARK: The file spill

    /// The returned path is absolute, inside the session's own directory, and the file's mode is `0600`
    /// with its directory at `0700`. Page content is often a person's private data, and on a shared
    /// machine another account must not be able to read it.
    @Test("output=file writes inside the session's directory, owner-only, and returns the contract's keys")
    func fileFormWritesOwnerOnly() async throws {
        let world = World()
        world.page.grep = grep(
            [EngineGrepMatch(before: "the quick ", match: "brown", after: " fox")], total: 3, truncated: true
        )

        let payload = try await world.call(
            "grep_page", ["tab_id": "si_grep", "query": "brown", "output": "file"]
        )
        let data = try payloadData(payload)

        let path = try #require(data["path"] as? String)
        #expect(path.hasPrefix("/"), "the path a caller receives is absolute")

        let base = AgentOutSpill.root(support: world.directory).resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        #expect(resolved.hasPrefix(base + "/"), "page content is written inside agent-out and nowhere else")
        #expect(resolved.hasPrefix(base + "/as_grep/"), "and inside this session's own directory")

        let file = try FileManager.default.attributesOfItem(atPath: path)
        #expect((file[.posixPermissions] as? NSNumber)?.intValue == 0o600, "page text must not be world-readable")
        let directory = try FileManager.default.attributesOfItem(
            atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path
        )
        #expect((directory[.posixPermissions] as? NSNumber)?.intValue == 0o700)

        let bytes = try #require(data["bytes"] as? Int)
        let written = try Data(contentsOf: URL(fileURLWithPath: path))
        #expect(bytes == written.count, "bytes is the size of what was written")
        #expect(data["truncated"] as? Bool == true, "the file form reports the same truncation as the inline one")
        #expect(data["matches"] == nil, "the matches are in the file, not beside it")

        // The file holds the *same* structure the inline form returns — the same bounded list, so it is
        // not an unbounded dump that happens to be on disk.
        let body = try #require(try JSONSerialization.jsonObject(with: written) as? [String: Any])
        #expect(body["total"] as? Int == 3)
        #expect(body["truncated"] as? Bool == true)
        let matches = try #require(body["matches"] as? [[String: Any]])
        #expect(matches.count == 1)
        #expect(matches[0]["match"] as? String == "brown")
    }

    /// The startup sweep: nothing in `agent-out` can belong to a live session, because a session id does
    /// not survive the process. So the whole tree goes when the host starts.
    @Test("the startup sweep removes every file a previous process left behind")
    func startupSweepRemovesTheTree() async throws {
        let world = World()
        // A file from "a previous process", written through the same path machinery the tool uses.
        let stale = try AgentOutSpill.write(
            #"{"matches":[],"total":0,"truncated":false}"#,
            sessionID: "as_previous",
            support: world.directory
        )
        #expect(FileManager.default.fileExists(atPath: stale.url.path))

        world.host().start()
        defer { world.host().stop() }

        #expect(!FileManager.default.fileExists(atPath: stale.url.path), "a restart must not keep page content")
        #expect(
            !FileManager.default.fileExists(atPath: AgentOutSpill.root(support: world.directory).path),
            "the whole agent-out tree goes, not just the file"
        )
    }

    /// The session-end cleanup, at the level `sessionDidEnd` calls: a file the session was allowed to read
    /// must not outlive the authority that read it.
    @Test("a session's directory is gone once the session ends, and nothing survives in agent-out")
    func sessionEndRemovesTheDirectory() async throws {
        let world = World()
        let spill = try AgentOutSpill.write(
            #"{"matches":[],"total":0,"truncated":false}"#,
            sessionID: "as_grep",
            support: world.directory
        )
        #expect(FileManager.default.fileExists(atPath: spill.url.path))

        AgentOutSpill.removeSession(sessionID: "as_grep", support: world.directory)

        #expect(!FileManager.default.fileExists(atPath: spill.url.path))
        let directory = spill.url.deletingLastPathComponent()
        #expect(!FileManager.default.fileExists(atPath: directory.path), "the session's directory goes with it")
        // Nothing survives: the base may still exist as an empty directory, but it holds no file.
        let root = AgentOutSpill.root(support: world.directory)
        let survivors = (try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []
        #expect(survivors.isEmpty, "no file survives the session that wrote it")
    }

    /// The end-to-end lifetime: a **live** session's spill goes when that session ends, through the
    /// same `sessionDidEnd` a disconnect, an idle reap or the kill switch reaches.
    ///
    /// The session is opened over the real socket because that is the only way a session id is minted —
    /// and the id is what the spill path is keyed by, so a test that invented one would be testing the
    /// directory helper rather than the lifetime rule. The socket path is short on purpose (a
    /// `sockaddr_un` is capped at 104 bytes) and the status file is how a client learns its own id.
    @Test("ending a live session deletes its spill directory")
    func liveSessionEndDeletesItsSpill() async throws {
        let world = World()
        let host = world.host()
        host.start()
        defer { host.stop() }

        let socketPath = world.directory.appendingPathComponent("agent.sock").path
        let channel = try UnixSocketListener.connect(
            path: socketPath, queue: DispatchQueue(label: "crab.test.grep-spill")
        )
        defer { channel.close() }
        channel.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"crab spill"}}}"#)

        let statusURL = world.directory.appendingPathComponent(AgentStatus.fileName)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        var sessionID: String?
        var requestID = 2
        var lastNudge = clock.now
        while clock.now < deadline, sessionID == nil {
            if let status = AgentStatus.load(from: statusURL), let client = status.stdioClients.first {
                sessionID = client.sessionID
                break
            }
            // **Why this nudges.** The host publishes its status at `initialize`, and the connection's
            // registration in the table it publishes from happens a moment later — so the first write
            // can honestly report no clients, and the next one is throttled to one per five seconds.
            // A request refreshes it, so the loop sends a cheap one rather than waiting on a timer of
            // ours. This is the host's own behaviour, not something this test should paper over by
            // inventing an id.
            if clock.now - lastNudge > .milliseconds(500) {
                channel.send(#"{"jsonrpc":"2.0","id":\#(requestID),"method":"tools/list"}"#)
                requestID += 1
                lastNudge = clock.now
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let id = try #require(sessionID, "the host must publish the session it opened")

        let spill = try AgentOutSpill.write(
            #"{"matches":[],"total":0,"truncated":false}"#, sessionID: id, support: world.directory
        )
        #expect(FileManager.default.fileExists(atPath: spill.url.path))

        #expect(host.disconnectAgentClient(sessionID: id), "the session must have been open")

        let gone = clock.now.advanced(by: .seconds(5))
        while clock.now < gone, FileManager.default.fileExists(atPath: spill.url.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!FileManager.default.fileExists(atPath: spill.url.path), "a session's page content dies with it")
        #expect(
            !FileManager.default.fileExists(atPath: spill.url.deletingLastPathComponent().path),
            "and so does the directory it was written into"
        )
    }

    /// The containment gate, tested directly: the session id is host-minted and treated as untrusted
    /// anyway, so a traversal attempt is refused before a path is built.
    @Test("a session id that is not a plain name is refused, so no path is ever built from it")
    func traversalIsRefused() {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-grep-traversal-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: support) }

        for hostile in ["../escape", "..", "a/b", "", String(repeating: "a", count: 129), "a\u{0}b"] {
            #expect(throws: AgentOutSpillError.unsafeSessionID) {
                _ = try AgentOutSpill.write("{}", sessionID: hostile, support: support)
            }
        }
        #expect(
            !FileManager.default.fileExists(atPath: support.appendingPathComponent("escape").path),
            "a refused id must not have created anything"
        )
    }

    /// A path that leaves the base is refused even when it was built from an accepted name — the second
    /// gate, and the one that survives a future change to the first.
    @Test("containment is a resolved-path check, not a string prefix")
    func containmentIsResolved() {
        let base = URL(fileURLWithPath: "/tmp/agent-out")
        #expect(AgentOutSpill.isInside(URL(fileURLWithPath: "/tmp/agent-out/as_1/f.json"), base))
        #expect(!AgentOutSpill.isInside(URL(fileURLWithPath: "/tmp/agent-out2/f.json"), base),
                "a sibling with the same prefix is not inside")
        #expect(!AgentOutSpill.isInside(base, base), "the base itself is not a proper descendant")
        #expect(!AgentOutSpill.isInside(URL(fileURLWithPath: "/tmp/agent-out/../escape/f.json"), base))
    }
}
