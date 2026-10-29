import BaseKit
import SwiftUI
import UI

/// A small prompt for renaming a sidebar folder. The model refuses an empty title; this view keeps
/// the draft separate so Cancel never touches the persisted name.
public struct FolderRenameView: View {
    @Bindable var controller: BrowserController

    public init(controller: BrowserController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Folder")
                .font(.system(size: 15, weight: .medium))
            TextField("Folder name", text: $controller.folderRenameDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { controller.commitFolderRename() }
            HStack {
                Spacer()
                Button("Cancel") { controller.isFolderRenamePresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") { controller.commitFolderRename() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(controller.folderRenameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 360)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
    }
}
