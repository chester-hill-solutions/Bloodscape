import Foundation

/// A searchable destination supplied by the current profile. Search never opens a destination.
public struct BrowserQuickSearchEntry: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        case tab
        case history
        case bookmark

        /// The glyph both the omnibox and the palette draw for this kind.
        public var symbol: String {
            switch self {
            case .tab: "rectangle.on.rectangle"
            case .history: "clock"
            case .bookmark: "book"
            }
        }

        /// The one-word tag shown at the end of a row.
        public var label: String {
            switch self {
            case .tab: "Tab"
            case .history: "History"
            case .bookmark: "Bookmark"
            }
        }

        /// The spoken hint, which differs from the tag because it is a verb.
        public var accessibilityHint: String {
            switch self {
            case .tab: "Switch to this tab"
            case .history: "Open this history page"
            case .bookmark: "Open this bookmark"
            }
        }
    }

    public var id: String
    public var title: String
    public var url: URL
    public var detail: String
    public var kind: Kind
    public var itemID: SidebarItemID?

    public init(id: String, title: String, url: URL, detail: String, kind: Kind, itemID: SidebarItemID? = nil) {
        self.id = id
        self.title = title
        self.url = url
        self.detail = detail
        self.kind = kind
        self.itemID = itemID
    }
}

/// Deterministic matching over already-authorized tab/history entries, preserving input recency ties.
public enum BrowserQuickSearch {
    public static let maximumResults = 30

    public static func search(_ query: String, entries: [BrowserQuickSearchEntry], limit: Int = maximumResults) -> [BrowserQuickSearchEntry] {
        let limit = min(max(0, limit), maximumResults)
        guard limit > 0 else { return [] }
        let terms = normalize(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return Array(entries.prefix(limit)) }
        let phrase = terms.joined(separator: " ")
        return entries.enumerated().compactMap { index, entry -> (Int, BrowserQuickSearchEntry, Rank)? in
            let fields = [entry.title, entry.url.absoluteString.removingPercentEncoding ?? entry.url.absoluteString, entry.detail]
                .map(normalize)
            guard let rank = rank(fields, phrase: phrase, terms: terms) else { return nil }
            return (index, entry, rank)
        }
        .sorted { left, right in left.2 == right.2 ? left.0 < right.0 : left.2 < right.2 }
        .prefix(limit).map(\.1)
    }

    /// Arrow movement wraps within the bounded result list; no result yields no selectable index.
    public static func selectedIndex(afterMoving delta: Int, from current: Int?, resultCount: Int) -> Int? {
        let count = min(max(0, resultCount), maximumResults)
        guard count > 0 else { return nil }
        let base = min(max(0, current ?? 0), count - 1)
        return (base + delta % count + count) % count
    }

    private struct Rank: Equatable, Comparable {
        var tier: Int
        var quality: Int
        var field: Int
        var gaps: Int

        static func < (left: Self, right: Self) -> Bool {
            if left.tier != right.tier { return left.tier < right.tier }
            if left.quality != right.quality { return left.quality < right.quality }
            if left.field != right.field { return left.field < right.field }
            return left.gaps < right.gaps
        }
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func literalQuality(_ field: String, term: String) -> Int? {
        if field == term { return 0 }
        if field.hasPrefix(term) { return 1 }
        if field.contains(term) { return 2 }
        return nil
    }

    private static func rank(_ fields: [String], phrase: String, terms: [String]) -> Rank? {
        // A whole exact phrase, prefix or substring outranks distributed terms and fuzzy matches.
        if let whole = fields.enumerated().compactMap({ index, field -> Rank? in
            guard let quality = literalQuality(field, term: phrase) else { return nil }
            return Rank(tier: quality, quality: 0, field: index, gaps: 0)
        }).min() { return whole }

        var quality = 0, fieldCost = 0, gaps = 0, usedSubsequence = false
        for term in terms {
            let best = fields.enumerated().compactMap { index, field -> Rank? in
                if let literal = literalQuality(field, term: term) {
                    return Rank(tier: literal, quality: 0, field: index, gaps: 0)
                }
                guard let skipped = subsequenceGaps(term, in: field) else { return nil }
                return Rank(tier: 3, quality: 0, field: index, gaps: skipped)
            }.min()
            guard let best else { return nil }
            usedSubsequence = usedSubsequence || best.tier == 3
            quality += best.tier
            fieldCost += best.field
            gaps += best.gaps
        }
        return Rank(tier: usedSubsequence ? 4 : 3, quality: quality, field: fieldCost, gaps: gaps)
    }

    private static func subsequenceGaps(_ term: String, in field: String) -> Int? {
        let needle = Array(term)
        guard !needle.isEmpty else { return 0 }
        var matched = 0, first: Int?, last = 0
        for (index, character) in field.enumerated() where character == needle[matched] {
            if first == nil { first = index }
            last = index
            matched += 1
            if matched == needle.count { return last - (first ?? last) + 1 - needle.count }
        }
        return nil
    }
}
