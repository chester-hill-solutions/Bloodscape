import Foundation
import Security

/// Where one stored credential lives: a profile, a web origin and a username.
///
/// The origin is canonicalised at construction and non-web origins are refused,
/// so a credential can never be filed under `file:` or `javascript:` — the same
/// destinations `PolicyEngine` already refuses for navigation. A reference holds
/// no secret; it is safe to put in a log, an audit row or a tool result.
public struct SecretRef: Hashable, Sendable, CustomStringConvertible {
    public let profileID: String
    public let origin: String
    public let username: String

    /// The field separator in a Keychain account string. Not valid in either half.
    static let accountSeparator = "\u{1F}"

    public init?(profileID: String, origin: String, username: String) {
        guard let canonical = Self.canonicalOrigin(origin),
              Self.isValidComponent(profileID),
              Self.isValidComponent(username) else { return nil }
        self.profileID = profileID
        self.origin = canonical
        self.username = username
    }

    public init?(profileID: String, url: URL, username: String) {
        guard let canonical = Self.canonicalOrigin(url),
              Self.isValidComponent(profileID),
              Self.isValidComponent(username) else { return nil }
        self.profileID = profileID
        self.origin = canonical
        self.username = username
    }

    /// `origin/username`, never a value. This is what a tool result and the
    /// audit log are allowed to say.
    public var description: String { "\(origin)/\(username)" }

    /// The canonical origin of a **page** URL, for a caller comparing a live tab
    /// to a saved credential. Unlike a reference, a page URL legitimately carries
    /// a path and a query; only the origin is kept.
    public static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        guard url.user == nil, url.password == nil else { return nil }

        let renderedHost = host.contains(":") ? "[\(host)]" : host
        let defaultPort = scheme == "https" ? 443 : 80
        if let port = url.port, port != defaultPort {
            return "\(scheme)://\(renderedHost):\(port)"
        }
        return "\(scheme)://\(renderedHost)"
    }

    private static func isValidComponent(_ value: String) -> Bool {
        !value.isEmpty
            && !value.contains(Self.accountSeparator)
            && !value.unicodeScalars.contains { $0.value < 0x20 }
    }

    private static func canonicalOrigin(_ raw: String) -> String? {
        guard let url = URL(string: raw) else { return nil }
        return canonicalOrigin(url)
    }

    private static func canonicalOrigin(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        guard url.user == nil, url.password == nil else { return nil }
        guard url.query == nil, url.fragment == nil else { return nil }
        guard url.path.isEmpty || url.path == "/" else { return nil }

        let renderedHost = host.contains(":") ? "[\(host)]" : host
        let defaultPort = scheme == "https" ? 443 : 80
        if let port = url.port, port != defaultPort {
            return "\(scheme)://\(renderedHost):\(port)"
        }
        return "\(scheme)://\(renderedHost)"
    }
}

/// A stored credential without its value.
public struct SecretMetadata: Equatable, Sendable {
    public let ref: SecretRef
    public let updatedAt: Date

    public init(ref: SecretRef, updatedAt: Date) {
        self.ref = ref
        self.updatedAt = updatedAt
    }
}

public enum SecretStoreError: Error, Equatable, Sendable {
    case keychain(OSStatus)

    public var message: String {
        switch self {
        case .keychain(let status):
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return "Keychain error: \(detail)"
        }
    }
}

/// Ciphertext-at-rest storage for credentials a person has saved.
///
/// The value is deliberately readable by the process that fills a form, and by
/// nothing else on the agent surface: `secret(for:)` is the only plaintext
/// door, and callers must not return its result. A tool that needs a credential
/// resolves it here, types it through the native input path, and reports only
/// `SecretRef.description`.
public protocol SecretStore: Sendable {
    func set(_ secret: String, for ref: SecretRef) throws
    func secret(for ref: SecretRef) throws -> String?
    func delete(_ ref: SecretRef) throws
    func list(profileID: String) throws -> [SecretMetadata]
}

public enum SecretLookupError: Error, Equatable, Sendable {
    /// No saved credential for the origin, or none for the requested username.
    case noMatch
    /// More than one credential matches and the caller did not name a username.
    case ambiguous
}

public extension SecretStore {
    /// Resolve one saved credential for an origin.
    ///
    /// The origin must come from the live tab, not from the caller, so an agent
    /// cannot claim a credential belongs to a page it is not on. A username is
    /// optional only when it is unambiguous; two matches are refused rather than
    /// guessed at.
    func match(profileID: String, origin: String, username: String? = nil) throws -> SecretRef {
        let candidates = try list(profileID: profileID)
            .map(\.ref)
            .filter { $0.origin == origin && (username == nil || $0.username == username) }
        if candidates.isEmpty { throw SecretLookupError.noMatch }
        if candidates.count > 1 { throw SecretLookupError.ambiguous }
        return candidates[0]
    }
}

/// The Keychain is the root of trust: one generic-password item per
/// `(profile, origin, username)`, `WhenUnlockedThisDeviceOnly`, optionally
/// gated on person presence so a background process cannot read it.
public final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    /// Service names are per profile so listing one profile never scans another's.
    public static let servicePrefix = "com.crabscape.agent-secrets.v1."

    private let requireUserPresence: Bool

    public init(requireUserPresence: Bool = true) {
        self.requireUserPresence = requireUserPresence
    }

    private func service(for profileID: String) -> String {
        Self.servicePrefix + profileID
    }

    private func account(for ref: SecretRef) -> String {
        "\(ref.origin)\(SecretRef.accountSeparator)\(ref.username)"
    }

    private func baseQuery(_ ref: SecretRef) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(for: ref.profileID),
            kSecAttrAccount as String: account(for: ref),
        ]
    }

    public func set(_ secret: String, for ref: SecretRef) throws {
        let data = Data(secret.utf8)
        let query = baseQuery(ref)
        let update: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw SecretStoreError.keychain(updateStatus)
        }

        var add = query
        add[kSecValueData as String] = data
        if requireUserPresence,
           let control = SecAccessControlCreateWithFlags(
               nil,
               kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
               .userPresence,
               nil
           ) {
            add[kSecAttrAccessControl as String] = control
        } else {
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }

        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SecretStoreError.keychain(addStatus)
        }
    }

    public func secret(for ref: SecretRef) throws -> String? {
        var query = baseQuery(ref)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw SecretStoreError.keychain(status) }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw SecretStoreError.keychain(errSecDecode)
        }
        return value
    }

    public func delete(_ ref: SecretRef) throws {
        let status = SecItemDelete(baseQuery(ref) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError.keychain(status)
        }
    }

    public func list(profileID: String) throws -> [SecretMetadata] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(for: profileID),
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw SecretStoreError.keychain(status) }
        guard let rows = result as? [[String: Any]] else { return [] }

        return rows.compactMap { row -> SecretMetadata? in
            guard let account = row[kSecAttrAccount as String] as? String,
                  let separator = account.firstIndex(of: "\u{1F}")
            else { return nil }
            let origin = String(account[..<separator])
            let username = String(account[account.index(after: separator)...])
            guard let ref = SecretRef(profileID: profileID, origin: origin, username: username) else {
                return nil
            }
            let updatedAt = row[kSecAttrModificationDate as String] as? Date ?? .distantPast
            return SecretMetadata(ref: ref, updatedAt: updatedAt)
        }
        .sorted { ($0.ref.origin, $0.ref.username) < ($1.ref.origin, $1.ref.username) }
    }
}

/// Test double. Never persisted and never a production fallback.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private struct Row {
        var secret: String
        var updatedAt: Date
    }

    private let lock = NSLock()
    private var rows: [SecretRef: Row] = [:]
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    public func set(_ secret: String, for ref: SecretRef) throws {
        lock.lock()
        defer { lock.unlock() }
        rows[ref] = Row(secret: secret, updatedAt: now())
    }

    public func secret(for ref: SecretRef) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return rows[ref]?.secret
    }

    public func delete(_ ref: SecretRef) throws {
        lock.lock()
        defer { lock.unlock() }
        rows.removeValue(forKey: ref)
    }

    public func list(profileID: String) throws -> [SecretMetadata] {
        lock.lock()
        defer { lock.unlock() }
        return rows
            .filter { $0.key.profileID == profileID }
            .map { SecretMetadata(ref: $0.key, updatedAt: $0.value.updatedAt) }
            .sorted { ($0.ref.origin, $0.ref.username) < ($1.ref.origin, $1.ref.username) }
    }
}
