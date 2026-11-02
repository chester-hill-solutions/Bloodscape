import CCef
import Foundation

/// Which native file dialog CEF asked for.
public enum CefFileDialogMode: String, Sendable, Equatable, CaseIterable {
    /// Pick one existing file.
    case open
    /// Pick one or more existing files.
    case openMultiple = "open_multiple"
    /// Pick one existing directory.
    case openFolder = "open_folder"
    /// Pick a destination, which may not exist yet.
    case save

    init?(cefValue: cef_file_dialog_mode_t) {
        switch cefValue {
        case FILE_DIALOG_OPEN: self = .open
        case FILE_DIALOG_OPEN_MULTIPLE: self = .openMultiple
        case FILE_DIALOG_OPEN_FOLDER: self = .openFolder
        case FILE_DIALOG_SAVE: self = .save
        default: return nil
        }
    }
}

/// A file chooser raised by the page (`<input type=file>`, `showPicker()`, a save target).
///
/// The paths are the person's answer, not page content: nothing here or in the callback is exposed
/// to the agent wire.
public struct CefFileDialog: Sendable, Equatable {
    public var mode: CefFileDialogMode
    public var title: String
    public var defaultFilePath: String
    /// Lower-cased MIME types or extensions (`image/*`, `.pdf`) CEF would have offered.
    public var acceptFilters: [String]

    public init(mode: CefFileDialogMode, title: String, defaultFilePath: String, acceptFilters: [String]) {
        self.mode = mode
        self.title = title
        self.defaultFilePath = defaultFilePath
        self.acceptFilters = acceptFilters
    }
}

/// Resolves a file chooser. Call ``continue(paths:)`` with the person's choice or ``cancel()``.
///
/// CEF's contract says a single path for open/save and one or more for multi-open; passing an empty
/// list is treated as a cancel. The wrapper owns the CEF reference either way, so a dropped wrapper
/// never leaks it.
public final class CefFileDialogCallback: @unchecked Sendable {
    private let raw: UnsafeMutablePointer<cef_file_dialog_callback_t>
    private let lock = NSLock()
    private var consumed = false

    init(raw: UnsafeMutablePointer<cef_file_dialog_callback_t>) {
        self.raw = raw
    }

    deinit {
        if !consumed { cefRelease(UnsafeMutableRawPointer(raw)) }
    }

    public func `continue`(paths: [String]) {
        lock.lock()
        guard !consumed, !paths.isEmpty else {
            lock.unlock()
            cancel()
            return
        }
        consumed = true
        lock.unlock()

        guard let list = cef_string_list_alloc() else {
            raw.pointee.cancel?(raw)
            cefRelease(UnsafeMutableRawPointer(raw))
            return
        }
        for path in paths {
            _ = CefStringUtil.withCefString(path) { cef_string_list_append(list, $0) }
        }
        raw.pointee.cont?(raw, list)
        cef_string_list_free(list)
        cefRelease(UnsafeMutableRawPointer(raw))
    }

    public func cancel() {
        lock.lock()
        guard !consumed else { lock.unlock(); return }
        consumed = true
        lock.unlock()
        raw.pointee.cancel?(raw)
        cefRelease(UnsafeMutableRawPointer(raw))
    }
}
