import XCTest

@testable import CrabCLIKit

final class CLIArgumentsTests: XCTestCase {

    func testNoArgumentsIsHelp() {
        XCTAssertEqual(CLIArguments.parse([]), .success(.help))
    }

    func testHelpAndVersionSpellings() {
        for spelling in ["help", "--help", "-h"] {
            XCTAssertEqual(CLIArguments.parse([spelling]), .success(.help))
        }
        for spelling in ["version", "--version", "-v"] {
            XCTAssertEqual(CLIArguments.parse([spelling]), .success(.version))
        }
    }

    func testMCPPrintsOrWrites() {
        XCTAssertEqual(CLIArguments.parse(["mcp"]), .success(.mcp(writePath: nil)))
        XCTAssertEqual(
            CLIArguments.parse(["mcp", "--write", "/tmp/mcp.json"]),
            .success(.mcp(writePath: "/tmp/mcp.json"))
        )
    }

    func testMCPRefusesAMissingWritePath() {
        XCTAssertEqual(CLIArguments.parse(["mcp", "--write"]), .failure(.missingValue("--write")))
    }

    func testExecParsesAToolAndItsArguments() {
        XCTAssertEqual(
            CLIArguments.parse(["exec", "get_tab", "tab_id=si_1", "--json"]),
            .success(.exec(tool: "get_tab", arguments: ["tab_id": "si_1"], json: true))
        )
    }

    /// A URL's query string contains `=`, and only the first one separates the key from the value.
    func testExecKeepsEqualsInsideAValue() {
        XCTAssertEqual(
            CLIArguments.parsePairs(["url=https://example.com/?a=b&c=d"]),
            .success(["url": "https://example.com/?a=b&c=d"])
        )
    }

    func testExecRefusesMalformedAndDuplicateArguments() {
        XCTAssertEqual(CLIArguments.parsePairs(["no-equals"]), .failure(.malformedArgument("no-equals")))
        XCTAssertEqual(CLIArguments.parsePairs(["=value"]), .failure(.malformedArgument("=value")))
        XCTAssertEqual(
            CLIArguments.parsePairs(["tab_id=a", "tab_id=b"]),
            .failure(.duplicateArgument("tab_id"))
        )
    }

    func testExecNeedsATool() {
        XCTAssertEqual(CLIArguments.parse(["exec"]), .failure(.missingTool))
        XCTAssertEqual(CLIArguments.parse(["exec", "--json"]), .failure(.missingTool))
    }

    func testToolsAndRepl() {
        XCTAssertEqual(CLIArguments.parse(["tools"]), .success(.tools(json: false)))
        XCTAssertEqual(CLIArguments.parse(["tools", "--json"]), .success(.tools(json: true)))
        XCTAssertEqual(CLIArguments.parse(["repl"]), .success(.repl))
        XCTAssertEqual(CLIArguments.parse(["repl", "--json"]), .failure(.unexpectedFlag("--json")))
    }

    func testUnknownCommandIsNamed() {
        XCTAssertEqual(CLIArguments.parse(["frobnicate"]), .failure(.unknownCommand("frobnicate")))
    }
}
