import BaseKit
import SwiftUI

/// Person-opened update information. Merely presenting this view performs no network request.
public struct UpdatePanel: View {
    private let status: String
    private let currentVersion: String
    private let release: BrowserRelease?
    private let isChecking: Bool
    private let onCheck: () -> Void
    private let onDismiss: () -> Void
    private let onDownload: (URL) -> Void

    public init(status: String, currentVersion: String, release: BrowserRelease?, isChecking: Bool,
                onCheck: @escaping () -> Void, onDismiss: @escaping () -> Void,
                onDownload: @escaping (URL) -> Void) {
        self.status = status
        self.currentVersion = currentVersion
        self.release = release
        self.isChecking = isChecking
        self.onCheck = onCheck
        self.onDismiss = onDismiss
        self.onDownload = onDownload
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                Text("Software Update").font(.system(size: 16, weight: .medium))
                Spacer()
                Text("Installed: \(currentVersion)").font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    if isChecking { ProgressView().controlSize(.small) }
                    Text(status).fixedSize(horizontal: false, vertical: true)
                }
                if let release {
                    Text("CrabScape \(release.version)").font(.headline)
                    if let notes = release.notes, !notes.isEmpty {
                        ScrollView {
                            Text(notes)
                                .font(.callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 220)
                    }
                    Text("Download the release, then replace the app after quitting CrabScape.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            Divider()
            HStack(spacing: 10) {
                Button(isChecking ? "Checking…" : "Check Again", action: onCheck)
                    .disabled(isChecking)
                Spacer()
                if let release {
                    Button("Download Update") { onDownload(release.downloadURL) }
                        .buttonStyle(.borderedProminent)
                }
                Button("Done", action: onDismiss)
            }
            .padding(16)
        }
        .frame(width: 540)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
    }
}
