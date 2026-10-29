import BaseKit
import SwiftUI

/// Person-opened update information. Merely presenting this view performs no network request.
public struct UpdatePanel: View {
    private let status: String
    private let currentVersion: String
    private let release: BrowserRelease?
    private let isChecking: Bool
    private let isInstalling: Bool
    private let onCheck: () -> Void
    private let onDismiss: () -> Void
    private let onDownload: (URL) -> Void
    private let onInstall: (BrowserRelease) -> Void

    public init(status: String, currentVersion: String, release: BrowserRelease?,
                isChecking: Bool, isInstalling: Bool,
                onCheck: @escaping () -> Void, onDismiss: @escaping () -> Void,
                onDownload: @escaping (URL) -> Void,
                onInstall: @escaping (BrowserRelease) -> Void) {
        self.status = status
        self.currentVersion = currentVersion
        self.release = release
        self.isChecking = isChecking
        self.isInstalling = isInstalling
        self.onCheck = onCheck
        self.onDismiss = onDismiss
        self.onDownload = onDownload
        self.onInstall = onInstall
    }

    /// A feed that publishes a digest promises verifiable bytes; one that does not gets the old,
    /// honest "download it yourself" path rather than an install the app cannot check.
    private var isVerifiable: Bool { release?.sha256 != nil }

    /// The feed's supported floor. A required update must still show its button: the message alone
    /// is a dead end, and it is the reason this is computed from the release rather than thrown by
    /// the checker.
    private var isRequired: Bool {
        guard let release,
              let current = BrowserVersion(currentVersion),
              let minimum = release.minimumSupportedVersion.flatMap(BrowserVersion.init)
        else { return false }
        return current < minimum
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
                    if isChecking || isInstalling { ProgressView().controlSize(.small) }
                    Text(status).fixedSize(horizontal: false, vertical: true)
                }
                if let release {
                    Text("CrabScape \(release.version)").font(.headline)
                    if isRequired {
                        Label(
                            "This build is no longer supported. Update to keep receiving fixes.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                    }
                    if let notes = release.notes, !notes.isEmpty {
                        ScrollView {
                            Text(notes)
                                .font(.callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 220)
                    }
                    Text(isVerifiable
                         ? "The download is checked against the feed's SHA-256 and this app's signing team before it replaces this copy. CrabScape restarts when it is installed."
                         : "Download the release, then replace the app after quitting CrabScape.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            Divider()
            HStack(spacing: 10) {
                Button(isChecking ? "Checking…" : "Check Again", action: onCheck)
                    .disabled(isChecking || isInstalling)
                Spacer()
                if let release {
                    if isVerifiable {
                        Button(isInstalling ? "Installing…" : "Download & Install") {
                            onInstall(release)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isInstalling || isChecking)
                    } else {
                        Button("Download Update") { onDownload(release.downloadURL) }
                            .buttonStyle(.borderedProminent)
                            .disabled(isInstalling || isChecking)
                    }
                }
                Button("Done", action: onDismiss)
                    .disabled(isInstalling)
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
