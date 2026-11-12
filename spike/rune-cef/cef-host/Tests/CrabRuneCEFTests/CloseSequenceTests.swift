import Testing
@testable import CrabRuneCEF

@Suite("Close sequence")
struct CloseSequenceTests {
    @Test func closesBrowsersOneAtATimeInInputOrder() {
        var sequence = CloseSequence()

        let first = sequence.begin([11, 22, 33])
        #expect(first == 11)
        #expect(sequence.isActive)
        let duplicateBegin = sequence.begin([11, 22, 33])
        #expect(duplicateBegin == nil)
        let afterFirst = sequence.didClose(11)
        #expect(afterFirst == 22)
        let afterSecond = sequence.didClose(22)
        #expect(afterSecond == 33)
        let afterThird = sequence.didClose(33)
        #expect(afterThird == nil)
        #expect(!sequence.isActive)
    }

    @Test func cancellationClearsQueuedBrowsersAndAllowsFreshAttempt() {
        var sequence = CloseSequence()

        let first = sequence.begin([11, 22, 33])
        #expect(first == 11)
        let cancelled = sequence.cancel(11)
        #expect(cancelled)
        #expect(!sequence.isActive)
        let staleCurrent = sequence.didClose(11)
        #expect(staleCurrent == nil)
        let staleQueued = sequence.didClose(22)
        #expect(staleQueued == nil)
        let nextAttempt = sequence.begin([22, 33])
        #expect(nextAttempt == 22)
        #expect(sequence.isActive)
    }

    @Test func cancelForNoncurrentBrowserDoesNotChangeSequence() {
        var sequence = CloseSequence()

        let first = sequence.begin([11, 22])
        #expect(first == 11)
        let cancelledWrongBrowser = sequence.cancel(22)
        #expect(!cancelledWrongBrowser)
        #expect(sequence.isActive)
        let next = sequence.didClose(11)
        #expect(next == 22)
    }

    @Test func unrelatedCloseRemovesQueuedBrowserWithoutReissuingCurrent() {
        var sequence = CloseSequence()

        let first = sequence.begin([11, 22, 33])
        #expect(first == 11)
        let unrelated = sequence.didClose(33)
        #expect(unrelated == nil)
        #expect(sequence.current == 11)
        let afterCurrent = sequence.didClose(11)
        #expect(afterCurrent == 22)
        let duplicateUnrelated = sequence.didClose(33)
        #expect(duplicateUnrelated == nil)
        let afterRemaining = sequence.didClose(22)
        #expect(afterRemaining == nil)
        #expect(!sequence.isActive)
    }

    @Test func duplicateCloseCallbackDoesNotAdvanceTwice() {
        var sequence = CloseSequence()

        let first = sequence.begin([11, 22, 33])
        #expect(first == 11)
        let afterFirst = sequence.didClose(11)
        #expect(afterFirst == 22)
        let duplicateCallback = sequence.didClose(11)
        #expect(duplicateCallback == nil)
        #expect(sequence.current == 22)
        let afterSecond = sequence.didClose(22)
        #expect(afterSecond == 33)
        let afterThird = sequence.didClose(33)
        #expect(afterThird == nil)
        #expect(!sequence.isActive)
    }

    @Test func duplicateIDsAreNotQueuedTwice() {
        var sequence = CloseSequence()

        let first = sequence.begin([11, 22, 11, 33, 22])
        #expect(first == 11)
        let afterFirst = sequence.didClose(11)
        #expect(afterFirst == 22)
        let afterSecond = sequence.didClose(22)
        #expect(afterSecond == 33)
        let afterThird = sequence.didClose(33)
        #expect(afterThird == nil)
    }
}
