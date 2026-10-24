import XCTest

@testable import AgentSurface

/// `AgentSurfaceDiscovery` is the only thing standing between a client and guessing a port.
///
/// The failure it exists to prevent is not a crash — it is a client that *works* while talking to
/// the wrong process. So these tests concentrate on the parse and the round-trip, which are the
/// two places a wrong answer would be silent.
final class AgentSurfaceDiscoveryTests: XCTestCase {

    private func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-discovery-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name)
    }

    private var sample: AgentSurfaceDiscovery {
        AgentSurfaceDiscovery(
            cdpAddress: "[::1]",
            cdpPort: 41_234,
            mcpSocketPath: "/tmp/crab/agent.sock",
            pid: 4242,
            startedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    // MARK: The URL a client builds

    /// IPv6 needs brackets, and getting that wrong produces a URL that looks fine and resolves to
    /// nothing — the exact class of silent failure this type is for.
    func testCDPBaseURLBracketsIPv6Loopback() {
        XCTAssertEqual(sample.cdpBaseURL, "http://[::1]:41234")
    }

    func testCDPBaseURLForIPv4NeedsNoBrackets() {
        let ipv4 = AgentSurfaceDiscovery(
            cdpAddress: "127.0.0.1", cdpPort: 9000, mcpSocketPath: "/tmp/a.sock",
            pid: 1, startedAt: Date(timeIntervalSince1970: 0)
        )
        XCTAssertEqual(ipv4.cdpBaseURL, "http://127.0.0.1:9000")
    }

    // MARK: CEF's file

    func testParsesPortAndPathFromCEFFile() throws {
        let parsed = try XCTUnwrap(
            AgentSurfaceDiscovery.parseDevToolsActivePort("41234\n/devtools/browser/abc-123\n")
        )
        XCTAssertEqual(parsed.port, 41_234)
        XCTAssertEqual(parsed.path, "/devtools/browser/abc-123")
    }

    func testParsesPortWhenThePathIsAbsent() throws {
        let parsed = try XCTUnwrap(AgentSurfaceDiscovery.parseDevToolsActivePort("9"))
        XCTAssertEqual(parsed.port, 9)
        XCTAssertEqual(parsed.path, "")
    }

    /// A client can legitimately see this file empty or half-written, because another process is
    /// writing it asynchronously. `nil` means "retry"; it must not mean "port zero".
    func testRefusesEmptyOrPartialFileRatherThanGuessing() {
        XCTAssertNil(AgentSurfaceDiscovery.parseDevToolsActivePort(""))
        XCTAssertNil(AgentSurfaceDiscovery.parseDevToolsActivePort("\n"))
        XCTAssertNil(AgentSurfaceDiscovery.parseDevToolsActivePort("not a port\n/x"))
        XCTAssertNil(AgentSurfaceDiscovery.parseDevToolsActivePort("0\n/x"))
        XCTAssertNil(AgentSurfaceDiscovery.parseDevToolsActivePort("70000\n/x"))
    }

    func testToleratesSurroundingWhitespace() throws {
        let parsed = try XCTUnwrap(
            AgentSurfaceDiscovery.parseDevToolsActivePort("  41234 \r\n/devtools/browser/x \r\n")
        )
        XCTAssertEqual(parsed.port, 41_234)
        XCTAssertEqual(parsed.path, "/devtools/browser/x")
    }

    /// When CDP is disabled the app writes nothing, so a file from a previous launch would name a
    /// dead port. Removing it at launch makes "no file" mean "no CDP" — the field measured one 17
    /// hours old while `agent-surface.json` correctly said `cdpPort: 0`.
    func testRemovingAStaleDevToolsPortDeletesIt() throws {
        let directory = temporaryURL("cache").deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = AgentSurfaceDiscovery.devToolsActivePortURL(cacheDirectory: directory)
        try "64156\n/devtools/browser/old".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        AgentSurfaceDiscovery.removeDevToolsActivePort(cacheDirectory: directory)

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testRemovingAnAbsentDevToolsPortIsANoOp() {
        let directory = temporaryURL("empty").deletingLastPathComponent()
        AgentSurfaceDiscovery.removeDevToolsActivePort(cacheDirectory: directory)
    }

    // MARK: Round-trip

    func testRoundTripsEveryField() throws {
        let url = temporaryURL(AgentSurfaceDiscovery.fileName)
        try sample.save(to: url)
        let loaded = try XCTUnwrap(AgentSurfaceDiscovery.load(from: url))
        XCTAssertEqual(loaded, sample, "a client must get back exactly what the app published")
    }

    func testMissingFileLoadsAsNilRatherThanThrowing() {
        XCTAssertNil(AgentSurfaceDiscovery.load(from: temporaryURL("nothing-here.json")))
    }

    func testCorruptFileLoadsAsNilRatherThanCrashing() throws {
        let url = temporaryURL(AgentSurfaceDiscovery.fileName)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("{ this is not json".utf8).write(to: url)
        XCTAssertNil(AgentSurfaceDiscovery.load(from: url))
    }

    func testSaveCreatesIntermediateDirectories() throws {
        let url = temporaryURL("nested/deeper/\(AgentSurfaceDiscovery.fileName)")
        try sample.save(to: url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}
