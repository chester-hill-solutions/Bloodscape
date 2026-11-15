import BaseKit
import Foundation
import Darwin
import CryptoKit

private final class AgentNotificationRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Publishes the deliberately small, identifier-only local notice contract to an explicitly
/// configured hosted notification inbox. Bindings are exact-session capabilities; this class never
/// discovers or guesses a destination from a client name or from another live session.
final class AgentNotificationRelay: NSObject, @unchecked Sendable {
    private struct Configuration: Decodable, Sendable {
        struct Binding: Decodable, Equatable, Sendable {
            let binding_id: String
            let session_id: String
            let relay_url: String
            let inbox_id: String
            let token_file: String
        }
        let version: Int
        let bindings: [Binding]
    }

    private struct Identity: Equatable, Sendable {
        let bindingID: String
        let sessionID: String
        let relayURL: URL
        let inboxID: String
        let tokenFile: String
        let tokenDigest: String
    }

    private struct QueuedNotice: Sendable {
        let identity: Identity
        let body: Data
        let createdAt: Date
        var attempt: Int
    }

    private struct LoadedBinding: Sendable {
        let identity: Identity
        let token: String
    }

    private struct Status: Decodable, Sendable {
        let inbox_id: String
        let delivery_enabled: Bool
    }

    private let configurationURL: URL
    private let isSessionOpen: @Sendable (String) -> Bool
    private let clock: @Sendable () -> Date
    private let retryDelay: @Sendable (Int) -> TimeInterval
    private let stateQueue = DispatchQueue(label: "com.crabbrowser.agent-notification-relay")
    private let urlSession: URLSession
    private var pending: [QueuedNotice] = []
    private var delayed: [UUID: (notice: QueuedNotice, work: DispatchWorkItem)] = [:]
    private var active: (id: UUID, notice: QueuedNotice, task: URLSessionTask)?
    private var stopped = false
    private let maximumPending = 100
    private let noticeLifetime: TimeInterval = 5 * 60
    private let maximumRetries = 8

    init(configurationURL: URL,
         isSessionOpen: @escaping @Sendable (String) -> Bool,
         session: URLSession? = nil,
         clock: @escaping @Sendable () -> Date = Date.init,
         retryDelay: @escaping @Sendable (Int) -> TimeInterval = { attempt in min(30, pow(2, Double(max(0, attempt - 1)))) }) {
        self.configurationURL = configurationURL
        self.isSessionOpen = isSessionOpen
        self.clock = clock
        self.retryDelay = retryDelay
        if let session {
            self.urlSession = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            configuration.urlCredentialStorage = nil
            configuration.timeoutIntervalForRequest = 10
            configuration.timeoutIntervalForResource = 15
            self.urlSession = URLSession(configuration: configuration, delegate: AgentNotificationRedirectDelegate(), delegateQueue: nil)
        }
        super.init()
    }

    func receive(_ notice: AgentInboxNotice) {
        if case let .sessionEnded(sessionID) = notice {
            stateQueue.async { [weak self] in self?.endSession(sessionID) }
            return
        }
        stateQueue.async { [weak self] in
            guard let self, !self.stopped, let source = Self.source(notice), self.isSessionOpen(source.sessionID),
                  let binding = self.loadBinding(sessionID: source.sessionID),
                  self.queueOccupancy < self.maximumPending else { return }
            self.pending.append(QueuedNotice(identity: binding.identity, body: source.body, createdAt: self.clock(), attempt: 0))
            self.startNext()
        }
    }

    func stop() {
        stateQueue.sync {
            guard !stopped else { return }
            stopped = true
            pending.removeAll(keepingCapacity: false)
            delayed.values.forEach { $0.work.cancel() }
            delayed.removeAll(keepingCapacity: false)
            active?.task.cancel()
            active = nil
        }
        urlSession.invalidateAndCancel()
    }

    private func endSession(_ sessionID: String) {
        pending.removeAll { $0.identity.sessionID == sessionID }
        let expiredRetries = delayed.filter { $0.value.notice.identity.sessionID == sessionID }.map(\.key)
        for id in expiredRetries { delayed.removeValue(forKey: id)?.work.cancel() }
        guard let current = active, current.notice.identity.sessionID == sessionID else { return }
        current.task.cancel()
        active = nil
        startNext()
    }

    private func startNext() {
        guard !stopped, active == nil else { return }
        while !pending.isEmpty {
            let next = pending.removeFirst()
            guard clock().timeIntervalSince(next.createdAt) <= noticeLifetime,
                  isSessionOpen(next.identity.sessionID),
                  let binding = loadBinding(sessionID: next.identity.sessionID),
                  binding.identity == next.identity else { continue }
            beginStatus(next, binding: binding)
            return
        }
    }

    private func beginStatus(_ notice: QueuedNotice, binding: LoadedBinding) {
        guard canTransmit(notice) else { finishActiveAndContinue(); return }
        var request = URLRequest(url: binding.identity.relayURL.appendingPathComponent("publisher").appendingPathComponent("status"))
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("Bearer \(binding.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        perform(request, notice: notice) { [weak self] operationID, result in
            guard let self else { return }
            self.stateQueue.async {
                guard self.isCurrent(operationID) else { return }
                guard self.canTransmit(notice) else { self.finishActiveAndContinue(); return }
                switch result {
                case .failure:
                    self.retryOrDrop(notice)
                case let .success((response, _)) where response.statusCode == 408 || response.statusCode == 429 || response.statusCode >= 500:
                    self.retryOrDrop(notice)
                case let .success((response, data)) where response.statusCode == 200:
                    guard let status = try? JSONDecoder().decode(Status.self, from: data),
                          status.inbox_id == notice.identity.inboxID, status.delivery_enabled else {
                        self.finishActiveAndContinue()
                        return
                    }
                    guard let currentBinding = self.loadBinding(sessionID: notice.identity.sessionID),
                          currentBinding.identity == notice.identity,
                          self.isSessionOpen(notice.identity.sessionID) else {
                        self.finishActiveAndContinue()
                        return
                    }
                    self.beginIngest(notice, binding: currentBinding)
                default:
                    self.finishActiveAndContinue()
                }
            }
        }
    }

    private func beginIngest(_ notice: QueuedNotice, binding: LoadedBinding) {
        guard canTransmit(notice) else { finishActiveAndContinue(); return }
        var request = URLRequest(url: binding.identity.relayURL.appendingPathComponent("ingest"))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.httpBody = notice.body
        request.setValue("Bearer \(binding.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        perform(request, notice: notice) { [weak self] operationID, result in
            guard let self else { return }
            self.stateQueue.async {
                guard self.isCurrent(operationID) else { return }
                guard self.canTransmit(notice) else { self.finishActiveAndContinue(); return }
                switch result {
                case let .success((response, _)) where response.statusCode == 202:
                    self.finishActiveAndContinue()
                case let .success((response, _)) where response.statusCode == 408 || response.statusCode == 429 || response.statusCode >= 500:
                    self.retryOrDrop(notice)
                case .failure:
                    self.retryOrDrop(notice)
                default:
                    self.finishActiveAndContinue()
                }
            }
        }
    }

    private func perform(_ request: URLRequest, notice: QueuedNotice,
                         completion: @escaping @Sendable (UUID, Result<(HTTPURLResponse, Data), Error>) -> Void) {
        guard canTransmit(notice) else { finishActiveAndContinue(); return }
        let operationID = UUID()
        let task = urlSession.dataTask(with: request) { data, response, error in
            guard let response = response as? HTTPURLResponse, error == nil else {
                completion(operationID, .failure(error ?? URLError(.badServerResponse)))
                return
            }
            completion(operationID, .success((response, data ?? Data())))
        }
        active = (operationID, notice, task)
        task.resume()
    }

    private func isCurrent(_ operationID: UUID) -> Bool {
        active?.id == operationID
    }

    private func canTransmit(_ notice: QueuedNotice) -> Bool {
        guard !stopped, clock().timeIntervalSince(notice.createdAt) <= noticeLifetime,
              isSessionOpen(notice.identity.sessionID),
              let current = loadBinding(sessionID: notice.identity.sessionID) else { return false }
        return current.identity == notice.identity
    }

    private func retryOrDrop(_ notice: QueuedNotice) {
        guard canTransmit(notice), notice.attempt < maximumRetries else { finishActiveAndContinue(); return }
        active?.task.cancel()
        active = nil
        var retry = notice
        retry.attempt += 1
        let delay = min(30, max(0, retryDelay(retry.attempt)))
        let retryID = UUID()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let retry = self.delayed.removeValue(forKey: retryID)?.notice else { return }
            guard !self.stopped, self.clock().timeIntervalSince(retry.createdAt) <= self.noticeLifetime,
                  self.isSessionOpen(retry.identity.sessionID),
                  let binding = self.loadBinding(sessionID: retry.identity.sessionID), binding.identity == retry.identity else {
                self.startNext()
                return
            }
            self.pending.insert(retry, at: 0)
            self.startNext()
        }
        delayed[retryID] = (retry, work)
        stateQueue.asyncAfter(deadline: .now() + delay, execute: work)
        startNext()
    }

    private var queueOccupancy: Int { pending.count + delayed.count + (active == nil ? 0 : 1) }

    private func finishActiveAndContinue() {
        active = nil
        startNext()
    }

    private func loadBinding(sessionID: String) -> LoadedBinding? {
        guard configurationURL.isFileURL, let data = Self.readPrivateFile(configurationURL), data.count <= 65_536,
              let configuration = try? JSONDecoder().decode(Configuration.self, from: data),
              configuration.version == 1, configuration.bindings.count <= 16,
              Set(configuration.bindings.map(\.session_id)).count == configuration.bindings.count,
              Set(configuration.bindings.map(\.binding_id)).count == configuration.bindings.count,
              let binding = configuration.bindings.first(where: { $0.session_id == sessionID }),
              Self.validBindingID(binding.binding_id), Self.validSessionID(binding.session_id), Self.validInboxID(binding.inbox_id),
              let relayURL = Self.validRelayURL(binding.relay_url),
              binding.token_file.hasPrefix("/"),
              let tokenData = Self.readPrivateFile(URL(fileURLWithPath: binding.token_file)), tokenData.count <= 256,
              let token = String(data: tokenData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              Self.validPublisherToken(token) else { return nil }
        let digest = Data(SHA256.hash(data: Data(token.utf8))).map { String(format: "%02x", $0) }.joined()
        return LoadedBinding(identity: Identity(bindingID: binding.binding_id, sessionID: sessionID, relayURL: relayURL, inboxID: binding.inbox_id,
                                               tokenFile: binding.token_file, tokenDigest: digest), token: token)
    }

    private static func readPrivateFile(_ url: URL) -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_uid == getuid(),
              (info.st_mode & 0o777) == 0o600,
              info.st_size >= 0, info.st_size <= 65_536 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        var data = Data()
        while data.count <= 65_536 {
            let count = min(8_192, 65_537 - data.count)
            let chunk: Data?
            do { chunk = try file.read(upToCount: count) } catch { return nil }
            guard let chunk, !chunk.isEmpty else { return data }
            data.append(chunk)
        }
        return nil
    }

    private static func validBindingID(_ value: String) -> Bool {
        value.hasPrefix("nb_") && (4...131).contains(value.count)
            && value.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-").contains($0) }
    }

    private static func validSessionID(_ value: String) -> Bool {
        (value.hasPrefix("as_") || value.hasPrefix("ms_")) && value.count <= 200
            && value.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-").contains($0) }
    }

    private static func validInboxID(_ value: String) -> Bool {
        value.hasPrefix("inb_") && value.count <= 128
            && value.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-").contains($0) }
    }

    private static func validPublisherToken(_ value: String) -> Bool {
        guard value.hasPrefix("pub_"), value.count == 47 else { return false }
        return value.dropFirst(4).unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-").contains($0) }
    }

    private static func validRelayURL(_ value: String) -> URL? {
        guard let components = URLComponents(string: value), components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.port == nil || components.port == 443,
              components.path.isEmpty || components.path == "/" else { return nil }
        var root = components
        root.path = "/"
        return root.url
    }

    private static func source(_ notice: AgentInboxNotice) -> (sessionID: String, body: Data)? {
        let eventID: String
        let name: String
        let timestamp: Date
        let data: [String: String]
        switch notice {
        case let .personTurnCreated(turn):
            guard validEventID(turn.turnID), validEventID(turn.conversationID), validEventID(turn.tabID.rawValue), validSessionID(turn.sessionID) else { return nil }
            eventID = turn.turnID
            name = "person_turn.created"
            timestamp = turn.occurredAt
            data = ["turn_id": turn.turnID, "conversation_id": turn.conversationID, "tab_id": turn.tabID.rawValue]
            return (turn.sessionID, eventBody(eventID: eventID, name: name, timestamp: timestamp, data: data))
        case let .handoffCreated(handoff):
            guard validEventID(handoff.id), validEventID(handoff.tabID.rawValue), validSessionID(handoff.targetSessionID) else { return nil }
            eventID = handoff.id
            name = "handoff.created"
            timestamp = handoff.occurredAt
            data = ["handoff_id": handoff.id, "tab_id": handoff.tabID.rawValue, "kind": handoff.kind.rawValue]
            return (handoff.targetSessionID, eventBody(eventID: eventID, name: name, timestamp: timestamp, data: data))
        case .sessionEnded:
            return nil
        }
    }

    private static func validEventID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 190 && value.unicodeScalars.allSatisfy {
            CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-").contains($0)
        }
    }

    private static func eventBody(eventID: String, name: String, timestamp: Date, data: [String: String]) -> Data {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let object: [String: Any] = ["eventId": "evt_\(eventID)", "name": name,
                                     "timestamp": formatter.string(from: timestamp), "data": data, "cursor": NSNull()]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed])) ?? Data()
    }
}
