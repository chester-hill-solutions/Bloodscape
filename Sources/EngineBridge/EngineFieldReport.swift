import Foundation

/// What the page reported about one form field.
///
/// The page authors every value here — including the field's own value, which may be text the caller
/// wrote earlier but is now whatever the page kept. That is why the tool result built from this
/// carries `provenance: pageContent`.
///
/// The status is a **distinguishable fact**, not a boolean: a selector that matches nothing, one that
/// matches three elements, a password field, and a page that answered normally all need different
/// repairs. A caller that only knew "failed" would retry the wrong one forever.
public struct EngineFieldReport: Codable, Sendable, Equatable {
    /// Marks this report out of a page's ordinary console traffic. Distinct from every other sentinel
    /// and not a prefix of one.
    public static let sentinel = "CRAB_FIELD_V1:"

    public enum Status: String, Codable, Sendable {
        case ok
        case noSuchField
        case ambiguousField
        case refused
        case unsupported
    }

    public var status: Status
    /// How many elements the selector matched, when the status is `ambiguousField`.
    public var count: Int?
    public var selector: String
    public var tag: String?
    public var type: String?
    public var value: String?
    /// The field's whole length in UTF-8 bytes, before the caller's cap was applied.
    public var valueLength: Int?
    public var isTruncated: Bool?
    public var checked: Bool?
    /// Selected option values for a `<select>`, including a multi-select.
    public var selected: [String]?
    public var reason: String?

    public init(
        status: Status,
        count: Int? = nil,
        selector: String,
        tag: String? = nil,
        type: String? = nil,
        value: String? = nil,
        valueLength: Int? = nil,
        isTruncated: Bool? = nil,
        checked: Bool? = nil,
        selected: [String]? = nil,
        reason: String? = nil
    ) {
        self.status = status
        self.count = count
        self.selector = selector
        self.tag = tag
        self.type = type
        self.value = value
        self.valueLength = valueLength
        self.isTruncated = isTruncated
        self.checked = checked
        self.selected = selected
        self.reason = reason
    }

    enum CodingKeys: String, CodingKey {
        case status, count, selector, tag, type, value
        case valueLength = "value_length"
        case isTruncated = "is_truncated"
        case checked, selected, reason
    }

    public static func decode(_ frame: EngineConsoleReport) -> EngineFieldReport? {
        try? JSONDecoder().decode(EngineFieldReport.self, from: Data(frame.body.utf8))
    }
}

/// What the page reported after a write.
///
/// `verified` is the honest part: it says the field read back the value that was written, not that
/// the page's framework accepted it. A framework that rewrites the field on its own event handler
/// produces `verified: false`, and the caller must not claim the page took the value.
public struct EngineFieldWriteReport: Codable, Sendable, Equatable {
    public static let sentinel = "CRAB_FIELDWRITE_V1:"

    public enum Status: String, Codable, Sendable {
        case written
        case noSuchField
        case ambiguousField
        case refused
        case unsupported
    }

    public var status: Status
    public var count: Int?
    public var selector: String
    public var tag: String?
    public var type: String?
    public var valueLength: Int?
    /// The event types dispatched, in order. `["input", "change"]` for a normal form field.
    public var events: [String]
    public var verified: Bool
    public var reason: String?

    public init(
        status: Status,
        count: Int? = nil,
        selector: String,
        tag: String? = nil,
        type: String? = nil,
        valueLength: Int? = nil,
        events: [String] = [],
        verified: Bool = false,
        reason: String? = nil
    ) {
        self.status = status
        self.count = count
        self.selector = selector
        self.tag = tag
        self.type = type
        self.valueLength = valueLength
        self.events = events
        self.verified = verified
        self.reason = reason
    }

    enum CodingKeys: String, CodingKey {
        case status, count, selector, tag, type
        case valueLength = "value_length"
        case events, verified, reason
    }

    public static func decode(_ frame: EngineConsoleReport) -> EngineFieldWriteReport? {
        try? JSONDecoder().decode(EngineFieldWriteReport.self, from: Data(frame.body.utf8))
    }
}
