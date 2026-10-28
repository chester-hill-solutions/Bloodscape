import BaseKit
import SwiftUI
import UI

/// Opened by the person. Receiving work never presents this view or changes the active tab.
public struct WorkInboxView: View {
    private let items: [WorkItem]
    private let onReview: (WorkItem, WorkReviewDecision, String) -> Void
    private let onShowTab: (SidebarItemID) -> Void
    private let onKeepTab: (SidebarItemID) -> Void
    private let onDismiss: () -> Void
    private let tabTitle: (SidebarItemID) -> String?
    private let onRemove: ((WorkItem) -> Void)?
    private let embedded: Bool
    private let reviewRequest: UInt64
    private let observation: (WorkItem) -> WorkObservationPresentation?
    private let onCheckResult: ((WorkItem, String) -> Void)?

    @State private var comments: [String: String] = [:]
    @State private var orderedIDs: [String] = []

    public init(items: [WorkItem],
                onReview: @escaping (WorkItem, WorkReviewDecision, String) -> Void,
                onShowTab: @escaping (SidebarItemID) -> Void,
                onKeepTab: @escaping (SidebarItemID) -> Void,
                onDismiss: @escaping () -> Void,
                tabTitle: @escaping (SidebarItemID) -> String? = { _ in nil },
                onRemove: ((WorkItem) -> Void)? = nil,
                embedded: Bool = false,
                reviewRequest: UInt64 = 0,
                observation: @escaping (WorkItem) -> WorkObservationPresentation? = { _ in nil },
                onCheckResult: ((WorkItem, String) -> Void)? = nil) {
        self.items = items
        self.onReview = onReview
        self.onShowTab = onShowTab
        self.onKeepTab = onKeepTab
        self.onDismiss = onDismiss
        self.tabTitle = tabTitle
        self.onRemove = onRemove
        self.embedded = embedded
        self.reviewRequest = reviewRequest
        self.observation = observation
        self.onCheckResult = onCheckResult
    }

    @ViewBuilder
    public var body: some View {
        if embedded { embeddedContent } else { standaloneContent }
    }

    private var embeddedContent: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if items.isEmpty {
                        Text("No saved work to review.").font(.caption).foregroundStyle(ChromeColors.secondaryText)
                    } else {
                        ForEach(orderedItems) { workCard($0).id($0.id) }
                    }
                }
                .padding(12)
            }
            .onAppear { revealReadyWork(scroll) }
            .onChange(of: reviewRequest) { _, _ in revealReadyWork(scroll) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Text("Approval records your review. It does not submit a website form.")
                .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(.regularMaterial)
        }
    }

    // Snapshot order only when the person enters review. Agent arrivals append; verdicts keep
    // the current card in place, so neither update moves an editor or the person's reading position.
    private var orderedItems: [WorkItem] {
        let existing = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let retained = Set(orderedIDs)
        return orderedIDs.compactMap { existing[$0] }
            + items.filter { !retained.contains($0.id) }.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func revealReadyWork(_ scroll: ScrollViewProxy) {
        let sorted = items.sorted {
            if ($0.state == .readyForReview) != ($1.state == .readyForReview) { return $0.state == .readyForReview }
            return $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt
        }
        orderedIDs = sorted.map(\.id)
        if let first = sorted.first { scroll.scrollTo(first.id, anchor: .top) }
    }

    private var standaloneContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "tray.full").foregroundStyle(ChromeColors.secondaryText)
                Text("Agent work").font(.system(size: 16, weight: .medium))
                Spacer()
                Text("\(items.filter { $0.state == .readyForReview }.count) ready for review")
                    .font(.caption)
                    .foregroundStyle(ChromeColors.secondaryText)
                Button("Done", action: onDismiss)
            }
            .padding(16)
            Divider()

            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray").font(.largeTitle).foregroundStyle(ChromeColors.secondaryText)
                    Text("No work to review")
                    Text("Results sent by your agent will appear here.")
                        .font(.caption)
                        .foregroundStyle(ChromeColors.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(items.sorted { $0.updatedAt > $1.updatedAt }) { item in
                            workCard(item)
                        }
                    }
                    .padding(16)
                }
            }

            Divider()
            Text("Approval records your review of the result. It does not submit a website form.")
                .font(.caption)
                .foregroundStyle(ChromeColors.secondaryText)
                .padding(12)
        }
        .frame(width: 680, height: 520)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent work review")
    }

    private func workCard(_ item: WorkItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Agent claim")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ChromeColors.secondaryText)
                Spacer()
                if item.isPrivate {
                    Label("Not saved", systemImage: "eye.slash")
                        .font(.caption)
                        .foregroundStyle(ChromeColors.secondaryText)
                }
                Text(item.state.displayName)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }

            Text(item.title).font(.headline).textSelection(.enabled).accessibilityAddTraits(.isHeader)
            Text(item.summary).font(.callout).textSelection(.enabled)

            if let evidence = item.sourceEvidence {
                DisclosureGroup("Captured source excerpt") {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(evidence.quotes.enumerated()), id: \.offset) { _, quote in
                            Text("“" + quote + "”").font(.caption).textSelection(.enabled)
                        }
                        Text(evidence.url).font(.caption2).foregroundStyle(ChromeColors.secondaryText).textSelection(.enabled)
                        Text("Captured " + evidence.capturedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                        Text("Saved from the page context sent with this answer.")
                            .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                    }
                    .padding(.top, 6)
                }
                .font(.caption)
            }

            ForEach(item.tabIDs, id: \.self) { tabID in
                HStack(spacing: 10) {
                    Button(tabTitle(tabID) ?? "Show referenced tab") { onShowTab(tabID) }
                        .lineLimit(1)
                    Spacer()
                    Button("Keep tab") { onKeepTab(tabID) }
                        .help("Keep this tab after the agent disconnects")
                }
                .font(.caption)
            }

            if let onCheckResult {
                WorkObservationView(work: item, observation: observation(item), onCheckResult: onCheckResult)
                    // Agent revisions update the claim without destroying a focused phrase field.
                    // The view flags the new revision and a person action starts the next check.
                    .id(item.id)
            }

            if let comment = item.reviewComment {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Your feedback").font(.caption.weight(.semibold))
                    Text(comment).font(.callout).textSelection(.enabled)
                }
            }

            if item.state == .readyForReview {
                TextField("Feedback for the agent", text: commentBinding(for: item.id), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...3)
                reviewControls(item)
            } else if item.state == .approved {
                Button("Mark done") { review(item, .markDone) }
            } else if item.state == .done || item.state == .discarded, let onRemove {
                Button("Delete result", role: .destructive) { onRemove(item) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.separator))
    }

    @ViewBuilder
    private func reviewControls(_ item: WorkItem) -> some View {
        if embedded {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { approvalControls(item) }
                Button("Discard") { review(item, .discard) }
            }
        } else {
            HStack(spacing: 8) {
                approvalControls(item)
                Spacer()
                Button("Discard") { review(item, .discard) }
            }
        }
    }

    @ViewBuilder
    private func approvalControls(_ item: WorkItem) -> some View {
        Button("Approve result") { review(item, .approve) }.buttonStyle(.borderedProminent)
        Button("Request changes") { review(item, .requestChanges) }
            .disabled((comments[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func commentBinding(for id: String) -> Binding<String> {
        Binding(get: { comments[id] ?? "" }, set: { comments[id] = $0 })
    }

    private func review(_ item: WorkItem, _ decision: WorkReviewDecision) {
        onReview(item, decision, comments[item.id] ?? "")
    }

}
