import Foundation

/// What the command line asked for.
///
/// A value rather than a closure per command, so the parser can be tested without a socket, a
/// browser, or a process. The executable is the only thing that performs these.
public enum CLICommand: Equatable, Sendable {
    case help
    case version
    /// Print (or write) an `mcp.json` fragment pointing at `crab-mcp`.
    case mcp(writePath: String?)
    /// One `tools/call`.
    ///
    /// `readOnly` attaches to the separate read-only socket instead of the writer's socket, so it
    /// works while another client owns the session (FIELD-NOTES-6 N5). The host, not this flag,
    /// decides what a read-only session may do.
    case exec(tool: String, arguments: [String: String], json: Bool, readOnly: Bool)
    /// One `tools/call` of `run`: several tool steps in a single round trip.
    ///
    /// `steps` is the JSON the tool takes, verbatim, or `"-"` meaning *read it from stdin* —
    /// resolved by the executable rather than the parser, so parsing stays pure and testable
    /// without a pipe. The host, not the CLI, validates the envelope; this surface only
    /// transports it.
    case run(steps: String, json: Bool)
    /// `tools/list`.
    case tools(json: Bool)
    /// Interactive `tools/call`.
    ///
    /// `idleTimeout` is the lease: `nil` means explicitly no timeout. The default is 60 minutes,
    /// applied by the executable rather than by the parser, so the parser's value is exactly what
    /// the command line said.
    case repl(idleTimeout: TimeInterval?, readOnly: Bool)
    /// Read discovery and status without taking the socket slot.
    ///
    /// `reclaim` targets the confirmed writer clients; `all` selects every one and `pid` selects a
    /// single kernel-reported pid. With more than one client attached, one of those must be given —
    /// signalling every agent because the caller typed `--reclaim` is not a safe default.
    case doctor(json: Bool, reclaim: Bool, yes: Bool, all: Bool, pid: Int32?)
    /// The compact "is it running, and who holds it?" answer. Same source as `doctor`, no slot.
    case status(json: Bool)
}

/// Why a command line could not be understood. Every case is something a person can fix by
/// changing the arguments, which is why the description names the argument rather than saying
/// "invalid input".
///
/// The `file…` cases arrive from ``FileValue`` rather than from parsing itself; they live here so
/// the CLI has one error surface to print, and because a broken `@file:` reference is fixed the
/// same way — by changing the arguments.
public enum CLIArgumentError: Error, Equatable, CustomStringConvertible, Sendable {
    case unknownCommand(String)
    case missingValue(String)
    case missingTool
    case malformedArgument(String)
    case duplicateArgument(String)
    case unexpectedFlag(String)
    case invalidDuration(String)
    case unterminatedQuote
    /// A backslash is the last character of an otherwise complete line. Either a value meant to
    /// end in a backslash was not doubled, or a terminal cut the line at that backslash — both are
    /// said rather than guessed at (FIELD-NOTES-13 §3).
    case trailingBackslash
    /// An `@file:` value names a path that is not there, or `@file:` with no path at all.
    case fileMissing(key: String, path: String)
    /// An `@file:` value names a file that exists but could not be read — permissions, or a
    /// directory, which is not a value.
    case fileUnreadable(key: String, path: String)
    /// An `@file:` value names a readable file with nothing in it. Never a silent empty value.
    case fileEmpty(key: String, path: String)
    /// An `@file:` value names a file that is not UTF-8 text, and values are text.
    case fileNotText(key: String, path: String)

    public var description: String {
        switch self {
        case .unknownCommand(let command):
            "Unknown command '\(command)'. Run 'crab help'."
        case .missingValue(let flag):
            "\(flag) needs a value."
        case .missingTool:
            "exec needs a tool name. Run 'crab tools' to see them."
        case .malformedArgument(let raw):
            "Argument '\(raw)' is not key=value."
        case .duplicateArgument(let key):
            "Argument '\(key)' was given twice."
        case .unexpectedFlag(let flag):
            "Unknown flag '\(flag)'. Run 'crab help'."
        case .invalidDuration(let raw):
            "Idle timeout '\(raw)' is not a duration. Use seconds or a suffix such as 30m or 1h."
        case .unterminatedQuote:
            "A quoted value is missing its closing quote. A terminal passes roughly 4 kB per line, "
                + "so this line may have been cut short on its way here — put the value in a file "
                + "and pass value=@file:<path>."
        case .trailingBackslash:
            "The line ends in a backslash. To end a value with one, double it (value=path\\\\ or "
                + "value=\"path\\\\\"). A line cut short by the terminal's ~4 kB limit can also end "
                + "here — long values belong in a file: value=@file:<path>."
        case .fileMissing(let key, let path):
            path.isEmpty
                ? "Argument '\(key)' is @file: with no path after the colon."
                : "Argument '\(key)' names a file that is not there: \(path)."
        case .fileUnreadable(let key, let path):
            "Argument '\(key)' names a file that could not be read: \(path). It exists — check its "
                + "permissions (a directory is not a value)."
        case .fileEmpty(let key, let path):
            "Argument '\(key)' names an empty file: \(path). An @file: value needs content; an "
                + "empty value is written \(key)=\"\"."
        case .fileNotText(let key, let path):
            "Argument '\(key)' names a file that is not UTF-8 text: \(path). Values are text."
        }
    }
}

/// The argument grammar. Deliberately small and hand-written: the CLI's contract is a handful of
/// verbs, and a parser library would be a dependency for something a person can read in one screen.
public enum CLIArguments {

    public static func parse(_ arguments: [String]) -> Result<CLICommand, CLIArgumentError> {
        var rest = arguments
        guard let first = rest.first else { return .success(.help) }
        rest.removeFirst()

        switch first {
        case "help", "--help", "-h":
            return .success(.help)
        case "version", "--version", "-v":
            return .success(.version)
        case "mcp":
            return parseMCP(rest)
        case "exec":
            return parseExec(rest)
        case "run":
            return parseRun(rest)
        case "tools":
            return parseTools(rest)
        case "repl":
            return parseRepl(rest)
        case "doctor":
            return parseDoctor(rest)
        case "status":
            return parseStatus(rest)
        default:
            return .failure(.unknownCommand(first))
        }
    }

    /// Splits one **repl line** into shell-like tokens.
    ///
    /// The repl is a line-oriented shell, not `argv`: the process receives one string and has to
    /// decide where the arguments end. Splitting on whitespace alone made every natural question
    /// impossible — `ask_user question=May I enable DevTools?` became six arguments and failed with
    /// "Argument 'I' is not key=value", so two field sessions in a row sent their login requests
    /// through a chat window instead of the browser (FIELD-NOTES-6 N1).
    ///
    /// Supported, and deliberately no more than this: whitespace between tokens, single or double
    /// quotes around a value (spaces preserved), and an empty quoted value (`key=""`).
    ///
    /// The escaping rule, stated precisely (FIELD-NOTES-13 §3 made it deliberate):
    ///
    /// - Inside single quotes **nothing escapes** — every character, backslash included, is
    ///   literal.
    /// - Everywhere else a backslash is an escape only before a double quote (`\"` → `"`) or
    ///   another backslash (`\\` → `\`). Before any other character it is a **literal backslash**,
    ///   and that character is then read normally — so `value="a\nb"` is a backslash and an `n`,
    ///   not a newline. The tokenizer never manufactures a newline: a line cannot contain one, and
    ///   a value that needs one goes through `@file:` (``FileValue``). The earlier rule ate the
    ///   backslash instead, so that same line arrived as `anb` — silent corruption, which is the
    ///   worst class of failure this surface has.
    /// - A backslash as the last character of an otherwise complete line is refused
    ///   (``CLIArgumentError/trailingBackslash``): it is either an undoubled literal backslash or
    ///   the mark of a line a terminal cut short, and both deserve to be said rather than guessed
    ///   at. Inside an open quote the open quote is the earlier problem, and its error is the one
    ///   returned.
    public static func tokenize(_ line: String) -> Result<[String], CLIArgumentError> {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var started = false
        let characters = Array(line)
        var position = 0

        while position < characters.count {
            let character = characters[position]

            // Outside single quotes: `\"` and `\\` escape; a backslash before anything else is
            // literal, and the next character is read by the ordinary rules below.
            if character == "\\", quote != "'" {
                let next = position + 1 < characters.count ? characters[position + 1] : nil
                if let next, next == "\"" || next == "\\" {
                    current.append(next)
                    started = true
                    position += 2
                } else if let next {
                    current.append(character)
                    started = true
                    position += 1
                } else if quote != nil {
                    return .failure(.unterminatedQuote)
                } else {
                    return .failure(.trailingBackslash)
                }
                continue
            }

            if let active = quote {
                if character == active {
                    quote = nil
                } else {
                    current.append(character)
                }
                started = true
            } else if character == "\"" || character == "'" {
                quote = character
                started = true
            } else if character.isWhitespace {
                if started {
                    tokens.append(current)
                    current = ""
                    started = false
                }
            } else {
                current.append(character)
                started = true
            }
            position += 1
        }

        guard quote == nil else { return .failure(.unterminatedQuote) }
        if started { tokens.append(current) }
        return .success(tokens)
    }

    /// `key=value` pairs, split on the **first** `=` so a URL with a query string is one value.
    /// Duplicates are refused rather than last-wins: silently dropping the first is the kind of
    /// mistake a caller only notices when the wrong tab is closed.
    public static func parsePairs(_ pairs: [String]) -> Result<[String: String], CLIArgumentError> {
        var result: [String: String] = [:]
        for pair in pairs {
            guard let equals = pair.firstIndex(of: "=") else {
                return .failure(.malformedArgument(pair))
            }
            let key = String(pair[..<equals]).trimmingCharacters(in: .whitespaces)
            let value = String(pair[pair.index(after: equals)...])
            guard !key.isEmpty else { return .failure(.malformedArgument(pair)) }
            guard result[key] == nil else { return .failure(.duplicateArgument(key)) }
            result[key] = value
        }
        return .success(result)
    }

    private static func parseMCP(_ arguments: [String]) -> Result<CLICommand, CLIArgumentError> {
        var writePath: String?
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "--write":
                guard index + 1 < arguments.count else { return .failure(.missingValue("--write")) }
                writePath = arguments[index + 1]
                index += 2
            default:
                return .failure(.unexpectedFlag(arguments[index]))
            }
        }
        return .success(.mcp(writePath: writePath))
    }

    private static func parseExec(_ arguments: [String]) -> Result<CLICommand, CLIArgumentError> {
        var tool: String?
        var json = false
        var readOnly = false
        var pairs: [String] = []

        for argument in arguments {
            if argument == "--json" {
                json = true
            } else if argument == "--read-only" {
                readOnly = true
            } else if argument.hasPrefix("--") {
                return .failure(.unexpectedFlag(argument))
            } else if tool == nil {
                tool = argument
            } else {
                pairs.append(argument)
            }
        }

        guard let tool else { return .failure(.missingTool) }
        return parsePairs(pairs).map {
            .exec(tool: tool, arguments: $0, json: json, readOnly: readOnly)
        }
    }

    /// `crab run [--steps <json> | --steps -] [--json]`.
    ///
    /// A flag-with-value arm like `mcp --write` rather than a positional one like `exec`, because
    /// the steps are one JSON document — a positional would invite half of it on the command line
    /// and half somewhere else. `--steps -` means stdin and is resolved by the executable, so
    /// this parser stays free of I/O.
    private static func parseRun(_ arguments: [String]) -> Result<CLICommand, CLIArgumentError> {
        var steps: String?
        var json = false
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "--json":
                json = true
            case "--steps":
                guard index + 1 < arguments.count else { return .failure(.missingValue("--steps")) }
                steps = arguments[index + 1]
                index += 1
            default:
                return .failure(.unexpectedFlag(arguments[index]))
            }
            index += 1
        }
        guard let steps else { return .failure(.missingValue("--steps")) }
        return .success(.run(steps: steps, json: json))
    }

    private static func parseTools(_ arguments: [String]) -> Result<CLICommand, CLIArgumentError> {
        var json = false
        for argument in arguments {
            guard argument == "--json" else { return .failure(.unexpectedFlag(argument)) }
            json = true
        }
        return .success(.tools(json: json))
    }

    /// `crab repl [--idle-timeout <duration> | --no-idle-timeout]`.
    ///
    /// The default is 60 minutes; the parser only reports what was asked for. `--no-idle-timeout` is
    /// explicit because a repl that can never expire is a decision, not an omission.
    private static func parseRepl(_ arguments: [String]) -> Result<CLICommand, CLIArgumentError> {
        var timeout: TimeInterval? = 60 * 60
        var sawTimeout = false
        var readOnly = false
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--read-only":
                readOnly = true
                index += 1
            case "--no-idle-timeout":
                guard !sawTimeout else { return .failure(.duplicateArgument("--idle-timeout")) }
                timeout = nil
                sawTimeout = true
                index += 1
            case "--idle-timeout":
                guard !sawTimeout else { return .failure(.duplicateArgument("--idle-timeout")) }
                guard index + 1 < arguments.count else {
                    return .failure(.missingValue("--idle-timeout"))
                }
                guard let parsed = parseDuration(arguments[index + 1]) else {
                    return .failure(.invalidDuration(arguments[index + 1]))
                }
                timeout = parsed
                sawTimeout = true
                index += 2
            default:
                if argument.hasPrefix("--idle-timeout=") {
                    guard !sawTimeout else { return .failure(.duplicateArgument("--idle-timeout")) }
                    let raw = String(argument.dropFirst("--idle-timeout=".count))
                    guard let parsed = parseDuration(raw) else {
                        return .failure(.invalidDuration(raw))
                    }
                    timeout = parsed
                    sawTimeout = true
                    index += 1
                } else {
                    return .failure(.unexpectedFlag(argument))
                }
            }
        }
        return .success(.repl(idleTimeout: timeout, readOnly: readOnly))
    }

    /// `crab doctor [--json] [--reclaim [--all | --pid <pid>] [--yes]]`.
    private static func parseDoctor(_ arguments: [String]) -> Result<CLICommand, CLIArgumentError> {
        var json = false
        var reclaim = false
        var yes = false
        var all = false
        var pid: Int32?
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--json": json = true
            case "--reclaim": reclaim = true
            case "--yes": yes = true
            case "--all": all = true
            case "--pid":
                guard index + 1 < arguments.count else { return .failure(.missingValue("--pid")) }
                let raw = arguments[index + 1]
                guard let parsed = Int32(raw), parsed > 0 else {
                    return .failure(.missingValue("--pid (a positive process id)"))
                }
                pid = parsed
                index += 1
            default: return .failure(.unexpectedFlag(argument))
            }
            index += 1
        }
        if yes && !reclaim {
            return .failure(.unexpectedFlag("--yes (only valid with --reclaim)"))
        }
        if all && !reclaim {
            return .failure(.unexpectedFlag("--all (only valid with --reclaim)"))
        }
        if pid != nil && !reclaim {
            return .failure(.unexpectedFlag("--pid (only valid with --reclaim)"))
        }
        if all && pid != nil {
            return .failure(.unexpectedFlag("--all and --pid together"))
        }
        return .success(.doctor(json: json, reclaim: reclaim, yes: yes, all: all, pid: pid))
    }

    /// `status` is the compact form of `doctor`; it takes no repair flags, because repairing is a
    /// deliberate act and `status` is meant to be safe to run while diagnosing a live session.
    private static func parseStatus(_ arguments: [String]) -> Result<CLICommand, CLIArgumentError> {
        var json = false
        for argument in arguments {
            switch argument {
            case "--json": json = true
            default: return .failure(.unexpectedFlag(argument))
            }
        }
        return .success(.status(json: json))
    }

    /// Seconds, or a number with an `s`, `m` or `h` suffix. Fractional values are allowed so a test
    /// can use `0.2s` without waiting a minute.
    public static func parseDuration(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var number = trimmed
        var multiplier = 1.0
        if let suffix = trimmed.last, "smh".contains(suffix) {
            number = String(trimmed.dropLast())
            switch suffix {
            case "s": multiplier = 1
            case "m": multiplier = 60
            case "h": multiplier = 3600
            default: return nil
            }
        }
        guard let value = Double(number), value.isFinite, value > 0 else { return nil }
        return value * multiplier
    }
}
