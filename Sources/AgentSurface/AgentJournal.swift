import Foundation

/// One step of a `run`, as the journal names it.
///
/// A composite call is one journal record, not N unexplained rows: the envelope is one call, and a
/// reader follows it as one. The step's result stays in the call's preview; this is the index.
public struct AgentJournalStep: Codable, Sendable, Equatable {
    public var index: Int
    public var tool: String
    public var ok: Bool
    /// Why a failed step failed, redacted and capped. `nil` for a step that succeeded.
    public var detail: String?

    enum CodingKeys: String, CodingKey {
        case index, tool, ok, detail
    }

    public init(index: Int, tool: String, ok: Bool, detail: String? = nil) {
        self.index = index
        self.tool = tool
        self.ok = ok
        self.detail = detail
    }
}

/// One journalled call: what the agent actually did, in a form a person or the agent can read back.
///
/// This is **not** the audit log, and the two must never merge. `AuditLog` is the tamper-evident
/// index: append-only, never pruned, and deliberately content-free. The journal is the readable
/// record: it keeps redacted arguments and a bounded result preview for a short retention window so
/// that "what did the agent do on that tab?" has an answer that is not a digest. The separation is
/// load-bearing in one direction only — a redaction bug must not be able to eat audit evidence — so
/// the journal is written beside the digest and never replaces it.
public struct AgentJournalEntry: Codable, Sendable, Equatable {
    /// The activity id the call was reported under, and the value stamped into its `call_id`. It is
    /// what ties this row to the audit line and to the result the caller received.
    public var callID: String
    public var sessionID: String
    public var tool: String
    /// Unix epoch milliseconds. A `Date` would be encoded differently by whichever encoder read it;
    /// the journal's on-disk shape is part of its contract, so it stores the number directly.
    public var startedAtMs: Int64
    public var durationMs: Int
    public var outcome: AuditEntry.Outcome
    /// The strongest provenance in what the result preview contains. Absent on a failure.
    public var provenance: ToolProvenance?
    /// Arguments as the call received them, after id canonicalisation and **after redaction**.
    public var arguments: [String: String]
    /// A bounded, redacted preview of the result's data. Never the whole payload.
    public var resultPreview: String?
    /// The result's own one-line note, capped. Ours, never page text.
    public var note: String?
    /// `run`'s steps, when the call was a composite.
    public var steps: [AgentJournalStep]?
    /// Something was cut to keep the record bounded — an argument, the preview, or a step list.
    public var isTruncated: Bool

    /// `snake_case` on the wire (DEC-20). The journal file and the `get_journal` payload are the
    /// same shape, so there is one spelling to learn.
    enum CodingKeys: String, CodingKey {
        case tool, outcome, provenance, arguments, note, steps
        case callID = "call_id"
        case sessionID = "session_id"
        case startedAtMs = "started_at_ms"
        case durationMs = "duration_ms"
        case resultPreview = "result_preview"
        case isTruncated = "is_truncated"
    }

    public init(
        callID: String,
        sessionID: String,
        tool: String,
        startedAtMs: Int64,
        durationMs: Int,
        outcome: AuditEntry.Outcome,
        provenance: ToolProvenance? = nil,
        arguments: [String: String] = [:],
        resultPreview: String? = nil,
        note: String? = nil,
        steps: [AgentJournalStep]? = nil,
        isTruncated: Bool = false
    ) {
        self.callID = callID
        self.sessionID = sessionID
        self.tool = tool
        self.startedAtMs = startedAtMs
        self.durationMs = durationMs
        self.outcome = outcome
        self.provenance = provenance
        self.arguments = arguments
        self.resultPreview = resultPreview
        self.note = note
        self.steps = steps
        self.isTruncated = isTruncated
    }

    public var startedAt: Date { Date(timeIntervalSince1970: Double(startedAtMs) / 1_000) }
}

/// The standard-shape export of a journal entry.
///
/// OpenTelemetry's span vocabulary, flattened to what a JSON line can carry: ids as hex strings,
/// nanosecond timestamps, a status, and string attributes. The point is not to be a tracing backend —
/// it is that "export a session" should emit something a span reader already understands, rather
/// than a bespoke JSON dialect that only this app can read.
public struct AgentJournalSpan: Codable, Sendable, Equatable {
    public struct Status: Codable, Sendable, Equatable {
        /// `OK` or `ERROR`; OTel's third value (`UNSET`) is not a decision a call has made.
        public var code: String
        public var message: String?

        public init(code: String, message: String? = nil) {
            self.code = code
            self.message = message
        }
    }

    public var traceID: String
    public var spanID: String
    public var name: String
    public var startTimeUnixNano: Int64
    public var endTimeUnixNano: Int64
    public var status: Status
    public var attributes: [String: String]

    enum CodingKeys: String, CodingKey {
        case traceID = "trace_id"
        case spanID = "span_id"
        case name
        case startTimeUnixNano = "start_time_unix_nano"
        case endTimeUnixNano = "end_time_unix_nano"
        case status
        case attributes
    }
}

public enum AgentJournalError: Error, Equatable, CustomStringConvertible {
    case cannotCreate(String)
    case writeFailed(String)
    /// The session's journal has reached its on-disk cap. Recording stops rather than growing
    /// without bound; the audit log still has the digest of every call.
    case full

    public var description: String {
        switch self {
        case .cannotCreate(let path): "Could not create the agent journal at \(path)."
        case .writeFailed(let reason): "Could not write to the agent journal: \(reason)"
        case .full: "This session's journal is full; further calls are not journalled."
        }
    }
}

/// The per-session append-only journal (`AGENT-SURFACE.md` §8/§10).
///
/// One file per session, `journal/<session>.jsonl`, mode `0600` inside a `0700` directory. It is
/// best-effort by design: a journal that cannot be written must never fail the call it describes, so
/// the host records with `try?`. What it buys in exchange is a readable trajectory, which the digest
/// log deliberately does not keep.
///
/// **Retention is short and enforced.** Files older than ``retention`` are removed, and only the
/// newest ``maximumSessions`` survive a prune. The digest log is the long-lived record; the journal
/// is the sensitive one and does not outlive the work it explains.
public final class AgentJournal: @unchecked Sendable {
    public static let defaultRetention: TimeInterval = 7 * 24 * 60 * 60
    public static let defaultMaximumSessions = 50
    /// Per-session cap. A runaway caller cannot fill the disk through the journal; the digest still
    /// records every call after the cap is reached.
    public static let maximumFileBytes = 8 * 1024 * 1024
    /// How many entries one read returns. Bounded so a `get_journal` reply stays small.
    public static let maximumEntriesPerRead = 50

    public let directory: URL
    public let retention: TimeInterval
    public let maximumSessions: Int

    private let lock = NSLock()

    public init(
        directory: URL,
        retention: TimeInterval = AgentJournal.defaultRetention,
        maximumSessions: Int = AgentJournal.defaultMaximumSessions
    ) {
        self.directory = directory
        self.retention = retention
        self.maximumSessions = maximumSessions
    }

    // MARK: Writing

    /// Appends one record — **redacted here**, at the store, not at the caller.
    ///
    /// The guarantee is "redacted at write", so it belongs where the write happens: a future caller
    /// that forgets to sanitise cannot put a credential on disk. Throws only for the caller's
    /// information — the host swallows it, because a journal write is never allowed to fail the call
    /// it describes.
    public func record(_ entry: AgentJournalEntry) throws {
        var clean = entry
        var truncated = entry.isTruncated

        let arguments = JournalRedaction.arguments(from: entry.arguments, tool: entry.tool)
        clean.arguments = arguments.arguments
        truncated = truncated || arguments.isTruncated

        if let preview = entry.resultPreview {
            let measured = JournalRedaction.redactMeasuring(preview)
            clean.resultPreview = measured.text
            if measured.cost.inputBytes > measured.cost.scannedBytes { truncated = true }
        }
        if let note = entry.note {
            let measured = JournalRedaction.redactMeasuring(note, limit: 512)
            clean.note = measured.text
            if measured.cost.inputBytes > measured.cost.scannedBytes { truncated = true }
        }
        if let steps = entry.steps {
            clean.steps = steps.map { step in
                var step = step
                if let detail = step.detail {
                    let measured = JournalRedaction.redactMeasuring(detail, limit: 512)
                    step.detail = measured.text
                    if measured.cost.inputBytes > measured.cost.scannedBytes { truncated = true }
                }
                return step
            }
        }
        clean.isTruncated = truncated

        let line: Data
        do {
            var encoded = try Self.encoder().encode(clean)
            encoded.append(0x0A)
            line = encoded
        } catch {
            throw AgentJournalError.writeFailed("\(error)")
        }
        lock.lock(); defer { lock.unlock() }
        try append(line, to: fileURL(for: entry.sessionID))
    }

    /// Reads the newest `limit` entries in the session's own file, in the order they happened.
    ///
    /// Returns the tail rather than the head because the question a caller asks is almost always
    /// "what did I just do"; `isTruncated` says whether older entries exist.
    public func entries(
        sessionID: String, limit: Int = 20
    ) -> (entries: [AgentJournalEntry], isTruncated: Bool) {
        let bounded = max(0, min(limit, Self.maximumEntriesPerRead))
        lock.lock()
        let data = (try? Data(contentsOf: fileURL(for: sessionID))).map { raw in
            // The cap is enforced at write, so a larger file was not written by this build. Read its
            // tail rather than pretending it is empty: a damaged file still has a newest record.
            raw.count <= Self.maximumFileBytes ? raw : raw.suffix(Self.maximumFileBytes)
        }
        lock.unlock()
        guard let data, !data.isEmpty else { return ([], false) }

        let decoder = JSONDecoder()
        let decoded = data.split(separator: 0x0A, omittingEmptySubsequences: true).compactMap {
            try? decoder.decode(AgentJournalEntry.self, from: Data($0))
        }
        guard bounded > 0 else { return ([], !decoded.isEmpty) }
        return (Array(decoded.suffix(bounded)), decoded.count > bounded)
    }

    // MARK: Retention

    /// Removes journals past the retention window and keeps only the newest `maximumSessions`.
    ///
    /// Called at startup, which is the only moment nothing can be writing: a session id does not
    /// survive a relaunch, so no live writer can own a file this removes.
    @discardableResult
    public func prune(now: Date = Date()) -> Int {
        lock.lock(); defer { lock.unlock() }
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else { return 0 }
        let files: [(url: URL, modified: Date)] = names
            .filter { $0.hasSuffix(".jsonl") }
            .compactMap { name in
                let url = directory.appendingPathComponent(name)
                guard let attributes = try? manager.attributesOfItem(atPath: url.path),
                      let modified = attributes[.modificationDate] as? Date
                else { return nil }
                return (url, modified)
            }
        var removed = 0
        var survivors: [(url: URL, modified: Date)] = []
        for file in files.sorted(by: { $0.modified > $1.modified }) {
            let expired = now.timeIntervalSince(file.modified) > retention
            let overCount = survivors.count >= maximumSessions
            if expired || overCount {
                if (try? manager.removeItem(at: file.url)) != nil { removed += 1 }
            } else {
                survivors.append(file)
            }
        }
        return removed
    }

    // MARK: Export

    /// The session's journal as OTel-shaped spans, newest `limit` calls.
    public func spans(sessionID: String, limit: Int = 20) -> [AgentJournalSpan] {
        let read = entries(sessionID: sessionID, limit: limit)
        return read.entries.map { entry in
            var attributes: [String: String] = [
                "service.name": "crab-browser",
                "crab.session_id": entry.sessionID,
                "crab.tool": entry.tool,
                "crab.outcome": entry.outcome.rawValue,
                "crab.call_id": entry.callID,
            ]
            if let provenance = entry.provenance {
                attributes["crab.provenance"] = String(describing: provenance)
            }
            if !entry.arguments.isEmpty,
               let data = try? JSONSerialization.data(
                   withJSONObject: entry.arguments, options: [.sortedKeys]
               ) {
                attributes["crab.arguments"] = String(decoding: data, as: UTF8.self)
            }
            if let preview = entry.resultPreview { attributes["crab.result_preview"] = preview }
            if let note = entry.note { attributes["crab.note"] = note }
            if let steps = entry.steps,
               let data = try? JSONEncoder().encode(steps) {
                attributes["crab.steps"] = String(decoding: data, as: UTF8.self)
            }
            return AgentJournalSpan(
                traceID: entry.sessionID,
                spanID: entry.callID,
                name: entry.tool,
                startTimeUnixNano: entry.startedAtMs * 1_000_000,
                endTimeUnixNano: (entry.startedAtMs + Int64(entry.durationMs)) * 1_000_000,
                status: AgentJournalSpan.Status(
                    code: entry.outcome == .failed ? "ERROR" : "OK"
                ),
                attributes: attributes
            )
        }
    }

    // MARK: Paths and appending

    /// `<session>.jsonl`, with everything outside the safe set replaced. Session ids are minted
    /// internally (`as_…`), so this is containment rather than a naming choice.
    func fileURL(for sessionID: String) -> URL {
        var safe = sessionID.map { character -> Character in
            character.isLetter || character.isNumber || character == "_" || character == "-"
                || character == "." ? character : "_"
        }
        if safe.isEmpty { safe = ["s"] }
        let name = String(safe.prefix(96))
        return directory.appendingPathComponent("\(name).jsonl")
    }

    private func append(_ line: Data, to url: URL) throws {
        let manager = FileManager.default
        do {
            if !manager.fileExists(atPath: directory.path) {
                try manager.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } else {
                // Idempotent: a directory that already existed with looser modes is tightened. The
                // journal is the one store that keeps redacted-but-real arguments.
                try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            }
            if !manager.fileExists(atPath: url.path) {
                guard manager.createFile(atPath: url.path, contents: nil) else {
                    throw AgentJournalError.cannotCreate(url.path)
                }
                try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
            let attributes = try manager.attributesOfItem(atPath: url.path)
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            guard size < Self.maximumFileBytes else { throw AgentJournalError.full }

            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            var payload = line
            // The same torn-tail repair the audit log uses: one crash must not swallow the next
            // record by concatenating it onto a half-written line.
            if end > 0 {
                try handle.seek(toOffset: end - 1)
                if let last = try handle.read(upToCount: 1), last != Data([0x0A]) {
                    payload = Data([0x0A]) + line
                }
                _ = try handle.seekToEnd()
            }
            try handle.write(contentsOf: payload)
        } catch let error as AgentJournalError {
            throw error
        } catch {
            throw AgentJournalError.writeFailed("\(error)")
        }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

// MARK: - Redaction

/// Bounded, shape-based redaction for the journal.
///
/// The bound is the point. An unbounded identifier regex over a multi-megabyte result is quadratic
/// in the worst case and hangs the call; this scans at most ``scanLimit`` bytes of any one value
/// *before* any pattern runs, so the cost is a constant per field and independent of how large the
/// page read was. The rest of the value is not stored at all, which is a stronger guarantee than
/// redacting it would have been.
enum JournalRedaction {
    /// How much of one value is ever looked at. Measured, not guessed: the patterns below are a few
    /// hundred bytes of automaton work per kilobyte.
    static let scanLimit = 8 * 1024
    /// How much of one argument value is kept after redaction.
    static let fieldLimit = 1 * 1024
    /// The total the arguments may occupy in one record.
    static let argumentsLimit = 8 * 1024

    struct Cost: Sendable, Equatable {
        var inputBytes: Int
        var scannedBytes: Int
        var outputBytes: Int
    }

    /// The result is what goes on disk; the cost is what the bound's test asserts on.
    static func redactMeasuring(
        _ text: String, limit: Int = scanLimit
    ) -> (text: String, cost: Cost) {
        let inputBytes = text.utf8.count
        let bounded: String
        let scanned: Int
        if inputBytes <= limit {
            bounded = text
            scanned = inputBytes
        } else {
            // Cut on a byte boundary and decode leniently: a truncated multi-byte scalar becomes a
            // replacement character, which is a better record than dropping the value or throwing.
            bounded = String(decoding: text.utf8.prefix(limit), as: UTF8.self) + "…[truncated]"
            scanned = limit
        }
        var output = bounded
        for rule in rules {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = rule.regex.stringByReplacingMatches(
                in: output, range: range, withTemplate: rule.template
            )
        }
        return (
            output,
            Cost(inputBytes: inputBytes, scannedBytes: scanned, outputBytes: output.utf8.count)
        )
    }

    static func redact(_ text: String, limit: Int = scanLimit) -> String {
        redactMeasuring(text, limit: limit).text
    }

    /// The argument map as it may be stored: one value per key, capped, redacted, and with the
    /// values that are secret **because of their key** removed entirely rather than inspected.
    static func arguments(
        from arguments: [String: String], tool: String
    ) -> (arguments: [String: String], isTruncated: Bool) {
        var out: [String: String] = [:]
        var remaining = argumentsLimit
        var truncated = false
        for key in arguments.keys.sorted() {
            // A `run`'s steps are recorded as the envelope's structured `steps` field, not as the
            // raw JSON argument: two views of the same thing would eventually disagree.
            if tool == "run", key == "steps" { continue }
            let raw = arguments[key] ?? ""
            if isSecretKey(key) || isTextEntryValue(key, tool: tool) {
                // The length is the useful part: it says a value was entered and roughly how much,
                // without storing characters the journal cannot tell a password from a search box.
                out[key] = "[redacted \(raw.utf8.count) bytes]"
                continue
            }
            let (redacted, cost) = redactMeasuring(raw, limit: fieldLimit)
            if cost.outputBytes > remaining {
                truncated = true
                continue
            }
            remaining -= cost.outputBytes
            out[key] = redacted
        }
        return (out, truncated)
    }

    /// Arguments whose *value* is never stored, only its size.
    ///
    /// A field write and a typing verb both carry characters the journal cannot classify: the same
    /// API types a search box and a password field. Shape-redacting those would catch a key-shaped
    /// secret and miss an ordinary password, so the safe answer is to record **that** something was
    /// entered, how many bytes, and where — never the characters. The person's own reading of the
    /// journal is not worth storing their password for.
    private static func isTextEntryValue(_ key: String, tool: String) -> Bool {
        (key == "value" && (tool == "set_field" || tool == "fill"))
            || (key == "text" && tool == "type_text")
    }

    private static func isSecretKey(_ key: String) -> Bool {
        let normalised = key.lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        return [
            "password", "passwd", "pwd", "secret", "token", "api_key", "apikey",
            "authorization", "cookie", "set_cookie", "access_token", "refresh_token",
            "client_secret", "private_key",
        ].contains(normalised)
    }

    private struct Rule {
        var regex: NSRegularExpression
        var template: String
    }

    /// Order matters: the structural patterns run before the generic key/value one, so a private
    /// key block is replaced whole rather than having its header redacted and its body kept.
    private static let rules: [Rule] = {
        let definitions: [(String, String, NSRegularExpression.Options)] = [
            // PEM private keys, including the whole body.
            (#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#,
             "[redacted private key]", [.caseInsensitive]),
            // Userinfo in a URL. The host stays so the journal still names where the call went.
            (#"\b([a-z][a-z0-9+.\-]*://)[^/\s:@]+:[^/\s@]+@"#,
             "$1[redacted]@", [.caseInsensitive]),
            // Bearer credentials.
            (#"\bBearer\s+[A-Za-z0-9._~+/=\-]{8,}"#, "Bearer [redacted]", [.caseInsensitive]),
            // JWTs.
            (#"\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}"#,
             "[redacted jwt]", []),
            // Provider-shaped keys. Deliberately conservative: a false positive costs a redaction,
            // and a false negative costs a credential.
            (#"\b(?:sk|pk|rk)[-_][A-Za-z0-9]{16,}\b"#, "[redacted key]", []),
            (#"\bgh[pousr]_[A-Za-z0-9]{20,}\b"#, "[redacted token]", []),
            (#"\bAKIA[0-9A-Z]{16}\b"#, "[redacted key]", []),
            (#"\bxox[abprs]-[A-Za-z0-9\-]{10,}\b"#, "[redacted token]", []),
            // The generic `name=value` / `name: value` form for the usual secret names.
            (#"\b(api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret|secret|password|passwd|pwd|authorization|cookie|set-cookie)\b\s*[:=]\s*"?[^"\s,;&}]{3,}"#,
             "$1=[redacted]", [.caseInsensitive]),
        ]
        return definitions.compactMap { pattern, template, options in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
                return nil
            }
            return Rule(regex: regex, template: template)
        }
    }()
}
