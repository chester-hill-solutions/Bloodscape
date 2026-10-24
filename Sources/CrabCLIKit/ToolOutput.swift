import Foundation

/// Turns the text a tool returned into something a person can read.
///
/// Every read tool answers with a `ToolResult` envelope: `{tool, provenance, data, note?}`, where
/// `data` is itself JSON text. Printing the envelope would make every command look like a protocol
/// dump, so the CLI shows the payload and puts the note on stderr — where it does not pollute a
/// pipe — and falls back to the raw text when the shape is not what we expect. The fallback is
/// deliberate: a CLI that prints nothing when the envelope changes is worse than one that prints
/// something ugly.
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
