import Foundation

/// A value spelled `@file:<path>`: the value is the content of that file, read at the edge.
///
/// Why this exists (FIELD-NOTES-13 §3): a terminal's line discipline caps one line at roughly
/// 4 kB, and a longer command arrives cut short **silently** — the tool then answers confidently
/// about a value that was never delivered, which is the worst class of failure this surface has.
/// A file reference keeps the line short while the value stays whole. It is also the only way to
/// give a value a newline: the repl is line-oriented, so a line cannot carry one and the
/// tokenizer never manufactures one.
///
/// The rules, all deliberate:
///
/// - Recognised only in the **value** position of `key=value`, after tokenizing — never as a tool
///   name and never as a bare token. `@file:./notes.txt` on its own is not a command.
/// - The prefix must start the value, and quoting changes nothing: `value=@file:./m.json` and
///   `value="@file:./m.json"` read the same file. Quote the whole argument when the path contains
///   spaces (`"value=@file:./my model.json"`).
/// - The file's content becomes the value **with exactly one trailing line ending removed**
///   (`\n` or `\r\n`): an editor writes that newline as file structure, not as content, and a
///   value that invisibly ends in a newline is the kind of surprise this surface refuses. A file
///   ending in `text\n\n` yields `text\n`, so a value that genuinely ends in a newline is still
///   writable; a file with no trailing line ending is taken verbatim.
/// - File content is never re-scanned for the prefix: one level of reference, always. A file
///   whose content starts with `@file:` produces a value that starts with `@file:`.
/// - A missing path, an unreadable file, an empty file and a non-UTF-8 file are four distinct
///   errors naming the argument — never a silent empty value. FIELD-NOTES-13 §3's rule: a
///   truncation is said aloud, not guessed at.
public enum FileValue {

    /// The spelling that marks a value as a file reference.
    public static let prefix = "@file:"

    /// Whether a parsed value is a file reference. The prefix must start the value.
    public static func isReference(_ value: String) -> Bool {
        value.hasPrefix(prefix)
    }

    /// Replaces every `@file:` value with the content of its file.
    ///
    /// Called by the executable after ``CLIArguments/parsePairs(_:)``, so tokenizing and pair
    /// parsing stay pure and the read happens once, at the edge, where a failure can name the
    /// argument and stop before a call is made with half a value. Keys are visited in sorted
    /// order so two broken references always report the same one: dictionary order is arbitrary,
    /// and a diagnostic that changes between runs cannot be trusted. A dictionary with no
    /// references is returned unchanged.
    public static func resolve(
        _ arguments: [String: String]
    ) -> Result<[String: String], CLIArgumentError> {
        var resolved = arguments
        for (key, value) in arguments.sorted(by: { $0.key < $1.key }) {
            guard isReference(value) else { continue }
            let path = String(value.dropFirst(prefix.count))

            guard !path.isEmpty else { return .failure(.fileMissing(key: key, path: path)) }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                return .failure(.fileMissing(key: key, path: path))
            }
            guard !isDirectory.boolValue else { return .failure(.fileUnreadable(key: key, path: path)) }
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
                return .failure(.fileUnreadable(key: key, path: path))
            }
            guard !data.isEmpty else { return .failure(.fileEmpty(key: key, path: path)) }
            guard let text = String(data: data, encoding: .utf8) else {
                return .failure(.fileNotText(key: key, path: path))
            }
            resolved[key] = withoutOneTrailingLineEnding(text)
        }
        return .success(resolved)
    }

    /// Removes exactly one trailing line ending — `\n` or `\r\n` — and nothing else. A lone `\r`
    /// is content, not a line ending.
    ///
    /// Both branches drop exactly one **Character**: Swift presents `\r\n` as a single grapheme
    /// cluster, so it is neither equal to `"\\n"` as a suffix nor removed by `dropLast(2)`.
    /// `dropLast(2)` looks obviously right for the CRLF spelling and is not — it removes the
    /// cluster *and* the character before it, which a test caught as `text\r\n` → `tex`.
    static func withoutOneTrailingLineEnding(_ text: String) -> String {
        if text.hasSuffix("\r\n") { return String(text.dropLast()) }
        if text.hasSuffix("\n") { return String(text.dropLast()) }
        return text
    }
}
