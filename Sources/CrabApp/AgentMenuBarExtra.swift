import AppKit
import BaseKit
import Features
import SwiftUI
import UI

/// The agent, in the macOS menu bar.
///
/// The in-window status strip already answers "is an agent connected?" — but only while the window is
/// the thing you are looking at, which is exactly when you do not need telling. The state that actually
/// costs a person something is *an agent is blocked on you while you are in another app*, and until now
/// that fact existed nowhere outside the window.
///
/// **Content-free by construction** (`AGENT-SURFACE.md` D2): the label carries a count and nothing else
/// — never a page title, a URL, a prompt or an activity line. The detail stays behind the menu, which is
/// a deliberate click. That rule is why this is a `MenuBarExtra` with a numeric label rather than a
/// notification or a floating panel.
struct AgentMenuBarExtra: Scene {
    let controller: BrowserController

    var body: some Scene {
        MenuBarExtra {
            // Every item dispatches through the command registry rather than calling the controller
            // directly: one path means this menu cannot drift from the ⌘K palette or the menu bar.
            Button("Open Agent Work") { controller.perform(CommandID("cmd.agentWork")) }
            Button("Ask About This Page") { controller.perform(CommandID("cmd.askAgent")) }
                .disabled(!controller.commandContext.hasActiveTab)
            Button("Share This Tab With Agent") { controller.perform(CommandID("cmd.shareTabWithAgent")) }
                .disabled(!controller.commandContext.hasActiveTab)
            Divider()
            Button("Take Over This Tab") { controller.perform(CommandID("cmd.takeOverTab")) }
                .disabled(!(controller.activeItem.map { controller.isAgentDriven($0.id) } ?? false))
            Button(controller.cooperation.isPaused ? "Resume Agent" : "Pause Agent") {
                controller.perform(CommandID("cmd.toggleAgentPause"))
            }
            Divider()
            Button("Show CrabScape") {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.windows.first { $0.isVisible }?.makeKeyAndOrderFront(nil)
            }
            Button("Quit CrabScape") { controller.perform(CommandID("cmd.quit")) }
        } label: {
            AgentMenuBarLabel(controller: controller)
        }
    }
}

/// The menu-bar label: an icon, plus the waiting count when there is one.
///
/// Deliberately a number and never a name. `agentAttentionLabel` already produces exactly this
/// ("1 agent request waiting"), so the accessibility label and the visible label cannot disagree.
private struct AgentMenuBarLabel: View {
    let controller: BrowserController

    var body: some View {
        let count = controller.agentActivity.agentAttentionCount
        if count > 0 {
            Label("\(count)", systemImage: "bubble.left.and.bubble.right.fill")
                .labelStyle(.titleAndIcon)
                .accessibilityLabel(controller.agentActivity.agentAttentionLabel)
        } else {
            Image(systemName: "bubble.left.and.bubble.right")
                .accessibilityLabel(controller.agentActivity.agentAttentionLabel)
        }
    }
}
