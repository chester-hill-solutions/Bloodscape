import Foundation

/// Turns the text a tool returned into something a person can read.
///
/// Every tool answers with a `ToolResult` envelope: `{tool, provenance, data, note?, call_id?,
/// outcome?, change?}`, where `data` is itself JSON text. Printing the envelope would make every
/// command look like a protocol dump, so the CLI shows the payload and puts the note on stderr —
/// where it does not pollute a pipe — and falls back to the raw text when the shape is not what we
/// expect. The fallback is deliberate: a CLI that prints nothing when the envelope changes is worse
/// than one that prints something ugly. The three top-level fields a page-acting call adds are
/// surfaced by ``summary(from:)`` rather than the payload, because they are facts *about* the call,
/// not the page's answer.
public enum ToolOutput {

    /// The payload, pretty-printed. Raw text when there is no envelope or it cannot be parsed.
    public static func payload(from text: String) -> String {
        guard let object = jsonObject(text),
              let payload = object["data"] as? String
        else { return text }
        return pretty(payload)
    }

    /// The non-normative note, when the envelope carries one. Never page text: the server promises
    /// that, and this only reads the field.
    public static func note(from text: String) -> String? {
        guard let object = jsonObject(text),
              let note = object["note"] as? String,
              !note.isEmpty
        else { return nil }
        return note
    }

    /// The provenance, when present. Useful in `--json`-less output for a caller deciding how much
    /// to trust what it just read.
    public static func provenance(from text: String) -> String? {
        guard let object = jsonObject(text),
              let provenance = object["provenance"] as? String
        else { return nil }
        return provenance
    }

    /// The one-line summary of a page-acting call's envelope: `call_id`, the `verified` level, the
    /// change counts, and how long the result waited for the page to settle.
    ///
    /// DEC-18 put `call_id`/`outcome`/`change` at the **top level** of the envelope, where
    /// ``payload(from:)`` — which unwraps `data` and nothing else — cannot see them. The fields
    /// exist for agents; a person running `crab exec` still has to be able to read them, or the
    /// envelope is invisible outside `--json`. One line, ours only (ids, levels and counts — never
    /// page text), so it is safe on any channel; the CLI prints it to stderr beside the note.
    ///
    /// `nil` for anything that is not a page-acting result — a read carries no outcome, and a
    /// non-envelope text is not ours to summarise.
    public static func summary(from text: String) -> String? {
        guard let object = jsonObject(text),
              let outcome = object["outcome"] as? [String: Any]
        else { return nil }

        var parts: [String] = []
        if let callID = object["call_id"] as? String, !callID.isEmpty {
            parts.append("call_id \(callID)")
        }
        if let verified = outcome["verified"] as? String {
            parts.append("verified \(verified)")
        }
        if let change = object["change"] as? [String: Any] {
            if let counts = change["counts"] as? [String: Any],
               let added = counts["added"] as? Int, let removed = counts["removed"] as? Int {
                parts.append("\(added) added, \(removed) removed")
            }
            if let settledMs = change["settled_ms"] as? Int {
                parts.append("settled \(settledMs) ms")
            }
            if change["truncated"] as? Bool == true {
                parts.append("truncated")
            }
        } else {
            parts.append("no change diff")
        }
        return parts.joined(separator: " · ")
    }

    public static func pretty(_ json: String) -> String {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.prettyPrinted, .withoutEscapingSlashes]
              )
        else { return json }
        return String(data: pretty, encoding: .utf8) ?? json
    }

    private static func jsonObject(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
