import XCTest

@testable import AgentSurface

/// What the handshake promises, and what `tools/list` may therefore say.
///
/// Two failures matter here and neither is visible in a normal run. A server that reports a revision
/// it cannot speak hands a client a vocabulary that will break on a later call; a server that
/// annotates a tool wrongly tells a host it may run something without asking the person. The first is
/// a compatibility bug, the second is a safety bug, and both are silent because the JSON looks fine.
final class MCPProtocolNegotiationTests: XCTestCase {

    private final class RecordingChannel: MCPChannel {
        var onLine: ((String) -> Void)?
        var onClose: (() -> Void)?
        private(set) var sent: [String] = []

        func send(_ line: String) { sent.append(line) }
        func feed(_ line: String) { onLine?(line) }
        func close() { onClose?() }
        func clear() { sent.removeAll() }
    }

    private var retained: [MCPServer] = []

    private func makeServer(
        revision: MCPProtocolRevision = .floor,
        tools: [ToolDescriptor] = ToolCatalog.all
    ) -> MCPServer {
        let server = MCPServer(
            identity: .init(name: "crab-browser", version: "0.1.0", tools: true),
            tools: tools,
            revision: revision,
            call: { _, _ in "{}" }
        )
        retained.append(server)
        return server
    }

    private func line(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private func json(_ line: String) throws -> [String: Any] {
        let parsed = try JSONSerialization.jsonObject(with: Data(line.utf8))
        return try XCTUnwrap(parsed as? [String: Any], "not a JSON object: \(line)")
    }

    private func tools(_ channel: RecordingChannel) throws -> [[String: Any]] {
        let response = try json(try XCTUnwrap(channel.sent.last))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        return try XCTUnwrap(result["tools"] as? [[String: Any]])
    }

    // MARK: - The rule

    /// Every branch of the choice, because the middle one is the one a hand-written `if` gets wrong.
    func testNegotiationChoosesTheNewestRevisionItCanKeep() {
        XCTAssertEqual(MCPProtocolRevision.negotiate(requested: "2025-11-25"), .november2025)
        XCTAssertEqual(MCPProtocolRevision.negotiate(requested: "2025-06-18"), .june2025)
        XCTAssertEqual(MCPProtocolRevision.negotiate(requested: "2024-11-05"), .november2024)

        // A revision we do not name, newer than one we do: the newest we speak that is not newer.
        XCTAssertEqual(MCPProtocolRevision.negotiate(requested: "2025-07-01"), .june2025)
        XCTAssertEqual(MCPProtocolRevision.negotiate(requested: "2026-07-28"), .november2025)

        // Older than the floor, or no request at all: the floor. A client that said nothing has not
        // told us it understands anything newer.
        XCTAssertEqual(MCPProtocolRevision.negotiate(requested: "2024-01-01"), .november2024)
        XCTAssertEqual(MCPProtocolRevision.negotiate(requested: nil), .november2024)
        XCTAssertEqual(MCPProtocolRevision.negotiate(requested: ""), .november2024)
        // Not a dated revision: treated as no claim at all, not sorted as "newer than 2025".
        XCTAssertEqual(MCPProtocolRevision.negotiate(requested: "latest"), .november2024)
        XCTAssertEqual(MCPProtocolRevision.negotiate(requested: "v2"), .november2024)
    }

    func testFloorIsWhatAMissingVersionGets() {
        XCTAssertEqual(MCPProtocolRevision.floor.rawValue, MCPServer.protocolVersion)
        XCTAssertEqual(MCPProtocolRevision.floor, .november2024)
    }

    // MARK: - initialize

    func testInitializeEchoesTheRequestedRevision() throws {
        let channel = RecordingChannel()
        makeServer().attach(channel)

        channel.feed(line([
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-06-18"],
        ]))

        let response = try json(try XCTUnwrap(channel.sent.first))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
    }

    /// A revision is a compatibility claim, not a feature claim: the capabilities object must keep
    /// naming only what is implemented, whatever revision was negotiated.
    func testNewerRevisionDoesNotInventCapabilities() throws {
        let channel = RecordingChannel()
        makeServer().attach(channel)

        channel.feed(line([
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-11-25"],
        ]))

        let response = try json(try XCTUnwrap(channel.sent.first))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let capabilities = try XCTUnwrap(result["capabilities"] as? [String: Any])
        XCTAssertNotNil(capabilities["tools"])
        XCTAssertNil(capabilities["elicitation"], "we do not implement elicitation; a revision must not imply it")
        XCTAssertNil(capabilities["resources"])
    }

    // MARK: - tools/list

    func testFloorRevisionOmitsFieldsItCannotName() throws {
        let channel = RecordingChannel()
        makeServer(revision: .november2024).attach(channel)
        channel.feed(line(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))

        let tools = try tools(channel)
        XCTAssertFalse(tools.isEmpty)
        for tool in tools {
            XCTAssertNil(tool["title"], "\(tool["name"] ?? "?") carries a title on 2024-11-05")
            XCTAssertNil(tool["annotations"], "\(tool["name"] ?? "?") carries annotations on 2024-11-05")
        }
    }

    func testJuneRevisionCarriesTitleAndAnnotations() throws {
        let channel = RecordingChannel()
        makeServer(revision: .june2025).attach(channel)
        channel.feed(line(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))

        let tools = try tools(channel)
        XCTAssertFalse(tools.isEmpty)
        for tool in tools {
            XCTAssertNotNil(tool["title"], "\(tool["name"] ?? "?") has no title")
            XCTAssertNotNil(tool["annotations"], "\(tool["name"] ?? "?") has no annotations")
        }
    }

    func testMarchRevisionCarriesAnnotationsButNotTitle() throws {
        let channel = RecordingChannel()
        makeServer(revision: .march2025).attach(channel)
        channel.feed(line(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))

        let tools = try tools(channel)
        XCTAssertNotNil(tools.first?["annotations"])
        XCTAssertNil(tools.first?["title"], "title arrived in 2025-06, not 2025-03")
    }

    // MARK: - The annotations themselves

    /// Every tool resolves, and its read-only hint agrees with the capability the broker enforces.
    /// This is the drift gate: a new verb with no mapping fails here rather than shipping unannotated,
    /// and a verb that changes authority without changing its hint fails here too.
    func testEveryToolIsAnnotatedFromItsCapability() throws {
        for tool in ToolCatalog.all {
            let hints = try XCTUnwrap(ToolAnnotations.derive(for: tool.name), "\(tool.name) has no capability mapping")
            let capability = try XCTUnwrap(PolicyEngine.capability(forTool: tool.name))
            let reads = capability == .readSidebar || capability == .readPage
            if tool.name == "run" {
                XCTAssertFalse(hints.readOnlyHint, "run's reach is its steps'; a read-only hint would skip their approval")
            } else {
                XCTAssertEqual(hints.readOnlyHint, reads, "\(tool.name) reads=\(reads) but hint is \(hints.readOnlyHint)")
            }
            XCTAssertEqual(hints.idempotentHint, hints.readOnlyHint, "\(tool.name): only reads claim idempotence")
        }
    }

    func testRemovalToolsAreMarkedDestructive() {
        for name in ["close_tab", "close_split"] {
            XCTAssertEqual(ToolAnnotations.derive(for: name)?.destructiveHint, true, name)
        }
        XCTAssertEqual(ToolAnnotations.derive(for: "get_page_text")?.destructiveHint, false)
        XCTAssertEqual(ToolAnnotations.derive(for: "open_tab")?.destructiveHint, false)
        XCTAssertNil(ToolAnnotations.derive(for: "no_such_tool"), "an unmapped tool must not be annotated by guesswork")
    }

    /// The slim profile is a real catalogue on the wire, not a set of names used only in filters:
    /// `tools/list` returns exactly the ten verbs, and the payload is materially smaller than the
    /// full one. Both asserted, because either alone can be satisfied by an accident.
    func testSlimCatalogueIsBoundedAndMateriallySmallerOnTheWire() throws {
        let slimChannel = RecordingChannel()
        makeServer(tools: ToolCatalog.advertised(readOnly: false, profile: .slim)).attach(slimChannel)
        slimChannel.feed(line(["jsonrpc": "2.0", "id": 1, "method": "tools/list"]))
        let slimPayload = try XCTUnwrap(slimChannel.sent.last)
        let names = try tools(slimChannel).compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(names), ToolCatalog.slimNames)
        XCTAssertEqual(names.count, 10)

        let fullChannel = RecordingChannel()
        makeServer().attach(fullChannel)
        fullChannel.feed(line(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))
        let fullPayload = try XCTUnwrap(fullChannel.sent.last)

        XCTAssertLessThan(slimPayload.utf8.count, 20_000,
                          "the slim list is \(slimPayload.utf8.count) bytes")
        XCTAssertLessThan(slimPayload.utf8.count * 2, fullPayload.utf8.count,
                          "\(slimPayload.utf8.count) vs \(fullPayload.utf8.count): not materially smaller")
    }

    /// The catalogue is per-request context. This is a budget, not a report: growth has to be a diff
    /// somebody chose, because the alternative is what happened last time — four thousand characters
    /// of prose accumulating one summary at a time until the list cost more than the task.
    func testToolListStaysWithinItsBudget() throws {
        let channel = RecordingChannel()
        makeServer(revision: .november2025).attach(channel)
        channel.feed(line(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))

        let payload = try XCTUnwrap(channel.sent.last)
        let bytes = payload.utf8.count
        // 48,763 bytes as measured after the actionability and challenge summaries landed, with `title` and
        // `annotations` on every tool. The old 48,000 budget was raised here deliberately, as its
        // comment required: the catalogue is per-request context, so growth is a decision.
        XCTAssertLessThan(
            bytes, 50_000,
            "tools/list is \(bytes) bytes; if this grew on purpose, raise the budget deliberately"
        )
    }
}
