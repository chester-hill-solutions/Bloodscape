import AppKit
import CCefAppKit
import CefKit
import NativeAXBridge
import CryptoKit

private func verifiedBuildProvenance(_ environment: [String: String]) throws -> String {
    guard let path = environment["CRAB_RUNE_PROVENANCE"],
          let executable = Bundle.main.executableURL,
          let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let manifest = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          manifest["schema"] as? Int == 1,
          let nativePath = manifest["native_library_path"] as? String,
          let executableHash = manifest["binary_sha256"] as? String,
          let nativeHash = manifest["native_library_sha256"] as? String else {
        throw CocoaError(.fileReadCorruptFile)
    }
    func digest(_ url: URL) throws -> String {
        let contents = try Data(contentsOf: url, options: .mappedIfSafe)
        return SHA256.hash(data: contents).map { String(format: "%02x", $0) }.joined()
    }
    guard try digest(executable) == executableHash,
          try digest(URL(fileURLWithPath: nativePath)) == nativeHash else {
        throw CocoaError(.fileReadCorruptFile)
    }
    return String(decoding: try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]), as: UTF8.self)
}

// Disposable UI-thread adapter. Never stores Rune's borrowed root-view pointer.
@MainActor private var probeCoordinator: ProbeWindowCoordinator?

private let probeWindowCloseHandler: CrabWindowCloseHandler = { window in
    ObjCBool(MainActor.assumeIsolated {
        guard let probeCoordinator else { return true }
        print("RUNE_CEF_NATIVE_CLOSE_REQUESTED t=\(ProcessInfo.processInfo.systemUptime)")
        return probeCoordinator.nativeWindowClose(window)
    })
}

private let probeTerminateHandler: CEFApplicationTerminateHandler = {
    ObjCBool(MainActor.assumeIsolated {
        guard let probeCoordinator, !probeCoordinator.isShutdown else { return true }
        print("RUNE_CEF_NATIVE_QUIT_REQUESTED t=\(ProcessInfo.processInfo.systemUptime)")
        fflush(stdout)
        probeCoordinator.requestGlobalQuit(source: "menu")
        return false
    })
}

private enum ProbeLayout {
    static let legacyHeaderInset: CGFloat = 360
    static let windowHeaderInset: CGFloat = 416
}

@MainActor
private final class PaneSlot {
    let name: String
    let index: Int
    let paneCount: Int
    let tabID: Int32
    var browser: CefBrowser?
    var container: ViewportHostView?
    var hasAXBridge = false
    var closing = false
    var lastViewport = ""
    var documentEpoch: UInt64 = 0
    var lastURL: URL?
    var pendingDialogs: [PendingPageDialog] = []
    var pendingAuth: [PendingAuthRequest] = []
    var navigationError = ""
    var failedNavigationURL: String?
    var pageNotice = ""

    init(name: String, index: Int, paneCount: Int, tabID: Int32 = 1) {
        self.name = name
        self.index = index
        self.paneCount = paneCount
        self.tabID = tabID
    }
}

@MainActor
private final class PendingAuthRequest {
    let id = UUID()
    let browserID: Int32
    let epoch: UInt64
    let challenge: CefAuthChallenge
    let origin: String
    let receivedAppActive: Bool
    let receivedWindowKey: Bool
    weak var receiptWindow: NSWindow?
    weak var receiptResponder: NSResponder?
    let completion: ProbeSingleUseCompletion<(String?, String?)>

    init(browserID: Int32, epoch: UInt64, challenge: CefAuthChallenge, origin: String,
         window: NSWindow?, responder: NSResponder?, appActive: Bool, windowKey: Bool,
         completion: @escaping ((String?, String?)) -> Void) {
        self.browserID = browserID
        self.epoch = epoch
        self.challenge = challenge
        self.origin = origin
        self.receiptWindow = window
        self.receiptResponder = responder
        self.receivedAppActive = appActive
        self.receivedWindowKey = windowKey
        self.completion = ProbeSingleUseCompletion(completion)
    }
}

@MainActor
private final class AuthPresentation {
    let id = UUID()
    let requestID: UUID
    let slotName: String
    let browserID: Int32
    let epoch: UInt64
    let alert: NSAlert
    let usernameField: NSTextField
    let passwordField: NSSecureTextField

    init(request: PendingAuthRequest, slotName: String, alert: NSAlert,
         usernameField: NSTextField, passwordField: NSSecureTextField) {
        requestID = request.id
        self.slotName = slotName
        browserID = request.browserID
        epoch = request.epoch
        self.alert = alert
        self.usernameField = usernameField
        self.passwordField = passwordField
    }
}

@MainActor
private enum PendingDialogKind: String, Equatable {
    case alert, confirm, prompt, beforeUnload = "before-unload"
}

@MainActor
private final class PendingPageDialog {
    let id: UUID
    let browserID: Int32
    let epoch: UInt64
    let kind: PendingDialogKind
    let origin: String
    let message: String
    let defaultPromptText: String
    let receivedAppActive: Bool
    let receivedWindowKey: Bool
    let receivedResponderDescription: String
    weak var receiptWindow: NSWindow?
    weak var receiptResponder: NSResponder?
    var completion: (@MainActor (Bool, String?) -> Void)?

    init(browserID: Int32, epoch: UInt64, kind: PendingDialogKind, origin: String, message: String,
         defaultPromptText: String = "", window: NSWindow?, responder: NSResponder?, appActive: Bool,
         windowKey: Bool, responderDescription: String, completion: @escaping @MainActor (Bool, String?) -> Void) {
        self.id = UUID()
        self.browserID = browserID
        self.epoch = epoch
        self.kind = kind
        self.origin = origin
        self.message = message
        self.defaultPromptText = defaultPromptText
        self.receiptWindow = window
        self.receiptResponder = responder
        self.receivedAppActive = appActive
        self.receivedWindowKey = windowKey
        self.receivedResponderDescription = responderDescription
        self.completion = completion
    }
}

@MainActor
private final class DialogPresentation {
    let id = UUID()
    let requestID: UUID
    let slotName: String
    let browserID: Int32
    let epoch: UInt64
    let alert: NSAlert
    let promptField: NSTextField?
    weak var window: NSWindow?

    init(request: PendingPageDialog, slotName: String, alert: NSAlert, promptField: NSTextField?, window: NSWindow) {
        requestID = request.id
        self.slotName = slotName
        browserID = request.browserID
        epoch = request.epoch
        self.alert = alert
        self.promptField = promptField
        self.window = window
    }
}

@MainActor
private final class ViewportHostView: NSView {
    let paneIndex: Int
    let paneCount: Int
    let headerInset: CGFloat
    var onViewportLayout: (() -> Void)?
    // Keep Chromium's native view attached and visible to its renderer. AppKit
    // hiding tears down its platform AX cache, which a paused JS renderer cannot
    // rebuild. Conceal presentation/input/AX at the host boundary instead.
    private var manuallyConcealed = false
    private var tabInactive = false
    var isConcealed: Bool {
        get { manuallyConcealed || tabInactive }
        set { manuallyConcealed = newValue; updateConcealment() }
    }

    func setTabInactive(_ inactive: Bool) {
        tabInactive = inactive
        updateConcealment()
    }

    private func updateConcealment() {
        alphaValue = isConcealed ? 0 : 1
        setAccessibilityHidden(isConcealed)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isConcealed ? nil : super.hitTest(point)
    }

    init(frame: NSRect, paneIndex: Int, paneCount: Int, headerInset: CGFloat = 360) {
        self.paneIndex = paneIndex
        self.paneCount = paneCount
        self.headerInset = headerInset
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        updatePaneFrame()
    }

    override func layout() {
        super.layout()
        updatePaneFrame()
        onViewportLayout?()
    }

    private func updatePaneFrame() {
        guard let parent = superview else { return }
        let gutter: CGFloat = 16
        let width = max(100, (parent.bounds.width - gutter * CGFloat(paneCount + 1)) / CGFloat(paneCount))
        let height = max(100, parent.bounds.height - headerInset - 16)
        let x = gutter + CGFloat(paneIndex) * (width + gutter)
        let y: CGFloat = parent.isFlipped ? headerInset : 16
        let next = NSRect(x: x, y: y, width: width, height: height)
        if frame != next { frame = next }
    }
}

@MainActor
private final class Probe: NSObject, CefBrowserDelegate {
    let ownerID: Int32
    private weak var coordinator: ProbeWindowCoordinator?
    private let multiWindowMode: Bool
    var slots: [PaneSlot] = []
    private var tabs = ProbeTabs()
    private var closingTabs = Set<Int32>()
    private var failedTabCreations = Set<Int32>()
    private var closeTargetTabID: Int32?
    private var closingAllTabs = false
    private var closeEverythingAfterSequence = false
    private var pendingGlobalQuitAfterTabClose = false
    private var fixtureURL: URL?
    private var activePaneByTab: [Int32: String] = [:]
    private var knownBrowserIDs: [Int32] = []
    var inputMonitor: Any?
    private var closeSequence = CloseSequence()
    private enum CloseOrigin: Equatable { case window, globalQuit }
    private var closeOrigin: CloseOrigin?
    var closingAll: Bool { closingAllTabs && closeSequence.isActive }
    var shutdownQueued = false
    var finished = false
    var activePresentation: DialogPresentation?
    var activeAuthPresentation: AuthPresentation?
    var activeSlotName = "left"
    var nativePageFocusPending = false
    weak var nativeWindow: NSWindow?
    private lazy var downloadStore: ProbeDownloadStore? = {
        guard let support = ProcessInfo.processInfo.environment["CRAB_RUNE_SUPPORT"] else { return nil }
        return try? ProbeDownloadStore(root: URL(fileURLWithPath: support).appendingPathComponent("downloads", isDirectory: true))
    }()

    init(ownerID: Int32, coordinator: ProbeWindowCoordinator, multiWindowMode: Bool) {
        self.ownerID = ownerID
        self.coordinator = coordinator
        self.multiWindowMode = multiWindowMode
        super.init()
    }

    var pendingRequestCount: Int {
        slots.reduce(0) { $0 + $1.pendingDialogs.count + $1.pendingAuth.count }
    }

    fileprivate func isVisiblePageSlot(_ slot: PaneSlot) -> Bool {
        slot.tabID == tabs.activeID && slot.container?.isConcealed == false && slot.browser != nil
    }

    func attach(root: NSView) -> Bool {
        guard root.window != nil, slots.isEmpty,
              let fixture = ProcessInfo.processInfo.environment["CRAB_RUNE_FIXTURE"] else { return false }
        tabs.isEnabled = ProcessInfo.processInfo.environment["CRAB_RUNE_TABS"] == "1"
        let requestedCount = !tabs.isEnabled && ProcessInfo.processInfo.environment["CRAB_RUNE_PANES"] == "1" ? 1 : 2
        let names = requestedCount == 1 ? ["left"] : ["left", "right"]
        guard let initialTabID = tabs.add() else { return false }
        fixtureURL = URL(fileURLWithPath: fixture)
        for (index, name) in names.enumerated() {
            let slot = PaneSlot(name: name, index: index, paneCount: names.count, tabID: initialTabID)
            let host = ViewportHostView(
                frame: paneFrame(root: root, index: index, count: names.count),
                paneIndex: index, paneCount: names.count, headerInset: paneHeaderInset
            )
            host.autoresizingMask = [.width, .height]
            root.addSubview(host)
            host.setAccessibilityElement(true)
            host.setAccessibilityRole(.group)
            host.setAccessibilityLabel("\(name.capitalized) web page")
            host.setAccessibilityIdentifier("crab-native-page-\(name)")
            slot.container = host
            slots.append(slot)
            if ProcessInfo.processInfo.environment["CRAB_RUNE_AX_BRIDGE"] != "0" {
                guard CrabAXInstall(root, host) else { return false }
                slot.hasAXBridge = true
                print("RUNE_CEF_AX_BRIDGE_INSTALLED slot=\(name)")
            }
            var options = CefBrowserOptions()
            options.runtimeStyle = .alloy
            options.profile = .incognito()
            let baseURL = URL(fileURLWithPath: fixture)
            var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "pane", value: name)]
            let url = components?.url ?? baseURL
            let created = CefBrowser.createBrowser(parentView: host, bounds: host.bounds,
                url: url, options: options, delegate: self)
            slot.browser = created
            created.nativeView?.autoresizingMask = [.width, .height]
            host.onViewportLayout = { [weak self, weak slot, weak host] in
                guard let self, let slot, let host, let browser = slot.browser else { return }
                self.logViewport(slot: slot, browser: browser, host: host)
            }
            host.layoutSubtreeIfNeeded()
            self.logViewport(slot: slot, browser: created, host: host)
            created.setAccessibilityEnabled(true)
            if created.id >= 0 { knownBrowserIDs.append(created.id) }
            print("RUNE_CEF_ATTACHED slot=\(name) id=\(created.id) rootFlipped=\(root.isFlipped) bounds=\(host.frame)")
            fflush(stdout)
            guard created.id >= 0 else { return false }
        }
        activePaneByTab[initialTabID] = "left"
        if tabs.isEnabled {
            logDialogMarker("RUNE_CEF_TAB_CREATED", fields: ["tab_id": initialTabID,
                "browser_ids": slots.filter { $0.tabID == initialTabID }.compactMap { $0.browser?.id }, "selected": true])
        }
        guard let window = root.window, CrabWindowInstallCloseHandler(window, probeWindowCloseHandler) else { return false }
        nativeWindow = window
        if multiWindowMode { window.title = "Crab Rune Probe · Window \(ownerID)" }
        installInputMonitor()
        logDialogMarker("OWNER_ATTACHED", fields: ["owner_id": ownerID, "title": window.title,
            "window_number": window.windowNumber,
            "browser_ids": slots.compactMap { $0.browser?.id }])
        return slots.count == names.count
    }

    func abortFailedAttach() -> Bool {
        var hasLiveBrowser = false
        for slot in slots {
            if let browser = slot.browser, browser.id >= 0 {
                hasLiveBrowser = true
                slot.closing = true
                browser.close(force: true)
            } else {
                if slot.hasAXBridge, let host = slot.container {
                    _ = CrabAXRemove(host)
                    slot.hasAXBridge = false
                }
                slot.container?.removeFromSuperview()
                slot.container = nil
                slot.browser = nil
            }
        }
        if !hasLiveBrowser {
            slots.removeAll()
            finished = true
        }
        return hasLiveBrowser
    }

    private func createTab(_ tabID: Int32) -> Bool {
        guard let root = slots.compactMap({ $0.container?.superview }).first,
              let fixture = fixtureURL, root.window != nil else { return false }
        let paneNames = ["left", "right"]
        let paneCount = paneNames.count
        var createdSlots: [PaneSlot] = []
        for (index, name) in paneNames.enumerated() {
            let slot = PaneSlot(name: name, index: index, paneCount: paneCount, tabID: tabID)
            let host = ViewportHostView(frame: paneFrame(root: root, index: index, count: paneCount),
                                        paneIndex: index, paneCount: paneCount, headerInset: paneHeaderInset)
            host.autoresizingMask = [.width, .height]
            root.addSubview(host)
            host.setAccessibilityElement(true)
            host.setAccessibilityRole(.group)
            host.setAccessibilityLabel("Tab \(tabID) · \(name.capitalized) web page")
            host.setAccessibilityIdentifier("crab-native-tab-\(tabID)-page-\(name)")
            slot.container = host
            slots.append(slot)
            host.setTabInactive(true)
            if ProcessInfo.processInfo.environment["CRAB_RUNE_AX_BRIDGE"] != "0" {
                guard CrabAXInstall(root, host) else { return false }
                slot.hasAXBridge = true
            }
            var options = CefBrowserOptions()
            options.runtimeStyle = .alloy
            options.profile = .incognito()
            var components = URLComponents(url: fixture, resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "pane", value: "tab-\(tabID)-\(name)")]
            let browser = CefBrowser.createBrowser(parentView: host, bounds: host.bounds,
                url: components?.url ?? fixture, options: options, delegate: self)
            slot.browser = browser
            if browser.id >= 0 { knownBrowserIDs.append(browser.id) }
            browser.nativeView?.autoresizingMask = [.width, .height]
            host.onViewportLayout = { [weak self, weak slot, weak host] in
                guard let self, let slot, let host, let browser = slot.browser else { return }
                self.logViewport(slot: slot, browser: browser, host: host)
            }
            host.layoutSubtreeIfNeeded()
            logViewport(slot: slot, browser: browser, host: host)
            browser.setAccessibilityEnabled(true)
            createdSlots.append(slot)
            print("RUNE_CEF_TAB_BROWSER_CREATED tab_id=\(tabID) slot=\(name) id=\(browser.id)")
            print("RUNE_CEF_ATTACHED slot=\(name) id=\(browser.id) tab_id=\(tabID) rootFlipped=\(root.isFlipped) bounds=\(host.frame)")
            fflush(stdout)
            guard browser.id >= 0 else { return false }
        }
        guard createdSlots.count == paneCount else { return false }
        return true
    }

    func newTab() -> Int32 {
        guard tabs.isEnabled, !closeSequence.isActive, activePresentation == nil,
              activeAuthPresentation == nil else { return 0 }
        guard let tabID = tabs.add() else { return 0 }
        guard createTab(tabID) else {
            discardFailedTabCreation(tabID)
            return 0
        }
        logDialogMarker("RUNE_CEF_TAB_CREATED", fields: ["tab_id": tabID,
            "browser_ids": slots.filter { $0.tabID == tabID }.compactMap { $0.browser?.id }, "selected": true])
        _ = selectTab(tabID)
        return tabID
    }

    private func discardFailedTabCreation(_ tabID: Int32) {
        failedTabCreations.insert(tabID)
        closingTabs.insert(tabID)
        for slot in slots where slot.tabID == tabID {
            if slot.hasAXBridge, let host = slot.container {
                _ = CrabAXRemove(host)
                slot.hasAXBridge = false
            }
            slot.container?.removeFromSuperview()
            slot.container = nil
            if let browser = slot.browser, browser.id >= 0 {
                slot.closing = true
                browser.close(force: true)
            } else {
                slot.browser = nil
            }
        }
        finishFailedTabCreationIfReady(tabID)
    }

    private func finishFailedTabCreationIfReady(_ tabID: Int32) {
        guard failedTabCreations.contains(tabID),
              slots.filter({ $0.tabID == tabID }).allSatisfy({ $0.browser == nil }) else { return }
        slots.removeAll { $0.tabID == tabID }
        failedTabCreations.remove(tabID)
        closingTabs.remove(tabID)
        activePaneByTab.removeValue(forKey: tabID)
        _ = tabs.remove(tabID)
    }

    @discardableResult
    func selectTab(_ tabID: Int32) -> Bool {
        guard tabs.isEnabled, activePresentation == nil,
              activeAuthPresentation == nil, tabs.contains(tabID) else { return false }
        let previousTabID = tabs.activeID
        guard tabs.select(tabID) else { return false }
        for slot in slots where slot.browser != nil {
            let inactive = slot.tabID != tabID
            if inactive { slot.browser?.setFocus(false) }
            slot.container?.setTabInactive(inactive)
        }
        if let root = slots.compactMap({ $0.container?.superview }).first {
            NSAccessibility.post(element: root, notification: .layoutChanged)
        }
        nativePageFocusPending = false
        let paneSlots = slots.filter { $0.tabID == tabID && $0.browser != nil && $0.container?.isConcealed == false }
        if let selected = paneSlots.first(where: { $0.name == (activePaneByTab[tabID] ?? activeSlotName) }) ?? paneSlots.first {
            activeSlotName = selected.name
            selected.browser?.setFocus(true)
        }
        logDialogMarker("RUNE_CEF_TAB_SELECTED", fields: ["tab_id": tabID,
            "previous_tab_id": previousTabID.map { $0 as Any } ?? NSNull(),
            "browser_ids": slots.filter { $0.tabID == tabID }.compactMap { $0.browser?.id }])
        for slot in slots where slot.browser != nil {
            auditAccessibility(slot: slot, reason: slot.tabID == tabID ? "tab-shown" : "tab-hidden", attempt: 0)
        }
        return true
    }

    func tabsState() -> [String: Any] {
        let records: [[String: Any]] = tabs.ids.map { id in
            let tabSlots = slots.filter { $0.tabID == id }
            return ["id": id, "title": "Tab \(id)", "selected": tabs.activeID == id,
                    "pending_count": tabSlots.reduce(0) { $0 + $1.pendingDialogs.count + $1.pendingAuth.count },
                    "closing": closingTabs.contains(id),
                    "browser_ids": tabSlots.compactMap { $0.browser?.id }]
        }
        return ["owner_id": ownerID, "enabled": tabs.isEnabled,
                "active_tab_id": tabs.activeID.map { $0 as Any } ?? NSNull(),
                "tabs": records, "close_in_progress": closeSequence.isActive]
    }

    func closeActiveTab() {
        guard tabs.isEnabled, !closeSequence.isActive, activePresentation == nil,
              activeAuthPresentation == nil, let tabID = tabs.activeID else { return }
        let ids = slots.filter { $0.tabID == tabID }.compactMap { $0.browser?.id }
        guard let first = closeSequence.begin(ids) else { return }
        guard coordinator?.beginTabClose(ownerID) == true else {
            _ = closeSequence.cancel(first)
            return
        }
        closeTargetTabID = tabID
        closingTabs.insert(tabID)
        closingAllTabs = false
        logDialogMarker("RUNE_CEF_TAB_CLOSE_REQUESTED", fields: ["tab_id": tabID, "browser_ids": ids])
        if let slot = slots.first(where: { $0.browser?.id == first }) { close(slot: slot) }
    }

    private func paneFrame(root: NSView, index: Int, count: Int) -> NSRect {
        let gutter: CGFloat = 16
        let width = max(100, (root.bounds.width - gutter * CGFloat(count + 1)) / CGFloat(count))
        let height = max(100, root.bounds.height - paneHeaderInset - 16)
        let x = gutter + CGFloat(index) * (width + gutter)
        let y: CGFloat = root.isFlipped ? paneHeaderInset : 16
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private var paneHeaderInset: CGFloat {
        multiWindowMode ? ProbeLayout.windowHeaderInset : ProbeLayout.legacyHeaderInset
    }

    private func installInputMonitor() {
        guard inputMonitor == nil else { return }
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
            let consumed = MainActor.assumeIsolated { () -> Bool in
                if let self, let window = event.window,
                   self.slots.contains(where: { $0.container?.window === window }) {
                    let tabModifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
                    if event.type == .keyDown, self.tabs.isEnabled,
                       tabModifiers == .command,
                       event.charactersIgnoringModifiers?.lowercased() == "t" {
                        DispatchQueue.main.async { [weak self] in _ = self?.newTab() }
                        return true
                    }
                    if event.type == .keyDown, self.multiWindowMode,
                       tabModifiers == .command,
                       event.charactersIgnoringModifiers?.lowercased() == "n" {
                        _ = self.focusChrome()
                        return false
                    }
                    if event.type == .keyDown, self.tabs.isEnabled, event.keyCode == 48,
                       tabModifiers == .control || tabModifiers == [.control, .shift],
                       let index = self.tabs.ids.firstIndex(of: self.tabs.activeID ?? 0) {
                        let count = self.tabs.ids.count
                        let offset = tabModifiers.contains(.shift) ? -1 : 1
                        let nextID = self.tabs.ids[(index + offset + count) % count]
                        DispatchQueue.main.async { [weak self] in _ = self?.selectTab(nextID) }
                        return true
                    }
                    if event.type == .keyDown,
                       event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                       event.charactersIgnoringModifiers?.lowercased() == "q" {
                        let timestamp = ProcessInfo.processInfo.systemUptime
                        print("RUNE_CEF_NATIVE_CMD_Q_CONSUMED t=\(timestamp)")
                        print("RUNE_CEF_NATIVE_QUIT_REQUESTED t=\(timestamp)")
                        fflush(stdout)
                        self.coordinator?.requestGlobalQuit(source: "command-q")
                        return true
                    }
                    if event.type == .keyDown,
                       event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .shift],
                       event.charactersIgnoringModifiers?.lowercased() == "w" {
                        self.coordinator?.requestLocalClose(self.ownerID, source: "shift-command-w")
                        return true
                    }
                    if event.type == .keyDown,
                       event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                       event.charactersIgnoringModifiers?.lowercased() == "w" {
                        print("RUNE_CEF_NATIVE_CMD_W_CONSUMED t=\(ProcessInfo.processInfo.systemUptime)")
                        fflush(stdout)
                        if self.tabs.isEnabled {
                            DispatchQueue.main.async { [weak self] in self?.closeActiveTab() }
                        } else {
                            self.coordinator?.requestLocalClose(self.ownerID, source: "command-w")
                        }
                        return true
                    }
                    if event.type == .keyDown,
                       event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                       event.charactersIgnoringModifiers?.lowercased() == "l",
                       self.focusChrome() {
                        // Let this very event reach Rune's on_key after moving
                        // first responder. A polled request could select-all
                        // again after the person has already begun typing.
                        return false
                    }
                    let slot = self.slotForResponder(window.firstResponder)
                    print("RUNE_CEF_NATIVE_EVENT slot=\(slot?.name ?? "chrome") id=\(slot?.browser?.id ?? -1) kind=\(event.type.rawValue) point=\(event.locationInWindow) responder=\(String(describing: window.firstResponder))")
                    fflush(stdout)
                    DispatchQueue.main.async { [weak self, weak window] in
                        guard let self, let window else { return }
                        let after = self.slotForResponder(window.firstResponder)
                        if let after, after.tabID == self.tabs.activeID, after.container?.isConcealed == false {
                            self.activeSlotName = after.name
                            self.nativePageFocusPending = true
                        }
                        print("RUNE_CEF_RESPONDER_AFTER slot=\(after?.name ?? "chrome") id=\(after?.browser?.id ?? -1) responder=\(String(describing: window.firstResponder))")
                        fflush(stdout)
                    }
                }
                return false
            }
            return consumed ? nil : event
        }
    }

    private func slot(for browser: CefBrowser) -> PaneSlot? {
        slots.first { $0.browser?.id == browser.id }
    }

    private func selectedTabSlots() -> [PaneSlot] {
        guard let activeID = tabs.activeID else { return slots }
        return slots.filter { $0.tabID == activeID }
    }

    private func selectedSlot(named name: String) -> PaneSlot? {
        selectedTabSlots().first { $0.name == name }
    }

    func browser(_ browser: CefBrowser, didChangeURL url: URL?) {
        guard let slot = slot(for: browser), slot.lastURL != url else { return }
        slot.lastURL = url
        slot.navigationError = ""
        slot.failedNavigationURL = nil
        slot.pageNotice = ""
        slot.documentEpoch &+= 1
        invalidateAuth(slot: slot, reason: "navigation")
        invalidateDialogs(slot: slot, reason: "navigation")
        recordNavigationState(slot: slot)
    }

    func browser(_ browser: CefBrowser, didReceiveAuthChallenge challenge: CefAuthChallenge,
                 callback: CefAuthCallback) -> Bool {
        guard let slot = slot(for: browser) else { return false }
        let window = NSApp.keyWindow ?? slot.container?.window
        let receiptOwnerID = coordinator?.ownerID(for: window)
        let responder = window?.firstResponder
        let request = PendingAuthRequest(
            browserID: browser.id, epoch: slot.documentEpoch, challenge: challenge,
            origin: challenge.origin, window: window, responder: responder,
            appActive: NSApp.isActive, windowKey: window?.isKeyWindow ?? false
        ) { credentials in
            if let username = credentials.0, let password = credentials.1 {
                callback.continue(username: username, password: password)
            } else {
                callback.cancel()
            }
        }
        slot.pendingAuth.append(request)
        let loggedOrigin = String(request.origin.prefix(512))
        let loggedHost = String(challenge.host.prefix(512))
        let loggedRealm = String(challenge.realm.prefix(512))
        let loggedScheme = String(challenge.scheme.prefix(128))
        logDialogMarker("RUNE_CEF_AUTH_RECEIVED", fields: [
            "slot": slot.name, "browser_id": browser.id, "epoch": request.epoch,
            "request_id": request.id.uuidString, "origin": loggedOrigin,
            "host": loggedHost, "port": challenge.port, "realm": loggedRealm,
            "scheme": loggedScheme, "is_proxy": challenge.isProxy,
            "app_active": request.receivedAppActive, "window_key": request.receivedWindowKey,
            "receipt_owner_id": receiptOwnerID.map { $0 as Any } ?? NSNull(),
            "responder": String(describing: responder)
        ])
        DispatchQueue.main.async { [weak self, weak request, weak window, weak responder] in
            guard let self, let request else { return }
            self.logDialogMarker("RUNE_CEF_AUTH_FOCUS_CHECK", fields: [
                "slot": slot.name, "browser_id": request.browserID, "epoch": request.epoch,
                "request_id": request.id.uuidString,
                "receipt_owner_id": receiptOwnerID.map { $0 as Any } ?? NSNull(),
                "key_owner_id_before": receiptOwnerID.map { $0 as Any } ?? NSNull(),
                "key_owner_id_after": self.coordinator?.ownerID(for: NSApp.keyWindow).map { $0 as Any } ?? NSNull(),
                "app_active_before": request.receivedAppActive, "app_active_after": NSApp.isActive,
                "window_key_before": request.receivedWindowKey, "window_key_after": window?.isKeyWindow ?? false,
                "same_responder": window?.firstResponder === responder,
                "responder_before": String(describing: responder),
                "responder_after": String(describing: window?.firstResponder)
            ])
        }
        return true
    }

    func browser(_ browser: CefBrowser, runJSDialog dialog: CefJSDialog,
                 callback: CefJSDialogCallback) -> Bool {
        guard let slot = slot(for: browser) else { return true }
        let kind: PendingDialogKind
        switch dialog.kind {
        case .alert: kind = .alert
        case .confirm: kind = .confirm
        case .prompt: kind = .prompt
        }
        enqueueDialog(slot: slot, browser: browser, kind: kind, origin: dialog.origin,
                      message: dialog.message, defaultPromptText: dialog.defaultPromptText) { accepted, promptText in
            callback.continue(success: accepted, userInput: promptText)
        }
        return true
    }

    func browser(_ browser: CefBrowser, decideWindowOpenFor request: CefWindowOpenRequest) -> CefWindowOpenAction {
        guard let slot = slot(for: browser) else { return .deny }
        // Native popups would bypass this shell's page ownership and close flow.
        // Keep NAV-05 open until managed tabs/windows exist; make the refusal visible.
        slot.pageNotice = "New windows are not available in this test window."
        logDialogMarker("RUNE_CEF_WINDOW_OPEN_BLOCKED", fields: [
            "slot": slot.name, "browser_id": browser.id,
            "disposition": String(describing: request.disposition), "user_gesture": request.userGesture
        ])
        return .deny
    }

    func browser(_ browser: CefBrowser, decidePolicyForDownload download: CefDownload, suggestedName: String) -> CefDownloadDecision {
        guard let slot = slot(for: browser), !slot.closing else { return .deny }
        guard let downloadStore else {
            slot.pageNotice = "The test downloads folder is unavailable."
            return .deny
        }
        do {
            let destination = try downloadStore.destination(browserID: browser.id, downloadID: download.id, suggestedName: suggestedName)
            slot.pageNotice = "Download started in the test downloads folder."
            logDialogMarker("RUNE_CEF_DOWNLOAD_STARTED", fields: [
                "slot": slot.name, "browser_id": browser.id, "download_id": download.id,
                "destination": destination.path
            ])
            return .allow(destination: destination)
        } catch {
            slot.pageNotice = "The test downloads folder is unavailable."
            return .deny
        }
    }

    func browser(_ browser: CefBrowser, downloadDidProgress download: CefDownload) {
        guard let slot = slot(for: browser),
              let destination = downloadStore?.lookup(browserID: browser.id, downloadID: download.id) else { return }
        if download.isCanceled { slot.pageNotice = "Download stopped." }
        else if download.isComplete { slot.pageNotice = "Download saved in the test downloads folder." }
        else { slot.pageNotice = "Downloading · \(download.receivedBytes) bytes" }
        if download.isComplete || download.isCanceled {
            logDialogMarker("RUNE_CEF_DOWNLOAD_FINISHED", fields: [
                "slot": slot.name, "browser_id": browser.id, "download_id": download.id,
                "complete": download.isComplete, "cancelled": download.isCanceled,
                "received_bytes": download.receivedBytes, "destination": destination.path
            ])
        }
    }

    func browser(_ browser: CefBrowser, runBeforeUnloadDialog message: String, isReload: Bool,
                 callback: CefJSDialogCallback) -> Bool {
        guard let slot = slot(for: browser) else { return true }
        enqueueDialog(slot: slot, browser: browser, kind: .beforeUnload,
                      origin: browser.url?.absoluteString ?? "", message: message,
                      defaultPromptText: isReload ? "reload" : "leave") { accepted, _ in
            callback.continue(success: accepted)
        }
        return true
    }

    func browserDidResetDialogState(_ browser: CefBrowser) {
        guard let slot = slot(for: browser) else { return }
        slot.documentEpoch &+= 1
        // CEF can reset JavaScript-dialog state without replacing the document. Auth requests
        // remain valid until explicit navigation/reload/close or a committed URL change.
        invalidateDialogs(slot: slot, reason: "cef-reset")
    }

    private func enqueueDialog(slot: PaneSlot, browser: CefBrowser, kind: PendingDialogKind,
                               origin: String, message: String, defaultPromptText: String = "",
                               completion: @escaping @MainActor (Bool, String?) -> Void) {
        let window = NSApp.keyWindow ?? slot.container?.window
        let receiptOwnerID = coordinator?.ownerID(for: window)
        let responder = window?.firstResponder
        let request = PendingPageDialog(
            browserID: browser.id, epoch: slot.documentEpoch, kind: kind, origin: origin, message: message,
            defaultPromptText: defaultPromptText, window: window, responder: responder,
            appActive: NSApp.isActive, windowKey: window?.isKeyWindow ?? false,
            responderDescription: String(describing: responder), completion: completion
        )
        slot.pendingDialogs.append(request)
        logDialogMarker("RUNE_CEF_DIALOG_RECEIVED", fields: [
            "slot": slot.name, "browser_id": browser.id, "epoch": request.epoch,
            "request_id": request.id.uuidString, "kind": request.kind.rawValue,
            "origin": request.origin, "app_active": request.receivedAppActive,
            "window_key": request.receivedWindowKey,
            "receipt_owner_id": receiptOwnerID.map { $0 as Any } ?? NSNull(),
            "responder": request.receivedResponderDescription
        ])
        requestPeerSelectionSnapshot(request: request, excluding: slot, phase: "receipt")
        DispatchQueue.main.async { [weak self, weak request, weak window, weak responder] in
            guard let self, let request else { return }
            let currentResponder = window?.firstResponder
            self.logDialogMarker("RUNE_CEF_DIALOG_FOCUS_CHECK", fields: [
                "slot": slot.name, "browser_id": request.browserID, "epoch": request.epoch,
                "request_id": request.id.uuidString,
                "receipt_owner_id": receiptOwnerID.map { $0 as Any } ?? NSNull(),
                "key_owner_id_before": receiptOwnerID.map { $0 as Any } ?? NSNull(),
                "key_owner_id_after": self.coordinator?.ownerID(for: NSApp.keyWindow).map { $0 as Any } ?? NSNull(),
                "app_active_before": request.receivedAppActive, "app_active_after": NSApp.isActive,
                "window_key_before": request.receivedWindowKey, "window_key_after": window?.isKeyWindow ?? false,
                "same_responder": currentResponder === responder,
                "responder_before": request.receivedResponderDescription,
                "responder_after": String(describing: currentResponder)
            ])
            self.requestPeerSelectionSnapshot(request: request, excluding: slot, phase: "after")
        }
    }

    private func requestPeerSelectionSnapshot(request: PendingPageDialog, excluding slot: PaneSlot, phase: String) {
        let receiptWindow = NSApp.keyWindow ?? slot.container?.window
        let responderOwnerSlot = receiptWindow.flatMap { coordinator?.slotForResponder($0.firstResponder) }
        let visiblePeer = responderOwnerSlot.flatMap { pair in
            pair.slot !== slot && pair.owner.isVisiblePageSlot(pair.slot) ? pair.slot : nil
        } ?? selectedTabSlots().first {
            $0 !== slot && $0.browser != nil && $0.container?.isConcealed == false
        }
        guard let peer = visiblePeer,
              let browser = peer.browser else { return }
        let requestID = request.id.uuidString
        let script = """
            (() => {
              const e = document.activeElement;
              const selection = e && typeof e.selectionStart === 'number';
              console.log('RUNE_CEF_PEER_SELECTION ' + JSON.stringify({
                request_id: '\(requestID)', phase: '\(phase)',
                active_tag: e?.tagName || null, active_id: e?.id || null,
                selection_start: selection ? e.selectionStart : null,
                selection_end: selection ? e.selectionEnd : null
              }));
            })()
            """
        browser.executeJavaScript(script)
    }

    private func logDialogMarker(_ marker: String, fields: [String: Any]) {
        var fields = fields
        fields["owner_id"] = ownerID
        if fields["browser_id"] == nil, let name = fields["slot"] as? String,
           let slot = selectedSlot(named: name) { fields["tab_id"] = slot.tabID }
        if let browserID = fields["browser_id"] as? Int32,
           let slot = slots.first(where: { $0.browser?.id == browserID }) { fields["tab_id"] = slot.tabID }
        fields["monotonic_time"] = ProcessInfo.processInfo.systemUptime
        guard JSONSerialization.isValidJSONObject(fields),
              let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        print("\(marker) \(json)")
        fflush(stdout)
    }

    func pendingDialogMask() -> UInt32 {
        var mask: UInt32 = 0
        if let slot = selectedSlot(named: "left"),
           !slot.pendingDialogs.isEmpty || !slot.pendingAuth.isEmpty { mask |= 1 }
        if let slot = selectedSlot(named: "right"),
           !slot.pendingDialogs.isEmpty || !slot.pendingAuth.isEmpty { mask |= 2 }
        return mask
    }

    func reviewDialog(in slotName: String) {
        guard activePresentation == nil, activeAuthPresentation == nil,
              let slot = selectedSlot(named: slotName),
              let browser = slot.browser else { return }
        guard let request = slot.pendingDialogs.first else {
            reviewAuth(in: slot, browser: browser)
            return
        }
        guard request.browserID == browser.id, request.epoch == slot.documentEpoch,
              let window = slot.container?.window, window.isVisible else { return }

        let alert = NSAlert()
        if request.kind == .beforeUnload {
            let title: String
            if slot.closing { title = closingAll ? "Close the browser?" : "Close this page?" }
            else { title = request.defaultPromptText == "reload" ? "Reload this page?" : "Leave this page?" }
            alert.messageText = "\(title) · \(slot.name.capitalized) pane"
        } else {
            alert.messageText = "Page request · \(slot.name.capitalized) pane"
        }
        let origin = request.origin.isEmpty ? "Unknown origin" : request.origin
        alert.informativeText = "\(origin)\n\n\(request.message)"
        var promptField: NSTextField?
        switch request.kind {
        case .alert:
            alert.addButton(withTitle: "OK")
        case .confirm, .prompt:
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
            if request.kind == .prompt {
                let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
                field.stringValue = request.defaultPromptText
                alert.accessoryView = field
                promptField = field
            }
        case .beforeUnload:
            alert.addButton(withTitle: "Leave")
            alert.addButton(withTitle: "Stay")
        }

        let presentation = DialogPresentation(request: request, slotName: slot.name,
            alert: alert, promptField: promptField, window: window)
        activePresentation = presentation
        logDialogMarker("RUNE_CEF_DIALOG_REVIEW_OPENED", fields: [
            "slot": slot.name, "browser_id": browser.id, "epoch": request.epoch,
            "request_id": request.id.uuidString, "kind": request.kind.rawValue
        ])
        let presentationID = presentation.id
        let requestID = request.id
        let epoch = request.epoch
        let browserID = browser.id
        let selectedSlot = slot.name
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.finishDialogPresentation(slotName: selectedSlot, browserID: browserID, epoch: epoch,
                requestID: requestID, presentationID: presentationID, response: response)
        }
    }

    private func reviewAuth(in slot: PaneSlot, browser: CefBrowser) {
        guard activePresentation == nil, activeAuthPresentation == nil,
              let request = slot.pendingAuth.first, request.browserID == browser.id,
              let window = slot.container?.window, window.isVisible else { return }
        let challenge = request.challenge
        let alert = NSAlert()
        alert.messageText = "Sign in · \(slot.name.capitalized) pane"
        let realmText = String(challenge.realm.prefix(512))
        let originText = String(request.origin.prefix(512))
        let hostText = String(challenge.host.prefix(512))
        let realm = realmText.isEmpty ? "" : "\nRealm: \(realmText)"
        alert.informativeText = "Origin: \(originText)\nHost: \(hostText):\(challenge.port)\(realm)"
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 58))
        let username = NSTextField(frame: NSRect(x: 0, y: 32, width: 300, height: 24))
        username.placeholderString = "Username"
        username.setAccessibilityLabel("Username")
        let password = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        password.placeholderString = "Password"
        password.setAccessibilityLabel("Password")
        accessory.addSubview(username)
        accessory.addSubview(password)
        alert.accessoryView = accessory
        let presentation = AuthPresentation(request: request, slotName: slot.name, alert: alert,
                                            usernameField: username, passwordField: password)
        activeAuthPresentation = presentation
        logDialogMarker("RUNE_CEF_AUTH_REVIEW_OPENED", fields: [
            "slot": slot.name, "browser_id": browser.id, "epoch": request.epoch,
            "request_id": request.id.uuidString
        ])
        let presentationID = presentation.id
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.finishAuthPresentation(slotName: slot.name, browserID: browser.id, epoch: request.epoch,
                                         requestID: request.id, presentationID: presentationID,
                                         accepted: response == .alertFirstButtonReturn)
        }
        window.makeFirstResponder(username)
    }

    private func finishAuthPresentation(slotName: String, browserID: Int32, epoch: UInt64,
                                        requestID: UUID, presentationID: UUID, accepted: Bool) {
        guard let presentation = activeAuthPresentation, presentation.id == presentationID,
              presentation.slotName == slotName, presentation.browserID == browserID,
              presentation.epoch == epoch, presentation.requestID == requestID,
              let slot = slots.first(where: { $0.browser?.id == browserID }),
              let browser = slot.browser, browser.id == browserID,
              let index = slot.pendingAuth.firstIndex(where: { $0.id == requestID && $0.browserID == browserID && $0.epoch == epoch })
        else { return }
        let request = slot.pendingAuth.remove(at: index)
        let username = presentation.usernameField.stringValue
        let password = presentation.passwordField.stringValue
        presentation.usernameField.stringValue = ""
        presentation.passwordField.stringValue = ""
        activeAuthPresentation = nil
        let credentials: (String?, String?) = accepted && !username.isEmpty ? (username, password) : (nil, nil)
        request.completion.resolve(credentials)
        logDialogMarker("RUNE_CEF_AUTH_REVIEWED", fields: [
            "slot": slotName, "browser_id": browserID, "epoch": epoch,
            "request_id": requestID.uuidString, "accepted": credentials.0 != nil
        ])
        restoreAuthReceiptFocus(request: request)
    }

    private func restoreAuthReceiptFocus(request: PendingAuthRequest) {
        restoreReceiptFocus(browserID: request.browserID, epoch: request.epoch, requestID: request.id,
                            window: request.receiptWindow, responder: request.receiptResponder,
                            marker: "RUNE_CEF_AUTH_FOCUS_RETURN", includeSlot: false)
    }

    private func invalidateAuth(slot: PaneSlot, reason: String) {
        guard !slot.pendingAuth.isEmpty else { return }
        let requests = slot.pendingAuth
        slot.pendingAuth.removeAll()
        let presentation = activeAuthPresentation.flatMap { $0.browserID == slot.browser?.id ? $0 : nil }
        let abortPresentation = presentation.map { active in requests.contains(where: { $0.id == active.requestID }) } ?? false
        if abortPresentation, let presentation {
            activeAuthPresentation = nil
            presentation.usernameField.stringValue = ""
            presentation.passwordField.stringValue = ""
            let sheet = presentation.alert.window
            sheet.sheetParent?.endSheet(sheet, returnCode: .abort)
            sheet.orderOut(nil)
        }
        for request in requests {
            let cancelled = request.completion.resolve((nil, nil))
            logDialogMarker("RUNE_CEF_AUTH_INVALIDATED", fields: [
                "slot": slot.name, "browser_id": request.browserID, "epoch": request.epoch,
                "request_id": request.id.uuidString, "reason": reason,
                "sheet_aborted": abortPresentation && presentation?.requestID == request.id,
                "cancelled": cancelled
            ])
        }
    }

    private func finishDialogPresentation(slotName: String, browserID: Int32, epoch: UInt64,
                                          requestID: UUID, presentationID: UUID, response: NSApplication.ModalResponse) {
        guard let presentation = activePresentation, presentation.id == presentationID,
              presentation.slotName == slotName, presentation.browserID == browserID,
              presentation.epoch == epoch, presentation.requestID == requestID,
              let slot = slots.first(where: { $0.browser?.id == browserID }),
              let browser = slot.browser, browser.id == browserID, slot.documentEpoch == epoch,
              let index = slot.pendingDialogs.firstIndex(where: { $0.id == requestID && $0.browserID == browserID && $0.epoch == epoch })
        else { return }

        let request = slot.pendingDialogs.remove(at: index)
        let completion = request.completion
        request.completion = nil // Remove the retained callback before resolving it; CEF can reenter.
        activePresentation = nil
        let accepted = response == .alertFirstButtonReturn
        let promptText = request.kind == .prompt && accepted ? presentation.promptField?.stringValue : nil
        var closeCancelled = false
        if request.kind == .beforeUnload && !accepted && slot.closing {
            slot.closing = false
            let cancelledSequence = closeSequence.cancel(browserID)
            closeCancelled = cancelledSequence
            if cancelledSequence, closeOrigin == .globalQuit {
                closeOrigin = nil
                closingAllTabs = false
                closingTabs.removeAll()
                coordinator?.globalOwnerStayed(ownerID)
            } else if cancelledSequence, closeOrigin == .window {
                closeOrigin = nil
                closingAllTabs = false
                closingTabs.removeAll()
                coordinator?.localOwnerStayed(ownerID)
            } else if cancelledSequence, let tabID = closeTargetTabID {
                closeTargetTabID = nil
                closingTabs.remove(tabID)
                pendingGlobalQuitAfterTabClose = false
                coordinator?.finishTabClose(ownerID, stayed: true)
            } else if cancelledSequence && closingAllTabs {
                closingAllTabs = false
                closingTabs.removeAll()
            }
            logDialogMarker("RUNE_CEF_CLOSE_CANCELLED", fields: [
                "slot": slotName, "browser_id": browserID, "request_id": requestID.uuidString,
                "window_close_cancelled": cancelledSequence, "tabs_state": tabsState()
            ])
        }
        logDialogMarker("RUNE_CEF_DIALOG_REVIEWED", fields: [
            "slot": slotName, "browser_id": browserID, "epoch": epoch,
            "request_id": requestID.uuidString, "kind": request.kind.rawValue, "accepted": accepted
        ])
        completion?(accepted, promptText)
        // Staying cancels the current close sequence and any app-close request
        // that was queued behind a tab-close attempt.
        if closeCancelled {
            closeEverythingAfterSequence = false
            pendingGlobalQuitAfterTabClose = false
        }
        restoreReceiptFocus(request: request)
    }

    private func restoreReceiptFocus(request: PendingPageDialog) {
        restoreReceiptFocus(browserID: request.browserID, epoch: request.epoch, requestID: request.id,
                            window: request.receiptWindow, responder: request.receiptResponder,
                            marker: "RUNE_CEF_DIALOG_FOCUS_RETURN", includeSlot: true)
    }

    private func restoreReceiptFocus(browserID: Int32, epoch: UInt64, requestID: UUID,
                                     window: NSWindow?, responder: NSResponder?, marker: String,
                                     includeSlot: Bool) {
        DispatchQueue.main.async { [weak self, weak window, weak responder] in
            guard let self else { return }
            let appActive = NSApp.isActive
            let windowKey = window?.isKeyWindow ?? false
            var restored = false
            var skipReason: String?
            if !appActive {
                skipReason = "app-inactive"
            } else if !windowKey {
                skipReason = "window-not-key"
            } else if let window, let view = responder as? NSView, view.window === window,
                      view.isHiddenOrHasHiddenAncestor
                        || self.coordinator?.slotForResponder(view).map({ !$0.owner.isVisiblePageSlot($0.slot) }) == true {
                skipReason = "receipt-view-hidden"
            } else if let window, let responder, window.firstResponder === responder {
                restored = true
                skipReason = "already-restored"
            } else if window == nil || responder == nil {
                skipReason = "receipt-target-gone"
            } else if let window, let view = responder as? NSView,
                      view.window === window, view.acceptsFirstResponder {
                restored = window.makeFirstResponder(view)
                skipReason = restored ? "restored" : "make-first-responder-refused"
            } else {
                skipReason = "receipt-view-unavailable"
            }
            let sameResponder = window?.firstResponder === responder
            var fields: [String: Any] = [
                "browser_id": browserID, "epoch": epoch,
                "request_id": requestID.uuidString, "restored": restored,
                "same_responder": sameResponder, "skip_reason": skipReason ?? "none",
                "app_active": appActive, "window_key": windowKey
            ]
            if includeSlot {
                fields["slot"] = self.slots.first(where: { $0.browser?.id == browserID })?.name ?? "closed"
            }
            self.logDialogMarker(marker, fields: fields)
        }
    }

    private func invalidateDialogs(slot: PaneSlot, reason: String) {
        guard !slot.pendingDialogs.isEmpty else { return }
        let requests = slot.pendingDialogs
        slot.pendingDialogs.removeAll()
        for request in requests { request.completion = nil }
        let presentation = activePresentation.flatMap { $0.browserID == slot.browser?.id ? $0 : nil }
        let abortPresentation = presentation.map { active in requests.contains(where: { $0.id == active.requestID }) } ?? false
        if abortPresentation, let presentation {
            activePresentation = nil
            let sheet = presentation.alert.window
            sheet.sheetParent?.endSheet(sheet, returnCode: .abort)
            sheet.orderOut(nil)
        }
        for request in requests {
            logDialogMarker("RUNE_CEF_DIALOG_INVALIDATED", fields: [
                "slot": slot.name, "browser_id": request.browserID, "epoch": request.epoch,
                "request_id": request.id.uuidString, "kind": request.kind.rawValue,
                "reason": reason, "sheet_aborted": abortPresentation && presentation?.requestID == request.id
            ])
        }
    }

    fileprivate func slotForResponder(_ responder: NSResponder?) -> PaneSlot? {
        guard let responder = responder as? NSView else { return nil }
        return slots.first { slot in
            guard let host = slot.container else { return false }
            return responder === host || responder.isDescendant(of: host)
        }
    }

    private func logViewport(slot: PaneSlot, browser: CefBrowser, host: NSView) {
        let hostBounds = host.bounds
        let browserFrame = browser.nativeView?.frame ?? .zero
        let signature = String(format: "host=%.1f,%.1f,%.1f,%.1f browser=%.1f,%.1f,%.1f,%.1f",
            hostBounds.origin.x, hostBounds.origin.y, hostBounds.width, hostBounds.height,
            browserFrame.origin.x, browserFrame.origin.y, browserFrame.width, browserFrame.height)
        guard signature != slot.lastViewport else { return }
        slot.lastViewport = signature
        print("RUNE_CEF_VIEWPORT tab_id=\(slot.tabID) slot=\(slot.name) id=\(browser.id) \(signature)")
        fflush(stdout)
    }

    func browser(_ browser: CefBrowser, didChangeLoading loading: Bool, canGoBack: Bool, canGoForward: Bool) {
        guard let slot = slot(for: browser) else { return }
        recordNavigationState(slot: slot)
        if !loading {
            print("RUNE_CEF_LOAD_DONE slot=\(slot.name) id=\(browser.id)")
            fflush(stdout)
            auditAccessibility(slot: slot, reason: "load", attempt: 0)
        }
    }

    private func auditAccessibility(slot: PaneSlot, reason: String, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak slot] in
            guard let self, let slot, let host = slot.container else { return }
            let isOrdinaryLoad = reason == "load"
            let audit = self.recordAccessibilityAudit(slot: slot, host: host, reason: reason)
            let complete = !isOrdinaryLoad || ["native_has_page_button", "combined_contains_this_host_page_button",
                "combined_has_rune_button", "page_hit_test", "rune_hit_test", "content_view_preserved",
                "page_parent_chain", "rune_parent_chain"].allSatisfy { audit[$0] as? Bool == true }
            if !complete && attempt < 9 { self.auditAccessibility(slot: slot, reason: reason, attempt: attempt + 1) }
        }
    }

    @discardableResult
    private func recordAccessibilityAudit(slot: PaneSlot, host: NSView, reason: String) -> [String: Any] {
        var audit = CrabAXAudit(host) as [String: Any]
        audit["slot"] = slot.name
        audit["owner_id"] = ownerID
        audit["tab_id"] = slot.tabID
        audit["browser_id"] = slot.browser?.id ?? -1
        audit["reason"] = reason
        audit["pending_request_ids"] = slot.pendingDialogs.map { $0.id.uuidString }
        audit["pending_count"] = slot.pendingDialogs.count
        audit["document_epoch"] = slot.documentEpoch
        if let data = try? JSONSerialization.data(withJSONObject: audit, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            print("RUNE_CEF_AX_AUDIT \(json)")
            fflush(stdout)
        }
        return audit
    }

    func browser(_ browser: CefBrowser, didReceiveConsoleMessage message: String, level: CefLogSeverity,
                 source: String, line: Int) {
        guard message.hasPrefix("RUNE_CEF_") else { return }
        guard let slot = slot(for: browser) else { return }
        let payload = String(message.drop(while: { !$0.isWhitespace })).trimmingCharacters(in: .whitespaces)
        if message == "RUNE_CEF_FIXTURE_READY" {
            print("RUNE_CEF_FIXTURE_READY slot=\(slot.name) id=\(browser.id)")
        } else if message.hasPrefix("RUNE_CEF_INPUT ") || message.hasPrefix("RUNE_CEF_CLICK ") {
            let marker = message.hasPrefix("RUNE_CEF_INPUT ") ? "RUNE_CEF_INPUT" : "RUNE_CEF_CLICK"
            printEnrichedPageMarker(marker, payload: payload, slot: slot, browser: browser)
        } else if let marker = ["RUNE_CEF_PEER_SELECTION", "RUNE_CEF_DIALOG_RESULT",
                               "RUNE_CEF_DIALOG_TRIGGER", "RUNE_CEF_DIALOG_SCHEDULED"]
            .first(where: { message.hasPrefix("\($0) ") }) {
            printEnrichedPageMarker(marker, payload: payload, slot: slot, browser: browser)
        } else {
            print("RUNE_CEF_PAGE_CONSOLE slot=\(slot.name) id=\(browser.id) message=\(message)")
        }
        fflush(stdout)
    }

    private func printEnrichedPageMarker(_ marker: String, payload: String, slot: PaneSlot, browser: CefBrowser) {
        guard let data = payload.data(using: .utf8),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        object["slot"] = slot.name
        object["owner_id"] = ownerID
        object["tab_id"] = slot.tabID
        object["browser_id"] = browser.id
        guard let enriched = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let json = String(data: enriched, encoding: .utf8) else { return }
        print("\(marker) \(json)")
    }

    func browser(_ browser: CefBrowser, didFailLoad code: Int, errorText: String, failedURL: String) {
        let slot = slot(for: browser)
        if code != -3 {
            slot?.navigationError = "Could not load \(failedURL): \(errorText) (\(code))"
            slot?.failedNavigationURL = failedURL
        }
        if let slot { recordNavigationState(slot: slot) }
        print("RUNE_CEF_LOAD_FAILED slot=\(slot?.name ?? "unknown") id=\(browser.id) code=\(code) error=\(errorText)")
        fflush(stdout)
    }

    func browserDidClose(_ browser: CefBrowser) {
        guard let slot = slot(for: browser) else { return }
        let browserID = browser.id
        slot.documentEpoch &+= 1
        invalidateAuth(slot: slot, reason: "close")
        invalidateDialogs(slot: slot, reason: "close")
        if slot.hasAXBridge, let host = slot.container {
            let clean = CrabAXRemove(host)
            print("RUNE_CEF_AX_BRIDGE_REMOVED slot=\(slot.name) id=\(browserID) clean=\(clean)")
            slot.hasAXBridge = false
        }
        if let host = slot.container { recordAccessibilityAudit(slot: slot, host: host, reason: "close") }
        slot.container?.removeFromSuperview()
        slot.container = nil
        slot.browser = nil
        slot.closing = false
        let closedTabID = slot.tabID
        finishFailedTabCreationIfReady(closedTabID)
        let nextClose = closeSequence.didClose(browserID)
        print("RUNE_CEF_SLOT_CLOSED slot=\(slot.name) id=\(browserID) t=\(ProcessInfo.processInfo.systemUptime)")
        fflush(stdout)
        for survivor in slots where survivor.browser != nil {
            auditAccessibility(slot: survivor, reason: "peer-closed", attempt: 0)
        }
        let closedTabBrowsers = slots.filter { $0.tabID == closedTabID }
        if !closedTabBrowsers.isEmpty && closedTabBrowsers.allSatisfy({ $0.browser == nil }) {
            let wasSelected = tabs.activeID == closedTabID
            let wasTargetTabClose = closeTargetTabID == closedTabID
            if wasTargetTabClose { closeTargetTabID = nil }
            closingTabs.remove(closedTabID)
            slots.removeAll { $0.tabID == closedTabID }
            activePaneByTab.removeValue(forKey: closedTabID)
            let selected = tabs.remove(closedTabID)
            logDialogMarker("RUNE_CEF_TAB_CLOSED", fields: ["tab_id": closedTabID,
                "remaining_tab_ids": tabs.ids, "active_tab_id": selected.map { $0 as Any } ?? NSNull()])
            // Leaving the selected group reveals its fallback. Removing a
            // background group preserves the current editor and first responder.
            if wasSelected, let selected { _ = selectTab(selected) }
            if closeEverythingAfterSequence && !closeSequence.isActive {
                closeEverythingAfterSequence = false
                requestClose(globalQuit: pendingGlobalQuitAfterTabClose)
                pendingGlobalQuitAfterTabClose = false
            } else if wasTargetTabClose && slots.contains(where: { $0.browser != nil }) {
                coordinator?.finishTabClose(ownerID)
            }
        }
        if let nextClose, let next = slots.first(where: { $0.browser?.id == nextClose }) {
            close(slot: next)
        }
        if slots.allSatisfy({ $0.browser == nil }) { finishRuntimeIfEmpty() }
    }

    func browserDidGainFocus(_ browser: CefBrowser) {
        let slot = slot(for: browser)
        if let slot, slot.tabID == tabs.activeID, slot.container?.isConcealed == false,
           slotForResponder(slot.container?.window?.firstResponder) === slot {
            activeSlotName = slot.name
            activePaneByTab[slot.tabID] = slot.name
            nativePageFocusPending = true
        }
        print("RUNE_CEF_FOCUS_GAINED slot=\(slot?.name ?? "unknown") id=\(browser.id)")
        fflush(stdout)
    }

    func browser(_ browser: CefBrowser, handleKeyEvent event: CefKeyEvent, isBeforePage: Bool) -> Bool {
        let slot = slot(for: browser)
        print("RUNE_CEF_KEY slot=\(slot?.name ?? "unknown") id=\(browser.id) phase=\(event.phase) beforePage=\(isBeforePage) nativeCode=\(event.nativeKeyCode) editable=\(event.isEditableFieldFocused)")
        fflush(stdout)
        return false
    }

    func closeLeft() {
        guard let slot = selectedSlot(named: "left") else { return }
        close(slot: slot)
    }

    func reviewLeft() { reviewDialog(in: "left") }
    func reviewRight() { reviewDialog(in: "right") }

    func toggleHideLeft() {
        guard let slot = selectedSlot(named: "left"), let host = slot.container else { return }
        logVisibilityState(slot: slot, host: host, phase: "before-toggle")
        host.isConcealed.toggle()
        if host.isConcealed, let window = host.window,
           slotForResponder(window.firstResponder) === slot {
            // Hiding is deliberate; a concealed page must not retain keyboard input.
            slot.browser?.setFocus(false)
            let peer = selectedTabSlots().first { $0 !== slot && !$0.closing && $0.browser != nil && $0.container?.isConcealed == false }
            window.makeFirstResponder(nil)
            peer?.browser?.setFocus(true)
            if let peer { activePaneByTab[peer.tabID] = peer.name; activeSlotName = peer.name }
        }
        NSAccessibility.post(element: host, notification: .layoutChanged)
        if let root = host.superview {
            NSAccessibility.post(element: root, notification: .layoutChanged)
        }
        logVisibilityState(slot: slot, host: host, phase: "after-toggle")
        print("RUNE_CEF_SLOT_VISIBILITY slot=\(slot.name) id=\(slot.browser?.id ?? -1) hidden=\(host.isConcealed)")
        fflush(stdout)
        auditAccessibility(slot: slot, reason: host.isConcealed ? "hidden" : "shown", attempt: 0)
        for peer in selectedTabSlots() where peer !== slot && peer.browser != nil {
            auditAccessibility(slot: peer, reason: host.isConcealed ? "peer-hidden" : "peer-shown", attempt: 0)
        }
    }

    private func logVisibilityState(slot: PaneSlot, host: NSView, phase: String) {
        let nativeView = slot.browser?.nativeView
        print("RUNE_CEF_VISIBILITY_STATE slot=\(slot.name) id=\(slot.browser?.id ?? -1) phase=\(phase) hostHidden=\(host.isHidden) hostHiddenAncestor=\(host.isHiddenOrHasHiddenAncestor) nativeHidden=\(nativeView?.isHidden ?? true) nativeHiddenAncestor=\(nativeView?.isHiddenOrHasHiddenAncestor ?? true)")
        fflush(stdout)
    }

    func reloadLeft() {
        guard let slot = selectedSlot(named: "left") else { return }
        reload(slot: slot)
    }

    private func reload(slot: PaneSlot) {
        guard !slot.closing, let browser = slot.browser else { return }
        let browserID = browser.id
        let pending = slot.pendingDialogs.map { request in
            (request.id, request.browserID, request.epoch, request.kind.rawValue, request.completion)
        }
        if !pending.isEmpty || !slot.pendingAuth.isEmpty {
            slot.documentEpoch &+= 1
            let cancellationEpoch = slot.documentEpoch
            invalidateAuth(slot: slot, reason: "explicit-reload")
            invalidateDialogs(slot: slot, reason: "explicit-reload")
            for (requestID, requestBrowserID, epoch, kind, completion) in pending {
                guard slot.browser === browser, browser.id == browserID,
                      slot.documentEpoch == cancellationEpoch,
                      requestBrowserID == browserID, epoch < cancellationEpoch else { break }
                logDialogMarker("RUNE_CEF_DIALOG_EXPLICIT_RELOAD_RESOLVED", fields: [
                    "slot": slot.name, "browser_id": requestBrowserID, "epoch": epoch,
                    "request_id": requestID.uuidString, "kind": kind, "accepted": false
                ])
                completion?(false, nil)
            }
        }
        guard slot.browser === browser, browser.id == browserID else { return }
        print("RUNE_CEF_RELOAD_REQUESTED slot=\(slot.name) id=\(browser.id)")
        fflush(stdout)
        browser.reload()
    }

    private func activeNavigationSlot() -> PaneSlot? {
        let available = selectedTabSlots().filter { !$0.closing && $0.browser != nil && $0.container?.isConcealed == false }
        let selected = available.first { $0.name == activeSlotName } ?? available.first
        if let selected { activeSlotName = selected.name; activePaneByTab[selected.tabID] = selected.name }
        return selected
    }

    func navigationState() -> [String: Any] {
        let slot = activeNavigationSlot()
        let browser = slot?.browser
        return ["owner_id": ownerID, "slot": slot?.name ?? "", "tab_id": slot?.tabID ?? (tabs.activeID ?? 0),
                "url": slot?.failedNavigationURL ?? browser?.url?.absoluteString ?? "",
                "loading": browser?.isLoading ?? false, "can_go_back": browser?.canGoBack ?? false,
                "can_go_forward": browser?.canGoForward ?? false, "available": browser != nil,
                "error": slot?.navigationError ?? "", "notice": slot?.pageNotice ?? ""]
    }

    private func recordNavigationState(slot: PaneSlot) {
        guard let browser = slot.browser else { return }
        logDialogMarker("RUNE_CEF_NAVIGATION_STATE", fields: [
            "slot": slot.name, "browser_id": browser.id, "url": slot.failedNavigationURL ?? browser.url?.absoluteString ?? "",
            "loading": browser.isLoading, "can_go_back": browser.canGoBack,
            "can_go_forward": browser.canGoForward, "error": slot.navigationError
        ])
    }

    func takeNativePageFocus() -> Bool {
        defer { nativePageFocusPending = false }
        return nativePageFocusPending && selectedTabSlots().contains { slot in
            guard let window = slot.container?.window else { return false }
            return slotForResponder(window.firstResponder) === slot
        }
    }

    func focusChrome() -> Bool {
        guard let host = selectedTabSlots().compactMap({ $0.container }).first,
              let root = host.superview, let window = root.window,
              window.isKeyWindow, NSApp.isActive else { return false }
        let old = slotForResponder(window.firstResponder)
        old?.browser?.setFocus(false)
        let focused = window.makeFirstResponder(root)
        if focused { nativePageFocusPending = false }
        return focused
    }

    func selectPane(_ index: Int32) {
        guard let slot = selectedTabSlots().first(where: { $0.index == Int(index) }), !slot.closing,
              slot.browser != nil, slot.container?.isConcealed == false else { return }
        activeSlotName = slot.name
        activePaneByTab[slot.tabID] = slot.name
        slot.browser?.setFocus(true)
        print("RUNE_CEF_ACTIVE_PANE slot=\(slot.name) id=\(slot.browser?.id ?? -1)")
        fflush(stdout)
    }

    func navigate(_ address: String) -> Bool {
        guard let slot = activeNavigationSlot(), let browser = slot.browser,
              address.utf8.count <= 16_384, let url = URL(string: address),
              let scheme = url.scheme?.lowercased() else { return false }
        let web = ["http", "https"].contains(scheme) && url.host?.isEmpty == false
            && url.user == nil && url.password == nil
        let fixture = scheme == "file" && url.standardizedFileURL.path == ProcessInfo.processInfo.environment["CRAB_RUNE_FIXTURE"]
        guard web || fixture || address == "about:blank" else { return false }
        // Keep existing JavaScript requests pending until the requested navigation actually
        // commits or CEF explicitly resets them. Reload remains a distinct,
        // deliberate abandonment operation with its existing callback handling.
        slot.navigationError = ""
        slot.failedNavigationURL = nil
        slot.pageNotice = ""
        invalidateAuth(slot: slot, reason: "explicit-navigation")
        logDialogMarker("RUNE_CEF_NAVIGATION_REQUESTED", fields: [
            "slot": slot.name, "browser_id": browser.id, "url": url.absoluteString
        ])
        browser.load(url)
        browser.setFocus(true) // Explicit address submission returns editing to the selected page.
        return true
    }

    func navigationAction(_ action: Int32) {
        guard let slot = activeNavigationSlot(), let browser = slot.browser else { return }
        guard (action == 0 && browser.canGoBack) || (action == 1 && browser.canGoForward)
                || action == 2 || (action == 3 && browser.isLoading) else { return }
        slot.navigationError = ""
        slot.failedNavigationURL = nil
        switch action {
        case 0 where browser.canGoBack: browser.goBack()
        case 1 where browser.canGoForward: browser.goForward()
        case 2: reload(slot: slot)
        case 3 where browser.isLoading:
            invalidateAuth(slot: slot, reason: "stop-loading")
            browser.stopLoading()
        default: return
        }
        logDialogMarker("RUNE_CEF_NAVIGATION_ACTION", fields: [
            "slot": slot.name, "browser_id": browser.id, "action": action
        ])
    }

    func requestClose(globalQuit: Bool = false) {
        guard !closingAll else { return }
        if closeSequence.isActive {
            closeEverythingAfterSequence = true
            pendingGlobalQuitAfterTabClose = globalQuit
            return
        }
        beginCloseAll(globalQuit: globalQuit)
    }

    private func beginCloseAll(globalQuit: Bool) {
        guard !closingAll else { return }
        closeEverythingAfterSequence = false
        closeTargetTabID = nil
        closeOrigin = globalQuit ? .globalQuit : .window
        closingAllTabs = true
        closingTabs.formUnion(tabs.ids)
        let first = closeSequence.begin(slots.compactMap { $0.browser?.id })
        print("RUNE_CEF_CLOSE_REQUESTED")
        fflush(stdout)
        if let first, let slot = slots.first(where: { $0.browser?.id == first }) { close(slot: slot) }
        if slots.allSatisfy({ $0.browser == nil }) { finishRuntimeIfEmpty() }
    }

    func requestCloseAfterCurrentEvent() {
        DispatchQueue.main.async { [weak self] in self?.requestClose() }
    }

    func tabsSnapshot(_ buffer: UnsafeMutablePointer<UInt8>?, _ capacity: Int) -> Int {
        guard let buffer, capacity > 0,
              let data = try? JSONSerialization.data(withJSONObject: tabsState(), options: [.sortedKeys]),
              data.count <= capacity else { return 0 }
        data.copyBytes(to: buffer, count: data.count)
        return data.count
    }

    func testNativeWindowClose() {
        print("RUNE_CEF_NATIVE_CLOSE_TEST_CLICKED t=\(ProcessInfo.processInfo.systemUptime)")
        DispatchQueue.main.async { [weak self] in self?.nativeWindow?.performClose(nil) }
    }

    private func close(slot: PaneSlot) {
        guard let browser = slot.browser, !slot.closing else { return }
        slot.closing = true
        print("RUNE_CEF_SLOT_CLOSE_REQUESTED slot=\(slot.name) id=\(browser.id)")
        fflush(stdout)
        browser.close(force: false)
    }

    private func finishRuntimeIfEmpty() {
        guard !shutdownQueued else { return }
        shutdownQueued = true
        DispatchQueue.main.async { [self] in
            guard slots.allSatisfy({ $0.browser == nil }) else { shutdownQueued = false; return }
            if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
            inputMonitor = nil
            if let nativeWindow { CrabWindowRemoveCloseHandler(nativeWindow) }
            finished = true
            logDialogMarker("OWNER_DRAINED", fields: ["owner_id": ownerID,
                "window_number": nativeWindow.map { $0.windowNumber as Any } ?? NSNull(),
                "browser_ids": knownBrowserIDs])
            coordinator?.ownerDrained(ownerID)
        }
    }
}

@MainActor
private final class ProbeWindowCoordinator {
    private var lifetime = ProbeWindowLifetime()
    private var probes: [Int32: Probe] = [:]
    private var multiWindowMode: Bool
    private var localCloseOwners = Set<Int32>()
    private var tabDecisionOwners = Set<Int32>()
    private var nativeCloseOwners = Set<Int32>()
    private(set) var isShutdown = false

    init(multiWindowMode: Bool) {
        self.multiWindowMode = multiWindowMode
        if let initial = lifetime.reserveOwner() {
            probes[initial] = Probe(ownerID: initial, coordinator: self, multiWindowMode: multiWindowMode)
        }
    }

    func probe(_ ownerID: Int32) -> Probe? { probes[ownerID] }

    var ownedBrowserCount: Int { probes.values.reduce(0) { $0 + $1.slots.filter { $0.browser != nil }.count } }

    var hasGlobalQuitPending: Bool { lifetime.quitting }

    func cancelOwnerReservation(_ ownerID: Int32) { cancelReservation(ownerID) }

    func testNativeWindowClose(_ ownerID: Int32) { probes[ownerID]?.testNativeWindowClose() }

    func attach(ownerID: Int32, root: NSView) -> Bool {
        guard !isShutdown, let probe = probes[ownerID], !probe.finished else { return false }
        guard probe.attach(root: root) else {
            if !probe.abortFailedAttach() { cancelReservation(ownerID) }
            return false
        }
        guard lifetime.attachOwner(ownerID) else { return false }
        if lifetime.isGlobalCurrent(ownerID) {
            switch lifetime.globalOwnerAttached(ownerID) { case .close: probe.requestClose(globalQuit: true); default: break }
        }
        return true
    }

    func reserveWindow() -> Int32 {
        guard multiWindowMode, !isShutdown, let id = lifetime.reserveOwner() else { return 0 }
        probes[id] = Probe(ownerID: id, coordinator: self, multiWindowMode: multiWindowMode)
        return id
    }

    private func cancelReservation(_ id: Int32) {
        let step = lifetime.cancelReservation(id)
        probes[id]?.finished = true
        if lifetime.quitting { continueGlobal(step) }
        else { shutdownIfNoOwnersRemain() }
    }

    func nativeWindowClose(_ window: NSWindow) -> Bool {
        guard let ownerID = probes.first(where: { $0.value.nativeWindow === window })?.key,
              let probe = probes[ownerID] else { return true }
        guard !probe.finished else { return true }
        nativeCloseOwners.insert(ownerID)
        requestLocalClose(ownerID, source: "native-window-close")
        return false
    }

    func requestLocalClose(_ ownerID: Int32, source: String) {
        guard !isShutdown, let probe = probes[ownerID], !probe.finished else { return }
        logManagerMarker("OWNER_CLOSE_REQUESTED", ["owner_id": ownerID, "source": source,
            "window_number": probe.nativeWindow.map { $0.windowNumber as Any } ?? NSNull(),
            "browser_ids": probe.slots.compactMap { $0.browser?.id }])
        guard let ready = lifetime.requestLocalClose(ownerID) else { return }
        localCloseOwners.insert(ready)
        probe.requestClose(globalQuit: false)
    }

    func requestGlobalQuit(source: String) {
        guard !isShutdown else { return }
        let alreadyQuitting = lifetime.quitting
        let step = lifetime.beginGlobalQuit()
        if !alreadyQuitting {
            logManagerMarker("GLOBAL_QUIT_REQUESTED", ["source": source,
                "owner_ids": lifetime.stateRecords().map { $0.id }])
        }
        continueGlobal(step)
    }

    func beginTabClose(_ ownerID: Int32) -> Bool {
        guard let probe = probes[ownerID], !probe.finished,
              lifetime.beginLocalDecision(ownerID) else { return false }
        tabDecisionOwners.insert(ownerID)
        return true
    }

    func finishTabClose(_ ownerID: Int32, stayed: Bool = false) {
        guard tabDecisionOwners.remove(ownerID) != nil else { return }
        if stayed && lifetime.quitting {
            globalOwnerStayed(ownerID)
            return
        }
        let nextLocal = lifetime.finishLocalDecision(ownerID)
        if lifetime.quitting { continueGlobal(lifetime.continueGlobalQuit()) }
        else if let nextLocal { startLocalClose(nextLocal) }
    }

    func localOwnerStayed(_ ownerID: Int32) {
        localCloseOwners.remove(ownerID)
        if lifetime.quitting {
            globalOwnerStayed(ownerID)
        } else if let next = lifetime.localOwnerStayed(ownerID) {
            startLocalClose(next)
        }
    }

    func globalOwnerStayed(_ ownerID: Int32) {
        guard lifetime.quitting else { return }
        logManagerMarker("GLOBAL_QUIT_CANCELLED", ["owner_id": ownerID])
        localCloseOwners.remove(ownerID)
        tabDecisionOwners.remove(ownerID)
        let next = lifetime.cancelGlobalQuit(ownerID)
        if let next { startLocalClose(next) }
    }

    func ownerDrained(_ ownerID: Int32) {
        localCloseOwners.remove(ownerID)
        tabDecisionOwners.remove(ownerID)
        if nativeCloseOwners.remove(ownerID) != nil {
            DispatchQueue.main.async { [weak self] in self?.probes[ownerID]?.nativeWindow?.performClose(nil) }
        }
        if lifetime.quitting {
            continueGlobal(lifetime.globalOwnerDrained(ownerID))
        } else if let next = lifetime.localOwnerDrained(ownerID) {
            startLocalClose(next)
        } else {
            lifetime.markOwnerDrained(ownerID)
            shutdownIfNoOwnersRemain()
        }
    }

    func ownerWindow(_ ownerID: Int32) -> NSWindow? { probes[ownerID]?.nativeWindow }

    func ownerID(for window: NSWindow?) -> Int32? {
        guard let window else { return nil }
        return probes.first(where: { pair in
            let owner = pair.value
            return owner.nativeWindow === window || owner.slots.contains { $0.container?.window === window }
        })?.key
    }

    func slotForResponder(_ responder: NSResponder?) -> (owner: Probe, slot: PaneSlot)? {
        for owner in probes.values {
            if let slot = owner.slotForResponder(responder) { return (owner, slot) }
        }
        return nil
    }

    func requestFocusWindow(_ ownerID: Int32) -> Bool {
        guard !isShutdown, let window = probes[ownerID]?.nativeWindow, window.isVisible else { return false }
        window.makeKeyAndOrderFront(nil)
        return window.isKeyWindow
    }

    func lifecycleState(_ ownerID: Int32) -> Int32 {
        guard let probe = probes[ownerID] else { return 0 }
        return probe.finished ? 2 : probe.closingAll ? 1 : 0
    }

    func globalLifecycleState() -> Int32 {
        isShutdown ? 2 : lifetime.quitting ? 1 : 0
    }

    func windowsState() -> [String: Any] {
        let rows: [[String: Any]] = lifetime.stateRecords().map { record in
            let probe = probes[record.id]
            let fallbackTitle = "Crab Rune Probe · Window \(record.id)"
            return ["id": record.id,
                    "title": multiWindowMode ? fallbackTitle : (probe?.nativeWindow?.title ?? fallbackTitle),
                    "available": record.available,
                    "closing": record.closing,
                    "pending_count": probe?.pendingRequestCount ?? 0,
                    "key": probe?.nativeWindow?.isKeyWindow ?? false]
        }
        return ["enabled": multiWindowMode, "quitting": lifetime.quitting,
                "can_create": multiWindowMode && !isShutdown && lifetime.canCreate, "windows": rows]
    }

    func windowsSnapshot(_ buffer: UnsafeMutablePointer<UInt8>?, _ capacity: Int) -> Int {
        guard let buffer, capacity > 0,
              let data = try? JSONSerialization.data(withJSONObject: windowsState(), options: [.sortedKeys]),
              data.count <= capacity else { return 0 }
        data.copyBytes(to: buffer, count: data.count)
        return data.count
    }

    private func startLocalClose(_ ownerID: Int32) {
        guard let probe = probes[ownerID], !probe.finished else { return }
        localCloseOwners.insert(ownerID)
        probe.requestClose(globalQuit: false)
    }

    private func continueGlobal(_ step: ProbeWindowLifetime.GlobalStep) {
        switch step {
        case .close(let ownerID):
            guard let probe = probes[ownerID], !probe.finished else {
                continueGlobal(lifetime.globalOwnerDrained(ownerID)); return
            }
            probe.requestClose(globalQuit: true)
        case .wait: break
        case .finished: shutdownCEF()
        }
    }

    private func shutdownCEF() {
        guard !isShutdown, lifetime.quitting,
              lifetime.stateRecords().isEmpty,
              !lifetime.hasPendingCreation else { return }
        CefRuntime.shared.shutdown()
        isShutdown = true
        logManagerMarker("RUNE_CEF_SHUTDOWN_COMPLETE", [:])
    }

    private func shutdownIfNoOwnersRemain() {
        guard !isShutdown, !lifetime.quitting,
              lifetime.stateRecords().isEmpty, !lifetime.hasPendingCreation else { return }
        continueGlobal(lifetime.beginGlobalQuit())
    }

    private func logManagerMarker(_ marker: String, _ fields: [String: Any]) {
        var fields = fields
        fields["monotonic_time"] = ProcessInfo.processInfo.systemUptime
        guard JSONSerialization.isValidJSONObject(fields),
              let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        print("\(marker) \(json)")
        fflush(stdout)
    }
}

@_cdecl("crab_install_cef_application") @MainActor
public func installApplication() {
    if let log = ProcessInfo.processInfo.environment["CRAB_RUNE_LOG"] {
        freopen(log, "a", stdout)
        freopen(log, "a", stderr)
    }
    CEFApplication.install()
}

@_cdecl("crab_cef_application_is_preserved") @MainActor
public func applicationPreserved() -> Int32 { NSApp is CEFApplication ? 1 : 0 }

@_cdecl("crab_cef_start") @MainActor
public func startCEF() -> Int32 {
    let env = ProcessInfo.processInfo.environment
    guard let framework = env["CRAB_RUNE_CEF_FRAMEWORK"], let helper = env["CRAB_RUNE_CEF_HELPER"],
          let support = env["CRAB_RUNE_SUPPORT"] else { return 0 }
    var config = CefConfiguration.default
    config.frameworkDirectory = URL(fileURLWithPath: framework)
    config.browserSubprocessPath = URL(fileURLWithPath: helper)
    config.rootCachePath = URL(fileURLWithPath: support).appendingPathComponent("cef")
    config.logFile = URL(fileURLWithPath: support).appendingPathComponent("cef.log")
    config.safeStorage = .mockKeychain
    config.noSandbox = true
    config.remoteDebuggingPort = nil
    // CEF 148 otherwise presents Chromium's own login UI before the client's
    // authentication callback. Route challenges through our deliberate Review flow.
    config.extraCommandLineSwitches.updateValue(nil, forKey: "disable-chrome-login-prompt")
    do {
        let provenance = try verifiedBuildProvenance(env)
        try CefRuntime.shared.initialize(configuration: config)
        probeCoordinator = ProbeWindowCoordinator(multiWindowMode: env["CRAB_RUNE_WINDOWS"] == "1")
        CEFApplication.setTerminateHandler(probeTerminateHandler)
        print("RUNE_CEF_RUNTIME_READY cdp=off profile=incognito")
        print("RUNE_CEF_PROVENANCE \(provenance)")
        fflush(stdout)
        return 1
    } catch {
        print("RUNE_CEF_START_FAILED \(error)")
        fflush(stdout)
        return 0
    }
}

@_cdecl("crab_cef_attach") @MainActor
public func attachCEF(_ ownerID: Int32, _ pointer: UnsafeMutableRawPointer) -> Int32 {
    let root = Unmanaged<NSView>.fromOpaque(pointer).takeUnretainedValue()
    return probeCoordinator?.attach(ownerID: ownerID, root: root) == true ? 1 : 0
}

@_cdecl("crab_cef_request_close") @MainActor
public func closeCEF(_ ownerID: Int32) { probeCoordinator?.requestLocalClose(ownerID, source: "rune-close-window") }

@_cdecl("crab_cef_test_native_close") @MainActor
public func testNativeWindowClose(_ ownerID: Int32) { probeCoordinator?.testNativeWindowClose(ownerID) }

@_cdecl("crab_cef_close_left") @MainActor
public func closeLeftPane(_ ownerID: Int32) { probeCoordinator?.probe(ownerID)?.closeLeft() }

@_cdecl("crab_cef_toggle_hide_left") @MainActor
public func toggleHideLeftPane(_ ownerID: Int32) { probeCoordinator?.probe(ownerID)?.toggleHideLeft() }

@_cdecl("crab_cef_reload_left") @MainActor
public func reloadLeftPane(_ ownerID: Int32) { probeCoordinator?.probe(ownerID)?.reloadLeft() }

@_cdecl("crab_cef_pending_mask") @MainActor
public func pendingDialogMask(_ ownerID: Int32) -> UInt32 { probeCoordinator?.probe(ownerID)?.pendingDialogMask() ?? 0 }

@_cdecl("crab_cef_review_left") @MainActor
public func reviewLeftDialog(_ ownerID: Int32) { probeCoordinator?.probe(ownerID)?.reviewLeft() }

@_cdecl("crab_cef_review_right") @MainActor
public func reviewRightDialog(_ ownerID: Int32) { probeCoordinator?.probe(ownerID)?.reviewRight() }

@_cdecl("crab_cef_navigation_state") @MainActor
public func navigationState(_ ownerID: Int32, _ buffer: UnsafeMutablePointer<UInt8>?, _ capacity: Int) -> Int {
    guard let buffer, capacity > 0, let state = probeCoordinator?.probe(ownerID)?.navigationState(),
          let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]),
          data.count <= capacity else { return 0 }
    data.copyBytes(to: buffer, count: data.count)
    return data.count
}

@_cdecl("crab_cef_select_pane") @MainActor
public func selectNavigationPane(_ ownerID: Int32, _ index: Int32) { probeCoordinator?.probe(ownerID)?.selectPane(index) }

@_cdecl("crab_cef_tabs_state") @MainActor
public func tabsState(_ ownerID: Int32, _ buffer: UnsafeMutablePointer<UInt8>?, _ capacity: Int) -> Int {
    probeCoordinator?.probe(ownerID)?.tabsSnapshot(buffer, capacity) ?? 0
}

@_cdecl("crab_cef_new_tab") @MainActor
public func newTab(_ ownerID: Int32) -> Int32 { probeCoordinator?.probe(ownerID)?.newTab() ?? 0 }

@_cdecl("crab_cef_select_tab") @MainActor
public func selectTab(_ ownerID: Int32, _ tabID: Int32) -> Int32 { probeCoordinator?.probe(ownerID)?.selectTab(tabID) == true ? 1 : 0 }

@_cdecl("crab_cef_close_active_tab") @MainActor
public func closeActiveTab(_ ownerID: Int32) { probeCoordinator?.probe(ownerID)?.closeActiveTab() }

@_cdecl("crab_cef_navigate") @MainActor
public func navigateToAddress(_ ownerID: Int32, _ address: UnsafePointer<CChar>?) -> Int32 {
    guard let address, let value = String(validatingCString: address) else { return 0 }
    return probeCoordinator?.probe(ownerID)?.navigate(value) == true ? 1 : 0
}

@_cdecl("crab_cef_navigation_action") @MainActor
public func performNavigationAction(_ ownerID: Int32, _ action: Int32) { probeCoordinator?.probe(ownerID)?.navigationAction(action) }

@_cdecl("crab_cef_take_native_page_focus") @MainActor
public func takeNativePageFocus(_ ownerID: Int32) -> Int32 { probeCoordinator?.probe(ownerID)?.takeNativePageFocus() == true ? 1 : 0 }

@_cdecl("crab_cef_focus_chrome") @MainActor
public func focusChrome(_ ownerID: Int32) -> Int32 { probeCoordinator?.probe(ownerID)?.focusChrome() == true ? 1 : 0 }

@_cdecl("crab_cef_is_closed") @MainActor
public func cefClosed(_ ownerID: Int32) -> Int32 { probeCoordinator?.probe(ownerID)?.finished == true ? 1 : 0 }

@_cdecl("crab_cef_lifecycle_state") @MainActor
public func lifecycleState(_ ownerID: Int32) -> Int32 {
    probeCoordinator?.lifecycleState(ownerID) ?? 0
}

@_cdecl("crab_cef_reserve_window") @MainActor
public func reserveWindow() -> Int32 { probeCoordinator?.reserveWindow() ?? 0 }

@_cdecl("crab_cef_request_quit") @MainActor
public func requestQuit() { probeCoordinator?.requestGlobalQuit(source: "rune-finish") }

@_cdecl("crab_cef_global_lifecycle_state") @MainActor
public func globalLifecycleState() -> Int32 { probeCoordinator?.globalLifecycleState() ?? 0 }

@_cdecl("crab_cef_windows_state") @MainActor
public func windowsState(_ buffer: UnsafeMutablePointer<UInt8>?, _ capacity: Int) -> Int {
    probeCoordinator?.windowsSnapshot(buffer, capacity) ?? 0
}

@_cdecl("crab_cef_focus_window") @MainActor
public func focusWindow(_ ownerID: Int32) -> Int32 { probeCoordinator?.requestFocusWindow(ownerID) == true ? 1 : 0 }

/// Synchronous snapshot called from Rune's App.on_quit on the UI thread.
/// Bit 0 is CefRuntime.isInitialized; bits 1... encode this prototype's live browser count.
@_cdecl("crab_cef_quit_audit") @MainActor
public func quitAudit() -> UInt32 {
    let initialized: UInt32 = CefRuntime.shared.isInitialized ? 1 : 0
    let ownedBrowsers = UInt32(probeCoordinator?.ownedBrowserCount ?? 0)
    return initialized | (ownedBrowsers << 1)
}
