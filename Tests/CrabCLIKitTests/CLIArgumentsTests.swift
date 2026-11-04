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

    func testReadOnlyAttachesToTheObserverSocket() {
        XCTAssertEqual(
            CLIArguments.parse(["exec", "list_tabs", "--read-only"]),
            .success(.exec(tool: "list_tabs", arguments: [:], json: false, readOnly: true))
        )
        XCTAssertEqual(
            CLIArguments.parse(["repl", "--read-only", "--idle-timeout", "5m"]),
            .success(.repl(idleTimeout: 300, readOnly: true))
        )
    }

    func testStatusIsAReadOnlyAliasOfDoctor() {
        XCTAssertEqual(CLIArguments.parse(["status"]), .success(.status(json: false)))
        XCTAssertEqual(CLIArguments.parse(["status", "--json"]), .success(.status(json: true)))
        XCTAssertEqual(
            CLIArguments.parse(["status", "--reclaim"]),
            .failure(.unexpectedFlag("--reclaim")),
            "status must not be able to signal anything"
        )
    }

    /// The repl receives one line, not argv, so it has to split it itself. Quoted values are what
    /// makes `ask_user` usable from a shell (FIELD-NOTES-6 N1).
    func testTokenizeKeepsQuotedValuesWhole() {
        XCTAssertEqual(
            CLIArguments.tokenize(#"ask_user question="May I enable DevTools?" options='["Yes","No"]'"#),
            .success(["ask_user", "question=May I enable DevTools?", #"options=["Yes","No"]"#])
        )
    }

    func testTokenizeSupportsEmptyValuesAndEscapes() {
        XCTAssertEqual(
            CLIArguments.tokenize(#"set_field selector=#note value="""#),
            .success(["set_field", "selector=#note", "value="]),
            "an empty quoted value is a value, not a missing one"
        )
        XCTAssertEqual(
            CLIArguments.tokenize(#"ask_user question="He said \"go\"""#),
            .success(["ask_user", #"question=He said "go""#])
        )
        XCTAssertEqual(
            CLIArguments.tokenize(#"exec get_tab tab_id=si_1  --json"#),
            .success(["exec", "get_tab", "tab_id=si_1", "--json"]),
            "runs of whitespace do not produce empty tokens"
        )
    }

    func testTokenizeRefusesAnUnterminatedQuote() {
        XCTAssertEqual(
            CLIArguments.tokenize(#"ask_user question="unfinished"#),
            .failure(.unterminatedQuote)
        )
        XCTAssertEqual(CLIArguments.tokenize("   "), .success([]))
    }

    /// FIELD-NOTES-13 §3: the old rule ate a backslash before any character, so `a\nb` arrived as
    /// `anb` — silent corruption, the worst failure this surface has. A backslash now escapes only
    /// `"` and `\`; before anything else it is literal, and what follows is read normally.
    func testTokenizeKeepsABackslashThatEscapesNothing() {
        XCTAssertEqual(
            CLIArguments.tokenize("set_field value=\"a\\nb\""),
            .success(["set_field", "value=a\\nb"]),
            "a backslash before n is a literal backslash, not an eaten escape"
        )
        XCTAssertEqual(
            CLIArguments.tokenize("value='a\\nb'"),
            .success(["value=a\\nb"]),
            "single quotes have no escapes at all"
        )
        XCTAssertEqual(
            CLIArguments.tokenize("value=a\\\"b"),
            .success(["value=a\"b"]),
            "outside quotes, a backslash still escapes a double quote"
        )
        XCTAssertEqual(
            CLIArguments.tokenize("value=\"a\\\\b\""),
            .success(["value=a\\b"]),
            "a doubled backslash is one backslash"
        )
    }

    /// A backslash as the last character of an otherwise complete line is either an undoubled
    /// literal or the mark of a line a terminal cut short; both are said rather than guessed at.
    func testTokenizeRefusesATrailingBackslash() {
        XCTAssertEqual(
            CLIArguments.tokenize("value=path\\"),
            .failure(.trailingBackslash)
        )
        XCTAssertEqual(
            CLIArguments.tokenize("value=\"path\\"),
            .failure(.unterminatedQuote),
            "inside an open quote, the open quote is the earlier problem"
        )
    }

    /// `@file:` is resolved by the executable at the edge, before connecting, so tokenizing and
    /// pair parsing stay pure and testable without a filesystem.
    func testFileReferencesPassThroughTheParserUntouched() {
        XCTAssertEqual(
            CLIArguments.parse(["exec", "set_field", "value=@file:./model.json"]),
            .success(
                .exec(
                    tool: "set_field",
                    arguments: ["value": "@file:./model.json"],
                    json: false,
                    readOnly: false
                )
            )
        )
        guard case .success(let tokens) =
            CLIArguments.tokenize("set_field value=\"@file:./my model.json\"")
        else {
            return XCTFail("the quoted reference should tokenize")
        }
        XCTAssertEqual(
            CLIArguments.parsePairs(Array(tokens.dropFirst())),
            .success(["value": "@file:./my model.json"]),
            "the whole argument is quoted when the path has spaces; the prefix is intact"
        )
    }

    func testExecParsesAToolAndItsArguments() {
        XCTAssertEqual(
            CLIArguments.parse(["exec", "get_tab", "tab_id=si_1", "--json"]),
            .success(.exec(tool: "get_tab", arguments: ["tab_id": "si_1"], json: true, readOnly: false))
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

    /// `run` takes its step JSON as one flag value — the argument a shell is worst at — or as `-`
    /// for stdin, which the executable resolves so the parser stays pure.
    func testRunParsesItsStepsAndTheJSONFlag() {
        let steps = #"[{"tool":"list_tabs","arguments":{}}]"#
        XCTAssertEqual(
            CLIArguments.parse(["run", "--steps", steps]),
            .success(.run(steps: steps, json: false))
        )
        XCTAssertEqual(
            CLIArguments.parse(["run", "--steps", "-", "--json"]),
            .success(.run(steps: "-", json: true))
        )
        XCTAssertEqual(
            CLIArguments.parse(["run", "--json", "--steps", steps]),
            .success(.run(steps: steps, json: true))
        )
    }

    func testRunRefusesAMissingStepsValueAndUnknownFlags() {
        XCTAssertEqual(CLIArguments.parse(["run"]), .failure(.missingValue("--steps")))
        XCTAssertEqual(CLIArguments.parse(["run", "--json"]), .failure(.missingValue("--steps")))
        XCTAssertEqual(CLIArguments.parse(["run", "--steps"]), .failure(.missingValue("--steps")))
        XCTAssertEqual(
            CLIArguments.parse(["run", "--steps", "[]", "--read-only"]),
            .failure(.unexpectedFlag("--read-only"))
        )
        XCTAssertEqual(
            CLIArguments.parse(["run", "steps", "[]"]),
            .failure(.unexpectedFlag("steps")),
            "the steps are a flag value, not a positional — a positional would invite half a JSON document on the command line"
        )
    }

    func testToolsAndRepl() {
        XCTAssertEqual(CLIArguments.parse(["tools"]), .success(.tools(json: false)))
        XCTAssertEqual(CLIArguments.parse(["tools", "--json"]), .success(.tools(json: true)))
        XCTAssertEqual(CLIArguments.parse(["repl"]), .success(.repl(idleTimeout: 3600, readOnly: false)))
        XCTAssertEqual(CLIArguments.parse(["repl", "--json"]), .failure(.unexpectedFlag("--json")))
    }

    // MARK: Repl lease

    func testReplAcceptsAnIdleTimeoutInSecondsMinutesOrHours() {
        XCTAssertEqual(CLIArguments.parse(["repl", "--idle-timeout", "90"]),
                       .success(.repl(idleTimeout: 90, readOnly: false)))
        XCTAssertEqual(CLIArguments.parse(["repl", "--idle-timeout", "5m"]),
                       .success(.repl(idleTimeout: 300, readOnly: false)))
        XCTAssertEqual(CLIArguments.parse(["repl", "--idle-timeout=1h"]),
                       .success(.repl(idleTimeout: 3600, readOnly: false)))
        XCTAssertEqual(CLIArguments.parse(["repl", "--idle-timeout", "0.2s"]),
                       .success(.repl(idleTimeout: 0.2, readOnly: false)))
    }

    func testReplCanExplicitlyDisableTheLease() {
        XCTAssertEqual(CLIArguments.parse(["repl", "--no-idle-timeout"]),
                       .success(.repl(idleTimeout: nil, readOnly: false)))
    }

    func testReplRefusesAMalformedOrRepeatedTimeout() {
        XCTAssertEqual(CLIArguments.parse(["repl", "--idle-timeout"]),
                       .failure(.missingValue("--idle-timeout")))
        XCTAssertEqual(CLIArguments.parse(["repl", "--idle-timeout", "soon"]),
                       .failure(.invalidDuration("soon")))
        XCTAssertEqual(CLIArguments.parse(["repl", "--idle-timeout", "-5"]),
                       .failure(.invalidDuration("-5")))
        XCTAssertEqual(
            CLIArguments.parse(["repl", "--idle-timeout", "5m", "--no-idle-timeout"]),
            .failure(.duplicateArgument("--idle-timeout"))
        )
    }

    // MARK: Doctor

    func testDoctorDefaultsToAPlainReport() {
        XCTAssertEqual(
            CLIArguments.parse(["doctor"]),
            .success(.doctor(json: false, reclaim: false, yes: false, all: false, pid: nil))
        )
    }

    func testDoctorAcceptsJSONAndReclaim() {
        XCTAssertEqual(
            CLIArguments.parse(["doctor", "--json", "--reclaim", "--yes"]),
            .success(.doctor(json: true, reclaim: true, yes: true, all: false, pid: nil))
        )
        XCTAssertEqual(
            CLIArguments.parse(["doctor", "--reclaim", "--all"]),
            .success(.doctor(json: false, reclaim: true, yes: false, all: true, pid: nil))
        )
        XCTAssertEqual(
            CLIArguments.parse(["doctor", "--reclaim", "--pid", "4242"]),
            .success(.doctor(json: false, reclaim: true, yes: false, all: false, pid: 4_242))
        )
    }

    func testDoctorRefusesYesWithoutReclaimAndUnknownFlags() {
        XCTAssertEqual(CLIArguments.parse(["doctor", "--yes"]),
                       .failure(.unexpectedFlag("--yes (only valid with --reclaim)")))
        XCTAssertEqual(CLIArguments.parse(["doctor", "--force"]),
                       .failure(.unexpectedFlag("--force")))
        XCTAssertEqual(CLIArguments.parse(["doctor", "--all"]),
                       .failure(.unexpectedFlag("--all (only valid with --reclaim)")))
        XCTAssertEqual(CLIArguments.parse(["doctor", "--reclaim", "--pid"]),
                       .failure(.missingValue("--pid")))
        XCTAssertEqual(
            CLIArguments.parse(["doctor", "--reclaim", "--all", "--pid", "42"]),
            .failure(.unexpectedFlag("--all and --pid together"))
        )
    }

    func testUnknownCommandIsNamed() {
        XCTAssertEqual(CLIArguments.parse(["frobnicate"]), .failure(.unknownCommand("frobnicate")))
    }
}
