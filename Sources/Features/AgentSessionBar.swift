import BaseKit
import SwiftUI

/// The two pieces of the old bottom bar that are still in use.
///
/// `AgentSessionBar` itself — the 36 pt row the coop mockup drew along the bottom — was never mounted
/// by `BrowserRootView`; the cooperation surface is the 380 pt `AgentWorkPanel` and the sidebar's
/// `CooperationSection`. The struct survived as dead code until this cleanup, along with the
/// `isAgentBarOpen` flag it was gated on. What remains is live: the ordered activity log and the
/// request card the panel embeds.
// MARK: - The log

/// The ordered list of completed calls, newest first, shown when the bar's Activity disclosure is open.
struct AgentActivityLogView: View {
    let controller: BrowserController
    /// A session to show, or `nil` for every connected agent.
    var sessionID: String? = nil

    /// How tall the log may grow before it scrolls. A run can be long, and an unbounded list would push
    /// the pages off the screen for the sake of history.
    private static let maxHeight: CGFloat = 220

    private var visibleEntries: [AgentActivityEntry] {
        guard let sessionID else { return controller.agentActivity.log }
        return controller.agentActivity.log.filter { $0.sessionID == sessionID }
    }

    var body: some View {
        let entries = visibleEntries

        if entries.isEmpty {
            Text(sessionID == nil ? "No agent activity yet" : "No activity from this agent yet")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(entries.reversed())) { entry in
                        row(entry)
                    }
                }
            }
            .frame(maxHeight: Self.maxHeight)
        }
    }

    private func row(_ entry: AgentActivityEntry) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol(for: entry.outcome))
                .font(.system(size: 9))
                .foregroundStyle(color(for: entry.outcome))
                .frame(width: 12)

            Text(entry.tool)
                .font(.system(size: 11, design: .monospaced))

            if let target = entry.targetItemIDs.first,
               let item = controller.item(target) {
                Button {
                    revealAgentItem(target, in: controller)
                } label: {
                    Text(controller.displayTitle(for: item))
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Show this tab")
                .accessibilityLabel("Show \(controller.displayTitle(for: item))")
            }

            Spacer(minLength: 6)

            Text(label(for: entry.outcome))
                .font(.system(size: 10))
                .foregroundStyle(color(for: entry.outcome))

            Text(entry.at, format: .relative(presentation: .named))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func symbol(for outcome: AgentActivityOutcome) -> String {
        switch outcome {
        case .allowed: "checkmark"
        case .denied: "minus.circle"
        case .failed: "exclamationmark.triangle"
        }
    }

    private func color(for outcome: AgentActivityOutcome) -> Color {
        switch outcome {
        case .allowed: .secondary
        case .denied: .orange
        case .failed: .red
        }
    }

    private func label(for outcome: AgentActivityOutcome) -> String {
        switch outcome {
        case .allowed: "allowed"
        case .denied: "denied"
        case .failed: "failed"
        }
    }
}

// MARK: - A request card

/// One blocking ask from an agent: a permission (Approve / Deny) or a question (options, or free text).
///
/// Answered through `BrowserController.answer(_:with:)`, which resumes the parked tool call exactly once
/// — so the card is real UI that takes a click, and pressing a button is what lets the agent continue.
struct AgentRequestCard: View {
    let controller: BrowserController
    let request: AgentRequest

    @State private var text = ""

    private var isPermission: Bool { request.kind == .permission }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: isPermission ? "lock.shield" : "questionmark.bubble")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.accentColor)

                Text(isPermission ? "Permission needed" : "The agent has a question")
                    .font(.system(size: 12, weight: .semibold))

                Spacer(minLength: 8)

                Button {
                    controller.dismiss(request)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss — the agent is told no answer is coming")
                .accessibilityLabel("Dismiss request")
            }

            Text(request.prompt)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)

            if let reason = request.reason, !reason.isEmpty {
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            controls
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.5))
        )
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var controls: some View {
        if isPermission {
            HStack(spacing: 8) {
                Button("Approve") {
                    controller.answer(request, with: .approved)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityHint(capabilityHint)

                Button("Deny") {
                    controller.answer(request, with: .denied)
                }

                Spacer(minLength: 0)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if !request.options.isEmpty {
                    // A vertical list also fits the narrow work panel without clipping long answers.
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(request.options, id: \.self) { option in
                            Button(option) {
                                controller.answer(request, with: .answer(option))
                            }
                        }
                    }
                }

                HStack(spacing: 6) {
                    TextField("Type an answer", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(send)

                    Button("Send", action: send)
                        .disabled(trimmed.isEmpty)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func send() {
        guard !trimmed.isEmpty else { return }
        controller.answer(request, with: .answer(trimmed))
    }

    private var capabilityHint: String {
        request.capability.map { "Grants \($0) for this session" } ?? "Allows this action"
    }
}

// MARK: - Revealing an agent tab

/// Brings a tab the agent named into view.
///
/// This is the **sidebar's own path**, not a second one: switch to the space the item lives in, then
/// select it — exactly the two calls `SidebarView`'s AGENT rows make. It has to be the space first because
/// `select(item:)` edits the *active* space, and an agent's tabs live in the agent's space, which nothing
/// displays; the alternative would be a tab that cannot be revealed without the person finding the space
/// switcher themselves.
@MainActor
func revealAgentItem(_ itemID: SidebarItemID, in controller: BrowserController) {
    if let space = controller.workspace.spaceContaining(item: itemID),
       space.id != controller.activeSpace?.id {
        controller.select(space: space.id)
    }
    controller.select(item: itemID)
}
