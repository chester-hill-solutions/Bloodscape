import Foundation

/// Debug-only properties that are easy to break and look like ordinary state when they are.
///
/// These are **not** a general model validator. Each is one check at one mutation boundary: `Space`
/// says an item appears once, and `BrowserController.closePane` says a closed tab leaves no ownership
/// behind. They cost nothing in release because the call sites are inside `#if DEBUG`.
///
/// `handler` is the test hook. A test installs it to prove the check actually fires — a gate that has
/// never failed is a gate that has never been tested.
public enum Invariants {

    /// Replaces the debug trap. Only a test should set this; production leaves it nil.
    nonisolated(unsafe) public static var handler: (@Sendable (String) -> Void)?

    public static func fail(_ message: @autoclosure () -> String) {
        let text = message()
        if let handler {
            handler(text)
            return
        }
        #if DEBUG
        assertionFailure(text)
        #endif
    }

    /// A space names each item at most once **in its item lists**.
    ///
    /// `Space.append`/`insert` do not dedupe by design — the mutation is a model edit, and a silent
    /// refusal would make an undo lie. Two entries with one id mean `space.item(id)` answers for one
    /// of them and the other becomes unaddressable, which is why this fails loudly instead.
    ///
    /// Two **panes** showing the same tab are deliberately allowed — that is a supported split, and
    /// "close one pane" must not archive the tab the other still shows (`WorkspaceOperationTests`).
    /// Do not turn that case into a violation.
    public static func checkSpace(_ space: Space, _ context: @autoclosure () -> String = "") {
        #if DEBUG
        var seen = Set<SidebarItemID>()
        for item in space.allItems where !seen.insert(item.id).inserted {
            fail("duplicate SidebarItemID \(item.id.rawValue) in space \(space.id.rawValue) \(context())")
        }
        #endif
    }

    /// A closed tab must leave no local authority and no share behind.
    ///
    /// Takes the two facts rather than the controller so the check is testable on its own; the call
    /// site in `closePane` passes what remains after its cleanup.
    public static func checkAuthorityCleared(
        itemID: SidebarItemID, hasLocal: Bool, hasShare: Bool
    ) {
        #if DEBUG
        if hasLocal || hasShare {
            fail("closing \(itemID.rawValue) left ownership: local=\(hasLocal) shared=\(hasShare)")
        }
        #endif
    }
}
