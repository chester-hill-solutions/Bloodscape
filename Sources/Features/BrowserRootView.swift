import BaseKit
import EngineBridge
import SwiftUI
import UI

/// The product surface: sidebar, omnibox, **n** panes, status bar, ⌘K palette.
///
/// Contains no CEF (`scripts/check-engine-seam.sh` enforces that) and no command names — every
/// command arrives through `BrowserController`, driven by the registry. Every piece of layout
/// comes from the domain model: the sidebar is a `Space`'s three tiers, and the panes are
/// `Window.content`.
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
                        OmniboxBar(controller: controller)
                        Divider()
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
        }
        .frame(minWidth: 900, minHeight: 600)
        // Escape closes an overlay even though the CEF view holds first responder, which is why
        // SwiftUI's own shortcut never fired. Only consumed while an overlay is open.
        .escapeToDismiss(
            isOverlayPresented: {
                controller.isPalettePresented || controller.isSettingsPresented
                    || controller.isHistoryPresented || controller.isDownloadsPresented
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
    }

    private var paneRow: some View {
        HStack(spacing: 0) {
            ForEach(Array(controller.panes.enumerated()), id: \.element.id) { index, pane in
                if index > 0 { Divider() }
                paneView(pane)
            }
        }
    }

    private func paneView(_ pane: ContentPane) -> some View {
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

    private var statusBar: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(controller.panes.contains { controller.live($0.itemID).isLoading } ? .orange : .green)
                .frame(width: 8, height: 8)

            Text("\(controller.panes.count) pane\(controller.panes.count == 1 ? "" : "s")")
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
