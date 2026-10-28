import SwiftUI
import UI

struct PersonTaskStatusView: View {
    let status: PersonTaskStatus
    let onAction: (PersonTaskStatus.Action) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(ChromeColors.secondaryText).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(status.title).font(.caption.weight(.semibold))
                Text(status.detail).font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                    .lineLimit(3).help(status.detail).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            // The sticky composer's primary Send button already provides this action.
            if status.action != .sendRequest {
                Button(status.actionLabel) { onAction(status.action) }
                    .font(.caption).controlSize(.small)
                    .accessibilityLabel(status.actionLabel)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Current task")
    }

    private var symbol: String {
        switch status.kind {
        case .needsYou: "person.crop.circle.badge.questionmark"
        case .sent: "paperplane"
        case .waitingForReply: "hourglass"
        case .replyReceived: "bubble.left"
        case .kept: "tray.full"
        }
    }
}
