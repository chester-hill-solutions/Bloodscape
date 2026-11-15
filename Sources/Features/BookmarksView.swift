import AppKit
import BaseKit
import SwiftUI

/// The bookmarks panel — an overlay for the same reason history is: a browser that opens a *window*
/// to show saved links is heavier than the task deserves.
///
/// Bookmarks are a first-class store, not the sidebar's Favourites tier: a bookmark survives the tab
/// being closed and appears in the omnibox whether or not a space is showing it.
public struct BookmarksView: View {
    @Bindable var controller: BrowserController

    public init(controller: BrowserController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "book").foregroundStyle(.secondary)
                TextField("Search bookmarks", text: $controller.bookmarksQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if let message = controller.bookmarks.loadError {
                VStack(alignment: .leading, spacing: 6) {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if let original = controller.bookmarks.recoveryURL {
                        Button("Show preserved bookmarks") {
                            NSWorkspace.shared.activateFileViewerSelecting([original])
                        }
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                Divider()
            }

            if controller.bookmarkResults.isEmpty {
                Text(controller.bookmarks.bookmarks.isEmpty ? "No bookmarks yet — press ⌘D on a page" : "No matches")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(controller.bookmarkResults) { bookmark in
                            row(bookmark)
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

    private func row(_ bookmark: Bookmark) -> some View {
        Button {
            controller.openBookmark(bookmark)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(bookmark.displayTitle)
                        .lineLimit(1)
                        .foregroundStyle(.primary)
                    Text(Omnibox.displayString(for: bookmark.url))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(bookmark.createdAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Remove Bookmark", role: .destructive) { controller.removeBookmark(bookmark) }
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(bookmark.url.absoluteString, forType: .string)
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("\(controller.bookmarkResults.count) of \(controller.bookmarks.bookmarks.count)")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Bookmark Current Page") { controller.toggleBookmarkForActiveTab() }
                .disabled(controller.activeItem?.url == nil)
            Button("Done") { controller.isBookmarksPresented = false }
                .keyboardShortcut(.escape, modifiers: [])
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
