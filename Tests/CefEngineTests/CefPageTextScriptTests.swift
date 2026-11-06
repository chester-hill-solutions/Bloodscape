import EngineBridge
import JavaScriptCore
import Testing

@testable import CefEngine

/// The page-text script, run against a hand-built document with a byte-accurate encoder/decoder.
///
/// JavaScriptCore has no `TextEncoder`/`TextDecoder`, so the fixture supplies polyfills built on
/// `unescape(encodeURIComponent(…))` and `decodeURIComponent(escape(…))`. That is deliberate: the
/// decoder returns the longest **complete** UTF-8 prefix of a byte window, which is the behaviour
/// `TextDecoder(…, {stream: true})` has and the one the paging arithmetic depends on. A fixture that
/// decoded by code unit would not exercise the bug this test exists for.
///
/// The paging test is the one that matters: a document of em dashes, accented letters and a 4-byte
/// emoji, read four bytes at a time, must concatenate to the original **exactly**, with no `U+FFFD`
/// anywhere and with the final character flushed rather than buffered away.
@MainActor
@Suite("Page text script")
struct CefPageTextScriptTests {

    // MARK: The fixture

    /// A context whose `document.body.innerText` is `text`, and whose generation is `generation`.
    private func context(text: String, generation: Int = 0) throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        var window = this;
        var reports = [];
        var console = { log: function (text) { reports.push(text); } };
        var TextEncoder = function () {};
        TextEncoder.prototype.encode = function (s) {
          var escaped = unescape(encodeURIComponent(String(s)));
          var out = new Uint8Array(escaped.length);
          for (var i = 0; i < escaped.length; i++) out[i] = escaped.charCodeAt(i);
          return out;
        };
        var TextDecoder = function () {};
        TextDecoder.prototype.decode = function (bytes, options) {
          var binary = '';
          for (var i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
          if (binary.length === 0) return '';
          var streaming = options && options.stream;
          // The longest complete UTF-8 prefix: with `stream` the incomplete tail is buffered and
          // re-read from the boundary by the next page. Without `stream` the real decoder repairs
          // that tail with U+FFFD, and this fixture models that so a script that forgets `stream`
          // fails the no-replacement-character assertion.
          var end = binary.length;
          while (end > 0) {
            try {
              var decoded = decodeURIComponent(escape(binary.slice(0, end)));
              return (end < binary.length && !streaming) ? decoded + '\\uFFFD' : decoded;
            } catch (e) { end -= 1; }
          }
          return streaming ? '' : '\\uFFFD';
        };
        window.TextEncoder = TextEncoder;
        window.TextDecoder = TextDecoder;
        window.__crabMutationGen = \(generation);
        document = { body: { innerText: \(CefInjectedScripts.jsStringLiteral(text)) } };
        """)
        return context
    }

    /// A body whose rendered text contains one long `<select>` option list, with just enough DOM
    /// surface for the collapse pass: `querySelectorAll`, `options.length`, `innerText` and `name`.
    private func optionListContext(optionCount: Int) throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        var window = this;
        var reports = [];
        var console = { log: function (text) { reports.push(text); } };
        var TextEncoder = function () {};
        TextEncoder.prototype.encode = function (s) {
          var escaped = unescape(encodeURIComponent(String(s)));
          var out = new Uint8Array(escaped.length);
          for (var i = 0; i < escaped.length; i++) out[i] = escaped.charCodeAt(i);
          return out;
        };
        var TextDecoder = function () {};
        TextDecoder.prototype.decode = function (bytes, options) {
          var binary = '';
          for (var i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
          if (binary.length === 0) return '';
          var streaming = options && options.stream;
          var end = binary.length;
          while (end > 0) {
            try {
              var decoded = decodeURIComponent(escape(binary.slice(0, end)));
              return (end < binary.length && !streaming) ? decoded + '\\uFFFD' : decoded;
            } catch (e) { end -= 1; }
          }
          return streaming ? '' : '\\uFFFD';
        };
        window.TextEncoder = TextEncoder;
        window.TextDecoder = TextDecoder;
        window.__crabMutationGen = 0;
        var options = [];
        for (var i = 0; i < \(optionCount); i++) options.push({});
        var select = {
          options: options,
          innerText: 'US, +1 (United States)\\nCA, +1 (Canada)',
          getAttribute: function (name) { return name === 'name' ? 'country' : null; }
        };
        document = { body: {
          innerText: 'Country Code\\n' + select.innerText + '\\nPhone',
          querySelectorAll: function (selector) { return selector === 'select' ? [select] : []; }
        } };
        """)
        return context
    }

    private func latestReport(_ context: JSContext) throws -> String {
        let reports = try #require(context.objectForKeyedSubscript("reports")?.toArray() as? [String])
        return try #require(reports.last)
    }

    private func read(
        _ context: JSContext,
        offset: Int,
        maxBytes: Int,
        expectedMutationGen: Int? = nil,
        includeOptionLists: Bool = false,
        nonce: String = "n"
    ) throws -> EnginePageTextReport {
        context.evaluateScript(
            CefInjectedScripts.reportScript(
                nonce: nonce,
                offset: offset,
                maxBytes: maxBytes,
                expectedMutationGen: expectedMutationGen,
                includeOptionLists: includeOptionLists
            )
        )
        return try #require(EnginePageTextReport.parse(latestReport(context)))
    }

    // MARK: Paging

    /// Page a document of 2-, 3- and 4-byte characters four bytes at a time. The concatenation must
    /// equal the original exactly — no gap, no repeat, no replacement character — and the cursor must
    /// land on the document's total at the end. The document ends in a 2-byte character on purpose:
    /// a decoder that streamed every window would buffer it and drop it.
    @Test("paging a multi-byte document reconstructs it exactly")
    func pagingReconstructsAMultiByteDocument() throws {
        let text = "Café — déjà vu — über — 日本語 — 😀é"
        let context = try context(text: text)

        var offset = 0
        var assembled = ""
        var pages = 0
        while true {
            let report = try read(context, offset: offset, maxBytes: 4, nonce: "n\(pages)")
            let page = report.result(maxBytes: 4)

            #expect(page.text.contains("\u{FFFD}") == false, "page \(pages) must not contain a replacement character")
            #expect(page.offset == offset, "the page must start where the cursor said it would")
            assembled += page.text
            offset = page.nextOffset
            pages += 1

            if !page.isTruncated { break }
            try #require(pages < 1_000, "the cursor must advance, or the loop never ends")
        }

        #expect(assembled == text, "the pages must concatenate to the original, byte for byte")
        #expect(offset == text.utf8.count, "the last page's next_offset is the document's byte length")
    }

    @Test("an exact fit is not truncation")
    func exactFitIsNotTruncation() throws {
        let context = try context(text: "abcd")
        let report = try read(context, offset: 0, maxBytes: 4)
        let page = report.result(maxBytes: 4)

        #expect(page.text == "abcd")
        #expect(page.isTruncated == false)
        #expect(page.nextOffset == 4)
        #expect(page.status == .end)
    }

    @Test("a read at the total offset returns empty, not truncated")
    func readAtTheTotalOffsetIsEmpty() throws {
        let text = "héllo"
        let context = try context(text: text)
        let total = text.utf8.count
        let report = try read(context, offset: total, maxBytes: 4)
        let page = report.result(maxBytes: 4)

        #expect(page.text == "")
        #expect(page.isTruncated == false)
        #expect(page.nextOffset == total)
        #expect(page.status == .end, "at the end is not an empty page")
    }

    @Test("an empty page reports empty, not the end and not stale")
    func emptyPage() throws {
        let context = try context(text: "")
        let report = try read(context, offset: 0, maxBytes: 8)
        let page = report.result(maxBytes: 8)

        #expect(page.text == "")
        #expect(page.status == .empty)
        #expect(page.staleMutationGen == nil)
    }

    // MARK: The token

    @Test("a stale token reports no text and names the current generation")
    func staleToken() throws {
        let context = try context(text: "hello", generation: 9)
        let report = try read(context, offset: 0, maxBytes: 4, expectedMutationGen: 8)
        let page = report.result(maxBytes: 4, expectedMutationGen: 8)

        #expect(report.text == "", "a stale read must not send a slice of the changed document")
        #expect(report.mutationGen == 9)
        #expect(page.status == .stale)
        #expect(page.staleMutationGen == 9)
        #expect(page.nextOffset == 0, "a moved document restarts at 0")
    }

    @Test("an omitted token is never stale")
    func omittedTokenIsNeverStale() throws {
        let context = try context(text: "hello", generation: 9)
        let report = try read(context, offset: 0, maxBytes: 4)
        let page = report.result(maxBytes: 4, expectedMutationGen: nil)

        #expect(page.staleMutationGen == nil)
        #expect(page.text == "hell")
        #expect(page.mutationGen == 9)
    }

    @Test("a matching token reads normally")
    func matchingTokenReads() throws {
        let context = try context(text: "hello", generation: 9)
        let report = try read(context, offset: 0, maxBytes: 4, expectedMutationGen: 9)
        let page = report.result(maxBytes: 4, expectedMutationGen: 9)

        #expect(page.staleMutationGen == nil)
        #expect(page.text == "hell")
        #expect(page.nextOffset == 4)
    }

    // MARK: Hostile offsets and bodies

    @Test("an offset inside a character advances to the next boundary, never U+FFFD")
    func midCharacterOffsetAdvances() throws {
        // "éa" is C3 A9 61; offset 1 is inside the é.
        let context = try context(text: "éa")
        let report = try read(context, offset: 1, maxBytes: 4)

        #expect(report.offset == 2, "the page reports where it really started")
        #expect(report.text == "a")
        #expect(report.text.contains("\u{FFFD}") == false)
    }

    @Test("a body with colons, newlines and quotes survives the header")
    func bodyWithColonsSurvives() throws {
        let text = "a:b\n\"c\"\n— 12:30"
        let context = try context(text: text)
        let report = try read(context, offset: 0, maxBytes: 100)

        #expect(report.text == text)
        #expect(report.totalBytes == text.utf8.count)
    }

    // MARK: Option lists

    @Test("a long select option list is collapsed by default and included on request")
    func longOptionListIsCollapsed() throws {
        let context = try optionListContext(optionCount: 238)

        let collapsed = try read(context, offset: 0, maxBytes: 1_000).result(maxBytes: 1_000)
        #expect(collapsed.text == "Country Code\n[select country: 238 options collapsed]\nPhone")
        #expect(!collapsed.text.contains("United States"))

        let full = try read(
            context, offset: 0, maxBytes: 1_000, includeOptionLists: true
        ).result(maxBytes: 1_000)
        #expect(full.text == "Country Code\nUS, +1 (United States)\nCA, +1 (Canada)\nPhone")
    }

    @Test("a short select option list is left alone")
    func shortOptionListIsLeftAlone() throws {
        let context = try optionListContext(optionCount: 3)
        let page = try read(context, offset: 0, maxBytes: 1_000).result(maxBytes: 1_000)
        #expect(page.text == "Country Code\nUS, +1 (United States)\nCA, +1 (Canada)\nPhone")
    }

    @Test("the last character of a document is flushed, not buffered away")
    func finalCharacterIsFlushed() throws {
        // "abcé": offset 3 starts the é, and a two-byte budget ends exactly at the document's end,
        // so the decoder must flush the complete final character.
        let context = try context(text: "abcé")
        let report = try read(context, offset: 3, maxBytes: 2)
        let page = report.result(maxBytes: 2)

        #expect(page.text == "é")
        #expect(page.nextOffset == 5)
        #expect(page.isTruncated == false)
    }
}
