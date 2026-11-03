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
public enum CLIArgumentError: Error, Equatable, CustomStringConvertible, Sendable {
    case unknownCommand(String)
    case missingValue(String)
    case missingTool
    case malformedArgument(String)
    case duplicateArgument(String)
    case unexpectedFlag(String)
    case invalidDuration(String)
    case unterminatedQuote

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
            "A quoted value is missing its closing quote."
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
    /// quotes around a value (spaces preserved), a backslash escape inside double quotes or outside
    /// quotes, and an empty quoted value (`key=""`). Single quotes are literal, as in a shell.
    public static func tokenize(_ line: String) -> Result<[String], CLIArgumentError> {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        var started = false

        for character in line {
            if escaped {
                current.append(character)
                escaped = false
                started = true
                continue
            }
            if character == "\\", quote != "'" {
                escaped = true
                started = true
                continue
            }
            if let active = quote {
                if character == active {
                    quote = nil
                } else {
                    current.append(character)
                }
                started = true
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                started = true
                continue
            }
            if character.isWhitespace {
                if started {
                    tokens.append(current)
                    current = ""
                    started = false
                }
                continue
            }
            current.append(character)
            started = true
        }

        guard quote == nil else { return .failure(.unterminatedQuote) }
        // A trailing backslash is a literal backslash, not a silent drop of the character.
        if escaped { current.append("\\") }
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
