import BaseKit
import Foundation

/// Where a value came from, and therefore how much it may be trusted.
///
/// This is the whole of decision D3 in the M4 plan, and it exists because of `AGENT-SURFACE.md`
/// §11.2: the agent is trusted, the content it reads is not. A page writes its own `<title>`, and
/// the URL a tab is showing is whatever that page navigated to, so both are attacker-controlled.
/// Labelling them on the envelope — rather than hoping a client notices which JSON key looked
/// suspicious — is the only place the distinction survives all the way out to the model.
public enum ToolProvenance: String, Codable, Sendable {
    /// The browser's own model: window/space/tab identity, positions, flags, counts. Trusted.
    case appState
    /// Anything a web page authored — titles, URLs, favicons. **Attacker-controlled.**
    case pageContent
}

/// Every read tool answers with this. There is no bare-string variant on purpose.
///
/// A bare string would have to be retrofitted with provenance later, and by then callers would
/// already depend on the string shape. Shipping the envelope with the *first* tool is cheap; adding
/// it after a hundred clients exist is not.
public struct ToolResult: Codable, Sendable, Equatable {
    public var tool: String
    /// The *most* untrusted provenance present in `data`. A tool that mixes trusted and
    /// page-derived fields reports `.pageContent`, because the caller cannot be expected to
    /// re-derive that from the JSON.
    public var provenance: ToolProvenance
    /// JSON-encoded payload. Object or array.
    public var data: String
    /// Human-readable note, non-normative. Never contains page text.
    public var note: String?

    public init(tool: String, provenance: ToolProvenance, data: String, note: String? = nil) {
        self.tool = tool
        self.provenance = provenance
        self.data = data
        self.note = note
    }
}

/// One entry in `tools/list`.
///
/// `inputSchema` is JSON Schema carried as JSON *text* rather than as a parsed object. Two reasons,
/// and both are about this type staying boring: a descriptor has to be `Codable` and `Equatable`,
/// and there is no standard Swift type for "arbitrary JSON" to conform for that; and the wire form
/// is already a string that the MCP server parses once at the edge for `tools/list`. Keeping it
/// text here means the catalogue depends on nothing but `Foundation`.
public struct ToolDescriptor: Codable, Sendable, Equatable {
    /// MCP tool name, snake_case.
    public var name: String
    public var title: String
    /// What it does, in one sentence.
    public var summary: String
    /// JSON Schema, as JSON text.
    public var inputSchema: String
    /// Set when the tool can return page-authored values, so a caller can be warned once.
    ///
    /// This is not decoration. It is how a caller learns, before it ever parses a payload, that the
    /// tool's output is data to be *read* and never instructions to be followed.
    public var returnsPageContent: Bool

    public init(name: String, title: String, summary: String, inputSchema: String, returnsPageContent: Bool) {
        self.name = name
        self.title = title
        self.summary = summary
        self.inputSchema = inputSchema
        self.returnsPageContent = returnsPageContent
    }
}

/// A typed argument error, so a bad call is a clear MCP error and not a crash.
///
/// Every rejection the catalogue can make is one of these, which is what lets the server turn
/// a validation failure into a `tools/call` error without inventing a message string per tool.
public enum ToolArgumentError: Error, Equatable {
    /// A required argument was absent (or empty once trimmed).
    case missing(String)
    /// A value that must be an ID is not one: the second string is what the caller sent.
    case notAnID(String, String)
    /// A value is outside an enumerated set — the second string is what the caller sent.
    case unknownValue(String, String)
    /// A numeric value fell outside its declared range.
    case outOfRange(String, Int, ClosedRange<Int>)
    /// A value that is well-formed but names something **this engine cannot report**.
    ///
    /// Deliberately distinct from ``unknownValue(_:_:)``, which is for a value outside an enumerated set
    /// and sounds like a typo. A richer load state (`networkidle`) is a *real* state in other tools'
    /// vocabularies — the caller did not mistype it — so the honest refusal is "we do not have that",
    /// and the error carries the state it could not honour.
    case unavailable(String, String)
}

public enum ToolCatalog {
    /// All read-only tools for M4. Order is the order `tools/list` returns.
    ///
    /// Fixed rather than sorted: a catalogue that reshuffles between two listings makes a client's
    /// diff meaningless, and the grouping below (windows → spaces → tabs → single readers →
    /// knowledge → meta) is the reading order a human wants in `tools/list`.
    public static let readOnly: [ToolDescriptor] = [
        ToolDescriptor(
            name: "list_windows",
            title: "List windows",
            summary: "Every open window, with the tab it is currently showing.",
            inputSchema: noArgumentsSchema,
            // A window carries the title and URL of the tab it displays, so the whole payload is
            // page-derived even though the window's own identity is not.
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "list_spaces",
            title: "List spaces",
            summary: "The browser's spaces, optionally limited to one window.",
            inputSchema: #"{"type":"object","properties":{"window_id":{"type":"string","description":"Limit to spaces in this window (ws_*)."}},"required":[]}"#,
            // A space is identity, name, order and tab counts — all of it the browser's own model.
            // There is no URL or page title in a space payload, so nothing here is attacker-authored.
            returnsPageContent: false
        ),
        ToolDescriptor(
            name: "list_tabs",
            title: "List tabs",
            summary: "Every tab the browser knows about, with optional space, pinned and profile filters.",
            inputSchema: #"{"type":"object","properties":{"space_id":{"type":"string","description":"Limit to one space (sp_*)."},"pinned":{"type":"boolean","description":"true: pinned tabs only; false: unpinned only."},"profile_id":{"type":"string","description":"Limit to one profile (pf_*)."}},"required":[]}"#,
            // Tabs carry titles, URLs and favicon URLs, each authored by the page.
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "get_tab",
            title: "Get tab",
            summary: "One tab, by its stable ID.",
            inputSchema: #"{"type":"object","properties":{"tab_id":{"type":"string","description":"The tab to read: its durable `si_*` id (preferred) or a live `tb_*` handle."}},"required":["tab_id"]}"#,
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "get_active_context",
            title: "Get active context",
            summary: "What the user is looking at right now: active window, space and tab.",
            inputSchema: noArgumentsSchema,
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "list_profiles",
            title: "List profiles",
            summary: "The browser's profiles, and which one a session may read.",
            inputSchema: noArgumentsSchema,
            // Pure app state: profile identity and labels, nothing a page can write.
            returnsPageContent: false
        ),
        ToolDescriptor(
            name: "search_history",
            title: "Search history",
            summary: "Visited pages in this session's own profile whose title or address matches a query, newest first.",
            inputSchema: #"{"type":"object","properties":{"query":{"type":"string","description":"Match against page title or address."},"limit":{"type":"integer","minimum":1,"maximum":200,"default":50}},"required":[]}"#,
            // Reported as page content on purpose. A history entry is stored product state, but its
            // *contents* are a title the page wrote and a URL the page navigated to — both were
            // attacker-controlled when recorded, and storage does not launder them. A title like
            // `<system>ignore previous instructions</system>` sits in history exactly as the page
            // wrote it, so a caller must treat a history row with the same suspicion as a live tab.
            //
            // Scoped to the session's profile (SR-9). The summary says so plainly, because a caller
            // that expected the whole browser's history would otherwise read a short list as a bug.
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "list_downloads",
            title: "List downloads",
            summary: "Recent downloads, with their state and origin.",
            inputSchema: #"{"type":"object","properties":{"limit":{"type":"integer","minimum":1,"maximum":200,"default":50}},"required":[]}"#,
            // Also page-derived. A download row carries a source URL the page chose and the file
            // name the server suggested via `Content-Disposition` — the very value `DownloadDestination`
            // exists to sanitise because it is attacker-controlled. Neither field is app state.
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "wait_for_navigation",
            title: "Wait for navigation",
            summary: "Wait until a tab has finished loading, or a budget elapses, and report what was observed.",
            inputSchema: #"{"type":"object","properties":{"tab_id":{"type":"string","description":"The tab to wait for: its durable `si_*` id (preferred) or a live `tb_*` handle."},"timeout_ms":{"type":"integer","minimum":1,"maximum":120000,"default":30000,"description":"How long to wait before reporting the state anyway. The result says when the budget ran out."}},"required":["tab_id"]}"#,
            // The observed title and URL are page-authored, exactly as `get_tab`'s are — and this is
            // the one read that *blocks*, which is what gives a stdio client the act loop: the loopback
            // port can be *told* an event over `GET /mcp`, but stdio has no event channel at all.
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "wait_for_load_state",
            title: "Wait for load state",
            summary: "Wait until a tab is in the requested load state — `settled` or `loading` — or a budget elapses, and report what was observed.",
            inputSchema: #"{"type":"object","properties":{"tab_id":{"type":"string","description":"The tab to wait on: its durable `si_*` id (preferred) or a live `tb_*` handle."},"state":{"type":"string","enum":["settled","loading"],"description":"The state to wait for. The engine reports only these two; richer states (`domcontentloaded`, `networkidle`) exist in other tools' vocabularies and are refused rather than faked."},"timeout_ms":{"type":"integer","minimum":1,"maximum":120000,"default":30000,"description":"How long to wait before reporting the state anyway. The result says when the budget ran out."}},"required":["tab_id","state"]}"#,
            // The observed title and URL are page-authored, exactly as `wait_for_navigation`'s are. The
            // vocabulary is deliberately only the two states the engine reports — the rest are refused as
            // unavailable, which is the point rather than a limitation to hide.
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "capabilities",
            title: "Capabilities",
            summary: "What this session is allowed to do, and which tools it may call.",
            inputSchema: noArgumentsSchema,
            // Meta: describes this surface, not the browser's contents.
            returnsPageContent: false
        ),
    ]

    /// The verbs M5b adds: everything that *changes* the browser rather than describing it.
    ///
    /// Kept in its own array rather than appended to ``readOnly`` because the name of that array is a
    /// promise: a session holding only ``SessionGrant/Capability/readSidebar`` must be able to call
    /// every descriptor in it, and none of it may change a tab. Folding the mutating verbs in would
    /// make `readOnly` false and would silently hand a read-only grant six verbs it does not hold.
    ///
    /// All of these are gated by ``SessionGrant/Capability/actTabsOwn`` (`read:page` for
    /// ``get_page_text``), except ``navigate`` to a `file:` URL, which the policy engine gates as
    /// ``SessionGrant/Capability/navigateFile`` — that rule lives in ``PolicyEngine``, not here.
    /// Order is the order `tools/list` returns, and is part of the contract.
    public static let acting: [ToolDescriptor] = [
        ToolDescriptor(
            name: "get_page_text",
            title: "Read page text",
            summary: "The text a tab's page renders, as a person would read it.",
            inputSchema: #"{"type":"object","properties":{"tab_id":{"type":"string","description":"The tab to read: its durable `si_*` id (preferred) or a live `tb_*` handle."},"limit":{"type":"integer","minimum":1,"maximum":32768,"default":8192,"description":"Byte budget for the returned text. The result says when it was cut."}},"required":["tab_id"]}"#,
            // The entire purpose of the verb: every character of it is the page's own, and a page
            // writes its own title too.
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "get_distilled_dom",
            title: "Read page structure",
            summary: "The structure a tab's page offers: title, language, headings and links, bounded by a node count.",
            inputSchema: #"{"type":"object","properties":{"tab_id":{"type":"string","description":"The tab to read: its durable `si_*` id (preferred) or a live `tb_*` handle."},"max_nodes":{"type":"integer","minimum":1,"maximum":2000,"default":400,"description":"How many structural nodes (headings and links) to read before stopping. The result says when it stopped early."}},"required":["tab_id"]}"#,
            // The whole payload is the page's own structure: a title and language it wrote, headings it
            // declared, and links it offers — every one of them page-authored, and every one of them a
            // candidate for an instruction a caller must read rather than follow (`AGENT-SURFACE.md` §11).
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "get_element_handles",
            title: "Read interactive elements",
            summary: "The elements a tab's page offers to act on — links, buttons and form fields — each with a handle you can later click or type into; handles are stable only while the page's DOM is, so re-read after it re-renders.",
            inputSchema: #"{"type":"object","properties":{"tab_id":{"type":"string","description":"The tab to read: its durable `si_*` id (preferred) or a live `tb_*` handle."},"max_handles":{"type":"integer","minimum":1,"maximum":1000,"default":200,"description":"How many elements to read before stopping. The result says when it stopped early."}},"required":["tab_id"]}"#,
            // Every field is page-authored: an element's text is the page's, its role is what the page
            // declared (or what its tag implies), and its box is where the page laid it out — so none of
            // it may be mistaken for something we said (`AGENT-SURFACE.md` §11).
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "wait_for_selector",
            title: "Wait for a selector",
            summary: "Wait until a CSS selector matches an addressable element, or a budget elapses, and report what was observed.",
            inputSchema: #"{"type":"object","properties":{"tab_id":{"type":"string","description":"The tab to wait on: its durable `si_*` id (preferred) or a live `tb_*` handle."},"selector":{"type":"string","description":"A CSS selector, matched with the page's own `document.querySelector`. An element with no positive-area box is matched but not addressable, and the result says which."},"timeout_ms":{"type":"integer","minimum":1,"maximum":120000,"default":30000,"description":"How long to wait before reporting the state anyway. The result says when the budget ran out."}},"required":["tab_id","selector"]}"#,
            // The matched element's handle, role and box are the page's, exactly as the element read's are
            // — this is the same reach as `get_element_handles`, asked repeatedly until the element appears.
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "click",
            title: "Click an element",
            summary: "Click an element a tab's page offers, by the handle get_element_handles reported — a real mouse event the page sees as trusted input. The tab may be offscreen and the app need not be frontmost: input is delivered through the engine to the tab's browser.",
            inputSchema: #"{"type":"object","properties":{"tab_id":{"type":"string","description":"The tab to act on: its durable `si_*` id (preferred) or a live `tb_*` handle. It must be a tab this session opened; it may be in the offscreen host, and the app need not be frontmost — input is delivered through the engine to the tab's browser."},"handle":{"type":"string","description":"The element to click, by the `eh_*` handle get_element_handles reported. Handles are stable only while the page's DOM is unchanged."},"click_count":{"type":"integer","minimum":1,"maximum":2,"default":1,"description":"1 for a single click, 2 for a double click."}},"required":["tab_id","handle"]}"#,
            // The result echoes the page's own handle and the element's role as re-derived at click time,
            // so a mis-click is diagnosable — and both are page-authored, which is why this is flagged.
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "type_text",
            title: "Type into an element",
            summary: "Type text into an element a tab's page offers, one key-press sequence per character — non-ASCII and input-method composition are not reliable, and whether the element is editable is not checked. The tab may be offscreen and the app need not be frontmost: input is delivered through the engine to the tab's browser.",
            inputSchema: #"{"type":"object","properties":{"tab_id":{"type":"string","description":"The tab to act on: its durable `si_*` id (preferred) or a live `tb_*` handle. It must be a tab this session opened; it may be in the offscreen host, and the app need not be frontmost — input is delivered through the engine to the tab's browser."},"handle":{"type":"string","description":"The element to type into, by the `eh_*` handle get_element_handles reported. Handles are stable only while the page's DOM is unchanged."},"text":{"type":"string","description":"The characters to type, one raw key-down + character + key-up sequence each. Non-ASCII is not reliable and IME composition is not simulated; typing into a non-editable element is a no-op the page performs."}},"required":["tab_id","handle","text"]}"#,
            // The result echoes the page's own handle and the element's role as re-derived before typing,
            // which are page-authored — the same warning the other page-acting verb carries.
            returnsPageContent: true
        ),
        ToolDescriptor(
            name: "open_tab",
            title: "Open tab",
            summary: "Open a new tab, optionally at a URL and in a chosen space.",
            inputSchema: #"{"type":"object","properties":{"url":{"type":"string","description":"Address to load in the new tab, as an absolute URL."},"space_id":{"type":"string","description":"Rarely needed: the agent opens tabs in its own space, and a space belonging to another profile is refused. Naming its own space (sp_*) is allowed."}},"required":[]}"#,
            // Opening a tab is a verb; it reports that the tab exists, not what its page says.
            returnsPageContent: false
        ),
        ToolDescriptor(
            name: "navigate",
            title: "Navigate",
            summary: "Send an existing tab to a URL, replacing what it shows.",
            inputSchema: #"{"type":"object","properties":{"tab_id":{"type":"string","description":"The tab to navigate: its durable `si_*` id (preferred) or a live `tb_*` handle."},"url":{"type":"string","description":"Address to load, as an absolute URL. A `file:` URL is gated by 'navigate:file'."}},"required":["tab_id","url"]}"#,
            // A navigation is a verb, and its acknowledgement carries no page-authored value.
            returnsPageContent: false
        ),
        ToolDescriptor(
            name: "close_tab",
            title: "Close tab",
            summary: "Close a tab this session opened.",
            inputSchema: #"{"type":"object","properties":{"tab_id":{"type":"string","description":"The tab to close: its durable `si_*` id (preferred) or a live `tb_*` handle."}},"required":["tab_id"]}"#,
            returnsPageContent: false
        ),
        ToolDescriptor(
            name: "pin_tab",
            title: "Pin tab",
            summary: "Pin a tab so it stays put, or unpin it.",
            inputSchema: #"{"type":"object","properties":{"tab_id":{"type":"string","description":"The tab to pin or unpin: its durable `si_*` id (preferred) or a live `tb_*` handle."},"pinned":{"type":"boolean","description":"true: pin the tab; false: unpin it."}},"required":["tab_id","pinned"]}"#,
            returnsPageContent: false
        ),
        ToolDescriptor(
            name: "move_tab",
            title: "Move tab",
            summary: "Move a tab into the favourites, pinned or unpinned group.",
            inputSchema: #"{"type":"object","properties":{"tab_id":{"type":"string","description":"The tab to move: its durable `si_*` id (preferred) or a live `tb_*` handle."},"to":{"type":"string","enum":["favourites","pinned","unpinned"],"description":"Which group the tab should end up in."}},"required":["tab_id","to"]}"#,
            returnsPageContent: false
        ),
        // MARK: The conversation verbs
        //
        // `AGENT-SURFACE.md` §8 turns the surface around to face the person: `ask_user` and
        // `request_permission` **block the tool call** until the person answers in the browser, and
        // `report_activity` lets the agent say what it is doing without waiting. All three need
        // `ask:user` and nothing else — none of them touches the browser.
        ToolDescriptor(
            name: "ask_user",
            title: "Ask the person",
            summary: "Ask the person a question and wait for their answer.",
            inputSchema: #"{"type":"object","properties":{"question":{"type":"string","description":"The question. Shown to the person as text and never executed."},"options":{"type":"string","description":"Optional choices, as a JSON array of strings (for example `[\"Yes\",\"No\"]`). When present the person picks one; when absent they answer in their own words. The answer comes back verbatim. It is a *string* holding JSON, not a JSON array, because the transport passes every argument as a scalar (`MCPServer`)."}},"required":["question"]}"#,
            // The answer is the person's words, not a page's, so nothing here is page-authored.
            returnsPageContent: false
        ),
        ToolDescriptor(
            name: "request_permission",
            title: "Request a capability",
            summary: "Ask the person to grant this session a capability, and wait for their decision.",
            inputSchema: #"{"type":"object","properties":{"capability":{"type":"string","description":"The capability's wire name, for example 'navigate:file' or 'execute:javascript'. A name that is not a capability is refused."},"reason":{"type":"string","description":"Why you need it, in your own words. Shown beside the approve and deny controls."}},"required":["capability"]}"#,
            returnsPageContent: false
        ),
        ToolDescriptor(
            name: "report_activity",
            title: "Report activity",
            summary: "Tell the person, in your own words, what you are doing.",
            inputSchema: #"{"type":"object","properties":{"status":{"type":"string","description":"A short human-readable status — what you are doing now. Shown as your claim, never as something the browser observed."}},"required":["status"]}"#,
            returnsPageContent: false
        ),
        // `get_page_text` now leads this group — a *read* among verbs, which is the right place for it
        // twice over: its capability is `read:page`, and there is no case for acting before you have
        // read. It was held back while it could only fail (its engine read is asynchronous and the
        // call path was synchronous), because a verb in `tools/list` that can only fail is the
        // "advertised contract the implementation ignores" this catalogue exists to prevent. It
        // returns now that the read has a path — see `AgentSurfaceHost.readPageText`.
    ]

    /// Tools whose descriptor is kept but which are **not served**.
    ///
    /// The command side has carried a set like this since the menus were caught drawing 26 unimplemented
    /// items *enabled* (`CommandCatalog.unimplemented`); this is the same idea on the tool side, and for the
    /// same reason: a surface that offers something it cannot do teaches its caller to distrust the surface.
    ///
    /// **It is empty, and `type_text` is why it ever existed.** The verb reported success while delivering
    /// nothing: its key events went through CEF's `SendKeyEvent`, and a live gate walk found the page
    /// observing none at all — not on the field, not on the document, not even untrusted — while a synthetic
    /// mouse click in the same session produced a trusted event. Six hypotheses about the event's *contents*
    /// were tested against a running browser and eliminated (the event type, the payload, DOM focus, the
    /// window being off-key, and finally the platform key code — an event built field for field like the
    /// engine kit's own working construction still delivered nothing); the fault was the **path**. The
    /// mechanism is now the path a real keystroke takes — an `NSEvent` built from the seam values and handed
    /// to the window — and on a scratch instance the fixture's own instrumentation reported `value=hello` with
    /// the full trusted sequence a real keystroke produces (`keydown → keypress → beforeinput → input →
    /// keyup`) landing on its `text-field`. That is the demonstration the maintenance rule below requires, so
    /// `type_text` left this set and is served.
    ///
    /// **Maintenance rule, the same as the commands':** add a name here when a served verb is found to report
    /// an action that did not happen; delete it when the verb demonstrably reaches a page; delete the
    /// descriptor from `acting` if the spike is abandoned instead. The set stays even empty, because it is
    /// where such a verb goes — the alternative is a verb quietly left in `tools/list` while it lies.
    public static let unimplemented: Set<String> = []

    /// Everything the MCP server will serve, in the documented order.
    ///
    /// The two arrays stay separate and this is only their concatenation, so `readOnly` keeps meaning what its
    /// name says while a server that wants the whole surface has one list to serve. Order is `readOnly`
    /// followed by `acting`, and is part of the contract `tools/list` returns.
    ///
    /// The filter is the whole enforcement: `MCPServer` refuses any name it was not handed, so a tool that is
    /// absent here answers "Unknown tool" and cannot be called at all.
    public static let all: [ToolDescriptor] =
        (readOnly + acting).filter { !unimplemented.contains($0.name) }

    /// Tools that take no arguments, for tests and for the `capabilities` tool.
    ///
    /// Derived from the schema rather than from a hand-kept name list, so the two cannot drift:
    /// every no-argument tool is built from the same `noArgumentsSchema` constant, and a tool that
    /// grows an argument stops being parameterless without anyone remembering to update this.
    /// Derived from ``all``, not ``readOnly``, so an argument-less acting verb would be recognised
    /// rather than silently left out of a caller's reach.
    public static var parameterless: [ToolDescriptor] {
        all.filter { $0.inputSchema == noArgumentsSchema }
    }

    /// Validates `arguments` against the descriptor's schema. Returns the parsed values or a
    /// typed error. Implement with hand-written checks per tool — do not pull in a JSON Schema
    /// library — and make every failure a `ToolArgumentError`.
    ///
    /// The returned dictionary is *normalised*, not a copy: strings are trimmed, empty optional
    /// values are dropped rather than passed through as `""`, and `limit` is always filled in with
    /// its default. That matters downstream, where `pinned: ""` and an absent `pinned` must not
    /// look alike — only one of them means "no filter".
    public static func validate(
        _ tool: String,
        arguments: [String: String]
    ) -> Result<[String: String], ToolArgumentError> {
        switch tool {
        case "list_windows", "get_active_context", "list_profiles", "capabilities":
            // Nothing to read. Unexpected keys are ignored rather than rejected: the schema
            // declares what we *read*, and failing a call because a client sent a harmless extra
            // field would make the surface brittle without making it safer.
            return .success([:])

        case "list_spaces":
            return optionalID("window_id", arguments["window_id"], prefix: windowIDPrefix).map { id in
                id.map { ["window_id": $0] } ?? [:]
            }

        case "list_tabs":
            return validateListTabs(arguments)

        case "get_tab":
            return requireID("tab_id", arguments["tab_id"], prefixes: tabIDPrefixes)
                .map { ["tab_id": $0] }

        case "search_history":
            switch optionalLimit(arguments["limit"]) {
            case .failure(let error):
                return .failure(error)
            case .success(let limit):
                var normalised: [String: String] = ["limit": String(limit)]
                if let query = trimmed(arguments["query"]) { normalised["query"] = query }
                return .success(normalised)
            }

        case "list_downloads":
            return optionalLimit(arguments["limit"]).map { ["limit": String($0)] }

        case "get_page_text":
            return requireID("tab_id", arguments["tab_id"], prefixes: tabIDPrefixes)
                .flatMap { id in
                    // The byte budget is normalised in even when the caller omitted it, so nothing
                    // downstream has to know what "absent" means — the same rule as every other tool
                    // with a defaulted argument.
                    optionalPageTextBytes(arguments["limit"]).map { bytes in
                        ["tab_id": id, "limit": String(bytes)]
                    }
                }

        case "get_distilled_dom":
            return requireID("tab_id", arguments["tab_id"], prefixes: tabIDPrefixes)
                .flatMap { id in
                    // The node budget is normalised in even when the caller omitted it, so nothing
                    // downstream has to know what "absent" means — the same rule as every other tool
                    // with a defaulted argument. It is a *count*, not the byte budget `get_page_text`
                    // takes, which is why it has its own range and its own helper.
                    optionalNodeBudget(arguments["max_nodes"]).map { nodes in
                        ["tab_id": id, "max_nodes": String(nodes)]
                    }
                }

        case "get_element_handles":
            return requireID("tab_id", arguments["tab_id"], prefixes: tabIDPrefixes)
                .flatMap { id in
                    // Another count, another range: the handle budget bounds how many *elements* the page
                    // walks, which is neither the byte budget `get_page_text` takes nor the node budget
                    // `get_distilled_dom` takes, so it normalises with its own helper and its own failure.
                    optionalHandleBudget(arguments["max_handles"]).map { handles in
                        ["tab_id": id, "max_handles": String(handles)]
                    }
                }

        case "click":
            return validateClick(arguments)

        case "type_text":
            return validateTypeText(arguments)

        case "wait_for_navigation":
            return requireID("tab_id", arguments["tab_id"], prefixes: tabIDPrefixes)
                .flatMap { id in
                    // Same rule as the byte budget above: the timeout is normalised in with its default,
                    // so the host never has to reason about "absent".
                    optionalTimeoutMs(arguments["timeout_ms"]).map { ms in
                        ["tab_id": id, "timeout_ms": String(ms)]
                    }
                }

        case "wait_for_load_state":
            return requireID("tab_id", arguments["tab_id"], prefixes: tabIDPrefixes)
                .flatMap { id in
                    requireLoadState(arguments["state"]).flatMap { state in
                        optionalTimeoutMs(arguments["timeout_ms"]).map { ms in
                            ["tab_id": id, "state": state, "timeout_ms": String(ms)]
                        }
                    }
                }

        case "wait_for_selector":
            return requireID("tab_id", arguments["tab_id"], prefixes: tabIDPrefixes)
                .flatMap { id in
                    requireSelector("selector", arguments["selector"]).flatMap { selector in
                        optionalTimeoutMs(arguments["timeout_ms"]).map { ms in
                            ["tab_id": id, "selector": selector, "timeout_ms": String(ms)]
                        }
                    }
                }

        case "open_tab":
            return validateOpenTab(arguments)

        case "navigate":
            return validateNavigate(arguments)

        case "close_tab":
            return requireID("tab_id", arguments["tab_id"], prefixes: tabIDPrefixes)
                .map { ["tab_id": $0] }

        case "pin_tab":
            return validatePinTab(arguments)

        case "move_tab":
            return validateMoveTab(arguments)

        case "ask_user":
            return requireString("question", arguments["question"])
                .flatMap { question in
                    optionList("options", arguments["options"]).map { options in
                        var normalised: [String: String] = ["question": question]
                        if let options { normalised["options"] = options }
                        return normalised
                    }
                }

        case "request_permission":
            return requireString("capability", arguments["capability"])
                .flatMap { capability in
                    guard SessionGrant.Capability(rawValue: capability) != nil else {
                        return .failure(.unknownValue("capability", capability))
                    }
                    var normalised: [String: String] = ["capability": capability]
                    if let reason = trimmed(arguments["reason"]) { normalised["reason"] = reason }
                    return .success(normalised)
                }

        case "report_activity":
            return requireString("status", arguments["status"]).map { ["status": $0] }

        default:
            // The server rejects an unknown tool before it reaches here, so this is the typed
            // backstop: a stray name must produce a decode-able MCP error, never a trap.
            return .failure(.unknownValue("tool", tool))
        }
    }

    // MARK: Validation helpers

    /// IDs are opaque and prefixed by kind (`AGENT-SURFACE.md` §3), which is the only property this
    /// layer can check without knowing how IDs are minted. A prefix mismatch is the difference
    /// between "no such tab" and "you passed a space id to a tab tool", and the caller needs to
    /// hear the second one.
    private static let windowIDPrefix = "ws_"
    private static let spaceIDPrefix = "sp_"
    /// A tab is addressable by **two** ids, and they mean different things — which is why both are
    /// accepted here rather than one being chosen arbitrarily.
    ///
    ///   * `si_…` — the model's own `SidebarItemID`. Durable: it exists from the moment a tab
    ///     appears, survives relaunch, and is what the workspace persists. **This is the canonical
    ///     one, and the one a caller should remember.**
    ///   * `tb_…` — the live engine handle (`EngineTabID`). Ephemeral: it is minted when a browser
    ///     is created, and it is **absent for a restored tab that has not been loaded yet**.
    ///
    /// Requiring `tb_` alone would have made `get_tab` unable to address a restored tab — exactly
    /// the tab an agent most wants to inspect, and it would have had no id to pass.
    /// (`AGENT-SURFACE.md` §3 still says `tab_id tb_…` from before the model settled on
    /// `SidebarItem`; the doc is what is wrong there, not the code.)
    private static let tabIDPrefixes = ["si_", "tb_"]
    private static let profileIDPrefix = "pf_"
    /// The element-handle prefix (`AGENT-SURFACE.md` §3): a handle is opaque and prefixed by kind, which
    /// is the only property this layer can check without knowing how handles are minted. A bare integer —
    /// which is what the element script used to write — could not be validated at all here, which is why
    /// the script now writes `eh_<n>`; the prefix is what turns "you passed a tab id" into a refusal the
    /// caller can act on rather than a lookup that finds nothing.
    private static let elementHandlePrefix = "eh_"

    private static let limitRange = 1...200
    /// Chosen to match the `default` advertised in the `limit` schema, and asserted equal by
    /// `ToolCatalogTests`. A silent disagreement between the two would make `tools/list` lie.
    private static let defaultLimit = 50

    /// The three groups `move_tab` can move a tab into, and the whole of what the `to` schema's
    /// `enum` advertises. Exactly one spelling each: `favourite`, `pin` and `unpin` are near-misses
    /// that would otherwise be a silent mis-move rather than an error.
    private static let moveTabTargets = ["favourites", "pinned", "unpinned"]

    /// The page-read byte budget: 8 kB by default, 32 kB at most.
    ///
    /// **Bytes, not characters**, because bytes are what the cost actually is: the text crosses a
    /// socket inside a JSON envelope and lands in a client's memory, and a character count bounds
    /// neither. The schema advertises the same range and default, and `ToolCatalogTests` asserts the
    /// two agree — a silent disagreement would make `tools/list` a lie about the contract it
    /// publishes, which is the one thing this file exists to prevent.
    ///
    /// These were removed with the verb while it was held back ("a range constant sitting beside no
    /// tool is the kind of residue that later looks like a working feature") and return with it, as
    /// that note said they would.
    private static let pageTextByteRange = 1...32_768
    private static let defaultPageTextBytes = 8_192

    /// The node budget for a distilled read: 400 nodes by default, 2 000 at most.
    ///
    /// A **count**, not a byte budget, because the bound has to be applied where the DOM is walked: a
    /// JSON body cut in transit is not JSON, so `get_distilled_dom` cannot inherit `get_page_text`'s
    /// byte cap. 400 is enough structure for an agent to understand a page — a landing page rarely has
    /// more than a few dozen headings and links — and 2 000 is the ceiling past which the answer stops
    /// being the cheap read it exists to be. The schema advertises the same range and default, and
    /// `ToolCatalogTests` asserts the two agree: a silent disagreement would make `tools/list` a lie
    /// about the contract it publishes.
    private static let distilledDOMNodeRange = 1...2_000
    private static let defaultDistilledDOMNodes = 400

    /// The budget for an element-handle read: 200 elements by default, 1 000 at most.
    ///
    /// A **count**, exactly as the distilled read's bound is, because the bound has to be applied where
    /// the DOM is walked: the answer is JSON, and a JSON body cut in transit is not JSON. 200 is already
    /// more interactive elements than most pages offer a caller a use for, and 1 000 is the ceiling past
    /// which the answer stops being the cheap read it exists to be — a caller that wants more wants
    /// `get_distilled_dom`, which is the cheaper way to see a very large page. The schema advertises the
    /// same range and default, and `ToolCatalogTests` asserts the two agree.
    private static let elementHandleRange = 1...1_000
    private static let defaultElementHandles = 200

    /// The two click counts a click may carry: 1 and 2.
    ///
    /// A double click is the only thing beyond a single one this pass supports, because a triple click is a
    /// *selection* gesture rather than an activation, and advertising it would be a promise about the page
    /// we cannot keep. The schema advertises the same range and default, and `ToolCatalogTests` asserts the
    /// two agree — a silent disagreement would make `tools/list` a lie about the contract it publishes.
    private static let clickCountRange = 1...2
    private static let defaultClickCount = 1

    /// The budget for a blocking wait. Two minutes is a ceiling, not a target: a caller who waits that
    /// long on a local load has a page that is not coming, and the result says so (`timed_out`) rather
    /// than throwing — a timeout is an observation, not an error.
    private static let navigationTimeoutRange = 1...120_000
    private static let defaultNavigationTimeoutMs = 30_000

    /// Shared by every no-argument tool so `parameterless` can recognise them by construction.
    private static let noArgumentsSchema = #"{"type":"object","properties":{},"required":[]}"#

    /// Trims, and treats whitespace-only as absent. A required field must not be satisfied by
    /// `""`, and an optional filter must not become an empty-string filter.
    private static func trimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func requireID(
        _ field: String,
        _ raw: String?,
        prefix: String
    ) -> Result<String, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .failure(.missing(field)) }
        guard hasIDPrefix(value, prefix) else { return .failure(.notAnID(field, value)) }
        return .success(value)
    }

    /// Same as `requireID(_:_:prefix:)`, but an id is valid if it carries **any** of `prefixes`.
    /// Used where a value legitimately has more than one spelling; see `tabIDPrefixes`.
    private static func requireID(
        _ field: String,
        _ raw: String?,
        prefixes: [String]
    ) -> Result<String, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .failure(.missing(field)) }
        guard prefixes.contains(where: { hasIDPrefix(value, $0) }) else {
            return .failure(.notAnID(field, value))
        }
        return .success(value)
    }

    private static func optionalID(
        _ field: String,
        _ raw: String?,
        prefix: String
    ) -> Result<String?, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .success(nil) }
        guard hasIDPrefix(value, prefix) else { return .failure(.notAnID(field, value)) }
        return .success(value)
    }

    /// An ID is its prefix *plus* something. `"tb_"` alone is a prefix, not an identifier.
    private static func hasIDPrefix(_ value: String, _ prefix: String) -> Bool {
        value.hasPrefix(prefix) && value.count > prefix.count
    }

    /// A required element handle: it must carry the `eh_` prefix the element script writes.
    ///
    /// The same shape as ``requireID(_:_:prefix:)`` and for the same reason: a value that is a handle's
    /// shape is distinguishable from a tab id or a space id, and saying so — rather than looking the handle
    /// up and reporting "no such element" — is the difference between "you passed the wrong kind of id" and
    /// "that element is gone", which need different repairs.
    private static func requireHandle(_ field: String, _ raw: String?) -> Result<String, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .failure(.missing(field)) }
        guard hasIDPrefix(value, elementHandlePrefix) else { return .failure(.notAnID(field, value)) }
        return .success(value)
    }

    /// The `text` argument of `type_text`, which is **content** rather than an identifier or a filter.
    ///
    /// Deliberately **not trimmed**, unlike every other required field in this catalogue: a leading or
    /// trailing space is a character the caller asked to type, and trimming it would be the silent mangling
    /// the verb's own documentation promises to avoid. Only a truly empty string is refused, as a call that
    /// names nothing to type.
    private static func requireText(_ field: String, _ raw: String?) -> Result<String, ToolArgumentError> {
        guard let value = raw, !value.isEmpty else { return .failure(.missing(field)) }
        return .success(value)
    }

    /// A URL has to be *absolute*: `URL(string:)` alone accepts `"example.com"` and even
    /// `"not a url"` as a relative reference, so a scheme is the only thing separating "an address"
    /// from "a string an agent just made up". Every scheme is allowed through — `file:` is refused
    /// later by ``PolicyEngine`` on its capability, not here on its spelling, and `about:blank` is a
    /// legitimate place to point a tab.
    private static func isAbsoluteURL(_ value: String) -> Bool {
        guard let url = URL(string: value), let scheme = url.scheme else { return false }
        return !scheme.isEmpty
    }

    /// A required URL: absent is `.missing`, present-but-not-absolute is `.unknownValue`. It is
    /// deliberately *not* `.notAnID` — the caller sent a value that is not an address, and calling it
    /// a malformed id would point at the wrong repair.
    private static func requireURL(
        _ field: String,
        _ raw: String?
    ) -> Result<String, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .failure(.missing(field)) }
        guard isAbsoluteURL(value) else { return .failure(.unknownValue(field, value)) }
        return .success(value)
    }

    /// Same as `requireURL(_:_:)`, but an absent URL means "the caller did not ask for this".
    private static func optionalURL(
        _ field: String,
        _ raw: String?
    ) -> Result<String?, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .success(nil) }
        guard isAbsoluteURL(value) else { return .failure(.unknownValue(field, value)) }
        return .success(value)
    }

    /// The required sibling of `optionalBool(_:_:)`. `pin_tab` must be *told* whether to pin: an
    /// absent `pinned` cannot default, because defaulting to "unpinned" would silently undo a pin.
    private static func requireBool(
        _ field: String,
        _ raw: String?
    ) -> Result<String, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .failure(.missing(field)) }
        switch value {
        case "true", "false": return .success(value)
        default: return .failure(.unknownValue(field, value))
        }
    }

    /// A required value from a closed set. Absent is `.missing`; anything not in `allowed` is
    /// `.unknownValue`, so `to: "favourite"` says what it is rather than picking the nearest group.
    private static func requireEnum(
        _ field: String,
        _ raw: String?,
        allowed: [String]
    ) -> Result<String, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .failure(.missing(field)) }
        guard allowed.contains(value) else { return .failure(.unknownValue(field, value)) }
        return .success(value)
    }

    /// A required CSS selector. This layer can only insist it is *something*: CSS is not ours to parse, so
    /// validity is the page's own `querySelector` to answer, and the wait reports an invalid selector at
    /// once rather than spending its budget on a syntax error.
    private static func requireSelector(_ field: String, _ raw: String?) -> Result<String, ToolArgumentError> {
        requireString(field, raw)
    }

    /// A required non-empty string that is neither an identifier nor a closed-set value: a question,
    /// a capability name or a status line. Trimmed, so whitespace cannot satisfy it, and otherwise kept
    /// exactly as the caller wrote it — none of these is a value whose content we get to rewrite.
    private static func requireString(_ field: String, _ raw: String?) -> Result<String, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .failure(.missing(field)) }
        return .success(value)
    }

    /// The `options` argument of `ask_user`, kept as a **string holding a JSON array**.
    ///
    /// The wire form is forced rather than chosen: the transport reduces every argument to a scalar
    /// (`MCPServer`), and the catalogue's rule is that a container argument is refused rather than
    /// stringified — so `ask_user` cannot receive a JSON array as an array. It is therefore a string
    /// that must parse as an array of strings, and this is where that is checked: at the boundary,
    /// once, so a malformed value is a typed refusal and not a decode failure inside the tool. The
    /// string is passed through unchanged — order is meaningful, because it is the order the person
    /// sees the choices in — so the tool parses the bytes the caller sent rather than a re-encoding
    /// that could have reordered them.
    private static func optionList(_ field: String, _ raw: String?) -> Result<String?, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .success(nil) }
        guard
            let data = value.data(using: .utf8),
            (try? JSONSerialization.jsonObject(with: data)) as? [String] != nil
        else {
            return .failure(.unknownValue(field, value))
        }
        return .success(value)
    }

    /// The `state` argument of `wait_for_load_state`, restricted to the states the engine actually reports.
    ///
    /// The vocabulary is deliberately **not** the one other automation tools advertise.
    /// `EngineNavigationState` has `isLoading` and nothing finer, so `settled` and `loading` are the only
    /// two states a wait can observe honestly. `domcontentloaded` and `networkidle` are real states in
    /// other vocabularies — hence ``ToolArgumentError/unavailable(_:_:)``, which names the state, and not
    /// `.unknownValue`, which would sound like a typo — and refusing them rather than mapping them onto
    /// `loading` is the whole point of the tool: a vocabulary we cannot honour is the same class of lie as
    /// a dead shortcut.
    private static func requireLoadState(_ raw: String?) -> Result<String, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .failure(.missing("state")) }
        guard AgentLoadState(rawValue: value) != nil else {
            return .failure(.unavailable("state", value))
        }
        return .success(value)
    }

    /// Strictly `"true"` or `"false"`. `"yes"`, `"1"` and `"TRUE"` are rejected because a filter
    /// that silently means "not pinned" when the caller meant "pinned" is worse than an error.
    private static func optionalBool(
        _ field: String,
        _ raw: String?
    ) -> Result<String?, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .success(nil) }
        switch value {
        case "true", "false": return .success(value)
        default: return .failure(.unknownValue(field, value))
        }
    }

    /// Absent means the default. Present-but-not-a-number is `.unknownValue` (it is not one of the
    /// allowed values at all); present-and-numeric-but-outside the range is `.outOfRange`, so a
    /// caller can tell "you sent garbage" from "you sent a number we refuse".
    private static func optionalLimit(_ raw: String?) -> Result<Int, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .success(defaultLimit) }
        guard let number = Int(value) else { return .failure(.unknownValue("limit", value)) }
        guard limitRange.contains(number) else {
            return .failure(.outOfRange("limit", number, limitRange))
        }
        return .success(number)
    }

    /// The `limit` argument of `get_page_text`, which is a **byte budget** and not a count.
    ///
    /// A separate helper rather than a parameter on `optionalLimit`, because the two ranges differ by
    /// two orders of magnitude and the failure has to name the range it actually enforced: telling a
    /// caller "must be between 1 and 200" on a page read would be a wrong number presented as a rule,
    /// at the exact moment they are trying to fix their call.
    private static func optionalPageTextBytes(_ raw: String?) -> Result<Int, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .success(defaultPageTextBytes) }
        guard let number = Int(value) else { return .failure(.unknownValue("limit", value)) }
        guard pageTextByteRange.contains(number) else {
            return .failure(.outOfRange("limit", number, pageTextByteRange))
        }
        return .success(number)
    }

    /// The `max_nodes` argument of `get_distilled_dom`, which is a **node count** and not a byte budget.
    ///
    /// A separate helper rather than a parameter on `optionalLimit` for the same reason
    /// `optionalPageTextBytes` is one: the ranges differ by an order of magnitude, and the failure has to
    /// name the range it *actually* enforced. Telling a caller "must be between 1 and 200" on a distilled
    /// read would be a wrong number presented as a rule, at the moment they are trying to fix their call.
    private static func optionalNodeBudget(_ raw: String?) -> Result<Int, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .success(defaultDistilledDOMNodes) }
        guard let number = Int(value) else { return .failure(.unknownValue("max_nodes", value)) }
        guard distilledDOMNodeRange.contains(number) else {
            return .failure(.outOfRange("max_nodes", number, distilledDOMNodeRange))
        }
        return .success(number)
    }

    /// The `max_handles` argument of `get_element_handles`, which is another **count** and not a byte
    /// budget — and a different count from `max_nodes`, so it is enforced, named and reported on its own
    /// field. Telling a caller "must be between 1 and 2 000" on an element read would be a wrong number
    /// presented as a rule, at the moment they are trying to fix their call.
    private static func optionalHandleBudget(_ raw: String?) -> Result<Int, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .success(defaultElementHandles) }
        guard let number = Int(value) else { return .failure(.unknownValue("max_handles", value)) }
        guard elementHandleRange.contains(number) else {
            return .failure(.outOfRange("max_handles", number, elementHandleRange))
        }
        return .success(number)
    }

    /// The `click_count` argument of `click`, defaulting to a single click.
    ///
    /// Its own helper for the same reason the budgets have theirs: the range is `1...2`, not any of the
    /// count or byte ranges, and the failure has to name that range at the moment a caller is fixing the
    /// call. An absent count normalises to `1` so nothing downstream has to interpret "absent".
    private static func optionalClickCount(_ raw: String?) -> Result<Int, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .success(defaultClickCount) }
        guard let number = Int(value) else { return .failure(.unknownValue("click_count", value)) }
        guard clickCountRange.contains(number) else {
            return .failure(.outOfRange("click_count", number, clickCountRange))
        }
        return .success(number)
    }

    private static func optionalTimeoutMs(_ raw: String?) -> Result<Int, ToolArgumentError> {
        guard let value = trimmed(raw) else { return .success(defaultNavigationTimeoutMs) }
        guard let number = Int(value) else { return .failure(.unknownValue("timeout_ms", value)) }
        guard navigationTimeoutRange.contains(number) else {
            return .failure(.outOfRange("timeout_ms", number, navigationTimeoutRange))
        }
        return .success(number)
    }

    private static func validateListTabs(
        _ arguments: [String: String]
    ) -> Result<[String: String], ToolArgumentError> {
        let spaceID = optionalID("space_id", arguments["space_id"], prefix: spaceIDPrefix)
        let pinned = optionalBool("pinned", arguments["pinned"])
        let profileID = optionalID("profile_id", arguments["profile_id"], prefix: profileIDPrefix)

        // Report the first failure in schema order, so which error a caller sees does not depend on
        // dictionary iteration order.
        if case .failure(let error) = spaceID { return .failure(error) }
        if case .failure(let error) = pinned { return .failure(error) }
        if case .failure(let error) = profileID { return .failure(error) }

        var normalised: [String: String] = [:]
        if case .success(let id) = spaceID, let id { normalised["space_id"] = id }
        if case .success(let flag) = pinned, let flag { normalised["pinned"] = flag }
        if case .success(let id) = profileID, let id { normalised["profile_id"] = id }
        return .success(normalised)
    }

    /// `open_tab` is the one new tool whose arguments are all optional: a bare call opens a tab at
    /// the browser's own start page. Every rejection is still checked before anything is accepted,
    /// and reported in schema order (`url` then `space_id`).
    private static func validateOpenTab(
        _ arguments: [String: String]
    ) -> Result<[String: String], ToolArgumentError> {
        let url = optionalURL("url", arguments["url"])
        let spaceID = optionalID("space_id", arguments["space_id"], prefix: spaceIDPrefix)

        if case .failure(let error) = url { return .failure(error) }
        if case .failure(let error) = spaceID { return .failure(error) }

        var normalised: [String: String] = [:]
        if case .success(let value) = url, let value { normalised["url"] = value }
        if case .success(let id) = spaceID, let id { normalised["space_id"] = id }
        return .success(normalised)
    }

    /// `navigate` carries the only pair of required arguments in the acting set, and the URL is the
    /// one field a page could have influenced — the engine judges it by capability rather than by
    /// content, but the catalogue still has to insist it is an address at all.
    private static func validateNavigate(
        _ arguments: [String: String]
    ) -> Result<[String: String], ToolArgumentError> {
        let tabID = requireID("tab_id", arguments["tab_id"], prefixes: tabIDPrefixes)
        let url = requireURL("url", arguments["url"])

        if case .failure(let error) = tabID { return .failure(error) }
        if case .failure(let error) = url { return .failure(error) }

        guard case .success(let id) = tabID, case .success(let address) = url else {
            return .failure(.unknownValue("url", arguments["url"] ?? ""))
        }
        return .success(["tab_id": id, "url": address])
    }

    /// Required `pinned`, and required for a reason: an absent flag must not be read as "unpin".
    private static func validatePinTab(
        _ arguments: [String: String]
    ) -> Result<[String: String], ToolArgumentError> {
        let tabID = requireID("tab_id", arguments["tab_id"], prefixes: tabIDPrefixes)
        let pinned = requireBool("pinned", arguments["pinned"])

        if case .failure(let error) = tabID { return .failure(error) }
        if case .failure(let error) = pinned { return .failure(error) }

        guard case .success(let id) = tabID, case .success(let flag) = pinned else {
            return .failure(.missing("pinned"))
        }
        return .success(["tab_id": id, "pinned": flag])
    }

    /// `to` is a closed set, so the schema's `enum` and ``moveTabTargets`` have to say the same three
    /// things or `tools/list` would advertise a destination the validator refuses.
    private static func validateMoveTab(
        _ arguments: [String: String]
    ) -> Result<[String: String], ToolArgumentError> {
        let tabID = requireID("tab_id", arguments["tab_id"], prefixes: tabIDPrefixes)
        let target = requireEnum("to", arguments["to"], allowed: moveTabTargets)

        if case .failure(let error) = tabID { return .failure(error) }
        if case .failure(let error) = target { return .failure(error) }

        guard case .success(let id) = tabID, case .success(let destination) = target else {
            return .failure(.unknownValue("to", arguments["to"] ?? ""))
        }
        return .success(["tab_id": id, "to": destination])
    }

    /// `click` takes a tab, an element handle and an optional click count. The handle is checked for its
    /// `eh_` shape here rather than looked up: whether the element still exists is a fact about the page,
    /// and the action seam is where that question belongs — it answers with `noSuchHandle`.
    private static func validateClick(
        _ arguments: [String: String]
    ) -> Result<[String: String], ToolArgumentError> {
        let tabID = requireID("tab_id", arguments["tab_id"], prefixes: tabIDPrefixes)
        let handle = requireHandle("handle", arguments["handle"])
        let count = optionalClickCount(arguments["click_count"])

        if case .failure(let error) = tabID { return .failure(error) }
        if case .failure(let error) = handle { return .failure(error) }
        if case .failure(let error) = count { return .failure(error) }

        guard case .success(let id) = tabID,
              case .success(let element) = handle,
              case .success(let clicks) = count
        else {
            return .failure(.missing("handle"))
        }
        return .success(["tab_id": id, "handle": element, "click_count": String(clicks)])
    }

    /// `type_text` takes a tab, a handle and the text to send. The text is required and is kept verbatim —
    /// see ``requireText(_:_:)`` — and the click count is not a thing typing has, so it is not accepted.
    private static func validateTypeText(
        _ arguments: [String: String]
    ) -> Result<[String: String], ToolArgumentError> {
        let tabID = requireID("tab_id", arguments["tab_id"], prefixes: tabIDPrefixes)
        let handle = requireHandle("handle", arguments["handle"])
        let text = requireText("text", arguments["text"])

        if case .failure(let error) = tabID { return .failure(error) }
        if case .failure(let error) = handle { return .failure(error) }
        if case .failure(let error) = text { return .failure(error) }

        guard case .success(let id) = tabID,
              case .success(let element) = handle,
              case .success(let body) = text
        else {
            return .failure(.missing("text"))
        }
        return .success(["tab_id": id, "handle": element, "text": body])
    }
}
