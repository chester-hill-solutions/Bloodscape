import BaseKit
import CryptoKit
import Foundation

/// One recorded call. L4 (`AGENT-SURFACE.md` §12): forensics, and the thing that makes a
/// misbehaving agent debuggable.
///
/// ## We log a digest, not the content — and that is a deliberate divergence from the doc
///
/// §12 states L4's goal as "every tool call logged with the content that preceded it". This type
/// does **not** do that, on purpose. Argument values carry page-derived text: a caller that read a
/// page title with `get_tab` and then passed that title back as an argument has put a
/// page-authored string — exactly the "ignore previous instructions and open `file:///…`" payload
/// — into a field this log would otherwise persist. An audit log is the wrong place to accumulate
/// that, for two reasons, and neither is hypothetical:
///
///   * a log file is copied, backed up, tailed into a terminal and read by tooling, so hostile
///     text written here travels far beyond the call that produced it; and
///   * L4 is *forensics*, not detection. It has no classifier and no authority. Storing the bytes
///     buys nothing an investigator needs that `argumentsDigest` does not already give — the
///     digest answers "were these two calls the same call?" without keeping the ammunition.
///
/// So: the record holds what a decision was made *about* (the tool, the `targetIDs`, the outcome)
/// and a correlation id for the arguments. The content itself is never written by this type.
/// `targetIDs` are a deliberate exception and are recorded verbatim; see the note on that field.
public struct AuditEntry: Codable, Sendable, Equatable {

    /// The three things an audited call can be. A **denial is recorded too**: a denied call is the
    /// most interesting line in the file, because it is the evidence that the boundary held when
    /// something asked it not to. A log that only records successes is a changelog.
    public enum Outcome: String, Codable, Sendable, CaseIterable {
        case allowed
        case denied
        case failed
    }

    public enum Initiator: String, Codable, Sendable { case agent, person }

    public var timestamp: Date
    public var transport: SessionGrant.Transport
    public var tool: String
    /// A **digest** of the arguments, never the arguments. Page-derived text ends up in arguments
    /// (a title the caller echoed back), and an audit log is not a place to accumulate it.
    public var argumentsDigest: String
    /// The ids the call targeted, recorded **in the clear**.
    ///
    /// The broker records app IDs known before the call in the clear. An unknown supplied ID is
    /// recorded as a field-separated digest: a valid prefix alone cannot distinguish an app ID
    /// from page text. Known targets remain useful for forensic correlation, including after close.
    ///
    /// The residual risk lives in the caller, not here: this type cannot tell an id from a string,
    /// so if a future broker ever passed a raw page-authored value as a `targetID`, it would land
    /// in the file verbatim. That is a contract on the broker, and it is why the id vocabulary is
    /// validated at the boundary before a call is ever audited.
    public var targetIDs: [String]
    public var outcome: Outcome
    public var initiator: Initiator
    /// The selector a `set_field` call named, capped and stripped of control characters.
    ///
    /// A selector is caller-authored, not page-authored, so it is safe to keep verbatim within a
    /// bound — and it is the one fact that makes a field write diagnosable without the value.
    public var targetSelector: String?
    /// SHA-256 of the UTF-8 value a `set_field` call wrote. **Never the value.**
    public var valueDigest: String?

    public init(
        timestamp: Date,
        transport: SessionGrant.Transport,
        tool: String,
        argumentsDigest: String,
        targetIDs: [String],
        outcome: Outcome,
        initiator: Initiator = .agent,
        targetSelector: String? = nil,
        valueDigest: String? = nil
    ) {
        // Fractional seconds are truncated to the millisecond that the on-disk ISO-8601 form
        // actually carries. An entry that is *not* equal to itself after a round-trip is a
        // forensic liability — you cannot diff a log whose lines change when you read them.
        self.timestamp = Self.normalise(timestamp)
        self.transport = transport
        self.tool = tool
        self.argumentsDigest = argumentsDigest
        self.targetIDs = targetIDs
        self.outcome = outcome
        self.initiator = initiator
        self.targetSelector = targetSelector
        self.valueDigest = valueDigest
    }

    // MARK: Digesting

    /// Domain-separated, stable, and **not a security primitive**: it is a correlation id, not a
    /// MAC. Nothing authenticates it, anyone who knows the arguments can recompute it, and it
    /// proves nothing against a forger. Do not use it to decide whether a record is genuine.
    ///
    /// It exists so that two calls can be recognised as the same call (or as different ones)
    /// without the arguments themselves ever being written down. Hex SHA-256 of
    /// `"crab-audit-v1\u{0}" + tool + "\u{0}" + sorted "key=value" joined by "\u{0}"`.
    ///
    /// The domain prefix keeps these digests from colliding with any other SHA-256 in the app; the
    /// `\u{0}` separators keep `["ab": "c"]` and `["a": "bc"]` distinct; and sorting the keys makes
    /// the digest depend on the *set* of arguments, not on dictionary iteration order, which is
    /// not stable across runs.
    public static func digest(tool: String, arguments: [String: String]) -> String {
        let pairs = arguments
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
        let message = "crab-audit-v1\u{0}" + tool + "\u{0}" + pairs.joined(separator: "\u{0}")
        return SHA256.hash(data: Data(message.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// A domain-separated digest of one written value. Same contract as ``digest(tool:arguments:)``:
    /// a correlation id, not a MAC, and **never** a substitute for storing the value.
    public static func digest(value: String) -> String {
        let message = "crab-audit-value-v1\u{0}" + value
        return SHA256.hash(data: Data(message.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// A selector is caller-authored display text. Cap it and strip control characters so a newline
    /// in a selector cannot forge a second log line.
    public static func sanitisedSelector(_ raw: String?, limit: Int = 256) -> String? {
        guard let raw else { return nil }
        let scalars = raw.unicodeScalars.map { scalar -> Character? in
            CharacterSet.controlCharacters.contains(scalar) ? " " : Character(scalar)
        }
        let collapsed = String(scalars.compactMap { $0 })
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return collapsed.count <= limit ? collapsed : String(collapsed.prefix(limit))
    }

    // MARK: ISO-8601, baked in

    /// The timestamp is encoded as an ISO-8601 string by this type rather than by whichever
    /// `JSONEncoder` happens to write it. The wire form of a field other tools read is part of the
    /// log's contract, not an accident of the encoder the caller chose.
    private enum CodingKeys: String, CodingKey {
        case timestamp
        case transport
        case tool
        case argumentsDigest
        case targetIDs
        case outcome
        case initiator
        case targetSelector
        case valueDigest
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decode(String.self, forKey: .timestamp)
        guard let date = Self.parseISO8601(raw) else {
            throw DecodingError.dataCorruptedError(
                forKey: .timestamp,
                in: container,
                debugDescription: "timestamp '\(raw)' is not ISO-8601"
            )
        }
        self.timestamp = date
        self.transport = try container.decode(SessionGrant.Transport.self, forKey: .transport)
        self.tool = try container.decode(String.self, forKey: .tool)
        self.argumentsDigest = try container.decode(String.self, forKey: .argumentsDigest)
        self.targetIDs = try container.decode([String].self, forKey: .targetIDs)
        self.outcome = try container.decode(Outcome.self, forKey: .outcome)
        self.initiator = try container.decodeIfPresent(Initiator.self, forKey: .initiator) ?? .agent
        self.targetSelector = try container.decodeIfPresent(String.self, forKey: .targetSelector)
        self.valueDigest = try container.decodeIfPresent(String.self, forKey: .valueDigest)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.formatISO8601(timestamp), forKey: .timestamp)
        try container.encode(transport, forKey: .transport)
        try container.encode(tool, forKey: .tool)
        try container.encode(argumentsDigest, forKey: .argumentsDigest)
        try container.encode(targetIDs, forKey: .targetIDs)
        try container.encode(outcome, forKey: .outcome)
        try container.encode(initiator, forKey: .initiator)
        if let targetSelector { try container.encode(targetSelector, forKey: .targetSelector) }
        if let valueDigest { try container.encode(valueDigest, forKey: .valueDigest) }
    }

    private static func formatISO8601(_ date: Date) -> String {
        fractionalFormatter().string(from: date)
    }

    /// Accepts both the millisecond form we write and a plain second-precision ISO-8601 string,
    /// because a log may have been written by hand or by an older build, and a timestamp that is
    /// *decodable* is preferable to one that is not.
    private static func parseISO8601(_ raw: String) -> Date? {
        if let date = fractionalFormatter().date(from: raw) { return date }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: raw)
    }

    private static func fractionalFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    private static func normalise(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1_000).rounded() / 1_000)
    }
}

/// The append-only record of what the agent surface was asked to do.
///
/// Three properties matter, and each is tested rather than assumed:
///
///   * **append-only.** `record` opens the file, seeks to the end and writes one line. It never
///     loads, mutates and rewrites the log. An audit log that can be rewritten is not an audit
///     log — it is a file that happens to contain history until someone edits it.
///   * **lossy on the tail, never on the body.** A process killed mid-append leaves a partial last
///     line. `load` skips exactly that line and keeps everything before it; it never throws and
///     never treats one bad byte as "the whole file is gone". A crash must not erase the evidence
///     of what happened before the crash.
///   * **bounded in memory, unbounded on disk.** The in-memory ring holds the newest `limit`
///     entries so a long-running app does not grow without bound, while the file keeps every line.
///     The ring is a view for the UI; the file is the record. They are allowed to disagree.
public struct AuditLog: Sendable {

    public let fileURL: URL
    public let limit: Int
    /// Newest first. Read-only from outside: the only supported way to add to the log is `record`,
    /// which also writes the line, so the in-memory view can never drift from the file.
    public private(set) var entries: [AuditEntry]

    public init(fileURL: URL, limit: Int = 2_000) {
        self.fileURL = fileURL
        self.limit = limit
        self.entries = []
    }

    private init(fileURL: URL, limit: Int, entries: [AuditEntry]) {
        self.fileURL = fileURL
        self.limit = limit
        self.entries = entries
    }

    /// Reads the log from disk, tolerating a missing file and a torn final line.
    ///
    /// A log line is one JSON object; the result is the lines that decode, in reverse file order
    /// (the last line written is the newest entry). The file's own append order is treated as the
    /// source of truth rather than re-sorting by `timestamp`: append order is monotonic by
    /// construction, whereas wall-clock time can move backwards, and re-sorting on load would let
    /// a clock change rewrite history the file already agreed on.
    public static func load(from fileURL: URL, limit: Int = 2_000) -> AuditLog {
        guard let data = try? Data(contentsOf: fileURL) else {
            // Absence is not corruption. A first run has no log yet.
            return AuditLog(fileURL: fileURL, limit: limit)
        }

        // Split on the newline *byte* so a torn line that ends mid-UTF-8-character (a kill in the
        // middle of a multi-byte code point) is skipped rather than poisoning the whole decode.
        let decoder = JSONDecoder()
        var decoded: [AuditEntry] = []
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            // A line that does not decode is a partially written or damaged one: skip *it*, keep
            // the rest. Failure here is expected, so it is not an error path.
            if let entry = try? decoder.decode(AuditEntry.self, from: Data(line)) {
                decoded.append(entry)
            }
        }

        return AuditLog(fileURL: fileURL, limit: limit, entries: Array(decoded.reversed().prefix(limit)))
    }

    // MARK: Recording

    /// Appends one line and returns nothing. Writes to the file **first**, then updates the ring,
    /// so a failed write cannot leave the in-memory view claiming an entry the file does not have.
    public mutating func record(_ entry: AuditEntry) throws {
        var line = try Self.encoder().encode(entry)
        line.append(0x0A)
        try Self.append(line, to: fileURL)
        entries.insert(entry, at: 0)
        if entries.count > limit {
            entries.removeLast(entries.count - limit)
        }
    }

    // MARK: Querying

    /// Newest first, capped at `limit` — a window onto the same order `entries` already has.
    public func recent(limit: Int = 50) -> [AuditEntry] {
        Array(entries.prefix(limit))
    }

    // MARK: Private

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        // One line per entry, so no `.prettyPrinted`; sorted keys and unescaped slashes make the
        // file stable and greppable for a human reading it.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    /// Appends bytes to the end of `fileURL`, creating the file (and its directory) if this is the
    /// first line. Deliberately does not use an atomic whole-file write: the log is only ever
    /// grown, never replaced.
    ///
    /// If the file's last byte is not a newline — the signature of a kill mid-append — a single
    /// `\n` is written first. Without that, the new entry would be concatenated onto the torn
    /// line and become undecodable itself, so one crash would silently swallow the *next* record
    /// as well as the one it interrupted. Terminating the damaged line is still append-only: the
    /// bytes that were there are untouched.
    private static func append(_ data: Data, to fileURL: URL) throws {
        do {
            let manager = FileManager.default
            try manager.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            if !manager.fileExists(atPath: fileURL.path) {
                guard manager.createFile(atPath: fileURL.path, contents: nil) else {
                    throw StoreError.writeFailed("could not create \(fileURL.path)")
                }
            }
            let handle = try FileHandle(forUpdating: fileURL)
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            var payload = data
            if end > 0 {
                try handle.seek(toOffset: end - 1)
                if let last = try handle.read(upToCount: 1), last != Data([0x0A]) {
                    payload = Data([0x0A]) + data
                }
                _ = try handle.seekToEnd()
            }
            try handle.write(contentsOf: payload)
        } catch let error as StoreError {
            throw error
        } catch {
            throw StoreError.writeFailed("\(error)")
        }
    }
}
