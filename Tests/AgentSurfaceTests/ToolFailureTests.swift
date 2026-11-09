import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// The machine-readable half of a tool failure — G1 (DEC-14 for where it lives on the wire,
/// DEC-20 for the spelling).
///
/// Two gates hold the mapping honest, and they are deliberately different:
///
/// 1. **The build is the coverage gate.** Every switch in `AgentSurfaceHost.toolFailure(for:)` is
///    exhaustive, so a new case anywhere — including the four error types whose own files this
///    slice does not touch — fails to *compile* until it is classified. A silent skip cannot
///    happen.
/// 2. **These tests are the value gate.** Each enumerating test lists every case with the code and
///    the retryable value it must carry, plus a count literal in the `ToolCatalogTests` tradition:
///    a new case means deliberately moving the count, not drifting past it. The count is pinned to
///    the *table* rather than to `allCases` because seven of the nine types carry payloads, and a
///    hand-written table beside the case it names is harder to get wrong than a second hand-written
///    `allCases` nobody checks.
///
/// The mapping is tested both ways: case → code in the table loops below, and code → case by the
/// uniqueness assertion that closes each one — a code two cases share would make the reverse
/// direction ambiguous, which is the whole reason the table also asserts the DEC-20 spelling rule
/// (`noSuchHandle` ships as `no_such_handle`, never `nosuch_handle`).
///
/// The prose is deliberately not asserted here: it is the compatibility contract, and it is pinned
/// byte for byte by the MCP protocol tests. This file pins only the additive half.
@Suite("tool failures — typed codes beside unchanged prose")
struct ToolFailureTests {

    // MARK: - The five types the plan names (39) + the argument errors beside them (5)

    /// `ToolCallError` — 8 cases. `cooperationRefused` appears with one representative cause; its
    /// delegation to the cause is the dedicated test below, and it is exempt from the spelling rule
    /// for the same reason: its code is the cause's code, by design.
    @Test("every ToolCallError case carries a code, a retryable and the DEC-20 spelling")
    func toolCallClassifications() {
        let table: [(error: ToolCallError, name: String, code: String, retryable: Bool)] = [
            (.noSuchTab("tb_missing"), "noSuchTab", "no_such_tab", false),
            (.noSuchWindow("w_missing"), "noSuchWindow", "no_such_window", false),
            (.unknownTool("nope"), "unknownTool", "unknown_tool", false),
            (.stateUnavailable, "stateUnavailable", "state_unavailable", false),
            (.noAgentProfile, "noAgentProfile", "no_agent_profile", false),
            (.readOnMainThread, "readOnMainThread", "read_on_main_thread", false),
            (.sessionEnded, "sessionEnded", "session_ended", false),
            (.uploadUnavailable, "uploadUnavailable", "upload_unavailable", false),
            (.uploadNotFound("gate.txt"), "uploadNotFound", "upload_not_found", false),
            (.uploadTooLarge(1_048_576), "uploadTooLarge", "upload_too_large", false),
            (.uploadRefused("a path"), "uploadRefused", "upload_refused", false),
            (.cooperationRefused(tabID: "tb_1", state: "held", reason: "paused", cause: .paused),
             "cooperationRefused", "paused", false),
        ]
        #expect(table.count == 12, "12 cases; a new one moves this count — and breaks the build until classified")
        assertClassified(table, exemptFromSpelling: ["cooperationRefused"])
    }

    @Test("every PolicyDenial case carries a code, a retryable and the DEC-20 spelling")
    func policyDenialClassifications() {
        let table: [(error: PolicyDenial, name: String, code: String, retryable: Bool)] = [
            (.denied(missing: .actPage, reason: "not on the grant"), "denied", "denied", false),
            (.confirmationRequired(reason: "behind L3"), "confirmationRequired", "confirmation_required", false),
        ]
        #expect(table.count == 2, "2 cases; a new one moves this count — and breaks the build until classified")
        assertClassified(table)
    }

    @Test("every AgentPageReadError case carries a code, a retryable and the DEC-20 spelling")
    func pageReadClassifications() {
        let id = SidebarItemID(rawValue: "si_1")
        let table: [(error: AgentPageReadError, name: String, code: String, retryable: Bool)] = [
            (.noSuchItem(id), "noSuchItem", "no_such_item", false),
            (.foreignItem(id), "foreignItem", "foreign_item", false),
            (.notAPage(id), "notAPage", "not_a_page", false),
            (.noBrowser(id), "noBrowser", "no_browser", false),
            (.timedOut(id), "timedOut", "timed_out", true),
            (.noPixels(id), "noPixels", "no_pixels", false),
            (.noSuchField("input"), "noSuchField", "no_such_field", false),
            (.ambiguousField("input", 2), "ambiguousField", "ambiguous_field", false),
            (.fieldRefused("password"), "fieldRefused", "field_refused", false),
            (.noSuchFrame("f_1"), "noSuchFrame", "no_such_frame", false),
            (.invalidSelector("a["), "invalidSelector", "invalid_selector", false),
            (.scopedReadUnsupported, "scopedReadUnsupported", "scoped_read_unsupported", false),
            (.unsupported, "unsupported", "unsupported", false),
        ]
        #expect(table.count == 13, "13 cases; a new one moves this count — and breaks the build until classified")
        assertClassified(table)
    }

    @Test("every AgentPageActionError case carries a code, a retryable and the DEC-20 spelling")
    func pageActionClassifications() {
        let id = SidebarItemID(rawValue: "si_1")
        let table: [(error: AgentPageActionError, name: String, code: String, retryable: Bool)] = [
            (.notActionable, "notActionable", "not_actionable", true),
            (.notActionableDetail("covered"), "notActionableDetail", "not_actionable_detail", true),
            (.notEditable, "notEditable", "not_editable", false),
            (.unsupported, "unsupported", "unsupported", false),
            (.noSuchItem(id), "noSuchItem", "no_such_item", false),
            (.foreignItem(id), "foreignItem", "foreign_item", false),
            (.notAPage(id), "notAPage", "not_a_page", false),
            (.notDisplayed(id), "notDisplayed", "not_displayed", false),
            (.noBrowser(id), "noBrowser", "no_browser", false),
            (.timedOut(id), "timedOut", "timed_out", true),
            (.noSuchHandle("h_3"), "noSuchHandle", "no_such_handle", false),
            (.noSuchField("input"), "noSuchField", "no_such_field", false),
            (.ambiguousField("input", 2), "ambiguousField", "ambiguous_field", false),
            (.fieldRefused("password"), "fieldRefused", "field_refused", false),
            (.fieldTooLarge(4096), "fieldTooLarge", "field_too_large", false),
            (.noSuchFrame("f_1"), "noSuchFrame", "no_such_frame", false),
            (.outsideViewport(x: 110, y: 1028, width: 1024, height: 713),
             "outsideViewport", "outside_viewport", true),
        ]
        #expect(table.count == 17, "17 cases; a new one moves this count — and breaks the build until classified")
        assertClassified(table)
    }

    /// The plan's 39 counted the four types above; `ToolArgumentError` is beside them because a
    /// rejected argument is the most common tool failure a caller actually sees, and leaving it
    /// unclassified would make `unknown` the common case — the one thing this slice exists to end.
    @Test("every ToolArgumentError case carries a code, a retryable and the DEC-20 spelling")
    func toolArgumentClassifications() {
        let table: [(error: ToolArgumentError, name: String, code: String, retryable: Bool)] = [
            (.missing("tab_id"), "missing", "missing", false),
            (.notAnID("tab_id", "not-an-id"), "notAnID", "not_an_id", false),
            (.unknownValue("pinned", "maybe"), "unknownValue", "unknown_value", false),
            (.outOfRange("limit", 999, 1...200), "outOfRange", "out_of_range", false),
            (.unavailable("wait_for", "networkidle"), "unavailable", "unavailable", false),
        ]
        #expect(table.count == 5, "5 cases; a new one moves this count — and breaks the build until classified")
        assertClassified(table)
    }

    // MARK: - The four types that reach the same catch

    /// These four arrive at the same `MCPServer` catch as the five above — `outcome(for:)` already
    /// type-checks all of them — so they are classified by the same function. Their own files are
    /// not this slice's to touch, so there is no `CaseIterable` to enumerate; the build gate
    /// (exhaustive switches) is what holds them, and the tables below pin the values.
    @Test("every CooperationError case carries a code, a retryable and the DEC-20 spelling")
    func cooperationClassifications() {
        let table: [(error: CooperationError, name: String, code: String, retryable: Bool)] = [
            (.paused, "paused", "paused", false),
            (.takenOver, "takenOver", "taken_over", false),
            (.staleAuthority, "staleAuthority", "stale_authority", true),
            (.freshReadRequired, "freshReadRequired", "fresh_read_required", true),
            (.foreignSession, "foreignSession", "foreign_session", false),
            (.originChanged, "originChanged", "origin_changed", false),
        ]
        #expect(table.count == 6, "6 cases; a new one breaks the build until classified")
        assertClassified(table)
    }

    @Test("every NativeControlError case carries a code, a retryable and the DEC-20 spelling")
    func nativeControlClassifications() {
        let id = SidebarItemID(rawValue: "si_1")
        let table: [(error: NativeControlError, name: String, code: String, retryable: Bool)] = [
            (.dialogOpen(tabID: id, dialogID: "dlg_1"), "dialogOpen", "dialog_open", true),
            (.surfacePending(tabID: id, surfaceID: "ns_1", kind: .prompt, owner: .person),
             "surfacePending", "surface_pending", true),
            (.staleDialog("dlg_1"), "staleDialog", "stale_dialog", false),
            (.staleSurface("ns_1"), "staleSurface", "stale_surface", false),
            (.notCancellable("ns_1"), "notCancellable", "not_cancellable", false),
            (.invalidDialogResponse, "invalidDialogResponse", "invalid_dialog_response", false),
            (.picker("select"), "picker", "picker", false),
            (.selectionRefused("no options"), "selectionRefused", "selection_refused", false),
        ]
        #expect(table.count == 8, "8 cases; a new one breaks the build until classified")
        assertClassified(table)
    }

    @Test("every PersonTurnError case carries a code, a retryable and the DEC-20 spelling")
    func personTurnClassifications() {
        let table: [(error: PersonTurnError, name: String, code: String, retryable: Bool)] = [
            (.noSession, "noSession", "no_session", false),
            (.missingContext, "missingContext", "missing_context", false),
            (.consentRequired, "consentRequired", "consent_required", false),
            (.tooLarge, "tooLarge", "too_large", false),
            (.unknownTurn, "unknownTurn", "unknown_turn", false),
            (.foreignSession, "foreignSession", "foreign_session", false),
            (.notWaiting, "notWaiting", "not_waiting", false),
            (.invalidSourceQuote, "invalidSourceQuote", "invalid_source_quote", false),
            (.unsupportedSourceQuotes, "unsupportedSourceQuotes", "unsupported_source_quotes", false),
            (.invalidRevision, "invalidRevision", "invalid_revision", false),
            (.staleRevision, "staleRevision", "stale_revision", false),
            (.noPageSession, "noPageSession", "no_page_session", false),
            (.wrongConversation, "wrongConversation", "wrong_conversation", false),
        ]
        #expect(table.count == 13, "13 cases; a new one breaks the build until classified")
        assertClassified(table)
    }

    @Test("every AgentActionError case carries a code, a retryable and the DEC-20 spelling")
    func menuActionClassifications() {
        let id = SidebarItemID(rawValue: "si_1")
        let table: [(error: AgentActionError, name: String, code: String, retryable: Bool)] = [
            (.noSuchItem(id), "noSuchItem", "no_such_item", false),
            (.notOpenInPane(id), "notOpenInPane", "not_open_in_pane", false),
            (.lastTab, "lastTab", "last_tab", false),
            (.noActiveSpace, "noActiveSpace", "no_active_space", false),
            (.noSuchSpace(SpaceID(rawValue: "sp_1")), "noSuchSpace", "no_such_space", false),
            (.noAgentSpace, "noAgentSpace", "no_agent_space", false),
            (.foreignSpace(SpaceID(rawValue: "sp_1")), "foreignSpace", "foreign_space", false),
            (.foreignItem(id), "foreignItem", "foreign_item", false),
            (.openFailed, "openFailed", "open_failed", false),
            (.moveFailed, "moveFailed", "move_failed", false),
            (.notAPage(id), "notAPage", "not_a_page", false),
            (.invalidZoom(.infinity), "invalidZoom", "invalid_zoom", false),
            (.nothingToRestore, "nothingToRestore", "nothing_to_restore", false),
            (.restoreFailed, "restoreFailed", "restore_failed", false),
            (.splitUnsupported, "splitUnsupported", "split_unsupported", false),
        ]
        #expect(table.count == 15, "15 cases; a new one breaks the build until classified")
        assertClassified(table)
    }

    // MARK: - One mapping, both ways

    /// The round trip: case → code in every table above, and here code → case, by asserting that
    /// within a type no two cases share a code — the reverse direction is single-valued — and that
    /// across types a *shared fact* keeps one spelling (`noSuchItem` is `no_such_item` whichever
    /// enum threw it). Codes that repeat across types are deliberate and only ever the same fact.
    @Test("the same fact carries the same code whichever enum threw it")
    func sharedFactsShareCodes() {
        let id = SidebarItemID(rawValue: "si_1")
        let pairs: [(read: any Error, act: any Error)] = [
            (AgentPageReadError.noSuchItem(id), AgentPageActionError.noSuchItem(id)),
            (AgentPageReadError.noSuchItem(id), AgentActionError.noSuchItem(id)),
            (AgentPageActionError.noSuchItem(id), AgentActionError.noSuchItem(id)),
            (AgentPageReadError.foreignItem(id), AgentPageActionError.foreignItem(id)),
            (AgentPageReadError.foreignItem(id), AgentActionError.foreignItem(id)),
            (AgentPageReadError.notAPage(id), AgentPageActionError.notAPage(id)),
            (AgentPageReadError.notAPage(id), AgentActionError.notAPage(id)),
            (AgentPageReadError.noBrowser(id), AgentPageActionError.noBrowser(id)),
            (AgentPageReadError.timedOut(id), AgentPageActionError.timedOut(id)),
            (AgentPageReadError.noSuchField("input"), AgentPageActionError.noSuchField("input")),
            (AgentPageReadError.ambiguousField("input", 2), AgentPageActionError.ambiguousField("input", 2)),
            (AgentPageReadError.fieldRefused("password"), AgentPageActionError.fieldRefused("password")),
            (AgentPageReadError.noSuchFrame("f_1"), AgentPageActionError.noSuchFrame("f_1")),
        ]
        for pair in pairs {
            #expect(
                AgentSurfaceHost.toolFailure(for: pair.read).code == AgentSurfaceHost.toolFailure(for: pair.act).code,
                "\(pair.read) and \(pair.act) are the same fact and must share one code"
            )
        }
    }

    // MARK: - The classifications the recon settled, asserted where they are specific

    /// The one hint the recon spelled out, and the one that most distinguishes this design: the
    /// handle table is the DOM, so the repair is a re-read — never a retry of the same handle.
    @Test("noSuchHandle says to re-read the handles, not to retry the same one")
    func noSuchHandleHint() {
        let failure = AgentSurfaceHost.toolFailure(for: AgentPageActionError.noSuchHandle("h_3"))
        #expect(failure.code == "no_such_handle")
        #expect(failure.retryable == false)
        #expect(failure.hint == "Re-read handles; the document changed.")
        #expect(failure.target == "h_3")
    }

    /// `cooperationRefused` carries its cause: the code, the retryable and the hint are the
    /// cause's, because the cause *is* the repair, and the prose already leads with it. The tab the
    /// error names becomes the target.
    @Test("cooperationRefused carries its cause's classification, with the tab as target")
    func cooperationRefusedDelegates() {
        let causes: [CooperationError] = [.paused, .takenOver, .staleAuthority, .freshReadRequired, .foreignSession, .originChanged]
        for cause in causes {
            let wrapped = ToolCallError.cooperationRefused(tabID: "tb_1", state: "held", reason: "paused", cause: cause)
            let failure = AgentSurfaceHost.toolFailure(for: wrapped)
            #expect(failure.code == AgentSurfaceHost.toolFailure(for: cause).code,
                    "\(cause): the wrapped code must be the cause's code")
            #expect(failure.retryable == AgentSurfaceHost.toolFailure(for: cause).retryable,
                    "\(cause): the wrapped retryable must be the cause's")
            #expect(failure.target == "tb_1")
        }
    }

    /// A denial names its missing capability in the grant's own wire spelling; a required
    /// confirmation does not — it is not missing anything, it is waiting for a person.
    @Test("a denial populates missing_capability; a required confirmation does not")
    func policyDenialFields() {
        let denied = AgentSurfaceHost.toolFailure(for: PolicyDenial.denied(missing: .actPage, reason: "not on the grant"))
        #expect(denied.code == "denied")
        #expect(denied.missingCapability == "act:page", "the grant's own wire name for the capability")
        #expect(denied.retryable == false)

        let confirmation = AgentSurfaceHost.toolFailure(for: PolicyDenial.confirmationRequired(reason: "behind L3"))
        #expect(confirmation.code == "confirmation_required")
        #expect(confirmation.missingCapability == nil)
        #expect(confirmation.retryable == false, "not retryable by the agent; only a person can confirm")
        #expect(confirmation.hint.contains("person"))
    }

    /// `target` comes from what the error already carries — never from anything the classification
    /// looks up, which is what keeps `toolFailure(for:)` pure and testable with values alone.
    @Test("target comes from what the error already carries")
    func targetsComeFromTheError() {
        let id = SidebarItemID(rawValue: "si_1")
        let expectations: [(error: any Error, target: String?)] = [
            (ToolCallError.noSuchTab("tb_missing"), "tb_missing"),
            (ToolCallError.unknownTool("nope"), "nope"),
            (ToolCallError.uploadNotFound("gate.txt"), "gate.txt"),
            (ToolCallError.stateUnavailable, nil),
            (ToolArgumentError.missing("tab_id"), "tab_id"),
            (AgentPageReadError.noSuchItem(id), "si_1"),
            (AgentPageReadError.invalidSelector("a["), "a["),
            (AgentPageActionError.noSuchHandle("h_3"), "h_3"),
            (NativeControlError.dialogOpen(tabID: id, dialogID: "dlg_9"), "dlg_9"),
            (AgentPageReadError.fieldRefused("password"), nil),
        ]
        for expectation in expectations {
            #expect(AgentSurfaceHost.toolFailure(for: expectation.error).target == expectation.target,
                    "\(expectation.error): target must be exactly what the error carries")
        }
    }

    /// The backstop's own failure: the call was fine, the reply was too big, and the repair is to
    /// ask for less — which can succeed on the same session, so it is retryable.
    @Test("the oversized-reply backstop is retryable with a narrower ask")
    func replyTooLargeClassification() {
        #expect(ToolFailure.replyTooLarge.code == "reply_too_large")
        #expect(ToolFailure.replyTooLarge.retryable == true)
        #expect(ToolFailure.replyTooLarge.hint.contains("less"))
        #expect(ToolFailure.replyTooLarge.target == nil)
        #expect(ToolFailure.replyTooLarge.missingCapability == nil)
    }

    /// The fallback is the point, not an afterthought: an unclassified failure must say `unknown`
    /// — never a Swift type name, never empty — and must not invite a blind retry.
    @Test("an unmapped error falls back to unknown, never a Swift type name")
    func unknownFallback() {
        struct DeliberatelyUnmapped: Error {}
        for error in [DeliberatelyUnmapped() as any Error, CancellationError(), URLError(.badURL)] {
            let failure = AgentSurfaceHost.toolFailure(for: error)
            #expect(failure.code == "unknown", "\(error): an unmapped failure says unknown")
            #expect(!failure.code.isEmpty)
            #expect(failure.retryable == false, "an unclassified failure must not invite a retry")
            #expect(!failure.hint.isEmpty)
        }
    }

    // MARK: - What the failure invalidated (#15)

    /// Every failure the surface gives a loss, with the resource it must name. Kept in one table so
    /// the vocabulary check and the per-case assertions cannot drift from the annotations.
    ///
    /// The rule for inclusion is narrow on purpose: a loss is a *reference the caller already holds*
    /// that no longer resolves. A rejected argument, a policy refusal and a foreign item are not
    /// losses — nothing the caller had stopped being true.
    private var lossCases: [(error: any Error, resource: String)] {
        let id = SidebarItemID(rawValue: "si_1")
        return [
            (ToolCallError.noSuchTab("tb_1"), "tab"),
            (ToolCallError.noSuchWindow("w_1"), "window"),
            (ToolCallError.sessionEnded, "session"),
            (AgentPageReadError.noSuchItem(id), "tab"),
            (AgentPageReadError.noSuchFrame("f_1"), "frame ids"),
            (AgentPageActionError.noSuchItem(id), "tab"),
            (AgentPageActionError.noSuchHandle("eh_1"), "element handles"),
            (AgentPageActionError.noSuchFrame("f_1"), "frame ids"),
            (AgentActionError.noSuchItem(id), "tab"),
            (AgentActionError.noSuchSpace(SpaceID(rawValue: "sp_1")), "space"),
            (CooperationError.staleAuthority, "page context"),
            (CooperationError.freshReadRequired, "page read"),
            (CooperationError.originChanged, "shared tab"),
            (NativeControlError.staleDialog("dlg_1"), "dialog"),
            (NativeControlError.staleSurface("ns_1"), "surface"),
            (PersonTurnError.unknownTurn, "request"),
            (PersonTurnError.notWaiting, "request"),
            (PersonTurnError.staleRevision, "answer revision"),
        ]
    }

    @Test("every failure that invalidates prior state names the resource it lost")
    func lossesNameTheInvalidatedResource() {
        for entry in lossCases {
            let failure = AgentSurfaceHost.toolFailure(for: entry.error)
            #expect(failure.loss?.resource == entry.resource,
                    "\(entry.error) must name \(entry.resource), not \(failure.loss?.resource ?? "nil")")
            #expect(failure.loss?.extent == .total,
                    "\(entry.error): a resource that no longer resolves is a total loss")
            #expect(failure.loss?.boundary == nil, "\(entry.error): a total loss carries no boundary")
            #expect(!failure.hint.isEmpty, "\(entry.error): the repair hint is preserved")
        }
    }

    /// A stale handle is the DOM telling the caller the handle table is gone, not just one entry:
    /// every handle from that read was minted against the document that was replaced.
    @Test("a stale handle is a total loss of the handle table, and the repair is unchanged")
    func aStaleHandleLosesTheWholeTable() {
        let failure = AgentSurfaceHost.toolFailure(for: AgentPageActionError.noSuchHandle("eh_9"))
        #expect(failure.loss == ToolLoss(resource: "element handles", extent: .total))
        #expect(failure.hint == "Re-read handles; the document changed.")
        #expect(failure.target == "eh_9", "the one handle that failed is still named")
    }

    /// The loss never carries page-authored text. The resources are app vocabulary, so a future
    /// change cannot smuggle page text in by way of the error's payload.
    @Test("a loss names app vocabulary, never page text")
    func lossesCarryNoPageText() {
        let vocabulary: Set<String> = [
            "tab", "window", "space", "session", "element handles", "frame ids",
            "page context", "page read", "shared tab", "dialog", "surface", "request",
            "answer revision", "reply",
        ]
        for entry in lossCases {
            let resource = AgentSurfaceHost.toolFailure(for: entry.error).loss?.resource ?? ""
            #expect(vocabulary.contains(resource), "\(resource) is not app vocabulary")
            #expect(!resource.contains("<") && !resource.contains(">"),
                    "\(resource) looks like markup, not a resource name")
        }
    }

    /// The other half: a failure that lost nothing must not invent a loss. The dimension is only
    /// useful if its presence means something.
    @Test("a failure that invalidates nothing carries no loss")
    func noLossWhereNothingWasLost() {
        let id = SidebarItemID(rawValue: "si_1")
        let cases: [any Error] = [
            ToolArgumentError.missing("tab_id"),
            PolicyDenial.denied(missing: .actPage, reason: "not on the grant"),
            AgentPageReadError.foreignItem(id),
            AgentPageReadError.invalidSelector("a["),
            AgentPageActionError.notActionable,
            AgentActionError.foreignItem(id),
            CooperationError.takenOver,
            NativeControlError.dialogOpen(tabID: id, dialogID: "dlg_1"),
            NativeControlError.picker("select"),
        ]
        for error in cases {
            #expect(AgentSurfaceHost.toolFailure(for: error).loss == nil,
                    "\(error) did not invalidate anything, so it must carry no loss")
        }
    }

    /// `reply_too_large` is the failure-path truncation: the content exists at the source, and
    /// delivery stopped at the wire limit. The boundary is named in bytes, so the caller knows how
    /// far past the limit it asked rather than only being told to ask for less.
    @Test("a truncated reply reports the boundary it stopped at")
    func aTruncatedReplyCarriesItsBoundary() {
        let failure = ToolFailure.replyTooLarge
        #expect(failure.loss?.resource == "reply")
        #expect(failure.loss?.extent == .partial)
        #expect(failure.loss?.boundary == MCPToolWire.maximumMessageBytes)
        #expect(failure.loss?.unit == "bytes")
        #expect(failure.hint.contains("less"), "the repair is preserved")
    }

    // MARK: - The loss on the wire

    /// A total loss crosses the wire as `resource` + `extent`, with no boundary or unit: absent
    /// rather than nulled, like the other optional members.
    @Test("a total loss crosses the wire as resource and extent only")
    func totalLossOnTheWire() throws {
        let failure = AgentSurfaceHost.toolFailure(for: AgentPageActionError.noSuchHandle("eh_1"))
        let line = MCPToolWire.result(text: "gone", isError: true, failure: failure, id: .int(1)).jsonLine
        let structured = try structuredContent(of: line)
        guard case .object(let loss)? = structured["loss"] else {
            Issue.record("the failure carries no loss"); return
        }
        #expect(loss["resource"] == .string("element handles"))
        #expect(loss["extent"] == .string("total"))
        #expect(loss["boundary"] == nil)
        #expect(loss["unit"] == nil)
    }

    /// A partial loss carries its boundary and unit beside it, so a bare integer never has to be
    /// interpreted.
    @Test("a partial loss crosses the wire with its boundary and unit")
    func partialLossOnTheWire() throws {
        let line = MCPToolWire.result(text: "too large", isError: true, failure: .replyTooLarge, id: .int(2)).jsonLine
        let structured = try structuredContent(of: line)
        guard case .object(let loss)? = structured["loss"] else {
            Issue.record("the backstop carries no loss"); return
        }
        #expect(loss["resource"] == .string("reply"))
        #expect(loss["extent"] == .string("partial"))
        #expect(loss["boundary"] == .number(Double(MCPToolWire.maximumMessageBytes)))
        #expect(loss["unit"] == .string("bytes"))
    }

    /// A failure with nothing lost has no `loss` member at all — the same absent-not-null rule the
    /// target and missing capability follow.
    @Test("a failure with nothing lost has no loss member")
    func noLossMemberOnTheWire() throws {
        let failure = AgentSurfaceHost.toolFailure(for: ToolArgumentError.missing("tab_id"))
        let line = MCPToolWire.result(text: "missing", isError: true, failure: failure, id: .int(3)).jsonLine
        #expect(try structuredContent(of: line)["loss"] == nil)
    }

    private func structuredContent(of line: String) throws -> [String: MCPValue] {
        let response = try MCPResponse.decode(line)
        guard case .object(let result)? = response.result,
              case .object(let structured)? = result["structuredContent"]
        else {
            throw WireShapeError.noStructuredContent
        }
        return structured
    }

    private enum WireShapeError: Error { case noStructuredContent }

    // MARK: - The assertion every table runs

    /// What every enumerating test asserts, in one place: the exact code, the exact retryable, a
    /// non-empty hint, the DEC-20 spelling of the case name, and — the reverse direction — that no
    /// two cases in the type share a code. `exemptFromSpelling` is for the one case whose code is
    /// not its own name's spelling: `cooperationRefused` carries its cause, so its code *is* the
    /// cause's code — see the delegation test.
    private func assertClassified<Failure: Error>(
        _ table: [(error: Failure, name: String, code: String, retryable: Bool)],
        exemptFromSpelling: Set<String> = []
    ) {
        for entry in table {
            let failure = AgentSurfaceHost.toolFailure(for: entry.error)
            #expect(failure.code == entry.code, "\(entry.error): code \(failure.code), expected \(entry.code)")
            #expect(failure.retryable == entry.retryable,
                    "\(entry.error): retryable \(failure.retryable), expected \(entry.retryable)")
            #expect(!failure.hint.isEmpty, "\(entry.error): a case with no hint is a case a caller cannot act on")
            if !exemptFromSpelling.contains(entry.name) {
                #expect(failure.code == snakeCase(entry.name),
                        "\(entry.code) is not the snake_case spelling of \(entry.name) (DEC-20)")
            }
        }
        #expect(Set(table.map(\.code)).count == table.count,
                "two cases share a code; the code → case direction would be ambiguous")
    }

    /// `camelCase` → `snake_case`, the DEC-20 rule, so a boundary goes before every capital that
    /// follows a lowercase or a digit, or that starts a capital run followed by a lowercase —
    /// `notAnID` becomes `not_an_id` and `notAPage` becomes `not_a_page`.
    private func snakeCase(_ name: String) -> String {
        var result = ""
        let characters = Array(name)
        for (index, character) in characters.enumerated() {
            if character.isUppercase, index > 0 {
                let previous = characters[index - 1]
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                let startsNewWord = previous.isLowercase || previous.isNumber
                    || (previous.isUppercase && next?.isLowercase == true)
                if startsNewWord { result += "_" }
            }
            result += character.lowercased()
        }
        return result
    }
}
