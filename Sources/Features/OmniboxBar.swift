import BaseKit
import SwiftUI

/// The address bar.
///
/// The interesting logic — deciding whether what you typed is an address or a search — lives in
/// `BaseKit.Omnibox`, where it has tests. This view only wires keystrokes to it.
public struct OmniboxBar: View {
    @Bindable var controller: BrowserController

    /// Owned here rather than in the controller: focus is a view concern, and a `FocusState`
    /// cannot live in an observable model. The controller only *asks* (`omniboxFocusRequest`);
    /// this view decides how to honour it.
    @FocusState private var isOmniboxFocused: Bool

    public init(controller: BrowserController) {
        self.controller = controller
    }

    private var context: CommandContext { controller.commandContext }

    public var body: some View {
        HStack(spacing: 8) {
            navButton("chevron.backward", "cmd.back", enabled: context.canGoBack)
            navButton("chevron.forward", "cmd.forward", enabled: context.canGoForward)
            navButton(
                context.isLoading ? "xmark" : "arrow.clockwise",
                context.isLoading ? "cmd.stopLoading" : "cmd.reload",
                enabled: context.hasActiveTab
            )

            TextField("Search or enter address", text: $controller.omniboxText)
                .textFieldStyle(.plain)
                .focused($isOmniboxFocused)
                .onSubmit { controller.submitOmnibox() }
                .onChange(of: controller.omniboxFocusRequest) { isOmniboxFocused = true }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))

            Button {
                controller.perform(CommandID("cmd.newTab"))
            } label: {
                Image(systemName: "plus")
            }
            .help("New tab")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func navButton(_ symbol: String, _ command: String, enabled: Bool) -> some View {
        Button {
            controller.perform(CommandID(command))
        } label: {
            Image(systemName: symbol)
                .frame(width: 22)
                .foregroundStyle(enabled ? .primary : .tertiary)
        }
        .disabled(!enabled)
    }
}
