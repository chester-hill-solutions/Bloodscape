import Foundation

/// The one thing the protocol layer needs from its transport: a way to push a message out, and a
/// way to be told that a line arrived.
///
/// This abstraction exists so `MCPServer` never touches `FileHandle.standardInput`. That is not
/// tidiness for its own sake. The same server has to run behind stdio for a spawned `crab-mcp`
/// **and** behind the Unix-domain socket the app itself listens on (`AGENT-SURFACE.md` §7, D4 in
/// the M4 plan), and those two transports have nothing in common except "lines go in, lines come
/// out". Reading the process's own stdin inside the protocol layer would weld it to exactly one of
/// them and leave the other untestable, which is why `attach(_:)` takes a channel rather than a
/// file descriptor.
///
/// A line is one JSON-RPC message and carries **no trailing newline**. Adding one here would
/// double up on any transport that already frames on newline, and a doubled newline reads as a
/// blank message — i.e. as garbage — to the client on the far side.
public protocol MCPChannel: AnyObject {
    /// Delivers exactly one JSON-RPC message. Implementations own framing, including the newline.
    func send(_ line: String)
    /// Called with one line per message. Set by `MCPServer.attach(_:)`; the transport drives it.
    var onLine: ((String) -> Void)? { get set }
    /// Called when the peer goes away, so the server can stop answering a dead channel.
    var onClose: (() -> Void)? { get set }
}

// MARK: - Errors

/// The JSON-RPC 2.0 error codes this server can emit.
///
/// Only five of the reserved codes exist and only four are reachable from here; they are spelled as
/// a `RawRepresentable` enum rather than loose integers so a caller cannot accidentally answer with
/// a code that means something else to the client. `invalidRequest` (-32600) is deliberately *not*
/// used: see `MCPDecodeError` for why a non-object line is ignored instead of answered.
public enum JSONRPCErrorCode: Int, Sendable, Equatable {
    /// The line was not JSON at all. The only code that may carry a `null` id, because the id could
    /// not be recovered from the unparseable text.
    case parseError = -32700
    /// The request was well-formed JSON-RPC but not acceptable, e.g. a `tools/call` with no name.
    case invalidParams = -32602
    /// The method is not one this server implements.
    case methodNotFound = -32601
    /// Our fault, not the caller's: an invariant of the server itself was violated.
    case internalError = -32603
}

/// A JSON-RPC error object, carried inside `MCPResponse.error`.
public struct MCPError: Error, Sendable, Equatable {
    public var code: Int
    public var message: String

    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }

    public init(_ code: JSONRPCErrorCode, _ message: String) {
        self.init(code: code.rawValue, message: message)
    }
}

/// Why a line could not be turned into a request.
///
/// The cases are separated by what the *server should do about it*, because getting that wrong is
/// how a session dies on one bad byte:
///
/// - `malformedJSON` is the caller's error and is answered with `-32700`.
/// - `blank` and `notAnObject` and `notARequest` are answered with **silence**. JSON-RPC would have
///   a server reply `-32600` to a non-object, but a non-object cannot carry an `id`, so the reply
///   would go out with a `null` id and land in the client's stream as an answer to nothing. A batch
///   array belongs here too: MCP's stdio transport has no batches, and inventing a batch response
///   for a client that did not send one is worse than dropping the line.
public enum MCPDecodeError: Error, Sendable, Equatable {
    case malformedJSON
    case blank
    case notAnObject
    case notARequest
}

// MARK: - Identifiers and values

/// A JSON-RPC id. JSON allows a string or a number, and a client is entitled to either, so both are
/// preserved exactly rather than funnelled through `Double` — an id echoed back as `1.0` instead of
/// `1` is a different token, and some clients match on the literal.
public enum MCPID: Sendable, Equatable {
    case int(Int)
    case double(Double)
    case string(String)
    /// An explicitly `null` id. JSON-RPC discourages this; it is representable so that a response
    /// can echo whatever the peer actually sent.
    case null

    init(any value: Any) {
        switch value {
        case is NSNull:
            self = .null
        case let text as String:
            self = .string(text)
        case let number as NSNumber where !MCPValue.isBoolean(number):
            let magnitude = number.doubleValue
            let isIntegral = magnitude.rounded() == magnitude
            if isIntegral, magnitude.magnitude < 9.007_199_254_740_992e15 {
                self = .int(Int(magnitude))
            } else {
                self = .double(magnitude)
            }
        default:
            // A boolean or a container is not a legal id. Collapse to `null` rather than guessing.
            self = .null
        }
    }

    var anyValue: Any {
        switch self {
        case .int(let value): return value
        case .double(let value): return value
        case .string(let value): return value
        case .null: return NSNull()
        }
    }
}

/// A JSON value, as far as this server needs to understand one.
///
/// A closed enum rather than `Any` because `MCPRequest` has to be `Sendable`: the server hands
/// requests to a `@Sendable` `CallHandler`, so the params it read off the wire must cross that
/// boundary without an existential. The alternative — keeping the raw text and re-parsing it inside
/// the handler — would make every tool pay for a parse the server already did.
public indirect enum MCPValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([MCPValue])
    case object([String: MCPValue])

    /// Parses JSON text into a value. Used for the one place the server treats JSON as *text*: a
    /// `ToolDescriptor.inputSchema`, which `tools/list` must re-emit as a real object.
    public init?(jsonText: String) {
        guard
            let data = jsonText.data(using: .utf8),
            let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else {
            return nil
        }
        self.init(any: parsed)
    }

    init(any value: Any) {
        switch value {
        case is NSNull:
            self = .null
        case let number as NSNumber where MCPValue.isBoolean(number):
            self = .bool(number.boolValue)
        case let number as NSNumber:
            self = .number(number.doubleValue)
        case let text as String:
            self = .string(text)
        case let list as [Any]:
            self = .array(list.map(MCPValue.init(any:)))
        case let dictionary as [String: Any]:
            self = .object(dictionary.mapValues(MCPValue.init(any:)))
        default:
            self = .null
        }
    }

    var anyValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return value
        case .number(let value): return value
        case .string(let value): return value
        case .array(let values): return values.map { $0.anyValue }
        case .object(let fields): return fields.mapValues { $0.anyValue }
        }
    }

    /// The scalar as a string, or `nil` for a container.
    ///
    /// This is the bridge between MCP's JSON arguments and the `[String: String]` a tool actually
    /// receives. JSON has three scalar shapes and a tool wants one, so `true` becomes `"true"` and
    /// `5` becomes `"5"`; a nested object has no honest string form and is rejected by the caller as
    /// a bad parameter instead of being stringified into something a tool would silently misread.
    public var stringValue: String? {
        switch self {
        case .string(let value): return value
        case .bool(let value): return value ? "true" : "false"
        case .number(let value):
            if value.rounded() == value, value.magnitude < 9.007_199_254_740_992e15 {
                return String(Int(value))
            }
            return String(value)
        case .null, .array, .object: return nil
        }
    }

    /// `JSONSerialization` bridges JSON booleans to `NSNumber`, and `as? Bool` on the result is true
    /// for `0` and `1` as well — so the type id is the only reliable test. Without it, `{"limit": 1}`
    /// would arrive at a tool as `"true"`.
    static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}

// MARK: - Request

/// A JSON-RPC request, or a notification.
///
/// `isNotification` is derived rather than stored: JSON-RPC defines a notification as a request
/// *without* an `id` member, so keeping a separate flag would let the two drift apart.
public struct MCPRequest: Sendable, Equatable {
    public var id: MCPID?
    public var method: String
    public var params: MCPValue?

    public var isNotification: Bool { id == nil }

    public init(id: MCPID?, method: String, params: MCPValue? = nil) {
        self.id = id
        self.method = method
        self.params = params
    }

    /// Turns one line into a request, or says why it cannot be answered.
    public static func decode(_ line: String) throws -> MCPRequest {
        guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPDecodeError.blank
        }
        guard
            let data = line.data(using: .utf8),
            let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else {
            throw MCPDecodeError.malformedJSON
        }
        // `fragmentsAllowed` above is what makes this distinction possible: without it a bare `42`
        // is itself a parse failure, and the line would be answered as garbage instead of ignored.
        guard let object = parsed as? [String: Any] else {
            throw MCPDecodeError.notAnObject
        }
        guard let method = object["method"] as? String else {
            // No `method`: this is a client's *response*, or junk. There is nothing to dispatch.
            throw MCPDecodeError.notARequest
        }
        // A JSON `null` id arrives as `NSNull`, which is *present*, so an explicit `null` stays
        // distinct from an absent id.
        let id = object["id"].map(MCPID.init(any:))
        let params = object["params"].map(MCPValue.init(any:))
        return MCPRequest(id: id, method: method, params: params)
    }
}

// MARK: - Response

/// A JSON-RPC response: exactly one of `result` and `error`, plus the id being answered.
public struct MCPResponse: Sendable, Equatable {
    /// `nil` means "id unknown", which is only legal for a parse error.
    public var id: MCPID?
    public var result: MCPValue?
    public var error: MCPError?

    public init(id: MCPID?, result: MCPValue? = nil, error: MCPError? = nil) {
        self.id = id
        self.result = result
        self.error = error
    }

    public static func result(_ value: MCPValue, id: MCPID?) -> MCPResponse {
        MCPResponse(id: id, result: value)
    }

    public static func failure(_ error: MCPError, id: MCPID?) -> MCPResponse {
        MCPResponse(id: id, error: error)
    }

    var jsonObject: [String: Any] {
        var object: [String: Any] = ["jsonrpc": "2.0", "id": (id ?? .null).anyValue]
        if let error {
            object["error"] = ["code": error.code, "message": error.message]
        } else {
            object["result"] = (result ?? .null).anyValue
        }
        return object
    }

    /// The wire form. Keys are sorted so two runs of the same session produce byte-identical
    /// output, which is what makes a recorded transcript a usable test fixture.
    public var jsonLine: String {
        MCPResponse.text(jsonObject)
    }

    /// The inverse of `jsonLine`, so a client — or a test asserting on the stream — does not have to
    /// hand-roll `JSONSerialization` to find out what came back.
    public static func decode(_ line: String) throws -> MCPResponse {
        guard
            let data = line.data(using: .utf8),
            let parsed = try? JSONSerialization.jsonObject(with: data),
            let object = parsed as? [String: Any]
        else {
            throw MCPDecodeError.malformedJSON
        }
        let id = object["id"].map(MCPID.init(any:))
        if let error = object["error"] as? [String: Any] {
            let code = (error["code"] as? NSNumber)?.intValue ?? JSONRPCErrorCode.internalError.rawValue
            let message = error["message"] as? String ?? ""
            return MCPResponse(id: id, error: MCPError(code: code, message: message))
        }
        return MCPResponse(id: id, result: object["result"].map(MCPValue.init(any:)))
    }

    /// `JSONSerialization` fails only on values JSON cannot represent — NaN, infinity, non-string
    /// dictionary keys. Nothing reachable from this file produces those, so the fallback is a
    /// total-function guarantee rather than a path the server can walk; it exists because returning
    /// a malformed line would corrupt the stream, which is the one failure this whole file is built
    /// to avoid.
    static func text(_ object: [String: Any]) -> String {
        guard
            let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
            let text = String(data: data, encoding: .utf8)
        else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"response could not be encoded"}}"#
        }
        return text
    }
}
