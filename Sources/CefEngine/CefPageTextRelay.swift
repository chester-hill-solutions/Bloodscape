import EngineBridge
import Foundation

/// Carries a page's text back to the call that asked for it.
///
/// ### Why this exists, and why it is not the JS bridge
///
/// The settled plan for the read verb was CefSwift's JS bridge (`window.cefSwift.invoke` →
/// `cefswift://bridge/<name>`), and it was measured in this build to be **unusable for our tabs**:
///
///   * the bridge registers its scheme handler with the *global* factory function
///     (`CefRuntime.swift:222`), while our tabs are created with a per-profile
///     `cef_request_context_t` (`CefProfile.swift:128`);
///   * CEF does not lend a global factory to a custom request context, so the scheme is unreachable
///     from any page of ours. Measured, both ways, in one run: the same
///     `fetch('cefswift://bridge/crab_reportPage', …)` returns **200** from a page created in the
///     global context and **`TypeError: Failed to fetch`** from a tab of ours.
///
/// The two other routes are closed as well. `cef_frame_t.get_text` exists in the C API but is
/// unreachable — `CefBrowser.raw` and `withMainFrame` are `private`, and `cef_string_visitor_t` has no
/// Swift wrapper — so reaching it would mean patching a dependency, which is re-resolved away. CDP
/// would work but is **off by default** by design (`AGENT-SURFACE.md` §7), and a verb that only
/// answers when an opt-in is on is a verb that fails for everyone who did not opt in.
///
/// So the transport is a channel that *every* request context has: the page's **console**. CEF hands
/// `console.log` to the browser-client callback `didReceiveConsoleMessage` — per browser, in any
/// request context, needing no scheme and no fetch — and the tab that owns the browser is the tab the
/// report came from.
///
/// ### A nonce, *and* the browser's own identity
///
/// The channel is one a page can write to itself, so a report has to be recognisable
/// (``EnginePageTextReport/sentinel``) and matched to a read (the nonce). What makes the pair sound is
/// that they do different jobs: the callback arrives on the browser that logged it, so **routing is
/// structural** — a page cannot make its text answer *another tab's* read, because the callback never
/// leaves its own tab — and the nonce then separates the read in flight from a stale report or one a
/// page invented. The matching now applies the second factor at the table too: a report is accepted only
/// when it arrives from the tab the read was issued for, so the cross-tab guarantee no longer rests on the
/// nonce being unguessable alone (`SECURITY-REVIEW.md` SR-4). Either alone would be weaker: a nonce
/// without per-browser delivery would rest entirely on the nonce, and per-browser delivery without a nonce
/// could not tell our report from the page's own console noise.
///
/// ### The cap is applied twice, and every wait ends
///
/// The injected script slices the text before sending it, and ``deliver(_:from:)`` caps what it *accepts*
/// as well. The second is the one that is load-bearing: the script is ours, the body is the page's.
/// And a read whose page never answers, has no page at all, or throws is released by its timeout, with
/// the entry removed at the same moment — a late report must find nothing rather than resume a
/// continuation that has already been resumed.
///
/// The waiting itself — the parked continuation, the timeout race, and the owner check — is
/// ``ConsoleReportRelay``, shared with every other console read; this type supplies the one thing it does
/// differently, the byte cap.
final class CefPageTextRelay: @unchecked Sendable {
    /// The one relay, because the channel is per browser and the reads are per process: a tab finds
    /// its own report by nonce, so there is nothing to partition by and no reason to.
    static let shared = CefPageTextRelay()

    /// The shared machinery, specialised to arrive as a report and be delivered as capped text.
    private let relay = ConsoleReportRelay<EnginePageTextReport, EnginePageText>()

    // MARK: Asking

    /// Declares a nonce as ours, **before** the page is asked to speak, together with the byte budget the
    /// answer will be capped to and the cursor token the caller carried.
    ///
    /// The order is not incidental: a report can arrive the instant the script runs, and a relay that only
    /// started listening afterwards would drop the first report it ever received — which would be the
    /// fastest page, i.e. the small one an agent is most likely to be reading.
    ///
    /// The cap is the transform the shared relay runs **at delivery** (`ConsoleReportRelay`), where the
    /// stored answer is bounded. The page is asked for one more *byte* than the budget, so a report
    /// longer than this is proof the page had more to give.
    ///
    /// The reconstruction below is deliberately explicit about every header field. It is the one place
    /// between the frame parser and `EnginePageText` where a new field would be dropped — and a dropped
    /// `offset`/`mutation_gen` looks exactly like a successful read from the top of the document.
    func expect(_ nonce: String, expectedMutationGen: Int?, maxBytes: Int, from owner: EngineTabID) {
        let acceptBytes = maxBytes + 1
        relay.expect(nonce, from: owner) { report in
            let capped = report.text.utf8.count > acceptBytes
                ? EnginePageTextReport.capByBytes(report.text, maxBytes: acceptBytes)
                : report.text
            return EnginePageTextReport(
                nonce: report.nonce,
                totalBytes: report.totalBytes,
                offset: report.offset,
                mutationGen: report.mutationGen,
                text: capped
            ).result(maxBytes: maxBytes, expectedMutationGen: expectedMutationGen)
        }
    }

    /// Waits for the report, or until `timeout` elapses. `nil` means the page never answered.
    func wait(for nonce: String, timeout: Duration) async -> EnginePageText? {
        await relay.wait(for: nonce, timeout: timeout)
    }

    /// Drops a read, releasing anything parked on it. Idempotent.
    func abandon(_ nonce: String) {
        relay.abandon(nonce)
    }

    // MARK: Answering

    /// Accepts a page's report, if it came from the tab this read was issued for.
    ///
    /// A `false` here is the interesting case: something logged a report for a nonce we never issued, or
    /// issued to a **different tab** (`SECURITY-REVIEW.md` SR-4). Both are answered the same way — the text
    /// is dropped and no waiter is touched.
    @discardableResult
    func deliver(_ report: EnginePageTextReport, from owner: EngineTabID) -> Bool {
        relay.deliver(nonce: report.nonce, from: owner, value: report)
    }
}
