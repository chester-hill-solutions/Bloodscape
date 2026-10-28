import Foundation
import SwiftUI
import UI

/// Thread selection is always a person action. Updating counts never selects or expands a row.
struct PersonConversationChooser: View {
    let conversations: [PersonConversationSummary]
    let activeID: String
    let savedIDs: Set<String>
    let onSelect: (String) -> Void
    @State private var isExpanded = false
    @State private var query = ""

    init(conversations: [PersonConversationSummary], activeID: String, savedIDs: Set<String> = [],
         onSelect: @escaping (String) -> Void) {
        self.conversations = conversations
        self.activeID = activeID
        self.savedIDs = savedIDs
        self.onSelect = onSelect
    }

    private var matches: [PersonConversationSummary] {
        let needle = normalized(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return conversations }
        return conversations.filter { normalized($0.title).contains(needle) || normalized($0.sourceURL).contains(needle) }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 7) {
                TextField("Search titles or page addresses", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Search conversations")
                if matches.isEmpty {
                    Text(conversations.isEmpty ? "No page conversations yet." : "No conversations match this search.")
                        .font(.caption).foregroundStyle(ChromeColors.secondaryText)
                        .padding(.vertical, 6)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(matches, id: \.id) { conversation in
                                row(conversation)
                            }
                        }
                    }
                    .frame(height: min(160, CGFloat(matches.count) * 68))
                }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 6) {
                Text("Conversations (\(conversations.count))").font(.caption.weight(.semibold))
                let unread = conversations.reduce(0) { $0 + $1.unreadCount }
                if unread > 0 {
                    Text("\(unread) new").font(.caption2.weight(.semibold)).foregroundStyle(ChromeColors.secondaryText)
                }
                Spacer(minLength: 4)
                if let selected = conversations.first(where: { $0.id == activeID }) {
                    if selected.isPrivate { Image(systemName: "eye.slash").font(.caption2).foregroundStyle(ChromeColors.secondaryText) }
                    else if savedIDs.contains(selected.id) {
                        Image(systemName: "internaldrive").font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                            .accessibilityLabel("Saved on this Mac")
                    }
                    Text(selected.title).font(.caption).foregroundStyle(ChromeColors.secondaryText).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Page conversations")
    }

    private func row(_ conversation: PersonConversationSummary) -> some View {
        Button {
            onSelect(conversation.id)
            isExpanded = false
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if conversation.id == activeID {
                        Image(systemName: "checkmark").font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                    }
                    Text(conversation.title).font(.caption.weight(.medium)).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if conversation.unreadCount > 0 {
                        Text("\(conversation.unreadCount) new").font(.caption2.weight(.semibold))
                            .foregroundStyle(ChromeColors.secondaryText)
                    }
                }
                Text(conversation.sourceURL).font(.caption2).foregroundStyle(ChromeColors.secondaryText).lineLimit(1)
                if conversation.hasDraft || conversation.pendingCount > 0 || conversation.isPrivate || savedIDs.contains(conversation.id) {
                    HStack(spacing: 7) {
                        if conversation.hasDraft { Text("Draft") }
                        if conversation.pendingCount > 0 { Text("\(conversation.pendingCount) waiting") }
                        if conversation.isPrivate { Label("Private", systemImage: "eye.slash") }
                        else if savedIDs.contains(conversation.id) {
                            Label("Saved on this Mac", systemImage: "internaldrive")
                                .help("Captured source, drafts and replies are saved locally. Reconnect explicitly to send again.")
                        }
                    }
                    .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
                }
            }
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(conversation.id == activeID ? Color.accentColor.opacity(0.09) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(conversation.id == activeID ? [.isSelected] : [])
    }

    private func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}
