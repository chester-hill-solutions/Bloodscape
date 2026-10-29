import AppKit
import BaseKit
import Foundation
import SwiftUI
import UI

#if DEBUG
/// The one knob the hill-climb capture probe needs on this view: open the Activity disclosure, which is
/// `@State` by design and has no controller path. `nil` in the product; the probe sets it around a single
/// capture and unsets it. Frozen with the harness (`hillclimb/RUNBOOK.md` §2).
@MainActor
@Observable
public final class AgentWorkPanelCaptureOverride {
    public static let shared = AgentWorkPanelCaptureOverride()
    public var forceActivityExpanded: Bool?
    /// A run trace to draw without running the loop, so the capture harness can photograph the card
    /// deterministically (no network, no key, no page).
    public var forcedTrace: BrowserTaskTrace?
    private init() {}
}
#endif

/// One person-opened home for page requests, agent questions, observed activity, and reviewed work.
public struct AgentWorkPanel: View {
    @Bindable private var controller: BrowserController
    @State private var isContextExpanded = false
    @State private var isActivityExpanded = false
    #if DEBUG
    @State private var capture = AgentWorkPanelCaptureOverride.shared
    #endif
    @State private var saveError: String?
    @FocusState private var isComposerFocused: Bool
    @State private var agentPickerFocusRequest = 0
    @FocusState private var isConsentFocused: Bool
    @FocusState private var isSendFocused: Bool

    public init(controller: BrowserController) { self.controller = controller }
    private var model: PersonTurnModel { controller.personTurns }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label("Agent work", systemImage: "bubble.left.and.bubble.right")
                    .font(.headline)
                Spacer(minLength: 4)
                if controller.cooperation.isPaused {
                    Text("Paused").font(.caption).foregroundStyle(ChromeColors.secondaryText)
                }
                Button { controller.openCooperationControls() } label: {
                    Image(systemName: "slider.horizontal.3")
                    .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .help("Connection and tab control")
                .accessibilityLabel("Connection and tab control")
                Button { controller.closeAgentWorkPanel() } label: {
                    Image(systemName: "xmark")
                    .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .help("Close agent work; requests keep waiting")
                .accessibilityLabel("Close agent work")
            }
            .buttonStyle(.plain)
            .padding(12)
            sectionSwitcher.padding(.horizontal, 12).padding(.bottom, 10)
            if let tabID = controller.activePageSessionTabID {
                pageChip(tabID)
                pageContextStrip
            }
            Divider()
            // A blocked agent is the one thing this surface is *waiting on the person* for, so in the
            // Conversation section its card is pinned above the scroll instead of appended to the end of
            // it: at 900×650 the scroll put "Approve / Deny" below the fold, so a waiting request looked
            // like an idle panel. Review keeps its own space — the card is not part of that section's job.
            if !controller.agentActivity.pendingRequests.isEmpty, !controller.isWorkInboxPresented {
                questions
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.accentColor.opacity(0.06))
                Divider()
            }
            // The bounded run's evidence sits above the conversation, like a blocked request: it is
            // what just happened, and it must not scroll away behind older turns.
            if let trace = resolvedTrace, !controller.isWorkInboxPresented {
                BrowserTaskTraceView(trace: trace) { controller.dismissBrowserTaskTrace() }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                Divider()
            }
            if controller.isWorkInboxPresented {
                reviewInbox
            } else {
                conversationWorkspace
            }
        }
        .background(.regularMaterial)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent work panel")
        .onAppear {
            model.isPresented = true
            model.acknowledgeAnswers()
            if controller.agentActivityFocusSessionID != nil { isActivityExpanded = true }
            if !controller.isWorkInboxPresented { focusComposerIfRequested() }
        }
        .onChange(of: model.composerFocusRequest) { _, _ in
            if !controller.isWorkInboxPresented { focusComposerIfRequested() }
        }
        .onChange(of: controller.agentActivityFocusSessionID) { _, sessionID in
            // A click in the sidebar means "show me what that agent has been doing".
            if sessionID != nil { isActivityExpanded = true }
        }
        .onChange(of: model.activeConversationID) { _, _ in saveError = nil }
    }

    /// The page this thread belongs to. One chat per page means the panel must say *which* page,
    /// otherwise two tabs with similar titles look like one conversation that lost its history.
    @ViewBuilder
    private func pageChip(_ tabID: SidebarItemID) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 9))
                .foregroundStyle(ChromeColors.secondaryText)
            Text(controller.workspace.item(tabID).map { controller.displayTitle(for: $0) } ?? "This page")
                .font(.caption2)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            Text("This page")
                .font(.system(size: 9))
                .foregroundStyle(ChromeColors.secondaryText)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .help("This chat belongs to this page only")
    }

    /// The explicit context attached to this chat. Only a person adds or removes a snapshot; a page
    /// that navigated keeps its text as history and says so rather than pretending to be current.
    @ViewBuilder
    private var pageContextStrip: some View {
        let contexts = controller.activePageSessionSharedContexts
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text("Context")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ChromeColors.secondaryText)
                    .textCase(.uppercase)
                Spacer(minLength: 0)
                Button("Share this page") {
                    Task { await controller.shareActivePageWithChat() }
                }
                .font(.caption2)
                .buttonStyle(.link)
                .help("Attach this page's rendered text to this chat")
            }
            if contexts.isEmpty {
                Text("Only this page. Share a page to add its text here.")
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(contexts) { context in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: context.isStale ? "clock.badge.exclamationmark" : "doc.text")
                            .font(.system(size: 9))
                            .foregroundStyle(context.isStale ? Color.orange : ChromeColors.secondaryText)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(URL(string: context.url)?.host() ?? (context.url.isEmpty ? "Shared page" : context.url))
                                .font(.caption2)
                                .lineLimit(1)
                            if context.isStale {
                                Text("From the previous page")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.orange)
                            }
                        }
                        Spacer(minLength: 0)
                        Button {
                            controller.removeSharedContext(sourceTabID: context.sourceTabID)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .buttonStyle(.plain)
                        .help("Remove this shared context")
                        .accessibilityLabel("Remove shared context")
                    }
                }
            }
            if let error = controller.pageSessionError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.errorText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    /// The Conversation / Review switch.
    ///
    /// Not a `Picker`: the native segmented control draws its selected segment as white-on-#9A9A99
    /// (≈2.8:1) and stands 40 pt tall, so it was both the least legible text in the panel and the
    /// heaviest object in a 380 pt column. This keeps the same two choices, at 26 pt, with `primary`
    /// text on a tinted selection — and it reuses the app's existing `.plain` button convention.
    private var resolvedTrace: BrowserTaskTrace? {
        #if DEBUG
        if let forced = capture.forcedTrace { return forced }
        #endif
        return controller.browserTaskTrace
    }

    private var sectionSwitcher: some View {
        HStack(spacing: 3) {
            sectionButton("Conversation", selected: !controller.isWorkInboxPresented) {
                controller.openAgentWorkPanel()
            }
            sectionButton("Review", selected: controller.isWorkInboxPresented) {
                controller.openWorkReview()
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent work section")
    }

    private func sectionButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(selected ? Color.primary : ChromeColors.secondaryText)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(
                    selected ? Color.primary.opacity(0.12) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var reviewInbox: some View {
        WorkInboxView(items: controller.workspace.workItems,
            onReview: { controller.reviewWork($0, decision: $1, comment: $2) },
            onShowTab: { controller.showWorkTab($0) },
            onKeepTab: { controller.keepAgentTab($0) }, onDismiss: {},
            tabTitle: { controller.item($0).map { controller.displayTitle(for: $0) } },
            onRemove: { controller.removeCompletedWork($0) }, embedded: true,
            reviewRequest: controller.workReviewRequest,
            observation: { controller.workObservation(for: $0) },
            onCheckResult: { work, phrase in
                Task { @MainActor in await controller.checkWorkResult(work, expectedText: phrase) }
            })
    }

    private var conversationWorkspace: some View {
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        PersonTaskStatusView(status: taskStatus) { performTaskAction($0, scroll: scroll) }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                        // Connection belongs to the sidebar's Agent surface, which owns authority:
                        // who is connected, what is shared, pause. This panel owns content — what the
                        // agent said and what it produced — so it points rather than duplicating.
                        HStack(spacing: 6) {
                            Circle()
                                .fill(controller.agentActivity.sessions.isEmpty ? Color.secondary.opacity(0.5) : Color.green)
                                .frame(width: 6, height: 6)
                            Text(connectionSummary)
                                .font(.caption)
                                .foregroundStyle(ChromeColors.secondaryText)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Button("Manage") { controller.openCooperationControls() }
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                        .padding(.horizontal, 12).padding(.bottom, 8)
                        Divider()
                        VStack(alignment: .leading, spacing: 7) {
                            PersonConversationChooser(conversations: model.conversationSummaries,
                                activeID: model.activeConversationID, savedIDs: model.savedConversationIDs,
                                onSelect: { model.selectConversation(id: $0) })
                            conversationSaving
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        Divider()
                        conversation
                        Divider()
                        activity
                    }
                    .padding(12)
                }
                .frame(maxHeight: .infinity)
                Divider()
                composer.padding(12)
            }
        }
    }

    private var taskStatus: PersonTaskStatus {
        .project(conversationID: model.activeConversationID, turns: model.turns,
                 question: model.composer, context: model.draftContext, sessionID: model.draftSessionID,
                 connectedSessionIDs: Set(controller.agentActivity.sessions.map(\.id)),
                 requiresConsent: model.requiresConsent, hasConsent: model.hasConsent,
                 isRevision: model.draftRevision != nil, isRevisionCurrent: model.isDraftRevisionCurrent,
                 keptAnswerIDs: controller.keptPersonAnswerIDs,
                 savedConversations: model.conversationSummaries, savedConversationIDs: model.savedConversationIDs)
    }

    /// One line for the panel's header: who is connected, or that nobody is.
    private var connectionSummary: String {
        let names = controller.agentActivity.sessions.map(\.name)
        guard !names.isEmpty else { return "No agent connected" }
        return names.joined(separator: ", ") + (controller.cooperation.isPaused ? " · paused" : " · connected")
    }

    private var isPrivateConversation: Bool {
        model.draftContext?.isPrivate == true || model.conversationSummaries
            .first(where: { $0.id == model.activeConversationID })?.isPrivate == true
    }

    private var conversationSaving: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if isPrivateConversation {
                    Label("Private · temporary", systemImage: "eye.slash")
                        .help("Private conversations are never saved on this Mac. Keep this browser session open to retain them.")
                } else if model.isActiveConversationSaved {
                    Label("Saved on this Mac", systemImage: "internaldrive")
                        .help("Source snapshots, drafts and replies are stored locally. Reconnect explicitly to send after reopening.")
                    Spacer(minLength: 4)
                    Button("Stop saving") {
                        do { try model.stopSavingActiveConversation(); saveError = nil }
                        catch { saveError = String(describing: error) }
                    }
                    .help("Remove the local saved copy while retaining this live conversation.")
                } else {
                    Button("Save on this Mac") {
                        do { try model.saveActiveConversation(); saveError = nil }
                        catch { saveError = String(describing: error) }
                    }
                    .disabled(!model.canSaveActiveConversation)
                    .help("Save this captured source, draft and replies locally, including future updates. Reconnect explicitly to send after reopening.")
                    Spacer(minLength: 0)
                    Text("Temporary until saved").foregroundStyle(ChromeColors.secondaryText)
                }
            }
            .font(.caption2).controlSize(.small)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Local saving for the selected conversation")
            if let error = saveError ?? model.storageError {
                Text("Local saving: " + error).font(.caption2).foregroundStyle(ChromeColors.errorText)
                    .lineLimit(3).help(error).textSelection(.enabled)
            }
        }
    }

    private func performTaskAction(_ action: PersonTaskStatus.Action, scroll: ScrollViewProxy) {
        switch action {
        case .connect: controller.openCooperationControls()
        case .chooseAgent: agentPickerFocusRequest &+= 1
        case .writeQuestion: isComposerFocused = true
        case .reviewContext: isContextExpanded = true
        case .sendRequest: controller.sendPersonTurn()
        case .choosePage:
            Task { @MainActor in await controller.askAboutCurrentPage() }
        case .newQuestion: model.startNewQuestion()
        case .cancel(let id): model.cancel(id: id)
        case .retry(let id):
            if let turn = model.turns.first(where: { $0.id == id }) { controller.retryPersonTurn(turn) }
        case .reviewReply(let id): scroll.scrollTo(id, anchor: .top)
        case .reviewSavedWork:
            controller.openWorkReview()
        case .resumeSavedConversation(let id): model.selectConversation(id: id)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.draftRevision == nil ? "Ask about this page" : "Revise the selected passage")
                .font(.subheadline.weight(.semibold))
            if controller.agentActivity.sessions.isEmpty {
                Text("Connect an agent to send a request. Your draft stays here.")
                    .font(.caption).foregroundStyle(ChromeColors.secondaryText)
                Button("Connect an agent") { controller.openCooperationControls() }
            } else {
                HStack {
                    Text("Agent")
                    NativeMenuPicker("Agent", choices: recipientChoices,
                        selection: Binding(get: { model.draftSessionID }, set: { model.draftSessionID = $0 }),
                        focusRequest: agentPickerFocusRequest, onNext: { isComposerFocused = true })
                        .frame(height: 26)
                        .disabled(model.draftRevision != nil)
                }
            }

            if let revision = model.draftRevision {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Passage to replace").font(.caption.weight(.semibold))
                    ScrollView {
                        Text(revision.quote).font(.caption).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 70)
                    Text("Your instruction will replace only this passage. The rest of the answer stays unchanged.")
                        .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                    Text(controller.agentActivity.sessions.contains(where: { $0.id == model.draftSessionID })
                        ? "A revision uses its original agent session. Start a blank question to use another agent."
                        : "The original agent disconnected. This revision stays saved; a different agent needs a new question.")
                        .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                    Button("New question for another agent") { model.startNewQuestion() }
                        .font(.caption)
                        .help("Keep this revision draft and open a blank question with the same captured source")
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
            }

            if let context = model.draftContext {
                DisclosureGroup("Page context", isExpanded: $isContextExpanded) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Page excerpt").font(.caption2.weight(.semibold)).foregroundStyle(ChromeColors.secondaryText)
                        ScrollView {
                            Text(context.text).font(.caption).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 100)
                        Text(context.url).font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                            .lineLimit(2).textSelection(.enabled)
                        if context.isPrivate {
                            Label("Private page — conversation is not saved", systemImage: "eye.slash")
                                .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                        }
                    }
                    .padding(.top, 6)
                }
            } else {
                Text("Select text or right-click an element on a page, then choose Ask Agent.")
                    .font(.caption).foregroundStyle(ChromeColors.secondaryText)
            }

            TextEditor(text: Binding(get: { model.composer }, set: { model.composer = $0 }))
                .font(.body)
                .scrollContentBackground(.hidden)
                .focused($isComposerFocused)
                .frame(height: 64)
                .padding(4)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .overlay(alignment: .topLeading) {
                    if model.composer.isEmpty {
                        Text("What would you like to ask?")
                            .foregroundStyle(ChromeColors.secondaryText)
                            .padding(.horizontal, 9).padding(.vertical, 12)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("What would you like to ask?")
                .disabled(model.draftContext == nil)
                .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")], phases: .down) { key in
                    guard key.modifiers.isEmpty || key.modifiers == .shift else { return .ignored }
                    if key.modifiers == .shift {
                        guard !controller.agentActivity.sessions.isEmpty, model.draftRevision == nil else { return .ignored }
                        agentPickerFocusRequest &+= 1
                    }
                    else if model.requiresConsent { isConsentFocused = true }
                    else { isSendFocused = true }
                    return .handled
                }
            if model.requiresConsent {
                Toggle("Send this excerpt and page address to the selected agent", isOn: Binding(
                    get: { model.hasConsent }, set: { model.hasConsent = $0 }))
                    .font(.caption)
                    .focusable(interactions: .edit)
                    .focused($isConsentFocused)
                    .onKeyPress(.space) {
                        model.hasConsent.toggle()
                        return .handled
                    }
                    .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")], phases: .down) { key in
                        guard key.modifiers.isEmpty || key.modifiers == .shift else { return .ignored }
                        if key.modifiers == .shift { isComposerFocused = true }
                        else {
                            guard canSend else { return .ignored }
                            isSendFocused = true
                        }
                        return .handled
                    }
            }
            Text("Sending context does not grant control of this tab.")
                .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
            if let error = model.errorMessage {
                Text(error).font(.caption).foregroundStyle(ChromeColors.errorText)
            }
            if model.composer.utf8.count > 4_096 {
                Text("The question is too long. Shorten it before sending.").font(.caption).foregroundStyle(ChromeColors.errorText)
            }
            HStack {
                if !model.composer.isEmpty || model.draftRevision != nil {
                    Button("Clear draft") { model.clearDraft() }
                        .font(.caption)
                        .help("Clear this question and revision target, keeping the captured page context")
                }
                Spacer()
                Button(model.draftRevision == nil ? "Send request" : "Send revision request") { controller.sendPersonTurn() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .focusable(interactions: .edit)
                    .focused($isSendFocused)
                    .onKeyPress(.space) {
                        guard canSend else { return .ignored }
                        controller.sendPersonTurn()
                        return .handled
                    }
            }
            Text("⌘↩ sends · Return adds a line").font(.caption2).foregroundStyle(ChromeColors.secondaryText)
        }
    }

    private var canSend: Bool {
        model.draftContext != nil && !model.composer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && model.composer.utf8.count <= 4_096 && (!model.requiresConsent || model.hasConsent)
            && controller.agentActivity.sessions.contains { $0.id == model.draftSessionID }
    }

    private var recipientChoices: [NativeMenuPicker.Choice] {
        var choices = [NativeMenuPicker.Choice(id: nil, title: "Choose an agent")]
        if let selected = model.draftSessionID, !controller.agentActivity.sessions.contains(where: { $0.id == selected }) {
            choices.append(.init(id: selected, title: "Disconnected agent"))
        }
        return choices + controller.agentActivity.sessions.map { .init(id: $0.id, title: $0.name) }
    }

    private func focusComposerIfRequested() {
        guard model.draftContext != nil, model.isPresented else { return }
        let request = model.composerFocusRequest
        let nativeFocus = PersonNativeFocusSnapshot.capture(in: controller.activeTab?.view.window ?? NSApp?.keyWindow)
        let editorGeneration = controller.personEditorIntentGeneration
        let addressFocus = controller.omniboxFocusRequest
        let findFocus = controller.findFocusRequest
        // Apply after the mounting/update transaction so SwiftUI can install the text field first.
        DispatchQueue.main.async {
            guard model.isPresented, !controller.isWorkInboxPresented,
                  model.draftContext != nil, model.composerFocusRequest == request,
                  nativeFocus.isCurrent(in: controller.activeTab?.view.window ?? NSApp?.keyWindow),
                  controller.personEditorIntentGeneration == editorGeneration,
                  controller.omniboxFocusRequest == addressFocus, controller.findFocusRequest == findFocus else { return }
            isComposerFocused = true
        }
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Conversation").font(.subheadline.weight(.semibold))
            if model.displayedTurns.isEmpty {
                Text(isPrivateConversation ? "Private requests and replies stay in this browser session."
                    : "Conversations stay temporary until you choose Save on this Mac. Reconnect explicitly to send after reopening.")
                    .font(.caption).foregroundStyle(ChromeColors.secondaryText)
            }
            ForEach(model.displayedTurns.reversed()) { turn in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("You → " + sessionLabel(turn.sessionID)).font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Spacer()
                        Text(turn.createdAt, style: .relative).font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                    }
                    sourceChip(turn.context)
                    Text(turn.question).font(.callout).textSelection(.enabled)
                    if turn.revision != nil {
                        Text("Requested a passage revision").font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                    }
                    Text(stateLabel(turn.state)).font(.caption).foregroundStyle(ChromeColors.secondaryText)
                    if let answer = turn.answer {
                        Text("Agent reply").font(.caption.weight(.semibold)).foregroundStyle(ChromeColors.secondaryText)
                        SelectableReplyText(text: answer) { start, length in
                            prepareRevision(turn, start: start, length: length)
                        }
                        Text("Select a passage and right-click to revise it.").font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                        sourceEvidence(turn)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                Button("Follow up") { model.followUp(turn: turn) }
                                Button("Revise answer") { prepareRevision(turn, start: 0, length: answer.utf16.count) }
                                    .help("Prepare an instruction to revise the entire answer")
                            }
                            HStack(spacing: 10) {
                                Button("Copy answer and sources") { controller.copyPersonAnswer(turn) }
                                    .help("Copy this answer with its captured source address and quoted excerpts")
                                Button(controller.keptPersonAnswerIDs.contains(turn.id) ? "Answer kept" : "Keep answer") {
                                    controller.keepPersonAnswer(turn)
                                }
                                .disabled(controller.keptPersonAnswerIDs.contains(turn.id))
                            }
                        }
                        .font(.caption)
                    } else if turn.state == .pending || turn.state == .received {
                        Button("Cancel request") { model.cancel(id: turn.id) }.font(.caption)
                        waitingRecovery(turn)
                    } else {
                        Button("Review retry draft") { controller.retryPersonTurn(turn) }
                            .font(.caption)
                            .help("Review the original question and excerpt, choose a connected agent, then send")
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                .id(turn.id)
            }
        }
    }

    private func waitingRecovery(_ turn: PersonTurn) -> some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            if Date().timeIntervalSince(turn.updatedAt) >= AgentReadinessModel.waitingWindow {
                let status = controller.agentReadiness.status(sessionID: turn.sessionID)
                VStack(alignment: .leading, spacing: 6) {
                    Text(turn.state == .pending ? "Still waiting for a reply." : "No answer yet.")
                        .font(.caption.weight(.semibold))
                    Text("The request was delivered over this connection. You can keep waiting, or cancel it and review a retry. A retry is sent only after your confirmation.")
                        .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                    if !status.isConnected {
                        Button("Connection and setup") { controller.openCooperationControls() }.font(.caption)
                    }
                    Button("Cancel and review retry") {
                        model.cancel(id: turn.id)
                        controller.retryPersonTurn(turn)
                    }.font(.caption)
                }
            }
        }
    }

    @ViewBuilder
    private func sourceEvidence(_ turn: PersonTurn) -> some View {
        if !turn.sourceQuotes.isEmpty {
            let current = controller.personContextIsCurrent(turn.context)
            VStack(alignment: .leading, spacing: 7) {
                Text("Matched in sent excerpt").font(.caption.weight(.semibold)).foregroundStyle(ChromeColors.secondaryText)
                ForEach(Array(turn.sourceQuotes.enumerated()), id: \.offset) { _, quote in
                    Text("“" + quote + "”").font(.caption).textSelection(.enabled)
                    Button("Show source") { controller.showPersonTurnSource(turn, quote: quote) }
                        .font(.caption)
                        .disabled(!current)
                }
                Text(turn.context.url).font(.caption2).foregroundStyle(ChromeColors.secondaryText).lineLimit(2).textSelection(.enabled)
                if !current {
                    Text("The page changed or closed. These quotes belong to the excerpt originally sent.")
                        .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                }
            }
            .padding(8)
            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 7))
        }
    }

    private func prepareRevision(_ turn: PersonTurn, start: Int, length: Int) {
        do { try model.revise(turn: turn, startUTF16: start, lengthUTF16: length) }
        catch { model.errorMessage = String(describing: error) }
    }

    private func sourceChip(_ context: PersonTurnContext) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: context.kind == .selection ? "text.quote" : "cursorarrow")
                Text(context.kind == .selection ? "Selected text" : context.kind == .element ? "Page element" : "Page excerpt")
                if !controller.personContextIsCurrent(context) {
                    Text("· captured earlier").foregroundStyle(ChromeColors.secondaryText)
                }
            }
            Text(context.url).lineLimit(1).textSelection(.enabled)
        }
        .font(.caption2)
        .foregroundStyle(ChromeColors.secondaryText)
        .accessibilityElement(children: .combine)
    }

    private func sessionLabel(_ id: String) -> String {
        let name = controller.agentActivity.sessions.first { $0.id == id }?.name ?? "Disconnected agent"
        return name + " · " + String(id.suffix(6))
    }

    private var questions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("The agent needs your answer").font(.subheadline.weight(.semibold))
            ForEach(controller.agentActivity.pendingRequests) { request in
                AgentRequestCard(controller: controller, request: request)
            }
        }
    }

    private var activity: some View {
        DisclosureGroup("Activity", isExpanded: activityExpansion) {
            VStack(alignment: .leading, spacing: 8) {
                if let sessionID = controller.agentActivityFocusSessionID {
                    HStack(spacing: 6) {
                        Text("Showing \(sessionName(sessionID))")
                            .font(.caption2)
                            .foregroundStyle(ChromeColors.secondaryText)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button("Show all") { controller.agentActivityFocusSessionID = nil }
                            .buttonStyle(.link)
                            .font(.caption2)
                    }
                }
                if let observed = controller.agentActivity.mostRecentInFlight {
                    Text("Observed now: " + controller.activityDescription(for: observed)).font(.caption)
                }
                if let status = controller.agentActivity.latestStatus {
                    Text("Agent says: " + status.text).font(.caption).foregroundStyle(ChromeColors.secondaryText)
                }
                AgentActivityLogView(
                    controller: controller,
                    sessionID: controller.agentActivityFocusSessionID
                )
            }
            .padding(.top, 8)
        }
    }

    private func sessionName(_ id: String) -> String {
        controller.agentActivity.sessions.first { $0.id == id }?.name ?? "this agent"
    }

    /// The Activity disclosure is `@State`, so the probe drives it through the capture override rather
    /// than through a controller flag the product does not have.
    private var activityExpansion: Binding<Bool> {
        Binding(
            get: {
                #if DEBUG
                if let forced = capture.forceActivityExpanded { return forced }
                #endif
                return isActivityExpanded
            },
            set: { isActivityExpanded = $0 }
        )
    }

    private func stateLabel(_ state: PersonTurn.State) -> String {
        switch state {
        case .pending: "Queued — the agent has not picked this up yet."
        case .received: "Received by the agent — waiting for an answer."
        case .answered: "Answered"
        case .cancelled: "Cancelled. Later answers will be refused."
        case .disconnected: "Agent disconnected. This request will not resend."
        case .expired: "No answer within five minutes. Prepare a follow-up to try again."
        }
    }
}
