#if DEBUG
import AppKit
import BaseKit
import Features
import Foundation

/// The **capture half** of the UI hill-climb loop (`hillclimb/RUNBOOK.md`).
///
/// This is not a product feature and it never runs unless asked. It is the same shape as
/// `CooperationSmoke`: an environment-gated, `DEBUG`-only probe that builds a **fixed** fixture,
/// drives the real window through a **fixed** list of states, and writes evidence to a disposable
/// directory. The difference is what the evidence is: pixels, not assertions.
///
/// Why in-process rather than `screencapture -l` from a shell script: the state a screenshot must
/// show (an agent session, a parked permission request, reviewed work) is controller state, and the
/// only honest way to reproduce it is the same model the product uses. Driving it from outside would
/// mean clicking, which is neither deterministic nor attributable to one state.
///
/// **The harness is frozen before baseline.** Changing state definitions, viewports or capture code
/// mid-run is out of bounds (`RUNBOOK.md` §5): improving the ruler is not improving the UI.
///
/// Environment:
///   `CRAB_HILLCLIMB_OUT`       absolute directory under /tmp for PNGs + `manifest.json`
///   `CRAB_HILLCLIMB_FIXTURE`   `http://127.0.0.1:<port>/index.html` served by `hillclimb/capture.sh`
///   `CRAB_HILLCLIMB_VIEWPORTS` comma-separated window frames, e.g. `900x650,1280x800,1600x1000`
@MainActor
enum HillClimbCapture {
    private static var started = false

    static func startIfRequested(controller: BrowserController, supportDirectory: URL) {
        let environment = ProcessInfo.processInfo.environment
        guard let rawOut = environment["CRAB_HILLCLIMB_OUT"],
              let rawFixture = environment["CRAB_HILLCLIMB_FIXTURE"],
              let rawViewports = environment["CRAB_HILLCLIMB_VIEWPORTS"] else { return }
        guard !started else { log("ignored duplicate start request"); return }

        let disposableRoots = ["/private/tmp/", "/tmp/"]
        guard rawOut.hasPrefix("/"), disposableRoots.contains(where: { rawOut.hasPrefix($0) }) else {
            log("refused: CRAB_HILLCLIMB_OUT must be an absolute path under a disposable temporary root")
            return
        }
        guard let fixture = URL(string: rawFixture), fixture.scheme == "http",
              fixture.host() == "127.0.0.1", fixture.port != nil,
              fixture.query == nil, fixture.fragment == nil else {
            log("refused: fixture must be http://127.0.0.1:<port>/index.html without query or fragment")
            return
        }
        let viewports = rawViewports.split(separator: ",").compactMap { Viewport(spec: String($0)) }
        guard viewports.count >= 2, viewports.count == rawViewports.split(separator: ",").count else {
            log("refused: need at least two well-formed viewports like 900x650")
            return
        }
        started = true

        let out = URL(fileURLWithPath: rawOut, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        } catch {
            log("refused: cannot create \(out.path): \(error)")
            return
        }
        log("capture requested: \(viewports.map(\.spec).joined(separator: ",")) into \(out.path)")
        Task { @MainActor in
            await Capture(controller: controller, fixture: fixture, out: out, viewports: viewports).run()
        }
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data(("hillclimb capture: " + message + "\n").utf8))
    }
}

// MARK: - Viewport

private struct Viewport: Equatable {
    let width: Double
    let height: Double

    init?(spec: String) {
        let parts = spec.lowercased().split(separator: "x")
        guard parts.count == 2,
              let width = Double(parts[0]), let height = Double(parts[1]),
              width >= 900, height >= 600 else { return nil }
        self.width = width
        self.height = height
    }

    var spec: String { "\(Int(width))x\(Int(height))" }
}

// MARK: - Manifest

private struct Manifest: Codable {
    struct Capture: Codable {
        var state: String
        var viewport: String
        /// The window **frame** in points, which is what the viewport names. The title bar is part of
        /// it deliberately: a frame size is reproducible with `setFrame`, while a content size is not
        /// when the system changes title-bar height.
        var pointSize: [Double]
        /// What the window server actually returned. `pixelSize == 2 × pointSize` is the DPR gate.
        var pixelSize: [Int]
        var dpr: Double
        var windowID: Int
        var path: String
        var note: String?
        var isKeyWindow: Bool
        var draftUTF8Count: Int
        var turnCount: Int
    }

    var version: Int
    var generatedAt: String
    var viewports: [String]
    var states: [State]
    var captures: [Capture]
    var failures: [String]
    var notes: [String]

    struct State: Codable {
        var name: String
        var intent: String
    }
}

// MARK: - Capture

@MainActor
private final class Capture {
    private let controller: BrowserController
    private let fixture: URL
    private let out: URL
    private let viewports: [Viewport]

    private let session = "hillclimb-session-a"
    private var window: NSWindow?
    private var formTabID: SidebarItemID?
    private var captures: [Manifest.Capture] = []
    private var failures: [String] = []
    private var notes: [String] = []

    /// Fixed order. The manifest records it so the ledger and the critic can name what was captured
    /// without reading this file, and so a later run can be compared state-for-state.
    private let stateIntents: [(String, String)] = [
        ("chat-empty", "Connected agent, page thread with no turns, no draft."),
        ("chat-draft", "A personal page excerpt, an unsent question and explicit consent."),
        ("chat-reply", "One question and an answer with a matched source quote."),
        ("chat-long", "Three question/answer pairs, including a long answer; newest exchange first."),
        ("chat-disconnected", "A waiting request after its agent disconnects; a draft remains available."),
        ("task-running", "Two executed steps in an unfinished bounded run beside the conversation."),
        ("task-long", "Nine executed steps and a two-line task; chat and composer must remain reachable."),
        ("task-needs-person", "Permission request above a two-step run waiting on the person."),
    ]

    init(controller: BrowserController, fixture: URL, out: URL, viewports: [Viewport]) {
        self.controller = controller
        self.fixture = fixture
        self.out = out
        self.viewports = viewports
    }

    func run() async {
        var inputGuard: Any?
        defer { if let inputGuard { NSEvent.removeMonitor(inputGuard) } }
        do {
            try await until("browser window", timeout: .seconds(45)) {
                self.controller.activeTab?.view.window != nil
            }
            guard let window = controller.activeTab?.view.window else { throw Failure("The browser has no window") }
            self.window = window
            // Freeze appearance on this disposable window; the desktop preference can change
            // independently of the seeded data and would invalidate a visual comparison.
            window.appearance = NSAppearance(named: .darkAqua)
            guard window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua else {
                throw Failure("Capture window is not using the frozen dark appearance")
            }
            notes.append("appearance=darkAqua (window override)")
            // A capture window is a seeded, disposable specimen, never an editor for live input.
            // Restrict only this QA window; other apps and ordinary browser sessions are unaffected.
            inputGuard = NSEvent.addLocalMonitorForEvents(matching: [
                .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp,
                .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
                .scrollWheel, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged
            ]) { event in
                if event.window === window || (event.window == nil && window.isKeyWindow) { return nil }
                return event
            }
            notes.append("live input blocked in the disposable capture window")
            window.makeKeyAndOrderFront(nil)
            window.setFrameOrigin(NSPoint(x: 32, y: 32))
            notes.append("backingScaleFactor=\(window.backingScaleFactor)")

            try await openFixtureTabs()

            try openSession(named: "Claude Code")
            guard let item = formTabID, let tab = controller.activeTab else { throw Failure("no tab") }
            controller.isCooperationPresented = true
            controller.openAgentWorkPanel()
            controller.activatePageSession(for: item)
            let context = PersonTurnContext(kind: .page, tabID: item,
                documentVersion: tab.documentVersion, url: fixture.absoluteString,
                text: "North terminal shuttle departs at 08:30, 09:00 and 09:30. The journey takes 25 minutes.")
            _ = controller.personTurns.prepare(context: context, requiresConsent: true, sessionID: session,
                                               conversationID: controller.personTurns.activeConversationID)
            guard controller.activePageSessionTabID == item else { throw Failure("Chat fixture is not bound to its page session") }
            try await capture("chat-empty") {}
            try await capture("chat-draft") {
                self.controller.personTurns.composer = "Which shuttle should I take to arrive before 09:00?"
            }
            try await capture("chat-reply") {
                try self.answerDraft("Take the 08:30 shuttle from the north terminal. The 25-minute journey gets you there at 08:55, five minutes before 09:00.", quotes: ["The journey takes 25 minutes."])
            }
            try await capture("chat-long") {
                self.controller.personTurns.composer = "What if I miss that departure?"
                try self.answerDraft("The next shuttle leaves at 09:00 and arrives at 09:25. That misses your 09:00 arrival target. The excerpt does not list other routes, so I cannot confirm a faster alternative.")
                self.controller.personTurns.composer = "Give me a simple plan for the morning."
                try self.answerDraft("Aim to be at the north terminal a few minutes before 08:30. Take the 08:30 shuttle and allow 25 minutes for the journey. You should arrive at 08:55.\n\nKeep the later departures as backups: 09:00 arrives at 09:25, and 09:30 arrives at 09:55. Neither gets you there before 09:00.\n\nThe excerpt does not include fares, platform numbers, accessibility information or service updates. Check those on the booking page before travelling.")
            }
            try await capture("chat-disconnected") {
                self.controller.personTurns.composer = "Can I bring a suitcase?"
                self.controller.personTurns.hasConsent = true
                _ = try self.controller.personTurns.submit(connectedSessionIDs: [self.session])
                self.controller.agentDidCloseSession(id: self.session)
                self.controller.personTurns.composer = "Please check the luggage policy too."
            }
            try openSession(named: "Claude Code")
            controller.personTurns.draftSessionID = session
            controller.personTurns.composer = ""
            controller.shareTab(item, with: session, goal: "Find the north terminal departure time")

            try await capture("task-running") {
                self.controller.openAgentWorkPanel()
                self.trace(
                    task: "find the departure time for the north terminal shuttle",
                    steps: self.steps([
                        (1, "Click “Departure times”", 0.94, 0.12, 0.08),
                        (2, "Scroll down", 0.61, 0.48, 0.21),
                    ]),
                    result: nil
                )
            }

            try await capture("task-long") {
                self.trace(
                    task: "compare every departure on the timetable page with the notes page and open the one that disagrees so I can check it",
                    steps: self.steps([
                        (1, "Click “Departure times”", 0.94, 0.10, 0.06),
                        (2, "Click “North terminal timetable”", 0.88, 0.22, 0.07),
                        (3, "Scroll down", 0.63, 0.31, 0.12),
                        (4, "Click “Thursday 29 October”", 0.81, 0.44, 0.09),
                        (5, "Scroll down", 0.58, 0.51, 0.14),
                        (6, "Click “Notes”", 0.77, 0.58, 0.11),
                        (7, "Scroll down", 0.55, 0.63, 0.18),
                        (8, "Click “Late departures”", 0.72, 0.70, 0.12),
                        (9, "Scroll down", 0.54, 0.74, 0.16),
                    ]),
                    result: .init(
                        status: .done,
                        detail: "Finished: Late departures",
                        usage: JevUsage(inputTokens: 6_402, outputTokens: 388)
                    )
                )
            }

            try await capture("task-needs-person") {
                try await self.seedRequest()
                self.trace(
                    task: "fill the passenger name and stop before submitting",
                    steps: self.steps([
                        (1, "Click “Passenger name”", 0.91, 0.22, 0.07),
                        (2, "Type “Avery Chen” into “Passenger name”", 0.86, 0.41, 0.10),
                    ]),
                    result: .init(
                        status: .needsPerson,
                        detail: "Waiting for you before: click “Submit booking”.",
                        usage: JevUsage(inputTokens: 940, outputTokens: 71)
                    )
                )
            }

            AgentWorkPanelCaptureOverride.shared.forcedTrace = nil
        } catch {
            failures.append("capture run: \(error)")
        }
        writeManifest()
        log("results written; terminating")
        NSApp.terminate(nil)
    }

    private func answerDraft(_ answer: String, quotes: [String] = []) throws {
        controller.personTurns.hasConsent = true
        let turn = try controller.personTurns.submit(connectedSessionIDs: [session])
        _ = try controller.personTurns.answer(sessionID: session, turnID: turn.id, answer: answer, sourceQuotes: quotes)
    }

    // MARK: Fixed fixture

    private func openFixtureTabs() async throws {
        // Navigate the startup tab rather than opening one: `openTab` adds an item, and in the pane
        // workspace that shows up as an extra empty pane beside the fixture. A browser whose page area
        // is half blank would score the *seeding* rather than the surface.
        guard let formItem = controller.activeItem?.id else { throw Failure("The browser has no startup tab") }
        formTabID = formItem
        controller.navigate(itemID: formItem, to: fixture, origin: .person)
        try await until("fixture page", timeout: .seconds(45)) {
            self.controller.activeTab?.state.isLoading == false
                && self.controller.activeTab?.state.url?.path == self.fixture.path
        }
    }

    private func openSession(named name: String) throws {
        guard let profile = controller.workspace.agentProfileID else { throw Failure("No agent profile") }
        controller.agentDidOpenSession(.init(id: session, name: name, profileID: profile))
    }

    // MARK: Seeding

    private func seedActivity() {
        guard let item = reviewTabID else { return }
        let base = Date()
        let entries: [(String, AgentActivityOutcome)] = [
            ("get_page_text", .allowed),
            ("get_element_handles", .allowed),
            ("click", .allowed),
            ("type_text", .allowed),
            ("scroll", .allowed),
            ("click", .denied),
            ("press_key", .failed),
            ("get_page_text", .allowed),
            ("screenshot", .denied),
        ]
        for (index, entry) in entries.enumerated() {
            controller.agentDidEnd(.init(
                at: base.addingTimeInterval(Double(index) * 4 - 40),
                tool: entry.0,
                targetItemIDs: [item],
                sessionID: session,
                outcome: entry.1
            ))
        }
        controller.agentDidReportStatus(.init(
            sessionID: session,
            text: "Reading the booking form to prepare a draft",
            at: base.addingTimeInterval(-2)
        ))
        controller.agentDidBegin(.init(tool: "click", targetItemIDs: [item], sessionID: session))
    }

    private func seedRequest() async throws {
        let request = AgentRequest(
            kind: .permission,
            prompt: "Fill the passenger name field on “Booking form” and submit it?",
            capability: "act:page",
            reason: "The draft is ready, but submitting changes the booking on the page.",
            sessionID: session
        )
        Task { @MainActor in _ = await self.controller.agentRequests(request) }
        try await until("request card", timeout: .seconds(10)) {
            !self.controller.agentActivity.pendingRequests.isEmpty
        }
    }

    private func seedReview() async throws {
        guard let item = reviewTabID else { throw Failure("No seeded tab for work items") }
        // Pending.
        controller.shareTab(item, with: session, goal: "Prepare the booking draft for review")
        let pending = try controller.agentSubmitWork(
            sessionID: session, id: nil,
            title: "Prepared booking draft",
            summary: "Filled the passenger name and departure date from the saved profile. The page has not been submitted.",
            tabIDs: [item]
        )
        await controller.checkWorkResult(pending, expectedText: "Submitted: shuttle confirmed")
        // Approved.
        controller.shareTab(item, with: session, goal: "Submit the return form")
        let approved = try controller.agentSubmitWork(
            sessionID: session, id: nil,
            title: "Return shuttle form",
            summary: "The return leg was already filled by hand; the agent only checked it.",
            tabIDs: [item]
        )
        controller.reviewWork(approved, decision: .approve, comment: "Checked against the notes.")
        // Changes requested.
        controller.shareTab(item, with: session, goal: "Summarise the shuttle schedule")
        let changes = try controller.agentSubmitWork(
            sessionID: session, id: nil,
            title: "Shuttle schedule summary",
            summary: "A three-line summary of the timetable in the notes tab.",
            tabIDs: [item]
        )
        controller.reviewWork(changes, decision: .requestChanges, comment: "Name the operator for each departure.")
        controller.openWorkReview()
    }

    private func seedLongContent() async throws {
        guard let item = reviewTabID else { throw Failure("No seeded tab for long content") }
        try openSession(named: "Claude Code — campaign site copy review, Thursday afternoon session")
        let base = Date()
        for index in 0..<12 {
            controller.agentDidEnd(.init(
                at: base.addingTimeInterval(Double(index) * 3 - 36),
                tool: index % 4 == 0 ? "get_page_text" : "click",
                targetItemIDs: [item],
                sessionID: session,
                outcome: index == 5 ? .denied : .allowed
            ))
        }
        controller.agentDidReportStatus(.init(
            sessionID: session,
            text: "Cross-checking every departure time in the timetable against the notes page before asking you to approve the summary",
            at: base
        ))
        controller.shareTab(item, with: session, goal: "Long-title work item")
        _ = try controller.agentSubmitWork(
            sessionID: session, id: nil,
            title: "Timetable reconciliation for the Thursday afternoon shuttle service between the terminal and the conference venue, including the two late departures",
            summary: "Every departure was compared against the notes page. Two late departures disagree by ten minutes and are flagged rather than corrected, because the source of truth is the timetable PDF and it was not opened.",
            tabIDs: [item]
        )
        controller.openWorkReview()
    }

    // MARK: Driver states

    /// Builds the steps a trace shows. The action's handle is synthetic because nothing executes in a
    /// capture; the `detail` is what a person reads, and that is what the rubric scores.
    private func steps(_ rows: [(Int, String, Double, Double, Double)]) -> [BrowserTaskStep] {
        rows.map { row in
            BrowserTaskStep(
                index: row.0, action: .click(elementID: "eh_\(row.0)"), choice: "eh_\(row.0)",
                confidence: row.2, goal: row.3, stuck: row.4, detail: row.1
            )
        }
    }

    private func trace(task: String, steps: [BrowserTaskStep], result: BrowserTaskResult?) {
        AgentWorkPanelCaptureOverride.shared.forcedTrace = BrowserTaskTrace(
            task: task, steps: steps, result: result
        )
    }

    // MARK: Capture

    /// Capture one state across every fixed viewport. Sizing happens inside the state loop so the two
    /// axes of the run are not interleaved: a state is seeded once and photographed at all widths,
    /// which is the only way the same data can be compared across viewports.
    private func capture(_ state: String, seed: () async throws -> Void) async throws {
        try await seed()
        let turns = controller.personTurns
        let expectedDraft = turns.composer
        let expectedContext = turns.draftContext
        let expectedRecipient = turns.draftSessionID
        let expectedConversation = turns.activeConversationID
        let expectedTurns = turns.turns
        let expectedConsent = turns.hasConsent
        guard state != "chat-empty" || expectedDraft.isEmpty else { throw Failure("Empty fixture has a draft") }
        func validateFixture() throws {
            guard turns.composer == expectedDraft, turns.draftContext == expectedContext,
                  turns.draftSessionID == expectedRecipient, turns.activeConversationID == expectedConversation,
                  turns.turns == expectedTurns, turns.hasConsent == expectedConsent else {
                throw Failure("Fixture mutated during capture: \(state)")
            }
        }
        try await settle()
        for viewport in viewports {
            try await resize(to: viewport)
            // Defect 1 from run 1: a non-key window dims AppKit chrome while CEF pixels stay identical,
            // which made one iteration's A/B meaningless. Force key state and refuse to shoot otherwise.
            controller.isPalettePresented = false
            controller.isQuickSwitchPresented = false
            controller.isSettingsPresented = false
            window?.makeFirstResponder(nil)
            try await makeKey()
            try validateFixture()
            captures.append(try shoot(state: state, viewport: viewport))
            try validateFixture()
        }
        log("captured \(state)")
    }

    /// Brings the app forward with the modern activation API. `NSApp.activate(ignoringOtherApps:)` is
    /// deprecated on macOS 14 and can be ignored outright, which is how run 1 ended up comparing a key
    /// window against a dimmed one.
    private func makeKey() async throws {
        guard let window else { throw Failure("No window to key") }
        // Activation is asynchronous and another app may win the first request. Retry the same
        // activation, then require a settled key window; never accept a dimmed or inactive capture.
        for _ in 0..<10 {
            NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            window.makeKeyAndOrderFront(nil)
            try await settle()
            if window.isKeyWindow { return }
        }
        throw Failure("Could not activate the capture window after ten attempts")
    }

    private func resize(to viewport: Viewport) async throws {
        guard let window else { throw Failure("No window to size") }
        let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        guard viewport.width <= screen.width, viewport.height <= screen.height else {
            throw Failure("viewport \(viewport.spec) exceeds the visible screen \(Int(screen.width))x\(Int(screen.height)); fix the viewport list, do not shrink the window")
        }
        window.setFrame(
            NSRect(x: screen.minX + 32, y: screen.minY + 32, width: viewport.width, height: viewport.height),
            display: true
        )
    }

    private func shoot(state: String, viewport: Viewport) throws -> Manifest.Capture {
        guard let window else { throw Failure("No window to capture") }
        guard window.isKeyWindow else { throw Failure("Capture window lost key state") }
        window.displayIfNeeded()
        let frame = window.frame
        let windowID = CGWindowID(window.windowNumber)
        guard let image = CGWindowListCreateImage(
            .null,
            .optionIncludingWindow,
            windowID,
            [.boundsIgnoreFraming, .bestResolution]
        ) else {
            throw Failure("CGWindowListCreateImage returned nothing for \(state)@\(viewport.spec) — screen recording permission?")
        }
        let dpr = Double(image.width) / Double(frame.width)
        if abs(dpr - 2) > 0.01 {
            failures.append("DPR gate: \(state)@\(viewport.spec) captured at \(dpr)x, expected 2x")
        }
        let name = "\(state)@\(viewport.spec).png"
        let url = out.appendingPathComponent(name)
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw Failure("Could not encode \(name)")
        }
        try data.write(to: url, options: .atomic)
        return .init(
            state: state,
            viewport: viewport.spec,
            pointSize: [Double(frame.width), Double(frame.height)],
            pixelSize: [image.width, image.height],
            dpr: dpr,
            windowID: Int(windowID),
            path: name,
            note: nil,
            isKeyWindow: window.isKeyWindow,
            draftUTF8Count: controller.personTurns.composer.utf8.count,
            turnCount: controller.personTurns.turns.count
        )
    }

    // MARK: Plumbing

    private var reviewTabID: SidebarItemID? { formTabID }

    private func settle() async throws {
        try await Task.sleep(nanoseconds: 500_000_000)
    }

    private func until(_ what: String, timeout: Duration, condition: @escaping @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw Failure("Timed out waiting for \(what)")
    }

    private func writeManifest() {
        let manifest = Manifest(
            version: 1,
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            viewports: viewports.map(\.spec),
            states: stateIntents.map { .init(name: $0.0, intent: $0.1) },
            captures: captures,
            failures: failures,
            notes: notes
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(manifest).write(to: out.appendingPathComponent("manifest.json"), options: .atomic)
        } catch {
            log("could not write manifest: \(error)")
        }
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data(("hillclimb capture: " + message + "\n").utf8))
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
#endif
