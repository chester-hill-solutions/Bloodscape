import BaseKit
import EngineBridge
import Foundation
import Observation

/// Volatile authority. Saved results survive relaunch; permission to act never does.
@MainActor @Observable
public final class CooperationModel {
    public enum Control: String, Sendable { case agent, person }

    public struct SharedTab: Sendable, Equatable {
        public var itemID: SidebarItemID
        public var sessionID: String
        public var profileID: EngineProfileID
        public var origin: String
        public var goal: String
        public var control: Control
        public var needsFreshRead: Bool
        /// The person's optional message when they last handed this tab back. Empty until a handback
        /// carries one, and cleared whenever control changes back to the person.
        public var handbackNote: String
    }

    public private(set) var isPaused = false
    public private(set) var generation: UInt64 = 0
    public private(set) var sharedTabs: [SidebarItemID: SharedTab] = [:]

    public init() {}

    public static func origin(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host()?.lowercased() else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }

    public func share(itemID: SidebarItemID, sessionID: String, profileID: EngineProfileID,
                      url: URL, goal: String) throws {
        guard let origin = Self.origin(of: url) else { throw CooperationError.originChanged }
        generation &+= 1
        sharedTabs[itemID] = SharedTab(itemID: itemID, sessionID: sessionID,
            profileID: profileID, origin: origin, goal: String(goal.prefix(500)),
            control: .agent, needsFreshRead: true, handbackNote: "")
    }

    public func takeOver(_ itemID: SidebarItemID) {
        guard var tab = sharedTabs[itemID], tab.control != .person else { return }
        generation &+= 1
        tab.control = .person
        tab.needsFreshRead = true
        tab.handbackNote = ""
        sharedTabs[itemID] = tab
    }

    public func resume(_ itemID: SidebarItemID, url: URL?, note: String = "") throws {
        guard var tab = sharedTabs[itemID] else { throw CooperationError.foreignSession }
        guard Self.origin(of: url) == tab.origin else { throw CooperationError.originChanged }
        generation &+= 1
        tab.control = .agent
        tab.needsFreshRead = true
        tab.handbackNote = Self.boundedNote(note)
        sharedTabs[itemID] = tab
    }

    /// One bound for every path a handback note can take, so the UI and the wire agree.
    public static let handbackNoteLimit = 2_000

    /// Trims, then cuts to the byte bound without splitting a Swift character.
    public static func boundedNote(_ note: String) -> String {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count > handbackNoteLimit else { return trimmed }
        var bytes = Array(trimmed.utf8.prefix(handbackNoteLimit))
        while !bytes.isEmpty {
            if let text = String(bytes: bytes, encoding: .utf8) { return text }
            bytes.removeLast()
        }
        return ""
    }

    public func revoke(_ itemID: SidebarItemID) {
        guard sharedTabs.removeValue(forKey: itemID) != nil else { return }
        generation &+= 1
    }

    public func pause() {
        generation &+= 1
        isPaused = true
        for id in sharedTabs.keys {
            sharedTabs[id]?.control = .person
            sharedTabs[id]?.needsFreshRead = true
            sharedTabs[id]?.handbackNote = ""
        }
    }

    public func resumeAgents() {
        generation &+= 1
        isPaused = false
        // Individual shared tabs stay with the person until explicitly handed back.
    }

    public func sessionEnded(_ sessionID: String) {
        generation &+= 1
        for id in sharedTabs.keys where sharedTabs[id]?.sessionID == sessionID {
            sharedTabs[id]?.control = .person
            sharedTabs[id]?.needsFreshRead = true
            sharedTabs[id]?.handbackNote = ""
        }
    }

    public func navigationChanged(itemID: SidebarItemID, url: URL?) {
        guard let tab = sharedTabs[itemID], Self.origin(of: url) != tab.origin else { return }
        takeOver(itemID)
    }

    public func documentChanged(itemID: SidebarItemID) {
        generation &+= 1
        if sharedTabs[itemID] != nil { sharedTabs[itemID]?.needsFreshRead = true }
    }

    public func validate(_ context: AgentOperationContext, itemID: SidebarItemID? = nil,
                         url: URL? = nil, writing: Bool = false) throws {
        guard !isPaused else { throw CooperationError.paused }
        guard context.generation == generation else { throw CooperationError.staleAuthority }
        guard let itemID, let tab = sharedTabs[itemID] else { return }
        guard context.itemID == itemID, tab.sessionID == context.sessionID else { throw CooperationError.foreignSession }
        guard tab.control == .agent else { throw CooperationError.takenOver }
        guard Self.origin(of: url) == tab.origin else { throw CooperationError.originChanged }
        if writing && tab.needsFreshRead { throw CooperationError.freshReadRequired }
    }

    public func observed(_ itemID: SidebarItemID, context: AgentOperationContext, url: URL?) throws {
        try validate(context, itemID: itemID, url: url)
        if sharedTabs[itemID] != nil { sharedTabs[itemID]?.needsFreshRead = false }
    }

    /// Tolerant observation for a read that completes under a **lease** (`FIELD-NOTES-12.md` §7).
    ///
    /// The throwing ``observed(_:context:url:)`` above makes a generation move mid-read into a
    /// discarded call. A read is different: if authority moved while it waited, the returned
    /// value carries `staleAuthority: true` and the data stays. This clears the fresh-read
    /// requirement **only** when authority did not move — clearing it after a takeover would
    /// launder a pre-takeover read into write authority, which is the exact escalation the
    /// lease is careful not to grant.
    public func observedLeased(_ itemID: SidebarItemID, context: AgentOperationContext, url: URL?) {
        guard context.generation == generation, !isPaused,
              let tab = sharedTabs[itemID], tab.control == .agent,
              Self.origin(of: url) == tab.origin else { return }
        sharedTabs[itemID]?.needsFreshRead = false
    }

    public func snapshot(sessionID: String) -> CooperationSnapshot {
        CooperationSnapshot(isPaused: isPaused, sharedTabs: sharedTabs.values
            .filter { $0.sessionID == sessionID }
            .sorted { $0.itemID.rawValue < $1.itemID.rawValue }
            .map { CooperationTabSnapshot(tabID: $0.itemID.rawValue, goal: $0.goal,
                control: $0.control.rawValue, origin: $0.origin, needsFreshRead: $0.needsFreshRead,
                handbackNote: $0.handbackNote.isEmpty ? nil : $0.handbackNote) })
    }
}
