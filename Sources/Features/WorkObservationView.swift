import AppKit
import BaseKit
import SwiftUI
import UI

/// A person's bounded page read, kept separate from an agent's claim and their review decision.
/// Arrival of an observation never presents, selects, focuses or scrolls anything.
public struct WorkObservationView: View {
    private let work: WorkItem
    private let observation: WorkObservationPresentation?
    private let onCheckResult: (WorkItem, String) -> Void
    @State private var expectedText = ""
    @State private var criterionError: String?
    @State private var criterionRevision: Int

    public init(work: WorkItem, observation: WorkObservationPresentation?,
                onCheckResult: @escaping (WorkItem, String) -> Void) {
        self.work = work
        self.observation = observation
        self.onCheckResult = onCheckResult
        self._criterionRevision = State(initialValue: work.claimRevision)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Browser observations", systemImage: "doc.text.magnifyingglass")
                    .font(.caption.weight(.semibold))
                Spacer(minLength: 4)
                Text("This session").font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                    .help("Captures and check phrases are not saved or sent to the agent.")
            }
            HStack(spacing: 8) {
                TextField("Exact text (optional)", text: $expectedText)
                    .font(.caption).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Exact text for the next browser check, optional")
                    .onSubmit { check() }
                Button("Check result", action: check)
                    .font(.caption).buttonStyle(.bordered)
                    .help("Read existing referenced pages. A match reports literal text at check time.")
            }
            if criterionRevision != work.claimRevision {
                Text("The work changed. Review the claim and phrase before checking again.")
                    .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
            }
            if isChecking {
                ProgressView().controlSize(.small).opacity(isChecking ? 1 : 0)
                    .accessibilityHidden(!isChecking)
                    .accessibilityLabel("Checking referenced pages")
            }
            if work.isPrivate {
                Text("Private work is excluded from browser checks.")
                    .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
            } else if work.tabIDs.isEmpty {
                Text("This result has no referenced tabs to check.")
                    .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
            } else if let observation, expectedText != observation.expectedText {
                Text("Edited phrase · applies to the next check")
                    .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
            }
            if let criterionError {
                Text(criterionError).font(.caption2).foregroundStyle(ChromeColors.errorText)
            }
            if let observation {
                capturedResult(observation)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.separator))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Browser observations for this agent claim")
    }

    private var isChecking: Bool { observation?.isChecking == true }

    private func check() {
        guard !isChecking else { return }
        guard !work.isPrivate, !work.tabIDs.isEmpty else {
            // The unavailable reason is already visible beside the stable control.
            criterionError = nil
            return
        }
        guard expectedText.utf8.count <= 1_024 else {
            criterionError = "Use a shorter exact phrase before checking."
            return
        }
        criterionError = nil
        criterionRevision = work.claimRevision
        onCheckResult(work, expectedText)
    }

    private func capturedResult(_ report: WorkObservationPresentation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text(checkTitle(report.state)).font(.caption.weight(.semibold))
            if report.state != .captured && report.state != .checking {
                Text(report.message).font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if report.expectedText.isEmpty {
                Text("Exact phrase: not requested").font(.caption2).foregroundStyle(ChromeColors.secondaryText)
            } else {
                Text((report.state == .invalidCriterion ? "Not checked: “" : "Checked phrase: “") + report.expectedText + "”")
                    .font(.caption2).textSelection(.enabled).lineLimit(3).help(report.expectedText)
            }
            if report.omittedPageCount > 0 {
                Text("First \(report.referencedPageCount - report.omittedPageCount) of \(report.referencedPageCount) references · \(report.omittedPageCount) outside this check")
                    .font(.caption2.weight(.medium)).foregroundStyle(ChromeColors.secondaryText)
            }
            ForEach(report.pages) { page in
                WorkPageObservationView(page: page)
            }
        }
    }

    private func checkTitle(_ state: WorkObservationPresentation.State) -> String {
        switch state {
        case .checking: "Checking referenced pages…"
        case .captured: "Captured page text"
        case .unavailable: "Page check unavailable"
        case .cancelled: "Check cancelled"
        case .workChanged: "The work changed; check again"
        case .invalidCriterion: "The exact phrase could not be checked"
        }
    }
}

private struct WorkPageObservationView: View {
    let page: WorkPageObservation
    @State private var isExcerptExpanded = false
    @State private var isDetailExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            pageOutcome
            DisclosureGroup("Capture details", isExpanded: $isDetailExpanded) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(page.title.isEmpty ? "Referenced page" : page.title)
                        .font(.caption.weight(.medium)).lineLimit(2).textSelection(.enabled)
                    if let url = page.url {
                        Text(url).font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                            .lineLimit(2).textSelection(.enabled).help(url)
                    }
                    if let capturedAt = page.capturedAt {
                        Text("Captured " + capturedAt.formatted(date: .abbreviated, time: .standard))
                            .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                    }
                    if !page.text.isEmpty {
                        DisclosureGroup("Captured page excerpt", isExpanded: $isExcerptExpanded) {
                            ScrollView {
                                Text(page.text).font(.caption2).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 110).padding(.top, 5)
                        }
                        .font(.caption2)
                    }
                }.padding(.top, 5)
            }
            .font(.caption2)
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var pageOutcome: some View {
        switch page.state {
        case .privatePage:
            Label("Private page · not read", systemImage: "eye.slash")
                .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
        case .unavailable:
            Text("Page unreadable or no longer available · result unknown")
                .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
        case .pageChanged:
            if page.capturedAt != nil {
                Label("Earlier page · historical observation", systemImage: "clock")
                    .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                literalMatch
                Text("Page changed since capture · current content unknown.")
                    .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
            } else {
                Text("Page changed during the check · result unknown")
                    .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
            }
        case .captured:
            literalMatch
        }
    }

    @ViewBuilder
    private var literalMatch: some View {
        switch page.match {
        case .found:
            Text("Found at check time").font(.caption2.weight(.medium))
        case .notFound:
            Text("Not found in the captured text").font(.caption2.weight(.medium))
        case .unknown:
            Text("Exact phrase result unknown").font(.caption2.weight(.medium))
        case .notRequested:
            Text("Page content captured · no exact phrase requested")
                .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
        }
        if page.isTruncated {
            Text("Partial page capture. Text outside this excerpt was not checked.")
                .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
        }
    }
}
