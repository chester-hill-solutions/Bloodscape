import BaseKit
import SwiftUI
import UI

/// The last bounded run, as evidence rather than a claim.
///
/// A run that says "done" and shows nothing is indistinguishable from a run that did nothing, which is
/// exactly the failure this card exists to prevent: every step names the action, the model's confidence,
/// and the two independent judgments (`goal`, `stuck`) that the code gates read. The card is content,
/// so it lives in the work panel — the sidebar owns the authority to start a run, not the record of it.
struct BrowserTaskTraceView: View {
    let trace: BrowserTaskTrace
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 4)
                if trace.isRunning {
                    ProgressView().controlSize(.small)
                }
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(trace.isRunning)
                .help(trace.isRunning ? "Take over the tab to stop further agent actions. Hide the run after it stops." : "Hide this run")
                .accessibilityLabel("Hide this run")
            }

            Text(trace.task)
                .font(.caption)
                .foregroundStyle(ChromeColors.secondaryText)
                .lineLimit(2)

            if trace.steps.isEmpty, trace.isRunning {
                Text("Reading the page…")
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
            }

            if !trace.steps.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(trace.steps) { step in
                            stepRow(step)
                        }
                    }
                }
                .defaultScrollAnchor(.bottom)
                .scrollIndicators(.visible)
                .frame(height: min(108, CGFloat(trace.steps.count) * 36))
                .accessibilityLabel("Task steps, \(trace.steps.count) total")
                .help("Scroll to review earlier steps")
            }

            if let result = trace.result {
                Text(footer(result))
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Task run: \(title)")
    }

    /// One executed step. The confidence is the model's; `goal`/`stuck` are the independent checks the
    /// loop gates on, shown because they explain a stop the action alone cannot.
    private func stepRow(_ step: BrowserTaskStep) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(step.index)")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(ChromeColors.secondaryText)
                .frame(width: 14, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(step.detail.isEmpty ? step.action.describedForTrace : step.detail)
                    .font(.system(size: 11))
                    .lineLimit(2)
                Text("goal \(percent(step.goal)) · stuck \(percent(step.stuck))")
                    .font(.system(size: 9))
                    .foregroundStyle(ChromeColors.secondaryText)
            }
            Spacer(minLength: 4)
            Text(percent(step.confidence))
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(step.confidence >= 0.85 ? Color.primary : ChromeColors.secondaryText)
        }
    }

    private var title: String {
        guard let result = trace.result else { return "Working" }
        switch result.status {
        case .done: return "Done"
        case .goalAchieved: return "Goal looks met"
        case .needsPerson: return "Needs you"
        case .stuck: return "Stopped — no progress"
        case .maxSteps: return "Stopped — step limit"
        case .timeout: return "Stopped — out of time"
        case .cancelled: return "Stopped"
        case .error: return "Failed"
        }
    }

    private var symbol: String {
        guard let result = trace.result else { return "circle.dotted" }
        switch result.status {
        case .done, .goalAchieved: return "checkmark.circle"
        case .needsPerson: return "hand.raised"
        case .stuck, .maxSteps, .timeout, .cancelled: return "pause.circle"
        case .error: return "exclamationmark.triangle"
        }
    }

    private var tint: Color {
        guard let result = trace.result else { return .accentColor }
        switch result.status {
        case .done, .goalAchieved: return .green
        case .needsPerson: return .orange
        case .stuck, .maxSteps, .timeout, .cancelled, .error: return ChromeColors.secondaryText
        }
    }

    private func footer(_ result: BrowserTaskResult) -> String {
        var parts = ["\(trace.steps.count) step\(trace.steps.count == 1 ? "" : "s")"]
        if let usage = result.usage {
            parts.append("\(usage.inputTokens) in / \(usage.outputTokens) out")
        }
        if !result.detail.isEmpty, result.status != .done, result.status != .goalAchieved {
            parts.append(result.detail)
        }
        return parts.joined(separator: " · ")
    }

    private func percent(_ value: Double) -> String {
        String(format: "%.0f%%", value * 100)
    }
}
