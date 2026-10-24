import BaseKit
import SwiftUI

/// The bottom session bar: what the agent is doing, and what it is asking you.
///
/// `AGENT-SURFACE.md` §8 owes the person two things — a running list of what an agent did, and a way to
/// answer it — and the coop mockup puts both in **one** slim row at the bottom of the content area rather
/// than a permanent side panel. So this view is, most of the time, the collapsed 36 pt bar: a status dot
/// that is live while a call is running, the connected session names, a one-line activity string that
/// names and reveals the tab the agent is working on, the agent's own scope, and an **Activity**
/// disclosure that opens the ordered log above the bar. When an agent is blocked on a question or a
/// permission, a request card is drawn above the bar, and it takes a click.
///
/// The bar is shown by `BrowserRootView` only while there is a session or an unanswered request
/// (`BrowserController.hasAgentSessionBarContent`), so an idle browser carries no agent chrome at all.
public struct AgentSessionBar: View {
    private let controller: BrowserController

    /// Whether the log is open. View state, not model state: whether a person is looking at the history
    /// has no bearing on what the agent is doing, and it should start closed each time the bar appears.
    @State private var isActivityExpanded = false

    public init(controller: BrowserController) {
        self.controller = controller
    }

    private var model: AgentActivityModel { controller.agentActivity }

    public var body: some View {
        VStack(spacing: 0) {
            Divider()

            // Requests first, so an agent that is blocked is the most prominent thing on the bar — it is
            // the only part of this surface that is *waiting on the person*.
            ForEach(model.pendingRequests) { request in
                RequestCard(controller: controller, request: request)
            }

            if isActivityExpanded {
                ActivityLog(controller: controller)
            }

            barRow
        }
        .background(.regularMaterial)
    }

    // MARK: Collapsed row

    private var barRow: some View {
        HStack(spacing: 8) {
            statusDot

            Text(sessionNames)
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)

            Divider().frame(height: 12)

            activityLine

            Spacer(minLength: 8)

            scopeChip
            activityDisclosure
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
    }

    /// Live while a call is in flight, muted when the agent is connected but idle — the one glance that
    /// answers "is it doing something right now?".
    private var statusDot: some View {
        Circle()
            .fill(model.mostRecentInFlight != nil ? Color.accentColor : Color.secondary.opacity(0.4))
            .frame(width: 7, height: 7)
            .accessibilityElement()
            .accessibilityLabel(model.mostRecentInFlight != nil ? "Agent active" : "Agent idle")
    }

    private var sessionNames: String {
        let names = model.sessions.map(\.name)
        return names.isEmpty ? "Agent" : names.joined(separator: ", ")
    }

    /// The activity string, made a control when it names a tab: clicking it reveals where the agent is.
    ///
    /// The target travels as a `SidebarItemID`, never a title or a URL, so the app resolves the tab it
    /// already owns — the same addressing rule the whole agent surface follows (`AGENT-SURFACE.md` §3).
    @ViewBuilder
    private var activityLine: some View {
        if let line = controller.currentActivityLine {
            if let target = model.mostRecentInFlight?.targetItemIDs.first,
               let item = controller.item(target) {
                Button {
                    revealAgentItem(target, in: controller)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "scope").font(.system(size: 9.5))
                        Text(line)
                            .font(.system(size: 11.5))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Show the tab the agent is working on")
                .accessibilityLabel("Show \(controller.displayTitle(for: item))")
            } else {
                Text(line)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else {
            Text("Idle")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
        }
    }

    /// The agent's own profile and how many tabs it has — the mockup's scope chip, and the plain-language
    /// answer to "what can it see?".
    @ViewBuilder
    private var scopeChip: some View {
        if let spaceID = controller.agentSpaceID,
           let space = controller.workspace.space(spaceID) {
            let count = space.allItems.count
            HStack(spacing: 4) {
                Image(systemName: "person.crop.circle").font(.system(size: 9.5))
                Text("Agent profile · \(count) tab\(count == 1 ? "" : "s")")
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(.separator))
            .help("The agent's own profile, and the tabs it has open there")
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Agent profile with \(count) tabs")
        }
    }

    private var activityDisclosure: some View {
        Button {
            isActivityExpanded.toggle()
        } label: {
            HStack(spacing: 3) {
                Text("Activity")
                Image(systemName: isActivityExpanded ? "chevron.down" : "chevron.up")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isActivityExpanded ? "Hide the agent's activity" : "Show the agent's activity")
        .accessibilityLabel("Agent activity")
        .accessibilityValue(isActivityExpanded ? "expanded" : "collapsed")
    }
}

// MARK: - The log

/// The ordered list of completed calls, newest first, shown when the bar's Activity disclosure is open.
private struct ActivityLog: View {
    let controller: BrowserController

    /// How tall the log may grow before it scrolls. A run can be long, and an unbounded list would push
    /// the pages off the screen for the sake of history.
    private static let maxHeight: CGFloat = 220

    var body: some View {
        let entries = controller.agentActivity.log

        if entries.isEmpty {
            Text("No agent activity yet")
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
private struct RequestCard: View {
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
                    // `HStack` rather than a wrapping layout: the option sets an agent sends are short
                    // and few, and a wrapping grid would be more machinery than they warrant.
                    HStack(spacing: 6) {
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
private func revealAgentItem(_ itemID: SidebarItemID, in controller: BrowserController) {
    if let space = controller.workspace.spaceContaining(item: itemID),
       space.id != controller.activeSpace?.id {
        controller.select(space: space.id)
    }
    controller.select(item: itemID)
}
