import EngineBridge
import Foundation

/// One report from an agent about the product itself: the MCP surface, the tooling, or the browser.
///
/// **There is deliberately nowhere to put page content.** No URL, no title, no selection, no DOM.
/// Feedback is about *the tooling*, not about what the person was reading, so a type with no field
/// for page data is a stronger guarantee than a rule asking callers not to attach it — the same
/// reasoning as `PolicyRequest` (`AGENT-SURFACE.md` §11.2). Whatever the agent writes in `message`
/// is `agentAuthored` and labelled as such on the wire and in the person's panel; it is never
/// harvested automatically.
public struct AgentFeedback: Identifiable, Sendable, Codable, Equatable {
    /// What the report is about. A closed vocabulary so the panel can group without parsing prose.
    public enum Area: String, Codable, Sendable, CaseIterable {
        case mcp
        case tooling
        case browser
        case docs
        case other
    }

    /// How much it hurt. `blocker` means the agent could not complete a task; `friction` means it
    /// got there but paid a cost; `suggestion` is an improvement, not a defect.
    public enum Severity: String, Codable, Sendable, CaseIterable {
        case blocker
        case friction
        case suggestion
    }

    public let id: UUID
    public var createdAt: Date
    /// Which agent session filed it. Useful for correlating with the audit log; not a person id.
    public var sessionID: String
    /// The profile the session was bound to, when known. Attribution only — feedback is product
    /// data, not a per-profile record, so the panel shows every entry.
    public var profileID: EngineProfileID?
    public var area: Area
    public var severity: Severity
    public var message: String
    /// The tool the report is about, when it is about one (`grep_page`, `send_feedback`, …).
    public var tool: String?
    /// An optional concrete proposal, kept separate from the observation.
    public var suggestion: String?
    /// The agent asked to include non-page context: this build's surface version and the OS. `nil`
    /// when it did not ask, or when the host had nothing honest to say.
    public var environment: String?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        sessionID: String,
        profileID: EngineProfileID? = nil,
        area: Area,
        severity: Severity,
        message: String,
        tool: String? = nil,
        suggestion: String? = nil,
        environment: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.sessionID = sessionID
        self.profileID = profileID
        self.area = area
        self.severity = severity
        self.message = message
        self.tool = tool
        self.suggestion = suggestion
        self.environment = environment
    }

    /// A one-line label for a list row.
    public var displaySummary: String {
        let firstLine = message.split(whereSeparator: \.isNewline).first.map(String.init) ?? message
        return firstLine.isEmpty ? "(empty)" : firstLine
    }

    /// The report as plain text, for the Copy button. Written out rather than `String(describing:)`
    /// so the thing a person pastes into an issue is the same every time.
    public var plainText: String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var lines = ["[\(severity.rawValue)] \(area.rawValue) — \(formatter.string(from: createdAt))"]
        if let tool { lines.append("tool: \(tool)") }
        lines.append(message)
        if let suggestion { lines.append("suggestion: \(suggestion)") }
        if let environment { lines.append("environment: \(environment)") }
        lines.append("session: \(sessionID)")
        return lines.joined(separator: "\n")
    }
}

/// The bounds the model enforces itself, independent of the wire schema.
///
/// The catalogue validates the same limits for a *caller*; this type validates them for the *store*.
/// Repeating them is deliberate defence in depth: a second entry point (a test, a future import, a
/// different transport) must not be able to write a 10 MB line because it skipped the schema.
public enum AgentFeedbackLimits {
    public static let maximumMessageCharacters = 4_000
    public static let maximumMessageBytes = 16_384
    public static let maximumSuggestionCharacters = 2_000
    public static let maximumSuggestionBytes = 8_192
    public static let maximumToolNameCharacters = 80
    public static let maximumStoredEntries = 500
}

public enum AgentFeedbackError: Error, Equatable, CustomStringConvertible {
    case emptyMessage
    case messageTooLong(characters: Int)
    case messageTooLarge(bytes: Int)
    case suggestionTooLong(characters: Int)
    case suggestionTooLarge(bytes: Int)
    case toolNameTooLong(characters: Int)

    public var description: String {
        switch self {
        case .emptyMessage:
            "Feedback needs a message."
        case .messageTooLong(let characters):
            "Feedback message is \(characters) characters; the limit is \(AgentFeedbackLimits.maximumMessageCharacters)."
        case .messageTooLarge(let bytes):
            "Feedback message is \(bytes) bytes; the limit is \(AgentFeedbackLimits.maximumMessageBytes)."
        case .suggestionTooLong(let characters):
            "Feedback suggestion is \(characters) characters; the limit is \(AgentFeedbackLimits.maximumSuggestionCharacters)."
        case .suggestionTooLarge(let bytes):
            "Feedback suggestion is \(bytes) bytes; the limit is \(AgentFeedbackLimits.maximumSuggestionBytes)."
        case .toolNameTooLong(let characters):
            "Tool name is \(characters) characters; the limit is \(AgentFeedbackLimits.maximumToolNameCharacters)."
        }
    }
}

/// A bounded, newest-first record of agent reports, persisted as JSON.
///
/// Local by design. Nothing is sent over the network: the file is product feedback the person can
/// read, copy or hand to the developers, and the tool says so in its own note. A future upload path
/// would be a separate, consented feature — not a side effect of this one.
public struct AgentFeedbackStore: Sendable {

    public struct Snapshot: Codable, Sendable {
        public var entries: [AgentFeedback]
        public init(entries: [AgentFeedback]) { self.entries = entries }
    }

    public let fileURL: URL
    public let limit: Int
    public private(set) var entries: [AgentFeedback]

    public init(fileURL: URL, limit: Int = AgentFeedbackLimits.maximumStoredEntries,
                entries: [AgentFeedback] = []) {
        self.fileURL = fileURL
        self.limit = limit
        self.entries = entries
    }

    /// Loads from disk, tolerating absence *and* corruption — the same rule as history and
    /// bookmarks: a malformed convenience file must not stop the browser from starting.
    public static func load(from fileURL: URL,
                            limit: Int = AgentFeedbackLimits.maximumStoredEntries) -> AgentFeedbackStore {
        guard let data = try? Data(contentsOf: fileURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data)
        else {
            return AgentFeedbackStore(fileURL: fileURL, limit: limit)
        }
        let sorted = snapshot.entries.sorted { $0.createdAt > $1.createdAt }
        return AgentFeedbackStore(fileURL: fileURL, limit: limit, entries: Array(sorted.prefix(limit)))
    }

    // MARK: Mutation

    /// Appends one validated entry. Throws rather than truncating: silently shortening an agent's
    /// report would leave the person reading a sentence that stops mid-thought.
    @discardableResult
    public mutating func append(
        sessionID: String,
        profileID: EngineProfileID? = nil,
        area: AgentFeedback.Area,
        severity: AgentFeedback.Severity,
        message: String,
        tool: String? = nil,
        suggestion: String? = nil,
        environment: String? = nil,
        at date: Date = Date()
    ) throws -> AgentFeedback {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else { throw AgentFeedbackError.emptyMessage }
        guard trimmedMessage.count <= AgentFeedbackLimits.maximumMessageCharacters else {
            throw AgentFeedbackError.messageTooLong(characters: trimmedMessage.count)
        }
        guard trimmedMessage.utf8.count <= AgentFeedbackLimits.maximumMessageBytes else {
            throw AgentFeedbackError.messageTooLarge(bytes: trimmedMessage.utf8.count)
        }

        let trimmedTool = tool?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedTool, !trimmedTool.isEmpty,
           trimmedTool.count > AgentFeedbackLimits.maximumToolNameCharacters {
            throw AgentFeedbackError.toolNameTooLong(characters: trimmedTool.count)
        }

        let trimmedSuggestion = suggestion?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedSuggestion, !trimmedSuggestion.isEmpty {
            guard trimmedSuggestion.count <= AgentFeedbackLimits.maximumSuggestionCharacters else {
                throw AgentFeedbackError.suggestionTooLong(characters: trimmedSuggestion.count)
            }
            guard trimmedSuggestion.utf8.count <= AgentFeedbackLimits.maximumSuggestionBytes else {
                throw AgentFeedbackError.suggestionTooLarge(bytes: trimmedSuggestion.utf8.count)
            }
        }

        let entry = AgentFeedback(
            createdAt: date,
            sessionID: sessionID,
            profileID: profileID,
            area: area,
            severity: severity,
            message: trimmedMessage,
            tool: (trimmedTool?.isEmpty == false ? trimmedTool : nil),
            suggestion: (trimmedSuggestion?.isEmpty == false ? trimmedSuggestion : nil),
            environment: environment
        )
        entries.insert(entry, at: 0)
        if entries.count > limit {
            entries.removeLast(entries.count - limit)
        }
        return entry
    }

    @discardableResult
    public mutating func remove(id: UUID) -> Bool {
        let before = entries.count
        entries.removeAll { $0.id == id }
        return entries.count != before
    }

    public mutating func removeAll() {
        entries.removeAll()
    }

    // MARK: Querying

    public func recent(limit: Int = 50) -> [AgentFeedback] {
        Array(entries.prefix(limit))
    }

    public func recent(sessionID: String, limit: Int = 50) -> [AgentFeedback] {
        Array(entries.lazy.filter { $0.sessionID == sessionID }.prefix(limit))
    }

    /// Matches message, suggestion, tool and the two vocabularies. Newest-first ties, as everywhere
    /// else in the product: a search result should keep the recency the caller already sees.
    public func search(_ query: String, limit: Int = 50) -> [AgentFeedback] {
        let needle = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        guard !needle.isEmpty else { return recent(limit: limit) }
        let matches = entries.filter { entry in
            let haystacks = [
                entry.message, entry.suggestion ?? "", entry.tool ?? "",
                entry.area.rawValue, entry.severity.rawValue,
            ]
            return haystacks.contains {
                $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                    .contains(needle)
            }
        }
        return Array(matches.prefix(limit))
    }

    // MARK: Persistence

    public func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(Snapshot(entries: entries))
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw StoreError.writeFailed("\(error)")
        }
    }
}

/// The seam the agent surface calls to record feedback, so `AgentSurface` still depends only on the
/// state model and never on `Features` (`AGENT-SURFACE.md` §9).
@MainActor
public protocol AgentFeedbackRecording: AnyObject {
    @discardableResult
    func agentRecordFeedback(
        sessionID: String,
        profileID: EngineProfileID,
        area: AgentFeedback.Area,
        severity: AgentFeedback.Severity,
        message: String,
        tool: String?,
        suggestion: String?,
        environment: String?
    ) throws -> AgentFeedback
}
