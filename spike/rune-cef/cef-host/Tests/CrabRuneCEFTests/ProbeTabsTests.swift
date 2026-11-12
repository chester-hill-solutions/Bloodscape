import Testing
@testable import CrabRuneCEF

@Suite("Probe tabs")
struct ProbeTabsTests {
    @Test func tabIDsAreMonotonicAndCappedAtEight() {
        var tabs = ProbeTabs()
        let ids = (0..<8).compactMap { _ in tabs.add() }
        #expect(ids == [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(tabs.add() == nil)
        #expect(tabs.remove(3) == 1)
        #expect(tabs.add() == 9)
        #expect(tabs.count == 8)
    }

    @Test func selectingAndClosingUsePreviousThenFirstFallback() {
        var tabs = ProbeTabs()
        let first = tabs.add()!
        let second = tabs.add()!
        let third = tabs.add()!
        let selectedThird = tabs.select(third)
        #expect(selectedThird)
        #expect(tabs.remove(third) == second)
        #expect(tabs.remove(second) == first)
        #expect(tabs.select(99) == false)
    }

    @Test func removingInactiveTabPreservesSelectionAndLastTabClearsIt() {
        var tabs = ProbeTabs()
        let first = tabs.add()!
        let second = tabs.add()!
        let selectedSecond = tabs.select(second)
        #expect(selectedSecond)
        #expect(tabs.remove(first) == second)
        #expect(tabs.remove(second) == nil)
        #expect(tabs.activeID == nil)
    }

}
