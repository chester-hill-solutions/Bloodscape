import BaseKit
import EngineBridge
import SwiftUI

/// A designed error surface for a failed load.
///
/// Replaces the engine's raw failure display (`NSURLErrorDomain` internals shown as a page, a small
/// red triangle in the status bar) with a full-screen, readable explanation and two clear actions:
/// **Try Again** (reload) and **Go Back**. The copy and classification live in ``LoadFailureCopy``
/// so they are testable; this view only lays them out.
struct ErrorPageView: View {
    let failure: EngineLoadFailure
    let onRetry: () -> Void
    let onBack: (() -> Void)?

    private var headline: String { LoadFailureCopy.headline(for: failure) }
    private var codeLabel: String { LoadFailureCopy.codeLabel(for: failure) }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.orange)
            Text(headline)
                .font(.system(size: 19, weight: .medium))
                .multilineTextAlignment(.center)
                .accessibilityLabel("Error: \(headline)")
            Text(failure.url)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .padding(.horizontal, 32)
            Text(codeLabel)
                .font(.caption)
                .foregroundStyle(.tertiary)
            HStack(spacing: 12) {
                Button("Try Again", action: onRetry)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityLabel("Try again")
                if let onBack {
                    Button("Go Back", action: onBack)
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .accessibilityLabel("Go back")
                }
            }
            .padding(.top, 8)
            if LoadFailureCopy.isConnectionFailure(failure) {
                Text("Check your internet connection, or that the address is correct, then try again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
