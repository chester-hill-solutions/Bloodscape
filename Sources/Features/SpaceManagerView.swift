import BaseKit
import SwiftUI
import UI

/// Manage the spaces in this window: rename one, reorder it, or create another.
public struct SpaceManagerView: View {
    @Bindable var controller: BrowserController

    public init(controller: BrowserController) {
        self.controller = controller
    }

    private var spaces: [Space] {
        controller.window?.spaces ?? []
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "rectangle.portrait.on.rectangle.portrait")
                    .foregroundStyle(.secondary)
                Text("Manage Spaces")
                    .font(.system(size: 16, weight: .medium))
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(spaces.enumerated()), id: \.element.id) { index, space in
                        row(space, index: index)
                        if index < spaces.count - 1 { Divider() }
                    }
                }
            }

            Divider()
            HStack {
                Button("New Space") {
                    controller.perform(CommandID("cmd.newSpace"))
                }
                Spacer()
                if let error = controller.spaceManagerError {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(ChromeColors.errorText)
                }
                Button("Close") { controller.isSpaceManagerPresented = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 520, height: 420)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
    }

    @ViewBuilder
    private func row(_ space: Space, index: Int) -> some View {
        HStack(spacing: 8) {
            if controller.renamingSpaceID == space.id {
                TextField("Space name", text: $controller.spaceRenameDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { controller.commitSpaceRename() }
                Button("Save") { controller.commitSpaceRename() }
                    .buttonStyle(.link)
                Button("Cancel") {
                    controller.cancelSpaceRename()
                }
                .buttonStyle(.link)
            } else {
                if controller.activeSpace?.id == space.id {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 12)
                } else {
                    Color.clear.frame(width: 12)
                }
                Text(space.title)
                    .font(.callout)
                    .lineLimit(1)
                Spacer()
                Button("Rename") { controller.beginRenameSpace(space.id) }
                    .buttonStyle(.link)
                Button {
                    controller.moveSpace(space.id, by: -1)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                Button {
                    controller.moveSpace(space.id, by: 1)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.borderless)
                .disabled(index == spaces.count - 1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }
}
