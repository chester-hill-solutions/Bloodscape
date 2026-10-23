import Foundation

/// A request produced by `HTTPRequestParser`.
///
/// Everything here is what the peer *actually sent*, normalised only where normalisation cannot
/// change a security decision:
///
/// - header names are lower-cased and values trimmed, so a validator sees one spelling of `Host`
///   regardless of how the peer cased it;
/// - the target is split into a decoded path and a decoded query dictionary;
/// - the body is exactly the `Content-Length` bytes the framing promised, and **not one byte more**.
///   Bytes after the body belong to a pipelined request that this parser deliberately does not
///   consume (see `parseWithConsumedByteCount`).
public struct HTTPRequest: Sendable, Equatable {
    public var method: String

    /// Percent-decoded, with the query already split off: `"/a%20b?x=1"` yields `"/a b"`.
    public var path: String

    /// Percent-decoded query parameters. A repeated key keeps its **first** value.
    public var query: [String: String]

    /// Lower-cased names, trimmed values. Duplicates are collapsed first-wins, except `Host`, whose
    /// duplication is refused by the parser outright rather than collapsed — `Host` is the key the
    /// whole DNS-rebinding defence rests on, so an ambiguous one must never reach the validator.
    public var headers: [String: String]

    public var body: Data

    public init(
        method: String,
        path: String,
        query: [String: String] = [:],
        headers: [String: String] = [:],
        body: Data = Data()
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }
}

/// Why a request could not be parsed.
public enum HTTPParseFailure: Error, Equatable, CustomStringConvertible, Sendable {
    /// More bytes are needed before a whole request is present. This is **not** a refusal: the
    /// caller should accumulate and try again. It exists so that a partial request is never handed
    /// on as if it were whole.
    case incomplete

    /// The request line, a header line, or a percent-escape did not have the one shape we accept.
    /// Also used for the target forms we refuse outright: absolute-form, authority-form (so
    /// `CONNECT` cannot be expressed), and `*`.
    case malformedLine

    /// The header block did not fit inside `HTTPRequestParser.maxHeaderBytes`. Bounded because a
    /// listener every page on the machine can reach must not be talked into unbounded allocation.
    case headerTooLarge(limit: Int)

    /// The declared (or attempted) body exceeded `HTTPRequestParser.maxBodyBytes`.
    case bodyTooLarge(limit: Int)

    /// A `Transfer-Encoding` header was present, carrying this value. Refused outright, always.
    case unsupportedTransferEncoding(String)

    /// Two `Content-Length` headers disagreed. Refused rather than resolved, because "which one
    /// wins" is exactly the question a request-smuggling attack wants two parsers to answer
    /// differently.
    case conflictingContentLength

    /// The HTTP version was not `HTTP/1.1`. See `HTTPRequestParser` for why `HTTP/1.0` is refused.
    case unsupportedVersion(String)

    /// More than one `Host` header. Refused rather than collapsed — see `HTTPRequest.headers`.
    case duplicateHostHeader

    public var description: String {
        switch self {
        case .incomplete:
            "Incomplete request: more bytes are needed."
        case .malformedLine:
            "Malformed request: the request line or a header did not have the expected shape."
        case .headerTooLarge(let limit):
            "Header block too large (limit \(limit) bytes)."
        case .bodyTooLarge(let limit):
            "Body too large (limit \(limit) bytes)."
        case .unsupportedTransferEncoding(let value):
            "Unsupported Transfer-Encoding '\(value)'; only Content-Length framing is accepted."
        case .conflictingContentLength:
            "Conflicting Content-Length headers."
        case .unsupportedVersion(let value):
            "Unsupported HTTP version '\(value)'; only HTTP/1.1 is accepted."
        case .duplicateHostHeader:
            "Duplicate Host header."
        }
    }
}

/// Parses a **closed** HTTP/1.1 subset (`AGENT-SURFACE.md` §7, plan §4 S4).
///
/// This is not a web server and must never become one. The listener it feeds is reachable by every
/// page on the user's machine, and hand-rolled HTTP parsing is a classic footgun — request
/// smuggling and parser desync both start with two parsers disagreeing about where a request ends.
/// The defence is to accept a shape we understand *completely* and refuse everything else, rather
/// than to accept a wide shape and try to sanitise it:
///
/// - **`Content-Length` only.** `Transfer-Encoding` (chunked or otherwise) is a hard refusal, even
///   when a `Content-Length` is also present. Refusing the *presence* of the header removes the
///   front-end/back-end disagreement instead of trying to pick a winner.
/// - **No pipelining.** The body is exactly the framed bytes; anything after it is left unconsumed
///   and reported through `parseWithConsumedByteCount`, so a second request in the same buffer is
///   never silently folded into the first body.
/// - **No obs-fold.** A header line beginning with a space or tab is refused; folding is a classic
///   way to smuggle a second `Host` or `Content-Length` past a validating layer.
/// - **Origin-form targets only.** Absolute-form (which names a host in the URI that can disagree
///   with the `Host` header) and authority-form (how `CONNECT` is expressed) are refused.
/// - **Bounded.** `maxHeaderBytes` and `maxBodyBytes`, with the header cap applied before any
///   waiting, so an endless header stream is refused rather than accumulated.
/// - **`HTTP/1.1` only.** `HTTP/1.0` is refused (`.unsupportedVersion`). It is a *different framing
///   model* — connection-close delimits the body, `Host` is optional — and accepting it would mean
///   understanding a second way for a request to end. There is no client here that needs it: MCP
///   over HTTP and every command-line client speak 1.1.
public enum HTTPRequestParser {

    /// The most bytes of request line + headers we will wait for before refusing. 16 KiB is far
    /// more than any legitimate MCP client sends and small enough to bound an attacker.
    public static let maxHeaderBytes = 16 * 1024

    /// The most body we will accept. 4 MiB is generous for JSON-RPC and finite on purpose.
    public static let maxBodyBytes = 4 * 1024 * 1024

    private static let headerTerminator = Data("\r\n\r\n".utf8)
    private static let bareBlankLine = Data("\n\n".utf8)

    /// Parses the request at the start of `buffer`.
    ///
    /// Returns `.incomplete` until a whole request is present. When it succeeds, the returned
    /// request's body is exactly the framed `Content-Length` bytes; if `buffer` held more than one
    /// request, the extra bytes are discarded here, not appended to the body. Use
    /// `parseWithConsumedByteCount` when the caller needs to know that boundary.
    public static func parse(_ buffer: Data) -> Result<HTTPRequest, HTTPParseFailure> {
        parseWithConsumedByteCount(buffer).map { $0.request }
    }

    /// The same parse, also reporting how many bytes the request occupies.
    ///
    /// This is the form an accumulating transport wants. `parse(_:)` is exactly this with the count
    /// discarded; both are provided because the frozen contract names only `parse(_:)`, while a
    /// caller that reads from a socket needs the boundary to advance safely. No pipelining is
    /// supported: a caller that sees `consumedByteCount < buffer.count` is looking at a second
    /// request and should refuse it (or the connection) rather than pretend the extra bytes were
    /// part of the first.
    public static func parseWithConsumedByteCount(_ buffer: Data)
        -> Result<(request: HTTPRequest, consumedByteCount: Int), HTTPParseFailure>
    {
        // Find the end of the header block. Only CRLF is framing; a bare LF is refused below.
        guard let terminator = buffer.range(of: headerTerminator) else {
            // No blank line yet. If the bytes contain an LF-only blank line, the peer is framing
            // differently than we do — refuse rather than wait for a terminator that will never be
            // the one we expect.
            if buffer.range(of: bareBlankLine) != nil { return .failure(.malformedLine) }
            // The terminator could still arrive, but not if the cap is already reached: a valid
            // header block cannot be longer than the cap, so we can refuse now instead of waiting.
            if buffer.count >= maxHeaderBytes { return .failure(.headerTooLarge(limit: maxHeaderBytes)) }
            return .failure(.incomplete)
        }

        let headerBlockLength = buffer.distance(from: buffer.startIndex, to: terminator.lowerBound)
        let headerTotal = headerBlockLength + headerTerminator.count
        guard headerTotal <= maxHeaderBytes else {
            return .failure(.headerTooLarge(limit: maxHeaderBytes))
        }

        let headerBlock = buffer[buffer.startIndex..<terminator.lowerBound]
        guard let headerText = String(data: headerBlock, encoding: .utf8) else {
            return .failure(.malformedLine)
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else { return .failure(.malformedLine) }

        // MARK: Request line: METHOD SP request-target SP HTTP-version

        // `omittingEmptySubsequences: false` on purpose: it makes a double space ("GET  /x") leave
        // an empty component, so the count check rejects it. A relaxed split would quietly accept
        // lines that other parsers read differently.
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty, !parts[2].isEmpty else {
            return .failure(.malformedLine)
        }

        let method = String(parts[0])
        guard method.allSatisfy({ $0.isASCII && $0.isUppercase }) else { return .failure(.malformedLine) }

        let target = String(parts[1])
        // Origin-form only. Absolute-form ("http://host/path") carries its own host, which can
        // disagree with the Host header; authority-form is how CONNECT is spelled. Both are refused
        // by requiring the one form we route on.
        guard target.hasPrefix("/") else { return .failure(.malformedLine) }
        guard !containsControlCharacters(target) else { return .failure(.malformedLine) }

        let version = String(parts[2])
        guard version == "HTTP/1.1" else {
            return .failure(version.hasPrefix("HTTP/") ? .unsupportedVersion(version) : .malformedLine)
        }

        // MARK: Path and query

        let rawPath: String
        let rawQuery: String
        if let questionMark = target.firstIndex(of: "?") {
            rawPath = String(target[target.startIndex..<questionMark])
            rawQuery = String(target[target.index(after: questionMark)...])
        } else {
            rawPath = target
            rawQuery = ""
        }

        // Decode exactly once. A malformed escape is refused rather than left encoded: a path that
        // decodes to something we did not validate is worse than no path at all.
        guard let path = rawPath.removingPercentEncoding, !path.isEmpty, !containsControlCharacters(path) else {
            return .failure(.malformedLine)
        }

        var query: [String: String] = [:]
        if !rawQuery.isEmpty {
            for pair in rawQuery.split(separator: "&", omittingEmptySubsequences: true) {
                let fields = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let rawKey = fields.first,
                      let key = String(rawKey).removingPercentEncoding,
                      !containsControlCharacters(key) else {
                    return .failure(.malformedLine)
                }
                let rawValue = fields.count == 2 ? String(fields[1]) : ""
                guard let value = rawValue.removingPercentEncoding,
                      !containsControlCharacters(value) else {
                    return .failure(.malformedLine)
                }
                // First wins. A dictionary can hold one value per key, so a repeated key is
                // ambiguous; recording the first occurrence makes the ambiguity resolve the same
                // way every time, and stops a smuggled trailing parameter from overriding an
                // earlier one.
                if query[key] == nil { query[key] = value }
            }
        }

        // MARK: Headers

        var headers: [String: String] = [:]
        var contentLengthValues: [String] = []

        for line in lines.dropFirst() {
            guard !line.isEmpty else { return .failure(.malformedLine) }

            // obs-fold: a continued header line. Refused, never unfolded.
            if let first = line.unicodeScalars.first, first == " " || first == "\t" {
                return .failure(.malformedLine)
            }

            guard let colon = line.firstIndex(of: ":") else { return .failure(.malformedLine) }
            let name = String(line[line.startIndex..<colon])
            // The name must be a bare token. This is also what refuses "Host : value" — a space
            // before the colon, which some parsers treat as a header and others as a different one.
            guard isHeaderName(name) else { return .failure(.malformedLine) }

            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard !containsControlCharacters(value) else { return .failure(.malformedLine) }

            let key = name.lowercased()

            if key == "host" {
                // Two Host headers is the rebinding-relevant ambiguity; refuse rather than pick.
                guard headers["host"] == nil else { return .failure(.duplicateHostHeader) }
                headers["host"] = value
                continue
            }

            if key == "content-length" {
                contentLengthValues.append(value)
                if headers[key] == nil { headers[key] = value }
                continue
            }

            // Everything else collapses first-wins.
            if headers[key] == nil { headers[key] = value }
        }

        // MARK: Framing

        // Refuse Transfer-Encoding outright, whatever it says and whatever else is present. With a
        // chunked encoding *and* a Content-Length, a front-end and a back-end disagree about where
        // the body ends; that disagreement is request smuggling. We implement no chunked framing,
        // so there is nothing here to desync.
        if let transferEncoding = headers["transfer-encoding"] {
            return .failure(.unsupportedTransferEncoding(transferEncoding))
        }

        var contentLength = 0
        if !contentLengthValues.isEmpty {
            var parsed: [Int] = []
            for value in contentLengthValues {
                guard isDecimalDigits(value) else { return .failure(.malformedLine) }
                // All digits but too big for Int means "definitely larger than the cap".
                guard let number = Int(value) else { return .failure(.bodyTooLarge(limit: maxBodyBytes)) }
                parsed.append(number)
            }
            guard Set(parsed).count == 1 else { return .failure(.conflictingContentLength) }
            contentLength = parsed.first ?? 0
        }

        guard contentLength <= maxBodyBytes else { return .failure(.bodyTooLarge(limit: maxBodyBytes)) }

        let bodyStart = buffer.index(terminator.lowerBound, offsetBy: headerTerminator.count)
        let available = buffer.distance(from: bodyStart, to: buffer.endIndex)
        guard available >= contentLength else { return .failure(.incomplete) }
        let bodyEnd = buffer.index(bodyStart, offsetBy: contentLength)

        // Exactly the framed bytes. Anything beyond `bodyEnd` is a second request and is left
        // unconsumed — never appended to this body.
        let body = Data(buffer[bodyStart..<bodyEnd])

        let request = HTTPRequest(method: method, path: path, query: query, headers: headers, body: body)
        return .success((request: request, consumedByteCount: headerTotal + contentLength))
    }

    // MARK: Lexing helpers

    /// A header name is one or more `tchar` (RFC 9110). Restricting to `tchar` is what refuses
    /// whitespace, control characters and anything else that could make two parsers read the same
    /// line as different headers.
    private static func isHeaderName(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        return value.unicodeScalars.allSatisfy(isTokenScalar)
    }

    private static func isTokenScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x61...0x7A, 0x41...0x5A, 0x30...0x39,
             0x21, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2A, 0x2B, 0x2D, 0x2E, 0x5E, 0x5F, 0x60, 0x7C, 0x7E:
            return true
        default:
            return false
        }
    }

    private static func containsControlCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            (scalar.value < 0x20 && scalar.value != 0x09) || scalar.value == 0x7F
        }
    }

    private static func isDecimalDigits(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isASCII && $0.isNumber }
    }
}
