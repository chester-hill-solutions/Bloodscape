import Foundation

/// CaMeL-lite value provenance (§12, `AGENT-SURFACE.md`): which strings a session
/// has read from page content, so a policy can ask whether a tool argument is
/// page-derived. Server-side observation — the model is never asked to declare
/// it, because a rewriting model defeats tagging (.plan/agent-landscape.md §2).
///
/// Extracts every JSON string scalar from a `pageContent` result's `data`,
/// bounded in count and size. Values are kept per session in memory only
/// (never written to audit/journal, never persisted), capped and cleared
/// when the session ends.
public enum PageValueExtractor: Sendable {
    static let maxValues = 50
    static let maxBytesPerValue = 2048

    /// All string scalars in the JSON payload, as a set. Empty for non-JSON.
    public static func values(in dataJSON: String) -> Set<String> {
        guard let data = dataJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }
        var found: [String] = []
        func walk(_ node: Any) {
            switch node {
            case let string as String:
                let bytes = string.utf8.count
                if bytes >= 4, bytes <= maxBytesPerValue, found.count < maxValues {
                    found.append(string)
                }
            case let array as [Any]:
                array.forEach(walk)
            case let dict as [String: Any]:
                dict.values.forEach(walk)
            default:
                break
            }
        }
        walk(root)
        return Set(found)
    }
}
