import Foundation

// MARK: - What the driver sees

/// One thing on the page the driver may act on.
///
/// Deliberately narrower than `EngineElementHandles.Element`: the loop needs an address, a role and
/// words a person would recognise, and nothing else. Everything here is page-authored, so a caller
/// must treat it as evidence rather than instruction — the same rule the agent tools already carry.
public struct BrowserTaskElement: Sendable, Equatable, Identifiable {
    /// The page's own handle, valid only while the DOM it came from is.
    public var id: String
    /// The role the page's script derived: `button`, `link`, `textbox`, `combobox`, `checkbox`…
    public var role: String
    /// The element's own rendered text, short.
    public var text: String

    public init(id: String, role: String, text: String) {
        self.id = id
        self.role = role
        self.text = text
    }

    /// Whether this is a field the driver may type into.
    public var isEditable: Bool { role == "textbox" || role == "searchbox" }

    /// What the model is told about it. The id is the criterion; this is the description.
    public var summary: String {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? role : "\(role) “\(words)”"
    }
}

/// A page as the driver sees it at one moment.
public struct BrowserTaskObservation: Sendable, Equatable {
    public var url: String
    public var title: String
    /// The visible text the goal judgment reads. An excerpt, never the whole page.
    public var excerpt: String
    public var elements: [BrowserTaskElement]
    /// Whether the page had more addressable elements than the bound allowed.
    public var isTruncated: Bool

    public init(
        url: String, title: String, excerpt: String,
        elements: [BrowserTaskElement], isTruncated: Bool = false
    ) {
        self.url = url
        self.title = title
        self.excerpt = excerpt
        self.elements = elements
        self.isTruncated = isTruncated
    }

    /// Identity for "did anything change". Two observations with the same fingerprint offer the
    /// driver the same choices, so repeating an action against it is the definition of no progress.
    public var fingerprint: String {
        let ids = elements.map(\.id).joined(separator: ",")
        return "\(url)\u{1}\(title)\u{1}\(excerpt)\u{1}\(ids)"
    }
}

// MARK: - What the driver may do

public enum BrowserTaskAction: Sendable, Equatable {
    case click(elementID: String)
    case type(elementID: String, text: String)
    case scroll(deltaY: Double)
    case back
    case done

    /// Actions that can change the site's state, as opposed to reading or scrolling it.
    ///
    /// The runner never decides whether these are allowed — the caller does, because the authority
    /// model already exists in `CooperationModel` and `PolicyEngine`. This is only the classification
    /// they need.
    public var changesState: Bool {
        switch self {
        case .click, .type: true
        case .scroll, .back, .done: false
        }
    }

    public var describedForTrace: String {
        switch self {
        case .click(let id): "click \(id)"
        case .type(let id, let text): "type \(text.count) characters into \(id)"
        case .scroll(let delta): "scroll \(Int(delta))"
        case .back: "back"
        case .done: "done"
        }
    }
}

/// The page the driver acts on. Implemented in `Features` over the existing agent page verbs, so the
/// loop adds no new way to touch a page — and inherits the scope rule, the audit trail and the
/// person's ability to interrupt typing.
@MainActor
public protocol BrowserTaskPage: AnyObject {
    func observe() async throws -> BrowserTaskObservation
    func perform(_ action: BrowserTaskAction) async throws
}

// MARK: - Jev's wire types

/// One typed question. Jev answers exactly these; nothing here is prose.
public enum JevQuestion: Sendable, Equatable {
    case choice(instructions: String, criteria: [String: String])
    case noul(instructions: String)
}

public enum JevAnswer: Sendable, Equatable {
    case choice(String, confidence: Double, probabilities: [String: Double])
    case noul(Double)
    case score(Double, confidence: Double)
    /// A type this client does not model. Kept rather than thrown: an unknown answer to one
    /// question must not discard the others in the same response.
    case other(String)

    public var noulValue: Double? {
        if case .noul(let value) = self { return value }
        return nil
    }
}

public struct JevUsage: Sendable, Equatable, Codable {
    public var inputTokens: Int
    public var outputTokens: Int

    public init(inputTokens: Int, outputTokens: Int) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }

    private enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
    }
}

public struct JevResponse: Sendable, Equatable {
    public var model: String
    public var answers: [String: JevAnswer]
    public var usage: JevUsage?

    public init(model: String, answers: [String: JevAnswer], usage: JevUsage? = nil) {
        self.model = model
        self.answers = answers
        self.usage = usage
    }
}

/// The transport, injected so the loop is testable without a network or a key.
public protocol JevTransport: Sendable {
    func evaluate(
        state: String,
        questions: [String: JevQuestion],
        model: String
    ) async throws -> JevResponse
}

public enum JevError: Error, Equatable, CustomStringConvertible {
    case http(status: Int, body: String)
    case invalidResponse(String)

    public var description: String {
        switch self {
        case .http(let status, let body): "Jev answered \(status): \(body)"
        case .invalidResponse(let detail): "Jev's answer could not be read: \(detail)"
        }
    }
}

// MARK: - The run

public struct BrowserTaskStep: Sendable, Equatable, Identifiable {
    public var index: Int
    public var id: Int { index }
    public var action: BrowserTaskAction
    /// The criterion the model chose, which is not always the action executed (a repeated action
    /// with no effect is replaced by the next-best option).
    public var choice: String
    public var confidence: Double
    public var goal: Double
    public var stuck: Double
    /// What the action meant **in the page's own words** — "Click “Submit booking”" rather than
    /// "click eh_12". The handle is the machine's address; this is the person's. Empty when the element
    /// had no text to name it, in which case a surface falls back to the handle.
    public var detail: String

    public init(
        index: Int, action: BrowserTaskAction, choice: String,
        confidence: Double, goal: Double, stuck: Double, detail: String = ""
    ) {
        self.index = index
        self.action = action
        self.choice = choice
        self.confidence = confidence
        self.goal = goal
        self.stuck = stuck
        self.detail = detail
    }
}

public struct BrowserTaskResult: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        /// The model chose `done`.
        case done
        /// The goal probability crossed the threshold.
        case goalAchieved
        /// Progress stopped.
        case stuck
        case maxSteps
        case timeout
        /// A state-changing action needed the person, and they said no (or were not asked).
        case needsPerson
        case cancelled
        case error
    }

    public var status: Status
    public var detail: String
    public var finalURL: String
    public var steps: [BrowserTaskStep]
    public var usage: JevUsage?

    public init(
        status: Status, detail: String = "", finalURL: String = "",
        steps: [BrowserTaskStep] = [], usage: JevUsage? = nil
    ) {
        self.status = status
        self.detail = detail
        self.finalURL = finalURL
        self.steps = steps
        self.usage = usage
    }

    public var isSuccess: Bool { status == .done || status == .goalAchieved }
}

/// The loop. **Code owns the gates**; Jev only supplies the per-step judgment.
///
/// This is the whole idea borrowed from `jev-browser`, and the reason it is cheap: one Choice over a
/// bounded element list, two Nouls (goal, stuck), and a deterministic stop rule. There is no prose to
/// parse and no model-authored control flow, so the failure modes are the ones the tests name.
@MainActor
public struct BrowserTaskRunner {
    public struct Budget: Sendable, Equatable {
        public var maxSteps: Int
        public var maxSeconds: TimeInterval
        /// Above this, the run stops as achieved even if the model has not chosen `done`.
        public var goalThreshold: Double
        /// Above this, the run stops rather than spending another step.
        public var stuckThreshold: Double
        public var model: String
        /// The most elements sent in one state. Jev's Choice supports 255 options; the element list
        /// plus the three reserved actions must fit, so the default leaves room.
        public var maxElements: Int

        public init(
            maxSteps: Int = 12, maxSeconds: TimeInterval = 90,
            goalThreshold: Double = 0.85, stuckThreshold: Double = 0.85,
            model: String = "jev-latest", maxElements: Int = 200
        ) {
            self.maxSteps = maxSteps
            self.maxSeconds = maxSeconds
            self.goalThreshold = goalThreshold
            self.stuckThreshold = stuckThreshold
            self.model = model
            self.maxElements = maxElements
        }
    }

    public init() {}

    /// Runs one task on one page.
    ///
    /// `approve` is asked before every state-changing action. It exists because a browser driver with
    /// the person's cookies is not the same risk as an agent confined to its own profile: the caller
    /// decides, and the loop never treats a confidence number as permission.
    public func run(
        task: String,
        page: any BrowserTaskPage,
        transport: any JevTransport,
        budget: Budget = Budget(),
        now: @Sendable () -> Date = Date.init,
        approve: @MainActor (BrowserTaskAction, BrowserTaskObservation) async -> Bool = { _, _ in true },
        typingText: @MainActor (BrowserTaskElement, String) -> String = BrowserTaskRunner.keywordText,
        onStep: @MainActor (BrowserTaskStep) -> Void = { _ in }
    ) async -> BrowserTaskResult {
        let started = now()
        var steps: [BrowserTaskStep] = []
        var usage: JevUsage?
        var previousAction: BrowserTaskAction?
        var previousFingerprint: String?
        var lastObservation: BrowserTaskObservation?
        var result = BrowserTaskResult(status: .maxSteps)

        while true {
            if Task.isCancelled {
                result.status = .cancelled
                result.detail = "Stopped."
                break
            }
            if steps.count >= budget.maxSteps {
                result.status = .maxSteps
                result.detail = "Stopped after \(steps.count) steps."
                break
            }
            if now().timeIntervalSince(started) >= budget.maxSeconds {
                result.status = .timeout
                result.detail = "Ran out of time after \(steps.count) steps."
                break
            }

            let observation: BrowserTaskObservation
            do {
                observation = try await page.observe()
            } catch {
                result.status = .error
                result.detail = "Could not read the page: \(error)"
                break
            }
            lastObservation = observation

            let response: JevResponse
            do {
                response = try await transport.evaluate(
                    state: Self.state(task: task, observation: observation, maxElements: budget.maxElements),
                    questions: Self.questions(observation: observation),
                    model: budget.model
                )
            } catch {
                result.status = .error
                result.detail = String(describing: error)
                break
            }
            if let reported = response.usage { usage = reported }

            guard case .choice(let choice, let confidence, let probabilities)? = response.answers["next"] else {
                result.status = .error
                result.detail = "Jev did not answer the action question."
                break
            }
            let goal = response.answers["goal"]?.noulValue ?? 0
            let stuck = response.answers["stuck"]?.noulValue ?? 0

            // Stop gates, in this order, all code-owned. `done` first because it is the model's own
            // judgment; the Nouls are the independent check that the judgment is plausible.
            if choice == Self.doneCriterion {
                result.status = .done
                result.detail = "Finished: \(observation.title.isEmpty ? observation.url : observation.title)"
                break
            }
            if goal >= budget.goalThreshold {
                result.status = .goalAchieved
                result.detail = "Goal looks met (p = \(Self.percent(goal)))."
                break
            }
            if stuck >= budget.stuckThreshold {
                result.status = .stuck
                result.detail = "No progress (p = \(Self.percent(stuck)))."
                break
            }

            var action = Self.action(
                for: choice, observation: observation, task: task, typingText: typingText
            )

            // A repeated action against an unchanged page is the loop's characteristic failure. The
            // Choice's distribution usually holds an equally good alternative, so take it; only stop
            // when there is nothing left to try.
            if action == previousAction, observation.fingerprint == previousFingerprint {
                if let alternative = Self.nextBest(
                    after: choice, probabilities: probabilities, observation: observation
                ) {
                    action = Self.action(
                        for: alternative, observation: observation, task: task, typingText: typingText
                    )
                } else {
                    result.status = .stuck
                    result.detail = "Repeated \(action.describedForTrace) with nothing changing."
                    break
                }
            }

            if action.changesState, !(await approve(action, observation)) {
                result.status = .needsPerson
                result.detail = "Waiting for you before: \(action.describedForTrace)."
                break
            }

            do {
                try await page.perform(action)
            } catch {
                result.status = .error
                result.detail = "\(action.describedForTrace) failed: \(error)"
                break
            }

            let step = BrowserTaskStep(
                index: steps.count + 1, action: action, choice: choice,
                confidence: confidence, goal: goal, stuck: stuck,
                detail: Self.describe(action, in: observation)
            )
            steps.append(step)
            // Published as it happens, so a surface can show the run while it runs rather than only
            // after it ends. The trace is evidence either way; live is what makes it supervision.
            onStep(step)
            previousAction = action
            previousFingerprint = observation.fingerprint
        }

        result.steps = steps
        result.usage = usage
        result.finalURL = lastObservation?.url ?? ""
        return result
    }

    // MARK: Criteria and state

    static let doneCriterion = "done"
    static let scrollCriterion = "scroll"
    static let backCriterion = "back"

    static func questions(observation: BrowserTaskObservation) -> [String: JevQuestion] {
        var criteria: [String: String] = [:]
        for element in observation.elements {
            criteria[element.id] = element.summary
        }
        criteria[scrollCriterion] = "scroll the page down to see more"
        criteria[backCriterion] = "go back to the previous page"
        criteria[doneCriterion] = "the task is already satisfied on this page"

        return [
            "next": .choice(
                instructions: """
                Which single action is the best next step toward the task? Choose an element to \
                click it. Choose a text field to type into it and press Enter. Choose done only when \
                the current page already satisfies the task.
                """,
                criteria: criteria
            ),
            "goal": .noul(instructions: "The current page already satisfies the task."),
            "stuck": .noul(instructions: "The last action made no progress toward the task."),
        ]
    }

    /// The state Jev reads. Text, not JSON: the element list is the part that must stay legible to a
    /// person reading a trace, and a line per element is the cheapest form that is.
    static func state(task: String, observation: BrowserTaskObservation, maxElements: Int) -> String {
        var lines = [
            "TASK: \(task)",
            "URL: \(observation.url)",
            "TITLE: \(observation.title)",
            "",
            "PAGE TEXT:",
            observation.excerpt,
            "",
            "ELEMENTS:",
        ]
        for element in observation.elements.prefix(maxElements) {
            lines.append("\(element.id) | \(element.summary)")
        }
        if observation.isTruncated || observation.elements.count > maxElements {
            lines.append("(the page had more elements than are listed)")
        }
        return lines.joined(separator: "\n")
    }

    /// A human name for an action, using the observation the action was chosen from.
    ///
    /// The handle stays in `BrowserTaskAction` (it is what executes and what the audit log records);
    /// this is only what a person reads in the trace.
    static func describe(_ action: BrowserTaskAction, in observation: BrowserTaskObservation) -> String {
        func name(_ id: String) -> String? {
            guard let element = observation.elements.first(where: { $0.id == id }),
                  !element.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return element.text
        }
        switch action {
        case .click(let id):
            return name(id).map { "Click “\($0)”" } ?? "Click \(id)"
        case .type(let id, let text):
            let shown = text.count > 40 ? String(text.prefix(40)) + "…" : text
            return name(id).map { "Type “\(shown)” into “\($0)”" } ?? "Type “\(shown)”"
        case .scroll:
            return "Scroll down"
        case .back:
            return "Go back"
        case .done:
            return "Done"
        }
    }

    static func action(
        for criterion: String,
        observation: BrowserTaskObservation,
        task: String,
        typingText: @MainActor (BrowserTaskElement, String) -> String
    ) -> BrowserTaskAction {
        switch criterion {
        case doneCriterion: return .done
        case scrollCriterion: return .scroll(deltaY: 600)
        case backCriterion: return .back
        default:
            guard let element = observation.elements.first(where: { $0.id == criterion }) else {
                return .scroll(deltaY: 600)
            }
            if element.isEditable {
                return .type(elementID: element.id, text: typingText(element, task))
            }
            return .click(elementID: element.id)
        }
    }

    /// The next-best criterion after `chosen`, from the distribution Jev returned.
    ///
    /// A floor of 5% keeps a nearly-zero option from being treated as a real alternative; split
    /// probability across several similar links is the case this is for, and those sit far above it.
    static func nextBest(
        after chosen: String, probabilities: [String: Double], observation: BrowserTaskObservation
    ) -> String? {
        probabilities
            .filter { $0.key != chosen && $0.value >= 0.05 }
            .max { $0.value < $1.value }?
            .key
    }

    // MARK: Typing

    /// What to type when no typing model is configured.
    ///
    /// Jev never generates text, so something must. The honest fallback is the task's own words: a
    /// double-quoted phrase if the person supplied one, otherwise the task with the instruction
    /// verbs stripped. It is deliberately dumb and deliberately visible — a field filled with task
    /// keywords is reported as such in the trace, never presented as a generated answer.
    public static func keywordText(for element: BrowserTaskElement, task: String) -> String {
        if let quoted = firstQuotedPhrase(in: task) { return quoted }
        let stripped = task
            .replacingOccurrences(of: "and stop", with: "", options: [.caseInsensitive])
            .replacingOccurrences(of: "then stop", with: "", options: [.caseInsensitive])
        let stopWords: Set<String> = [
            "search", "find", "go", "to", "the", "a", "an", "for", "on", "in", "open",
            "navigate", "type", "enter", "click", "page", "website", "site", "please",
        ]
        let words = stripped
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !stopWords.contains($0.lowercased()) }
        return words.prefix(6).joined(separator: " ")
    }

    private static func firstQuotedPhrase(in task: String) -> String? {
        let quotes: [(Character, Character)] = [("\"", "\""), ("“", "”")]
        for (open, close) in quotes {
            guard let start = task.firstIndex(of: open) else { continue }
            let rest = task[task.index(after: start)...]
            guard let end = rest.firstIndex(of: close) else { continue }
            let phrase = String(rest[..<end]).trimmingCharacters(in: .whitespaces)
            if !phrase.isEmpty { return phrase }
        }
        return nil
    }

    private static func percent(_ value: Double) -> String {
        String(format: "%.0f%%", value * 100)
    }
}

// MARK: - Decoding Jev's answers

extension JevAnswer: Decodable {
    private enum CodingKeys: String, CodingKey {
        case type, choice, noul, score, confidence, probabilities
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "choice":
            let choice = try container.decode(String.self, forKey: .choice)
            let confidence = try container.decodeIfPresent(Double.self, forKey: .confidence) ?? 0
            let probabilities = try container.decodeIfPresent([String: Double].self, forKey: .probabilities) ?? [:]
            self = .choice(choice, confidence: confidence, probabilities: probabilities)
        case "noul":
            self = .noul(try container.decode(Double.self, forKey: .noul))
        case "score":
            let score = try container.decode(Double.self, forKey: .score)
            let confidence = try container.decodeIfPresent(Double.self, forKey: .confidence) ?? 0
            self = .score(score, confidence: confidence)
        default:
            self = .other(type)
        }
    }
}

extension JevResponse: Decodable {
    private enum CodingKeys: String, CodingKey { case model, answers, usage }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            model: try container.decodeIfPresent(String.self, forKey: .model) ?? "",
            answers: try container.decode([String: JevAnswer].self, forKey: .answers),
            usage: try container.decodeIfPresent(JevUsage.self, forKey: .usage)
        )
    }
}
