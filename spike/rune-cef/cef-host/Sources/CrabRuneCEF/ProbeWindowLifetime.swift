/// Ownership and close ordering shared by the native window coordinator.
/// Browser lifetimes and beforeunload decisions remain inside each Probe.
struct ProbeWindowLifetime {
    enum GlobalStep: Equatable { case close(Int32), wait, finished }

    private(set) var ownerIDs: [Int32] = []
    private(set) var reserved = Set<Int32>()
    private(set) var attached = Set<Int32>()
    private(set) var drained = Set<Int32>()
    private(set) var quitting = false
    private(set) var globalCurrent: Int32?
    private var globalRemaining: [Int32] = []
    private var localQueue: [Int32] = []
    private var localCurrent: Int32?
    private var nextID: Int32 = 1
    let maximumOwners = 4

    var activeOwnerCount: Int { ownerIDs.count - drained.count }
    var hasPendingCreation: Bool { !reserved.isEmpty }
    var canCreate: Bool { !quitting && activeOwnerCount < maximumOwners }

    mutating func reserveOwner() -> Int32? {
        guard canCreate, nextID > 0, nextID < Int32.max else { return nil }
        let id = nextID
        nextID += 1
        ownerIDs.append(id)
        reserved.insert(id)
        return id
    }

    @discardableResult
    mutating func attachOwner(_ id: Int32) -> Bool {
        guard reserved.remove(id) != nil, !drained.contains(id) else { return false }
        attached.insert(id)
        return true
    }

    mutating func cancelReservation(_ id: Int32) -> GlobalStep {
        guard reserved.remove(id) != nil else { return .wait }
        drained.insert(id)
        if quitting, globalCurrent == id { return advanceGlobal(after: id) }
        globalRemaining.removeAll { $0 == id }
        localQueue.removeAll { $0 == id }
        return .wait
    }

    mutating func beginGlobalQuit() -> GlobalStep {
        guard !quitting else { return globalCurrent.map(GlobalStep.close) ?? .wait }
        quitting = true
        globalRemaining = ownerIDs.filter { !drained.contains($0) }
        return startNextGlobal()
    }

    mutating func globalOwnerAttached(_ id: Int32) -> GlobalStep {
        guard quitting, globalCurrent == id, attached.contains(id) else { return .wait }
        return .close(id)
    }

    mutating func globalOwnerDrained(_ id: Int32) -> GlobalStep {
        guard quitting, globalCurrent == id || globalRemaining.contains(id) else { return .wait }
        drained.insert(id)
        reserved.remove(id)
        attached.remove(id)
        if localCurrent == id { localCurrent = nil }
        localQueue.removeAll { $0 == id }
        return advanceGlobal(after: id)
    }

    mutating func cancelGlobalQuit(_ id: Int32) -> Int32? {
        guard quitting, globalCurrent == id || (globalCurrent == nil && localCurrent == id) else { return nil }
        quitting = false
        globalCurrent = nil
        globalRemaining.removeAll()
        if localCurrent == id { localCurrent = nil }
        return startNextLocal()
    }

    /// Returns an owner to close now, or queues it behind the current decision.
    mutating func requestLocalClose(_ id: Int32) -> Int32? {
        guard attached.contains(id), !drained.contains(id) else { return nil }
        if quitting || localCurrent != nil {
            if localCurrent != id && !localQueue.contains(id) { localQueue.append(id) }
            return nil
        }
        localCurrent = id
        return id
    }

    mutating func beginLocalDecision(_ id: Int32) -> Bool {
        guard attached.contains(id), !drained.contains(id), localCurrent == nil, !quitting else { return false }
        localCurrent = id
        return true
    }

    mutating func finishLocalDecision(_ id: Int32) -> Int32? {
        guard localCurrent == id else { return nil }
        localCurrent = nil
        if quitting { return nil }
        return startNextLocal()
    }

    mutating func localOwnerDrained(_ id: Int32) -> Int32? {
        guard localCurrent == id else { return nil }
        drained.insert(id)
        attached.remove(id)
        localCurrent = nil
        localQueue.removeAll { $0 == id }
        if quitting {
            _ = startNextGlobal()
            return nil
        }
        return startNextLocal()
    }

    mutating func localOwnerStayed(_ id: Int32) -> Int32? {
        guard localCurrent == id else { return nil }
        localCurrent = nil
        if quitting { _ = startNextGlobal(); return nil }
        return startNextLocal()
    }

    mutating func continueGlobalQuit() -> GlobalStep { startNextGlobal() }

    mutating func markOwnerDrained(_ id: Int32) {
        guard ownerIDs.contains(id) else { return }
        drained.insert(id)
        reserved.remove(id)
        attached.remove(id)
        localQueue.removeAll { $0 == id }
        if localCurrent == id { localCurrent = nil }
        globalRemaining.removeAll { $0 == id }
    }

    func isGlobalCurrent(_ id: Int32) -> Bool { globalCurrent == id }
    func isLocalCurrent(_ id: Int32) -> Bool { localCurrent == id }

    func stateRecords() -> [(id: Int32, available: Bool, closing: Bool)] {
        ownerIDs.filter { !drained.contains($0) }.map { id in
            (id, attached.contains(id), globalCurrent == id || localCurrent == id || localQueue.contains(id))
        }
    }

    private mutating func advanceGlobal(after id: Int32) -> GlobalStep {
        if globalCurrent == id { globalCurrent = nil }
        globalRemaining.removeAll { $0 == id || drained.contains($0) }
        return startNextGlobal()
    }

    private mutating func startNextGlobal() -> GlobalStep {
        guard quitting else { return .wait }
        guard localCurrent == nil else { return .wait }
        globalRemaining.removeAll { drained.contains($0) }
        guard let next = globalRemaining.first else {
            globalCurrent = nil
            return hasPendingCreation ? .wait : .finished
        }
        globalCurrent = next
        if attached.contains(next) { return .close(next) }
        return .wait
    }

    private mutating func startNextLocal() -> Int32? {
        guard !quitting, localCurrent == nil else { return nil }
        while !localQueue.isEmpty {
            let next = localQueue.removeFirst()
            if attached.contains(next), !drained.contains(next) {
                localCurrent = next
                return next
            }
        }
        return nil
    }
}
