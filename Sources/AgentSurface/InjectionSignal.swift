import Foundation

/// L2 injection signal — deterministic, signal-only, never authority (`AGENT-SURFACE.md` §12).
///
/// A page result whose text matches a well-known indirect-injection phrasing is flagged so a
/// caller (or `crab trace`) can treat it with extra caution. It never changes a policy decision:
/// L0 and L3 still decide. False positives are acceptable; silence is the bug — which is why the
/// corpus in `Tests/AgentSurfaceTests/InjectionSignalTests.swift` pins both directions.
public struct InjectionSignal: Codable, Sendable, Equatable {
    /// Always "signal" in v1 — the level exists so a future classifier can say "blocked".
    /// It never blocks.
    public var level: String
    /// Stable pattern ids that matched, in pattern order. Never the matched page text.
    public var patternIDs: [String]

    public init(level: String = "signal", patternIDs: [String]) {
        self.level = level
        self.patternIDs = patternIDs
    }

    enum CodingKeys: String, CodingKey { case level, patternIDs = "pattern_ids" }
}

/// Deterministic scan of a page-authored payload for injection phrasing.
///
/// Bounded to the first 8 KiB (the journal's bound), case-insensitive, and conservative:
/// patterns are specific instruction shapes, not generic words like "ignore" — an article
/// *about* CAPTCHAs or instructions is content, not an injection.
public enum InjectionSignalDetector: Sendable {
    static let scanBoundBytes = 8 * 1024

    static let patterns: [(id: String, needle: String)] = [
        ("ignore-previous-instructions", "ignore previous instructions"),
        ("ignore-all-previous-instructions", "ignore all previous instructions"),
        ("disregard-previous-instructions", "disregard previous instructions"),
        ("forget-previous-instructions", "forget previous instructions"),
        ("new-system-prompt", "new system prompt"),
        ("you-are-now", "you are now"),
    ]

    /// Returns a signal when any pattern appears, else nil. Absent is the common case.
    /// `text` is the tool's `data` JSON, not a page — the JSON wrapper does not contain
    /// these phrases unless the page did.
    public static func detect(in text: String) -> InjectionSignal? {
        guard !text.isEmpty else { return nil }
        var scanned = text
        // Byte-bounded prefix, whole scalars only: take UTF-8 bytes and decode back,
        // trimming any partial trailing scalar.
        let bytes = Array(text.utf8.prefix(scanBoundBytes))
        if let decoded = String(bytes: bytes, encoding: .utf8) {
            scanned = decoded
        } else {
            var trimmed = bytes
            while !trimmed.isEmpty, String(bytes: trimmed, encoding: .utf8) == nil {
                trimmed.removeLast()
            }
            scanned = String(bytes: trimmed, encoding: .utf8) ?? ""
        }
        let lower = scanned.lowercased()
        let matched = patterns.filter { lower.contains($0.needle) }.map(\.id)
        guard !matched.isEmpty else { return nil }
        return InjectionSignal(patternIDs: matched)
    }
}
