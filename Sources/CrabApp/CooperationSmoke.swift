#if DEBUG
import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation

/// An opt-in integration probe for a disposable loopback fixture, never a production agent endpoint.
@MainActor
enum CooperationSmoke {
    private static var started = false

    static func startIfRequested(controller: BrowserController, supportDirectory: URL) {
        let environment = ProcessInfo.processInfo.environment
        guard let rawURL = environment["CRAB_COOP_SMOKE_URL"] else { return }
        guard !started else { log("ignored duplicate start request"); return }
        log("start requested")
        guard let url = URL(string: rawURL),
              url.scheme == "http", url.host() == "127.0.0.1", url.port != nil,
              url.path == "/form", url.query == nil, url.fragment == nil,
              url.user == nil, url.password == nil else {
            log("refused: fixture must be http://127.0.0.1:<port>/form without credentials, query, or fragment")
            return
        }
        guard let rawSupport = environment["CRAB_SUPPORT_DIR"], rawSupport.hasPrefix("/") else {
            log("refused: CRAB_SUPPORT_DIR must name an absolute disposable directory")
            return
        }
        let support = supportDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let requested = URL(fileURLWithPath: rawSupport).standardizedFileURL.resolvingSymlinksInPath()
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        // Foundation canonicalizes /private/tmp to /tmp on macOS. Apply the same operation to
        // the allowed root and the candidate; spelling one literal after resolving the other rejects
        // every valid /private/tmp launch before the probe can report anything.
        let sharedTemporary = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        guard requested.path == support.path else {
            log("refused: effective support directory differs from CRAB_SUPPORT_DIR")
            return
        }
        guard support.path.hasPrefix(sharedTemporary + "/") || support.path.hasPrefix(temporary + "/") else {
            log("refused: effective support directory is outside disposable temporary roots")
            return
        }
        started = true
        log("guard passed; scheduling probe in \(support.path)")
        Task { @MainActor in await Probe(controller: controller, support: support, url: url).run() }
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data(("cooperation smoke: " + message + "\n").utf8))
    }

    private struct Step: Codable { var name: String; var status: String; var detail: String }
    private struct ArchiveCheckpoint: Codable {
        var conversationID: String
        var answeredTurnID: String
        var lastDraft: String
    }
    private struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    @MainActor
    private final class Probe {
        let controller: BrowserController
        let support: URL
        let url: URL
        let session = "cooperation-smoke"
        var steps: [Step] = []
        var currentStep = "browser startup" {
            didSet { CooperationSmoke.log("stage: " + currentStep) }
        }

        init(controller: BrowserController, support: URL, url: URL) {
            self.controller = controller; self.support = support; self.url = url
        }

        func run() async {
            CooperationSmoke.log("probe task running")
            let restoringArchive = ProcessInfo.processInfo.environment["CRAB_COOP_ARCHIVE_RELAUNCH"] == "read"
            do {
                if restoringArchive {
                    try await exerciseArchiveRestoration()
                } else {
                    try await exercise()
                    if ProcessInfo.processInfo.environment["CRAB_COOP_ARCHIVE_RELAUNCH"] == "write" {
                        try await prepareArchiveRelaunch()
                    }
                }
                passed("complete", restoringArchive
                    ? "Saved conversation and the last draft edit returned after a normal process restart."
                    : "Shared handback and background handoff completed against real CEF DOM.")
            } catch {
                steps.append(Step(name: currentStep, status: "failed", detail: String(describing: error)))
                CooperationSmoke.log("FAILED \(currentStep): \(error)")
            }
            do {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(steps).write(to: support.appendingPathComponent("cooperation-smoke.json"), options: .atomic)
            } catch { FileHandle.standardError.write(Data("Cooperation smoke could not save results: \(error)\n".utf8)) }
            CooperationSmoke.log("results saved; requesting graceful termination")
            NSApp.terminate(nil)
        }

        private func prepareArchiveRelaunch() async throws {
            currentStep = "save conversation before actual quit"
            // A normal quit can happen while input activation still owns a CEF observer.
            guard let tab = controller.activeTab,
                  await tab.beginProgrammaticInput(timeout: .seconds(2)) else {
                throw Failure("Could not prepare live input activation for the quit regression")
            }
            let model = controller.personTurns
            guard let answer = model.turns.last(where: { $0.state == .answered }) else {
                throw Failure("There is no answered conversation to save")
            }
            model.selectConversation(id: answer.conversationID)
            model.clearDraft()
            model.composer = "Draft before the final edit"
            try model.saveActiveConversation()
            let checkpoint = ArchiveCheckpoint(conversationID: answer.conversationID,
                answeredTurnID: answer.id, lastDraft: "Last keystroke before quitting 🦀")
            try JSONEncoder().encode(checkpoint).write(to: support.appendingPathComponent("conversation-relaunch.json"), options: .atomic)
            // No yield or explicit flush: the real app termination hook must preserve this edit.
            model.composer = checkpoint.lastDraft
            model.hasConsent = true
            passed("save conversation before actual quit", "Opted in, then edited the saved draft immediately before termination.")
        }

        private func exerciseArchiveRestoration() async throws {
            currentStep = "saved conversation after process restart"
            try await until("restored browser window") { self.controller.activeTab?.view.window != nil }
            let checkpoint = try JSONDecoder().decode(ArchiveCheckpoint.self,
                from: Data(contentsOf: support.appendingPathComponent("conversation-relaunch.json")))
            let model = controller.personTurns
            try check(model.savedConversationIDs == [checkpoint.conversationID], "Saved history was not loaded by the app composition root")
            try check(!model.isPresented && model.composerFocusRequest == 0 && !model.hasConsent && model.draftSessionID == nil,
                      "Startup restored UI focus, a recipient or sending consent")
            try check(controller.cooperation.sharedTabs.isEmpty && controller.agentActivity.sessions.isEmpty,
                      "Restart restored a control grant or agent connection")
            try check(controller.workspace.workItems.allSatisfy { self.controller.workObservation(for: $0) == nil },
                      "Restart restored a live browser observation")
            try check(model.turns.contains { $0.id == checkpoint.answeredTurnID && $0.state == .answered && $0.answer != nil },
                      "The saved answer did not survive a process restart")
            try check(model.turns.allSatisfy { $0.context.documentVersion == ConversationSource.detachedDocumentVersion &&
                $0.context.elementHandle == nil && !controller.personContextIsCurrent($0.context) },
                "Restored history retained a live source binding")
            passed("passive archive restoration", "Saved answer loaded without opening a panel, reconnecting, granting control or binding old source handles.")
            model.selectConversation(id: checkpoint.conversationID)
            try check(model.composer == checkpoint.lastDraft, "The termination hook lost the last draft edit")
            try check(model.requiresConsent && !model.hasConsent, "Explicit resume restored sending consent")
            do {
                _ = try model.submit(connectedSessionIDs: [])
                throw Failure("A restored draft sent without reconnecting")
            } catch PersonTurnError.noSession {}
            passed("last edit survives real quit", "An explicit resume restored the last draft edit and requires a new connection and fresh consent.")
        }

        private func exercise() async throws {
            try await until("personal browser exists") { self.controller.activeItem != nil && self.controller.activeTab != nil }
            guard let personalID = controller.activeItem?.id, let personal = controller.activeTab,
                  let profile = controller.workspace.agentProfileID else { throw Failure("Missing browser/profile") }
            controller.navigate(itemID: personalID, to: url, origin: .person)
            _ = try await page(personal, containing: "Draft:")
            try await exercisePersonTurns(personal, itemID: personalID)
            try await exerciseNativeLifecycle(personal, itemID: personalID)
            controller.agentDidOpenSession(.init(id: session, name: "Cooperation smoke", profileID: profile))
            controller.shareTab(personalID, with: session, goal: "Prepare a draft for person review")
            try check(controller.cooperation.sharedTabs[personalID]?.sessionID == session, "Sharing did not create authority")
            let controls = try await elements(personalID)
            let input = try handle(in: controls, role: "textbox")
            let submit = try handle(in: controls, role: "button")
            passed("share and observe", "Only the selected personal tab was explicitly shared.")

            currentStep = "Unicode fill"
            let writer = try context("fill", personalID)
            _ = try await AgentOperationContext.$current.withValue(writer) {
                try await self.controller.agentFill(itemID: personalID, handle: input, text: "draft 🦀")
            }
            _ = try await page(personal, containing: "Draft: draft 🦀")
            passed("Unicode fill", "The fixture DOM echoed the full text, including the crab character.")

            controller.takeOverTab(personalID)
            try await rejected("takeover rejects old writer", expected: [.staleAuthority, .takenOver]) {
                _ = try await AgentOperationContext.$current.withValue(writer) {
                    try await self.controller.agentFill(itemID: personalID, handle: input, text: "OVERWRITE")
                }
            }
            _ = try await page(personal, containing: "Draft: draft 🦀")
            currentStep = "person correction"
            try await replace(personal, handle: input, with: "corrected 🦀")
            _ = try await page(personal, containing: "Draft: corrected 🦀")
            controller.resumeSharedTab(personalID)
            try await rejected("handback requires fresh read", expected: [.freshReadRequired]) {
                _ = try self.context("fill", personalID)
            }
            let read = try context("get_page_text", personalID)
            let observed = try await AgentOperationContext.$current.withValue(read) {
                try await self.controller.agentPageText(itemID: personalID, maxBytes: 8_192, timeout: .seconds(2))
            }
            try check(observed.text.contains("Draft: corrected 🦀"), "Fresh read missed the person's correction")
            let resumed = try context("type_text", personalID)
            _ = try await AgentOperationContext.$current.withValue(resumed) {
                try await self.controller.agentTypeText(itemID: personalID, handle: input, text: "+ agent")
            }
            let continued = try await page(personal, containing: "+ agent")
            try check(continued.replacingOccurrences(of: "+ agent", with: "").contains("Draft: corrected 🦀"),
                      "Agent continuation lost the person's corrected text")
            passed("person correction survives handback", "The DOM retained the correction and the agent's added text.")

            currentStep = "review and person submission"
            let work = try controller.agentSubmitWork(sessionID: session, id: nil, title: "Prepared form",
                summary: "Fixture draft is ready for review.", tabIDs: [personalID])
            let draftLine = continued.split(separator: "\n").first { $0.hasPrefix("Draft: ") }
            guard let draftLine else { throw Failure("Fixture has no draft echo") }
            let finalDraft = String(draftLine.dropFirst("Draft: ".count))
            let confirmation = "Submitted: " + finalDraft
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let workspaceBeforeCheck = try encoder.encode(controller.workspace)
            let controlBeforeCheck = controller.agentCooperationSnapshot(sessionID: session)
            let activeBeforeCheck = controller.activeItem?.id
            let responderBeforeCheck = personal.view.window?.firstResponder
            let panelBeforeCheck = controller.personTurns.isPresented
            let composerBeforeCheck = controller.personTurns.composer
            let focusBeforeCheck = controller.personTurns.composerFocusRequest
            await controller.checkWorkResult(work, expectedText: confirmation)
            guard let initialObservation = controller.workObservation(for: work),
                  let initialPage = initialObservation.pages.first else {
                throw Failure("The person check did not capture the referenced fixture page")
            }
            try check(initialObservation.state == .captured && initialPage.match == .notFound,
                      "The unsubmitted fixture produced a matching confirmation")
            try check(initialPage.text.contains("Draft: " + finalDraft) && initialObservation.expectedText == confirmation,
                      "The capture lost its actual page content or exact checked phrase")
            try check(try encoder.encode(controller.workspace) == workspaceBeforeCheck,
                      "A runtime observation changed workspace persistence")
            try check(controller.agentCooperationSnapshot(sessionID: session) == controlBeforeCheck &&
                      controller.activeItem?.id == activeBeforeCheck &&
                      personal.view.window?.firstResponder === responderBeforeCheck &&
                      controller.personTurns.isPresented == panelBeforeCheck &&
                      controller.personTurns.composer == composerBeforeCheck &&
                      controller.personTurns.composerFocusRequest == focusBeforeCheck,
                      "The person check changed page authority, selection, panel or native focus")
            passed("browser observation before submission", "Captured the real draft and found no exact confirmation; workspace, sharing, panel and native responder were unchanged.")

            currentStep = "review and person submission"
            controller.reviewWork(work, decision: .approve, comment: "Reviewed in the browser")
            try check(controller.workspace.workItems.contains { $0.id == work.id && $0.state == .approved }, "Review was not recorded")
            try await rejected("approval does not restore writes", expected: [.takenOver]) {
                _ = try self.context("fill", personalID)
            }
            try await click(personal, handle: submit)
            _ = try await page(personal, containing: confirmation)
            passed("review and person submission", "Approval left the person in control; a person-side click produced the submitted DOM result.")

            currentStep = "browser observation after person submission"
            guard let reviewedWork = controller.workspace.workItems.first(where: { $0.id == work.id }) else {
                throw Failure("Reviewed work disappeared")
            }
            let workspaceAfterReview = try encoder.encode(controller.workspace)
            await controller.checkWorkResult(reviewedWork, expectedText: confirmation)
            guard let observed = controller.workObservation(for: reviewedWork), let captured = observed.pages.first else {
                throw Failure("The submitted fixture was not captured")
            }
            try check(observed.state == .captured && captured.match == .found && captured.text.contains(confirmation),
                      "The exact confirmation in the real fixture was not observed")
            try check(try encoder.encode(controller.workspace) == workspaceAfterReview,
                      "The confirmed page observation leaked into workspace persistence")
            passed("browser observation after person submission", "The browser captured literal confirmation text after the person submitted the fixture; the observation remained outside durable work.")

            currentStep = "browser observation after page change"
            controller.navigate(itemID: personalID, to: url.deletingLastPathComponent().appendingPathComponent("notes"), origin: .person)
            _ = try await page(personal, containing: "Trip planning notes")
            guard let historical = controller.workObservation(for: reviewedWork)?.pages.first else {
                throw Failure("The captured evidence disappeared after a page change")
            }
            try check(historical.state == .pageChanged && historical.capturedAt == captured.capturedAt,
                      "A changed document still appeared to be the captured page")
            passed("browser observation after page change", "A new document marks the earlier capture as historical without claiming its content is current.")

            currentStep = "background form preparation"
            let opening = try context("open_tab")
            let backgroundID = try AgentOperationContext.$current.withValue(opening) {
                try self.controller.agentOpenTab(url: self.url, spaceID: nil)
            }
            controller.agentAttributeTab(backgroundID, toSession: session)
            guard let background = controller.tab(for: backgroundID) else { throw Failure("No background engine") }
            _ = try await page(background, containing: "Draft:")
            let backgroundInput = try handle(in: await elements(backgroundID), role: "textbox")
            let backgroundWriter = try context("fill", backgroundID)
            _ = try await AgentOperationContext.$current.withValue(backgroundWriter) {
                try await self.controller.agentFill(itemID: backgroundID, handle: backgroundInput, text: "background draft 🦀")
            }
            _ = try await page(background, containing: "Draft: background draft 🦀")
            let identity = ObjectIdentifier(background)
            let stableView = background.view
            let originalWindow = stableView.window
            let document = background.documentVersion
            try check(originalWindow != nil, "Background tab lacks a host window")
            controller.showWorkTab(backgroundID)
            try await until("background view adopted by visible pane") {
                stableView.window != nil && stableView.window !== originalWindow
            }
            guard let adopted = controller.tab(for: backgroundID) else { throw Failure("Handoff lost the browser") }
            try check(ObjectIdentifier(adopted) == identity && adopted.view === stableView,
                      "Handoff replaced the live engine or its stable view")
            try check(adopted.documentVersion == document, "Handoff navigated instead of preserving the document")
            _ = try await page(adopted, containing: "Draft: background draft 🦀")
            passed("background handoff preserves live form", "Engine identity, view identity, document generation, and Unicode draft all survived adoption.")

            controller.pauseAgents()
            try await rejected("pause blocks new tabs", expected: [.paused]) { _ = try self.context("open_tab") }
            try await rejected("pause blocks page writes", expected: [.paused]) { _ = try self.context("fill", backgroundID) }
            _ = try context("get_cooperation")
            try check(controller.agentCooperationSnapshot(sessionID: session).isPaused, "Paused state was not reported")
            passed("paused state remains observable", "Cooperation metadata is available while browser access is paused.")
        }

        private func exercisePersonTurns(_ tab: any EngineTab, itemID: SidebarItemID) async throws {
            let real = ProcessInfo.processInfo.environment["CRAB_COOP_REAL_AGENT"] == "1"
            try await until("external request peer connected", timeout: .seconds(30)) {
                self.controller.agentActivity.sessions.contains { real || $0.name == "coop-handoff-probe" }
            }
            guard let peer = controller.agentActivity.sessions.first(where: { real || $0.name == "coop-handoff-probe" }) else {
                throw Failure("No request peer")
            }
            let spareConversation = try await exerciseDraftRecovery(tab, itemID: itemID, sessionID: peer.id)
            try await exercisePointContext(tab, itemID: itemID)
            let selector = real ? "#facts" : "h1"
            tab.evaluateJavaScript("""
              (() => { const range = document.createRange(); range.selectNodeContents(document.querySelector('\(selector)'));
                const selection = getSelection(); selection.removeAllRanges(); selection.addRange(range);
                document.dispatchEvent(new MouseEvent('mouseup', {bubbles:true})); })();
              """)
            try await until("renderer selection received") { self.controller.selection?.itemID == itemID }
            controller.askAboutSelection()
            controller.personTurns.draftSessionID = peer.id
            controller.personTurns.composer = real
                ? "When does the Cedar shuttle leave, and how many passengers can it carry? Answer in one sentence and quote the excerpt as evidence."
                : "Explain this excerpt"
            controller.sendPersonTurn()
            try check(controller.personTurns.turns.isEmpty && controller.personTurns.errorMessage != nil,
                      "Personal page text was sent without consent")
            controller.personTurns.hasConsent = true
            let active = controller.activePane?.id
            controller.sendPersonTurn()
            controller.closeAgentWorkPanel()
            try await until("external MCP answer received", timeout: .seconds(real ? 90 : 10)) {
                self.controller.personTurns.turns.first?.state == .answered
            }
            guard let first = controller.personTurns.turns.first, let firstAnswer = first.answer else { throw Failure("Request disappeared") }
            if real {
                try check(firstAnswer.contains("09:15") && (firstAnswer.lowercased().contains("six") || firstAnswer.contains("6")),
                          "Real agent did not answer the source question")
            } else {
                try check(firstAnswer == "Fixture answer: this page prepares a draft for review.", "Unexpected peer answer")
            }
            try check(!first.sourceQuotes.isEmpty && first.sourceQuotes.allSatisfy { first.context.text.contains($0) },
                      "Reply has no matching source evidence")
            try check(controller.agentReadiness.status(sessionID: peer.id).hasAnswered, "Actual answer was not reflected in readiness")
            try check(!controller.personTurns.isPresented && controller.activePane?.id == active,
                      "An answer opened the panel or moved the person's tab")
            try check(controller.cooperation.sharedTabs.isEmpty, "Asking silently shared the personal tab")
            passed("selection request over real MCP", "Consent, exact renderer excerpt, matched source quotes, observed readiness and closed-panel delivery passed.")

            controller.personTurns.followUp(turn: first)
            controller.personTurns.composer = real ? "State only the original departure time." : "Make that one sentence"
            controller.personTurns.hasConsent = true
            controller.sendPersonTurn()
            var backgroundFocus: NSResponder?
            var backgroundWindow: NSWindow?
            var backgroundEditorOwner: ObjectIdentifier?
            var backgroundKeyWindow: NSWindow?
            var backgroundFocusRequest = 0
            if !real {
                controller.personTurns.selectConversation(id: spareConversation)
                // Let the explicit person selection install its composer focus before the peer
                // can answer. The fixture peer waits for this marker, avoiding a timing-only test.
                try await Task.sleep(for: .milliseconds(100))
                backgroundWindow = tab.view.window
                backgroundFocus = backgroundWindow?.firstResponder
                try check(backgroundWindow != nil && backgroundFocus != nil, "Visible browser has no native focus owner")
                backgroundEditorOwner = (backgroundFocus as? NSTextView)?.delegate.map { ObjectIdentifier($0 as AnyObject) }
                backgroundKeyWindow = NSApp.keyWindow
                backgroundFocusRequest = controller.personTurns.composerFocusRequest
                try check(controller.personTurns.turns.last?.state != .answered, "Peer answered before background test was ready")
                try Data().write(to: support.appendingPathComponent("background-reply.ready"))
            }
            try await until("external correction received", timeout: .seconds(real ? 90 : 10)) {
                self.controller.personTurns.turns.last?.state == .answered && self.controller.personTurns.turns.count == 2
            }
            guard let corrected = controller.personTurns.turns.last, let correctedAnswer = corrected.answer else { throw Failure("No correction") }
            if !real {
                try check(controller.personTurns.activeConversationID == spareConversation &&
                    controller.personTurns.composer == "Unsent notes question 🦀\nKeep both drafts.",
                    "Background reply displaced the selected conversation or draft")
                try check(controller.personTurns.composerFocusRequest == backgroundFocusRequest &&
                    backgroundWindow?.firstResponder === backgroundFocus && controller.activeItem?.id == itemID &&
                    (backgroundWindow?.firstResponder as? NSTextView)?.delegate.map({ ObjectIdentifier($0 as AnyObject) }) == backgroundEditorOwner &&
                    NSApp.keyWindow === backgroundKeyWindow,
                    "Background reply moved native focus or the active page")
                try check(controller.personTurns.unreadAnswerIDs.contains(corrected.id), "Background reply lost unread attention")
                controller.personTurns.selectConversation(id: corrected.conversationID)
                try check(!controller.personTurns.unreadAnswerIDs.contains(corrected.id), "Opening the reply did not acknowledge its thread")
                passed("background conversation reply", "A gated real MCP reply preserved the other draft, selected conversation, native focus and active page.")
            }
            try check(corrected.conversationID == first.conversationID && corrected.context == first.context,
                      "Correction lost the conversation or source excerpt")
            let target = real ? "09:15" : "Corrected"
            guard let range = correctedAnswer.range(of: target) else { throw Failure("Correction has no target passage") }
            let nsRange = NSRange(range, in: correctedAnswer)
            try controller.personTurns.revise(turn: corrected, startUTF16: nsRange.location, lengthUTF16: nsRange.length)
            controller.personTurns.composer = real
                ? "For a hypothetical edit, replace only the selected time with 09:30. Return only the replacement text."
                : "Replace only the selected passage with revised"
            let revisionDraft = controller.personTurns.draftRevision
            let revisionQuestion = controller.personTurns.composer
            controller.personTurns.selectConversation(id: spareConversation)
            controller.personTurns.selectConversation(id: corrected.conversationID)
            try check(controller.personTurns.draftRevision == revisionDraft && controller.personTurns.composer == revisionQuestion &&
                !controller.personTurns.hasConsent, "Switching conversations lost the targeted revision or reused consent")
            controller.personTurns.hasConsent = true
            controller.sendPersonTurn()
            try await until("targeted revision received", timeout: .seconds(real ? 90 : 10)) {
                self.controller.personTurns.turns.last?.state == .answered && self.controller.personTurns.turns.count == 3
            }
            guard let revised = controller.personTurns.turns.last else { throw Failure("No targeted revision") }
            let expected = correctedAnswer.replacingCharacters(in: range, with: real ? "09:30" : "revised")
            try check(revised.answer == expected, "Targeted revision changed text outside the selected passage")
            try check(controller.personTurns.turns.first(where: { $0.id == corrected.id })?.answer == correctedAnswer,
                      "Revision overwrote the earlier reply")
            controller.keepPersonAnswer(revised)
            try check(controller.workspace.workItems.contains { $0.summary == revised.answer && $0.state == .readyForReview },
                      "Kept answer did not enter durable review")
            passed("correct and keep beside the page", "Exact-range revision preserved surrounding Unicode text and earlier replies; keeping created review work.")
            controller.closeAgentWorkPanel()

            if real {
                controller.personTurns.followUp(turn: revised)
                controller.personTurns.composer = "State the original departure time from the source, with a source quote."
                let draft = controller.personTurns.composer
                controller.closeAgentWorkPanel()
                try await until("real client disconnect", timeout: .seconds(60)) {
                    !self.controller.agentActivity.sessions.contains { $0.id == peer.id }
                }
                try check(controller.personTurns.composer == draft && !controller.personTurns.hasConsent,
                          "Disconnect lost the unsent draft or kept consent")
                try Data().write(to: support.appendingPathComponent("real-agent-reconnect.request"))
                try await until("real client reconnect", timeout: .seconds(60)) {
                    self.controller.agentActivity.sessions.contains { $0.id != peer.id }
                }
                guard let reconnected = controller.agentActivity.sessions.first(where: { $0.id != peer.id }) else { throw Failure("No reconnected client") }
                controller.personTurns.draftSessionID = reconnected.id
                try check(controller.personTurns.composer == draft, "Choosing reconnected client changed the draft")
                controller.personTurns.hasConsent = true
                controller.sendPersonTurn()
                try await until("reconnected client answer", timeout: .seconds(90)) {
                    self.controller.personTurns.turns.count == 4 && self.controller.personTurns.turns.last?.state == .answered
                }
                try check(controller.personTurns.turns.last?.answer?.contains("09:15") == true,
                          "Reconnected agent did not answer the preserved draft")
                passed("authenticated real client reconnect", "A real model answered, corrected and revised through MCP, disconnected, and answered the preserved draft after explicit reconnect and consent.")
            }
        }

        private func exerciseDraftRecovery(_ tab: any EngineTab, itemID: SidebarItemID, sessionID: String) async throws -> String {
            currentStep = "client-specific setup formats"
            let config = try AgentMCPConfiguration.resolve(executableURL: Bundle.main.executableURL,
                supportDirectory: support)
            for client in AgentSetupClient.allCases {
                let file = "setup-" + client.rawValue + (client == .codex ? ".toml" : ".json")
                try config.setup(for: client).write(to: support.appendingPathComponent(file), atomically: true, encoding: .utf8)
            }
            try config.codexRegistrationCommand.write(to: support.appendingPathComponent("setup-codex-command.txt"),
                atomically: true, encoding: .utf8)
            try config.cursorInstallURL().absoluteString.write(to: support.appendingPathComponent("setup-cursor-link.txt"),
                atomically: true, encoding: .utf8)
            passed("client-specific setup formats", "Generated client setup from the packaged executable and this disposable profile, without editing or opening a client.")

            currentStep = "first page summary preview"
            controller.agentSetupClient = .codex
            controller.openCooperationControls()
            await controller.continueAgentSetup(sessionID: sessionID, starterQuestion: .summary)
            try check(controller.personTurns.composer == AgentStarterQuestion.summary.text &&
                controller.personTurns.draftSessionID == sessionID && controller.personTurns.requiresConsent &&
                !controller.personTurns.hasConsent && controller.personTurns.turns.isEmpty &&
                controller.cooperation.sharedTabs.isEmpty && controller.personTurns.isPresented &&
                !controller.isCooperationPresented, "Summary setup sent, shared, lost its question or skipped consent")
            try check(controller.personTurns.draftContext?.text.contains("The Cedar shuttle leaves at 09:15") == true,
                "The summary preview did not use the actual rendered fixture")
            passed("first page summary preview", "A useful question opened against real CEF page text, addressed to the chosen connection, with no send or control grant.")
            currentStep = "cross-page conversation drafts"
            let first = controller.personTurns.activeConversationID
            guard let firstContext = controller.personTurns.draftContext,
                  firstContext.tabID == itemID, firstContext.url == url.absoluteString else {
                throw Failure("First draft did not capture the form page")
            }
            controller.personTurns.composer = "Unsent form question 🦀\nKeep the selected source."
            controller.personTurns.hasConsent = true
            let notesURL = url.deletingLastPathComponent().appendingPathComponent("notes")
            controller.openTab(url: notesURL)
            guard let notesID = controller.activeItem?.id, notesID != itemID,
                  let notes = controller.ensureTab(for: notesID) else { throw Failure("No notes tab") }
            _ = try await page(notes, containing: "Trip planning notes")
            await controller.askAboutCurrentPage()
            let second = controller.personTurns.activeConversationID
            guard let secondContext = controller.personTurns.draftContext,
                  secondContext.tabID == notesID, secondContext.url == notesURL.absoluteString,
                  secondContext.text.contains("Trip planning notes"), firstContext != secondContext,
                  first != second else { throw Failure("Second draft did not capture its separate notes page") }
            controller.personTurns.composer = "Unsent notes question 🦀\nKeep both drafts."
            controller.personTurns.selectConversation(id: first)
            try check(controller.personTurns.composer == "Unsent form question 🦀\nKeep the selected source." &&
                controller.personTurns.draftContext == firstContext && !controller.personTurns.hasConsent,
                "First never-submitted draft or its source was lost")
            try check(controller.activeItem?.id == notesID && controller.personTurns.turns.isEmpty,
                "Selecting a conversation navigated the browser or queued a request")
            controller.personTurns.selectConversation(id: second)
            try check(controller.personTurns.composer == "Unsent notes question 🦀\nKeep both drafts." &&
                controller.personTurns.draftContext == secondContext && !controller.personTurns.hasConsent,
                "Second never-submitted draft or its source was lost")
            controller.select(item: itemID)
            try check(controller.tab(for: itemID) === tab, "Draft recovery replaced the original renderer")
            passed("cross-page conversation drafts", "Two never-submitted Unicode drafts retained their separate captured pages and restored with fresh consent, without navigation or delivery.")
            return second
        }

        private func exerciseNativeLifecycle(_ tab: any EngineTab, itemID: SidebarItemID) async throws {
            currentStep = "navigation before browser creation"
            controller.openTab(url: url)
            guard let pendingID = controller.activeItem?.id, pendingID != itemID,
                  let pending = controller.ensureTab(for: pendingID) else { throw Failure("No pending personal browser") }
            let notesURL = url.deletingLastPathComponent().appendingPathComponent("notes")
            // No await between construction and navigation: the persistent browser is still pending.
            controller.navigate(itemID: pendingID, to: notesURL, origin: .person)
            _ = try await page(pending, containing: "Trip planning notes")
            controller.perform(CommandID("cmd.archiveTab"), target: pendingID)
            controller.select(item: itemID)
            try await until("original page visible after pending tab closes") {
                tab.view.window?.isVisible == true && tab.view.bounds.width > 100
            }
            passed("pending browser navigation", "An immediate navigation before asynchronous creation reached the requested document.")

            currentStep = "managed personal popup"
            let originalItems = Set(controller.workspace.allItems.map(\.id))
            let originalWindows = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
            var popupClicked = false
            for _ in 0..<5 {
                guard await tab.beginProgrammaticInput(timeout: .seconds(2)) else {
                    throw Failure("The popup renderer did not acknowledge input activation")
                }
                if let found = await tab.requestSelectorMatch(selector: "#popup", timeout: .seconds(2)),
                   let handle = found.match.handle,
                   let box = await tab.requestElementBox(handle: handle, timeout: .seconds(2))?.slot.element,
                   box.isActionable {
                    tab.sendClick(at: .init(x: box.box.x + box.box.width / 2, y: box.box.y + box.box.height / 2), clickCount: 1)
                    popupClicked = true
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            try check(popupClicked, "Popup fixture did not become actionable in the visible page")
            try await until("one managed popup tab exists") { self.controller.workspace.allItems.count == originalItems.count + 1 }
            guard let popupID = controller.workspace.allItems.first(where: { !originalItems.contains($0.id) })?.id,
                  let popupTab = controller.ensureTab(for: popupID) else { throw Failure("Popup did not become a managed tab") }
            _ = try await page(popupTab, containing: "Trip planning notes")
            try check(Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init)) == originalWindows,
                "A managed popup also created an unmanaged native window")
            controller.perform(CommandID("cmd.archiveTab"), target: popupID)
            controller.select(item: itemID)
            try check(controller.tab(for: itemID) === tab, "Closing the popup invalidated its original browser")
            _ = try await page(tab, containing: "Cooperation handoff fixture")
            passed("managed personal popup", "A native page click opened one managed tab, no extra window, and closing it preserved the parent browser.")

            currentStep = "native input at page zoom"
            controller.navigate(itemID: itemID, to: url.deletingLastPathComponent().appendingPathComponent("zoom"), origin: .person)
            _ = try await page(tab, containing: "Zoom fixture")
            guard let inputWindow = tab.view.window, let content = inputWindow.contentView else { throw Failure("No visible native input host") }
            let personField = NSTextField(string: "Person's unfinished note")
            personField.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
            content.addSubview(personField)
            defer { personField.removeFromSuperview() }
            try check(inputWindow.makeFirstResponder(personField), "Could not install person-owned field editor")
            guard let personEditor = inputWindow.firstResponder as? NSTextView else { throw Failure("Person field has no native editor") }
            guard let baseline = await tab.requestSelectorMatch(selector: "#zoom-field", timeout: .seconds(2)),
                  let baselineHandle = baseline.match.handle else { throw Failure("No baseline target") }
            CooperationSmoke.log("zoom baseline view=\(tab.view.bounds), box=\(String(describing: baseline.match.box)), factor=\(String(describing: tab.zoomFactor))")
            try await click(tab, handle: baselineHandle)
            _ = try await page(tab, containing: "Zoom click witnessed")
            tab.evaluateJavaScript("document.activeElement.blur(); document.querySelector('#zoom-result').textContent='No zoom focus'; document.querySelector('#zoom-events').textContent='No pointer event';")
            for _ in 0..<8 { controller.perform(CommandID("cmd.zoomIn"), target: itemID) }
            // Let Chromium apply the new layout before deriving the target's CSS rectangle.
            try await Task.sleep(for: .milliseconds(150))
            guard let zoomed = await tab.requestSelectorMatch(selector: "#zoom-field", timeout: .seconds(2)),
                  let handle = zoomed.match.handle else { throw Failure("No zoom target") }
            CooperationSmoke.log("zoom actual view=\(tab.view.bounds), box=\(String(describing: zoomed.match.box)), factor=\(String(describing: tab.zoomFactor))")
            try await click(tab, handle: handle)
            _ = try await page(tab, containing: "Zoom click witnessed")
            tab.selectAllText(); tab.insertText("zoomed 🦀")
            _ = try await page(tab, containing: "Zoom value: zoomed 🦀")
            try check(inputWindow.firstResponder === personEditor && (personEditor.delegate as AnyObject?) === personField &&
                personField.stringValue == "Person's unfinished note", "Programmatic page input moved or edited the person's native field")
            controller.personInteracted(with: itemID)
            guard let box = zoomed.match.box,
                  let hit = await tab.requestElementAtPoint(.init(x: box.x + box.width / 2,
                    y: box.y + box.height / 2), timeout: .seconds(2))?.element,
                  hit.handle == handle, hit.role == "textbox" else {
                throw Failure("Native point lookup did not invert the browser zoom transform")
            }
            tab.evaluateJavaScript("document.querySelector('#zoom-result').textContent = 'No input after takeover'")
            _ = try await page(tab, containing: "No input after takeover")
            tab.sendClick(at: .init(x: box.x + box.width / 2, y: box.y + box.height / 2), clickCount: 1)
            try await Task.sleep(for: .milliseconds(150))
            _ = try await page(tab, containing: "No input after takeover")
            // Positive control: the same target receives input only after a new acknowledged begin.
            try await click(tab, handle: handle)
            _ = try await page(tab, containing: "Zoom click witnessed")
            controller.personInteracted(with: itemID)
            try check(inputWindow.firstResponder === personEditor && (personEditor.delegate as AnyObject?) === personField,
                      "Input handback changed the person's native editor")
            controller.perform(CommandID("cmd.zoomActualSize"), target: itemID)
            controller.navigate(itemID: itemID, to: url, origin: .person)
            _ = try await page(tab, containing: "Draft:")
            passed("native input at page zoom", "Input and point lookup respect zoom, preserve the person's native editor, and clear renderer activation on person interaction.")
        }

        private func exercisePointContext(_ tab: any EngineTab, itemID: SidebarItemID) async throws {
            currentStep = "real element point context"
            guard let read = await tab.requestElementHandles(
                      EngineElementQuery(maxHandles: 100), timeout: .seconds(2)
                  ),
                  case .handles(let handles) = read,
                  let button = handles.elements.first(where: { $0.role == "button" }), let box = button.box else {
                throw Failure("No fixture button")
            }
            let point = EnginePoint(x: box.x + box.width / 2, y: box.y + box.height / 2)
            guard let hit = await tab.requestElementAtPoint(point, timeout: .seconds(2))?.element else {
                throw Failure("Point read returned no element")
            }
            try check(hit.handle == button.handle && hit.role == "button" && hit.text == "Submit", "Point read lost node identity")
            controller.engineTab(tab, didRequestAskAgent: .init(viewportPoint: point, selectionText: "", isEditable: false))
            try await until("element request preview") { self.controller.personTurns.draftContext?.kind == .element }
            try check(controller.personTurns.draftContext?.elementHandle == button.handle,
                      "Context-menu request lost its anchored element")
            passed("ask about an element", "Real point read and page request preview retained the same document-scoped handle.")
            controller.closeAgentWorkPanel()
        }

        private func context(_ tool: String, _ id: SidebarItemID? = nil) throws -> AgentOperationContext {
            try controller.agentAuthorizeOperation(sessionID: session, tool: tool, itemID: id)
        }

        private func elements(_ id: SidebarItemID) async throws -> AgentPageElements {
            let read = try context("get_element_handles", id)
            return try await AgentOperationContext.$current.withValue(read) {
                try await self.controller.agentPageElements(itemID: id, maxHandles: 100, timeout: .seconds(2))
            }
        }

        private func handle(in elements: AgentPageElements, role: String) throws -> String {
            guard let handle = elements.elements.first(where: { $0.role == role })?.handle else {
                throw Failure("Fixture missing \(role) handle")
            }
            return handle
        }

        private func click(_ tab: any EngineTab, handle: String) async throws {
            guard await tab.beginProgrammaticInput(timeout: .seconds(2)) else {
                throw Failure("The renderer did not acknowledge programmatic input activation")
            }
            guard let element = await tab.requestElementBox(handle: handle, timeout: .seconds(2))?.slot.element else {
                throw Failure("Person-side target disappeared")
            }
            guard element.isActionable else { throw Failure("Person-side target was not actionable: \(element)") }
            tab.sendClick(at: .init(x: element.box.x + element.box.width / 2, y: element.box.y + element.box.height / 2), clickCount: 1)
        }

        private func replace(_ tab: any EngineTab, handle: String, with text: String) async throws {
            try await click(tab, handle: handle); tab.selectAllText(); tab.insertText(text)
        }

        private func page(_ tab: any EngineTab, containing expected: String) async throws -> String {
            currentStep = "DOM evidence: " + expected
            let clock = ContinuousClock(); let deadline = clock.now.advanced(by: .seconds(10))
            var last = "no page response"
            while clock.now < deadline {
                if let report = await tab.requestPageText(maxBytes: 8_192, timeout: .milliseconds(500)) {
                    last = report.text
                    if report.text.contains(expected) && !tab.state.isLoading { return report.text }
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw Failure("Expected \(expected); observed \(last)")
        }

        private func until(_ name: String, timeout: Duration = .seconds(10), _ condition: () -> Bool) async throws {
            currentStep = name
            let clock = ContinuousClock(); let deadline = clock.now.advanced(by: timeout)
            while !condition() {
                guard clock.now < deadline else { throw Failure("Timed out waiting for " + name) }
                try await Task.sleep(for: .milliseconds(25))
            }
        }

        private func rejected(_ name: String, expected: [CooperationError], _ action: () async throws -> Void) async throws {
            currentStep = name
            do { try await action() }
            catch let error as CooperationError {
                try check(expected.contains(error), "Wrong refusal: \(error)")
                passed(name, String(describing: error)); return
            }
            throw Failure("Operation unexpectedly succeeded: " + name)
        }

        private func check(_ condition: Bool, _ message: String) throws { if !condition { throw Failure(message) } }
        private func passed(_ name: String, _ detail: String) {
            steps.append(Step(name: name, status: "passed", detail: detail))
            CooperationSmoke.log("PASS: " + name)
        }
    }
}
#endif
