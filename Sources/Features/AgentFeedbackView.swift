import AppKit
import BaseKit
import SwiftUI

/// What connected agents told us about the product — the MCP surface, the tooling, the browser.
///
/// The panel is a **read surface for data the app already stores locally**. Nothing here is uploaded:
/// `send_feedback` writes a JSON file, and this is how a person reads it, copies it into an issue, or
/// throws it away. Showing the session, area and severity is what makes a report actionable without
/// asking the reader to trust a wall of prose.
public struct AgentFeedbackView: View {
    @Bindable var controller: BrowserController

    public init(controller: BrowserController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if controller.agentFeedbackResults.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(controller.agentFeedbackResults) { entry in
                            row(entry)
                        }
                    }
                }
            }

            Divider()
            footer
        }
        .frame(width: 680, height: 500)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "text.bubble").foregroundStyle(.secondary)
            TextField("Search agent feedback", text: $controller.agentFeedbackQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "text.bubble")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.quaternary)
            Text(controller.feedback.entries.isEmpty
                 ? "No agent feedback yet"
                 : "No matches")
                .foregroundStyle(.secondary)
            if controller.feedback.entries.isEmpty {
                Text("Agents can call `send_feedback` to report friction in the MCP surface, the tooling or the browser. Reports stay on this machine for you to read or copy.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ entry: AgentFeedback) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.severity.rawValue.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(severityColor(entry.severity), in: Capsule())
                Text(entry.area.rawValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let tool = entry.tool {
                    Text(tool)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(entry.createdAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Text(entry.message)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            if let suggestion = entry.suggestion {
                Text("Suggestion: \(suggestion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let environment = entry.environment {
                Text(environment)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy Report") { Self.copy(entry.plainText) }
            Button("Remove Report", role: .destructive) { controller.removeAgentFeedback(entry) }
        }
        .overlay(alignment: .bottom) { Divider() }
    }

    private var footer: some View {
        HStack {
            Text("\(controller.agentFeedbackResults.count) of \(controller.feedback.entries.count)")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Copy All") {
                Self.copy(controller.agentFeedbackResults.map(\.plainText).joined(separator: "\n\n"))
            }
            .disabled(controller.agentFeedbackResults.isEmpty)
            Button("Reveal File") {
                NSWorkspace.shared.activateFileViewerSelecting([controller.feedback.fileURL])
            }
            Button("Clear") { controller.clearAgentFeedback() }
                .disabled(controller.feedback.entries.isEmpty)
            Button("Done") { controller.isAgentFeedbackPresented = false }
                .keyboardShortcut(.escape, modifiers: [])
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func severityColor(_ severity: AgentFeedback.Severity) -> Color {
        switch severity {
        case .blocker: .red
        case .friction: .orange
        case .suggestion: .blue
        }
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
