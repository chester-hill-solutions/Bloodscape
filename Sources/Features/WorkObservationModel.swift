import BaseKit
import EngineBridge
import Foundation
import Observation

/// Page-reported text captured by a person action. This is not an agent assertion or a server receipt.
public struct WorkPageObservation: Identifiable, Sendable, Equatable {
    public enum State: Sendable, Equatable { case captured, privatePage, unavailable, pageChanged }
    public enum Match: Sendable, Equatable { case notRequested, found, notFound, unknown }
    public let id: SidebarItemID
    public var title: String
    public var url: String?
    public var capturedAt: Date?
    public var text: String
    public var isTruncated: Bool
    public var state: State
    public var match: Match
}

/// Deliberately not Codable: these captures and the person's phrase never leave this browser session.
public struct WorkObservationPresentation: Sendable, Equatable {
    public enum State: Sendable, Equatable { case checking, captured, unavailable, cancelled, workChanged, invalidCriterion }
    public var state: State
    public let checkedAt: Date
    public let expectedText: String
    public var pages: [WorkPageObservation]
    public let referencedPageCount: Int
    public let omittedPageCount: Int
    public var message: String
    public var isChecking: Bool { state == .checking }
}

struct WorkObservationPageFence: Equatable {
    let tab: ObjectIdentifier
    let document: UInt64
    let profileID: EngineProfileID
    let url: String
}

/// A small, bounded runtime cache. Receiving a result never presents UI, navigates or changes focus.
@MainActor @Observable
public final class WorkObservationModel {
    public static let retainedLimit = 20
    public static let pageLimit = 5
    public static let excerptByteLimit = 8_192
    public static let phraseByteLimit = 1_024

    struct Ticket {
        let work: WorkItem
        let generation: UInt64
    }
    struct Entry {
        let ticket: Ticket
        var report: WorkObservationPresentation
        var fences: [SidebarItemID: WorkObservationPageFence]
    }
    private var entries: [String: Entry] = [:]
    private var generation: UInt64 = 0
    @ObservationIgnored private let clock: @MainActor () -> Date

    public init(now: @escaping @MainActor () -> Date = { Date() }) { clock = now }
    var retainedCount: Int { entries.count }
    func now() -> Date { clock() }

    func begin(work: WorkItem, expectedText: String, validWorkIDs: Set<String>) -> Ticket {
        entries = entries.filter { validWorkIDs.contains($0.key) }
        generation &+= 1
        let ticket = Ticket(work: work, generation: generation)
        entries[work.id] = Entry(ticket: ticket, report: WorkObservationPresentation(
            state: .checking, checkedAt: clock(),
            expectedText: Self.prefix(expectedText, bytes: Self.phraseByteLimit), pages: [],
            referencedPageCount: work.tabIDs.count,
            omittedPageCount: max(0, work.tabIDs.count - Self.pageLimit),
            message: "Reading existing referenced pages. These observations stay in this browser session."), fences: [:])
        while entries.count > Self.retainedLimit,
              let oldest = entries.min(by: { $0.value.ticket.generation < $1.value.ticket.generation }) {
            entries.removeValue(forKey: oldest.key)
        }
        return ticket
    }

    func isCurrent(_ ticket: Ticket) -> Bool {
        entries[ticket.work.id]?.ticket.generation == ticket.generation
    }

    func entry(for id: String) -> Entry? { entries[id] }

    func finish(_ ticket: Ticket, state: WorkObservationPresentation.State,
                pages: [WorkPageObservation] = [], fences: [SidebarItemID: WorkObservationPageFence] = [:], message: String) {
        guard isCurrent(ticket), var entry = entries[ticket.work.id] else { return }
        entry.report.state = state
        entry.report.pages = pages
        entry.report.message = message
        entry.fences = fences
        entries[ticket.work.id] = entry
    }

    static func prefix(_ text: String, bytes limit: Int) -> String {
        var bytes = Array(text.utf8.prefix(limit))
        while let _ = bytes.last {
            if let value = String(bytes: bytes, encoding: .utf8) { return value }
            bytes.removeLast()
        }
        return ""
    }
}
