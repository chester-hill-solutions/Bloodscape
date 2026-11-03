import Darwin
import Foundation
import XCTest

@testable import CrabCLIKit

/// The refusal branch: a closed handshake means "the browser said no", and the CLI's only job is to
/// name it and exit non-zero. It must never become the abort in the field crash reports
/// (`FIELD-NOTES-14.md` §3).
final class ConnectionRefusalTests: XCTestCase {

    /// The capacity text belongs to `AgentStatus.capacityRefusalMessage`, which names the holders and
    /// the reclaim advice. The branch must pass it through untouched rather than paraphrase it.
    func testASlotFullRefusalCarriesTheCapacityMessageAndANonZeroExit() {
        let capacityMessage = """
            the browser already serves 4 agents (capacity 4), and the reserved one-shot slot is taken:
              crab repl, pid 42, connected 09:00 (2h ago)
              Close one, attach with `--read-only`, or reclaim with `crab doctor --reclaim --all`.
            """
        let report = ConnectionRefusal.report(
            readOnly: false,
            atWriterCapacity: true,
            capacityMessage: capacityMessage,
            socketPath: "/tmp/crab.sock"
        )
        XCTAssertEqual(report.message, capacityMessage)
        XCTAssertEqual(report.exitCode, 2)
    }

    /// A full writer socket is a refusal with a reason, not the generic "may be shutting down" text:
    /// the person can act on the former and not on the latter.
    func testAFullWriterSlotIsNotReportedAsAGenericFailure() {
        let report = ConnectionRefusal.report(
            readOnly: false,
            atWriterCapacity: true,
            capacityMessage: "the browser already serves 4 agents (capacity 4):",
            socketPath: "/tmp/crab.sock"
        )
        XCTAssertTrue(report.message.contains("already serves 4 agents"), report.message)
        XCTAssertFalse(report.message.contains("may be shutting down"), report.message)
    }

    /// An unreadable status record is not evidence of capacity. Claiming "0 of 0 observers" would be
    /// worse than the generic retry text, so no capacity is claimed without a published one.
    func testAnUnreadableStatusNeverClaimsACapacity() {
        let report = ConnectionRefusal.report(
            readOnly: false,
            socketPath: "/tmp/crab.sock"
        )
        XCTAssertFalse(report.message.contains("already serves"), report.message)
        XCTAssertFalse(report.message.contains("capacity 0"), report.message)
        XCTAssertTrue(report.message.contains("/tmp/crab.sock"), report.message)
        XCTAssertEqual(report.exitCode, 2)

        let readOnly = ConnectionRefusal.report(
            readOnly: true,
            readOnlyClients: 0,
            readOnlyCapacity: 0,
            socketPath: "/tmp/crab-ro.sock"
        )
        XCTAssertFalse(readOnly.message.contains("already serves"), readOnly.message)
        XCTAssertTrue(readOnly.message.contains("read-only"), readOnly.message)
    }

    /// The observer socket has its own capacity, and its refusal must not send a person to reclaim a
    /// writer session.
    func testTheReadOnlyRefusalNamesTheObserversAndNotTheWriters() {
        let report = ConnectionRefusal.report(
            readOnly: true,
            readOnlyClients: 4,
            readOnlyCapacity: 4,
            atWriterCapacity: true,
            capacityMessage: "the browser already serves 4 agents (capacity 4):",
            socketPath: "/tmp/crab-ro.sock"
        )
        XCTAssertTrue(report.message.contains("4 observers"), report.message)
        XCTAssertTrue(report.message.contains("writer sessions are unaffected"), report.message)
        XCTAssertFalse(report.message.contains("already serves 4 agents"), report.message)
        XCTAssertEqual(report.exitCode, 2)
    }

    /// The refusal path end to end, minus the process: the message the branch would print is written
    /// through the non-raising writer to a dead descriptor, and the exit code it would use survives.
    func testARefusalCanBeReportedOnADeadDescriptor() {
        let report = ConnectionRefusal.report(
            readOnly: false,
            atWriterCapacity: true,
            capacityMessage: "the browser already serves 4 agents (capacity 4):",
            socketPath: "/tmp/crab.sock"
        )

        let dead = open("/dev/null", O_WRONLY)
        XCTAssertGreaterThanOrEqual(dead, 0)
        Darwin.close(dead)

        XCTAssertFalse(CLIStderr.write("crab: " + report.message + "\n", fd: dead))
        XCTAssertEqual(report.exitCode, 2)
    }
}
