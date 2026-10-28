import Foundation

/// The bounded source excerpts retained when a person keeps a cited reply. This is historical text,
/// not proof that the current page or the agent's interpretation is correct.
public struct WorkSourceEvidence: Codable, Sendable, Equatable {
    public let url: String
    public let quotes: [String]
    public let capturedAt: Date

    public init(url: String, quotes: [String], capturedAt: Date) {
        self.url = url
        self.quotes = quotes
        self.capturedAt = capturedAt
    }

    func validate() throws {
        guard !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, url.utf8.count <= 8_192,
              (1...5).contains(quotes.count), capturedAt.timeIntervalSince1970.isFinite,
              quotes.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 1_024 }),
              quotes.reduce(0, { $0 + $1.utf8.count }) <= 4_096 else { throw WorkItemError.invalidSourceEvidence }
    }
}

/// A durable agent claim and the person's review. Approval records a review; it does not execute a
/// page action or assert that an external change succeeded.
public struct WorkItem: Identifiable, Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable, CaseIterable {
        case running
        case readyForReview
        case approved
        case changesRequested
        case discarded
        case done

        public var displayName: String {
            switch self {
            case .running: "Running"
            case .readyForReview: "Ready for review"
            case .approved: "Approved"
            case .changesRequested: "Changes requested"
            case .discarded: "Discarded"
            case .done: "Done"
            }
        }
    }

    public let id: String
    public let authorSessionID: String
    public private(set) var title: String
    public private(set) var summary: String
    public private(set) var tabIDs: [SidebarItemID]
    public private(set) var state: State
    public private(set) var reviewComment: String?
    public private(set) var revision: Int
    // Optional for older workspace records. Verdict revisions still protect review races, while
    // this version changes only when the agent submits a claim, even with identical text.
    private var submittedRevision: Int?
    public var claimRevision: Int { submittedRevision ?? revision }
    public private(set) var isPrivate: Bool
    public private(set) var sourceEvidence: WorkSourceEvidence?
    public let createdAt: Date
    public private(set) var updatedAt: Date

    public init(id: String = "w_" + UUID().uuidString.lowercased(), authorSessionID: String,
                title: String, summary: String = "", tabIDs: [SidebarItemID] = [],
                state: State = .running, isPrivate: Bool = false,
                sourceEvidence: WorkSourceEvidence? = nil, at date: Date = Date()) {
        self.id = id
        self.authorSessionID = authorSessionID
        self.title = title
        self.summary = summary
        self.tabIDs = tabIDs
        self.state = state
        self.reviewComment = nil
        self.revision = 0
        self.submittedRevision = 0
        self.isPrivate = isPrivate
        self.sourceEvidence = sourceEvidence
        self.createdAt = date
        self.updatedAt = date
    }

    public mutating func submit(title: String, summary: String, tabIDs: [SidebarItemID],
                                isPrivate: Bool = false, sourceEvidence: WorkSourceEvidence? = nil,
                                at date: Date = Date()) throws {
        guard state == .running || state == .changesRequested else { throw WorkItemError.reviewLocked }
        try Self.validate(title: title, summary: summary, tabIDs: tabIDs, sourceEvidence: sourceEvidence)
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.summary = summary
        self.tabIDs = Self.unique(tabIDs)
        self.isPrivate = self.isPrivate || isPrivate
        // A new answer needs its own source attachment; omitted evidence must not leave old quotes.
        self.sourceEvidence = sourceEvidence
        state = .readyForReview
        reviewComment = nil
        revision += 1
        submittedRevision = revision
        updatedAt = date
    }

    public mutating func review(_ decision: WorkReviewDecision, comment: String = "",
                                expectedRevision: Int? = nil, at date: Date = Date()) throws {
        if let expectedRevision, expectedRevision != revision { throw WorkItemError.staleRevision }
        guard comment.utf8.count <= 8_192 else { throw WorkItemError.invalidComment }
        let currentClaimRevision = claimRevision
        switch decision {
        case .approve:
            guard state == .readyForReview else { throw WorkItemError.notReady }
            state = .approved
        case .requestChanges:
            guard state == .readyForReview else { throw WorkItemError.notReady }
            state = .changesRequested
        case .discard:
            guard state == .readyForReview || state == .running || state == .changesRequested
            else { throw WorkItemError.notReady }
            state = .discarded
        case .markDone:
            guard state == .approved else { throw WorkItemError.notReady }
            state = .done
        }
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        reviewComment = trimmed.isEmpty ? nil : trimmed
        submittedRevision = currentClaimRevision
        revision += 1
        updatedAt = date
    }

    /// Review comments, verdicts and timestamps do not change the claim an observation describes.
    /// Compare fields as well as version so an untrusted/stale value cannot substitute references.
    public func hasSameClaim(as other: WorkItem) -> Bool {
        id == other.id && authorSessionID == other.authorSessionID && claimRevision == other.claimRevision
            && title == other.title && summary == other.summary && tabIDs == other.tabIDs
            && isPrivate == other.isPrivate && sourceEvidence == other.sourceEvidence && createdAt == other.createdAt
    }

    static func validate(title: String, summary: String, tabIDs: [SidebarItemID],
                         sourceEvidence: WorkSourceEvidence? = nil) throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 200, trimmed.utf8.count <= 4_096 else { throw WorkItemError.invalidTitle }
        guard summary.utf8.count <= 32_768 else { throw WorkItemError.invalidSummary }
        guard tabIDs.count <= 50 else { throw WorkItemError.tooManyTabs }
        try sourceEvidence?.validate()
    }

    private static func unique(_ ids: [SidebarItemID]) -> [SidebarItemID] {
        var seen = Set<SidebarItemID>()
        return ids.filter { seen.insert($0).inserted }
    }
}

public enum WorkReviewDecision: Sendable, Equatable {
    case approve
    case requestChanges
    case discard
    case markDone
}

public enum WorkItemError: Error, Sendable, Equatable, CustomStringConvertible {
    case noSuchWork
    case foreignSession
    case reviewLocked
    case notReady
    case staleRevision
    case invalidTitle
    case invalidSummary
    case invalidComment
    case tooManyTabs
    case tooManyItems
    case invalidSourceEvidence

    public var description: String {
        switch self {
        case .noSuchWork: "No work item has that id."
        case .foreignSession: "This work belongs to another agent session."
        case .reviewLocked: "Submitted work is locked. The person must request changes before the agent can replace it."
        case .notReady: "This review action is not available in the work item's current state."
        case .staleRevision: "The work changed after this review opened. Open the current result before deciding."
        case .invalidTitle: "A work title must contain between 1 and 200 characters and at most 4096 UTF-8 bytes."
        case .invalidSummary: "A work summary may contain at most 32768 UTF-8 bytes."
        case .invalidComment: "A review comment may contain at most 8192 UTF-8 bytes."
        case .tooManyTabs: "A work item may reference at most 50 tabs."
        case .tooManyItems: "The work inbox is full. Remove old work before submitting another item."
        case .invalidSourceEvidence: "Saved source evidence needs a page address and 1–5 nonempty quotes within the source size limits."
        }
    }
}

@MainActor
public protocol AgentWorkManaging: AnyObject {
    func agentListWork(sessionID: String) -> [WorkItem]
    @discardableResult
    func agentSubmitWork(sessionID: String, id: String?, title: String,
                         summary: String, tabIDs: [SidebarItemID]) throws -> WorkItem
}

extension Workspace {
    /// Agent access remains session-scoped even though the person can review every retained result.
    public func work(for sessionID: String) -> [WorkItem] {
        workItems.filter { $0.authorSessionID == sessionID }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    public mutating func submitWork(sessionID: String, id: String? = nil, title: String,
                                    summary: String, tabIDs: [SidebarItemID] = [],
                                    isPrivate: Bool = false, sourceEvidence: WorkSourceEvidence? = nil,
                                    at date: Date = Date()) throws -> WorkItem {
        try WorkItem.validate(title: title, summary: summary, tabIDs: tabIDs, sourceEvidence: sourceEvidence)
        let containsPrivateTab = tabIDs.contains { id in
            guard let space = spaceContaining(item: id), let profile = profile(space.profileID) else { return false }
            return profile.isIncognito && !profile.isAgentProfile
        }
        let privateResult = isPrivate || containsPrivateTab
        if let id {
            guard let index = workItems.firstIndex(where: { $0.id == id }) else { throw WorkItemError.noSuchWork }
            guard workItems[index].authorSessionID == sessionID else { throw WorkItemError.foreignSession }
            try workItems[index].submit(title: title, summary: summary, tabIDs: tabIDs,
                                        isPrivate: privateResult, sourceEvidence: sourceEvidence, at: date)
            return workItems[index]
        }
        guard workItems.count < 500 else { throw WorkItemError.tooManyItems }
        var item = WorkItem(authorSessionID: sessionID, title: title, isPrivate: privateResult, at: date)
        try item.submit(title: title, summary: summary, tabIDs: tabIDs,
                        isPrivate: privateResult, sourceEvidence: sourceEvidence, at: date)
        workItems.append(item)
        return item
    }

    @discardableResult
    public mutating func reviewWork(id: String, decision: WorkReviewDecision, comment: String = "",
                                    expectedRevision: Int? = nil, at date: Date = Date()) throws -> WorkItem {
        guard let index = workItems.firstIndex(where: { $0.id == id }) else { throw WorkItemError.noSuchWork }
        try workItems[index].review(decision, comment: comment, expectedRevision: expectedRevision, at: date)
        return workItems[index]
    }

    /// A person can clear finished records without evicting work that is waiting for review.
    public mutating func removeWork(id: String) throws {
        guard let index = workItems.firstIndex(where: { $0.id == id }) else { throw WorkItemError.noSuchWork }
        guard workItems[index].state == .done || workItems[index].state == .discarded
        else { throw WorkItemError.notReady }
        workItems.remove(at: index)
    }
}
