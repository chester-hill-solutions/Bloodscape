import BaseKit
import SwiftUI
import TerminalKit

/// The bottom terminal dock: the person's shell, under the page.
///
/// **Person-only and session-scoped** (`TERMINAL-PANEL.md` T1). No agent tool opens it, its shell is
/// not on the agent surface, and toggling it closed ends the shell rather than hiding it
/// (`TerminalPanelView.dismantleNSView`).
///
/// It is **chrome, not a pane**, and that is the model's decision rather than a shortcut: a pane is
/// defined by the sidebar item it shows, and a shell has no address — making it a pane would need a
/// new `SidebarItemContent` case and a schema version (see the doc's §1). The dock needs neither.
///
/// The close control **performs the command** rather than setting the flag, the same rule the empty
/// space's New Tab button follows (`AGENT-SURFACE.md` §2, "one registry, many surfaces"): a second
/// path is how the toggle and its ⌃` chord drift apart.
struct TerminalDock: View {
    private let controller: BrowserController

    init(controller: BrowserController) {
        self.controller = controller
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            header
            TerminalPanelView()
        }
        .frame(height: 260)
        .background(.regularMaterial)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "terminal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            Text("Terminal")
                .font(.system(size: 11.5, weight: .medium))

            Text("a local shell — not on the agent surface")
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)

            Spacer(minLength: 8)

            Button {
                controller.perform(CommandID("cmd.toggleTerminal"))
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Hide the terminal")
            .accessibilityLabel("Hide the terminal")
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
    }
}
