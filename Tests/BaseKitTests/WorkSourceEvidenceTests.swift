import BaseKit
import Foundation
import XCTest

final class WorkSourceEvidenceTests: XCTestCase {
    private let capturedAt = Date(timeIntervalSince1970: 1_700_000_000)

    func testKeptEvidenceRoundTripsWithTheReviewedResult() throws {
        let source = WorkSourceEvidence(url: "https://source.example/page",
                                        quotes: ["Exact sent excerpt 🦀", "A second passage"], capturedAt: capturedAt)
        var workspace = Workspace()
        let item = try workspace.submitWork(sessionID: "agent", title: "Saved reply", summary: "An agent's interpretation",
                                            sourceEvidence: source)
        _ = try workspace.reviewWork(id: item.id, decision: .approve)
        let encoded = try JSONEncoder().encode(StoreEnvelope(schemaVersion: WorkspaceSchema.current, document: workspace))
        let decoded = try JSONDecoder().decode(StoreEnvelope<Workspace>.self, from: encoded)
        XCTAssertEqual(decoded.document.workItems.first?.sourceEvidence, source)
        XCTAssertEqual(decoded.document.workItems.first?.summary, "An agent's interpretation")
        XCTAssertEqual(decoded.document.workItems.first?.state, .approved)
    }

    func testOlderWorkWithoutTheOptionalEvidenceFieldStillDecodes() throws {
        let item = WorkItem(authorSessionID: "agent", title: "An older result", summary: "Existing summary")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        object.removeValue(forKey: "sourceEvidence")
        let decoded = try JSONDecoder().decode(WorkItem.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(decoded, item)
        XCTAssertNil(decoded.sourceEvidence)
    }

    func testRevisionClearsOldEvidenceWhenOmittedAndUsesOnlyReplacementEvidence() throws {
        let firstSource = WorkSourceEvidence(url: "https://old.example/page", quotes: ["OLD EXCERPT"], capturedAt: capturedAt)
        let replacement = WorkSourceEvidence(url: "https://new.example/page", quotes: ["NEW EXCERPT"], capturedAt: capturedAt)
        var workspace = Workspace()
        let first = try workspace.submitWork(sessionID: "agent", title: "Result", summary: "First answer", sourceEvidence: firstSource)
        _ = try workspace.reviewWork(id: first.id, decision: .requestChanges)
        let cleared = try workspace.submitWork(sessionID: "agent", id: first.id, title: "Result", summary: "Revised without sources")
        XCTAssertNil(cleared.sourceEvidence)
        _ = try workspace.reviewWork(id: first.id, decision: .requestChanges)
        let revised = try workspace.submitWork(sessionID: "agent", id: first.id, title: "Result",
                                               summary: "Revised with new evidence", sourceEvidence: replacement)
        XCTAssertEqual(revised.sourceEvidence, replacement)
        let saved = String(decoding: try JSONEncoder().encode(workspace), as: UTF8.self)
        XCTAssertFalse(saved.contains("OLD EXCERPT"))
        XCTAssertTrue(saved.contains("NEW EXCERPT"))
    }

    func testInvalidEvidenceIsRefusedBeforeWorkIsAdded() throws {
        let invalid = [
            WorkSourceEvidence(url: "", quotes: ["Quote"], capturedAt: capturedAt),
            WorkSourceEvidence(url: String(repeating: "u", count: 8_193), quotes: ["Quote"], capturedAt: capturedAt),
            WorkSourceEvidence(url: "https://source.example", quotes: [], capturedAt: capturedAt),
            WorkSourceEvidence(url: "https://source.example", quotes: [" \n "], capturedAt: capturedAt),
            WorkSourceEvidence(url: "https://source.example", quotes: Array(repeating: "Quote", count: 6), capturedAt: capturedAt),
            WorkSourceEvidence(url: "https://source.example", quotes: [String(repeating: "🦀", count: 257)], capturedAt: capturedAt),
            WorkSourceEvidence(url: "https://source.example", quotes: Array(repeating: String(repeating: "x", count: 1_024), count: 5), capturedAt: capturedAt),
        ]
        var workspace = Workspace()
        for source in invalid {
            XCTAssertThrowsError(try workspace.submitWork(sessionID: "agent", title: "Result", summary: "Answer", sourceEvidence: source)) {
                XCTAssertEqual($0 as? WorkItemError, .invalidSourceEvidence)
            }
        }
        XCTAssertTrue(workspace.workItems.isEmpty)
        let boundary = WorkSourceEvidence(url: String(repeating: "u", count: 8_192),
                                           quotes: Array(repeating: String(repeating: "🦀", count: 256), count: 4), capturedAt: capturedAt)
        XCTAssertEqual(try workspace.submitWork(sessionID: "agent", title: "Result", summary: "Answer",
                                                sourceEvidence: boundary).sourceEvidence, boundary)
    }

    func testPrivateEvidenceDoesNotPersistAlongsidePublicResults() throws {
        let source = WorkSourceEvidence(url: "https://private-source.example/secret", quotes: ["PRIVATE EVIDENCE"], capturedAt: capturedAt)
        var workspace = Workspace()
        _ = try workspace.submitWork(sessionID: "agent", title: "Private answer", summary: "Private interpretation",
                                      isPrivate: true, sourceEvidence: source)
        _ = try workspace.submitWork(sessionID: "agent", title: "Public answer", summary: "Public interpretation")
        let encoded = try JSONEncoder().encode(workspace)
        let saved = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(saved.contains("PRIVATE EVIDENCE"))
        XCTAssertFalse(saved.contains("private-source.example"))
        let decoded = try JSONDecoder().decode(Workspace.self, from: encoded)
        XCTAssertEqual(decoded.workItems.count, 1)
        XCTAssertEqual(decoded.workItems.first?.title, "Public answer")
    }
}
