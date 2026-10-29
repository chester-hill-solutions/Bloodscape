import Foundation

/// The release script accepts one to three numeric components. Compare without integer overflow.
public struct BrowserVersion: Sendable, Equatable, Comparable {
    public let rawValue: String
    private let components: [String]

    public init?(_ rawValue: String) {
        let parts = rawValue.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({
            !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
        }) else { return nil }
        self.rawValue = rawValue
        var normalized = parts.map { part -> String in
            let digits = part.drop(while: { $0 == "0" })
            return digits.isEmpty ? "0" : String(digits)
        }
        while normalized.count < 3 { normalized.append("0") }
        self.components = normalized
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.components == rhs.components }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        for (left, right) in zip(lhs.components, rhs.components) where left != right {
            return left.count == right.count ? left < right : left.count < right.count
        }
        return false
    }
}

public struct BrowserRelease: Sendable, Equatable {
    public let version: String
    public let downloadURL: URL
    public let notes: String?
    /// Lowercase SHA-256 of the download. `nil` means the publisher did not sign off on the bytes,
    /// and the app will only offer the download page — never an in-app install.
    public let sha256: String?
    /// The oldest build this feed still supports. A build below it is told to update rather than
    /// offered an optional update, which is the rollback story: supersede, never downgrade.
    public let minimumSupportedVersion: String?

    public init(
        version: String,
        downloadURL: URL,
        notes: String? = nil,
        sha256: String? = nil,
        minimumSupportedVersion: String? = nil
    ) throws {
        guard BrowserVersion(version) != nil else { throw BrowserUpdateError.invalidReleaseVersion }
        guard BrowserUpdateChecker.isHTTPS(downloadURL) else { throw BrowserUpdateError.invalidDownloadURL }
        if let sha256, !BrowserUpdateChecker.isSHA256(sha256) {
            throw BrowserUpdateError.invalidReleaseDigest
        }
        if let minimumSupportedVersion, BrowserVersion(minimumSupportedVersion) == nil {
            throw BrowserUpdateError.invalidReleaseVersion
        }
        self.version = version
        self.downloadURL = downloadURL
        self.notes = notes
        self.sha256 = sha256?.lowercased()
        self.minimumSupportedVersion = minimumSupportedVersion
    }
}

public enum BrowserUpdateError: Error, Sendable, Equatable, CustomStringConvertible {
    case notConfigured
    case invalidCurrentVersion
    case invalidReleaseVersion
    case invalidFeedURL
    case invalidDownloadURL
    case invalidFeed
    case invalidReleaseDigest
    case responseStatus(Int)
    case feedTooLarge
    case unsupportedBuild(minimum: String)

    public var description: String {
        switch self {
        case .notConfigured: "This development build has no update feed. Updates become available when a release publisher configures one."
        case .invalidCurrentVersion: "This build does not contain a valid release version."
        case .invalidReleaseVersion: "The update feed contains an invalid release version."
        case .invalidFeedURL: "The update feed must use an HTTPS address without embedded credentials."
        case .invalidDownloadURL: "The release download must use an HTTPS address without embedded credentials."
        case .invalidFeed: "The update feed could not be read. It must contain version and downloadURL strings, with optional release notes."
        case .invalidReleaseDigest: "The update feed's SHA-256 digest is not 64 hexadecimal characters."
        case .responseStatus(let status): "The update server returned HTTP \(status). Try checking again later."
        case .feedTooLarge: "The update feed exceeds the supported size."
        case .unsupportedBuild(let minimum):
            "This build is older than the \(minimum) minimum this feed supports. Update to continue."
        }
    }
}

/// Checks publisher-configured metadata. Downloads and installation always require a person action.
public enum BrowserUpdateChecker {
    private struct Feed: Decodable {
        var version: String
        var downloadURL: String
        var notes: String?
        var sha256: String?
        var minimumSupportedVersion: String?
    }

    private static let maximumFeedBytes = 65_536

    static func isHTTPS(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && !(url.host() ?? "").isEmpty &&
            url.user == nil && url.password == nil && url.fragment == nil &&
            (url.port.map { (1...65_535).contains($0) } ?? true)
    }

    /// A digest is only useful if it is exactly a SHA-256: anything shorter is a typo, anything
    /// longer is another algorithm wearing the wrong name.
    static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { $0.isHexDigit && $0.isASCII }
    }

    /// A missing feed is an offline development state; it never triggers a guessed network request.
    public static func check(currentVersion: String, feedURL: URL?) async throws -> BrowserRelease? {
        guard let feedURL else { throw BrowserUpdateError.notConfigured }
        guard isHTTPS(feedURL) else { throw BrowserUpdateError.invalidFeedURL }
        guard BrowserVersion(currentVersion) != nil else { throw BrowserUpdateError.invalidCurrentVersion }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration, delegate: HTTPSOnlyRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse,
              let responseURL = http.url, isHTTPS(responseURL) else { throw BrowserUpdateError.invalidFeedURL }
        guard http.statusCode == 200 else { throw BrowserUpdateError.responseStatus(http.statusCode) }
        guard response.expectedContentLength <= maximumFeedBytes else { throw BrowserUpdateError.feedTooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumFeedBytes else { throw BrowserUpdateError.feedTooLarge }
            data.append(byte)
        }
        try Task.checkCancellation()
        return try decodeRelease(data: data, currentVersion: currentVersion)
    }

    /// Pure validation shared by the network checker and release-feed tests.
    public static func decodeRelease(data: Data, currentVersion: String) throws -> BrowserRelease? {
        guard let current = BrowserVersion(currentVersion) else { throw BrowserUpdateError.invalidCurrentVersion }
        guard data.count <= maximumFeedBytes else { throw BrowserUpdateError.feedTooLarge }
        let feed: Feed
        do { feed = try JSONDecoder().decode(Feed.self, from: data) }
        catch { throw BrowserUpdateError.invalidFeed }
        guard let next = BrowserVersion(feed.version) else { throw BrowserUpdateError.invalidReleaseVersion }
        guard let downloadURL = URL(string: feed.downloadURL), isHTTPS(downloadURL) else {
            throw BrowserUpdateError.invalidDownloadURL
        }
        let minimum = feed.minimumSupportedVersion.flatMap(BrowserVersion.init)
        if feed.minimumSupportedVersion != nil, minimum == nil {
            throw BrowserUpdateError.invalidReleaseVersion
        }
        let release = try BrowserRelease(
            version: feed.version, downloadURL: downloadURL, notes: feed.notes,
            sha256: feed.sha256, minimumSupportedVersion: feed.minimumSupportedVersion
        )
        // Below the supported floor the update is not optional, so "up to date" would be a lie.
        if let minimum, current < minimum {
            throw BrowserUpdateError.unsupportedBuild(minimum: feed.minimumSupportedVersion ?? "")
        }
        return next > current ? release : nil
    }
}

/// Refuse HTTPS-to-HTTP redirects before sending a request over the insecure connection.
///
/// Shared with the downloader: a feed served over HTTPS that redirects the archive to HTTP would
/// otherwise hand the installer bytes over the wire an attacker can rewrite.
final class HTTPSOnlyRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url.map(BrowserUpdateChecker.isHTTPS) == true ? request : nil)
    }
}
