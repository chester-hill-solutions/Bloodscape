import Foundation

public struct EngineSelectOptionRequest: Sendable, Equatable {
    public enum Target: Sendable, Equatable { case selector(String), handle(String) }
    public enum Choice: Sendable, Equatable { case label(String), value(String) }
    public var target: Target
    public var choice: Choice
    public init(target: Target, choice: Choice) { self.target = target; self.choice = choice }
}

/// A fixed semantic select operation, not a claim that the website saved its value.
public struct EngineSelectOptionReport: Codable, Sendable, Equatable {
    public static let sentinel = "CRAB_SELECT_V1:"
    public enum Status: String, Codable, Sendable {
        case selected, noSuchElement, ambiguousElement, noSuchOption, ambiguousOption, refused
    }
    public var status: Status
    public var value: String?
    public var label: String?
    public var index: Int?
    public var count: Int?
    public var events: [String]
    public var verified: Bool
    public var reason: String?
    public var isTruncated: Bool?

    public init(status: Status, value: String? = nil, label: String? = nil, index: Int? = nil,
                count: Int? = nil, events: [String] = [], verified: Bool = false, reason: String? = nil, isTruncated: Bool? = nil) {
        self.status = status; self.value = value; self.label = label; self.index = index
        self.count = count; self.events = events; self.verified = verified; self.reason = reason
        self.isTruncated = isTruncated
    }
    enum CodingKeys: String, CodingKey { case status, value, label, index, count, events, verified, reason; case isTruncated = "is_truncated" }
}
