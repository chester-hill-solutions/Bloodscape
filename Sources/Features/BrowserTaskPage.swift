import BaseKit
import EngineBridge
import Foundation

/// Binds the browser-task loop to the controller's **existing** agent page verbs.
///
/// The loop deliberately adds no new way to touch a page: reading is `agentPageElements` +
/// `agentPageText`, acting is `agentClick` / `agentTypeText` / `agentPressKey` / `agentScroll` /
/// `agentGoBack`. Everything the agent surface already enforces therefore applies here for free —
/// the scope rule (`foreignItem`), the audit entry, the handle re-derivation at click time, and
/// typing that rechecks authority between characters so the person can interrupt it.
///
/// That is also why there is no Playwright here: `jev-browser` owns a headless browser because it has
/// none; CrabScape already has the person's real session, and a second browser would be a browser
/// inside a browser with none of the logins.
@MainActor
public final class TabBrowserTaskPage: BrowserTaskPage {
    private let controller: BrowserController
    private let itemID: SidebarItemID
    private let maxElements: Int
    private let readTimeout: Duration

    public init(
        controller: BrowserController,
        itemID: SidebarItemID,
        maxElements: Int = 200,
        readTimeout: Duration = .seconds(5)
    ) {
        self.controller = controller
        self.itemID = itemID
        self.maxElements = maxElements
        self.readTimeout = readTimeout
    }

    public func observe() async throws -> BrowserTaskObservation {
        async let elements = controller.agentPageElements(
            itemID: itemID, maxHandles: maxElements, timeout: readTimeout
        )
        async let text = controller.agentPageText(
            itemID: itemID, maxBytes: 2_000, timeout: readTimeout
        )
        let (handles, page) = try await (elements, text)

        return BrowserTaskObservation(
            url: page.url ?? "",
            title: page.title,
            excerpt: page.text,
            elements: handles.elements.map {
                BrowserTaskElement(id: $0.handle, role: $0.role, text: $0.text)
            },
            isTruncated: handles.isTruncated
        )
    }

    public func perform(_ action: BrowserTaskAction) async throws {
        switch action {
        case .click(let elementID):
            _ = try await controller.agentClick(
                itemID: itemID, handle: elementID, clickCount: 1
            )
        case .type(let elementID, let text):
            // Type first, then submit, exactly as the person would. `agentTypeText` never presses a
            // key by itself, which is what keeps "fill this field" from submitting a form underfoot.
            _ = try await controller.agentTypeText(
                itemID: itemID, handle: elementID, text: text
            )
            _ = try await controller.agentPressKey(
                itemID: itemID, handle: elementID, key: "return"
            )
        case .scroll(let deltaY):
            _ = try await controller.agentScroll(
                itemID: itemID, deltaX: 0, deltaY: deltaY
            )
        case .back:
            _ = try controller.agentGoBack(itemID: itemID)
        case .done:
            break
        }
    }
}

/// What the panel shows about the last (or current) bounded run.
///
/// `result` is `nil` while the loop is still working, which is the difference between "1 step so far"
/// and "stopped after 1 step" — the trace must not look finished before it is.
public struct BrowserTaskTrace: Sendable, Equatable {
    public var task: String
    public var steps: [BrowserTaskStep]
    public var result: BrowserTaskResult?

    public init(task: String, steps: [BrowserTaskStep] = [], result: BrowserTaskResult? = nil) {
        self.task = task
        self.steps = steps
        self.result = result
    }

    public var isRunning: Bool { result == nil }
}

extension BrowserController {
    /// Whether a bounded run is in flight. The sidebar's button reads this; the controller also refuses
    /// a second run, because two loops on one tab would fight over the same handles.
    public var isBrowserTaskRunning: Bool { browserTaskTrace?.isRunning ?? false }

    /// A task entry always refers to the page beside it, never an arbitrary shared tab.
    public var browserTaskTargetID: SidebarItemID? {
        guard !cooperation.isPaused, let itemID = activeItem?.id,
              let shared = cooperation.sharedTabs[itemID], shared.control == .agent,
              agentActivity.sessions.contains(where: { $0.id == shared.sessionID }) else { return nil }
        return itemID
    }

    public func dismissBrowserTaskTrace() {
        // Clearing a live trace would clear the one-run guard while its actions were still in flight.
        guard !isBrowserTaskRunning else { return }
        browserTaskTrace = nil
    }

    /// Runs one bounded task on a tab the agent may act on, and reports the outcome.
    ///
    /// The transport is supplied by the caller rather than read from a setting here, because the key
    /// and the carrier are the caller's decision — and because a browser that silently starts spending
    /// someone's API budget is not a browser anyone should ship.
    @discardableResult
    public func runBrowserTask(
        _ task: String,
        on itemID: SidebarItemID,
        transport: any JevTransport,
        budget: BrowserTaskRunner.Budget = .init()
    ) async -> BrowserTaskResult {
        guard !isBrowserTaskRunning else {
            return BrowserTaskResult(status: .error, detail: "A task is already running.")
        }

        // Open the panel before the first step: a run the person cannot watch is a run they cannot stop.
        browserTaskTrace = BrowserTaskTrace(task: task)
        openAgentWorkPanel()

        let page = TabBrowserTaskPage(controller: self, itemID: itemID)
        let result = await BrowserTaskRunner().run(
            task: task, page: page, transport: transport, budget: budget,
            onStep: { [weak self] step in
                self?.browserTaskTrace?.steps.append(step)
            }
        )
        browserTaskTrace?.result = result
        statusMessage = switch result.status {
        case .done, .goalAchieved: "Done: \(result.detail)"
        case .needsPerson: result.detail
        case .stuck: "Stopped: \(result.detail)"
        case .maxSteps, .timeout: "Stopped after \(result.steps.count) step(s)."
        case .cancelled: "Task stopped."
        case .error: result.detail
        }
        return result
    }
}


#if DEBUG
extension BrowserController {
    /// A deterministic starting layout for a demo — a recording take or a live demo.
    ///
    /// `CRAB_DEMO_SCENE=split` puts a second tab beside the first, so the person starts at the
    /// interesting frame instead of spending fifteen seconds dragging tabs before it.
    /// `CRAB_DEMO_SECOND_URL` names the second tab's page.
    ///
    /// **DEBUG only, and deliberately not a command.** A shipped browser must not carry a hidden
    /// "arrange my workspace" verb that no menu explains; this is scaffolding for showing the product,
    /// not a feature of it.
    public func prepareDemoScene() async {
        let environment = ProcessInfo.processInfo.environment
        guard environment["CRAB_DEMO_SCENE"] == "split" else { return }
        guard let space = activeSpace else { return }

        // Anchor on a pane showing a real page, not the blank New Tab a fresh workspace starts with.
        // The first attempt anchored on `content.first`, which was `about:blank`, so the blank tab
        // ended up on the left and the actual page on the right.
        let anchor = space.content.first { pane in
            space.item(pane.itemID)?.url?.absoluteString != "about:blank"
        } ?? space.content.first
        guard let anchor else { return }

        let url = environment["CRAB_DEMO_SECOND_URL"].flatMap(URL.init(string:))

        // Pick the tab for the second pane: the blank New Tab a fresh workspace already has, else one
        // already showing the address, else a new tab. Reusing the blank one avoids a third pane in
        // the middle of the demo frame.
        var second = space.allItems.first {
            $0.id != anchor.itemID && $0.url?.absoluteString == "about:blank"
        }
        if second == nil, let url {
            second = space.allItems.first { $0.id != anchor.itemID && $0.url == url }
        }
        if second == nil {
            openTab(url: nil)
            second = activeSpace?.allItems.last { $0.id != anchor.itemID }
        }
        guard let second else { return }

        // Navigate first, let the page settle, then split. Moving a pane re-hosts its browser, and
        // doing that while a page is loading left a "Stopped or blocked before it loaded" banner in
        // the frame — the one thing a demo take must not contain.
        if let url { navigate(itemID: second.id, to: url, origin: .person) }
        try? await Task.sleep(for: .milliseconds(700))
        _ = placePaneItem(second.id, relativeTo: anchor.id, position: .right)
    }
}
#endif
