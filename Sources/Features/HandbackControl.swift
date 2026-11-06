import AppKit
import SwiftUI
import UI

/// The pane header's one-act handback.
///
/// Handing a tab back used to be a menu item buried under "Other tabs" in the sidebar, and it carried
/// no message. This puts the action on the page's own header, where the person is looking when they
/// finish a sign-in or a correction, and makes the note part of the same act.
///
/// The note is optional except when the agent is parked on a tab-scoped `ask_user`: then the note is
/// the answer that lets the agent continue. Either way the note also reaches `get_cooperation`, which
/// the agent already pulls after a handoff.
struct HandbackControl: View {
    let controller: BrowserController
    let target: BrowserController.HandbackTarget
    /// The compact pane strip shows an icon only; the regular strip has room for the verb.
    let compact: Bool

    @State private var isPresented = false
    @State private var note = ""
    @FocusState private var isNoteFocused: Bool

    private var trimmedNote: String {
        note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canHandBack: Bool {
        !controller.cooperation.isPaused && (!target.requiresNote || !trimmedNote.isEmpty)
    }

    var body: some View {
        Button(action: present) {
            if compact {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            } else {
                Label("Hand back", systemImage: "arrow.uturn.backward")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(controller.cooperation.isPaused)
        .help(helpText)
        .accessibilityLabel("Hand back to \(target.agentName)")
        .accessibilityHint(target.requiresNote
            ? "The agent is waiting for an answer on this tab"
            : "Give this tab back to the agent, with an optional note")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) { editor }
        // A half-written note belongs to this tab. Keep it when the popover is dismissed, but do not
        // carry it to a different tab that happens to reuse this pane.
        .onChange(of: target.itemID) { _, _ in note = "" }
    }

    private var helpText: String {
        if controller.cooperation.isPaused { return "Resume agent access before handing this tab back" }
        if target.requiresNote { return "Answer \(target.agentName) and hand this tab back" }
        return "Hand this tab back to \(target.agentName)"
    }

    private func present() {
        guard !controller.cooperation.isPaused else { return }
        isPresented = true
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.accentColor)
                Text("Hand back to \(target.agentName)")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let question = target.pendingQuestion {
                VStack(alignment: .leading, spacing: 4) {
                    Text("The agent is waiting on this tab:")
                        .font(.caption2)
                        .foregroundStyle(ChromeColors.secondaryText)
                    Text(question)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                Text("Your note is sent as the answer.")
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
            } else {
                Text("Add a note for the agent (optional).")
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
            }

            TextField(
                "",
                text: $note,
                prompt: Text(target.requiresNote ? "Type your answer" : "e.g. I signed in — continue")
                    .foregroundStyle(ChromeColors.secondaryText),
                axis: .vertical
            )
            .lineLimit(2...5)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(Color.primary)
            .padding(7)
            .background(
                Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isNoteFocused ? Color.accentColor : Color.primary.opacity(0.22),
                        lineWidth: isNoteFocused ? 1.5 : 1
                    )
            )
            .focused($isNoteFocused)
            .onSubmit(handBack)
            .accessibilityLabel(target.requiresNote ? "Answer for the agent" : "Note for the agent")

            if controller.cooperation.isPaused {
                Text("Resume agent access before handing this tab back.")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("Hand back", action: handBack)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canHandBack)
            }
        }
        .padding(12)
        .frame(width: 300)
        .onAppear { isNoteFocused = true }
    }

    private func handBack() {
        guard canHandBack else { return }
        controller.handBackTab(target.itemID, note: note)
        note = ""
        isPresented = false
    }
}
