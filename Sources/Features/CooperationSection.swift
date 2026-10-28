import AppKit
import BaseKit
import SwiftUI
import UI

/// Working with an agent, as a **place in the sidebar** rather than a modal settings card.
///
/// The panel this replaces did three jobs behind a dimming scrim — connect, share a tab, manage shared
/// tabs — and looked like Preferences while being the only way to hand work to an agent. A surface a
/// person opens several times an hour should be somewhere they already are, survive a click on the
/// page, and not block the browser behind it.
///
/// It is pinned above the footer and outside the tab list's scroll, so it is always reachable and
/// never moves while tabs reorder. Expanding it widens the rail (`BrowserRootView`); collapsing it
/// gives the width back. Settings that are genuinely settings — the listener port, saved site
/// permissions, remembered sign-ins — live in Preferences, not here.
struct CooperationSection: View {
    @Bindable var controller: BrowserController
    @State private var sessionID = ""
    @State private var selectedSessionName = ""
    @State private var didInitialize = false
    @State private var setupPreparation: Task<Void, Never>?
    @State private var goal = ""
    @State private var task = ""
    @State private var keyMessage: String?
    @FocusState private var isTaskFocused: Bool
    /// Resolved once on appear: the section is mounted for the whole run, and re-reading the key file
    /// on every body evaluation would be a syscall per hover.
    @State private var hasJevKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            header
            if controller.isCooperationPresented {
                Divider()
                content
            }
        }
        .onAppear(perform: initialize)
        // The section is mounted for the whole app run, so `onAppear` fires before an agent exists.
        // Collapse the first-run form the moment one connects: from then on this surface is about work.
        .onChange(of: controller.agentActivity.sessions.isEmpty) { _, isEmpty in
            if !isEmpty { controller.isAgentSetupExpanded = false }
        }
        // A session can connect long after the section mounted. Adopt the first one unless the person
        // has already chosen, or "Share this tab" stays disabled for an agent that is right there.
        .onChange(of: controller.agentActivity.sessions.map(\.id)) { _, ids in
            guard sessionID.isEmpty, let first = ids.first else { return }
            sessionID = first
            selectedSessionName = controller.agentActivity.sessions
                .first(where: { $0.id == first }).map { sessionLabel($0.name) } ?? ""
        }
        .onDisappear { cancelSetupPreparation() }
    }

    // MARK: Header — the always-visible state

    private var reviewCount: Int {
        controller.workspace.workItems.filter { $0.state == .readyForReview }.count
    }

    private var header: some View {
        HStack(spacing: 4) {
            toggleHeader
            if reviewCount > 0 {
                Button { controller.openWorkReview() } label: {
                    Text("\(reviewCount) to review")
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Open the work waiting for your review")
                .accessibilityLabel("\(reviewCount) work item\(reviewCount == 1 ? "" : "s") waiting for review")
            }
        }
        .padding(.trailing, 10)
    }

    private var toggleHeader: some View {
        Button { controller.isCooperationPresented.toggle() } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text("Agent")
                    .font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 4)
                if !controller.cooperation.sharedTabs.isEmpty {
                    Text("\(controller.cooperation.sharedTabs.count)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(ChromeColors.secondaryText)
                }
                Image(systemName: controller.isCooperationPresented ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ChromeColors.secondaryText)
            }
            .padding(.leading, 10)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(controller.agentActivity.sessions.isEmpty ? "No agent connected — open to set one up" : sessionSummary)
        .accessibilityLabel("Agent cooperation. " + (controller.agentActivity.sessions.isEmpty ? "No agent connected." : sessionSummary))
    }

    private var sessionSummary: String {
        let names = controller.agentActivity.sessions.map(\.name)
        if names.isEmpty { return "No agent connected" }
        return names.joined(separator: ", ") + (controller.cooperation.isPaused ? " · paused" : "")
    }

    private var statusColor: Color {
        if controller.cooperation.isPaused { return .orange }
        if !controller.agentActivity.sessions.isEmpty { return .green }
        return .secondary.opacity(0.5)
    }

    // MARK: Expanded content

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // First, when a tab is already shared: authority is settled, and the next question is
                // what to do with it. Connection and setup are maintenance and can wait below.
                if sharedTabID != nil {
                    taskRunner
                    Divider()
                }
                connection
                setup
                Divider()
                shareCurrentTab
                if !controller.cooperation.sharedTabs.isEmpty {
                    Divider()
                    sharedTabs
                }
                if !controller.agentHeldTabs.isEmpty {
                    Divider()
                    heldTabs
                }
                Divider()
                actions
                if let message = controller.cooperationMessage {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(ChromeColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
        }
        // Bounded so the section can never take the tab list with it: the rail is for tabs first.
        .frame(maxHeight: 340)
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(ChromeColors.secondaryText)
            .textCase(.uppercase)
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("Connection")
            NativeMenuPicker("Connected agent", choices: connectionChoices,
                selection: Binding(get: { sessionID.isEmpty ? nil : sessionID }, set: { chooseSession($0 ?? "") }),
                focusRequest: 0)
                .frame(height: 24)
                .disabled(controller.agentActivity.sessions.isEmpty && sessionID.isEmpty)
            Text(sessionSummary)
                .font(.caption2)
                .foregroundStyle(ChromeColors.secondaryText)
                .lineLimit(2)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                controller.isAgentSetupExpanded.toggle()
            } label: {
                HStack(spacing: 4) {
                    heading("Set up an agent")
                    Image(systemName: controller.isAgentSetupExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(ChromeColors.secondaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if controller.isAgentSetupExpanded {
                AgentSetupView(controller: controller, sessionID: sessionID, preparation: $setupPreparation)
            }
        }
    }

    private var shareCurrentTab: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("Share this tab")
            if let item = controller.activeItem {
                Text(controller.displayTitle(for: item))
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(2)
                TextField("What should the agent prepare?", text: $goal, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                Button("Share this tab") {
                    controller.shareTab(item.id, with: resolvedSession, goal: goal)
                }
                .disabled(resolvedSession.isEmpty || CooperationModel.origin(of: controller.live(item.id).url ?? item.url) == nil)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Copy task prompt") {
                    NSPasteboard.general.clearContents()
                    let copied = NSPasteboard.general.setString(
                        "Use CrabScape's get_cooperation tool to pick up my shared tab. " + goal
                        + " Read the current page first, prepare the work, then use submit_work so I can review it.",
                        forType: .string)
                    controller.cooperationMessage = copied
                        ? "Task prompt copied. Send it to your connected agent."
                        : "The task prompt could not be copied. Try again."
                }
                .buttonStyle(.link)
                .font(.caption)
            } else {
                Text("Open a page to share it.")
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
            }
        }
    }

    private var sharedTabs: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("Shared")
            ForEach(controller.cooperation.sharedTabs.values.sorted { $0.itemID.rawValue < $1.itemID.rawValue },
                    id: \.itemID) { tab in
                VStack(alignment: .leading, spacing: 4) {
                    Text(controller.item(tab.itemID).map { controller.displayTitle(for: $0) } ?? "Closed tab")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Text(tab.control == .agent ? "Agent controls this tab" : "You control this tab")
                        .font(.caption2)
                        .foregroundStyle(ChromeColors.secondaryText)
                    HStack(spacing: 8) {
                        if tab.control == .agent {
                            Button("Take over") { controller.takeOverTab(tab.itemID) }
                        } else {
                            Button("Let agent continue") { controller.resumeSharedTab(tab.itemID) }
                                .disabled(controller.cooperation.isPaused)
                        }
                        Button("Stop sharing") { controller.stopSharingTab(tab.itemID) }
                    }
                    .buttonStyle(.link)
                    .font(.caption2)
                }
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var heldTabs: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("Agent tabs you control")
            ForEach(controller.agentHeldTabs, id: \.self) { itemID in
                HStack(spacing: 6) {
                    Text(controller.item(itemID).map { controller.displayTitle(for: $0) } ?? "Closed tab")
                        .font(.system(size: 11))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Hand back") { controller.handAgentTabBack(itemID) }
                        .buttonStyle(.link)
                        .font(.caption2)
                        .disabled(controller.cooperation.isPaused)
                }
            }
        }
    }

    /// The cheap tier: a bounded task the driver runs on the shared tab, in this session, right now.
    ///
    /// It sits in the sidebar rather than the work panel because starting it is an act of authority —
    /// the same rule as sharing a tab or pausing an agent. What it *does* (the step trace) belongs to
    /// the panel's Review surface, which is the next slice.
    private var taskRunner: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("Ask CrabScape to do this")

            // Echo the run rather than only the field. Without this the sidebar keeps showing the
            // example placeholder while the panel says "Working" — two answers to the same question.
            if let trace = controller.browserTaskTrace {
                Text(trace.task)
                    .font(.caption)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    Circle().fill(runTint(trace)).frame(width: 6, height: 6)
                    Text(runStatus(trace))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ChromeColors.secondaryText)
                    if trace.isRunning {
                        ProgressView().controlSize(.mini).padding(.leading, 2)
                    }
                }
            }

            HStack(spacing: 6) {
                // A custom well rather than `.roundedBorder`: the system field's placeholder measured
                // ~1.8:1 on this surface, which made the entry point read as disabled — the most
                // repeated criticism of the baseline. White well, real border, visible focus ring.
                TextField(
                    "", text: $task,
                    prompt: Text("find the price").foregroundStyle(ChromeColors.secondaryText)
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 7)
                .frame(height: 26)
                .background(
                    Color(nsColor: .textBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isTaskFocused ? Color.accentColor : Color.primary.opacity(0.22),
                            lineWidth: isTaskFocused ? 1.5 : 1
                        )
                )
                .focused($isTaskFocused)
                .disabled(controller.isBrowserTaskRunning)
                .onSubmit(startTask)
                .accessibilityLabel("Task for CrabScape")

                // Always enabled and prominent: an empty field used to grey this out, so the whole
                // feature read as unavailable. Clicking it with nothing typed focuses the field instead.
                Button("Do it") { startTask() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .frame(minHeight: 24)
                    .disabled(controller.isBrowserTaskRunning)
                    .accessibilityHint("Runs the task on the shared tab")
            }

            if let message = keyMessage {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !hasJevKey {
                Text(JevCredentials.missingKeyMessage)
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// One line for the run's state. The words match the panel's verdict on purpose; two surfaces
    /// describing the same run differently is how a person stops trusting both.
    private func runStatus(_ trace: BrowserTaskTrace) -> String {
        guard let result = trace.result else { return "Working…" }
        switch result.status {
        case .done, .goalAchieved: return "Done in \(trace.steps.count) step\(trace.steps.count == 1 ? "" : "s")"
        case .needsPerson: return "Needs you"
        case .stuck: return "Stopped — no progress"
        case .maxSteps: return "Stopped — step limit"
        case .timeout: return "Stopped — out of time"
        case .cancelled: return "Stopped"
        case .error: return "Failed"
        }
    }

    private func runTint(_ trace: BrowserTaskTrace) -> Color {
        guard let result = trace.result else { return .accentColor }
        switch result.status {
        case .done, .goalAchieved: return .green
        case .needsPerson: return .orange
        case .stuck, .maxSteps, .timeout, .cancelled, .error: return ChromeColors.secondaryText
        }
    }

    private var trimmedTask: String {
        task.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The tab the driver works on: the first one shared with an agent.
    private var sharedTabID: SidebarItemID? {
        controller.cooperation.sharedTabs.keys.first
    }

    private func startTask() {
        guard !controller.isBrowserTaskRunning, let itemID = sharedTabID else { return }
        guard !trimmedTask.isEmpty else {
            isTaskFocused = true
            return
        }
        guard let credentials = JevCredentials.resolve() else {
            keyMessage = JevCredentials.missingKeyMessage
            return
        }

        keyMessage = nil
        let request = trimmedTask
        task = ""
        Task {
            await controller.runBrowserTask(
                request, on: itemID,
                transport: JevHTTPTransport(credentials: credentials),
                budget: .init(model: credentials.model)
            )
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(controller.cooperation.isPaused ? "Resume agent access" : "Pause all agents") {
                if controller.cooperation.isPaused { controller.resumeAgents() }
                else { controller.pauseAgents() }
            }
            .buttonStyle(.link)
            .font(.caption)

            if !controller.agentActivity.sessions.isEmpty {
                Button("Disconnect all") { _ = controller.disconnectAgentClients() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }

    // MARK: Plumbing

    private var resolvedSession: String {
        controller.agentActivity.sessions.contains(where: { $0.id == sessionID }) ? sessionID : ""
    }

    private var connectionChoices: [NativeMenuPicker.Choice] {
        var choices = [NativeMenuPicker.Choice(id: nil, title: "Choose a connection")]
        if !sessionID.isEmpty && !controller.agentActivity.sessions.contains(where: { $0.id == sessionID }) {
            choices.append(.init(id: sessionID,
                title: selectedSessionName.isEmpty ? "Selected agent disconnected" : selectedSessionName + " · disconnected"))
        }
        return choices + controller.agentActivity.sessions.map { .init(id: $0.id, title: sessionLabel($0.name)) }
    }

    private func initialize() {
        guard !didInitialize else { return }
        didInitialize = true
        sessionID = controller.personTurns.draftSessionID ?? controller.agentActivity.sessions.first?.id ?? ""
        selectedSessionName = controller.agentActivity.sessions.first(where: { $0.id == sessionID })
            .map { sessionLabel($0.name) } ?? ""
        // Setup is a first-run surface. Once anything is connected, opening the agent surface should
        // show the work — connection, sharing, shared tabs — not a form.
        controller.isAgentSetupExpanded = controller.agentActivity.sessions.isEmpty
        hasJevKey = JevCredentials.resolve() != nil
        if let selection = controller.selection { goal = "Help with this selection: " + selection.text.prefix(400) }
    }

    private func chooseSession(_ selected: String) {
        cancelSetupPreparation()
        sessionID = selected
        selectedSessionName = controller.agentActivity.sessions.first(where: { $0.id == selected })
            .map { sessionLabel($0.name) } ?? ""
        let readiness = controller.agentReadiness.status(sessionID: selected.isEmpty ? nil : selected)
        if !readiness.isConnected || !readiness.hasAnswered { controller.isAgentSetupExpanded = true }
    }

    private func cancelSetupPreparation() {
        setupPreparation?.cancel()
        setupPreparation = nil
    }

    private func sessionLabel(_ name: String) -> String {
        String(name.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ").prefix(100))
    }
}
