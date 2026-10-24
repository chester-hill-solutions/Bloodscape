import XCTest

@testable import CrabCLIKit

final class MCPSnippetTests: XCTestCase {

    /// The fragment has to be a real `mcp.json` object: a client parses `mcpServers` and spawns the
    /// command, so a pretty string that is not valid JSON is a setup step that silently does nothing.
    func testSnippetIsValidJSONPointingAtCrabMCP() throws {
        let text = MCPSnippet.json(command: "/usr/local/bin/crab-mcp")
        let data = try XCTUnwrap(text.data(using: .utf8))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let servers = try XCTUnwrap(object["mcpServers"] as? [String: Any])
        let crab = try XCTUnwrap(servers["crab"] as? [String: Any])

        XCTAssertEqual(crab["command"] as? String, "/usr/local/bin/crab-mcp")
        XCTAssertEqual(crab["args"] as? [String], [])
    }

    func testServerNameIsConfigurable() throws {
        let text = MCPSnippet.json(command: "crab-mcp", serverName: "crabscape")
        let data = try XCTUnwrap(text.data(using: .utf8))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let servers = try XCTUnwrap(object["mcpServers"] as? [String: Any])

        XCTAssertNotNil(servers["crabscape"])
    }
}
