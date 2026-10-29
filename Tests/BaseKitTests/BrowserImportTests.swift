import EngineBridge
import Foundation
import SQLite3
import XCTest

@testable import BaseKit

/// Importing Chrome-family bookmarks and history: the dry run must count duplicates instead of
/// hiding them, and the reader must not depend on the browser being closed.
final class BrowserImportTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-import-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func makeProfile() throws -> BrowserImportProfile {
        let profile = root.appendingPathComponent("Default", isDirectory: true)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)

        let bookmarks = """
            {"roots":{
              "bookmark_bar":{"children":[
                {"type":"url","name":"New bookmark","url":"https://new.example/"},
                {"type":"url","name":"Existing bookmark","url":"https://existing.example/"}
              ]},
              "other":{"children":[
                {"type":"folder","name":"Folder","children":[
                  {"type":"url","name":"Nested","url":"https://nested.example/"}
                ]}
              ]}
            }}
            """
        try Data(bookmarks.utf8).write(to: profile.appendingPathComponent("Bookmarks"))

        let historyURL = profile.appendingPathComponent("History")
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(historyURL.path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        let sql = """
            CREATE TABLE urls (
              url TEXT, title TEXT, visit_count INTEGER,
              last_visit_time INTEGER, hidden INTEGER
            );
            INSERT INTO urls VALUES ('https://new.example/', 'New history', 3, 13344473600000000, 0);
            INSERT INTO urls VALUES ('https://existing.example/', 'Existing history', 1, 13344473601000000, 0);
            """
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)

        let profiles = BrowserImportReader.profiles(roots: [
            .init(name: "Test Chrome", url: root)
        ])
        return try XCTUnwrap(profiles.first)
    }

    func testReaderFindsBookmarksAndHistory() throws {
        let profile = try makeProfile()
        XCTAssertEqual(profile.browserName, "Test Chrome")
        XCTAssertEqual(profile.profileName, "Default")
        XCTAssertEqual(profile.bookmarks.map(\.url.absoluteString).sorted(), [
            "https://existing.example/", "https://nested.example/", "https://new.example/",
        ])
        XCTAssertEqual(profile.history.count, 2)
        XCTAssertTrue(profile.history.allSatisfy { $0.visitedAt.timeIntervalSince1970 > 1_600_000_000 })
    }

    func testPreviewCountsDuplicatesInsteadOfHidingThem() throws {
        let profile = try makeProfile()
        let profileID = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: profileID)
        let existing = SidebarItem(content: .tab(TabContent(url: URL(string: "https://existing.example/")!)))
        workspace.updateSpace(workspace.windows[0].spaces[0].id) { space in
            space.append(existing, to: .topApp)
        }
        var history = HistoryStore(fileURL: root.appendingPathComponent("history.json"))
        history.record(URL(string: "https://existing.example/")!, title: "Existing", profileID: profileID)

        let preview = BrowserImportReader.preview(profile: profile, workspace: workspace, history: history)
        XCTAssertEqual(preview.newBookmarks.map(\.url.absoluteString).sorted(), [
            "https://nested.example/", "https://new.example/",
        ])
        XCTAssertEqual(preview.duplicateBookmarkCount, 1)
        XCTAssertEqual(preview.newHistory.map(\.url.absoluteString), ["https://new.example/"])
        XCTAssertEqual(preview.duplicateHistoryCount, 1)
        XCTAssertTrue(preview.hasChanges)
    }

    func testPreviewIsEmptyWhenEverythingIsAlreadyPresent() throws {
        let profile = try makeProfile()
        let profileID = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: profileID)
        workspace.updateSpace(workspace.windows[0].spaces[0].id) { space in
            for bookmark in profile.bookmarks {
                space.append(SidebarItem(content: .tab(TabContent(url: bookmark.url))), to: .topApp)
            }
        }
        var history = HistoryStore(fileURL: root.appendingPathComponent("history.json"))
        for entry in profile.history {
            history.record(entry.url, title: entry.title, profileID: profileID)
        }
        let preview = BrowserImportReader.preview(profile: profile, workspace: workspace, history: history)
        XCTAssertFalse(preview.hasChanges)
        XCTAssertEqual(preview.newBookmarks.count, 0)
        XCTAssertEqual(preview.newHistory.count, 0)
    }
}
