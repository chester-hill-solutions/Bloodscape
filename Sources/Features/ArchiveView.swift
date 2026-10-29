import BaseKit
import SwiftUI

/// Closed tabs, kept recoverable and listable.
///
/// An overlay like History and Downloads, for the same reason: the archive is a place to look, not
/// a window to manage. Restoring is one click; clearing asks first because it is the only action
/// here that cannot be undone from the archive itself.
struct ArchiveView: View {
    @Bindable var controller: BrowserController

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "archivebox").foregroundStyle(.secondary)
                TextField("Search archived tabs", text: $controller.archiveQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if controller.archiveResults.isEmpty {
                Text(controller.workspace.archive.isEmpty ? "No archived tabs" : "No matches")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(controller.archiveResults) { archived in
                            row(archived)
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
        .confirmationDialog(
            "Clear the archive?",
            isPresented: $controller.isClearArchiveConfirmationPresented
        ) {
            Button("Clear Archive", role: .destructive) { controller.clearArchive() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every archived tab. It cannot be undone from the archive.")
        }
    }

    private func row(_ archived: ArchivedItem) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(controller.displayTitle(for: archived.item))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let url = archived.item.url {
                        Text(Omnibox.displayString(for: url))
                            .lineLimit(1)
                    }
                    Text("·")
                    Text(archived.archivedAt, style: .relative)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Restore") { controller.restoreArchived(archived.id) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    private var footer: some View {
        HStack {
            Text("\(controller.workspace.archive.count) archived")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Clear Archive") {
                controller.isClearArchiveConfirmationPresented = true
            }
            .disabled(controller.workspace.archive.isEmpty)
            Button("Done") { controller.isArchivePresented = false }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
