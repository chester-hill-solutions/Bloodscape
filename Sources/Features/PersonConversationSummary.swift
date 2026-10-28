import Foundation

/// A projection of a live or restored conversation's captured source, request state and draft.
public struct PersonConversationSummary: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let sourceURL: String
    public let isPrivate: Bool
    public let pendingCount: Int
    public let unreadCount: Int
    public let hasDraft: Bool
    public let updatedAt: Date
}
