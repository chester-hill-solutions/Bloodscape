import XCTest

@testable import BaseKit

/// `#14`: a challenge reads as content to an agent that has no name for it. The three kinds are
/// distinguished by conservative signals, and every result carries the matched phrase so a person can
/// see why.
final class PageChallengeTests: XCTestCase {

    func testNonInteractiveChallenge() {
        let challenge = PageChallengeDetector.detect(
            title: "Just a moment...", text: "Checking your browser before accessing the site."
        )
        XCTAssertEqual(challenge?.kind, .nonInteractive)
        XCTAssertTrue(["just a moment", "checking your browser"].contains(challenge?.signal ?? ""),
                      "\(challenge?.signal ?? "nil")")
        XCTAssertTrue(challenge?.action.contains("Wait") == true)
    }

    func testInteractiveChallenge() {
        let challenge = PageChallengeDetector.detect(
            title: "Verify you are human", text: "Please complete the check to continue."
        )
        XCTAssertEqual(challenge?.kind, .interactive)
        XCTAssertEqual(challenge?.signal, "verify you are human")
        XCTAssertTrue(challenge?.action.contains("person") == true)
        XCTAssertTrue(challenge?.action.contains("Do not interact") == true)
    }

    func testBlockPage() {
        let challenge = PageChallengeDetector.detect(
            title: "Access Denied", text: "You do not have permission."
        )
        XCTAssertEqual(challenge?.kind, .block)
        XCTAssertEqual(challenge?.signal, "access denied")
        XCTAssertTrue(challenge?.action.contains("Stop") == true)
    }

    /// The false-positive guard: an article about CAPTCHAs, read in full, is content. Generic phrases
    /// only count when the page itself is short enough to be an interstitial.
    func testALongArticleMentioningAChallengeIsNotClassified() {
        let article = String(repeating: "This article discusses captcha design. ", count: 400)
        XCTAssertNil(PageChallengeDetector.detect(
            title: "What is a CAPTCHA?", text: article, totalBytes: article.utf8.count
        ))
    }

    /// The guard uses the page's **own** length, not the returned prefix: a long page read with a
    /// small budget must not look short.
    func testATruncatedPrefixOfALongPageIsNotClassified() {
        let prefix = "An article about access denied screens."
        XCTAssertNil(PageChallengeDetector.detect(
            title: "Access denied screens in the wild", text: prefix, totalBytes: 40_000
        ))
    }

    /// A vendor marker is evidence even on a long page; it is not a phrase a person writes by accident
    /// in prose the way "captcha" is.
    func testAVendorMarkerCountsOnALongPage() {
        let long = String(repeating: "filler ", count: 2_000) + "attention required! | cloudflare"
        XCTAssertEqual(
            PageChallengeDetector.detect(title: "", text: long, totalBytes: long.utf8.count)?.kind,
            .block
        )
    }

    func testNoEvidenceIsNil() {
        XCTAssertNil(PageChallengeDetector.detect(title: "Example", text: "An ordinary page."))
    }

    func testWaitedRecordsTheBound() {
        let challenge = PageChallenge(kind: .nonInteractive, signal: "just a moment", action: "Wait.")
        XCTAssertEqual(challenge.waited(750).waitedMs, 750)
        XCTAssertNil(challenge.waitedMs)
    }
}
