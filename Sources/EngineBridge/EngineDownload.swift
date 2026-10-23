import Foundation

/// A download, in engine-neutral terms.
///
/// Deliberately a value type that carries the *suggested* name separately from the destination:
/// the engine proposes, the product decides. That split is what lets download policy live above
/// the seam rather than inside it.
public struct EngineDownload: Sendable, Equatable, Identifiable {
    /// Engine-assigned identity. Stable for the life of the download, which is what lets
    /// progress updates be matched to the request that started them.
    public var id: UInt32
    public var url: URL?
    public var suggestedName: String
    public var receivedBytes: Int64
    public var totalBytes: Int64
    public var isComplete: Bool
    public var isCanceled: Bool
    /// Where it was written, once known.
    public var destination: URL?

    public init(
        id: UInt32,
        url: URL? = nil,
        suggestedName: String,
        receivedBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        isComplete: Bool = false,
        isCanceled: Bool = false,
        destination: URL? = nil
    ) {
        self.id = id
        self.url = url
        self.suggestedName = suggestedName
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
        self.isComplete = isComplete
        self.isCanceled = isCanceled
        self.destination = destination
    }

    /// 0…1, or `nil` when the server did not report a length — which is common and must not be
    /// rendered as 0%, because "unknown" and "not started" look identical otherwise.
    public var fractionCompleted: Double? {
        guard totalBytes > 0 else { return nil }
        return min(1, max(0, Double(receivedBytes) / Double(totalBytes)))
    }
}

/// Whether to proceed with a download, and where to put it.
public enum EngineDownloadDecision: Sendable, Equatable {
    /// Proceed. `destination` is the full path including the file name; `nil` asks the engine
    /// to choose, which for CEF means `~/Downloads/<suggestedName>`.
    case allow(destination: URL?)
    case deny
}
