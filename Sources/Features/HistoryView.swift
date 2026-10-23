import BaseKit
import SwiftUI

/// The history panel — an overlay, like the ⌘K palette, because a browser that opens a *window*
/// to show you where you have been is heavier than the task deserves.
public struct HistoryView: View {
    @Bindable var controller: BrowserController

    public init(controller: BrowserController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                TextField("Search history", text: $controller.historyQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if controller.historyResults.isEmpty {
                Text(controller.history.entries.isEmpty ? "No history yet" : "No matches")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(controller.historyResults) { entry in
                            row(entry)
                        }
                    }
                }
            }

            Divider()
            footer
        }
        .frame(width: 640, height: 460)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
    }

    private func row(_ entry: HistoryEntry) -> some View {
        Button {
            controller.openHistoryEntry(entry)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title.isEmpty ? entry.url.absoluteString : entry.title)
                        .lineLimit(1)
                        .foregroundStyle(.primary)
                    Text(Omnibox.displayString(for: entry.url))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if entry.visitCount > 1 {
                    Text("×\(entry.visitCount)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Text(entry.visitedAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        HStack {
            Text("\(controller.historyResults.count) of \(controller.history.entries.count)")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Clear History") { controller.clearHistory() }
                .disabled(controller.history.entries.isEmpty)
            Button("Done") { controller.isHistoryPresented = false }
                .keyboardShortcut(.escape, modifiers: [])
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
