/// Small, UI-independent tab ordering model for the opt-in native probe flow.
/// Pane/browser ownership remains in Probe's existing PaneSlot array.
struct ProbeTabs {
    private(set) var ids: [Int32] = []
    private(set) var activeID: Int32?
    private(set) var nextID: Int32 = 1

    var isEnabled = false
    var count: Int { ids.count }

    mutating func add() -> Int32? {
        guard ids.count < 8, nextID > 0, nextID < Int32.max else { return nil }
        let id = nextID
        nextID += 1
        ids.append(id)
        if activeID == nil { activeID = id }
        return id
    }

    @discardableResult
    mutating func select(_ id: Int32) -> Bool {
        guard ids.contains(id) else { return false }
        activeID = id
        return true
    }

    /// Removes a closed tab and selects the closest surviving predecessor,
    /// falling back to the first tab when no predecessor remains.
    @discardableResult
    mutating func remove(_ id: Int32) -> Int32? {
        guard let index = ids.firstIndex(of: id) else { return activeID }
        let wasActive = activeID == id
        ids.remove(at: index)
        if wasActive {
            activeID = ids.isEmpty ? nil : ids[min(max(0, index - 1), ids.count - 1)]
        }
        return activeID
    }

    func contains(_ id: Int32) -> Bool { ids.contains(id) }
}
