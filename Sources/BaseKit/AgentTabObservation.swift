import EngineBridge
import Foundation

/// What the **live engine** knows about one tab, as an agent may read it.
///
/// Separate from the workspace model on purpose: `list_tabs`/`get_tab` describe what the browser has
/// stored (title, address, tier), while loading, history availability, zoom and mute are facts only the
/// engine holds. Reporting them as model state would be a second copy that can disagree; reporting them
/// at all is what lets a caller confirm a load or decide that Back is possible.
public struct AgentTabObservation: Sendable, Equatable {
    public var isLoading: Bool
    public var canGoBack: Bool
    public var canGoForward: Bool
    public var progress: Double
    /// Actual rendering scale (1 = 100%), when the backend can report it.
    public var zoomFactor: Double?
    public var isMuted: Bool
    public var failure: EngineLoadFailure?
    /// When the last page read timed out, if one did. A wedged renderer can report `isLoading == false`
    /// and `progress == 1`; this field is the read's own fact, not a guess about the network.
    public var lastPageReadTimedOutAt: Date?

    public init(
        isLoading: Bool,
        canGoBack: Bool,
        canGoForward: Bool,
        progress: Double,
        zoomFactor: Double?,
        isMuted: Bool,
        failure: EngineLoadFailure?,
        lastPageReadTimedOutAt: Date? = nil
    ) {
        self.isLoading = isLoading
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.progress = progress
        self.zoomFactor = zoomFactor
        self.isMuted = isMuted
        self.failure = failure
        self.lastPageReadTimedOutAt = lastPageReadTimedOutAt
    }
}

/// What a navigation command was asked to do, and the state observed immediately after.
///
/// The observation is a **starting point, not a result**: `go_back` returns as soon as the engine has
/// been asked, so a caller that needs "the navigation finished" still waits (`wait_for_navigation`) or
/// reads `get_tab` later. Saying that here keeps the acknowledgement from pretending to be evidence.
public struct AgentNavigationCommand: Sendable, Equatable {
    public enum Action: String, Sendable, Equatable {
        case reload
        case forceReload = "force_reload"
        case stop
        case back
        case forward
    }

    public var itemID: SidebarItemID
    public var action: Action
    public var isLoading: Bool
    public var canGoBack: Bool
    public var canGoForward: Bool

    public init(itemID: SidebarItemID, action: Action,
                isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {
        self.itemID = itemID
        self.action = action
        self.isLoading = isLoading
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
    }
}

/// The engine's zoom after an explicit level was applied.
public struct AgentZoomResult: Sendable, Equatable {
    /// The level the engine was given, after binding to the range a person can reach.
    public var level: Double
    /// The rendering scale the engine reports, when it can report one.
    public var zoomFactor: Double?

    public init(level: Double, zoomFactor: Double?) {
        self.level = level
        self.zoomFactor = zoomFactor
    }
}

/// Which pane renders a tab, and how wide it now renders.
public struct AgentPaneWidthResult: Sendable, Equatable {
    public var itemID: SidebarItemID
    public var paneID: PaneID
    public var widthMode: PaneWidthMode
    /// The custom viewport width now stored beside the mode, or `nil` when the preset governs.
    ///
    /// Carried **absent** on the wire rather than as `0` — the `share` convention, for the same
    /// reason: a missing key means "the preset governs", and a zero would read as a width. The
    /// result reports what was actually stored, which the refusal at both argument gates
    /// (320…2400) makes equal to what was asked.
    public var customWidth: Double?

    public init(
        itemID: SidebarItemID,
        paneID: PaneID,
        widthMode: PaneWidthMode,
        customWidth: Double? = nil
    ) {
        self.itemID = itemID
        self.paneID = paneID
        self.widthMode = widthMode
        self.customWidth = customWidth
    }
}

/// A tab this session closed and then restored.
///
/// Only its id: the restored tab's title and address are page-authored values, and a model verb has no
/// business handing those back — `get_tab` is the read for that, and its provenance already says so.
public struct AgentRestoredTab: Sendable, Equatable {
    public var itemID: SidebarItemID

    public init(itemID: SidebarItemID) {
        self.itemID = itemID
    }
}

/// Reads the live-engine half of a tab for `get_tab`.
///
/// A seam rather than a field on `AgentSurfaceState`, because the engine state lives in the controller
/// and only exists for tabs that have a browser. `nil` means "no live observation", and the snapshot
/// then reports the model alone rather than inventing defaults for fields nobody measured.
@MainActor
public protocol AgentTabObservationProviding: AnyObject {
    func agentTabObservation(_ itemID: SidebarItemID) -> AgentTabObservation?
}
