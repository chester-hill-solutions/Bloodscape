import AppKit
import CefKit
import EngineBridge
import UniformTypeIdentifiers

/// One tab's native file chooser.
///
/// The page asks, the person chooses, and only the chosen path goes back to CEF. The agent sees a
/// `file_chooser` surface and may cancel it — it can never supply a path, because a page that can
/// talk an agent into uploading a file is a data-egress path the person did not open.
///
/// The separate `upload_file` path is not this callback: it assigns a `File` built from a file the
/// person placed in `<support>/agent-uploads`, never a chooser answer and never a path.
@MainActor
final class CefFileDialogSession {
    private(set) var pending: EngineNativeSurface?
    private var callback: CefFileDialogCallback?
    private var dialog: CefFileDialog?
    private var panel: NSSavePanel?
    private weak var window: NSWindow?
    private var presentationID: UUID?
    var onChange: (@MainActor () -> Void)?

    func present(
        dialog: CefFileDialog,
        callback: CefFileDialogCallback,
        origin: String,
        window: NSWindow?
    ) {
        cancel()
        let modeLabel: String = switch dialog.mode {
        case .open: "Choose a file"
        case .openMultiple: "Choose files"
        case .openFolder: "Choose a folder"
        case .save: "Choose where to save"
        }
        let title = dialog.title.isEmpty ? modeLabel : dialog.title
        pending = EngineNativeSurface(
            id: "ns_file_" + UUID().uuidString,
            kind: .fileChooser,
            owner: .person,
            origin: origin,
            detail: String(title.prefix(512)),
            isBlocking: true,
            isTruncated: title.count > 512
        )
        self.callback = callback
        self.dialog = dialog
        attach(to: window)
        onChange?()
    }

    func attach(to window: NSWindow?) {
        if self.window !== window { dismissPanel() }
        self.window = window
        guard panel == nil, let pending, let dialog, let window,
              window.isVisible, window.alphaValue > 0 else { return }

        let panel: NSSavePanel
        switch dialog.mode {
        case .save:
            panel = NSSavePanel()
        case .open, .openMultiple, .openFolder:
            let open = NSOpenPanel()
            open.canChooseFiles = dialog.mode != .openFolder
            open.canChooseDirectories = dialog.mode == .openFolder
            open.allowsMultipleSelection = dialog.mode == .openMultiple
            panel = open
        }
        panel.title = pending.detail
        panel.canCreateDirectories = dialog.mode == .save
        if !dialog.defaultFilePath.isEmpty {
            let url = URL(fileURLWithPath: dialog.defaultFilePath)
            if dialog.mode == .save {
                panel.directoryURL = url.deletingLastPathComponent()
                panel.nameFieldStringValue = url.lastPathComponent
            } else if dialog.mode == .openFolder {
                panel.directoryURL = url
            } else {
                panel.directoryURL = url.deletingLastPathComponent()
            }
        }
        let types = Self.contentTypes(for: dialog.acceptFilters)
        if dialog.mode != .openFolder, !types.isEmpty {
            panel.allowedContentTypes = types
        }

        let presentation = UUID()
        presentationID = presentation
        self.panel = panel
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.presentationID == presentation else { return }
            if response == .OK {
                let paths = (panel as? NSOpenPanel)?.urls.map(\.path) ?? panel.url.map { [$0.path] } ?? []
                self.finish(paths: paths)
            } else {
                self.cancel()
            }
        }
    }

    private func finish(paths: [String]) {
        guard let callback else { return }
        self.callback = nil
        clear()
        callback.continue(paths: paths)
        onChange?()
    }

    @discardableResult
    func cancel() -> Bool {
        guard pending != nil else { return false }
        let callback = self.callback
        self.callback = nil
        clear()
        callback?.cancel()
        onChange?()
        return true
    }

    func cancel(id: String) -> Bool {
        guard pending?.id == id else { return false }
        return cancel()
    }

    private func clear() {
        pending = nil
        dialog = nil
        dismissPanel()
    }

    private func dismissPanel() {
        presentationID = nil
        if let panel {
            panel.sheetParent?.endSheet(panel, returnCode: .abort)
            panel.orderOut(nil)
        }
        panel = nil
    }

    /// CEF's filters are lower-cased MIME types or `.ext` strings. Anything this Mac cannot turn
    /// into a content type is dropped rather than used to restrict the picker to nothing.
    static func contentTypes(for filters: [String]) -> [UTType] {
        var types: [UTType] = []
        for filter in filters {
            if filter.hasSuffix("/*") {
                // UTType does not accept a wildcard MIME type on every macOS version; when it
                // cannot answer, the picker stays unrestricted rather than restricted to nothing.
                if let type = UTType(mimeType: filter) { types.append(type) }
                continue
            }
            if filter.hasPrefix("."), let type = UTType(filenameExtension: String(filter.dropFirst())) {
                types.append(type)
            } else if let type = UTType(mimeType: filter) {
                types.append(type)
            }
        }
        // A save panel's extension is the useful part; de-duplicate while keeping CEF's order.
        var seen = Set<String>()
        return types.filter { seen.insert($0.identifier).inserted }
    }
}
