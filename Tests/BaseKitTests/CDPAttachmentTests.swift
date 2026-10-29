import Darwin
import Foundation
import XCTest

@testable import BaseKit

/// The honest CDP fallback: four distinguishable states, no false "none attached", and a measured
/// TCP-table count rather than a guess.
final class CDPAttachmentTests: XCTestCase {

    private func snapshot(
        enabled: Bool = true,
        attached: Int?,
        detection: CDPAttachmentSnapshot.Detection = .available
    ) -> CDPAttachmentSnapshot {
        CDPAttachmentSnapshot(
            enabled: enabled,
            address: "127.0.0.1",
            port: 9222,
            attachedClients: attached,
            detection: detection
        )
    }

    func testOffHasNoWarning() {
        let off = snapshot(enabled: false, attached: 0)
        XCTAssertEqual(off.fallbackState(mcpSessionCount: 0), .off)
        XCTAssertNil(off.warning(mcpSessionCount: 0))
        XCTAssertEqual(off.unmediatedDevtools.enabled, false)
        XCTAssertEqual(off.unmediatedDevtools.audited, true)
    }

    func testOnWithNoClientAndNoMCPIsTheStaticWarning() {
        let on = snapshot(attached: 0)
        XCTAssertEqual(on.fallbackState(mcpSessionCount: 0), .onNoClient)
        let warning = on.warning(mcpSessionCount: 0)
        XCTAssertTrue(warning?.contains("DevTools access is on") == true)
        XCTAssertTrue(warning?.contains("not shown here and are not audited") == true)
        XCTAssertEqual(on.unmediatedDevtools.audited, false)
    }

    func testAnAttachedClientIsNamedAsDrivingTheBrowser() {
        let on = snapshot(attached: 1)
        XCTAssertEqual(on.fallbackState(mcpSessionCount: 0), .onClient)
        XCTAssertTrue(on.warning(mcpSessionCount: 0)?.contains("is driving this browser") == true)
    }

    func testAnMCPClientDoesNotSuppressTheAdditionalCDPClient() {
        let on = snapshot(attached: 2)
        XCTAssertEqual(on.fallbackState(mcpSessionCount: 1), .onClientWithMCP)
        XCTAssertTrue(on.warning(mcpSessionCount: 1)?.contains("additional DevTools client") == true)
    }

    /// A table that cannot be read is `unavailable`; it must never render as "none attached".
    func testUnavailableDetectionNeverClaimsZero() {
        let unknown = snapshot(attached: nil, detection: .unavailable)
        XCTAssertEqual(unknown.fallbackState(mcpSessionCount: 0), .detectionUnavailable)
        let warning = unknown.warning(mcpSessionCount: 0)
        XCTAssertTrue(warning?.contains("DevTools access is on") == true)
        XCTAssertFalse(warning?.contains("none") == true)
        XCTAssertNil(unknown.attachedClients)
        XCTAssertEqual(unknown.unmediatedDevtools.detection, "unavailable")
    }

    func testTheAgentObjectCarriesTheFourFacts() throws {
        let on = snapshot(attached: 3)
        let object = on.unmediatedDevtools
        XCTAssertTrue(object.enabled)
        XCTAssertEqual(object.attachedClients, 3)
        XCTAssertEqual(object.detection, "available")
        XCTAssertFalse(object.audited, "CDP actions are never audited by this surface")

        let data = try JSONEncoder().encode(object)
        let json = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        XCTAssertEqual(json["enabled"] as? Bool, true)
        XCTAssertEqual(json["attached_clients"] as? Int, 3)
        XCTAssertEqual(json["detection"] as? String, "available")
        XCTAssertEqual(json["audited"] as? Bool, false)
    }

    /// The real measurement: an established loopback connection to a port is counted. The app's own
    /// in-process capture opens no TCP connection, so this is exactly the external-client signal.
    func testAnEstablishedLoopbackConnectionIsCounted() throws {
        let listener = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listener, 0)
        defer { Darwin.close(listener) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.bind(listener, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(Darwin.listen(listener, 8), 0)

        var boundAddress = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                getsockname(listener, generic, &length)
            }
        }
        let port = UInt16(bigEndian: boundAddress.sin_port)

        let client = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(client, 0)
        defer { Darwin.close(client) }
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        target.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.connect(client, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(connected, 0)

        let measured = CDPAttachmentSnapshot.measure(
            enabled: true, address: "127.0.0.1", port: Int(port)
        )
        XCTAssertEqual(measured.detection, .available)
        XCTAssertGreaterThanOrEqual(measured.attachedClients ?? 0, 1)
    }
}
