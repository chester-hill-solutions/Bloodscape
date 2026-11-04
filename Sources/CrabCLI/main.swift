import AgentSurface
import BaseKit
import CrabCLIKit
import Foundation

#if canImport(Darwin)
import Darwin
#endif

// crab — the developer front for a running crab-browser.
//
// It is deliberately a client of the same MCP surface an agent uses: the socket, the policy
// engine, the audit log and the tool catalogue are the product, and this binary adds only a
// command line over them. It ships no model and makes no decisions. That is the whole point of
// "agent-first, no bundled AI": the agent is the one you already have.

let discoveryURL = AgentSurfaceDiscovery.defaultURL()

func fail(_ message: String, code: Int32 = 2) -> Never {
    CLIStderr.write("crab: " + message + "\n")
    exit(code)
}

/// Prints one repl answer and flushes it.
///
/// stdout is **block-buffered** whenever it is not a terminal, so a piped `crab repl` held every
/// result in the C library's buffer until the process exited — which, for a repl someone is driving
/// through a pipe, is exactly when they no longer need it (`FIELD-NOTES-13.md` §2). A one-shot verb
/// never showed the bug because `exit` flushes; only the long-lived loop does. See ``CLIStdout``.
func replPrint(_ text: String) {
    CLIStdout.writeLine(text)
}

/// The browser publishes the discovery file shortly after launch, so a CLI started immediately can
/// legitimately find nothing yet. Waiting briefly keeps a race from presenting as "not running".
func loadDiscovery(timeout: TimeInterval = 15) -> AgentSurfaceDiscovery {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        if let found = AgentSurfaceDiscovery.load(from: discoveryURL) { return found }
        Thread.sleep(forTimeInterval: 0.25)
    } while Date() < deadline
    fail("""
        no running crab-browser found.
          Looked for: \(discoveryURL.path)
          Start the browser first; it publishes this file on launch.
        """)
}

/// One request at a time. The CLI is a human tool, not a concurrent client, and serialising keeps
/// response matching trivial: the channel's queue delivers lines, this waits for the one whose id
/// it just sent.
final class MCPClient {

    private final class Pending {
        let semaphore = DispatchSemaphore(value: 0)
        var response: [String: Any]?
        var error: String?
        /// Set only when the socket closed under a waiting request. Kept separate from `error` because
        /// a server-sent error and a dropped connection are different facts, and `connect` needs to
        /// tell them apart to report contention rather than a crash.
        var closedReason: String?
    }

    enum ClientError: Error, CustomStringConvertible {
        case encoding
        case timeout
        case server(String)
        case malformedResponse
        case closed(String)

        var description: String {
            switch self {
            case .encoding: "could not encode a request"
            case .timeout: "the request deadline expired; its outcome is unknown. The connection is closed. Inspect the page before retrying"
            case .server(let message): message
            case .malformedResponse: "the browser sent a response this CLI could not read"
            case .closed(let reason): reason
            }
        }
    }

    private let channel: UnixSocketChannel
    private let clientName: String
    private let lock = NSLock()
    private var nextID = 0
    private var pendingID: Int?
    private var pending: Pending?
    private var closedReason: String?
    private var disconnectHandler: (@Sendable (String) -> Void)?

    init(socketPath: String, clientName: String = "crab-cli") throws {
        self.clientName = clientName
        let queue = DispatchQueue(label: "crab-cli.socket")
        queue.suspend()
        defer { queue.resume() }
        channel = try UnixSocketListener.connect(path: socketPath, queue: queue)
        channel.onLine = { [weak self] line in self?.receive(line) }
        channel.onClose = { [weak self] in self?.closePending("the browser closed the connection") }
    }

    /// An idle repl must leave even when no request is waiting and stdin still has a live writer.
    func onDisconnect(_ handler: @escaping @Sendable (String) -> Void) {
        lock.lock()
        disconnectHandler = handler
        let reason = closedReason
        lock.unlock()
        if let reason { handler(reason) }
    }

    /// MCP handshake. The server answers `initialize` and ignores the notification, which is the
    /// shape every MCP client uses. The handshake gets a short budget: the round trip is local, and a
    /// server that accepts the socket but does not answer is not something a retry can fix.
    ///
    /// The name is the verb that opened the connection (`crab repl`, `crab exec`, …), not a generic
    /// "crab-cli": it is what the status record and a refusal show the person, and "crab repl" is a
    /// different thing to reclaim than a one-shot `crab exec`.
    func initialize() throws {
        _ = try request("initialize", params: [
            "protocolVersion": MCPServer.protocolVersion,
            "capabilities": [:],
            "clientInfo": ["name": clientName, "version": "0.1"],
        ], timeout: 5)
        notify("notifications/initialized")
    }

    func listTools() throws -> [[String: Any]] {
        let result = try request("tools/list")
        return result["tools"] as? [[String: Any]] ?? []
    }

    /// One `tools/call`. A tool-level failure is returned, not thrown: the caller needs to print
    /// the server's own explanation, and an exit code is a decision made at the edge.
    func callTool(_ name: String, arguments: [String: String]) throws -> (text: String, isError: Bool) {
        let result = try request("tools/call", params: ["name": name, "arguments": arguments],
            timeout: ToolCallDeadline.seconds(tool: name, arguments: arguments))
        let content = result["content"] as? [[String: Any]]
        let text = content?.first?["text"] as? String ?? ""
        return (text, result["isError"] as? Bool ?? false)
    }

    // MARK: Wire

    private func request(
        _ method: String,
        params: [String: Any]? = nil,
        timeout: TimeInterval = 30
    ) throws -> [String: Any] {
        lock.lock()
        if let reason = closedReason { lock.unlock(); throw ClientError.closed(reason) }
        nextID += 1
        let id = nextID
        let box = Pending()
        pendingID = id
        pending = box
        lock.unlock()

        var object: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { object["params"] = params }
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let line = String(data: data, encoding: .utf8)
        else { throw ClientError.encoding }
        channel.send(line)

        if box.semaphore.wait(timeout: .now() + timeout) == .timedOut {
            lock.lock()
            if pending === box { pending = nil; pendingID = nil }
            lock.unlock()
            closePending(ClientError.timeout.description)
            channel.close()
            throw ClientError.timeout
        }
        if let reason = box.closedReason { throw ClientError.closed(reason) }
        if let error = box.error { throw ClientError.server(error) }
        guard let response = box.response,
              let result = response["result"] as? [String: Any]
        else { throw ClientError.malformedResponse }
        return result
    }

    private func notify(_ method: String, params: [String: Any]? = nil) {
        var object: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if let params { object["params"] = params }
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let line = String(data: data, encoding: .utf8)
        else { return }
        channel.send(line)
    }

    private func receive(_ line: String) {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }
        // A notification has no id; the CLI does not subscribe to events, so ignoring it is correct.
        guard let id = Self.intID(object["id"]) else { return }

        lock.lock()
        let matches = pendingID == id
        let box = matches ? pending : nil
        if matches { pending = nil; pendingID = nil }
        lock.unlock()

        guard let box else { return }
        if let error = object["error"] as? [String: Any] {
            box.error = (error["message"] as? String) ?? "the browser returned an error"
        } else {
            box.response = object
        }
        box.semaphore.signal()
    }

    private func closePending(_ reason: String) {
        lock.lock()
        guard closedReason == nil else { lock.unlock(); return }
        closedReason = reason
        let box = pending
        pending = nil
        pendingID = nil
        let handler = disconnectHandler
        lock.unlock()
        box?.closedReason = reason
        box?.semaphore.signal()
        handler?(reason)
    }

    private static func intID(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }
}

func connect(attempts: Int = 5, clientName: String = "crab-cli", readOnly: Bool = false) -> MCPClient {
    let discovery = loadDiscovery()
    if kill(discovery.pid, 0) != 0 {
        fail("""
            \(discoveryURL.path) names pid \(discovery.pid), which is not running.
              That file is stale. Relaunch crab-browser.
            """)
    }

    let socketPath: String
    if readOnly {
        guard !discovery.readOnlySocketPath.isEmpty else {
            fail("""
                this browser does not publish a read-only socket, so `--read-only` cannot attach.
                  Use `crab status` (which needs no socket) or run without `--read-only` when the writer slot is free.
                """)
        }
        socketPath = discovery.readOnlySocketPath
    } else {
        socketPath = discovery.mcpSocketPath
    }

    // The browser accepts one client at a time and refuses the second by closing it. A refusal is
    // **not** a crash, and retrying cannot outlast a bridge that holds the socket for hours — so a
    // closed connection is reported as what it is instead of being retried into a misleading
    // "the browser closed the connection" (`FIELD-NOTES-4.md` F3). Other failures (a socket that is
    // not there yet) still get the short backoff, because those can genuinely be a race.
    var lastError: Error?
    for attempt in 1...attempts {
        do {
            let client = try MCPClient(socketPath: socketPath, clientName: clientName)
            try client.initialize()
            return client
        } catch {
            if let clientError = error as? MCPClient.ClientError, case .closed = clientError {
                let status = AgentStatus.load(from: AgentStatus.defaultURL())
                // A closed handshake is a refusal, and this is the whole of what the CLI does about
                // it: print through the non-raising writer and exit non-zero. Nothing after the
                // refusal touches the socket again, so a full slot can never become a crash
                // (`FIELD-NOTES-14.md` §3).
                let refusal = ConnectionRefusal.report(
                    readOnly: readOnly,
                    readOnlyClients: status?.readOnlyClients.count ?? 0,
                    readOnlyCapacity: status?.readOnlyCapacity ?? 0,
                    atWriterCapacity: status?.isAtStdioCapacity ?? false,
                    capacityMessage: status?.capacityRefusalMessage(
                        socketPath: socketPath, expectedHostPID: discovery.pid
                    ),
                    socketPath: socketPath
                )
                fail(refusal.message, code: refusal.exitCode)
            }
            lastError = error
            if attempt < attempts {
                Thread.sleep(forTimeInterval: 0.1 * Double(attempt))
            }
        }
    }
    let reason = lastError.map { String(describing: $0) } ?? "unknown error"
    fail("could not talk to the browser after \(attempts) attempts: \(reason)", code: 2)
}

/// The `crab-mcp` binary that sits next to this one, or its name on `PATH` when it does not.
/// An absolute path is better in an `mcp.json`: an MCP client may not inherit the shell's `PATH`.
func crabMCPPath() -> String {
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let sibling = executable.deletingLastPathComponent().appendingPathComponent("crab-mcp")
    if FileManager.default.isExecutableFile(atPath: sibling.path) { return sibling.path }
    return "crab-mcp"
}

let usage = """
crab — drive a running crab-browser

Usage:
  crab help
  crab version
  crab mcp [--write <path>]              Print or write an mcp.json fragment
  crab tools [--json]                    List the tool catalogue
  crab exec <tool> [key=value ...] [--json] [--read-only]
                                         One call; --read-only uses the observer socket
                                         even while another client owns the writer
  crab run [--steps '<json>' | --steps -] [--json]
                                         Several tool steps in one call, in order,
                                         stopping at the first failure;
                                         --steps - reads the step JSON from stdin
  crab repl [--idle-timeout <duration> | --no-idle-timeout] [--read-only]
                                         Interactive tool calls (default lease 60m);
                                         --read-only attaches to the observer socket
  crab status [--json]                   Is the browser running, and who is attached?
  crab doctor [--json] [--reclaim [--all | --pid <pid>] [--yes]]
                                         Diagnose the socket without taking it;
                                         --reclaim signals one confirmed crab client,
                                         or all of them with --all

A value spelled @file:<path> is read from that file — the way past a terminal's ~4 kB line
limit, and the only way to give a value a newline, which a command line cannot carry:
  crab exec set_field selector=#editor value=@file:./model.json
The file must exist, be readable, non-empty and UTF-8; its content becomes the value with the
final line ending removed. @file: is recognised only as the value of key=value — never as a
tool name or a bare word — and quoting the argument changes nothing.

The browser must be running. crab talks to the same Unix socket and MCP surface an agent uses.
It ships no model: the agent is the one you already have.
The browser serves several agents at once, up to its published capacity; each gets its own session
and the tabs it opens. A tab another session opened is visible but not actionable. Use --read-only
for an observer that never holds a mutating capability.
"""

let replHelp = """
  tools                 list tool names
  <tool> key=value ...  call a tool
  quit                  leave the repl

  Quote a value that contains spaces:
    ask_user question="May I enable DevTools?" options='["Yes","No"]'
  Inside double quotes the only escapes are \\\" and \\\\; any other backslash
  is literal, so value="a\\nb" is a backslash and an n — not a newline.
  Single quotes have no escapes at all.
  A value spelled @file:<path> is read from that file — the way past the
  terminal's ~4 kB line limit and the only way to give a value a newline:
    set_field selector=#editor value=@file:./model.json
  The file must exist, be readable, be non-empty and be UTF-8; its content
  becomes the value with the final line ending removed. Quote the whole
  argument if the path has spaces.
"""

func printToolResult(_ text: String, isError: Bool, json: Bool) {
    if isError {
        CLIStderr.write("crab: " + text + "\n")
        exit(1)
    }
    if json {
        print(text)
    } else {
        print(ToolOutput.payload(from: text))
        // The change envelope rides at the top level, where the payload printer cannot see it
        // (DEC-18's consequence): without this line, `call_id`/`outcome`/`change` are invisible to
        // a person and exist only for `--json`. On stderr, beside the note, so a pipe still
        // carries only the payload.
        if let summary = ToolOutput.summary(from: text) {
            CLIStderr.write(summary + "\n")
        }
        if let note = ToolOutput.note(from: text) {
            CLIStderr.write(note + "\n")
        }
    }
}

/// `crab status` — the compact "is it running, and who holds it?" answer.
///
/// Same source and exit codes as `doctor`, and the same rule: it reads the files and never opens the
/// socket, so it is safe to run while a repl owns the session being diagnosed.
func runStatus(json: Bool) -> Never {
    let report = AgentDoctorReport.inspect(
        discoveryURL: AgentSurfaceDiscovery.defaultURL(),
        statusURL: AgentStatus.defaultURL()
    )
    print(json ? report.jsonString() : report.statusText())
    exit(report.exitCode)
}

/// `crab doctor` — read discovery and status without taking the socket slot.
///
/// The report is built before anything is printed so the exit code and the text describe the same
/// observation. Reclaim re-inspects after the signals rather than assuming the kill worked. With more
/// than one writer attached, `--all` or `--pid` is required: a bare `--reclaim` must not signal every
/// agent by accident.
func runDoctor(json: Bool, reclaim: Bool, yes: Bool, all: Bool, pid: Int32?) -> Never {
    let discoveryURL = AgentSurfaceDiscovery.defaultURL()
    let statusURL = AgentStatus.defaultURL()
    var report = AgentDoctorReport.inspect(discoveryURL: discoveryURL, statusURL: statusURL)

    guard reclaim else {
        print(json ? report.jsonString() : report.text())
        exit(report.exitCode)
    }

    let targets = report.status?.reclaimTargets() ?? []
    let chosen: [AgentReclaimTarget]
    if let pid {
        guard let match = targets.first(where: { $0.pid == pid }) else {
            print(json ? report.jsonString() : report.text())
            fail("no writer client with pid \(pid).", code: 2)
        }
        chosen = [match]
    } else if all {
        chosen = targets
    } else if targets.count == 1 {
        chosen = targets
    } else if targets.isEmpty {
        print(json ? report.jsonString() : report.text())
        CLIStderr.write("crab: nothing to reclaim — " + report.repair + "\n")
        exit(report.exitCode == 0 ? 2 : report.exitCode)
    } else {
        print(json ? report.jsonString() : report.text())
        fail("""
            the browser serves \(targets.count) writer clients; choose one with --pid <pid> or reclaim all with --all.
              \(targets.map { "\($0.name) (pid \($0.pid))" }.joined(separator: ", "))
            """, code: 2)
    }

    guard !chosen.isEmpty else {
        print(json ? report.jsonString() : report.text())
        CLIStderr.write("crab: nothing to reclaim — " + report.repair + "\n")
        exit(report.exitCode == 0 ? 2 : report.exitCode)
    }

    // Refuse before signalling **anything**: a partial reclaim is harder to reason about than a
    // refusal that names the one process it would not touch.
    if let blocked = chosen.first(where: { !$0.isReclaimable }) {
        fail("refusing to reclaim pid \(blocked.pid): \(blocked.refusal ?? "not confirmed")", code: 2)
    }

    if !yes {
        guard isatty(STDIN_FILENO) != 0 else {
            fail("""
                refusing to signal \(chosen.count) client(s) without confirmation.
                  Re-run with --yes, or disconnect them in the browser's Agent panel.
                """, code: 2)
        }
        let names = chosen.map { "\($0.name) (pid \($0.pid))" }.joined(separator: ", ")
        CLIStderr.write("Reclaim \(names)? [y/N] ")
        guard let answer = readLine(strippingNewline: true),
              answer.lowercased().hasPrefix("y") else {
            fail("reclaim cancelled; nothing was signalled.", code: 2)
        }
    }

    #if canImport(Darwin)
    for target in chosen {
        // ESRCH is already the outcome we wanted; anything else is a real failure.
        if kill(target.pid, SIGTERM) != 0 && errno != ESRCH {
            fail("could not signal pid \(target.pid): \(String(cString: strerror(errno)))", code: 2)
        }
    }
    #else
    fail("reclaim is only implemented on macOS", code: 2)
    #endif

    // Up to five seconds for the clients to leave. The browser is never signalled: every target was
    // validated as a crab/crab-mcp process that is not the host and not this caller.
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline, chosen.contains(where: { kill($0.pid, 0) == 0 }) {
        Thread.sleep(forTimeInterval: 0.1)
    }

    report = AgentDoctorReport.inspect(discoveryURL: discoveryURL, statusURL: statusURL)
    CLIStderr.write(
        "reclaimed \(chosen.count) client(s); socket is "
            + (report.health == .healthy ? "free" : "still unavailable") + "\n"
    )
    print(json ? report.jsonString() : report.text())
    exit(report.health == .healthy ? 0 : (report.exitCode == 0 ? 2 : report.exitCode))
}

// MARK: - Dispatch

let command: CLICommand
switch CLIArguments.parse(Array(CommandLine.arguments.dropFirst())) {
case .success(let parsed):
    command = parsed
case .failure(let error):
    fail(error.description, code: 1)
}

switch command {
case .help:
    print(usage)

case .version:
    print("crab 0.1")

case .mcp(let writePath):
    let snippet = MCPSnippet.json(command: crabMCPPath())
    if let writePath {
        do {
            try snippet.write(toFile: writePath, atomically: true, encoding: .utf8)
            print(writePath)
        } catch {
            fail("could not write \(writePath): \(error)", code: 1)
        }
    } else {
        print(snippet)
    }

case .tools(let json):
    let client = connect(clientName: "crab tools")
    do {
        let tools = try client.listTools()
        if json {
            let data = try JSONSerialization.data(
                withJSONObject: tools,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            print(String(data: data, encoding: .utf8) ?? "[]")
        } else {
            for tool in tools {
                let name = tool["name"] as? String ?? "?"
                let description = tool["description"] as? String ?? ""
                print("\(name)\t\(description)")
            }
        }
    } catch {
        fail("\(error)", code: 1)
    }

case .exec(let tool, let rawArguments, let json, let readOnly):
    // `@file:` values are resolved before connecting: the read is local, and a broken reference
    // should stop the call before it takes a client slot. Never answer with half a value
    // (FIELD-NOTES-13 §3).
    let arguments: [String: String]
    switch FileValue.resolve(rawArguments) {
    case .failure(let error):
        fail(error.description, code: 1)
    case .success(let resolved):
        arguments = resolved
    }
    let client = connect(
        clientName: readOnly ? "crab exec (read-only)" : "crab exec",
        readOnly: readOnly
    )
    do {
        let result = try client.callTool(tool, arguments: arguments)
        printToolResult(result.text, isError: result.isError, json: json)
    } catch {
        fail("\(error)", code: 1)
    }

case .run(let steps, let json):
    // `--steps -` reads the envelope from stdin: a step list is exactly the argument a shell
    // mangles — quotes, newlines, a here-document's worth of JSON — and a pipe is the natural
    // way to write one.
    let envelope: String
    if steps == "-" {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            fail("--steps - expected the step JSON on stdin", code: 1)
        }
        envelope = text
    } else {
        envelope = steps
    }
    let client = connect(clientName: "crab run")
    do {
        let result = try client.callTool("run", arguments: ["steps": envelope])
        printToolResult(result.text, isError: result.isError, json: json)
    } catch {
        fail("\(error)", code: 1)
    }

case .repl(let idleTimeout, let readOnly):
    // A FIFO nobody writes can never produce a line, and would hold the single client slot until
    // killed. Refuse before connecting, so the socket remains free.
    if let reason = ReplInput.refuseReason() {
        fail(reason)
    }
    let client = connect(
        clientName: readOnly ? "crab repl (read-only)" : "crab repl",
        readOnly: readOnly
    )
    client.onDisconnect { @Sendable reason in
        CLIStderr.write("crab: connection lost — " + reason + ". Reconnect before continuing.\n")
        exit(2)
    }
    CLIStderr.write("crab repl — type 'help', 'tools', or 'quit'.\n")
    if let idleTimeout {
        CLIStderr.write(
            "crab repl: idle lease \(Int(idleTimeout))s; no input for that long closes the connection.\n"
        )
    }
    var reader = ReplInputReader()
    while true {
        CLIStderr.write("crab> ")
        let input = reader.nextLine(timeout: idleTimeout)
        switch input {
        case .eof:
            exit(0)
        case .idleTimeout:
            CLIStderr.write(
                "crab repl: no input for \(Int(idleTimeout ?? 0))s; closing the connection.\n"
            )
            exit(0)
        case .line(let line):
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            switch trimmed {
            case "quit", "exit", "q":
                exit(0)
            case "help":
                replPrint(replHelp)
                continue
            case "tools":
                do {
                    for tool in try client.listTools() {
                        replPrint(tool["name"] as? String ?? "?")
                    }
                } catch {
                    CLIStderr.write("crab: \(error)\n")
                }
                continue
            default:
                break
            }

            // Quoted values keep their spaces, so `ask_user question="May I enable DevTools?"`
            // works from the repl. Whitespace-only splitting made every natural question fail
            // with "Argument 'I' is not key=value" (FIELD-NOTES-6 N1).
            switch CLIArguments.tokenize(trimmed) {
            case .failure(let error):
                CLIStderr.write("crab: \(error.description)\n")
            case .success(let parts):
                guard let tool = parts.first else { continue }
                switch CLIArguments.parsePairs(Array(parts.dropFirst())) {
                case .failure(let error):
                    CLIStderr.write("crab: \(error.description)\n")
                case .success(let arguments):
                    // `@file:` values are read here, at the edge, so tokenizing and pair parsing
                    // stay pure and a broken reference is said aloud instead of arriving as a
                    // silent empty value (FIELD-NOTES-13 §3).
                    let resolved: [String: String]
                    switch FileValue.resolve(arguments) {
                    case .failure(let error):
                        CLIStderr.write("crab: \(error.description)\n")
                        continue
                    case .success(let values):
                        resolved = values
                    }
                    do {
                        let result = try client.callTool(tool, arguments: resolved)
                        if result.isError {
                            CLIStderr.write("crab: " + result.text + "\n")
                        } else {
                            replPrint(ToolOutput.payload(from: result.text))
                            if let note = ToolOutput.note(from: result.text) {
                                CLIStderr.write(note + "\n")
                            }
                        }
                    } catch {
                        CLIStderr.write("crab: \(error)\n")
                    }
                }
            }
        }
    }

case .doctor(let json, let reclaim, let yes, let all, let pid):
    runDoctor(json: json, reclaim: reclaim, yes: yes, all: all, pid: pid)

case .status(let json):
    runStatus(json: json)
}
