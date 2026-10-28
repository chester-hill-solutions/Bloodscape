import Foundation
import Testing

@testable import CefKit

@Suite("Navigation survives asynchronous CEF creation")
struct CefPendingNavigationTests {
    private let first = URL(string: "https://example.invalid/first")!
    private let latest = URL(string: "https://example.invalid/latest")!

    @Test("only a creating browser consumes navigation, and its latest load is replayed once")
    func latestExplicitLoadWins() {
        var queue = CefPendingNavigation()
        let acceptedBeforeCreation = queue.enqueue(.load(first))
        #expect(!acceptedBeforeCreation)
        queue.begin()
        let acceptedFirst = queue.enqueue(.load(first))
        let acceptedLatest = queue.enqueue(.load(latest))
        let replay = queue.finish()
        let duplicateReplay = queue.finish()
        let acceptedAfterCreation = queue.enqueue(.load(first))
        #expect(acceptedFirst)
        #expect(acceptedLatest)
        #expect(replay == .load(latest))
        #expect(duplicateReplay == nil)
        #expect(!acceptedAfterCreation)
    }

    @Test("stop cancels a queued load but a later explicit navigation can start again")
    func stopAndLaterNavigation() {
        var stopped = CefPendingNavigation()
        stopped.begin()
        let acceptedFirst = stopped.enqueue(.load(first))
        let acceptedStop = stopped.enqueue(.stop)
        let stoppedReplay = stopped.finish()
        #expect(acceptedFirst)
        #expect(acceptedStop)
        #expect(stoppedReplay == .stop)

        var restarted = CefPendingNavigation()
        restarted.begin()
        let acceptedInitialStop = restarted.enqueue(.stop)
        let acceptedRestart = restarted.enqueue(.load(latest))
        let restartedReplay = restarted.finish()
        #expect(acceptedInitialStop)
        #expect(acceptedRestart)
        #expect(restartedReplay == .load(latest))
    }

    @Test("close seals pending work so another load cannot revive it before adoption")
    func cancellationCannotBeRevived() {
        var queue = CefPendingNavigation()
        queue.begin()
        let acceptedFirst = queue.enqueue(.load(first))
        queue.cancel()
        let consumedLateLoad = queue.enqueue(.load(latest))
        let consumedLateStop = queue.enqueue(.stop)
        let replay = queue.finish()
        #expect(acceptedFirst)
        #expect(consumedLateLoad)
        #expect(consumedLateStop)
        #expect(replay == nil)
    }

    @Test("factory failure leaves no retained navigation or pending state")
    func rejectedCreationClearsPendingState() {
        var queue = CefPendingNavigation()
        queue.begin()
        let acceptedFirst = queue.enqueue(.load(first))
        queue.cancel()
        let replay = queue.finish()
        let acceptedAfterFailure = queue.enqueue(.load(latest))
        #expect(acceptedFirst)
        #expect(replay == nil)
        #expect(!queue.isAwaitingCreation)
        #expect(!acceptedAfterFailure)
    }
}
