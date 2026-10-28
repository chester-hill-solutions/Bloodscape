import SwiftUI
import UI

/// The soft card that makes handing a tab back to the person **deliberate**
/// (`BrowserController.pendingTakeoverItemID`).
///
/// It is deliberately **passive** — `allowsHitTesting(false)` — and that is the whole design, not a
/// shortcut. The pane's mouse handling is a local event monitor (`ActivatePaneOnClick`), which sees every
/// mouse-down *before* SwiftUI dispatches it. A button drawn here would therefore never be the thing that
/// resolves the handover: the monitor would transfer control first and the button's action would run
/// afterwards, so a Cancel button could not cancel. Keeping the card inert means the confirming click is
/// the same ordinary click on the page the person was already making — and Escape, which arrives through
/// `dismissTopmostOverlay`, is the way to keep the agent working.
public struct TakeoverPrompt: View {
    public init() {}

    public var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 7) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
                Text("The agent is using this tab")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            Text("Click again to take this tab and pause the agent here.")
                .font(.system(size: 11))
                .foregroundStyle(ChromeColors.secondaryText)
            Text("Esc keeps it working.")
                .font(.system(size: 10.5))
                .foregroundStyle(ChromeColors.secondaryText)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.separator)
        )
        .shadow(color: .black.opacity(0.10), radius: 14, y: 5)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("The agent is using this tab. Click again to pause it and take over, or press Escape to keep it working.")
        .accessibilityAddTraits(.isStaticText)
    }
}
