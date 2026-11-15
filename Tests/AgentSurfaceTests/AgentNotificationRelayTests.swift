import BaseKit
import Foundation
import XCTest
import Darwin

@testable import AgentSurface

private struct MockReply: Sendable {
    var status: Int
    var body: Data = Data()
    var headers: [String: String] = ["Content-Type": "application/json"]
}

private struct RecordedNotificationRequest: Sendable {
    let url: URL?
    let method: String?
    let authorization: String?
    let body: Data?

    init(_ request: URLRequest) {
        url = request.url
        method = request.httpMethod
        authorization = request.value(forHTTPHeaderField: "Authorization")
        if let body = request.httpBody {
            self.body = body
        } else if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
            self.body = data.isEmpty ? nil : data
        } else {
            body = nil
        }
    }
}

private final class NotificationRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [RecordedNotificationRequest] = []
    func append(_ request: URLRequest) { lock.lock(); storage.append(RecordedNotificationRequest(request)); lock.unlock() }
    var requests: [RecordedNotificationRequest] { lock.lock(); defer { lock.unlock() }; return storage }
}

private final class NotificationSessionState: @unchecked Sendable {
    private let lock = NSLock()
    private var open = true
    var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return open }
    func close() { lock.lock(); open = false; lock.unlock() }
}

private final class NotificationURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var responder: (@Sendable (URLRequest) -> MockReply)?

    static func setResponder(_ value: (@Sendable (URLRequest) -> MockReply)?) {
        lock.lock(); responder = value; lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.scheme == "https" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock(); let reply = Self.responder?(request); Self.lock.unlock()
        guard let reply, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        if (300..<400).contains(reply.status), let location = reply.headers["Location"],
           let redirectedURL = URL(string: location, relativeTo: url) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: redirectedURL), redirectResponse: response)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class NoNotificationRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class AgentNotificationRelayTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agent-notice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        NotificationURLProtocol.setResponder(nil)
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NotificationURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: NoNotificationRedirects(), delegateQueue: nil)
    }

    private let publisherToken = "pub_" + String(repeating: "a", count: 43)

    private func writePrivate(_ name: String, data: Data) throws -> URL {
        let url = directory.appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: data))
        XCTAssertEqual(chmod(url.path, 0o600), 0)
        return url
    }

    private func configuration(bindings: [[String: String]], name: String = "relay.json") throws -> URL {
        try writePrivate(name, data: try JSONSerialization.data(withJSONObject: ["version": 1, "bindings": bindings]))
    }

    private func binding(bindingID: String = "nb_a", sessionID: String = "as_session-a", relay: String = "https://relay.example.test/",
                         inbox: String = "inb_inbox-a", tokenFile: String? = nil) throws -> [String: String] {
        let token: String
        if let tokenFile { token = tokenFile }
        else { token = try writePrivate("publisher.token", data: Data(publisherToken.utf8)).path }
        return ["binding_id": bindingID, "session_id": sessionID, "relay_url": relay, "inbox_id": inbox, "token_file": token]
    }

    private func relay(_ config: URL, state: NotificationSessionState? = nil, retryDelay: @escaping @Sendable (Int) -> TimeInterval = { _ in 0 }) -> AgentNotificationRelay {
        AgentNotificationRelay(configurationURL: config, isSessionOpen: { id in
            guard let state else { return id == "as_session-a" }
            return id == "as_session-a" && state.isOpen
        }, session: makeSession(), retryDelay: retryDelay)
    }

    private func personTurn(sessionID: String = "as_session-a", id: String = "turn-1") -> AgentInboxNotice {
        .personTurnCreated(AgentPersonTurnNotice(turnID: id, conversationID: "conversation-2",
                                                 tabID: SidebarItemID(rawValue: "si_tab-3"), sessionID: sessionID,
                                                 occurredAt: Date(timeIntervalSince1970: 1_700_000_000)))
    }

    private func waitForRequests(_ count: Int, log: NotificationRequestLog, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if log.requests.count >= count { return }
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTFail("Expected at least \(count) requests, saw \(log.requests.count)", file: file, line: line)
    }

    func testExactSessionBindingSendsOnlyIdentifierFieldsAfterStatusCheck() throws {
        let token = try writePrivate("publisher.token", data: Data(publisherToken.utf8))
        let config = try configuration(bindings: [
            try binding(bindingID: "nb_a", sessionID: "as_session-a", inbox: "inb_inbox-a", tokenFile: token.path),
            try binding(bindingID: "nb_b", sessionID: "ms_session-b", inbox: "inb_inbox-b", tokenFile: token.path),
        ])
        let log = NotificationRequestLog()
        NotificationURLProtocol.setResponder { request in
            log.append(request)
            if request.url?.path == "/publisher/status" {
                return MockReply(status: 200, body: Data(#"{"inbox_id":"inb_inbox-a","delivery_enabled":true}"#.utf8))
            }
            return MockReply(status: 202, body: Data(#"{"accepted":true}"#.utf8))
        }
        let publisher = relay(config)
        publisher.receive(personTurn())
        publisher.receive(personTurn(sessionID: "as_unknown"))
        waitForRequests(2, log: log)
        let requests = log.requests
        XCTAssertEqual(requests.map { $0.url?.path }, ["/publisher/status", "/ingest"])
        XCTAssertEqual(requests[0].method, "GET")
        XCTAssertEqual(requests[1].method, "POST")
        XCTAssertEqual(requests[0].authorization, "Bearer \(publisherToken)")
        let body = try XCTUnwrap(requests[1].body)
        let event = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(event["eventId"] as? String, "evt_turn-1")
        XCTAssertEqual(event["name"] as? String, "person_turn.created")
        XCTAssertEqual(event["cursor"] as? NSNull, NSNull())
        let data = try XCTUnwrap(event["data"] as? [String: String])
        XCTAssertEqual(data, ["turn_id": "turn-1", "conversation_id": "conversation-2", "tab_id": "si_tab-3"])
        XCTAssertEqual(Set(event.keys), ["eventId", "name", "timestamp", "data", "cursor"])
        publisher.stop()
    }

    func testWrongInboxStatusNeverPostsAndRedirectIsNotFollowed() throws {
        let config = try configuration(bindings: [try binding()])
        let log = NotificationRequestLog()
        NotificationURLProtocol.setResponder { request in
            log.append(request)
            return MockReply(status: 200, body: Data(#"{"inbox_id":"inb_other","delivery_enabled":true}"#.utf8))
        }
        let publisher = relay(config)
        publisher.receive(personTurn())
        waitForRequests(1, log: log)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(log.requests.count, 1)
        publisher.stop()

        let redirectedConfig = try configuration(bindings: [try binding()])
        let redirectLog = NotificationRequestLog()
        NotificationURLProtocol.setResponder { request in
            redirectLog.append(request)
            return MockReply(status: 302, headers: ["Location": "https://relay.example.test/ingest"])
        }
        let redirected = relay(redirectedConfig)
        redirected.receive(personTurn(id: "turn-redirect"))
        waitForRequests(1, log: redirectLog)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(redirectLog.requests.count, 1)
        XCTAssertEqual(redirectLog.requests[0].url?.path, "/publisher/status")
        redirected.stop()
    }

    func testHandoffUsesItsExactTargetAndTheSerializedTakenOverKind() throws {
        let config = try configuration(bindings: [try binding()])
        let log = NotificationRequestLog()
        NotificationURLProtocol.setResponder { request in
            log.append(request)
            if request.url?.path == "/publisher/status" {
                return MockReply(status: 200, body: Data(#"{"inbox_id":"inb_inbox-a","delivery_enabled":true}"#.utf8))
            }
            return MockReply(status: 202)
        }
        let publisher = relay(config)
        publisher.receive(.handoffCreated(AgentHandoff(id: "ho_42", targetSessionID: "as_session-a",
                                                       tabID: SidebarItemID(rawValue: "si_tab-9"),
                                                       kind: .takenOver,
                                                       occurredAt: Date(timeIntervalSince1970: 1_700_000_001))))
        waitForRequests(2, log: log)
        let request = try XCTUnwrap(log.requests.last)
        let body = try XCTUnwrap(request.body)
        let event = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(event["eventId"] as? String, "evt_ho_42")
        XCTAssertEqual(event["name"] as? String, "handoff.created")
        XCTAssertEqual(event["data"] as? [String: String], ["handoff_id":"ho_42", "tab_id":"si_tab-9", "kind":"taken_over"])
        XCTAssertEqual(Set(event.keys), ["eventId", "name", "timestamp", "data", "cursor"])
        publisher.stop()
    }

    func testRetriesUseIdenticalBodyAndRecheckBindingBeforePosting() throws {
        let config = try configuration(bindings: [try binding()])
        let log = NotificationRequestLog()
        let postCount = LockedCounter()
        NotificationURLProtocol.setResponder { request in
            log.append(request)
            if request.url?.path == "/publisher/status" {
                return MockReply(status: 200, body: Data(#"{"inbox_id":"inb_inbox-a","delivery_enabled":true}"#.utf8))
            }
            let count = postCount.increment()
            return MockReply(status: count == 1 ? 503 : 202)
        }
        let publisher = relay(config)
        publisher.receive(personTurn(id: "stable-id"))
        waitForRequests(4, log: log)
        let requests = log.requests
        XCTAssertEqual(requests.map { $0.url?.path }, ["/publisher/status", "/ingest", "/publisher/status", "/ingest"])
        XCTAssertEqual(requests[1].body, requests[3].body)
        publisher.stop()

        let token = try writePrivate("replacement.token", data: Data(("pub_" + String(repeating: "b", count: 43)).utf8))
        let changed = try configuration(bindings: [try binding(inbox: "inb_inbox-a", tokenFile: token.path)], name: "changed-relay.json")
        let changedLog = NotificationRequestLog()
        NotificationURLProtocol.setResponder { request in
            changedLog.append(request)
            try? JSONSerialization.data(withJSONObject: ["version":1,"bindings":[["binding_id":"nb_replaced","session_id":"as_session-a","relay_url":"https://relay.example.test/","inbox_id":"inb_replaced","token_file":token.path]]]).write(to: changed)
            return MockReply(status: 200, body: Data(#"{"inbox_id":"inb_inbox-a","delivery_enabled":true}"#.utf8))
        }
        let stale = relay(changed)
        stale.receive(personTurn(id: "must-not-reroute"))
        waitForRequests(1, log: changedLog)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(changedLog.requests.count, 1, "a changed binding drops the captured notice before POST")
        stale.stop()
    }

    func testDelayedRetriesCountTowardTheHundredNoticeMemoryBound() throws {
        let config = try configuration(bindings: [try binding()])
        let log = NotificationRequestLog()
        NotificationURLProtocol.setResponder { request in
            log.append(request)
            return MockReply(status: 503)
        }
        let publisher = relay(config, retryDelay: { _ in 30 })
        for index in 0..<101 { publisher.receive(personTurn(id: "burst-\(index)")) }
        waitForRequests(100, log: log)
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(log.requests.count, 100, "pending, active, and delayed retry notices share the same fixed memory cap")
        publisher.stop()
    }

    func testSessionEndCancelsInFlightRequestAndPrivateFilesRejectSymlinks() throws {
        let realToken = try writePrivate("real.token", data: Data(publisherToken.utf8))
        let config = try configuration(bindings: [try binding(tokenFile: realToken.path)])
        let log = NotificationRequestLog()
        NotificationURLProtocol.setResponder { request in
            log.append(request)
            Thread.sleep(forTimeInterval: 0.5)
            return MockReply(status: 200, body: Data(#"{"inbox_id":"inb_inbox-a","delivery_enabled":true}"#.utf8))
        }
        let state = NotificationSessionState()
        let publisher = relay(config, state: state)
        publisher.receive(personTurn())
        waitForRequests(1, log: log)
        state.close()
        publisher.receive(.sessionEnded(sessionID: "as_session-a"))
        Thread.sleep(forTimeInterval: 0.7)
        XCTAssertEqual(log.requests.count, 1)
        XCTAssertNil(log.requests.first?.body)
        publisher.stop()

        let linkedToken = directory.appendingPathComponent("linked.token")
        try FileManager.default.createSymbolicLink(at: linkedToken, withDestinationURL: realToken)
        let linkedTokenConfig = try configuration(bindings: [try binding(tokenFile: linkedToken.path)])
        let tokenLog = NotificationRequestLog()
        NotificationURLProtocol.setResponder { request in tokenLog.append(request); return MockReply(status: 200) }
        let rejectsLinkedToken = relay(linkedTokenConfig)
        rejectsLinkedToken.receive(personTurn())
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertTrue(tokenLog.requests.isEmpty)
        rejectsLinkedToken.stop()

        let weakToken = try writePrivate("weak.token", data: Data(publisherToken.utf8))
        XCTAssertEqual(chmod(weakToken.path, 0o644), 0)
        let weakTokenConfig = try configuration(bindings: [try binding(tokenFile: weakToken.path)])
        let weakLog = NotificationRequestLog()
        NotificationURLProtocol.setResponder { request in weakLog.append(request); return MockReply(status: 200) }
        let rejectsWeakToken = relay(weakTokenConfig)
        rejectsWeakToken.receive(personTurn())
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertTrue(weakLog.requests.isEmpty)
        rejectsWeakToken.stop()

        let linkedConfig = directory.appendingPathComponent("linked-config.json")
        try FileManager.default.createSymbolicLink(at: linkedConfig, withDestinationURL: config)
        let emptyLog = NotificationRequestLog()
        NotificationURLProtocol.setResponder { request in emptyLog.append(request); return MockReply(status: 200) }
        let rejectsLinkedConfig = relay(linkedConfig)
        rejectsLinkedConfig.receive(personTurn())
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertTrue(emptyLog.requests.isEmpty)
        rejectsLinkedConfig.stop()
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
}
