import BaseKit
import EngineBridge
import XCTest

/// The page-action seam's own vocabulary: what each failure means, and that the two evidence values carry
/// the facts that make an action diagnosable rather than a bare boolean.
///
/// The failures are tested for the reason `AgentPageReadError`'s are: a caller that cannot tell "this tab
/// has no page" from "the page never answered" retries the wrong thing forever, and one that cannot tell
/// "no such handle" from either will click into the void instead of re-reading.
final class AgentPageActingTests: XCTestCase {

    private let tab = SidebarItemID(rawValue: "si_1")

    /// Every case exists to be *acted on*, so every description has to say what to do next. A bare restatement
    /// of the case name would leave the caller with nothing but the verb it already tried.
    func testEveryActionErrorDescriptionSaysWhatToDoNext() {
        let cases: [AgentPageActionError] = [
            .noSuchItem(tab),
            .foreignItem(tab),
            .notAPage(tab),
            .noBrowser(tab),
            .timedOut(tab),
            .noSuchHandle("eh_9"),
        ]
        for error in cases {
            XCTAssertFalse(error.description.isEmpty, "\(error) has no description, so a caller cannot act on it")
            XCTAssertGreaterThan(
                error.description.count, 20,
                "\(error)'s description is a label, not guidance: \(error.description)"
            )
        }
    }

    /// The distinctness is the point: each case names a different repair, so a caller can route on it.
    func testTheActionErrorsAreDistinctAndNameTheRightRepair() {
        let descriptions = [
            AgentPageActionError.noSuchItem(tab).description,
            AgentPageActionError.foreignItem(tab).description,
            AgentPageActionError.notAPage(tab).description,
            AgentPageActionError.noBrowser(tab).description,
            AgentPageActionError.timedOut(tab).description,
            AgentPageActionError.noSuchHandle("eh_9").description,
        ]
        XCTAssertEqual(
            Set(descriptions).count, descriptions.count,
            "two failures that read the same cannot be told apart, which is the whole reason they are typed"
        )

        XCTAssertTrue(AgentPageActionError.noSuchItem(tab).description.contains("list_tabs"))
        XCTAssertTrue(
            AgentPageActionError.foreignItem(tab).description.contains("own"),
            "a foreign tab must say the session may only act on what it opened"
        )
        XCTAssertTrue(AgentPageActionError.notAPage(tab).description.contains("not a web page"))
        XCTAssertTrue(
            AgentPageActionError.noBrowser(tab).description.contains("Navigate it first"),
            "the no-browser case must name the fix, not merely the state"
        )
        XCTAssertTrue(AgentPageActionError.timedOut(tab).description.contains("loading"))
        XCTAssertTrue(
            AgentPageActionError.noSuchHandle("eh_9").description.contains("eh_9"),
            "the stale handle must be named so the caller can drop the right one"
        )
        XCTAssertTrue(
            AgentPageActionError.noSuchHandle("eh_9").description.contains("get_element_handles"),
            "the repair for a stale handle is to re-read, and the error must say so"
        )
    }

    /// The new case, and the one that is the design working rather than a failure to eliminate: a handle the
    /// DOM no longer has is detected by *absence*, and is never confusable with the page not answering.
    func testNoSuchHandleIsItsOwnCaseDistinctFromATimeout() {
        XCTAssertNotEqual(AgentPageActionError.noSuchHandle("eh_1"), AgentPageActionError.timedOut(tab))
        XCTAssertNotEqual(AgentPageActionError.noSuchHandle("eh_1"), AgentPageActionError.noSuchHandle("eh_2"))
    }

    /// The evidence types, which is the §5 rule applied to a page action: return the facts — what was acted
    /// on and where — rather than `true`.
    func testTheEvidenceTypesCarryTheFactsNotABoolean() {
        let click = AgentPageClick(handle: "eh_3", role: "button", point: EnginePoint(x: 12, y: 34), clickCount: 2)
        XCTAssertEqual(click.handle, "eh_3")
        XCTAssertEqual(click.role, "button")
        XCTAssertEqual(click.point, EnginePoint(x: 12, y: 34), "the point clicked is the field that makes a mis-click diagnosable")
        XCTAssertEqual(click.clickCount, 2)

        let typing = AgentPageTyping(handle: "eh_4", role: "textbox", characterCount: 5)
        XCTAssertEqual(typing.handle, "eh_4")
        XCTAssertEqual(typing.role, "textbox")
        XCTAssertEqual(typing.characterCount, 5, "the count actually sent is the fact, not the requested length")
    }
}
