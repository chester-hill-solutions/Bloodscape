import Foundation

/// The actions a text selection can offer, and the two decisions they need.
///
/// Pure and testable, because both decisions are the kind that quietly differ between two surfaces if
/// written twice: *is this selection an address?* and *what is the search URL for it?* There is
/// deliberately no summarise / translate / ask action — no model ships with this browser, so the
/// selection bar is only ever copy, search, and open.
public enum SelectionAction {

    /// The address a selection names, when it names one.
    ///
    /// Only `http`/`https` qualify. A selection that is a sentence, a file path, or a `javascript:`
    /// URL is not something a person asked to open, and guessing a scheme would act on something they
    /// did not choose — a browser that turns any selection into a navigation is worse than one that
    /// offers nothing.
    public static func url(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else { return nil }
        guard scheme == "http" || scheme == "https" else { return nil }
        guard !(url.host() ?? "").isEmpty else { return nil }
        return url
    }

    /// The search URL for a selection in the given engine, or `nil` for one that is only whitespace.
    ///
    /// The query is whitespace-collapsed first, so a selection spanning three lines searches for the
    /// words rather than for the newlines — which is what a person means by selecting a paragraph.
    public static func searchURL(for text: String, engine: BrowserSettings.SearchEngine) -> URL? {
        let query = text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !query.isEmpty else { return nil }
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        return URL(string: engine.searchTemplate.replacingOccurrences(of: "%s", with: encoded))
    }
}
