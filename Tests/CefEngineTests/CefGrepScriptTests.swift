import EngineBridge
import JavaScriptCore
import Testing

@testable import CefEngine

/// The grep script, run against a small hand-built DOM.
///
/// JavaScriptCore is enough for the script half, and the script half is where every property that
/// matters lives: the search runs page-side (so what must not drift is *what the page reports*, not
/// what the host does with it), it is literal, its snippets are bounded, and `total` is the document's
/// count even when the list was cut. Those are exactly the properties a regex engine, an off-by-one in
/// the context cut, or a `break` in the collection loop would break silently — the report would still
/// parse, and the caller would believe it. CEF delivery is verified live.
///
/// The fixture is deliberately a **string**, not a tree: the script reads `innerText` off the body and
/// never walks the DOM, so a fake document that returned one body node is the whole surface it touches.
@MainActor
@Suite("Grep script")
struct CefGrepScriptTests {

    // MARK: The fixture

    /// A context with a document whose body renders `text`.
    private func context(text: String) throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        var window = this;
        var reports = [];
        var console = { log: function (line) { reports.push(line); } };
        // UTF-8 bytes without a real TextEncoder: `unescape(encodeURIComponent(..))` yields one
        // character per byte, so its length *is* the byte count.
        var TextEncoder = function () {};
        TextEncoder.prototype.encode = function (s) {
          return { length: unescape(encodeURIComponent(String(s))).length };
        };
        window.TextEncoder = TextEncoder;
        var body = { innerText: \(CefInjectedScripts.jsStringLiteral(text)) };
        var document = { body: body, documentElement: body };
        """)
        try #require(context.exception == nil, "the DOM fixture must initialize")
        return context
    }

    /// Runs the script once and returns the parsed answer, failing loudly if it threw or did not report.
    private func read(
        _ context: JSContext,
        _ query: String,
        maxMatches: Int = 20,
        maxBytes: Int = EngineGrep.bodyByteLimit
    ) throws -> EngineGrep {
        context.evaluateScript(
            CefInjectedScripts.grepPageScript(
                nonce: "grep",
                query: EngineGrepQuery(query: query, maxMatches: maxMatches, maxBytes: maxBytes)
            )
        )
        try #require(context.exception?.toString() == nil, "the script must not throw")
        let message = try #require(context.evaluateScript("reports.pop()")?.toString(), "the script must report")
        return try #require(EngineGrepReport.parse(message)).grep
    }

    // MARK: Literal matching

    @Test("every occurrence is found, in document order, with the query as the match")
    func findsEveryOccurrence() throws {
        let context = try context(text: "alpha beta alpha gamma alpha")
        let grep = try read(context, "alpha")
        #expect(grep.matches.count == 3)
        #expect(grep.total == 3)
        #expect(grep.isTruncated == false)
        #expect(grep.matches.allSatisfy { $0.match == "alpha" })
        #expect(grep.matches[0].before.isEmpty)
        #expect(grep.matches[0].after.hasPrefix(" beta"))
    }

    /// The whole reason there is no `RegExp` in the script: a query that *looks* like a pattern is a
    /// literal string, and a page that happens to contain it is found by its own characters.
    @Test("a query that looks like a regular expression is matched literally")
    func regexLookingQueryIsLiteral() throws {
        let context = try context(text: "costs $5 (a+)+$ and more (a+)+$ text")
        let grep = try read(context, "(a+)+$")
        #expect(grep.total == 2, "two literal occurrences, not a backtracking pattern")
        #expect(grep.matches.count == 2)
        #expect(grep.matches.allSatisfy { $0.match == "(a+)+$" })

        // And a pattern that would match *everything* as a regex matches nothing as a literal.
        let dots = try read(context, ".*")
        #expect(dots.total == 0, "`.` and `*` are characters here, not operators")
    }

    @Test("matching is case-sensitive, because the search is literal")
    func matchingIsCaseSensitive() throws {
        let context = try context(text: "Alpha alpha ALPHA")
        let grep = try read(context, "alpha")
        #expect(grep.total == 1)
        #expect(grep.matches[0].match == "alpha")
    }

    @Test("a page with no occurrence reports an empty list and a zero count")
    func noMatches() throws {
        let context = try context(text: "nothing to see here")
        let grep = try read(context, "absent")
        #expect(grep.matches.isEmpty)
        #expect(grep.total == 0)
        #expect(grep.isTruncated == false)
    }

    @Test("an empty document and an empty query both answer rather than hang")
    func degenerateInputs() throws {
        let empty = try context(text: "")
        #expect(try read(empty, "anything").total == 0)

        let page = try context(text: "some text")
        let blank = try read(page, "")
        #expect(blank.total == 0, "an empty needle would match at every position; it is refused by reporting nothing")
    }

    // MARK: Context bounding

    @Test("context is bounded on both sides, at the declared character limit")
    func contextIsBounded() throws {
        let long = String(repeating: "a", count: 500) + "NEEDLE" + String(repeating: "b", count: 500)
        let context = try context(text: long)
        let grep = try read(context, "NEEDLE")
        let match = try #require(grep.matches.first)
        #expect(match.before.count == EngineGrep.contextCharacterLimit, "the left context is cut at the bound")
        #expect(match.after.count == EngineGrep.contextCharacterLimit, "and so is the right")
        #expect(match.before.allSatisfy { $0 == "a" })
        #expect(match.after.allSatisfy { $0 == "b" })
    }

    @Test("a match near either edge returns the context that exists, not padding")
    func contextAtTheEdges() throws {
        let context = try context(text: "short NEEDLE tail")
        let match = try #require(try read(context, "NEEDLE").matches.first)
        #expect(match.before == "short ")
        #expect(match.after == " tail")
    }

    /// Whitespace is collapsed before the search, so a phrase the page broke across lines is found —
    /// and a query containing the newline it was broken at is not, because no newline survives.
    @Test("page whitespace is collapsed before the search")
    func whitespaceIsCollapsed() throws {
        let context = try context(text: "line one\n\n  line   two")
        #expect(try read(context, "one line two").total == 1, "the collapsed text joins the lines")
        #expect(try read(context, "one\n\n  line").total == 0, "a newline in the query matches nothing")
        #expect(try read(context, "line   two").total == 0, "nor does a run of spaces")
        #expect(try read(context, "line two").total == 1)
    }

    // MARK: The bounds that cut the list

    @Test("max_matches cuts the list while total stays the document's count")
    func maxMatchesCutsTheListButNotTheCount() throws {
        let context = try context(text: Array(repeating: "hit", count: 9).joined(separator: " "))
        let grep = try read(context, "hit", maxMatches: 2)
        #expect(grep.matches.count == 2)
        #expect(grep.total == 9, "the count is what makes a cut list actionable")
        #expect(grep.isTruncated)
    }

    @Test("exactly max_matches occurrences is not truncation")
    func exactFitIsNotTruncation() throws {
        let context = try context(text: "hit hit hit")
        let grep = try read(context, "hit", maxMatches: 3)
        #expect(grep.matches.count == 3)
        #expect(grep.total == 3)
        #expect(grep.isTruncated == false, "a list that fits its bound is not a prefix of anything")
    }

    /// The body budget is the backstop against a pathological page. It stops the *collection* and not
    /// the count: a caller told "1 of 9" can ask for a file; a caller told "1 of 1" cannot.
    @Test("the body budget stops collection without stopping the count")
    func bodyBudgetStopsCollectionOnly() throws {
        let context = try context(text: Array(repeating: "hit", count: 9).joined(separator: " "))
        let grep = try read(context, "hit", maxMatches: 50, maxBytes: 64)
        #expect(grep.matches.count < 9, "the budget must actually bite")
        #expect(grep.total == 9, "the count is unaffected by the budget")
        #expect(grep.isTruncated)
    }

    /// One long match cannot decide the shape of the read: the context is capped, so 50 matches of a
    /// long query still produce a bounded body rather than a copy of the page.
    @Test("a long query is returned whole, but its context is still capped")
    func longQueryKeepsItsBoundedContext() throws {
        let query = String(repeating: "q", count: 1_000)
        let context = try context(text: "head " + query + " tail")
        let grep = try read(context, query)
        let match = try #require(grep.matches.first)
        #expect(match.match.count == 1_000)
        #expect(match.before == "head ")
        #expect(match.after == " tail")
    }

    /// Matches are found by advancing past the whole needle, so overlapping occurrences are not
    /// reported twice — the same rule a person's own editor search follows.
    @Test("overlapping occurrences are counted once")
    func overlappingOccurrencesAreNotDoubleCounted() throws {
        let context = try context(text: "aaaa")
        let grep = try read(context, "aa")
        #expect(grep.total == 2, "advance by the whole needle: positions 0 and 2, not 0, 1, 2")
    }
}
