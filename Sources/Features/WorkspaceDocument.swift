import BaseKit
import Observation

/// The one persisted workspace, shared by every window's controller.
///
/// `Workspace` is a value, so two controllers that each held their own copy would silently diverge:
/// a tab added in one window would not exist in the other, and two saves would race to be the last
/// writer. This class is the single owner; a controller reads and writes through it, and the
/// `@Observable` conformance is what makes a change in one window redraw the other.
@MainActor
@Observable
public final class WorkspaceDocument {
    public var workspace: Workspace

    public init(_ workspace: Workspace) {
        self.workspace = workspace
    }
}
