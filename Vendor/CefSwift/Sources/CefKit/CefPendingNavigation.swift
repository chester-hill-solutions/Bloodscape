import Foundation

/// Commands accepted while CEF creates a browser. A newer load replaces an older one; stopping
/// cancels that queued load, and closing seals the queue so adoption cannot revive cancelled work.
struct CefPendingNavigation {
    enum Command: Equatable {
        case load(URL)
        case stop
    }

    private(set) var isAwaitingCreation = false
    private var isCancelled = false
    private var command: Command?

    mutating func begin() {
        isAwaitingCreation = true
    }

    /// Returns true when the pending browser consumed the command, including after cancellation.
    mutating func enqueue(_ next: Command) -> Bool {
        guard isAwaitingCreation else { return false }
        if !isCancelled { command = next }
        return true
    }

    mutating func cancel() {
        isCancelled = true
        command = nil
    }

    mutating func finish() -> Command? {
        defer {
            isAwaitingCreation = false
            command = nil
        }
        return isCancelled ? nil : command
    }
}
