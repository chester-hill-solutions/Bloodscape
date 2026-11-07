import XCTest
import EngineBridge

@testable import BaseKit

final class DownloadTests: XCTestCase {

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-downloads-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("downloads.json")
    }

    private func url(_ string: String) -> URL { URL(string: string)! }

    // MARK: Beginning

    func testBeginRecordsAnInProgressItem() {
        var store = DownloadStore(fileURL: tempURL())
        let id = store.begin(engineID: 1, fileName: "file.zip", sourceURL: url("https://a.example/file.zip"), destination: nil)

        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.items[0].id, id)
        XCTAssertEqual(store.items[0].state, .inProgress)
        XCTAssertTrue(store.items[0].isActive)
        XCTAssertEqual(store.activeCount, 1)
    }

    // MARK: Profile scoping (SR-9's rule, applied to downloads)

    /// `recent(limit:)` is the person's unscoped view; `recent(limit:inProfile:)` is the only one an
    /// agent gets, and it returns one profile's downloads and no other's.
    func testScopedReadReturnsOnlyOneProfilesDownloads() {
        let mine = EngineProfileID(rawValue: "pf_mine")
        let theirs = EngineProfileID(rawValue: "pf_theirs")
        var store = DownloadStore(fileURL: tempURL())
        store.begin(engineID: 1, fileName: "mine.bin", sourceURL: nil, destination: nil, profileID: mine)
        store.begin(engineID: 2, fileName: "theirs.bin", sourceURL: nil, destination: nil, profileID: theirs)

        XCTAssertEqual(store.recent(limit: 10, inProfile: mine).map(\.fileName), ["mine.bin"])
        XCTAssertEqual(store.recent(limit: 10, inProfile: theirs).map(\.fileName), ["theirs.bin"])
        XCTAssertEqual(store.recent(limit: 10).count, 2, "the person's own view is still unscoped")
    }

    /// A download recorded with no profile belongs to nobody, so a scoped read sees none of it — the
    /// direction that cannot leak.
    func testUnattributedDownloadsAreInvisibleToAScopedRead() {
        var store = DownloadStore(fileURL: tempURL())
        store.begin(engineID: 1, fileName: "legacy.bin", sourceURL: nil, destination: nil)  // no profile

        XCTAssertEqual(store.recent(limit: 10, inProfile: EngineProfileID(rawValue: "pf_x")).count, 0)
        XCTAssertEqual(store.recent(limit: 10).count, 1, "the person's own view is unaffected")
    }

    func testNewestFirst() {
        var store = DownloadStore(fileURL: tempURL())
        store.begin(engineID: 1, fileName: "old.txt", sourceURL: nil, destination: nil, at: Date(timeIntervalSince1970: 1))
        store.begin(engineID: 2, fileName: "new.txt", sourceURL: nil, destination: nil, at: Date(timeIntervalSince1970: 2))

        XCTAssertEqual(store.recent().map(\.fileName), ["new.txt", "old.txt"])
    }

    func testListIsCapped() {
        var store = DownloadStore(fileURL: tempURL(), limit: 2)
        for index in 1...4 {
            store.begin(engineID: UInt32(index), fileName: "f\(index)", sourceURL: nil, destination: nil,
                        at: Date(timeIntervalSince1970: TimeInterval(index)))
        }
        XCTAssertEqual(store.items.map(\.fileName), ["f4", "f3"], "the cap drops the oldest")
    }

    // MARK: Progress

    func testProgressUpdatesTheMatchingItem() {
        var store = DownloadStore(fileURL: tempURL())
        store.begin(engineID: 7, fileName: "a.bin", sourceURL: nil, destination: nil)

        XCTAssertTrue(store.applyProgress(engineID: 7, receivedBytes: 50, totalBytes: 100,
                                          isComplete: false, isCanceled: false, destination: nil))
        XCTAssertEqual(store.items[0].receivedBytes, 50)
        XCTAssertEqual(store.items[0].fractionCompleted, 0.5)
        XCTAssertEqual(store.items[0].state, .inProgress)
    }

    func testCompletionMarksCompleted() {
        var store = DownloadStore(fileURL: tempURL())
        store.begin(engineID: 7, fileName: "a.bin", sourceURL: nil, destination: nil)
        store.applyProgress(engineID: 7, receivedBytes: 100, totalBytes: 100,
                            isComplete: true, isCanceled: false, destination: url("file:///Users/x/Downloads/a.bin"))

        XCTAssertEqual(store.items[0].state, .completed)
        XCTAssertFalse(store.items[0].isActive)
        XCTAssertEqual(store.activeCount, 0)
        XCTAssertEqual(store.items[0].destination, url("file:///Users/x/Downloads/a.bin"))
    }

    func testCancellationMarksCanceled() {
        var store = DownloadStore(fileURL: tempURL())
        store.begin(engineID: 7, fileName: "a.bin", sourceURL: nil, destination: nil)
        store.applyProgress(engineID: 7, receivedBytes: 10, totalBytes: 100,
                            isComplete: false, isCanceled: true, destination: nil)
        XCTAssertEqual(store.items[0].state, .canceled)
    }

    /// A stale engine id must not invent an entry, or a relaunch would accumulate ghosts.
    func testProgressForUnknownDownloadIsIgnored() {
        var store = DownloadStore(fileURL: tempURL())
        XCTAssertFalse(store.applyProgress(engineID: 99, receivedBytes: 1, totalBytes: 2,
                                           isComplete: false, isCanceled: false, destination: nil))
        XCTAssertTrue(store.items.isEmpty)
    }

    /// A finished download must not be resurrected by a late report.
    func testProgressDoesNotReopenAFinishedDownload() {
        var store = DownloadStore(fileURL: tempURL())
        store.begin(engineID: 7, fileName: "a.bin", sourceURL: nil, destination: nil)
        store.applyProgress(engineID: 7, receivedBytes: 100, totalBytes: 100,
                            isComplete: true, isCanceled: false, destination: nil)

        XCTAssertFalse(store.applyProgress(engineID: 7, receivedBytes: 10, totalBytes: 100,
                                           isComplete: false, isCanceled: false, destination: nil))
        XCTAssertEqual(store.items[0].state, .completed)
    }

    /// A server that sends no `Content-Length` is common; reporting 0% would be a lie.
    func testUnknownLengthHasNoFraction() {
        var store = DownloadStore(fileURL: tempURL())
        store.begin(engineID: 7, fileName: "a.bin", sourceURL: nil, destination: nil)
        store.applyProgress(engineID: 7, receivedBytes: 4_096, totalBytes: 0,
                            isComplete: false, isCanceled: false, destination: nil)
        XCTAssertNil(store.items[0].fractionCompleted)
    }

    // MARK: Persistence

    func testRoundTripsThroughDisk() throws {
        let file = tempURL()
        var store = DownloadStore(fileURL: file)
        store.begin(engineID: 1, fileName: "done.txt", sourceURL: url("https://a.example/done.txt"), destination: nil)
        store.applyProgress(engineID: 1, receivedBytes: 10, totalBytes: 10,
                            isComplete: true, isCanceled: false, destination: url("file:///tmp/done.txt"))
        try store.save()

        let reloaded = DownloadStore.load(from: file)
        XCTAssertEqual(reloaded.items, store.items)
        XCTAssertEqual(reloaded.items[0].state, .completed)
    }

    /// A download cannot outlive the process writing it, so it must not claim to still be going.
    func testInProgressOnLoadBecomesFailed() throws {
        let file = tempURL()
        let snapshot = DownloadStore.Snapshot(items: [
            DownloadItem(engineID: 3, fileName: "half.bin", state: .inProgress,
                         startedAt: Date(timeIntervalSince1970: 1)),
        ])
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: file)

        let loaded = DownloadStore.load(from: file)
        XCTAssertEqual(loaded.items[0].state, .failed)
        XCTAssertEqual(loaded.activeCount, 0, "a fresh launch has nothing in flight")
    }

    func testCorruptFileLoadsAsEmpty() throws {
        let file = tempURL()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("nonsense".utf8).write(to: file)
        XCTAssertTrue(DownloadStore.load(from: file).items.isEmpty)
    }

    // MARK: Destination safety

    /// `Content-Disposition` is attacker-controlled. A name that escapes the download directory
    /// is a real attack — `../../.ssh/authorized_keys` writes into the user's SSH config.
    func testSanitiseBlocksPathTraversal() {
        for hostile in ["../../.ssh/authorized_keys", "..\\..\\Windows\\evil.exe", "/etc/passwd", "a/b/c.txt"] {
            let safe = DownloadDestination.sanitise(hostile)
            XCTAssertFalse(safe.contains("/"), "\(hostile) → \(safe) still contains a separator")
            XCTAssertFalse(safe.contains("\\"), "\(hostile) → \(safe) still contains a separator")
            XCTAssertFalse(safe.contains(".."), "\(hostile) → \(safe) still allows traversal")
            XCTAssertFalse(safe.hasPrefix("."), "\(hostile) → \(safe) is a dotfile")
        }
    }

    func testSanitiseRefusesDotfiles() {
        XCTAssertEqual(DownloadDestination.sanitise(".bashrc"), "bashrc")
        XCTAssertEqual(DownloadDestination.sanitise("..."), "download")
    }

    func testSanitiseFallsBackWhenThereIsNoUsableName() {
        XCTAssertEqual(DownloadDestination.sanitise(""), "download")
        XCTAssertEqual(DownloadDestination.sanitise("   "), "download")
        XCTAssertEqual(DownloadDestination.sanitise("/"), "download")
    }

    func testSanitiseKeepsAnOrdinaryName() {
        XCTAssertEqual(DownloadDestination.sanitise("report 2026.pdf"), "report 2026.pdf")
        XCTAssertEqual(DownloadDestination.sanitise("archive.tar.gz"), "archive.tar.gz")
    }

    func testUniqueReturnsTheNameWhenFree() {
        let dir = URL(fileURLWithPath: "/tmp/dl")
        let chosen = DownloadDestination.unique(in: dir, preferredName: "a.txt") { _ in false }
        XCTAssertEqual(chosen.lastPathComponent, "a.txt")
    }

    /// Browsers must not silently destroy a file you already have.
    func testUniqueAvoidsOverwriting() {
        let dir = URL(fileURLWithPath: "/tmp/dl")
        let taken: Set<String> = ["a.txt", "a (1).txt"]
        let chosen = DownloadDestination.unique(in: dir, preferredName: "a.txt") {
            taken.contains($0.lastPathComponent)
        }
        XCTAssertEqual(chosen.lastPathComponent, "a (2).txt")
    }

    func testUniquePreservesTheExtension() {
        let dir = URL(fileURLWithPath: "/tmp/dl")
        let chosen = DownloadDestination.unique(in: dir, preferredName: "archive.tar.gz") {
            $0.lastPathComponent == "archive.tar.gz"
        }
        XCTAssertEqual(chosen.lastPathComponent, "archive.tar (1).gz")
    }

    func testUniqueHandlesNamesWithNoExtension() {
        let dir = URL(fileURLWithPath: "/tmp/dl")
        let chosen = DownloadDestination.unique(in: dir, preferredName: "README") {
            $0.lastPathComponent == "README"
        }
        XCTAssertEqual(chosen.lastPathComponent, "README (1)")
    }

    /// The sanitised name is what gets used, so traversal cannot be reintroduced by the
    /// collision path.
    func testUniqueSanitisesBeforeChoosing() {
        let dir = URL(fileURLWithPath: "/tmp/dl")
        let chosen = DownloadDestination.unique(in: dir, preferredName: "../../evil.sh") { _ in false }
        XCTAssertEqual(chosen.lastPathComponent, "evil.sh")
        XCTAssertTrue(chosen.path.hasPrefix("/tmp/dl/"))
    }

    /// Same rule as history: the persisted id names a profile this launch does not have.
    func testRemapsPerLaunchProfileIDs() {
        var store = DownloadStore(fileURL: tempURL())
        let stale = EngineProfileID(rawValue: "pf_older-launch")
        let live = EngineProfileID.mint()
        _ = store.begin(engineID: 1, fileName: "f.zip", sourceURL: url("https://a.example/f.zip"),
                        destination: nil, profileID: stale)

        XCTAssertEqual(store.remapProfiles([stale: live]), 1)
        XCTAssertEqual(store.recent(limit: 10, inProfile: live).count, 1)
        XCTAssertTrue(store.recent(limit: 10, inProfile: stale).isEmpty)
    }
}
