import AppKit
import BaseKit
import EngineBridge
import SwiftUI
import UI

/// The product surface: sidebar, omnibox, **n** panes, status bar, ⌘K palette.
///
/// Contains no CEF (`scripts/check-engine-seam.sh` enforces that) and no command names — every
/// command arrives through `BrowserController`, driven by the registry. Every piece of layout comes
/// from the domain model, and since schema v3 it comes from **one** part of it: the sidebar's tiers
/// and the panes on screen both belong to the *active space*. That is what makes switching spaces
/// swap the content rather than only the list.
public struct BrowserRootView: View {
    private let controller: BrowserController
    /// The old bottom strip carried transient command feedback. A toast keeps the feedback without
    /// the permanent 36 pt row.
    @State private var toast: String?

    public init(controller: BrowserController) {
        self.controller = controller
    }

    public var body: some View {
        // Built once per render, but the monitor installed below captures the first closure — which is
        // safe because the registry is immutable, and the *context* is read fresh from the controller
        // on every press. A snapshot of the context would freeze "is a split open?" at launch.
        let dispatcher = ShortcutDispatcher(registry: controller.registry)
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if let message = controller.workspaceSaveError ?? controller.workspaceRecoveryMessage {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle")
                        Text(message).font(.caption).textSelection(.enabled)
                        Spacer(minLength: 8)
                        if controller.workspaceRecoveryURL != nil {
                            Button("Show recovery file") { controller.revealWorkspaceRecovery() }
                        }
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.12))
                    Divider()
                }
                HStack(spacing: 0) {
                    if controller.isSidebarVisible {
                        SidebarView(controller: controller)
                            .frame(width: 192)
                        Divider()
                    }
                    VStack(spacing: 0) {
                        if controller.isToolbarVisible {
                            OmniboxBar(controller: controller)
                            Divider()
                        }
                        if controller.shouldShowFirstRun {
                            FirstRunCard(controller: controller)
                            Divider()
                        }
                        paneRow
                        // The terminal dock: the person's shell, under the page. Person-only and
                        // session-scoped (`TERMINAL-PANEL.md`) — nothing an agent does opens it, and
                        // toggling it closed ends the shell rather than hiding it.
                        if controller.isTerminalPresented {
                            TerminalDock(controller: controller)
                        }
                    }
                    if controller.isAgentWorkPresented {
                        Divider()
                        AgentWorkPanel(controller: controller)
                            .frame(width: 380)
                    }
                }
            }

            if controller.isPalettePresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isPalettePresented = false }

                CommandPalette(
                    registry: controller.registry,
                    context: controller.commandContext,
                    usage: controller.commandUsage,
                    onPerform: { controller.perform($0) },
                    onDismiss: { controller.isPalettePresented = false }
                )
                .padding(.top, 56)
            }

            if controller.isQuickSwitchPresented {
                Color.black.opacity(0.12).ignoresSafeArea()
                    .onTapGesture { controller.isQuickSwitchPresented = false }
                QuickSwitchView(query: Binding(get: { controller.quickSwitchQuery },
                    set: { controller.quickSwitchQuery = $0 }), results: controller.quickSwitchResults,
                    onSelect: { controller.chooseQuickSwitchResult($0) },
                    onDismiss: { controller.isQuickSwitchPresented = false })
                    .padding(.top, 56)
            }

            if controller.isHistoryPresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isHistoryPresented = false }

                HistoryView(controller: controller)
                    .padding(.top, 56)
            }

            if controller.isDownloadsPresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isDownloadsPresented = false }

                DownloadsView(controller: controller)
                    .padding(.top, 56)
            }

            if controller.isImportPresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isImportPresented = false }

                ImportFromBrowserView(controller: controller)
                    .padding(.top, 56)
            }

            if controller.isProfileSwitcherPresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isProfileSwitcherPresented = false }

                ProfileSwitcherView(controller: controller)
                    .padding(.top, 56)
            }

            if controller.isSpaceManagerPresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isSpaceManagerPresented = false }

                SpaceManagerView(controller: controller)
                    .padding(.top, 56)
            }

            if controller.isFolderRenamePresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isFolderRenamePresented = false }

                FolderRenameView(controller: controller)
                    .padding(.top, 120)
            }

            if controller.isArchivePresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isArchivePresented = false }

                ArchiveView(controller: controller)
                    .padding(.top, 56)
            }

            if controller.isSettingsPresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.dismissSettings() }

                SettingsView(controller: controller)
                    .padding(.top, 56)
            }

            if controller.isShortcutsPresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isShortcutsPresented = false }

                ShortcutsView(controller: controller)
                    .padding(.top, 56)
            }

            if controller.isUpdatePresented {
                Color.black.opacity(0.12).ignoresSafeArea()
                    .onTapGesture { controller.isUpdatePresented = false }
                UpdatePanel(status: controller.updateStatus, currentVersion: controller.currentVersion,
                    release: controller.availableRelease, isChecking: controller.isCheckingUpdates,
                    isInstalling: controller.isInstallingUpdate,
                    onCheck: { controller.checkForUpdates() },
                    onDismiss: { controller.isUpdatePresented = false },
                    onDownload: { controller.openReleaseDownload($0) },
                    onInstall: { controller.installUpdate($0) })
                    .padding(.top, 56)
            }

            // Drawn **last**, so the find bar sits above every other overlay — which is why Escape
            // closes it before anything else (`dismissTopmostOverlay` checks it first). It is
            // deliberately compact and trailing-aligned rather than a full sheet: a find bar belongs
            // over the *panes*, and covering the page you are searching would defeat it.
            if controller.isFindPresented {
                FindBar(controller: controller)
                    .padding(.top, 56)
                    .padding(.trailing, 16)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        // Transient command feedback, without the permanent status strip.
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.separator))
                    .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                    .padding(.bottom, 12)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .combine)
            }
        }
        .task(id: controller.statusMessage) {
            guard let message = controller.statusMessage, !message.isEmpty else {
                toast = nil
                return
            }
            withAnimation(.easeOut(duration: 0.12)) { toast = message }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { toast = nil }
        }
        // A little window is deliberately smaller than the workspace's 900-point minimum. Without
        // this split the min width silently won: the window was created at 520 and AppKit resized it
        // to 900 the moment the hosting view landed, which is a "compact" window that is not.
        .frame(
            minWidth: controller.window?.mode == .little ? 360 : 900,
            minHeight: controller.window?.mode == .little ? 420 : 600
        )
        .tint(ChromeColors.action)
        // Escape closes an overlay even though the CEF view holds first responder, which is why
        // SwiftUI's own shortcut never fired. Only consumed while an overlay is open.
        .escapeToDismiss(
            isOverlayPresented: {
                // Pane dragging owns Escape until the gesture ends.
                guard PaneDragSession.shared.item == nil else { return false }
                return controller.isFindPresented
                    || controller.isPalettePresented || controller.isSettingsPresented
                    || controller.isHistoryPresented || controller.isDownloadsPresented
                    || controller.isImportPresented
                    || controller.isProfileSwitcherPresented
                    || controller.isSpaceManagerPresented
                    || controller.isFolderRenamePresented
                    || controller.isArchivePresented
                    || controller.isShortcutsPresented
                    || controller.isCooperationPresented || controller.isWorkInboxPresented || controller.isUpdatePresented
                    || controller.isAgentWorkPresented
                    || controller.isQuickSwitchPresented
                    || controller.isPaneFocusMode
            },
            dismiss: { controller.dismissTopmostOverlay() }
        )
        // Clicking into a pane's page has to activate that pane, and the same structural problem
        // applies as for Escape: the CEF view consumes the mouse, so the `.onTapGesture` on the pane
        // (which is still there, and still does nothing for page clicks) never ran. This is a monitor
        // rather than a gesture because the click has to be seen *above* AppKit's dispatch — and unlike
        // Escape it is passed through, because the page must still receive it.
        .activatePaneOnClick { point, window in
            controller.activatePane(at: point, in: window)
        }
        .observePageTyping { controller.personTyped(in: $0) }
        // The controller addresses *this* window for window-level commands. `NSApp.keyWindow` can be
        // a panel or the status item, and toggling that window is not the command the person invoked.
        .background(WindowAccessor { controller.attachHostWindow($0) })
        // Every shortcut the menu bar advertises is an AppKit key equivalent, and AppKit hands a
        // modifier-bearing equivalent to the key window's view hierarchy **before** the menu bar — so
        // the page's own `keydown` fired and the command fired too. This claims the app's chords
        // first, above AppKit's dispatch, and performs them itself; every key the app does not claim
        // still reaches the page. See `ShortcutDispatcher`.
        .claimApplicationShortcuts(
            resolve: { event in
                dispatcher.command(for: event, in: controller.commandContext)
            },
            perform: { controller.perform($0) }
        )
        // Advanced agent controls are a sheet, not a second sidebar. The Agent panel's ⋯ menu and
        // the Share/Take over commands open it; the default window stays browsing-only.
        .sheet(isPresented: Binding(
            get: { controller.isCooperationPresented },
            set: { controller.isCooperationPresented = $0 }
        )) {
            CooperationSection(controller: controller, showsHeader: false, maxContentHeight: 560)
                .frame(width: 380)
                .padding()
        }
    }

    @ViewBuilder
    private var paneRow: some View {
        if controller.panes.isEmpty {
            emptySpace
        } else {
            PaneWorkspaceView(controller: controller) { pane in paneView(pane) }
        }
    }

    /// What a space with nothing open looks like.
    ///
    /// This state is reachable *on purpose* now that spaces are instances: a new space starts with no
    /// panes rather than being handed a tab, and a workspace migrated from v1 (which predates panes
    /// entirely) lands here too. Leaving it blank would make both look broken — the same failure the
    /// blank-tab hint prevents, one level up.
    private var emptySpace: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.on.square.dashed")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.quaternary)
            Text(controller.activeSpace.map { "“\($0.title)” has nothing open" } ?? "No space yet")
                .font(.callout)
                .foregroundStyle(ChromeColors.secondaryText)
            // Through the command, deliberately — and the reason is the bug this file would otherwise
            // re-introduce: "New Tab" is not only a tab. The command also puts the cursor in the address
            // bar, and a second implementation of the same action is how the two drift. This file used to
            // call `openTab` directly, which made its New Tab button the one that did *not* focus — the
            // §2 lesson ("one registry, many surfaces") arriving as a real defect rather than a rule.
            Button("New Tab") { controller.perform(CommandID("cmd.newTab")) }
                .controlSize(.large)
            Text("A space keeps its own tabs, so nothing here belongs to another one.")
                .font(.caption)
                .foregroundStyle(ChromeColors.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// One pane, at the width its pane asks for — the preset, or the custom override beside it.
    ///
    /// `contain` is the default and behaves the way every browser does: the page's viewport *is* the
    /// pane. A fixed preset renders the page at that many points whatever the window is doing and
    /// lets the **pane** scroll horizontally, so a 1280 px page can be examined beside a contained
    /// one. Only *horizontal* scrolling moves out here — vertical scrolling stays inside CEF, because
    /// an outer vertical scroll view would fight the page's own.
    /// One pane: a compact identity strip, then the page at the width the pane asks for.
    ///
    /// The strip is the mockup's 28 pt row — title, ownership, origin, and the item's verbs — so the
    /// page does not have to carry a second navigation bar. The width-mode scroll view wraps only
    /// the page, not the strip, so a fixed-width page scrolls under a fixed identity row.
    @ViewBuilder
    private func paneView(_ pane: ContentPane) -> some View {
        VStack(spacing: 0) {
            paneIdentityStrip(pane)
            Divider()

            GeometryReader { viewport in
                if let width = pane.viewportWidth {
                    ScrollView(.horizontal) {
                        paneContent(pane, viewportSize: viewport.size)
                            .frame(width: width)
                            .frame(maxHeight: .infinity)
                    }
                    .scrollIndicators(.visible)
                } else {
                    paneContent(pane, viewportSize: viewport.size)
                }
            }
            .coordinateSpace(name: paneViewportCoordinateSpace(pane.id))
        }
    }

    private func paneViewportCoordinateSpace(_ paneID: PaneID) -> String { "pane-viewport-" + paneID.rawValue }

    /// What this pane is showing, who it belongs to, where it came from, and its verbs.
    private func paneIdentityStrip(_ pane: ContentPane) -> some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 440
            let item = controller.item(pane.itemID)
            let hasHandback = controller.handbackTarget(for: pane.itemID) != nil
            paneIdentityStripContent(pane, compact: compact)
                .overlayPreferenceValue(PaneHeaderControlBounds.self) { anchors in
                    GeometryReader { header in
                        PaneHeaderDragArea(spaceID: controller.activeSpace?.id.rawValue ?? "", itemID: pane.itemID.rawValue,
                            excludedControls: anchors.map { header[$0] },
                            expectedControlCount: hasHandback ? 3 : 2,
                            enabled: item != nil && (controller.expandedPaneID == nil || controller.expandedPaneID == pane.id),
                            onDoubleClick: { _ = controller.togglePaneFocus(paneID: pane.id) })
                    }
                }
        }
        .frame(height: 28)
        .clipped()
    }

    private func paneIdentityStripContent(_ pane: ContentPane, compact: Bool) -> some View {
        let item = controller.item(pane.itemID)
        let isActive = pane.id == controller.activePane?.id

        return HStack(spacing: 6) {
            PaneDragHandle(spaceID: controller.activeSpace?.id.rawValue ?? "", itemID: pane.itemID.rawValue,
                           title: item.map { controller.displayTitle(for: $0) } ?? "Page",
                           enabled: controller.expandedPaneID == nil || controller.expandedPaneID == pane.id,
                           onDoubleClick: { _ = controller.togglePaneFocus(paneID: pane.id) })
                .frame(width: 24, height: 24)
            paneIdentityIcon(item, isActive: isActive)

            Text(item.map { controller.displayTitle(for: $0) } ?? "—")
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)

            if controller.expandedPaneID == pane.id {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .help("Focused · Escape restores the layout")
                    .accessibilityLabel("Pane focused. Press Escape to restore the layout.")
            }

            // A tab the person controls but the agent can continue gets the handback verb here,
            // where the person is looking, instead of a menu two surfaces away.
            if let target = controller.handbackTarget(for: pane.itemID) {
                HandbackControl(controller: controller, target: target, compact: compact)
                    .anchorPreference(key: PaneHeaderControlBounds.self, value: .bounds) { [$0] }
            }

            // One agent signal in the pane: a call is in flight on this tab.
            if controller.isAgentActive(itemID: pane.itemID) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
                    .help("The agent is working on this tab")
                    .accessibilityLabel("Agent working on this tab")
            }

            Spacer(minLength: 4)

            if let item {
                Menu {
                    Section("Pane layout") {
                        Button(controller.expandedPaneID == pane.id ? "Restore Layout" : "Focus Pane") {
                            _ = controller.togglePaneFocus(paneID: pane.id)
                        }
                        .disabled(controller.panes.count < 2)
                        Button("Equalize Panes") { _ = controller.equalizePanes() }
                            .disabled(controller.panes.count < 2)
                        Button("Rotate this split") { _ = controller.togglePaneGroup(paneID: pane.id) }
                            .disabled(controller.panes.count < 2)
                        Menu("Move pane") {
                            ForEach(controller.panes.filter { $0.id != pane.id }) { target in
                                Menu(controller.item(target.itemID).map { controller.displayTitle(for: $0) } ?? "Page") {
                                    Button("Place to the left") { _ = controller.placePaneItem(pane.itemID, relativeTo: target.id, position: .left) }
                                    Button("Place to the right") { _ = controller.placePaneItem(pane.itemID, relativeTo: target.id, position: .right) }
                                    Button("Place above") { _ = controller.placePaneItem(pane.itemID, relativeTo: target.id, position: .top) }
                                    Button("Place below") { _ = controller.placePaneItem(pane.itemID, relativeTo: target.id, position: .bottom) }
                                    Button("Swap positions") { _ = controller.placePaneItem(pane.itemID, relativeTo: target.id, position: .center) }
                                }
                            }
                        }
                        .disabled(controller.panes.count < 2)
                    }
                    Divider()
                    ItemContextMenu(
                        item: item,
                        tier: { controller.activeSpace?.tier(of: item.id) ?? .unpinned },
                        registry: controller.registry,
                        context: { controller.commandContext }
                    ) { command in
                        controller.perform(command, target: item.id)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(ChromeColors.secondaryText)
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24, height: 24)
                .help("Tab actions")
                .accessibilityLabel("Actions for \(controller.displayTitle(for: item))")
                .anchorPreference(key: PaneHeaderControlBounds.self, value: .bounds) { [$0] }

                // The strip carries the close because a pane has no tab to hover: closing is the one
                // per-pane verb a person reaches for constantly. The last-pane rule still applies —
                // the controller refuses to leave the space with nothing to show.
                Button {
                    controller.perform(CommandID("cmd.archiveTab"), target: item.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(ChromeColors.secondaryText)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close tab")
                .accessibilityLabel("Close \(controller.displayTitle(for: item))")
                .anchorPreference(key: PaneHeaderControlBounds.self, value: .bounds) { [$0] }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(isActive ? Color.accentColor.opacity(0.07) : Color.clear)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(isActive ? Color.accentColor : .clear)
                .frame(height: 1.5)
        }
    }

    /// The pane's favicon when the page offered one, with the globe as the fallback — the same rule
    /// the sidebar rows use, so an item does not look like two things in two places.
    @ViewBuilder
    private func paneIdentityIcon(_ item: SidebarItem?, isActive: Bool) -> some View {
        let fallback = Image(systemName: "globe")
            .font(.system(size: 10))
            .foregroundStyle(isActive ? Color.accentColor : .secondary)
            .frame(width: 14)

        if let item, let favicon = controller.live(item.id).faviconURL {
            AsyncImage(url: favicon) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().interpolation(.high).scaledToFit()
                default:
                    fallback
                }
            }
            .frame(width: 14, height: 14)
        } else {
            fallback
        }
    }

    /// Where the selection bar sits, clamped inside the pane: centred on the selection, below it when
    /// there is room and above it when there is not. The clamping is the point — an unclamped bar near
    /// an edge is a bar that is half off-screen at exactly the moment it is needed.
    private func barX(for box: EngineElementHandles.Box, in size: CGSize) -> CGFloat {
        let centre = CGFloat(box.x + box.width / 2)
        return min(max(72, centre), max(72, size.width - 72))
    }

    private func barY(for box: EngineElementHandles.Box, in size: CGSize) -> CGFloat {
        let below = CGFloat(box.y + box.height) + 20
        return below + 20 < size.height ? below : max(20, CGFloat(box.y) - 20)
    }

    private func paneContent(_ pane: ContentPane, viewportSize: CGSize) -> some View {
        let live = controller.live(pane.itemID)

        // Keyed by item, not just pane: pointing a pane at a different item must rebuild the
        // host so the engine creates (or adopts) that item's browser. Without this the pane
        // would keep rendering the old page.
        return EngineWebView(isVisible: controller.expandedPaneID == nil || controller.expandedPaneID == pane.id) { container, bounds in
            controller.makeTab(for: pane.itemID, in: container, bounds: bounds)
        }
        .id(pane.itemID)
        // A brand-new tab renders `about:blank` — a white rectangle with no affordance of any kind,
        // which is the only state in the app that looks broken while working exactly as designed.
        // Non-interactive, so it can never intercept a click meant for the page.
        .overlay {
            if BrowserController.isBlankAddress(controller.item(pane.itemID)?.url), live.failure == nil {
                emptyPaneHint.allowsHitTesting(false)
            }
        }
        // A failed load previously left CEF's own error page and a small red triangle in the status
        // bar, so the reason was one glance away from where the person was looking. Aborts do not
        // reach here at all — see `headline(for:)`.
        .overlay(alignment: .bottom) {
            if let failure = live.failure { failureBanner(failure, itemID: pane.itemID) }
        }
        // An app-owned target identifies the last action; it never implies current control. Keep
        // the existing visibility/clear rules and exact point, fitting only the label to the visible
        // page rectangle (including a fixed-width page's horizontal scroll position).
        .overlay {
            GeometryReader { proxy in
                if let point = controller.agentCursorPoint(for: pane.itemID),
                   let cursor = controller.agentCursor,
                   let visible = AgentPointerPlacement.visiblePageBounds(
                    pageFrameInViewport: proxy.frame(in: .named(paneViewportCoordinateSpace(pane.id))),
                    viewportSize: viewportSize) {
                    AgentPointerView(point: point, tool: cursor.tool, visibleBounds: visible)
                }
            }
            .allowsHitTesting(false)
        }
        // The person's selection, with the non-AI actions. This one **is** hit-testable — the
        // action marker above is deliberately not — because it is real UI a person is meant to press.
        .overlay {
            GeometryReader { proxy in
                if let selection = controller.selection, selection.itemID == pane.itemID {
                    SelectionActionBar(
                        isURL: SelectionAction.url(from: selection.text) != nil,
                        copy: { controller.copySelection() },
                        search: { controller.searchSelection() },
                        open: { controller.openSelectedURL() },
                        canAsk: controller.canAskAgent,
                        ask: { controller.askAboutSelection() }
                    )
                    .position(
                        x: barX(for: selection.box, in: proxy.size),
                        y: barY(for: selection.box, in: proxy.size)
                    )
                }
            }
        }
        // Handing a driven tab back is deliberate: the first click arms this prompt over the page, the
        // second transfers control, Escape keeps the agent working. It is inert (`TakeoverPrompt`), so
        // the click that resolves it is the ordinary page click the person was already making.
        .overlay(alignment: .topTrailing) {
            if controller.pendingTakeoverItemID == pane.itemID {
                TakeoverPrompt().padding(14).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: controller.pendingTakeoverItemID)
        .contentShape(Rectangle())
        // This gesture does **not** catch clicks on the page, and saying so is better than
        // leaving it looking like the mechanism: the CEF view consumes those, so page clicks are
        // handled by `activatePaneOnClick`. What this still covers is the pane's own overlay chrome —
        // the interactive parts of the failure banner — which is not nothing.
        .onTapGesture { controller.activate(pane: pane.id) }
    }

    private var emptyPaneHint: some View {
        VStack(spacing: 8) {
            Image(systemName: "globe")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.quaternary)
            Text("Type an address, or search")
                .font(.callout)
                .foregroundStyle(ChromeColors.secondaryText)
            Text("⌘L puts the cursor in the address bar · ⌘K runs any command")
                .font(.caption)
                .foregroundStyle(ChromeColors.secondaryText)
        }
    }

    private func failureBanner(_ failure: EngineLoadFailure, itemID: SidebarItemID) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline(for: failure))
                    .font(.callout)
                Text(failure.url)
                    .font(.caption)
                    .foregroundStyle(ChromeColors.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Button("Try Again") { controller.reload(itemID: itemID) }
                .buttonStyle(.borderless)
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .padding(12)
    }

    /// Aborts never reach this banner: `engineTab(_:didFail:)` drops `ERR_ABORTED`, because it means
    /// *we* stopped the load (a pane re-host, a newer navigation) rather than the page failing.
    private func headline(for failure: EngineLoadFailure) -> String {
        failure.message.isEmpty ? "This page could not be loaded" : failure.message
    }

    /// The small action bar a selection raises — with **no AI in it**: copy, search, and (only when
    /// the text is an address) open. Three actions, each one a thing a person could have done
    /// themselves; the bar only saves them the trip to the menu. Real UI, so it takes clicks, unlike
    /// the agent cursor ring.
    private struct SelectionActionBar: View {
        let isURL: Bool
        let copy: () -> Void
        let search: () -> Void
        let open: () -> Void
        let canAsk: Bool
        let ask: () -> Void

        var body: some View {
            HStack(spacing: 2) {
                item("Copy", "doc.on.doc", copy)
                item("Search", "magnifyingglass", search)
                if isURL { item("Open", "arrow.up.right.square", open) }
                Divider().frame(height: 14)
                item(canAsk ? "Ask agent" : "Ask · connect agent", "text.bubble", ask)
                    .disabled(!canAsk)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }

        private func item(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
            Button(action: action) {
                HStack(spacing: 4) {
                    Image(systemName: symbol).font(.system(size: 10))
                    Text(title).font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(title)
            .accessibilityLabel(title)
        }
    }

}


private struct PaneHeaderControlBounds: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}
