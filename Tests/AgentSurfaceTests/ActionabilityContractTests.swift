import EngineBridge
import XCTest

@testable import AgentSurface

/// `#20`: the actionability guarantee a catalogue summary states is the one `actionableElement`
/// enforces, and the selector-addressed writes say why they are exempt.
final class ActionabilityContractTests: XCTestCase {

    /// The verbs that resolve a handle and wait for the element to be actionable.
    private let handleAddressed = ["click", "type_text", "fill", "press_key"]
    /// The verbs that resolve their own target and perform a scripted DOM write.
    private let selectorAddressed = ["set_field", "select_option"]

    private func summary(_ name: String) -> String? {
        ToolCatalog.all.first { $0.name == name }?.summary
    }

    /// The sentence is derived from `ElementActionability`, so this pins the vocabulary and the order
    /// a caller reads: adding or dropping a predicate changes the sentence and every summary with it.
    func testTheGuaranteeNamesEveryPredicateInOrder() {
        XCTAssertEqual(
            ToolCatalog.actionabilityGuarantee,
            "It waits until the element is visible, enabled, still and not covered, and a failure names which of those it could not get."
        )
        for predicate in ElementActionability.allCases {
            XCTAssertTrue(ToolCatalog.actionabilityGuarantee.contains(predicate.guarantee),
                          "\(predicate.guarantee) missing from the guarantee")
        }
    }

    func testEveryHandleAddressedVerbStatesTheGuarantee() {
        for name in handleAddressed {
            let text = try? XCTUnwrap(summary(name))
            XCTAssertTrue(text?.contains(ToolCatalog.actionabilityGuarantee) == true,
                          "\(name) does not state the actionability guarantee")
        }
    }

    /// The exemption is a decision, not an omission: the summary has to say that the write is
    /// scripted and therefore does not wait for pointer actionability.
    func testSelectorAddressedWritesStateTheirExemption() {
        for name in selectorAddressed {
            let text = try? XCTUnwrap(summary(name))
            XCTAssertFalse(text?.contains("It waits until the element is") == true,
                           "\(name) claims a wait it does not perform")
            XCTAssertTrue(text?.contains("scripted DOM update") == true || text?.contains("programmatically") == true,
                          "\(name) does not say why it is exempt")
        }
    }

    func testEachPredicateAloneMakesAnElementUnactionable() {
        let box = EngineElementHandles.Box(x: 0, y: 0, width: 10, height: 10)
        let all = EngineElementBox(role: "button", box: box)
        XCTAssertTrue(all.isActionable)
        for predicate in ElementActionability.allCases {
            XCTAssertTrue(predicate.isSatisfied(by: all))
            let broken = EngineElementBox(
                role: "button", box: box,
                isVisible: predicate != .visible,
                isEnabled: predicate != .enabled,
                receivesEvents: predicate != .receivesEvents,
                isStable: predicate != .stable
            )
            XCTAssertFalse(broken.isActionable, "\(predicate) alone must make the element unactionable")
            XCTAssertFalse(predicate.isSatisfied(by: broken))
        }
    }

    /// The failure vocabulary is the acting one, and it carries no page text.
    func testTheFailureVocabularyIsTheActingOne() {
        XCTAssertEqual(ElementActionability.allCases.map(\.failure),
                       ["hidden", "disabled", "moving between measurements", "covered at its centre"])
    }
}
