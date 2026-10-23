import Darwin
import Foundation

/// Which loopback address a listener is actually reachable on.
///
/// This exists because CEF chooses the address family for its DevTools listener and **does not tell
/// us which one it chose**. Both are legitimately "loopback", so `[::1]` and `127.0.0.1` are equally
/// plausible and only one of them is right on any given run.
///
/// That matters more than it sounds. The whole point of the discovery file is to stop a client
/// guessing a port; publishing a *guessed address* merely moves the guess one field to the right, and
/// the failure is the worst kind — the file looks correct, the client follows it, and connects to
/// nothing (or, on a machine with a Chrome on the other family, to something that answers).
///
/// So the address is measured at publish time rather than assumed. See the live observation that
/// prompted this: the same build was reachable on `127.0.0.1` while an earlier run had bound IPv6, so
/// neither spelling could be hard-coded.
public enum LoopbackAddress: String, Sendable, Equatable, CaseIterable {
    /// Spelled the way it appears in a URL: IPv6 needs brackets there.
    case ipv6 = "[::1]"
    case ipv4 = "127.0.0.1"

    /// Spelled the way `getaddrinfo` wants it: no brackets.
    ///
    /// The two spellings differ, and passing the URL form to `getaddrinfo` fails to resolve — which
    /// would make every probe report "unreachable" and quietly publish the wrong address anyway.
    public var connectHost: String {
        switch self {
        case .ipv6: "::1"
        case .ipv4: "127.0.0.1"
        }
    }
}

public enum LoopbackProbe {

    /// The family that answers on `port`, or `nil` if neither does.
    ///
    /// IPv6 is tried first only because that was CEF's observed behaviour in earlier runs; it is not
    /// a preference, since the answer is whichever one actually accepts. `connect` is injectable so
    /// the *decision* can be tested without a network, which is the part with the logic in it.
    public static func reachableAddress(
        port: Int,
        connect: (String, Int) -> Bool = { host, port in
            LoopbackProbe.canConnect(host: host, port: port)
        }
    ) -> LoopbackAddress? {
        guard (1...65535).contains(port) else { return nil }
        for candidate in LoopbackAddress.allCases where connect(candidate.connectHost, port) {
            return candidate
        }
        return nil
    }

    /// A single non-blocking connect with a short deadline.
    ///
    /// Bounded on purpose: this runs on the launch path, and a firewall or a half-open socket must
    /// not be able to hold the app up. 250ms is far longer than a loopback connect ever needs and far
    /// shorter than anyone would notice.
    public static func canConnect(host: String, port: Int, timeoutMilliseconds: Int32 = 250) -> Bool {
        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: 0,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var resolved: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &resolved) == 0, let info = resolved else {
            return false
        }
        defer { freeaddrinfo(resolved) }

        let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        if Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&descriptor, 1, timeoutMilliseconds) > 0 else { return false }

        // A writable socket is not the same as a connected one: the pending connect may have failed.
        // Without this check a closed port would read as reachable, which is precisely the wrong
        // answer to publish.
        var socketError: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0 else { return false }
        return socketError == 0
    }
}
