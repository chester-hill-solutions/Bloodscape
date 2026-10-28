import AppKit
import BaseKit
import SwiftUI
import UI

/// Person-opened setup: connection evidence changes the checklist, never the person's context.
struct AgentSetupView: View {
    @Bindable var controller: BrowserController
    let sessionID: String
    @Binding var preparation: Task<Void, Never>?
    @State private var configurationFeedback: CopyFeedback?
    @State private var isConfigurationExpanded = false
    @State private var isRecoveryExpanded = false
    @State private var isCLIExpanded = false
    @State private var preparationFeedback: String?

    private struct CopyFeedback {
        let message: String
        let succeeded: Bool
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            let selected = sessionID.isEmpty ? nil : sessionID
            let readiness = controller.agentReadiness.status(sessionID: selected)
            let status = AgentSetupStatus.project(sessionID: selected, readiness: readiness,
                                                  hasExistingConversation: controller.hasAgentSetupConversation)
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Which agent app do you use?").font(.callout.weight(.semibold))
                    NativeMenuPicker("Agent app", choices: [.init(id: nil, title: "Choose your app")]
                        + AgentSetupClient.allCases.map { .init(id: $0.rawValue, title: $0.name) },
                        selection: Binding(get: { controller.agentSetupClient?.rawValue }, set: { chooseClient($0) }),
                        focusRequest: 0)
                        .frame(height: 26)
                    Text("Your agent runs in that app. This choice shows its setup steps; it does not connect or share a page.")
                        .font(.caption).foregroundStyle(ChromeColors.secondaryText)
                }
                Text(status.title).font(.subheadline.weight(.semibold))
                Text(status.detail).font(.callout).foregroundStyle(ChromeColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                DisclosureGroup("Need help with this step?", isExpanded: $isRecoveryExpanded) {
                    Text(controller.agentSetupClient?.recovery(for: status.phase,
                        hasConnectedAgents: !controller.agentActivity.sessions.isEmpty,
                        hasExistingConversation: controller.hasAgentSetupConversation)
                        ?? "Choose your agent app above for its setup and recovery steps. If it is already connected, select its connection at the top.")
                        .font(.caption).foregroundStyle(ChromeColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 5)
                }
                .font(.caption)
                ForEach(status.steps) { step in
                    HStack(alignment: .top, spacing: 10) {
                        stepMarker(step)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(stepTitle(step.id)).font(.callout.weight(.semibold))
                            stepInstructions(step.id, isConnected: readiness.isConnected)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let lastPoll = readiness.lastPollAt {
                    Text("Last request pull: " + lastPoll.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                }
                if let lastAnswer = readiness.lastAnswerAt {
                    Text("Last accepted reply: " + lastAnswer.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onDisappear { cancelPreparation() }
    }

    @ViewBuilder
    private func stepInstructions(_ step: AgentSetupStatus.Step.ID, isConnected: Bool) -> some View {
        switch step {
        case .connection:
            Text(controller.agentSetupClient?.instructions ?? "Choose your agent app above to get the right setup format.")
                .font(.caption).foregroundStyle(ChromeColors.secondaryText)
            if controller.agentSetupClient == .cursor, case .success(let config) = configuration,
               let url = try? config.cursorInstallURL() {
                Link("Add to Cursor…", destination: url).buttonStyle(.borderedProminent).controlSize(.small)
                Text("Opens Cursor's install confirmation. No page content is included. If Cursor cannot open, use Copy Cursor setup below.")
                    .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
            }
            Button(controller.agentSetupClient?.copyLabel ?? "Copy setup", action: copyConfiguration)
                .buttonStyle(.bordered).controlSize(.small)
                .disabled(controller.agentSetupClient == nil)
                .help("Copy this app's setup using the installed browser bridge. Other app settings are never edited.")
            copyFeedback(configurationFeedback)
            if let client = controller.agentSetupClient {
                Text("Configuration: " + client.configurationLocation)
                    .font(.caption2).foregroundStyle(ChromeColors.secondaryText).textSelection(.enabled)
                Link(destination: client.guideURL) {
                    Text("Open \(client.name) setup guide").underline()
                }
                .font(.caption).foregroundStyle(ChromeColors.secondaryText)
            }
            if case .failure(let error) = configuration {
                Text(String(describing: error)).font(.caption).foregroundStyle(ChromeColors.errorText)
            }
            DisclosureGroup("Review setup details", isExpanded: $isConfigurationExpanded) {
                switch configuration {
                case .success(let config):
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Executable: " + config.commandURL.path)
                            .font(.caption2).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        ScrollView([.horizontal, .vertical]) {
                            Text((try? config.setup(for: controller.agentSetupClient ?? .other)) ?? "Setup could not be generated.")
                                .font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 110)
                    }
                    .padding(.top, 5)
                case .failure(let error):
                    Text(String(describing: error)).font(.caption).foregroundStyle(ChromeColors.errorText)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 5)
                }
            }
            .font(.caption)
            if controller.agentSetupClient == .codex {
                DisclosureGroup("Use the Codex CLI instead", isExpanded: $isCLIExpanded) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("If the codex command is installed, review and run this in Terminal. It adds this server to Codex configuration.")
                        if case .success(let config) = configuration {
                            Text(config.codexRegistrationCommand).textSelection(.enabled)
                                .font(.system(.caption2, design: .monospaced))
                            Button("Copy Codex command") { copyCLICommand(config) }
                        }
                    }
                    .font(.caption).foregroundStyle(ChromeColors.secondaryText).padding(.top, 5)
                }
                .font(.caption)
            }
        case .delivery:
            Text("Nothing to install here: a connected agent receives requests over its live connection. This step completes when the connection is open.")
                .font(.caption).foregroundStyle(ChromeColors.secondaryText)
        case .reply:
            Text(controller.hasAgentSetupConversation
                 ? "Continue your draft and captured source. An unaddressed draft uses the agent selected above; an existing recipient stays unchanged. Review before sending."
                 : "Prepare a question from the current page. Review the captured excerpt, choose consent and send it from Agent work.")
                .font(.caption).foregroundStyle(ChromeColors.secondaryText)
            HStack(spacing: 8) {
                // Keep this button's identity and label stable while the page read is pending.
                Button(controller.hasAgentSetupConversation ? "Continue conversation" : "Prepare page summary") {
                    prepareQuestion(.summary)
                }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(!isConnected)
                    .help("Open the request for review. Nothing is sent and no tab is shared automatically.")
                ProgressView().controlSize(.small).opacity(preparation == nil ? 0 : 1)
                    .accessibilityHidden(preparation == nil)
                    .accessibilityLabel("Preparing page context")
            }
            if !controller.hasAgentSetupConversation {
                Button("Ask my own question") { prepareQuestion(.custom) }
                    .font(.caption).disabled(!isConnected)
            }
            Text("Preparation opens the captured page and question for your review. Choose consent and Send in Conversation.")
                .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
            if let preparationFeedback {
                Text(preparationFeedback).font(.caption).foregroundStyle(ChromeColors.errorText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !isConnected {
                Text("Choose a connected agent above to continue.")
                    .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
            }
        }
    }

    private func stepMarker(_ step: AgentSetupStatus.Step) -> some View {
        let complete = step.state == .complete
        return ZStack {
            Circle().fill(complete ? Color.green.opacity(0.13) : Color.secondary.opacity(0.1))
            if complete {
                Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.green)
            } else {
                Text(stepNumber(step.id)).font(.caption.weight(.semibold))
                    .foregroundStyle(ChromeColors.secondaryText)
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityLabel(stepTitle(step.id) + ": " + step.state.rawValue)
    }

    @ViewBuilder
    private func copyFeedback(_ feedback: CopyFeedback?) -> some View {
        if let feedback {
            Text(feedback.message).font(.caption2)
                .foregroundStyle(feedback.succeeded ? ChromeColors.secondaryText : ChromeColors.errorText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var configuration: Result<AgentMCPConfiguration, Error> {
        Result { try AgentMCPConfiguration.resolve(executableURL: Bundle.main.executableURL,
                                                   supportDirectory: SupportDirectory.resolved) }
    }

    private func copyConfiguration() {
        guard let client = controller.agentSetupClient else { return }
        switch configuration {
        case .success(let config):
            guard let setup = try? config.setup(for: client) else {
                configurationFeedback = CopyFeedback(message: "Setup could not be generated. Reopen setup and try again.", succeeded: false)
                return
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let copied = pasteboard.setString(setup, forType: .string)
            configurationFeedback = CopyFeedback(message: copied
                ? "\(client.name) setup copied. Add only this server entry, then follow the restart step above."
                : "Setup could not be copied. Try again.", succeeded: copied)
        case .failure(let error):
            configurationFeedback = CopyFeedback(message: String(describing: error), succeeded: false)
        }
    }

    private func chooseClient(_ raw: String?) {
        cancelPreparation()
        configurationFeedback = nil
        preparationFeedback = nil
        isConfigurationExpanded = false
        isCLIExpanded = false
        controller.agentSetupClient = raw.flatMap(AgentSetupClient.init(rawValue:))
    }

    private func copyCLICommand(_ config: AgentMCPConfiguration) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let copied = pasteboard.setString(config.codexRegistrationCommand, forType: .string)
        configurationFeedback = CopyFeedback(message: copied
            ? "Command copied. Review it in Terminal before running it."
            : "Command could not be copied. Try again.", succeeded: copied)
    }

    private func prepareQuestion(_ starter: AgentStarterQuestion) {
        guard preparation == nil,
              controller.agentActivity.sessions.contains(where: { $0.id == sessionID }) else { return }
        let selectedID = sessionID
        preparationFeedback = nil
        controller.cooperationMessage = nil
        preparation = Task { @MainActor in
            await controller.continueAgentSetup(sessionID: selectedID, starterQuestion: starter)
            guard !Task.isCancelled else { return }
            if controller.isCooperationPresented { preparationFeedback = controller.cooperationMessage }
            preparation = nil
        }
    }

    private func cancelPreparation() {
        preparation?.cancel()
        preparation = nil
    }

    private func stepNumber(_ id: AgentSetupStatus.Step.ID) -> String {
        switch id { case .connection: "1"; case .delivery: "2"; case .reply: "3" }
    }

    private func stepTitle(_ id: AgentSetupStatus.Step.ID) -> String {
        switch id { case .connection: "Connect your agent"; case .delivery: "Receive requests"; case .reply: "First reply" }
    }
}
