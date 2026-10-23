import AppKit
import BaseKit
import SwiftUI

/// The downloads panel — an overlay, like history and the palette.
public struct DownloadsView: View {
    @Bindable var controller: BrowserController

    public init(controller: BrowserController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                Text("Downloads").font(.system(size: 16, weight: .medium))
                Spacer()
                if controller.downloads.activeCount > 0 {
                    Text("\(controller.downloads.activeCount) in progress")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if controller.downloads.items.isEmpty {
                Text("No downloads yet")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(controller.downloads.recent()) { item in
                            row(item)
                        }
                    }
                }
            }

            Divider()
            footer
        }
        .frame(width: 640, height: 420)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
    }

    private func row(_ item: DownloadItem) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol(for: item))
                .frame(width: 18)
                .foregroundStyle(item.state == .completed ? .secondary : .tertiary)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.fileName)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if item.isActive {
                    // An unknown length shows an indeterminate bar rather than 0%, because
                    // "unknown" and "not started" must not look the same.
                    if let fraction = item.fractionCompleted {
                        ProgressView(value: fraction).progressViewStyle(.linear)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }

                HStack(spacing: 6) {
                    Text(statusText(for: item))
                    if let host = item.sourceURL?.host() {
                        Text("·")
                        Text(host).lineLimit(1)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 8)

            if item.state == .completed, let destination = item.destination {
                Button("Reveal") {
                    NSWorkspace.shared.activateFileViewerSelecting([destination])
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func symbol(for item: DownloadItem) -> String {
        switch item.state {
        case .completed: "doc"
        case .inProgress: "arrow.down.circle"
        case .canceled: "slash.circle"
        case .failed: "exclamationmark.triangle"
        }
    }

    private func statusText(for item: DownloadItem) -> String {
        let received = ByteCountFormatter.string(fromByteCount: item.receivedBytes, countStyle: .file)
        switch item.state {
        case .inProgress:
            return item.totalBytes > 0
                ? "\(received) of \(ByteCountFormatter.string(fromByteCount: item.totalBytes, countStyle: .file))"
                : received
        case .completed:
            return "Completed · \(received)"
        case .canceled:
            return "Canceled"
        case .failed:
            return "Failed — did not finish before the app closed"
        }
    }

    private var footer: some View {
        HStack {
            Text("\(controller.downloads.items.count) item\(controller.downloads.items.count == 1 ? "" : "s")")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Clear") { controller.clearDownloads() }
                .disabled(controller.downloads.items.isEmpty)
            Button("Done") { controller.isDownloadsPresented = false }
                .keyboardShortcut(.escape, modifiers: [])
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
