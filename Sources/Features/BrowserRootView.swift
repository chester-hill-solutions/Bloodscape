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

    public init(controller: BrowserController) {
        self.controller = controller
    }

    public var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if controller.isSidebarVisible {
                        SidebarView(controller: controller)
                            .frame(width: 232)
                        Divider()
                    }
                    VStack(spacing: 0) {
                        if controller.isToolbarVisible {
                            OmniboxBar(controller: controller)
                            Divider()
                        }
                        paneRow
                    }
                }
                Divider()
                statusBar
            }

            if controller.isPalettePresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isPalettePresented = false }

                CommandPalette(
                    registry: controller.registry,
                    context: controller.commandContext,
                    onPerform: { controller.perform($0) },
                    onDismiss: { controller.isPalettePresented = false }
                )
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
        .frame(minWidth: 900, minHeight: 600)
        // Escape closes an overlay even though the CEF view holds first responder, which is why
        // SwiftUI's own shortcut never fired. Only consumed while an overlay is open.
        .escapeToDismiss(
            isOverlayPresented: {
                controller.isFindPresented
                    || controller.isPalettePresented || controller.isSettingsPresented
                    || controller.isHistoryPresented || controller.isDownloadsPresented
                    || controller.isShortcutsPresented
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
        // Takes full screen off this window rather than guarding the keystroke: ⌃⌘F destroys the
        // window and macOS remembers it, so the capability goes — which also covers SwiftUI's own
        // View-menu item, which we cannot edit. See `FullScreenGuard`.
        .background(FullScreenGuard())
    }

    @ViewBuilder
    private var paneRow: some View {
        if controller.panes.isEmpty {
            emptySpace
        } else if controller.paneArrangement == .column {
            // Stacked. The chrome around the panes is deliberately identical to the row case below
            // — same zero spacing, same `Divider()`, same per-pane view — so switching arrangement
            // moves the boundary and nothing else. The divider is still plain: the draggable one is
            // a later slice (SP2) that owns the gesture, the cursor and the minimum, and folding a
            // first draft of it in here would be two implementations of one boundary.
            VStack(spacing: 0) { paneSequence }
        } else {
            HStack(spacing: 0) { paneSequence }
        }
    }

    /// The panes in layout order, with a divider between each pair.
    ///
    /// Extracted so the row and the column share **one** sequence: an arrangement that laid its
    /// panes out through a second `ForEach` would be a second place for the divider, the ordering
    /// and the pane identity to drift, which is the whole failure a second code path invites.
    private var paneSequence: some View {
        ForEach(Array(controller.panes.enumerated()), id: \.element.id) { index, pane in
            if index > 0 { Divider() }
            paneView(pane)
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
                .foregroundStyle(.secondary)
            // Through the command, deliberately — and the reason is the bug this file would otherwise
            // re-introduce: "New Tab" is not only a tab. The command also puts the cursor in the address
            // bar, and a second implementation of the same action is how the two drift. This file used to
            // call `openTab` directly, which made its New Tab button the one that did *not* focus — the
            // §2 lesson ("one registry, many surfaces") arriving as a real defect rather than a rule.
            Button("New Tab") { controller.perform(CommandID("cmd.newTab")) }
                .controlSize(.large)
            Text("A space keeps its own tabs, so nothing here belongs to another one.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// One pane, at the width its mode asks for.
    ///
    /// `contain` is the default and behaves the way every browser does: the page's viewport *is* the
    /// pane. A fixed preset renders the page at that many points whatever the window is doing and
    /// lets the **pane** scroll horizontally, so a 1280 px page can be examined beside a contained
    /// one. Only *horizontal* scrolling moves out here — vertical scrolling stays inside CEF, because
    /// an outer vertical scroll view would fight the page's own.
    @ViewBuilder
    private func paneView(_ pane: ContentPane) -> some View {
        if let width = pane.widthMode.fixedWidth {
            ScrollView(.horizontal) {
                paneContent(pane)
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
            }
            .scrollIndicators(.visible)
        } else {
            paneContent(pane)
        }
    }

    private func paneContent(_ pane: ContentPane) -> some View {
        let live = controller.live(pane.itemID)

        // Keyed by item, not just pane: pointing a pane at a different item must rebuild the
        // host so the engine creates (or adopts) that item's browser. Without this the pane
        // would keep rendering the old page.
        return EngineWebView { container, bounds in
            controller.makeTab(for: pane.itemID, in: container, bounds: bounds)
        }
        .id(pane.itemID)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(pane.id == controller.activePane?.id ? Color.accentColor : .clear)
                .frame(height: 2)
        }
        // A brand-new tab renders `about:blank` — a white rectangle with no affordance of any kind,
        // which is the only state in the app that looks broken while working exactly as designed.
        // Non-interactive, so it can never intercept a click meant for the page.
        .overlay {
            if controller.item(pane.itemID)?.url == nil, live.failure == nil {
                emptyPaneHint.allowsHitTesting(false)
            }
        }
        // A failed load previously left CEF's own error page and a small red triangle in the status
        // bar, so the reason was one glance away from where the person was looking. An abort is
        // worded differently on purpose: a refused navigation is a *decision*, not a fault, and it
        // already has its own line in the status bar saying what was blocked.
        .overlay(alignment: .bottom) {
            if let failure = live.failure { failureBanner(failure, itemID: pane.itemID) }
        }
        // The agent cursor (§8): where an acting verb just acted, drawn by us rather than the page. It is
        // **implicit** — recorded by `click`/`type_text`, not requested through a tool — and it **persists**
        // until the agent acts again or the page it marked is replaced: a mark that expires before somebody
        // looks is one nobody sees, which defeats the reason it exists. Non-interactive, so it can never
        // intercept a click meant for the page.
        .overlay {
            if let point = controller.agentCursorPoint(for: pane.itemID) {
                AgentCursorRing()
                    .position(x: point.x, y: point.y)
                    .allowsHitTesting(false)
            }
        }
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
                .foregroundStyle(.secondary)
            Text("⌘L puts the cursor in the address bar · ⌘K runs any command")
                .font(.caption)
                .foregroundStyle(.tertiary)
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
                    .foregroundStyle(.secondary)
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

    /// CEF reports a refused navigation and a broken connection with the same event, so the code is
    /// what separates them. `ERR_ABORTED` means we stopped it or a product policy refused it, which is
    /// not a failure to report as one.
    private func headline(for failure: EngineLoadFailure) -> String {
        if failure.code == -3 || failure.message.localizedCaseInsensitiveContains("ABORTED") {
            return "Stopped or blocked before it loaded"
        }
        return failure.message.isEmpty ? "This page could not be loaded" : failure.message
    }

    /// The ring §8 asks for: where the agent just acted, so its actions are *visible*.
    ///
    /// Drawn **implicitly** by `click` and `type_text`, and that is this wave's decision rather than an
    /// omission: an explicit `agent_cursor` tool whose only effect is a ring would be a verb with nothing
    /// an agent could observe, and the implicit draw already satisfies §8's requirement that visibility be
    /// present from the first acting tool.
    ///
    /// It **fades in and then stays** — it used to fade *out* after about a second, and a person watching six
    /// clicks in a row missed every one. A ring that vanishes before it is looked at cannot make an agent's
    /// activity visible; see `BrowserController.agentCursor` for what clears it instead.
    private struct AgentCursorRing: View {
        /// Kept in `@State` rather than driven from the controller, so the fade-in cannot be re-triggered by
        /// an unrelated redraw of the pane.
        @State private var visible = false

        var body: some View {
            ZStack {
                Circle()
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                // A centre dot, and a *persistent* ring is why it is needed: as a bare circle it reads as a
                // control the page drew (a radio button), and the dot is what makes it a pointer.
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 4, height: 4)
            }
            .frame(width: 22, height: 22)
            .opacity(visible ? 1 : 0)
            .onAppear {
                withAnimation(.easeIn(duration: 0.18)) { visible = true }
            }
            .allowsHitTesting(false)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            // With the sidebar hidden nothing else on screen names the space — and "which instance am
            // I in?" is exactly the question a person has after hiding it.
            if !controller.isSidebarVisible, let space = controller.activeSpace {
                Text(space.title)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Divider().frame(height: 10)
            }

            Circle()
                .fill(controller.panes.contains { controller.live($0.itemID).isLoading } ? .orange : .green)
                .frame(width: 8, height: 8)

            Text(
                controller.panes.isEmpty
                    ? "empty space"
                    : "\(controller.panes.count) pane\(controller.panes.count == 1 ? "" : "s")"
            )
            .foregroundStyle(.secondary)

            Divider().frame(height: 10)

            ForEach(controller.panes) { pane in
                HStack(spacing: 5) {
                    if pane.id == controller.activePane?.id {
                        Image(systemName: "smallcircle.filled.circle").foregroundStyle(Color.accentColor)
                    }
                    Text(controller.item(pane.itemID).map { controller.displayTitle(for: $0) } ?? "—")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    // Only worth stating when it is *not* the default, and the status bar is the one
                    // strip that is always visible — so a pane left at 1280 px says so.
                    if pane.widthMode != .contain {
                        Text(pane.widthMode.label)
                            .foregroundStyle(.tertiary)
                    }
                    if controller.live(pane.itemID).isLoading {
                        Text("\(Int(controller.live(pane.itemID).progress * 100))%")
                            .foregroundStyle(.secondary)
                    }
                    if controller.live(pane.itemID).failure != nil {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: 220, alignment: .leading)
            }

            Spacer()

            if let message = controller.statusMessage {
                Text(message).foregroundStyle(.secondary).lineLimit(1)
            }

            // The tier-2 listener, when it is on. §7 asks for the port to be *visible* rather than
            // silently open: a person should be able to see that an agent can reach this browser
            // without opening a settings panel and remembering where to look.
            if controller.agentStatus.isEnabled {
                Button {
                    controller.isSettingsPresented = true
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(controller.agentStatus.isListening ? .green : .orange)
                            .frame(width: 7, height: 7)
                        Text(
                            controller.agentStatus.sessionCount == 0
                                ? "Agent port \(controller.agentStatus.port)"
                                : "Agent port \(controller.agentStatus.port) · \(controller.agentStatus.sessionCount)"
                        )
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(controller.agentStatus.stateDescription)
            }

            // The status bar used to read "⌘K · engine: cef · 66 commands". The ⌘K half is a genuine
            // discovery hint; the engine name and command count are facts about the build, which
            // belong in an About surface, not in the one strip of chrome the person reads constantly.
            Text("⌘K")
                .foregroundStyle(.tertiary)
                .help("Press ⌘K for the command bar")
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }
}
