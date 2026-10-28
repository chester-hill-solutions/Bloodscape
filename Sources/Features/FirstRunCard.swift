import BaseKit
import SwiftUI
import UI

/// The first-run explanation, shown inline above the panes rather than as a modal.
///
/// It answers the one question a blank workspace raises — *why are there two profiles?* — and offers
/// the one action that makes the agent side usable. Dismissing it persists; navigating does not need
/// a second dismissal path because the card's visibility already requires a blank workspace with no
/// history.
struct FirstRunCard: View {
    let controller: BrowserController

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "person.2.badge.gearshape")
                .font(.system(size: 20))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                Text("Two profiles, one browser")
                    .font(.system(size: 13, weight: .semibold))
                Text("Personal is yours. Agent is where an AI agent works, in its own profile. Connect one, then share a tab when you want it to see a page.")
                    .font(.caption)
                    .foregroundStyle(ChromeColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 5) {
                Button("Set up an agent") { controller.beginAgentSetup() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button("Dismiss") { controller.dismissFirstRun() }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(ChromeColors.secondaryText)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.08))
    }
}
