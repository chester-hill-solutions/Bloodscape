import EngineBridge
import Foundation

/// The words and classification an error page shows — extracted from the view so the copy is a
/// thing a test can assert, not a string buried in a body.
///
/// The rules are deliberately modest: a person gets a readable sentence, the address they asked
/// for, and the engine's numeric code only as a secondary line. Nothing page-authored is rendered
/// (that would let a failed page choose our chrome's copy), and the code is never the headline.
public enum LoadFailureCopy {
    /// The plain-language sentence at the top of the page.
    public static func headline(for failure: EngineLoadFailure) -> String {
        let message = failure.message.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? "This page could not be loaded" : message
    }

    /// The small, secondary line. A numeric engine code when there is one; otherwise the first
    /// word-ish token of the engine's message; otherwise a neutral label. Never empty.
    public static func codeLabel(for failure: EngineLoadFailure) -> String {
        if failure.code != 0 { return "Error \(failure.code)" }
        let first = failure.message
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .first
            .map(String.init)
        return (first?.isEmpty == false ? first : nil) ?? "Load failed"
    }

    /// Whether the error is about *reaching* a host (and therefore worth a connection hint), rather
    /// than a page-level refusal or a malformed address.
    public static func isConnectionFailure(_ failure: EngineLoadFailure) -> Bool {
        let text = failure.message.lowercased()
        return text.contains("internet")
            || text.contains("offline")
            || text.contains("connection")
            || text.contains("network")
            || text.contains("resolve")
            || text.contains("timed out")
    }
}
