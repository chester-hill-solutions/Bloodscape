import Darwin
import XCTest

@testable import AgentSurface

/// The discovery file must name an address something is actually listening on.
///
/// The failure this guards is not a crash. It is a file that looks right, that a client follows, and
/// that leads nowhere — or, on a machine where another browser holds the other loopback family, leads
/// to a *different browser*. So the family is measured rather than assumed, and the decision logic is
/// tested directly (with an injected connect) as well as against a real listener.
final class LoopbackProbeTests: XCTestCase {

    // MARK: The decision

    func testPrefersIPv6WhenBothAnswer() {
        let chosen = LoopbackProbe.reachableAddress(port: 9_999) { _, _ in true }
        XCTAssertEqual(chosen, .ipv6)
    }

    func testChoosesIPv4WhenOnlyIPv4Answers() {
        // This is the case that produced the bug: the listener bound IPv4 while the file claimed
        // `[::1]`, so a client following the file connected to nothing.
        let chosen = LoopbackProbe.reachableAddress(port: 9_999) { host, _ in host == "127.0.0.1" }
        XCTAssertEqual(chosen, .ipv4)
    }

    func testChoosesIPv6WhenOnlyIPv6Answers() {
        let chosen = LoopbackProbe.reachableAddress(port: 9_999) { host, _ in host == "::1" }
        XCTAssertEqual(chosen, .ipv6)
    }

    func testReportsNothingWhenNeitherAnswers() {
        XCTAssertNil(LoopbackProbe.reachableAddress(port: 9_999) { _, _ in false },
                     "an address that answers nothing must not be published as if it did")
    }

    /// The probe is given the URL spelling and must convert it: `getaddrinfo` cannot resolve
    /// `[::1]`, so passing it through would make every IPv6 probe fail and publish the wrong address.
    func testProbeIsGivenTheBracketFreeSpelling() {
        nonisolated(unsafe) var asked: [String] = []
        _ = LoopbackProbe.reachableAddress(port: 1234) { host, _ in
            asked.append(host)
            return false
        }
        XCTAssertEqual(asked, ["::1", "127.0.0.1"])
        XCTAssertEqual(LoopbackAddress.ipv6.rawValue, "[::1]")
        XCTAssertEqual(LoopbackAddress.ipv6.connectHost, "::1")
        XCTAssertEqual(LoopbackAddress.ipv4.rawValue, "127.0.0.1")
    }

    func testRefusesAnImpossiblePortWithoutConnecting() {
        nonisolated(unsafe) var attempts = 0
        for port in [0, -1, 70_000] {
            XCTAssertNil(LoopbackProbe.reachableAddress(port: port) { _, _ in
                attempts += 1
                return true
            })
        }
        XCTAssertEqual(attempts, 0, "a port that cannot be listened on must not be probed")
    }

    // MARK: Against a real listener

    /// Proves `canConnect` is not merely returning a plausible value. A real socket is bound on IPv4
    /// loopback, its kernel-assigned port is read back, and the probe must find exactly that.
    func testFindsARealIPv4Listener() throws {
        let (fd, port) = try bindLoopbackIPv4()
        defer { Darwin.close(fd) }

        XCTAssertEqual(LoopbackProbe.reachableAddress(port: port), .ipv4)
        XCTAssertTrue(LoopbackProbe.canConnect(host: "127.0.0.1", port: port))
    }

    /// And a port nothing is listening on must come back negative rather than merely "writable" —
    /// the `SO_ERROR` check exists for exactly this.
    func testReportsAClosedPortAsUnreachable() throws {
        let (fd, port) = try bindLoopbackIPv4()
        // Bound and then closed without listening: the port is free again, so a connect must fail.
        Darwin.close(fd)
        XCTAssertFalse(LoopbackProbe.canConnect(host: "127.0.0.1", port: port))
    }

    func testCanConnectAgainstNothingAtAll() {
        XCTAssertFalse(LoopbackProbe.canConnect(host: "127.0.0.1", port: 1, timeoutMilliseconds: 50))
    }

    // MARK: Helpers

    /// Binds and listens on an ephemeral IPv4 loopback port, returning the fd and the port the kernel
    /// chose — so the test never guesses a port that might be taken.
    ///
    /// The backlog is deliberately generous. A reachability probe opens a *real* connection and never
    /// accepts it, so a backlog of one fills up on the first probe and the second connect is refused —
    /// which looks exactly like the probe being wrong.
    private func bindLoopbackIPv4() throws -> (Int32, Int) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw XCTSkip("could not create a socket") }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0                                   // let the kernel choose
        address.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.bind(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            throw XCTSkip("could not bind a loopback listener")
        }

        var assigned = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &assigned) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                getsockname(fd, generic, &length)
            }
        }
        guard named == 0 else {
            Darwin.close(fd)
            throw XCTSkip("could not read the assigned port")
        }
        return (fd, Int(UInt16(bigEndian: assigned.sin_port)))
    }
}
