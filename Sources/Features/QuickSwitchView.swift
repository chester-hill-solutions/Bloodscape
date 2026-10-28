import BaseKit
import SwiftUI
import UI

/// A person-opened tab/history picker. Query and destinations belong to the caller; selecting one
/// emits a callback rather than navigating or changing the workspace from this view.
public struct QuickSwitchView: View {
    @Binding private var query: String
    private let results: [BrowserQuickSearchEntry]
    private let onSelect: (BrowserQuickSearchEntry) -> Void
    private let onDismiss: () -> Void

    @State private var selection: Int? = 0
    @State private var didFinish = false
    @FocusState private var isFocused: Bool

    public init(query: Binding<String>, results: [BrowserQuickSearchEntry],
                onSelect: @escaping (BrowserQuickSearchEntry) -> Void, onDismiss: @escaping () -> Void) {
        self._query = query
        self.results = Array(results.prefix(BrowserQuickSearch.maximumResults))
        self.onSelect = onSelect
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(ChromeColors.secondaryText)
                TextField("Search tabs and history…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .focused($isFocused)
                    .onSubmit { chooseSelected() }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            Divider()
            if results.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "No tabs or history yet" : "No matches")
                        .font(.headline)
                    Text("Search open tabs and browsing history in this profile.")
                        .font(.caption).foregroundStyle(ChromeColors.secondaryText)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(results) { entry in
                                Button { choose(entry) } label: {
                                    row(entry, selected: selectedEntryID == entry.id)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(entry.id)
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel(entry.title + ", " + entry.url.absoluteString)
                                .accessibilityHint(entry.kind == .tab ? "Switch to this tab" : "Open this history page")
                                .accessibilityAddTraits(selectedEntryID == entry.id ? [.isSelected] : [])
                            }
                        }
                    }
                    .onChange(of: selection) { _, index in
                        if let index, results.indices.contains(index) { proxy.scrollTo(results[index].id, anchor: .center) }
                    }
                }
            }
            Divider()
            HStack {
                Text("↑↓ to choose · ↩ to open · esc to close")
                Spacer()
                Text("\(results.count) \(results.count == 1 ? "result" : "results")")
            }
            .font(.caption).foregroundStyle(ChromeColors.secondaryText)
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .frame(width: 620, height: 420)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Switch tabs and open history")
        .onAppear {
            didFinish = false
            selection = results.isEmpty ? nil : 0
            // This view is mounted by the person's quick-switch command. No agent event mounts it.
            DispatchQueue.main.async { if !didFinish { isFocused = true } }
        }
        .onChange(of: query) { _, _ in selection = results.isEmpty ? nil : 0 }
        .onChange(of: results.map(\.id)) { _, _ in
            selection = BrowserQuickSearch.selectedIndex(afterMoving: 0, from: selection, resultCount: results.count)
        }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.return) { chooseSelected(); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }

    private func row(_ entry: BrowserQuickSearchEntry, selected: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: entry.kind == .tab ? "rectangle.on.rectangle" : "clock")
                .frame(width: 22).foregroundStyle(ChromeColors.secondaryText)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title.isEmpty ? entry.url.absoluteString : entry.title).lineLimit(1)
                Text(entry.url.absoluteString).font(.caption).foregroundStyle(ChromeColors.secondaryText).lineLimit(1)
                if !entry.detail.isEmpty {
                    Text(entry.detail).font(.caption2).foregroundStyle(ChromeColors.secondaryText).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(entry.kind == .tab ? "Switch tab" : "Open history")
                .font(.caption2).foregroundStyle(ChromeColors.secondaryText)
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(selected ? Color.accentColor.opacity(0.18) : .clear)
    }

    private func move(_ delta: Int) {
        selection = BrowserQuickSearch.selectedIndex(afterMoving: delta, from: selection, resultCount: results.count)
    }

    private func chooseSelected() {
        guard !didFinish, let selection, results.indices.contains(selection) else { return }
        choose(results[selection])
    }

    private var selectedEntryID: String? {
        guard let selection, results.indices.contains(selection) else { return nil }
        return results[selection].id
    }

    private func choose(_ entry: BrowserQuickSearchEntry) {
        guard !didFinish else { return }
        didFinish = true
        onSelect(entry)
    }

    private func dismiss() {
        guard !didFinish else { return }
        didFinish = true
        onDismiss()
    }
}
