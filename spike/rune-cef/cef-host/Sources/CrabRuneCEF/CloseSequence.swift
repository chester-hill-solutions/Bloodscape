/// Orders one window-close attempt so only one browser can ask beforeunload at a time.
/// This is bookkeeping only; a browser already closed before a later cancellation cannot be restored.
struct CloseSequence {
    private(set) var current: Int32?
    private var remaining: [Int32] = []

    var isActive: Bool { current != nil }

    /// Starts a sequence and returns the first browser to close. Repeated starts
    /// while active do not enqueue or reissue any close request.
    mutating func begin(_ browserIDs: [Int32]) -> Int32? {
        guard !isActive else { return nil }
        var seen = Set<Int32>()
        let ordered = browserIDs.filter { seen.insert($0).inserted }
        guard let first = ordered.first else { return nil }
        current = first
        remaining = Array(ordered.dropFirst())
        return first
    }

    /// Records a browser close. Closing the current browser advances the
    /// sequence; an unrelated browser close only removes that browser from the
    /// queue and never reissues the current request.
    mutating func didClose(_ browserID: Int32) -> Int32? {
        guard let current else { return nil }
        if current == browserID {
            if remaining.isEmpty {
                self.current = nil
                return nil
            }
            self.current = remaining.removeFirst()
            return self.current
        }
        remaining.removeAll { $0 == browserID }
        return nil
    }

    /// Cancels the active sequence only when the currently requested browser
    /// explicitly declined its beforeunload close.
    @discardableResult
    mutating func cancel(_ browserID: Int32) -> Bool {
        guard current == browserID else { return false }
        current = nil
        remaining.removeAll()
        return true
    }
}
