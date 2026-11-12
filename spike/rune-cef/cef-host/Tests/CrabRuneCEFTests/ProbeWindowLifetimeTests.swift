import Testing
@testable import CrabRuneCEF

@Suite("Probe window lifetime")
struct ProbeWindowLifetimeTests {
    @Test func pendingReservationPreventsPrematureShutdown() {
        var state = ProbeWindowLifetime()
        let first = state.reserveOwner()!
        let attachedFirst = state.attachOwner(first)
        #expect(attachedFirst)
        let pending = state.reserveOwner()!
        let initialStep = state.beginGlobalQuit()
        #expect(initialStep == .close(first))
        let afterFirst = state.globalOwnerDrained(first)
        #expect(afterFirst == .wait)
        #expect(state.hasPendingCreation)
        let attachedPending = state.attachOwner(pending)
        #expect(attachedPending)
        let pendingStep = state.globalOwnerAttached(pending)
        #expect(pendingStep == .close(pending))
        let finishStep = state.globalOwnerDrained(pending)
        #expect(finishStep == .finished)
    }

    @Test func drainingOneOwnerPreservesItsPeer() {
        var state = ProbeWindowLifetime()
        let first = state.reserveOwner()!
        let second = state.reserveOwner()!
        let firstAttached = state.attachOwner(first)
        let secondAttached = state.attachOwner(second)
        #expect(firstAttached)
        #expect(secondAttached)
        let closeOwner = state.requestLocalClose(first)
        #expect(closeOwner == first)
        let drainedOwner = state.localOwnerDrained(first)
        #expect(drainedOwner == nil)
        #expect(state.stateRecords().map { $0.id } == [second])
        #expect(state.attached.contains(second))
        #expect(!state.quitting)
    }

    @Test func globalQuitIsOrderedAndStayCancelsBeforeQueuedLocalClose() {
        var state = ProbeWindowLifetime()
        let first = state.reserveOwner()!
        let second = state.reserveOwner()!
        let firstAttached = state.attachOwner(first)
        let secondAttached = state.attachOwner(second)
        #expect(firstAttached)
        #expect(secondAttached)
        let quitStart = state.beginGlobalQuit()
        #expect(quitStart == .close(first))
        let queued = state.requestLocalClose(second)
        #expect(queued == nil)
        let queuedClose = state.cancelGlobalQuit(first)
        #expect(queuedClose == second)
        #expect(!state.quitting)
        let stayed = state.localOwnerStayed(second)
        #expect(stayed == nil)
        let retry = state.beginGlobalQuit()
        #expect(retry == .close(first))
        let nextOwner = state.globalOwnerDrained(first)
        #expect(nextOwner == .close(second))
        let finished = state.globalOwnerDrained(second)
        #expect(finished == .finished)
    }

    @Test func globalQuitWaitsForLocalDecisionAndStayPreservesEveryOwner() {
        var state = ProbeWindowLifetime()
        let first = state.reserveOwner()!
        let second = state.reserveOwner()!
        let firstAttached = state.attachOwner(first)
        let secondAttached = state.attachOwner(second)
        #expect(firstAttached)
        #expect(secondAttached)
        let ownsDecision = state.beginLocalDecision(first)
        #expect(ownsDecision)
        let quitWait = state.beginGlobalQuit()
        #expect(quitWait == .wait)
        let queuedClose = state.requestLocalClose(second)
        #expect(queuedClose == nil)
        let queuedAfterStay = state.cancelGlobalQuit(first)
        #expect(queuedAfterStay == second)
        #expect(!state.quitting)
        #expect(state.stateRecords().map { $0.id } == [first, second])
    }

    @Test func acceptedLocalDecisionResumesOrderedGlobalQuit() {
        var state = ProbeWindowLifetime()
        let first = state.reserveOwner()!
        let second = state.reserveOwner()!
        let firstAttached = state.attachOwner(first)
        let secondAttached = state.attachOwner(second)
        #expect(firstAttached)
        #expect(secondAttached)
        let ownsDecision = state.beginLocalDecision(first)
        #expect(ownsDecision)
        let quitWait = state.beginGlobalQuit()
        #expect(quitWait == .wait)
        let firstClosed = state.globalOwnerDrained(first)
        #expect(firstClosed == .close(second))
        let allClosed = state.globalOwnerDrained(second)
        #expect(allClosed == .finished)
    }

    @Test func cancelingCurrentReservationAdvancesToNextOwner() {
        var state = ProbeWindowLifetime()
        let pending = state.reserveOwner()!
        let live = state.reserveOwner()!
        let liveAttached = state.attachOwner(live)
        #expect(liveAttached)
        let quitWait = state.beginGlobalQuit()
        #expect(quitWait == .wait)
        let afterCancel = state.cancelReservation(pending)
        #expect(afterCancel == .close(live))
        let done = state.globalOwnerDrained(live)
        #expect(done == .finished)
    }
}
