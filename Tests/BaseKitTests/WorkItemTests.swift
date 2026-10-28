import Foundation
import XCTest
@testable import BaseKit
import EngineBridge

final class WorkItemTests: XCTestCase {
    func testClaimVersionSurvivesReviewsAndInvalidatesAnIdenticalResubmission() throws {
        var work = WorkItem(authorSessionID: "agent", title: "Claim")
        try work.submit(title: "Claim", summary: "Same text", tabIDs: [])
        let submitted = work
        try work.review(.requestChanges, comment: "Recheck")
        XCTAssertTrue(work.hasSameClaim(as: submitted))
        try work.submit(title: "Claim", summary: "Same text", tabIDs: [])
        XCTAssertFalse(work.hasSameClaim(as: submitted))
        XCTAssertGreaterThan(work.claimRevision, submitted.claimRevision)
    }

    func testLegacyClaimWithoutSubmissionVersionRetainsEvidenceAcrossReview() throws {
        var work = WorkItem(authorSessionID: "agent", title: "Legacy claim")
        try work.submit(title: "Legacy claim", summary: "Original", tabIDs: [])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(work)) as? [String: Any])
        json.removeValue(forKey: "submittedRevision")
        var legacy = try JSONDecoder().decode(WorkItem.self, from: JSONSerialization.data(withJSONObject: json))
        let before = legacy
        try legacy.review(.approve)
        XCTAssertTrue(legacy.hasSameClaim(as: before))
        XCTAssertEqual(try JSONDecoder().decode(WorkItem.self, from: JSONEncoder().encode(legacy)), legacy)
    }
    func testSubmittedWorkSurvivesSaveLoadWithItsReviewAndStableTabIDs() throws {
        var workspace = Workspace.bootstrap(defaultProfileID: .mint())
        let tab = try XCTUnwrap(workspace.allItems.first?.id)
        let item = try workspace.submitWork(sessionID: "agent-a", title: "Draft is ready",
                                            summary: "Updated the name.\nPlease review.", tabIDs: [tab])
        let reviewed = try workspace.reviewWork(id: item.id, decision: .approve,
                                                comment: "Looks right", expectedRevision: item.revision)
        let url = try temporaryURL()
        let store = WorkspaceStore(url: url)
        try store.save(workspace)
        let loaded = try store.load()
        XCTAssertEqual(loaded.workItems, [reviewed])
        XCTAssertEqual(loaded.workItems.first?.tabIDs, [tab])
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(document["schemaVersion"] as? Int, WorkspaceSchema.current)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(item), as: UTF8.self).contains("profileID"))
    }

    func testAnotherSessionCannotReadOrReplaceSubmittedWork() throws {
        var workspace = Workspace()
        let item = try workspace.submitWork(sessionID: "agent-a", title: "Result", summary: "Original")
        XCTAssertTrue(workspace.work(for: "agent-b").isEmpty)
        XCTAssertEqual(workspace.work(for: "agent-a"), [item])
        XCTAssertThrowsError(try workspace.submitWork(sessionID: "agent-b", id: item.id,
                                                     title: "Replacement", summary: "Forged")) {
            XCTAssertEqual($0 as? WorkItemError, .foreignSession)
        }
        XCTAssertEqual(workspace.workItems, [item])
    }

    func testAgentCannotReplaceWorkWhilePersonIsReviewingIt() throws {
        var workspace = Workspace()
        let item = try workspace.submitWork(sessionID: "agent-a", title: "Result", summary: "Original")
        XCTAssertThrowsError(try workspace.submitWork(sessionID: "agent-a", id: item.id,
                                                     title: "Changed", summary: "Different payload")) {
            XCTAssertEqual($0 as? WorkItemError, .reviewLocked)
        }
        XCTAssertEqual(workspace.workItems, [item])
    }

    func testRequestedChangesAllowOneNewSubmissionAndInvalidateOldReview() throws {
        var workspace = Workspace()
        let first = try workspace.submitWork(sessionID: "agent-a", title: "Draft", summary: "First")
        let feedback = try workspace.reviewWork(id: first.id, decision: .requestChanges, comment: "Fix the date")
        XCTAssertEqual(feedback.state, .changesRequested)
        XCTAssertEqual(feedback.reviewComment, "Fix the date")
        let second = try workspace.submitWork(sessionID: "agent-a", id: first.id,
                                              title: "Revised draft", summary: "Second")
        XCTAssertEqual(second.state, .readyForReview)
        XCTAssertNil(second.reviewComment)
        XCTAssertGreaterThan(second.revision, first.revision)
        XCTAssertThrowsError(try workspace.reviewWork(id: first.id, decision: .approve,
                                                     expectedRevision: first.revision)) {
            XCTAssertEqual($0 as? WorkItemError, .staleRevision)
        }
        XCTAssertEqual(workspace.workItems.first?.state, .readyForReview)
    }

    func testApprovalAndCompletionCannotBeOverwrittenByAgent() throws {
        var workspace = Workspace()
        let item = try workspace.submitWork(sessionID: "agent-a", title: "Draft", summary: "First")
        _ = try workspace.reviewWork(id: item.id, decision: .approve)
        XCTAssertThrowsError(try workspace.submitWork(sessionID: "agent-a", id: item.id,
                                                     title: "Changed", summary: "After approval"))
        let completed = try workspace.reviewWork(id: item.id, decision: .markDone)
        XCTAssertEqual(completed.state, .done)
        XCTAssertThrowsError(try workspace.reviewWork(id: item.id, decision: .requestChanges))
    }

    func testWorkCannotBeMarkedDoneBeforePersonApproves() throws {
        var workspace = Workspace()
        let item = try workspace.submitWork(sessionID: "agent-a", title: "Draft", summary: "First")
        XCTAssertThrowsError(try workspace.reviewWork(id: item.id, decision: .markDone)) {
            XCTAssertEqual($0 as? WorkItemError, .notReady)
        }
        XCTAssertEqual(workspace.workItems, [item])
    }

    func testPrivateResultNeverReachesWorkspaceJSONEvenAfterTabIsClosed() throws {
        let profile = Profile(name: "Private", isIncognito: true)
        let tab = SidebarItem(content: .tab(TabContent(url: URL(string: "https://private.example/"))))
        let space = Space(title: "Private", profileID: profile.id, unpinned: [tab])
        var workspace = Workspace(profiles: [profile], windows: [Window(spaces: [space])])
        let privateWork = try workspace.submitWork(sessionID: "agent-a", title: "Secret title",
                                                   summary: "Private page contents", tabIDs: [tab.id])
        XCTAssertTrue(privateWork.isPrivate)
        workspace.windows = []
        workspace.profiles = []
        let encoded = try JSONEncoder().encode(workspace)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("Private page contents"))
        XCTAssertTrue(try JSONDecoder().decode(Workspace.self, from: encoded).workItems.isEmpty)
    }

    func testAgentIncognitoProfileCanProduceDurableReview() throws {
        let profile = Profile(name: "Agent", isIncognito: true, isAgentProfile: true)
        let tab = SidebarItem(content: .tab(TabContent(url: URL(string: "https://public.example/"))))
        let space = Space(title: "Agent", profileID: profile.id, unpinned: [tab])
        var workspace = Workspace(profiles: [profile], windows: [Window(spaces: [space])])
        let item = try workspace.submitWork(sessionID: "agent-a", title: "Findings",
                                            summary: "A result to keep", tabIDs: [tab.id])
        XCTAssertFalse(item.isPrivate)
        XCTAssertEqual(try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(workspace)).workItems, [item])
    }

    func testWorkBoundsUTF8PayloadAndDeduplicatesReferences() throws {
        var workspace = Workspace()
        XCTAssertThrowsError(try workspace.submitWork(sessionID: "agent", title: " \n ", summary: ""))
        XCTAssertThrowsError(try workspace.submitWork(sessionID: "agent", title: String(repeating: "a", count: 201), summary: ""))
        XCTAssertThrowsError(try workspace.submitWork(sessionID: "agent", title: "Result", summary: String(repeating: "😀", count: 8_193)))
        XCTAssertTrue(workspace.workItems.isEmpty)
        let tab = SidebarItemID.mint()
        let item = try workspace.submitWork(sessionID: "agent", title: " Result ",
                                            summary: "  whitespace stays\n", tabIDs: [tab, tab])
        XCTAssertEqual(item.title, "Result")
        XCTAssertEqual(item.summary, "  whitespace stays\n")
        XCTAssertEqual(item.tabIDs, [tab])
    }

    func testV4WorkspaceMigratesWithoutMovingBrowserState() throws {
        let original = Workspace.bootstrap(defaultProfileID: .mint())
        let encoded = try JSONEncoder().encode(StoreEnvelope(schemaVersion: 4, document: original))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var document = try XCTUnwrap(object["document"] as? [String: Any])
        document.removeValue(forKey: "workItems")
        object["document"] = document
        let url = try temporaryURL()
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        let loaded = try WorkspaceStore(url: url).load()
        XCTAssertEqual(loaded, original)
        XCTAssertTrue(loaded.workItems.isEmpty)
    }

    func testExplicitlyPrivateResultStaysPrivateWhenAgentRevisesIt() throws {
        var workspace = Workspace()
        let first = try workspace.submitWork(sessionID: "agent", title: "Draft", summary: "Secret", isPrivate: true)
        _ = try workspace.reviewWork(id: first.id, decision: .requestChanges)
        let second = try workspace.submitWork(sessionID: "agent", id: first.id, title: "Draft", summary: "Still secret")
        XCTAssertTrue(second.isPrivate)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(workspace), as: UTF8.self).contains("Still secret"))
    }

    func testPersonCanDeleteDiscardedResultButNotUnreviewedWork() throws {
        var workspace = Workspace()
        let item = try workspace.submitWork(sessionID: "agent", title: "Draft", summary: "Result")
        XCTAssertThrowsError(try workspace.removeWork(id: item.id))
        _ = try workspace.reviewWork(id: item.id, decision: .discard)
        try workspace.removeWork(id: item.id)
        XCTAssertTrue(workspace.workItems.isEmpty)
    }

    private func temporaryURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("work-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("workspace.json")
    }
}
