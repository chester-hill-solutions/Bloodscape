import BaseKit
import CryptoKit
import Foundation

enum WorkPageError: Error, Equatable, CustomStringConvertible {
    case invalidCursor, invalidResults, itemTooLarge
    var description: String {
        switch self {
        case .invalidCursor: "This work cursor is invalid for this session. Start list_work again without a cursor."
        case .invalidResults: "The work handler returned invalid or foreign work."
        case .itemTooLarge: "This work item exceeds the response wire budget. Use a smaller request ID or shorten the work."
        }
    }
}

/// A signed membership snapshot avoids offsets into mutable updatedAt ordering. Each page reads the
/// latest version of those same items; deletions disappear and new submissions need a fresh listing.
struct WorkPages: Sendable {
    static let maximumResponseBytes = 1024 * 1024
    static let maximumCursorBytes = 32_768
    static let defaultLimit = 20
    static let maximumLimit = 50
    private let keyData = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }

    private struct Cursor: Codable {
        var version = 1
        var scope: String
        var remainingIDs: [String]
    }
    private struct Page: Encodable {
        var items: [WorkItem]
        var count: Int
        var next_cursor: String?
        var has_more: Bool
    }

    func result(work: [WorkItem], sessionID: String, limit: Int, cursor: String?) throws -> ToolResult {
        guard (1...Self.maximumLimit).contains(limit), work.count <= 500,
              work.allSatisfy({ $0.authorSessionID == sessionID }),
              Set(work.map(\.id)).count == work.count else { throw WorkPageError.invalidResults }
        let byID = Dictionary(uniqueKeysWithValues: work.map { ($0.id, $0) })
        let snapshot: [String]
        if let cursor { snapshot = try decode(cursor, sessionID: sessionID).remainingIDs }
        else {
            snapshot = work.sorted {
                $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt
            }.map(\.id)
        }
        let remaining = snapshot.filter { byID[$0] != nil }
        var accepted: ToolResult?
        for count in 0...min(limit, remaining.count) {
            let items = remaining.prefix(count).compactMap { byID[$0] }
            let tail = Array(remaining.dropFirst(count))
            let next = tail.isEmpty ? nil : try encode(Cursor(scope: scope(sessionID), remainingIDs: tail))
            let payload = Page(items: items, count: items.count, next_cursor: next, has_more: next != nil)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let result = ToolResult(tool: "list_work",
                provenance: items.contains { $0.sourceEvidence != nil } ? .pageContent : .agentAuthored,
                data: String(decoding: try encoder.encode(payload), as: UTF8.self),
                note: "Work summaries are agent claims; attached source evidence is captured page content. This page contains only this session's work. Follow next_cursor for the remaining snapshot; updates keep their position, deleted items are skipped, and new work needs a fresh listing. Pages include at most the requested limit and fit a 1 MiB nested response budget.")
            if try MCPToolWire.byteCount(result) > Self.maximumResponseBytes { break }
            if count > 0 || remaining.isEmpty { accepted = result }
        }
        guard let accepted else { throw WorkPageError.itemTooLarge }
        return accepted
    }

    private func scope(_ sessionID: String) -> String {
        AuditEntry.digest(tool: "work_cursor_scope", arguments: ["session_id": sessionID])
    }

    private func encode(_ cursor: Cursor) throws -> String {
        let data = try JSONEncoder().encode(cursor)
        let signature = Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: keyData)))
        let token = "wc_" + data.base64EncodedString() + "." + signature.base64EncodedString()
        guard token.utf8.count <= Self.maximumCursorBytes else { throw WorkPageError.invalidResults }
        return token
    }

    private func decode(_ token: String, sessionID: String) throws -> Cursor {
        guard token.utf8.count <= Self.maximumCursorBytes, token.hasPrefix("wc_") else { throw WorkPageError.invalidCursor }
        let parts = token.dropFirst(3).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let data = Data(base64Encoded: String(parts[0])),
              let signature = Data(base64Encoded: String(parts[1])),
              HMAC<SHA256>.isValidAuthenticationCode(signature, authenticating: data, using: SymmetricKey(data: keyData)),
              let cursor = try? JSONDecoder().decode(Cursor.self, from: data), cursor.version == 1,
              cursor.scope == scope(sessionID), cursor.remainingIDs.count <= 500,
              Set(cursor.remainingIDs).count == cursor.remainingIDs.count else { throw WorkPageError.invalidCursor }
        return cursor
    }
}
