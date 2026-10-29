import BaseKit
import SwiftUI
import UI

/// Import bookmarks and history from a Chrome-family profile.
///
/// The panel is a **dry run first**: it names the source, the counts, and every URL that would be
/// skipped because it is already present. Only the second action writes, and it writes only the
/// rows the summary named.
public struct ImportFromBrowserView: View {
    @Bindable var controller: BrowserController

    public init(controller: BrowserController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down.on.square")
                    .foregroundStyle(.secondary)
                Text("Import from Another Browser")
                    .font(.system(size: 16, weight: .medium))
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if controller.importProfiles.isEmpty {
                        Text(controller.importError ?? "No importable browser profile was found.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        profilePicker
                        if let preview = controller.importPreview {
                            summary(preview)
                            if !preview.warnings.isEmpty {
                                warnings(preview.warnings)
                            }
                        }
                        if let result = controller.importResult {
                            resultSummary(result)
                        } else if let error = controller.importError {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(ChromeColors.errorText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(16)
            }

            Divider()
            footer
        }
        .frame(width: 540, height: 430)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
    }

    private var profilePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Source")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(ChromeColors.secondaryText)
                .textCase(.uppercase)
            if controller.importProfiles.count == 1, let profile = controller.importProfiles.first {
                Text(profile.displayName)
                    .font(.callout)
            } else {
                Picker("Profile", selection: Binding(
                    get: { controller.selectedImportProfileID ?? "" },
                    set: { controller.selectImportProfile($0) }
                )) {
                    ForEach(controller.importProfiles) { profile in
                        Text(profile.displayName).tag(profile.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
        }
    }

    private func summary(_ preview: BrowserImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            summaryRow(
                symbol: "bookmark",
                title: "Bookmarks",
                detail: "\(preview.newBookmarks.count) new · \(preview.duplicateBookmarkCount) already present"
            )
            summaryRow(
                symbol: "clock.arrow.circlepath",
                title: "History",
                detail: "\(preview.newHistory.count) new · \(preview.duplicateHistoryCount) already present"
            )
            Text("Existing bookmarks and history are never overwritten. A duplicate URL is skipped and counted above.")
                .font(.caption2)
                .foregroundStyle(ChromeColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func summaryRow(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout)
                Text(detail).font(.caption).foregroundStyle(ChromeColors.secondaryText)
            }
        }
    }

    private func warnings(_ warnings: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(warnings, id: \.self) { warning in
                Text(warning)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }

    private func resultSummary(_ result: BrowserImportResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Import complete")
                .font(.callout.weight(.semibold))
            Text("\(result.importedBookmarks) bookmark(s) and \(result.importedHistory) history row(s) imported. "
                + "\(result.skippedBookmarks) bookmark(s) and \(result.skippedHistory) history row(s) were already present and were left untouched.")
                .font(.caption)
                .foregroundStyle(ChromeColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }

    private var footer: some View {
        HStack {
            if let preview = controller.importPreview, controller.importResult == nil {
                Text("Nothing is written until you choose Import.")
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
            }
            Spacer()
            Button("Close") { controller.isImportPresented = false }
                .keyboardShortcut(.cancelAction)
            if controller.importResult == nil {
                Button("Import") { controller.applyBrowserImport() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(controller.importPreview?.hasChanges != true)
            } else {
                Button("Done") { controller.isImportPresented = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
