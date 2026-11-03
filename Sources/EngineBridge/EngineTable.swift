import Foundation

/// One table's data rows, as the page reported them, via ``EngineTab/requestTable(_:timeout:)``.
///
/// ### Why this is a value type rather than the bare JSON
///
/// Every field here is page-authored — the header text, the cell text, the spans the page declared —
/// which is why a tool result built from this carries `provenance: pageContent`. `rowCount`,
/// `nextOffset` and `isTruncated` are the **read's** facts, not the page's: they describe where the
/// script stopped walking and where the next call should resume.
///
/// `nextOffset` is the paging token, and it is the one field a caller must not compute for itself.
/// The script is what knows which rows survived the same-`tbody` rule, the optional row selector and
/// the byte budget, so it is the only place that can say where the next read starts without dropping
/// or repeating a row. It always lands on a row start, and `isTruncated` is exactly
/// `nextOffset < rowCount` — "there are more rows" — rather than a second, independent opinion.
///
/// ### The status is a distinguishable fact
///
/// "The selector matched nothing", "the selector matched something that is not a table" and "the page
/// refused the selector" are three answers with three different repairs, so they are three statuses
/// rather than one boolean. A caller told only "failed" would fix the wrong one.
///
/// `Decodable` and deliberately **not** `Encodable`, exactly as ``EngineElementHandles`` is: the page
/// reports this to us, we never send it back, and the coding keys are the agreement between the
/// injected script and ``EngineTableReport`` — the part most likely to break silently.
public struct EngineTable: Sendable, Equatable, Decodable {
    /// The read's own byte budget for the JSON body, applied by the script **as it walks rows**.
    ///
    /// This is the cap the spec says belongs where the DOM is walked rather than in transit, and it
    /// exists because the answer is JSON: cutting a JSON body to a byte budget yields invalid JSON, and
    /// a frame that does not parse is a failure, never a short table. So the script decides, per row,
    /// whether the row fits the remaining budget, and reports `is_truncated`/`next_offset` when it stops
    /// — which a caller can act on, unlike "the transport lost the end".
    ///
    /// 256 KiB is deliberately larger than a page of 100 rows of ordinary cells and far smaller than
    /// what a thousand-row table would build if nothing stopped it (the measured failure this cap is
    /// for). It is a constant rather than an argument: a caller choosing its own memory ceiling is not
    /// a contract this seam can honour, and `limit` is the knob a caller actually wants.
    public static let bodyByteLimit = 262_144

    /// The longest a single cell's text may be, in **characters**, before the script cuts it.
    ///
    /// A cell is a value, not a document. Without this, one `<td>` holding a page of prose would defeat
    /// the row budget: the row would not fit any budget, the read would make no progress, and a caller
    /// paging with `next_offset` would loop on the same offset forever. Eight kilobytes of a cell is
    /// already more prose than a table cell holds in practice, and the cut is what keeps one cell from
    /// deciding the shape of the whole read.
    public static let cellCharacterLimit = 8_192

    /// What the page said about the read, in the vocabulary a caller has to repair against.
    public enum Status: String, Sendable, Decodable {
        /// The table was read; the other fields are the answer.
        case ok
        /// The selector is valid CSS and matches nothing in this document.
        case noSuchTable = "no_such_table"
        /// The selector matched an element that is not a `<table>`, so there are no rows to read.
        case notATable = "not_a_table"
        /// The page's own parser refused the selector, so nothing was searched.
        case invalidSelector = "invalid_selector"
    }

    /// One cell: the text a person would read, and the spans the page declared for it.
    ///
    /// The spans are the page's integers, not a grid this read expanded: a cell with `rowspan: 3` is
    /// returned with the row that **starts** it and never repeated into the rows it covers. A caller
    /// reconstructing a grid has the information; a caller reading row by row is not handed the same
    /// value three times.
    public struct Cell: Sendable, Equatable, Decodable {
        /// The cell's rendered text, whitespace-collapsed, capped at
        /// ``EngineTable/cellCharacterLimit`` characters.
        public var text: String
        /// The page's `rowspan`, or `1` when it declared none.
        ///
        /// `0` is a legal HTML value meaning "to the end of the row group"; it is reported as the page
        /// wrote it rather than guessed at, so it is not confused with the default.
        public var rowspan: Int
        /// The page's `colspan`, or `1` when it declared none.
        public var colspan: Int

        public init(text: String, rowspan: Int = 1, colspan: Int = 1) {
            self.text = text
            self.rowspan = rowspan
            self.colspan = colspan
        }

        /// Hand-written so a report that omits a span — a page that declared none, in an older script —
        /// reads as the HTML default rather than failing the whole body over one cell.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            text = try container.decode(String.self, forKey: .text)
            rowspan = try container.decodeIfPresent(Int.self, forKey: .rowspan) ?? 1
            colspan = try container.decodeIfPresent(Int.self, forKey: .colspan) ?? 1
        }

        enum CodingKeys: String, CodingKey { case text, rowspan, colspan }
    }

    /// One returned row's own address, when the caller asked for row handles.
    ///
    /// The handle is the page's (`eh_*`), minted by the same registry the element read uses, so a row
    /// read here and a row read there are the same node — and `click` resolves it without a second
    /// lookup. `frameID` is stamped by the **engine**, not the script: the script cannot know CEF's
    /// frame id, and without the stamp a click on a handle from a sub-frame re-enters the wrong
    /// document (`CefEngineTab.requestElementHandles` does the same for element handles).
    public struct RowHandle: Sendable, Equatable, Decodable {
        public var handle: String
        /// The frame that owns this handle. `nil` means the top document.
        public var frameID: String?

        public init(handle: String, frameID: String? = nil) {
            self.handle = handle
            self.frameID = frameID
        }

        enum CodingKeys: String, CodingKey {
            case handle
            case frameID = "frame_id"
        }
    }

    /// What the page said about the read. ``Status/ok`` for a table that was read.
    public var status: Status
    /// The header cells, in column order: `thead th`, or the first row's `th` when the table has no
    /// `thead`. Empty for a table that declares no headers at all.
    public var headers: [String]
    /// The data rows returned by this call, each a list of cells in document order.
    public var rows: [[Cell]]
    /// How many data rows the table **has** — not how many were returned.
    ///
    /// The count is what lets `next_offset` mean something: a caller can tell "this is the last page"
    /// from "the budget stopped me" without re-reading.
    public var rowCount: Int
    /// The offset the next call should pass to continue where this one stopped.
    ///
    /// Always a row start, never the middle of a row: the script only advances it for rows it actually
    /// returned. Equal to ``rowCount`` at the end, so `isTruncated` is `nextOffset < rowCount` and the
    /// two can never disagree.
    public var nextOffset: Int
    /// The document's mutation generation as of this read (DEC-21), carried by **every** report
    /// including a refusal: the settle loop treats every report as a poll, so a refusal that stayed
    /// silent about the generation would read as "the document never moved".
    public var mutationGen: Int
    /// Whether more data rows exist than this call returned — because of `limit`, or because the byte
    /// budget ran out.
    public var isTruncated: Bool
    /// One handle per returned row, aligned with ``rows``, when the caller asked for them.
    public var rowHandles: [RowHandle]

    public init(
        status: Status = .ok,
        headers: [String] = [],
        rows: [[Cell]] = [],
        rowCount: Int = 0,
        nextOffset: Int = 0,
        mutationGen: Int = 0,
        isTruncated: Bool = false,
        rowHandles: [RowHandle] = []
    ) {
        self.status = status
        self.headers = headers
        self.rows = rows
        self.rowCount = rowCount
        self.nextOffset = nextOffset
        self.mutationGen = mutationGen
        self.isTruncated = isTruncated
        self.rowHandles = rowHandles
    }

    enum CodingKeys: String, CodingKey {
        case status, headers, rows
        case rowCount = "row_count"
        case nextOffset = "next_offset"
        case mutationGen = "mutation_gen"
        case isTruncated = "truncated"
        case rowHandles = "row_handles"
    }

    /// Hand-written so the additive `status`, `mutation_gen` and `row_handles` keys do not make an
    /// older or partial report fatal — the same rule ``EngineElementHandles`` follows for
    /// `invalid_selector` and `mutation_gen`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = try container.decodeIfPresent(Status.self, forKey: .status) ?? .ok
        headers = try container.decodeIfPresent([String].self, forKey: .headers) ?? []
        rows = try container.decode([[Cell]].self, forKey: .rows)
        rowCount = try container.decode(Int.self, forKey: .rowCount)
        nextOffset = try container.decode(Int.self, forKey: .nextOffset)
        mutationGen = try container.decodeIfPresent(Int.self, forKey: .mutationGen) ?? 0
        isTruncated = try container.decodeIfPresent(Bool.self, forKey: .isTruncated) ?? false
        rowHandles = try container.decodeIfPresent([RowHandle].self, forKey: .rowHandles) ?? []
    }
}

/// One table read's inputs: which document, which table, which rows, and how many.
///
/// A value rather than seven positional parameters, for the reason ``EngineElementQuery`` is one: every
/// caller sets these together, and a future axis should widen this type rather than add an overload
/// matrix to the seam.
public struct EngineTableQuery: Sendable, Equatable {
    /// The document to read; `nil` is the top document.
    public var frameID: String?
    /// The table to read, or `nil` for the document's first `<table>`.
    ///
    /// A selector names **a** table, and the first match in document order is the one read — the same
    /// rule `wait_for_selector` uses. It is matched with the page's own `querySelector`, so validity is
    /// the page's to judge and a refusal comes back as ``EngineTable/Status/invalidSelector``.
    public var selector: String?
    /// A CSS selector matched against each **data row**, not used to search the document.
    ///
    /// `Element.matches` on the rows the same-`tbody` rule already selected is what makes a positional
    /// selector safe here: `tr:nth-child(1)` can only ever name a row inside the table body, so it
    /// cannot reach a `tfoot` row the way a document-wide selector does (`FIELD-NOTES-12.md` §4).
    public var rowSelector: String?
    /// The zero-based index of the first data row to return. Absent in the tool, defaulted here.
    public var offset: Int
    /// How many data rows to return. Bounded by the tool's schema; the script enforces it as written.
    public var limit: Int
    /// Whether each returned row should carry a handle for its `<tr>`.
    public var includeRowHandles: Bool
    /// The byte budget for the JSON body, enforced by the script as it walks rows.
    ///
    /// Defaulted to ``EngineTable/bodyByteLimit`` and not exposed as a tool argument: the cap bounds
    /// *our* walk, not a caller's preference.
    public var maxBytes: Int

    public init(
        frameID: String? = nil,
        selector: String? = nil,
        rowSelector: String? = nil,
        offset: Int = 0,
        limit: Int = 100,
        includeRowHandles: Bool = false,
        maxBytes: Int = EngineTable.bodyByteLimit
    ) {
        self.frameID = frameID
        self.selector = selector
        self.rowSelector = rowSelector
        self.offset = offset
        self.limit = limit
        self.includeRowHandles = includeRowHandles
        self.maxBytes = maxBytes
    }
}

/// The answer to a table read.
///
/// `nil` from ``EngineTab/requestTable(_:timeout:)`` is "the page did not answer". This type separates
/// that from the other answer a backend can honestly give: `.unsupported` is a **capability** answer —
/// this backend cannot read tables at all — and it is deliberately not the same fact as a timeout,
/// because one is repaired by trying again and the other by not asking.
public enum EngineTableRead: Sendable, Equatable {
    case table(EngineTable)
    case unsupported
}

/// A page's report of one table, as the page sends it.
///
/// The transport is one string and the frame is ``EngineConsoleReport``, shared with the other
/// JSON-bodied reads: a sentinel that marks the report as ours, a nonce that ties it to the read, and
/// then the JSON body. What differs is only the body's type, which is why the reports share one framing
/// implementation and each adds only its decode.
///
/// There is no count in the frame and no cap applied here, for the reason recorded on
/// ``EngineElementHandlesReport``: the **script** enforces the bound (row count and bytes) and reports
/// `truncated`/`next_offset` *inside* the JSON, so the body is complete or it is nothing.
public struct EngineTableReport: Sendable, Equatable {
    /// The marker the injected script prefixes its reports with.
    ///
    /// Distinct from every other sentinel — none is a prefix of another — so all the reads share one
    /// console channel without any mistaking another's traffic for its own.
    public static let sentinel = "__crab_table__"

    /// The nonce the read minted, so a report can be matched to the read that asked for it. A stale
    /// report, or one a page invented, carries the wrong nonce and is dropped.
    public var nonce: String
    /// The table the page reported, which parsed in full or not at all.
    public var table: EngineTable

    public init(nonce: String, table: EngineTable) {
        self.nonce = nonce
        self.table = table
    }

    /// Parses one report, or `nil` for anything that is not one of ours. Strict about the frame and the
    /// body, exactly as ``EngineElementHandlesReport/parse(_:)`` is, and for the same reason.
    public static func parse(_ message: String) -> EngineTableReport? {
        guard let frame = EngineConsoleReport.parse(message, sentinel: sentinel) else { return nil }
        return decode(frame)
    }

    /// Decodes the body of a frame that already matched ``sentinel``; see
    /// ``EngineDistilledDOMReport/decode(_:)`` for why this is separate from `parse(_:)`.
    public static func decode(_ frame: EngineConsoleReport) -> EngineTableReport? {
        guard let data = frame.body.data(using: .utf8),
              let table = try? JSONDecoder().decode(EngineTable.self, from: data)
        else { return nil }
        return EngineTableReport(nonce: frame.nonce, table: table)
    }
}
