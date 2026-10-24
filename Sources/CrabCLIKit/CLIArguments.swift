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
    case exec(tool: String, arguments: [String: String], json: Bool)
    /// `tools/list`.
    case tools(json: Bool)
    /// Interactive `tools/call`.
    case repl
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
        case "tools":
            return parseTools(rest)
        case "repl":
            return rest.isEmpty ? .success(.repl) : .failure(.unexpectedFlag(rest[0]))
        default:
            return .failure(.unknownCommand(first))
        }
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
        var pairs: [String] = []

        for argument in arguments {
            if argument == "--json" {
                json = true
            } else if argument.hasPrefix("--") {
                return .failure(.unexpectedFlag(argument))
            } else if tool == nil {
                tool = argument
            } else {
                pairs.append(argument)
            }
        }

        guard let tool else { return .failure(.missingTool) }
        return parsePairs(pairs).map { .exec(tool: tool, arguments: $0, json: json) }
    }

    private static func parseTools(_ arguments: [String]) -> Result<CLICommand, CLIArgumentError> {
        var json = false
        for argument in arguments {
            guard argument == "--json" else { return .failure(.unexpectedFlag(argument)) }
            json = true
        }
        return .success(.tools(json: json))
    }
}
