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
    /// The sidebar used to carry this section inline. It is now an advanced sheet opened from the
    /// Agent panel's ⋯ menu, so the header and the 340 pt cap are optional.
    var showsHeader = true
    var maxContentHeight: CGFloat? = 340
    @State private var sessionID = ""
    @State private var didInitialize = false
    @State private var setupPreparation: Task<Void, Never>?
    @State private var goal = ""
    @State private var isGoalEditorPresented = false
    @State private var task = ""
    @State private var keyMessage: String?
    @FocusState private var isTaskFocused: Bool
    /// Resolved once on appear: the section is mounted for the whole run, and re-reading the key file
    /// on every body evaluation would be a syscall per hover.
    @State private var hasJevKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                Divider()
                header
            }
            if controller.isCooperationPresented {
                if showsHeader { Divider() }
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
            maintenanceMenu
        }
        .padding(.trailing, 10)
    }

    /// Maintenance, not work: pause, setup, and the one act that ends every session.
    ///
    /// These used to be a block at the bottom of the expanded section, which made the surface look
    /// like it had a settings page inside it. They are a header menu now; the body is about the work.
    private var maintenanceMenu: some View {
        Menu {
            Button(controller.cooperation.isPaused ? "Resume agent access" : "Pause all agents") {
                if controller.cooperation.isPaused { controller.resumeAgents() }
                else { controller.pauseAgents() }
            }
            Divider()
            Button("Set up an agent") {
                controller.isAgentSetupExpanded = true
                controller.isCooperationPresented = true
            }
            if !controller.agentActivity.sessions.isEmpty {
                Divider()
                Button("Disconnect all") { _ = controller.disconnectAgentClients() }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 10))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Agent actions")
        .accessibilityLabel("Agent actions")
    }

    private var toggleHeader: some View {
        Button { controller.isCooperationPresented.toggle() } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text("Agent")
                    .font(.system(size: 11, weight: .semibold))
                if controller.cdpWarning != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                        .help("DevTools is on and outside the agent surface")
                }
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
        let base = names.isEmpty
            ? "No agent connected"
            : names.joined(separator: ", ") + (controller.cooperation.isPaused ? " · paused" : "")
        return controller.cdpWarning == nil ? base : base + " · DevTools unmediated"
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
                // The unmediated path is stated first when it is open: it is the one thing on this
                // surface that the person cannot supervise through the agent bar.
                devtoolsWarning
                if !controller.pendingNativeSurfaces.isEmpty {
                    waitingSurfaces
                    Divider()
                }
                // First, when a tab is already shared: authority is settled, and the next question is
                // what to do with it. Connection and setup are maintenance and can wait below.
                if sharedTabID != nil {
                    taskRunner
                    Divider()
                }
                if controller.agentActivity.sessions.isEmpty || controller.isAgentSetupExpanded {
                    connectionControls
                    Divider()
                    shareCurrentTab
                } else {
                    // Keep takeover reachable in a short window; connection maintenance follows it.
                    shareCurrentTab
                    Divider()
                    connectionControls
                }
                if !otherAgentTabRows.isEmpty {
                    Divider()
                    agentTabs
                }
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
        // Bounded in the sidebar so the section can never take the tab list with it; the sheet
        // passes a taller cap.
        .frame(maxHeight: maxContentHeight)
        // CDP attachment is a kernel fact, not an event the browser is told about. Poll only while
        // this surface is mounted; the table read is cheap and the app's own captures open no socket.
        .task(id: controller.settings.remoteDebuggingEnabled) {
            while !Task.isCancelled {
                controller.refreshCDPAttachments()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var connectionControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            agents
            if controller.agentActivity.sessions.isEmpty || controller.isAgentSetupExpanded {
                setup
            }
        }
    }

    @ViewBuilder
    private var devtoolsWarning: some View {
        if let warning = controller.cdpWarning {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                    Text("DevTools is unmediated")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                Text(warning)
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if let clients = controller.cdpStatus.attachedClients, clients > 0 {
                        Text("\(clients) client\(clients == 1 ? "" : "s") attached")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    Button("Turn off DevTools") {
                        controller.settings.remoteDebuggingEnabled = false
                        controller.cooperationMessage = "DevTools will be off after the next relaunch."
                    }
                    .font(.caption2)
                    .buttonStyle(.link)
                }
            }
            .padding(8)
            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.orange.opacity(0.35), lineWidth: 1)
            )
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var waitingSurfaces: some View {
        let notices = controller.pendingNativeSurfaces
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                heading("Waiting for you")
                Spacer(minLength: 4)
                Text("\(notices.count)")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ChromeColors.secondaryText)
            }
            ForEach(notices) { notice in
                HStack(spacing: 6) {
                    Image(systemName: notice.surface.kind == .fileChooser
                          ? "doc" : notice.surface.kind == .httpAuth ? "lock" : "exclamationmark.bubble")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                    Button {
                        revealAgentItem(notice.itemID, in: controller)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(notice.title.isEmpty ? "This tab" : notice.title)
                                .font(.system(size: 11))
                                .lineLimit(1)
                            Text("\(notice.action) · \(notice.surface.origin)")
                                .font(.caption2)
                                .foregroundStyle(ChromeColors.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Show the tab that is waiting")
                    Button("Cancel") { controller.cancelPendingSurface(notice) }
                        .font(.caption2)
                        .buttonStyle(.link)
                        .help("Cancel this \(notice.action.lowercased()); the page stays where it is")
                }
            }
        }
        .padding(8)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(ChromeColors.secondaryText)
            .textCase(.uppercase)
    }

    /// Who is connected, as rows rather than a picker.
    ///
    /// The picker asked the person to choose a connection before doing anything, then repeated the
    /// same names in a summary underneath. A row is one object: click the name to open that agent's
    /// activity, or use its trailing control to jump to the last tab it touched.
    private var agents: some View {
        VStack(alignment: .leading, spacing: 4) {
            if controller.agentActivity.sessions.isEmpty {
                Text("No agent connected")
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
            } else {
                ForEach(controller.agentActivity.sessions) { session in
                    agentRow(session)
                }
            }
        }
    }

    private func agentRow(_ session: AgentSessionInfo) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(controller.cooperation.isPaused ? Color.orange : Color.green)
                .frame(width: 6, height: 6)

            Button {
                openActivity(for: session)
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(sessionLabel(session.name))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    if let detail = activityLine(for: session) {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(ChromeColors.secondaryText)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open \(sessionLabel(session.name))'s activity")
            .accessibilityLabel("\(sessionLabel(session.name)), \(controller.cooperation.isPaused ? "paused" : "connected")")
            .accessibilityValue(activityLine(for: session) ?? "")

            if latestItemID(for: session.id) != nil {
                Button {
                    jumpToLatestTab(for: session)
                } label: {
                    Image(systemName: "arrow.up.forward.square")
                        .font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .help("Show the last tab this agent acted on")
                .accessibilityLabel("Show \(sessionLabel(session.name))'s latest tab")
            }

            Button {
                _ = controller.disconnectAgentClient(sessionID: session.id)
            } label: {
                Image(systemName: "xmark.circle")
                    .font(.system(size: 10))
            }
            .buttonStyle(.plain)
            .help("Disconnect \(sessionLabel(session.name)) — the other agents stay attached")
            .accessibilityLabel("Disconnect \(sessionLabel(session.name))")
        }
        .padding(.vertical, 2)
    }

    private func activityLine(for session: AgentSessionInfo) -> String? {
        if let action = controller.agentActivity.inFlight[session.id] {
            return "Now: " + controller.activityDescription(for: action)
        }
        if let status = controller.agentActivity.statuses[session.id] {
            return "Says: " + status.text
        }
        if let entry = controller.agentActivity.log.last(where: { $0.sessionID == session.id }) {
            return "Last: " + entry.tool
        }
        return controller.cooperation.isPaused ? "Paused" : nil
    }

    private func latestItemID(for sessionID: String) -> SidebarItemID? {
        controller.latestAgentActivityItemID(sessionID: sessionID)
    }

    private func openActivity(for session: AgentSessionInfo) {
        cancelSetupPreparation()
        sessionID = session.id
        controller.openAgentActivity(for: session.id)
    }

    private func jumpToLatestTab(for session: AgentSessionInfo) {
        guard let itemID = latestItemID(for: session.id) else { return }
        revealAgentItem(itemID, in: controller)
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

    /// Sharing is one act with an optional sentence, not a form.
    ///
    /// The goal field used to sit open under the button, so the surface asked every person to consider
    /// a prompt before they could hand over a tab. It is now a popover: the primary button shares
    /// immediately, and the menu is where a goal or the copyable task prompt lives.
    private var shareCurrentTab: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("Tab access")
            if let item = controller.activeItem {
                let shared = controller.cooperation.sharedTabs[item.id]
                Text(controller.displayTitle(for: item))
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                if let shared {
                    Label(shared.control == .agent
                          ? "Shared with " + controller.agentSessionName(for: shared.sessionID)
                          : "You control this tab",
                          systemImage: shared.control == .agent ? "person.crop.circle.badge.checkmark" : "hand.raised")
                        .font(.caption2)
                        .foregroundStyle(ChromeColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !goal.isEmpty {
                    HStack(spacing: 4) {
                        Text(goal)
                            .font(.caption2)
                            .foregroundStyle(ChromeColors.secondaryText)
                            .lineLimit(1)
                        Button("Edit") { isGoalEditorPresented = true }
                            .buttonStyle(.link)
                            .font(.caption2)
                    }
                }

                HStack(spacing: 6) {
                    if let shared {
                        if shared.control == .agent {
                            Button("Take over") { controller.takeOverTab(item.id) }
                                .controlSize(.regular).frame(minHeight: 24)
                        } else {
                            Button("Hand back") { controller.handBackTab(item.id) }
                                .controlSize(.regular).frame(minHeight: 24)
                                .disabled(controller.cooperation.isPaused)
                                .help("Hand this tab back to the agent; it must read your latest changes first")
                        }
                    } else {
                        Button("Share this tab") { shareActiveTab() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular).frame(minHeight: 24)
                            .disabled(!canShareActiveTab)
                    }

                    Menu {
                        if shared != nil {
                            Button("Share with selected agent") { shareActiveTab() }
                                .disabled(!canShareActiveTab)
                        }
                        Button(goal.isEmpty ? "Add a goal…" : "Edit goal…") {
                            isGoalEditorPresented = true
                        }
                        if !goal.isEmpty {
                            Button("Clear goal") { goal = "" }
                        }
                        Divider()
                        Button("Copy task prompt") { copyTaskPrompt() }
                        if shared != nil {
                            Divider()
                            Button("Stop sharing") { controller.stopSharingTab(item.id) }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 10))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Tab access options")
                }
            } else {
                Text("Open a page to share it.")
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
            }
        }
        .popover(isPresented: $isGoalEditorPresented, arrowEdge: .bottom) {
            goalEditor
        }
    }

    private var canShareActiveTab: Bool {
        guard let item = controller.activeItem else { return false }
        return !resolvedSession.isEmpty
            && CooperationModel.origin(of: controller.live(item.id).url ?? item.url) != nil
    }

    private func shareActiveTab() {
        guard let item = controller.activeItem else { return }
        controller.shareTab(item.id, with: resolvedSession, goal: goal)
    }

    private func copyTaskPrompt() {
        NSPasteboard.general.clearContents()
        let copied = NSPasteboard.general.setString(
            "Use CrabScape's get_cooperation tool to pick up my shared tab. " + goal
            + " Read the current page first, prepare the work, then use submit_work so I can review it.",
            forType: .string)
        controller.cooperationMessage = copied
            ? "Task prompt copied. Send it to your connected agent."
            : "The task prompt could not be copied. Try again."
    }

    private var goalEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What should the agent prepare?")
                .font(.caption.weight(.semibold))
            TextField("", text: $goal, prompt: Text("e.g. find the price"), axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
            HStack(spacing: 8) {
                if !goal.isEmpty {
                    Button("Clear") { goal = "" }
                        .font(.caption)
                }
                Spacer()
                Button("Cancel") { isGoalEditorPresented = false }
                Button("Share") {
                    shareActiveTab()
                    isGoalEditorPresented = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canShareActiveTab)
            }
        }
        .padding(12)
        .frame(width: 300)
    }

    /// Every tab that involves an agent, as one list.
    ///
    /// Shared tabs, tabs the person took over, and tabs an agent closed used to be three sections with
    /// three different button styles. They are one object — a tab with a state — so they are one list:
    /// the title opens the tab, the chip says who has it, and the menu holds the actions.
    private enum AgentTabState {
        case sharedAgent
        case sharedPerson
        case held
        case closed

        var label: String {
            switch self {
            case .sharedAgent: "Agent"
            case .sharedPerson: "You"
            case .held: "Yours"
            case .closed: "Closed"
            }
        }

        var tint: Color {
            switch self {
            case .sharedAgent: .accentColor
            case .sharedPerson: .secondary
            case .held: .orange
            case .closed: .secondary
            }
        }
    }

    private struct AgentTabRow: Identifiable {
        let id: String
        let itemID: SidebarItemID
        let title: String
        let state: AgentTabState
        let sessionID: String?
    }

    private var agentTabRows: [AgentTabRow] {
        var rows: [AgentTabRow] = []
        var seen: Set<SidebarItemID> = []

        for tab in controller.cooperation.sharedTabs.values.sorted(by: { $0.itemID.rawValue < $1.itemID.rawValue }) {
            guard seen.insert(tab.itemID).inserted, let item = controller.item(tab.itemID) else { continue }
            rows.append(AgentTabRow(
                id: "shared-\(tab.itemID.rawValue)",
                itemID: tab.itemID,
                title: controller.displayTitle(for: item),
                state: tab.control == .agent ? .sharedAgent : .sharedPerson,
                sessionID: nil
            ))
        }
        for itemID in controller.agentHeldTabs {
            guard seen.insert(itemID).inserted, let item = controller.item(itemID) else { continue }
            rows.append(AgentTabRow(
                id: "held-\(itemID.rawValue)",
                itemID: itemID,
                title: controller.displayTitle(for: item),
                state: .held,
                sessionID: nil
            ))
        }
        for sessionID in controller.closedAgentTabSessionIDs {
            for item in controller.closedAgentTabs(for: sessionID) {
                guard seen.insert(item.id).inserted else { continue }
                rows.append(AgentTabRow(
                    id: "closed-\(sessionID)-\(item.id.rawValue)",
                    itemID: item.id,
                    title: controller.displayTitle(for: item),
                    state: .closed,
                    sessionID: sessionID
                ))
            }
        }
        return rows
    }

    /// The active shared tab already has its state and actions in the access card above.
    private var otherAgentTabRows: [AgentTabRow] {
        agentTabRows.filter { row in
            row.itemID != controller.activeItem?.id || controller.cooperation.sharedTabs[row.itemID] == nil
        }
    }

    private var agentTabs: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                heading("Other tabs")
                Spacer(minLength: 4)
                Text("\(otherAgentTabRows.count)")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ChromeColors.secondaryText)
            }
            ForEach(otherAgentTabRows) { row in
                tabRow(row)
            }
        }
    }

    private func tabRow(_ row: AgentTabRow) -> some View {
        HStack(spacing: 6) {
            if row.state == .closed {
                Text(row.title)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            } else {
                Button { revealAgentItem(row.itemID, in: controller) } label: {
                    Text(row.title)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show this tab")
            }

            Text(row.state.label)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(row.state.tint)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(row.state.tint.opacity(0.12), in: Capsule())

            if controller.agentActivity.sessions.count > 1,
               let sessionID = row.sessionID,
               !controller.agentSessionName(for: sessionID).isEmpty {
                Text(controller.agentSessionName(for: sessionID))
                    .font(.system(size: 9))
                    .foregroundStyle(ChromeColors.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 2)

            tabMenu(row)
        }
        .padding(.vertical, 2)
        .help(row.state == .closed ? "Closed by \(controller.agentSessionName(for: row.sessionID ?? ""))" : "")
    }

    @ViewBuilder
    private func tabMenu(_ row: AgentTabRow) -> some View {
        Menu {
            if row.state == .closed, let sessionID = row.sessionID {
                Button("Restore") {
                    _ = controller.restoreAgentClosedTab(row.itemID, sessionID: sessionID)
                }
                Button("Keep in Archive") {
                    controller.archiveAgentClosedTab(row.itemID, sessionID: sessionID)
                }
            } else {
                Button("Show tab") { revealAgentItem(row.itemID, in: controller) }
                switch row.state {
                case .sharedAgent:
                    Button("Take over") { controller.takeOverTab(row.itemID) }
                case .sharedPerson:
                    Button("Hand back") { controller.handBackTab(row.itemID) }
                        .disabled(controller.cooperation.isPaused)
                case .held:
                    Button("Hand back") { controller.handBackTab(row.itemID) }
                        .disabled(controller.cooperation.isPaused)
                case .closed:
                    EmptyView()
                }
                if row.state == .sharedAgent || row.state == .sharedPerson {
                    Divider()
                    Button("Stop sharing") { controller.stopSharingTab(row.itemID) }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 10))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Actions for \(row.title)")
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

    /// The task entry belongs to the active shared tab, and only while an agent may control it.
    private var sharedTabID: SidebarItemID? {
        controller.browserTaskTargetID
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

    // MARK: Plumbing

    private var resolvedSession: String {
        controller.agentActivity.sessions.contains(where: { $0.id == sessionID }) ? sessionID : ""
    }

    private func initialize() {
        guard !didInitialize else { return }
        didInitialize = true
        sessionID = controller.personTurns.draftSessionID ?? controller.agentActivity.sessions.first?.id ?? ""
        // Setup is a first-run surface. Once anything is connected, opening the agent surface should
        // show the work — agents, sharing, shared tabs — not a form. An explicit "Set up an agent…"
        // sets the flag first; do not collapse it on the way in.
        if controller.agentActivity.sessions.isEmpty {
            controller.isAgentSetupExpanded = true
        }
        hasJevKey = JevCredentials.resolve() != nil
        if let selection = controller.selection { goal = "Help with this selection: " + selection.text.prefix(400) }
    }

    private func cancelSetupPreparation() {
        setupPreparation?.cancel()
        setupPreparation = nil
    }

    private func sessionLabel(_ name: String) -> String {
        String(name.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ").prefix(100))
    }
}
