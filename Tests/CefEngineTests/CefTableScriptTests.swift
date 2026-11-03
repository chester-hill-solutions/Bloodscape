import EngineBridge
import JavaScriptCore
import Testing

@testable import CefEngine

/// The table script, run against a small hand-built DOM.
///
/// JavaScriptCore is enough for the script half: what must not drift is *which* rows a read selects,
/// where the headers come from, and where `next_offset` lands. Those are the properties
/// `FIELD-NOTES-12.md` §4 is about — a `tfoot` row is the first child of *its* parent, so a
/// document-wide selector cannot tell it from a data row — and they are decided entirely in the
/// script. CEF delivery is verified live.
///
/// The fixture is a **table**, not a generic element, because the script's row rule is about parents:
/// a `tbody` whose children are `tr`s, a `tfoot` whose children are `tr`s, and a header row inside the
/// body are three different parents, which is the whole point.
@MainActor
@Suite("Table script")
struct CefTableScriptTests {

    // MARK: The fixture

    /// A context with the globals the shared element helpers need, and a document the test fills in.
    private func context() throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        var window = this;
        var reports = [];
        var console = { log: function (text) { reports.push(text); } };
        // UTF-8 bytes without a real TextEncoder: `unescape(encodeURIComponent(..))` yields one
        // character per byte, so its length *is* the byte count.
        var TextEncoder = function () {};
        TextEncoder.prototype.encode = function (s) {
          return { length: unescape(encodeURIComponent(String(s))).length };
        };
        window.TextEncoder = TextEncoder;
        var generation = 0;
        window.crypto = { randomUUID: function () { return 'document-' + (++generation); } };
        window.getComputedStyle = function (el) {
          return el.style || { visibility: 'visible', display: 'block', opacity: '1' };
        };

        function makeNode(tag, options) {
          options = options || {};
          var node = {
            tagName: String(tag).toUpperCase(),
            attrs: options.attrs || {},
            children: options.kids || [],
            innerText: options.text === undefined ? '' : options.text,
            isConnected: true,
            getAttribute: function (key) {
              return Object.prototype.hasOwnProperty.call(this.attrs, key) ? String(this.attrs[key]) : null;
            },
            setAttribute: function (key, value) { this.attrs[key] = value; },
            getBoundingClientRect: function () { return { left: 0, top: 0, width: 10, height: 10 }; },
            // The row filter is the only selector the script applies with `matches`, so the fixture
            // answers exactly two: `.skip` (a real match) and `.not(` (the page's parser refusing).
            matches: function (selector) {
              if (selector === '.not(') throw new Error('invalid selector');
              if (selector === '.skip') return this.attrs.skip === '1';
              return true;
            }
          };
          for (var i = 0; i < node.children.length; i++) node.children[i].parentElement = node;
          return node;
        }

        function makeCell(spec) {
          var attrs = {};
          if (spec.rowspan !== undefined) attrs.rowspan = spec.rowspan;
          if (spec.colspan !== undefined) attrs.colspan = spec.colspan;
          if (spec.skip) attrs.skip = '1';
          return makeNode(spec.th ? 'th' : 'td', { text: spec.text, attrs: attrs });
        }

        function makeRow(cells, options) {
          var attrs = {};
          if (options && options.skip) attrs.skip = '1';
          return makeNode('tr', { kids: cells.map(makeCell), attrs: attrs });
        }

        function makeSection(tag, rows) {
          return makeNode(tag, {
            kids: rows.map(function (row) {
              // A row is either a list of cells or `{ cells: [...], skip: true }`; `skip` is the row
              // attribute the fixture's `matches` understands, and it belongs to the `tr`.
              return Array.isArray(row) ? makeRow(row) : makeRow(row.cells, row);
            })
          });
        }

        /// `parts` is `{ head: [[cell]], body: [[cell]], foot: [[cell]] }`, every part optional.
        function makeTable(parts) {
          var head = parts.head ? makeSection('thead', parts.head) : null;
          var body = makeSection('tbody', parts.body || []);
          var foot = parts.foot ? makeSection('tfoot', parts.foot) : null;
          var kids = [];
          if (head) kids.push(head);
          kids.push(body);
          if (foot) kids.push(foot);
          var table = makeNode('table', { kids: kids });
          table.tBodies = [body];
          table.querySelectorAll = function (selector) {
            if (selector !== 'thead th' || !head) return [];
            var cells = [];
            for (var i = 0; i < head.children.length; i++) {
              cells = cells.concat(head.children[i].children);
            }
            return cells;
          };
          return table;
        }

        function makeDocument(tables, others) {
          var doc = {};
          doc.tables = tables || [];
          doc.others = others || {};
          doc.querySelector = function (selector) {
            if (selector === 'table') return doc.tables.length ? doc.tables[0] : null;
            if (selector === '.not(') throw new Error('invalid selector');
            if (Object.prototype.hasOwnProperty.call(doc.others, selector)) return doc.others[selector];
            return null;
          };
          doc.querySelectorAll = function () { return []; };
          doc.elementFromPoint = function () { return null; };
          return doc;
        }

        var document = makeDocument();
        """)
        try #require(context.exception == nil, "the DOM fixture must initialize")
        return context
    }

    /// Reads once and returns the parsed table, failing loudly if the script threw or did not report.
    private func read(_ context: JSContext, _ query: EngineTableQuery) throws -> EngineTable {
        context.evaluateScript(CefInjectedScripts.tableScript(nonce: "table", query: query))
        try #require(context.exception?.toString() == nil, "the script must not throw")
        let message = try #require(context.evaluateScript("reports.pop()")?.toString(), "the script must report")
        return try #require(EngineTableReport.parse(message)).table
    }

    /// The cell texts of one row, which is what a caller compares.
    private func texts(_ row: [EngineTable.Cell]) -> [String] { row.map(\.text) }

    // MARK: Row selection — the same-`tbody` rule

    /// `FIELD-NOTES-12.md` §4: a footer row is a `tr` like any other, and it is the first child of *its*
    /// parent, so no positional selector can tell it from a data row. The read can, because a data row's
    /// parent is the table's `tbody` — and that is the only rule this test needs to pin.
    @Test("a tfoot total is never returned as a data row")
    func tfootIsExcluded() throws {
        let context = try context()
        context.evaluateScript("""
        document = makeDocument([makeTable({
          head: [[{ text: 'Name' }, { text: 'Qty' }]],
          body: [[{ text: 'Apples' }, { text: '3' }], [{ text: 'Pears' }, { text: '4' }]],
          foot: [[{ text: 'Total' }, { text: '7' }]]
        })]);
        """)

        let table = try read(context, EngineTableQuery(limit: 100))

        #expect(table.status == .ok)
        #expect(table.rowCount == 2, "the footer is not a data row")
        #expect(table.rows.map { texts($0) } == [["Apples", "3"], ["Pears", "4"]])
        #expect(!table.rows.joined().contains { $0.text == "Total" }, "the footer total must not appear as data")
    }

    /// The row filter is applied with `Element.matches` to the rows that survived the `tbody` rule, so
    /// a selector that would match the footer row in a document-wide search cannot reach it here.
    @Test("a row selector filters data rows only, never a footer")
    func rowSelectorCannotReachTheFooter() throws {
        let context = try context()
        context.evaluateScript("""
        document = makeDocument([makeTable({
          body: [{ cells: [{ text: 'keep' }], skip: true }, [{ text: 'drop' }]],
          foot: [{ cells: [{ text: 'footer' }], skip: true }]
        })]);
        """)

        let table = try read(context, EngineTableQuery(rowSelector: ".skip", limit: 100))

        #expect(table.rows.map { texts($0) } == [["keep"]], "the matching footer row is still not a data row")
        #expect(table.rowCount == 1)
    }

    // MARK: Headers

    @Test("headers come from thead th")
    func headersComeFromThead() throws {
        let context = try context()
        context.evaluateScript("""
        document = makeDocument([makeTable({
          head: [[{ text: 'Name' }, { text: ' Qty ' }]],
          body: [[{ text: 'Apples' }, { text: '3' }]]
        })]);
        """)

        let table = try read(context, EngineTableQuery())

        #expect(table.headers == ["Name", "Qty"], "a header is whitespace-collapsed like any other cell")
        #expect(table.rowCount == 1, "the header row is not data")
    }

    /// A table with no `thead` declares its headers inline, and the fallback row *is* the headers — it
    /// is not returned as a row as well. Counting it twice is the failure this read exists to remove.
    @Test("headers fall back to the first row's th cells, and that row is not also data")
    func headersFallBackToTheFirstRow() throws {
        let context = try context()
        context.evaluateScript("""
        document = makeDocument([makeTable({
          body: [
            [{ text: 'Name', th: true }, { text: 'Qty', th: true }],
            [{ text: 'Apples' }, { text: '3' }]
          ]
        })]);
        """)

        let table = try read(context, EngineTableQuery())

        #expect(table.headers == ["Name", "Qty"])
        #expect(table.rowCount == 1, "the header row is headers, not data")
        #expect(table.rows.map { texts($0) } == [["Apples", "3"]])
    }

    /// A row-header row (`<th>Total</th><td>5</td>`) is data with a header cell, not a header row.
    /// Consuming it would silently drop a row, which is worse than reporting no headers.
    @Test("a row-header row is data, not headers")
    func rowHeaderRowIsData() throws {
        let context = try context()
        context.evaluateScript("""
        document = makeDocument([makeTable({
          body: [
            [{ text: 'Total', th: true }, { text: '5' }],
            [{ text: 'Apples' }, { text: '3' }]
          ]
        })]);
        """)

        let table = try read(context, EngineTableQuery())

        #expect(table.headers.isEmpty, "only a row whose every cell is a th is a header row")
        #expect(table.rowCount == 2)
        #expect(table.rows.first.map(texts) == ["Total", "5"])
    }

    // MARK: Spans

    @Test("rowspan and colspan come back as the page's integers")
    func spansArePreserved() throws {
        let context = try context()
        context.evaluateScript("""
        document = makeDocument([makeTable({
          body: [
            [{ text: 'merged', rowspan: 2, colspan: 3 }, { text: 'plain' }],
            [{ text: 'below' }]
          ]
        })]);
        """)

        let table = try read(context, EngineTableQuery())

        #expect(table.rows[0][0].rowspan == 2)
        #expect(table.rows[0][0].colspan == 3)
        #expect(table.rows[0][1].rowspan == 1, "an absent span is the HTML default of 1, not 0")
        #expect(table.rows[0][1].colspan == 1)
    }

    /// A span that crosses the page boundary belongs to the row that **starts** it. The read does not
    /// expand spans into a grid, so the row carrying `rowspan: 5` is returned whole and the rows it
    /// covers are simply not part of this page.
    @Test("a span crossing the boundary is returned with the row that starts it")
    func aCrossingSpanIsReturnedWithItsStartingRow() throws {
        let context = try context()
        context.evaluateScript("""
        document = makeDocument([makeTable({
          body: [
            [{ text: 'first' }],
            [{ text: 'spanning', rowspan: 5 }],
            [{ text: 'third' }]
          ]
        })]);
        """)

        let first = try read(context, EngineTableQuery(offset: 0, limit: 2))
        #expect(first.rows.count == 2)
        #expect(first.rows[1][0].text == "spanning")
        #expect(first.rows[1][0].rowspan == 5, "the span travels with the row that starts it")
        #expect(first.nextOffset == 2, "the page ends on a row start, not inside the span")
        #expect(first.isTruncated)

        let second = try read(context, EngineTableQuery(offset: first.nextOffset, limit: 2))
        #expect(second.rows.map { texts($0) } == [["third"]])
        #expect(second.nextOffset == 3)
        #expect(!second.isTruncated)
    }

    // MARK: The boundary

    /// The exact boundary: a partial row is never returned, and `next_offset` always lands on a row
    /// start. Ten rows read three at a time must concatenate to the whole table with nothing lost.
    @Test("pages land on row starts and concatenate to the whole table")
    func pagesLandOnRowStarts() throws {
        let context = try context()
        context.evaluateScript("""
        var rows = [];
        for (var i = 0; i < 10; i++) rows.push([{ text: 'row-' + i }]);
        document = makeDocument([makeTable({ body: rows })]);
        """)

        var collected: [[String]] = []
        var offset = 0
        var sizes: [Int] = []
        while true {
            let page = try read(context, EngineTableQuery(offset: offset, limit: 3))
            sizes.append(page.rows.count)
            collected.append(contentsOf: page.rows.map { texts($0) })
            #expect(page.nextOffset == offset + page.rows.count, "the cursor advances by whole rows only")
            if !page.isTruncated { break }
            offset = page.nextOffset
        }

        #expect(sizes == [3, 3, 3, 1])
        #expect(collected == (0..<10).map { ["row-\($0)"] })
    }

    /// The fixture the spec names: 1 000 rows, ten calls of 100, and the concatenation is asserted to be
    /// the **whole** expected sequence — not just the counts. A dropped row and a duplicated row both
    /// pass a count assertion, which is why this one compares the sequence.
    @Test("a thousand-row table pages in ten calls with no dropped or repeated row")
    func thousandRowsPageExactly() throws {
        let context = try context()
        context.evaluateScript("""
        var rows = [];
        for (var i = 0; i < 1000; i++) rows.push([{ text: 'row-' + i }, { text: String(i) }]);
        document = makeDocument([makeTable({
          head: [[{ text: 'Name' }, { text: 'Value' }]],
          body: rows,
          foot: [[{ text: 'Total' }, { text: '499500' }]]
        })]);
        """)

        var collected: [[String]] = []
        var offset = 0
        var calls = 0
        while true {
            let page = try read(context, EngineTableQuery(offset: offset, limit: 100))
            calls += 1
            #expect(page.rowCount == 1000, "the footer is not counted, on any page")
            collected.append(contentsOf: page.rows.map { texts($0) })
            if !page.isTruncated { break }
            offset = page.nextOffset
        }

        #expect(calls == 10, "a thousand rows at 100 a page is ten calls")
        #expect(collected == (0..<1000).map { ["row-\($0)", String($0)] }, "every row exactly once, in order")
    }

    // MARK: The byte budget

    /// The cap belongs where the DOM is walked. A row that does not fit the remaining budget is not
    /// returned at all — half a row is never a row — and the cursor stays on the next row's start.
    @Test("the byte budget stops the read on a row boundary and says where to resume")
    func byteBudgetStopsOnARowBoundary() throws {
        let context = try context()
        context.evaluateScript("""
        var rows = [];
        for (var i = 0; i < 50; i++) rows.push([{ text: 'row-' + i }, { text: new Array(80).join('x') }]);
        document = makeDocument([makeTable({ body: rows })]);
        """)

        // Big enough for a few rows, far too small for fifty.
        let page = try read(context, EngineTableQuery(limit: 50, maxBytes: 2_000))

        #expect(page.rows.count > 0, "the first row is always returned, or a caller could never progress")
        #expect(page.rows.count < 50, "the budget has to stop the walk")
        #expect(page.nextOffset == page.rows.count)
        #expect(page.isTruncated)
        #expect(page.rowCount == 50)
    }

    /// One row larger than the whole budget must still make progress: returning nothing would leave
    /// `next_offset` where it was and a paging caller would loop on the same offset forever.
    @Test("a single row larger than the budget is still returned, so the cursor advances")
    func anOversizedRowStillAdvancesTheCursor() throws {
        let context = try context()
        context.evaluateScript("""
        document = makeDocument([makeTable({ body: [
          [{ text: new Array(5000).join('x') }],
          [{ text: 'second' }]
        ] })]);
        """)

        let page = try read(context, EngineTableQuery(limit: 10, maxBytes: 128))

        #expect(page.rows.count == 1)
        #expect(page.nextOffset == 1, "progress is the one thing the budget may not take away")
        #expect(page.isTruncated)
    }

    /// A cell longer than the ceiling is cut there, so one cell cannot decide the size of the read.
    @Test("a cell's text is capped at the cell ceiling")
    func aCellIsCapped() throws {
        let context = try context()
        context.evaluateScript("""
        document = makeDocument([makeTable({ body: [[{ text: new Array(20000).join('y') }]] })]);
        """)

        let page = try read(context, EngineTableQuery())

        #expect(page.rows[0][0].text.count == EngineTable.cellCharacterLimit)
    }

    /// The cut must not land **inside** a surrogate pair: a lone high surrogate is not text, and a JSON
    /// body carrying one may not decode — which would turn one long cell into a read that never answers.
    /// The same care `capByBytes` takes with a half character.
    @Test("the cell cap never splits a character in half")
    func theCellCapDoesNotSplitACharacter() throws {
        let context = try context()
        // 8 191 ASCII characters then an emoji, whose UTF-16 pair straddles the 8 192-unit ceiling.
        context.evaluateScript("""
        var text = new Array(8192).join('a') + '\\uD83D\\uDE00';
        document = makeDocument([makeTable({ body: [[{ text: text }]] })]);
        """)

        let page = try read(context, EngineTableQuery())

        let cell = page.rows[0][0].text
        #expect(!cell.contains("\u{FFFD}"), "a replacement character means the body was repaired, not read")
        #expect(cell.count == EngineTable.cellCharacterLimit - 1, "the unpaired half is dropped, not kept")
    }

    // MARK: Refusals — three facts, three statuses, all valid JSON

    @Test("a selector that matches nothing is noSuchTable")
    func missingTableIsItsOwnStatus() throws {
        let context = try context()
        context.evaluateScript("document = makeDocument([]);")

        let table = try read(context, EngineTableQuery(selector: "#grid"))

        #expect(table.status == .noSuchTable)
        #expect(table.rows.isEmpty)
    }

    @Test("a selector that matches something which is not a table is notATable")
    func aNonTableIsItsOwnStatus() throws {
        let context = try context()
        context.evaluateScript("""
        document = makeDocument([], { '#card': makeNode('div', { text: 'not a table' }) });
        """)

        let table = try read(context, EngineTableQuery(selector: "#card"))

        #expect(table.status == .notATable)
    }

    @Test("an invalid selector is reported, and the generation still rides the refusal")
    func anInvalidSelectorIsReported() throws {
        let context = try context()
        context.evaluateScript("""
        document = makeDocument([makeTable({ body: [[{ text: 'x' }]] })]);
        window.__crabMutationGen = 9;
        """)

        let table = try read(context, EngineTableQuery(selector: ".not("))

        #expect(table.status == .invalidSelector)
        #expect(table.mutationGen == 9, "a refusal is still a poll: the settle loop reads every report")
    }

    @Test("an invalid row selector is a refusal, not an empty table")
    func anInvalidRowSelectorIsReported() throws {
        let context = try context()
        context.evaluateScript("document = makeDocument([makeTable({ body: [[{ text: 'x' }]] })]);")

        let table = try read(context, EngineTableQuery(rowSelector: ".not("))

        #expect(table.status == .invalidSelector)
        #expect(table.rows.isEmpty)
    }

    // MARK: Row handles

    @Test("row handles are minted for returned rows only, and only when asked for")
    func rowHandlesAreOptionalAndAligned() throws {
        let context = try context()
        context.evaluateScript("""
        document = makeDocument([makeTable({ body: [
          [{ text: 'a' }], [{ text: 'b' }], [{ text: 'c' }]
        ] })]);
        """)

        let without = try read(context, EngineTableQuery(limit: 2))
        #expect(without.rowHandles.isEmpty, "a caller that did not ask gets no handles")

        let withHandles = try read(context, EngineTableQuery(limit: 2, includeRowHandles: true))
        #expect(withHandles.rowHandles.count == withHandles.rows.count)
        #expect(withHandles.rowHandles.allSatisfy { $0.handle.hasPrefix("eh_") })
        #expect(withHandles.rowHandles.first?.frameID == nil, "the engine stamps the frame, not the script")
    }
}
