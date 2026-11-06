import AppKit
import BaseKit
import SwiftUI
import UI

/// The address bar.
///
/// The interesting logic — deciding whether what you typed is an address or a search — lives in
/// `BaseKit.Omnibox`, where it has tests. This view only wires keystrokes to it.
///
/// Three things here exist for **muscle memory**, and each was a real friction before it:
///
///   * ⌘L and a click into the field **select the whole address**, so typing replaces it rather than
///     appending to it. Chromium does this and nobody notices until a browser does not.
///   * **Escape leaves the field** and restores the real address — it does not mean "stop loading"
///     while you are editing, which is what it used to mean everywhere in the app.
///   * **Clicking away restores the real address** too: a half-typed address left in the bar reads as
///     though the page changed, which is the one thing an address bar must never imply.
public struct OmniboxBar: View {
    @Bindable var controller: BrowserController

    /// Owned here rather than in the controller: focus is a view concern, and a `FocusState`
    /// cannot live in an observable model. The controller only *asks* (`omniboxFocusRequest`);
    /// this view decides how to honour it.
    @FocusState private var isOmniboxFocused: Bool

    /// The Escape monitor's token. `@State` so it is removed when the row goes away — a leaked monitor
    /// would keep handling keys for a view that no longer exists. The same shape as `EscapeToDismiss`.
    @State private var escapeMonitor: Any?

    public init(controller: BrowserController) {
        self.controller = controller
    }

    private var context: CommandContext { controller.commandContext }

    private var isSecure: Bool { Omnibox.isSecure(controller.activeItem?.url) }

    public var body: some View {
        HStack(spacing: 7) {
            chromeButton("sidebar.left", "cmd.toggleSidebar", help: "Show/Hide Sidebar")

            navButton("chevron.backward", "cmd.back", enabled: context.canGoBack)
            navButton("chevron.forward", "cmd.forward", enabled: context.canGoForward)
            loadButton

            HStack(spacing: 6) {
                // Where you are, at a glance. This browser's whole premise is that a *program* may be
                // driving it, so "which page am I actually on, and is it what it claims" is the one
                // question the chrome should answer without being asked. Deliberately narrow: only
                // `https` earns the lock (see `Omnibox.isSecure`).
                Image(systemName: isSecure ? "lock.fill" : "globe")
                    .font(.system(size: 11))
                    .foregroundStyle(ChromeColors.secondaryText)
                    .help(isSecure ? "Secure connection" : "Not a secure connection")

                TextField("Search or enter address", text: $controller.omniboxText)
                    .accessibilityLabel("Search or enter address")
                    .textFieldStyle(.plain)
                    .focused($isOmniboxFocused)
                    .onSubmit { controller.submitOmnibox() }
                    .onAppear { applyPendingFocusRequest() }
                    .onChange(of: controller.omniboxFocusRequest) { _ in applyPendingFocusRequest() }
                    .onChange(of: controller.omniboxBlurRequest) { _ in isOmniboxFocused = false }
                    .onChange(of: isOmniboxFocused) { focused in
                        // The model needs to know, because Escape is decided before the key reaches
                        // either the menu or the page — see `installEscapeMonitor`.
                        controller.isOmniboxEditing = focused
                        // `true` as well as the ⌘L path above, because a *click* into the field must
                        // behave the same way — that is the whole point of matching muscle memory.
                        if focused { selectAllWhenFocused() } else { controller.revertOmnibox() }
                    }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))

            Menu {
                Button("History") { controller.perform(CommandID("cmd.viewHistory")) }
                Button("Downloads") { controller.perform(CommandID("cmd.viewDownloads")) }
                Divider()
                Button("Split View") { controller.perform(CommandID("cmd.addSplitView")) }
                    .disabled(!context.hasActiveTab)
                Button("Toggle Split Orientation") { controller.perform(CommandID("cmd.toggleSplitOrientation")) }
                Button("Close Split Pane") { controller.perform(CommandID("cmd.closeSplitPane")) }
                Divider()
                Button("Keyboard Shortcuts") { controller.perform(CommandID("cmd.essentialKeyboardShortcuts")) }
                Button("Settings…") { controller.perform(CommandID("cmd.preferences")) }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "ellipsis")
                        .frame(width: 24, height: 24)
                    if controller.downloads.activeCount > 0 {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .offset(x: 1, y: -1)
                            .accessibilityLabel("\(controller.downloads.activeCount) downloads in progress")
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("More")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .frame(height: 42)
        .onAppear { installEscapeMonitor() }
        .onDisappear {
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
            escapeMonitor = nil
        }
    }

    /// Escape must mean "never mind" **while you are editing**, and a local monitor is the only thing
    /// that can guarantee it.
    ///
    /// Stop Loading binds Escape as a *menu key equivalent*, and key equivalents are consumed before the
    /// responder chain — so `.onExitCommand` alone would leave Escape meaning "stop the load" whenever a
    /// page was loading, with your abandoned typing still in the field. `EscapeToDismiss` solved exactly
    /// this problem the same way, and for the same reason. The monitor consumes the key **only while the
    /// field has focus**, so Escape otherwise still reaches the page, which every modern site needs.
    private func installEscapeMonitor() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape is matched by key *code*, not by character: the character depends on the keyboard
            // layout, and Escape must not.
            guard event.keyCode == 53, controller.isOmniboxEditing else { return event }
            controller.endOmniboxEditing()
            return nil   // consumed: the menu's Stop Loading must not also run
        }
    }

    /// Honours a focus request, whether it arrives while the bar is on screen or as the bar is
    /// brought back by it.
    ///
    /// Both entry points exist for one reason: `onChange` alone misses the request that *reveals* a
    /// hidden toolbar, because the bar was not in the view tree when the counter moved — it appears
    /// with the value already bumped, so `onAppear` is the only hook that can see it. The model's
    /// `appliedOmniboxFocusRequest` is what keeps that on-appear path from also firing for a stale
    /// request, which would steal focus every time the toolbar was shown.
    private func applyPendingFocusRequest() {
        guard controller.omniboxFocusRequest != controller.appliedOmniboxFocusRequest else { return }
        controller.appliedOmniboxFocusRequest = controller.omniboxFocusRequest
        // Applied on the next runloop tick, not inline, and that is the fix for a real defect: the
        // request arrives *during* the same view update that opened the tab, and a `FocusState` set
        // inside a view update is dropped. The difference is between "the cursor is in the address
        // bar" and "the address bar had focus for one frame".
        DispatchQueue.main.async {
            isOmniboxFocused = true
            selectAllWhenFocused()
        }
    }

    /// ⌘L, a click, and a tab switch all have to let you **replace** the address rather than edit around
    /// it.
    ///
    /// SwiftUI's `TextField` has no select-all, so this goes to the field editor through the responder
    /// chain — the one macOS idiom that reaches it. Deferred a tick, because the field editor is not
    /// first responder until after the focus change has been applied.
    private func selectAllWhenFocused() {
        DispatchQueue.main.async {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        }
    }

    private func navButton(_ symbol: String, _ command: String, enabled: Bool) -> some View {
        Button {
            controller.perform(CommandID(command))
        } label: {
            Image(systemName: symbol)
                .frame(width: 24, height: 24).contentShape(Rectangle())
                .foregroundStyle(enabled ? .primary : .tertiary)
        }
        .disabled(!enabled)
        .accessibilityLabel(controller.registry.command(CommandID(command))?.title ?? command)
    }

    /// The reload/stop control, with the active pane's load progress drawn as a ring while it loads.
    ///
    /// The one control a person presses to reload is the one that should show the page is still
    /// coming: an indeterminate spinner says "busy", and the ring says how far. The `xmark` in the
    /// centre is still the stop action, so nothing is lost to the progress display.
    private var loadButton: some View {
        let loading = context.isLoading
        let command = loading ? "cmd.stopLoading" : "cmd.reload"

        return Button {
            controller.perform(CommandID(command))
        } label: {
            ZStack {
                if loading {
                    Circle()
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1.5)
                    Circle()
                        .trim(from: 0, to: max(0.03, loadProgress))
                        .stroke(Color.accentColor, lineWidth: 1.5)
                        .rotationEffect(.degrees(-90))
                    Image(systemName: "xmark")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.primary)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .foregroundStyle(context.hasActiveTab ? .primary : .tertiary)
                }
            }
            .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .disabled(!context.hasActiveTab)
        .help(loading ? "Stop loading" : "Reload")
        .accessibilityLabel(loading ? "Stop loading" : "Reload")
    }

    private var loadProgress: Double {
        guard let itemID = controller.activePane?.itemID else { return 0 }
        return controller.live(itemID).progress
    }

    /// A toolbar button that names a command, for the controls that are not back/forward/reload.
    private func chromeButton(
        _ symbol: String,
        _ command: String,
        help: String,
        enabled: Bool = true
    ) -> some View {
        Button {
            controller.perform(CommandID(command))
        } label: {
            Image(systemName: symbol)
                .frame(width: 24, height: 24).contentShape(Rectangle())
                .foregroundStyle(enabled ? .primary : .tertiary)
        }
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(controller.registry.command(CommandID(command))?.title ?? help)
    }
}
