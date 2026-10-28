import Foundation
import Testing

@testable import BaseKit

/// The loop's contract: **Jev judges, code gates**. These tests pin the gates and the recovery rules,
/// because those are the parts a model cannot be trusted to enforce on itself.
@MainActor
@Suite("Browser task driver")
struct BrowserTaskTests {

    // MARK: Doubles

    @MainActor
    final class ScriptedPage: BrowserTaskPage {
        var observations: [BrowserTaskObservation]
        var performed: [BrowserTaskAction] = []
        var observeError: Error?
        var performError: Error?
        private var index = 0

        init(_ observations: [BrowserTaskObservation]) {
            self.observations = observations
        }

        func observe() async throws -> BrowserTaskObservation {
            if let observeError { throw observeError }
            let observation = observations[min(index, observations.count - 1)]
            index += 1
            return observation
        }

        func perform(_ action: BrowserTaskAction) async throws {
            if let performError { throw performError }
            performed.append(action)
        }
    }

    actor ScriptedTransport: JevTransport {
        private var responses: [JevResponse]
        private(set) var states: [String] = []
        private(set) var questions: [[String: JevQuestion]] = []

        init(_ responses: [JevResponse]) { self.responses = responses }

        func evaluate(
            state: String, questions: [String: JevQuestion], model: String
        ) async throws -> JevResponse {
            states.append(state)
            self.questions.append(questions)
            guard !responses.isEmpty else {
                throw JevError.invalidResponse("script exhausted")
            }
            return responses.removeFirst()
        }
    }

    final class StepClock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_000_000)
        private let step: TimeInterval

        init(step: TimeInterval) { self.step = step }

        var now: Date {
            lock.lock()
            defer { lock.unlock() }
            value = value.addingTimeInterval(step)
            return value
        }
    }

    // MARK: Fixtures

    private static func page(
        url: String = "https://example.com",
        title: String = "Example",
        excerpt: String = "A page with a search box.",
        elements: [BrowserTaskElement] = [
            BrowserTaskElement(id: "e1", role: "link", text: "Docs"),
            BrowserTaskElement(id: "e2", role: "textbox", text: "Search"),
        ]
    ) -> BrowserTaskObservation {
        BrowserTaskObservation(url: url, title: title, excerpt: excerpt, elements: elements)
    }

    private static func answer(
        _ choice: String,
        probabilities: [String: Double] = [:],
        goal: Double = 0,
        stuck: Double = 0,
        confidence: Double = 0.9
    ) -> JevResponse {
        JevResponse(model: "jev-test", answers: [
            "next": .choice(choice, confidence: confidence, probabilities: probabilities),
            "goal": .noul(goal),
            "stuck": .noul(stuck),
        ], usage: JevUsage(inputTokens: 100, outputTokens: 5))
    }

    private func run(
        task: String = "open the docs",
        page: ScriptedPage,
        transport: ScriptedTransport,
        budget: BrowserTaskRunner.Budget = .init(),
        now: @escaping @Sendable () -> Date = Date.init,
        approve: @escaping @MainActor (BrowserTaskAction, BrowserTaskObservation) async -> Bool = { _, _ in true }
    ) async -> BrowserTaskResult {
        await BrowserTaskRunner().run(
            task: task, page: page, transport: transport, budget: budget,
            now: now, approve: approve
        )
    }

    // MARK: Gates

    @Test("choosing done stops without touching the page")
    func doneStops() async {
        let page = ScriptedPage([Self.page()])
        let transport = ScriptedTransport([Self.answer("done")])

        let result = await run(page: page, transport: transport)

        #expect(result.status == .done)
        #expect(result.steps.isEmpty)
        #expect(page.performed.isEmpty)
    }

    @Test("a confident goal stops the run before executing the proposed action")
    func goalGateWins() async {
        let page = ScriptedPage([Self.page()])
        let transport = ScriptedTransport([Self.answer("e1", goal: 0.91)])

        let result = await run(page: page, transport: transport)

        #expect(result.status == .goalAchieved)
        #expect(result.steps.isEmpty, "the gate is checked before the action, not after it")
        #expect(page.performed.isEmpty)
    }

    @Test("a confident stuck judgment stops the run")
    func stuckGateWins() async {
        let page = ScriptedPage([Self.page()])
        let transport = ScriptedTransport([Self.answer("e1", stuck: 0.9)])

        let result = await run(page: page, transport: transport)

        #expect(result.status == .stuck)
        #expect(page.performed.isEmpty)
    }

    @Test("the step budget is code-owned and counts executed steps")
    func stepBudgetStops() async {
        // Every observation differs, so the repeat rule never fires; only the budget can stop it.
        let observations = (0..<5).map { Self.page(excerpt: "excerpt \($0)") }
        let page = ScriptedPage(observations)
        let transport = ScriptedTransport((0..<5).map { _ in Self.answer("e1") })

        let result = await run(
            page: page, transport: transport,
            budget: .init(maxSteps: 2)
        )

        #expect(result.status == .maxSteps)
        #expect(result.steps.count == 2)
        #expect(page.performed.count == 2)
    }

    @Test("the time budget is checked before each step")
    func timeBudgetStops() async {
        let page = ScriptedPage([Self.page()])
        let transport = ScriptedTransport([Self.answer("e1")])
        let clock = StepClock(step: 3)

        let result = await run(
            page: page, transport: transport,
            budget: .init(maxSeconds: 5), now: { clock.now }
        )

        #expect(result.status == .timeout)
        #expect(result.steps.count == 1)
    }

    // MARK: Execution

    @Test("a chosen element is clicked and the step is traced with its probabilities")
    func clickIsExecutedAndTraced() async {
        let page = ScriptedPage([Self.page(), Self.page(url: "https://example.com/docs")])
        let transport = ScriptedTransport([
            Self.answer("e1", probabilities: ["e1": 0.8], goal: 0.1, stuck: 0.1, confidence: 0.8),
            Self.answer("done"),
        ])

        let result = await run(page: page, transport: transport)

        #expect(page.performed == [.click(elementID: "e1")])
        #expect(result.steps.count == 1)
        #expect(result.steps[0].confidence == 0.8)
        #expect(result.steps[0].goal == 0.1)
        #expect(result.finalURL == "https://example.com/docs")
        #expect(result.usage?.inputTokens == 100)
    }

    @Test("choosing a text field types the task's words and submits")
    func typingUsesTheTask() async {
        let page = ScriptedPage([Self.page()])
        let transport = ScriptedTransport([
            Self.answer("e2"),
            Self.answer("done"),
        ])

        let result = await run(task: "search for \"espresso grinder\"", page: page, transport: transport)

        #expect(page.performed == [.type(elementID: "e2", text: "espresso grinder")])
        #expect(result.status == .done)
    }

    // MARK: Recovery

    @Test("repeating an action against an unchanged page takes the next-best option")
    func repeatedActionFallsThrough() async {
        // Two links, so the fallback is a click rather than a typing decision.
        let unchanged = Self.page(elements: [
            BrowserTaskElement(id: "e1", role: "link", text: "Docs"),
            BrowserTaskElement(id: "e2", role: "link", text: "Blog"),
        ])
        let page = ScriptedPage([unchanged, unchanged])
        let transport = ScriptedTransport([
            Self.answer("e1", probabilities: ["e1": 0.7, "e2": 0.2, "done": 0.1]),
            Self.answer("e1", probabilities: ["e1": 0.6, "e2": 0.3, "done": 0.1]),
            Self.answer("done"),
        ])

        let result = await run(page: page, transport: transport)

        #expect(page.performed == [.click(elementID: "e1"), .click(elementID: "e2")])
        #expect(result.status == .done)
    }

    @Test("repeating with no alternative stops as stuck instead of looping")
    func repeatedActionWithoutAlternativeStops() async {
        let unchanged = Self.page()
        let page = ScriptedPage([unchanged, unchanged])
        let transport = ScriptedTransport([
            Self.answer("e1", probabilities: ["e1": 0.95]),
            Self.answer("e1", probabilities: ["e1": 0.95]),
        ])

        let result = await run(page: page, transport: transport)

        #expect(result.status == .stuck)
        #expect(page.performed.count == 1, "the repeated action is not executed a second time")
    }

    // MARK: Authority

    @Test("a refused state-changing action stops and executes nothing")
    func approvalIsRequired() async {
        let page = ScriptedPage([Self.page()])
        let transport = ScriptedTransport([Self.answer("e1")])

        let result = await run(page: page, transport: transport, approve: { _, _ in false })

        #expect(result.status == .needsPerson)
        #expect(page.performed.isEmpty)
    }

    @Test("scrolling is not treated as a state-changing action")
    func scrollingNeedsNoApproval() async {
        let page = ScriptedPage([Self.page(), Self.page(excerpt: "more")])
        let transport = ScriptedTransport([
            Self.answer("scroll"),
            Self.answer("done"),
        ])

        let result = await run(page: page, transport: transport, approve: { _, _ in false })

        #expect(result.status == .done)
        #expect(page.performed == [.scroll(deltaY: 600)])
    }

    // MARK: Failures

    @Test("a page that cannot be read ends the run with the reason")
    func observeFailureIsReported() async {
        struct Unreadable: Error {}
        let page = ScriptedPage([Self.page()])
        page.observeError = Unreadable()

        let result = await run(page: page, transport: ScriptedTransport([]))

        #expect(result.status == .error)
        #expect(result.detail.contains("Could not read the page"))
    }

    @Test("a transport failure ends the run rather than retrying blindly")
    func transportFailureIsReported() async {
        let page = ScriptedPage([Self.page()])

        let result = await run(page: page, transport: ScriptedTransport([]))

        #expect(result.status == .error)
        #expect(result.detail.contains("script exhausted"))
    }

    @Test("an answer without the action question is an error, not a guess")
    func missingChoiceIsAnError() async {
        let page = ScriptedPage([Self.page()])
        let transport = ScriptedTransport([
            JevResponse(model: "test", answers: ["goal": .noul(0.1)]),
        ])

        let result = await run(page: page, transport: transport)

        #expect(result.status == .error)
        #expect(page.performed.isEmpty)
    }

    // MARK: What the model is shown

    @Test("the state carries the task, the page and one line per element")
    func stateIsLegible() async {
        let page = ScriptedPage([Self.page()])
        let transport = ScriptedTransport([Self.answer("done")])

        _ = await run(task: "open the docs", page: page, transport: transport)

        let state = await transport.states.first ?? ""
        #expect(state.contains("TASK: open the docs"))
        #expect(state.contains("URL: https://example.com"))
        #expect(state.contains("e1 | link “Docs”"))
        #expect(state.contains("e2 | textbox “Search”"))
    }

    @Test("the action question offers the elements plus done, scroll and back")
    func questionsOfferBoundedActions() async {
        let page = ScriptedPage([Self.page()])
        let transport = ScriptedTransport([Self.answer("done")])

        _ = await run(page: page, transport: transport)

        let questions = await transport.questions.first ?? [:]
        guard case .choice(_, let criteria)? = questions["next"] else {
            Issue.record("the next question must be a choice")
            return
        }
        #expect(Set(criteria.keys) == ["e1", "e2", "done", "scroll", "back"])
        #expect(questions["goal"] != nil)
        #expect(questions["stuck"] != nil)
    }

    // MARK: Wire format

    @Test("a real API response decodes into typed answers")
    func decodesTheDocumentedResponse() throws {
        let json = """
        {
          "model": "jev-1.13.0",
          "answers": {
            "next": {"type": "choice", "choice": "technical", "confidence": 1.0,
                     "probabilities": {"technical": 1.0, "billing": 0.0}},
            "goal": {"type": "noul", "noul": 0.99},
            "score": {"type": "score", "score": 0.67, "confidence": 0.5, "probabilities": {}}
          },
          "usage": {"input_tokens": 428, "output_tokens": 73}
        }
        """
        let response = try JSONDecoder().decode(JevResponse.self, from: Data(json.utf8))

        #expect(response.model == "jev-1.13.0")
        #expect(response.answers["next"] == .choice("technical", confidence: 1.0, probabilities: ["technical": 1.0, "billing": 0.0]))
        #expect(response.answers["goal"]?.noulValue == 0.99)
        #expect(response.usage == JevUsage(inputTokens: 428, outputTokens: 73))
    }

    @Test("an unknown answer type does not discard the answers around it")
    func unknownAnswerTypeIsTolerated() throws {
        let json = """
        {"model": "m", "answers": {
          "next": {"type": "choice", "choice": "done", "confidence": 0.9, "probabilities": {}},
          "future": {"type": "ranking", "order": []}
        }}
        """
        let response = try JSONDecoder().decode(JevResponse.self, from: Data(json.utf8))

        #expect(response.answers["future"] == .other("ranking"))
        #expect(response.answers["next"] != nil)
    }

    // MARK: Typing fallback

    @Test("the typing fallback prefers a quoted phrase")
    func typingPrefersQuotes() {
        #expect(BrowserTaskRunner.keywordText(for: .init(id: "e", role: "textbox", text: ""),
                                               task: "search for \"cold brew ratio\" and stop")
                == "cold brew ratio")
    }

    @Test("the typing fallback strips instruction words and trailing stop clauses")
    func typingStripsVerbs() {
        let text = BrowserTaskRunner.keywordText(
            for: .init(id: "e", role: "textbox", text: ""),
            task: "search the page for espresso grinder and stop"
        )
        #expect(text == "espresso grinder")
    }
}
