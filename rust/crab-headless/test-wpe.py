#!/usr/bin/env python3
"""Opt-in Linux integration gate for a WPE-enabled crab-headless binary.

Run only after the binary and its WPE runtime are provisioned:
    python3 rust/crab-headless/test-wpe.py --binary rust/target/release/crab-headless

Uses the built-in journey and an isolated Unix MCP socket. All page content is
synthetic and served by one loopback-only fixture endpoint; support state is
disposable. The binary's help output is checked before either browser mode is
started. This is not part of the default test suite and does not provision WPE.
"""

import argparse
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time


WPE_TOOLS = {
    "list_windows", "list_spaces", "list_tabs", "get_tab", "get_active_context",
    "list_profiles", "open_tab", "navigate", "close_tab", "wait_for_navigation",
    "wait_for_selector", "wait_for_content_quiet", "get_page_text",
    "get_element_handles", "click", "screenshot", "get_dom_outline", "fill",
    "select_option", "press_key", "click_at", "scroll_into_view", "scroll", "upload_file",
}

INTERACTION_FIXTURE = b"""<!doctype html><meta charset=utf-8><title>WPE Interactions</title>
<h1 style="background:#00e020;min-height:36px">Interaction fixture</h1>
<form id=form onsubmit="event.preventDefault();document.querySelector('#result').textContent='submitted:'+document.querySelector('#name').value">
<label for=name>Name</label><input id=name oninput="document.querySelector('#result').textContent='value: '+this.value">
<button id=submit onkeydown="if(event.isTrusted) document.title='down:'+event.key"
 onkeyup="if(event.isTrusted) document.title+=' up:'+event.key">Submit</button></form>
<button id=coordinate onclick="if(event.isTrusted){document.querySelector('#result').textContent='coordinate-clicked';document.querySelector('#name').replaceWith(document.createElement('input'));document.querySelector('form input').id='name'}">Coordinate</button>
<label for=choice>Choice</label><select id=choice onchange="document.title='choice:'+this.value">
<option value=a>Alpha</option><option value=b>Beta</option><option disabled value=c>Blocked</option></select>
<select id=by-label onchange="document.title='label:'+this.value"><option value=x>Other</option><option value=y>Gamma</option></select>
<select class=duplicate><option value=1>One</option></select>
<select class=duplicate><option value=2>Two</option></select>
<input id=disabled disabled><input id=password type=password>
<label>File <input type=file id=upload class=files></label>
<label>Replace <input type=file id=replaced class=files></label>
<input id=signal readonly><button id=toggle>Toggle field edits</button>
<pre id=cadence style="overflow:hidden"></pre>
<script>
let edits, signals=0, streamStart, previous;
const signal = document.getElementById('signal');
const cadence = document.getElementById('cadence');
const trace = {doc:crypto.getRandomValues(new Uint32Array(2)).join('-'), ticks:[], changes:[]};
const state = () => [Date.now(), document.visibilityState, document.hasFocus()];
cadence.textContent = 'cadence:' + trace.doc;
for (const type of ['visibilitychange','focus','blur'])
  addEventListener(type, () => { if (trace.changes.length < 32) trace.changes.push(state()); });
document.getElementById('toggle').onclick = () => {
  if (edits) {
    clearInterval(edits);
    document.title = 'signals:' + signals;
    trace.end = state();
    // Publish only after stopping. Mutating text during the wait would
    // hide a broken property-only input observer.
    cadence.textContent = 'cadence:' + JSON.stringify(trace);
  } else {
    trace.start = state();
    edits = setInterval(() => {
      signal.value = String(++signals);
      signal.dispatchEvent(new Event('input', {bubbles:true}));
      const now = Date.now();
      if (trace.ticks.length < 256) trace.ticks.push(now);
      // A first paint can stall the timer even after one or two edits.
      // Establish one full quiet window of activity before measurement.
      if (!previous || now - previous >= 300) streamStart = now;
      previous = now;
      if (!signal.dataset.started && now - streamStart >= 300) {
        trace.active = now;
        signal.dataset.started = 'yes';
      }
    }, 40);
  }
};
let inputs=0, changes=0, replacements=0;
const fileInput = document.getElementById('upload');
document.getElementById('replaced').oninput = function() {
  replacements++;
  this.replaceWith(this.cloneNode(false));
};
fileInput.oninput = () => inputs++;
fileInput.onchange = async () => {
  changes++;
  const file = fileInput.files[0];
  if (file.name === 'hello.txt' && await file.text() === 'synthetic-inbox' &&
      inputs === 1 && changes === 1 && replacements === 1 && !window.__crabWpeDomV1)
    fileInput.id = 'file-ok';
};
</script>
<p id=result>ready</p><div style='height:1800px'></div>
<button id=far onclick="document.querySelector('#result').textContent='far-clicked'">Far</button>
<script>addEventListener('wheel', event => { if(event.isTrusted && event.deltaY > 0) document.title='wheel'; }, {passive:true});</script>"""

def require(condition, message, actual=None):
    if not condition:
        raise AssertionError(f"{message}" + (f": {actual!r}" if actual is not None else ""))


class Client:
    def __init__(self, discovery, proxy=None):
        self.proxy = proxy
        transport = "stdio" if proxy else "unix"
        self.connection = f"{transport}:{os.urandom(5).hex()}"
        if proxy:
            self.file = proxy.stdout
        else:
            self.socket = socket.socket(socket.AF_UNIX)
            self.socket.settimeout(15)
            self.socket.connect(discovery["socket"])
            self.file = self.socket.makefile("rb")
        self.open_unknown = 0
        self.sequence = 0
        self.call("initialize", {
            "protocolVersion": "2025-11-25",
            "clientInfo": {"name": "CrabScape WPE integration"},
        })

    def call(self, method, params):
        self.sequence += 1
        request = {"jsonrpc": "2.0", "id": self.sequence, "method": method, "params": params}
        line = (json.dumps(request) + "\n").encode()
        if self.proxy:
            self.proxy.stdin.write(line)
            self.proxy.stdin.flush()
        else:
            self.socket.sendall(line)
        raw = self.file.readline(4 * 1024 * 1024)
        require(raw.endswith(b"\n"), f"incomplete response to {method}")
        response = json.loads(raw)
        require(response.get("id") == request["id"] and "error" not in response,
                f"JSON-RPC error from {method}", response)
        return response["result"]

    def tool(self, name, arguments=None):
        return self.call("tools/call", {"name": name, "arguments": arguments or {}})

    def success(self, name, arguments=None):
        return self.decode(name, self.tool(name, arguments))

    @staticmethod
    def decode(name, answer):
        require(not answer.get("isError"), f"{name} failed", answer)
        envelope = json.loads(answer["content"][0]["text"])
        require(answer.get("structuredContent") == envelope, f"{name} envelope mismatch", answer)
        require(envelope.get("tool") == name and isinstance(envelope.get("data"), str),
                f"{name} did not return the endpoint ToolResult content envelope", envelope)
        return json.loads(envelope["data"])

    def inventory(self):
        data = self.success("list_tabs")
        ids = [row["id"] for row in data["tabs"]]
        require(len(ids) == len(set(ids)) == data["count"] and
                all(isinstance(i, str) and i.startswith("si_") for i in ids),
                "invalid tab inventory", data)
        return set(ids)

    def open_blank(self):
        # This service and its support directory belong exclusively to this
        # fixture. Never infer ownership from list_tabs in a shared session.
        before = self.inventory()
        answer = self.tool("open_tab", {})
        if answer.get("isError") is True:
            detail = answer["structuredContent"]
            require(detail.get("code") == "outcome_unknown" and
                    detail.get("tool") in ("open_tab", "error") and
                    detail.get("retryable") is False and isinstance(detail.get("hint"), str),
                    "unexpected open_tab failure", answer)
            self.open_unknown += 1
            print(json.dumps({"open_tab_outcome_unknown": self.open_unknown}), flush=True)
            after = self.inventory()
            require(before < after and len(after - before) == 1,
                    "ambiguous tab inventory following open_tab", [sorted(before), sorted(after)])
            tab, = after - before
            require(detail.get("target", tab) == tab, "open_tab target disagrees with inventory", detail)
        else:
            tab = self.decode("open_tab", answer)["tab_id"]
            require(tab not in before, "open_tab returned a pre-existing tab", tab)
        return tab

    def open_fixture(self, url, title, *, return_page=False):
        tab = self.open_blank()
        start = time.monotonic_ns()
        self.success("navigate", {"tab_id": tab, "url": url})
        loaded = time.monotonic_ns()
        navigation = self.success("wait_for_navigation", {"tab_id": tab, "timeout_ms": 5000})
        print("NAVIGATION_MS", self.connection, tab, start//1000000, (loaded-start)//1000000,
              (time.monotonic_ns()-loaded)//1000000, flush=True)
        require(navigation.get("timed_out") is False and navigation.get("tab_id") == tab
                and navigation.get("url") == url and navigation.get("is_loading") is False,
                "fixture navigation did not settle on the opened tab",
                {k:navigation.get(k) for k in ("tab_id","timed_out","is_loading")})
        page = self.success("get_page_text", {"tab_id": tab})
        require(page.get("tab_id") == tab and page.get("url") == url and page.get("title") == title,
                "opened tab did not authorize the expected fixture read", page)
        return (tab, page) if return_page else tab

    def close(self):
        try:
            self.file.close()
        finally:
            if self.proxy:
                self.proxy.stdin.close()
                require(self.proxy.wait(timeout=12) == 0, "stdio proxy failed")
            else:
                self.socket.close()


def stop(process):
    if process is None or process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=3)


# Keep the original button geometry. The heading colour identifies this
# document at the compositor; events are recorded independently by the page.
FIRST_MARKERS = {"cold": 0x0069D8, "presented": 0xDD5914}
FIXTURE = b"""<!doctype html><meta charset=utf-8><title>WPE Fixture</title>
<h1 style="background:#MARKER">WPE synthetic fixture</h1><button id=press
 onclick="document.title='Pressed';document.querySelector('#result').textContent='clicked';
 this.replaceWith(Object.assign(document.createElement('button'),
 {id:'press',textContent:'Replacement',onclick:()=>document.title='Wrong'}))">Press</button>
<p id=result>ready</p><pre id=trace></pre>
<script>
const original = document.getElementById('press');
const events = [];
const record = {doc:crypto.getRandomValues(new Uint32Array(2)).join('-'),
                initialFocus:document.hasFocus(), events};
const publish = () => document.getElementById('trace').textContent = 'trace:' + JSON.stringify(record);
publish();
for (const type of ['mousedown','mouseup','click']) {
  addEventListener(type, e => {
    if (events.length >= 9) return;
    events.push([type,e.isTrusted,e.composedPath()[0]===original,document.hasFocus(),
                 Date.now(),Math.round(performance.now()-e.timeStamp)]);
    publish();
  }, true);
}
</script>"""


WHEEL_FIXTURE = b"""<!doctype html><title>Wheel target</title>
<style>body {margin:0} #surface {height:4000px}</style><div id=surface>Wheel test</div>
<pre id=trace></pre>
<script>
const surface = document.getElementById('surface');
const report = {doc:crypto.getRandomValues(new Uint32Array(2)).join('-'), events:[]};
const publish = () => document.getElementById('trace').textContent = 'trace:' + JSON.stringify(report);
publish();
addEventListener('wheel', e => {
 if (!e.isTrusted) return;
 report.events.push([e.target===surface, document.hasFocus(), document.visibilityState,
                     e.clientX, e.clientY, e.deltaY, Date.now()]);
 document.title=['wheel', report.events.length, e.deltaY, e.target.id].join(':');
 publish();
}, {passive:true});</script>"""


OBSERVATION_FIXTURE = b"""<!doctype html><title>Observation</title>
<button id=detach>Detach child</button>
<iframe sandbox="allow-scripts" srcdoc="<script>throw Error('child-only')</script>"></iframe>
<script>
// Neither a page-world function nor a synthetic error is authoritative.
window.__crabObserve = () => ({seen:9000});
dispatchEvent(new ErrorEvent('error', {message:'forged'}));
for (let i=0; i<20; i++) document.dispatchEvent(new Event('input'));
document.getElementById('detach').onclick = () => {
    // Only browser lifecycle events may retire the document's loss record.
    dispatchEvent(new PageTransitionEvent('pagehide', {persisted:true}));
    dispatchEvent(new PageTransitionEvent('pageshow', {persisted:true}));
    document.querySelector('iframe').remove();
    const a = document.createElement('a');
    a.href = '/blocked'; a.download = 'untrusted'; a.click();
    document.title = 'Detached';
};
throw Error('top-only');
</script>"""


class FixtureHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.partition("?")[0]
        if path == "/blocked":
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", 'attachment; filename="../../untrusted"')
            self.send_header("Content-Length", "1")
            self.end_headers()
            self.wfile.write(b"x")
            return
        if path not in ("/fixture", "/interactions", "/wheel", "/observation"):
            self.send_error(404)
            return
        with self.server.fixture_lock:
            self.server.fixture_gets += 1
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        body = {"/fixture": FIXTURE, "/interactions": INTERACTION_FIXTURE,
                "/wheel": WHEEL_FIXTURE, "/observation": OBSERVATION_FIXTURE}[path]
        if path == "/wheel" and "?" in self.path:
            # Separate read-only paint controls. Never change the wheel gate.
            variant = self.path.split("?", 1)[1]
            if variant == "compact":
                body = body.replace(b"4000px", b"400px")
            elif variant == "no-bar":
                body = body.replace(b"<style>", b"<style>html{scrollbar-width:none}")
        if path == "/fixture":
            phase = "presented" if self.path.endswith("?presented") else "cold"
            body = body.replace(b"MARKER", ("%06x" % FIRST_MARKERS[phase]).encode())
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_args):
        pass


class LocalFixture:
    def __enter__(self):
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), FixtureHandler)
        self.server.daemon_threads = True
        self.server.fixture_lock = threading.Lock()
        self.server.fixture_gets = 0
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.url = f"http://127.0.0.1:{self.server.server_port}/fixture"
        return self

    def requests(self):
        with self.server.fixture_lock:
            return self.server.fixture_gets

    def __exit__(self, *_exc):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=3)


def refused(client, name, arguments, codes):
    answer = client.tool(name, arguments)
    detail = answer.get("structuredContent", {})
    require(answer.get("isError") is True, f"{name} was not refused", answer)
    require(detail.get("code") in codes, f"{name} returned an unexpected typed error", detail)
    require(isinstance(detail.get("hint"), str) and "retryable" in detail,
            f"{name} error omitted endpoint contract fields", detail)
    return detail


def unimplemented(client, name, arguments):
    answer = client.tool(name, arguments)
    detail = answer.get("structuredContent", {})
    message = "This tool is not implemented by the Rust preview."
    require(answer.get("isError") is True, f"{name} was not refused", answer)
    require(answer.get("content") == [{"type": "text", "text": message}],
            f"{name} returned unexpected error content", answer)
    require(detail.get("code") == "state_unavailable" and detail.get("hint") == message
            and detail.get("retryable") is False and detail.get("tool") == name
            and detail.get("provenance") == "appState",
            f"{name} returned an unexpected typed failure", detail)
    require(set(detail) == {"code", "hint", "retryable", "tool", "provenance", "data"},
            f"{name} error disclosed unexpected fields", detail)
    require(json.loads(detail.get("data", "{}")) == {
        "code": "state_unavailable", "hint": message, "retryable": False,
    }, f"{name} error data contained unexpected content", detail)
    return detail


def broken_keymap(binary, root):
    # An existing root prevents libxkbcommon's legacy X11 path fallback.
    # Keep the rule file present but unusable: a file-existence probe must fail.
    config = root / "broken-xkb"
    (config / "rules").mkdir(parents=True)
    (config / "rules" / "evdev").write_text("// missing evdev mappings\n")
    empty = root / "empty-xkb"
    empty.mkdir()
    env = dict(os.environ, HOME=str(empty), XDG_CONFIG_HOME=str(empty),
               XKB_CONFIG_ROOT=str(config), XKB_CONFIG_EXTRA_PATH=str(empty),
               XKB_CONFIG_VERSIONED_EXTENSIONS_PATH=str(empty),
               XKB_CONFIG_UNVERSIONED_EXTENSIONS_PATH=str(empty))
    completed = subprocess.run(
        [str(binary), "--once", "--sandbox", "--support-dir", str(root / "xkb-check")],
        env=env, capture_output=True, text=True, timeout=20, check=False,
    )
    require(completed.returncode == 1 and "WPE XKB keymap unavailable" in completed.stderr
            and "xkb-data" in completed.stderr and not completed.stdout.strip(),
            "broken XKB configuration did not produce an explicit startup refusal",
            {"code": completed.returncode, "stderr": completed.stderr[-2000:]})


def journey(binary, support):
    completed = subprocess.run(
        [str(binary), "--journey", "--sandbox", "--support-dir", str(support)],
        capture_output=True, text=True, timeout=45, check=False,
    )
    require(completed.returncode == 0, "--journey exited unsuccessfully",
            {"code": completed.returncode, "stderr": completed.stderr[-2000:],
             "receipt": completed.stdout[-2500:]})
    receipt = json.loads(completed.stdout.strip().splitlines()[-1])
    require(receipt.get("ok") is True and receipt.get("failure") is None,
            "journey receipt failed", receipt)
    steps = receipt.get("steps", [])
    pressed = [step for step in steps if step.get("tool") == "get_page_text"
               and step.get("detail", {}).get("title") == "Pressed"]
    require(pressed, "journey did not observe the actual Pressed title", steps)
    shot = next((step for step in steps if step.get("tool") == "screenshot"), None)
    require(shot and shot.get("detail", {}).get("bytes", 0) > 0,
            "journey screenshot was empty or absent", shot)
    closed = next((step for step in steps if step.get("tool") == "close_tab"), None)
    require(closed and closed.get("detail", {}).get("gone") is True,
            "journey did not verify tab close", closed)
    print("JOURNEY repeated data URL, Pressed, history, screenshot and close passed", flush=True)


def sandbox_witness():
    """Only in the isolated test guest, inspect the synthetic web processes."""
    require([name for _, name in socket.if_nameindex()] == ["lo"], "unexpected guest interface")
    seen = 0
    network = []
    for status in Path("/proc").glob("[0-9]*/status"):
        try:
            fields = dict(line.split(":", 1) for line in status.read_text().splitlines() if ":" in line)
            if fields["Name"].strip().startswith("WPENetworkProce"):
                require(all(int(uid) == os.getuid() != 0 for uid in fields["Uid"].split())
                        and int(fields["CapEff"], 16) == 0 and int(fields["NoNewPrivs"]) == 1,
                        "unexpected network process privileges")
                devices = (status.parent / "net/dev").read_text().splitlines()[2:]
                require([row.split(":")[0].strip() for row in devices] == ["lo"],
                        "network process can see non-loopback interfaces")
                network.append({k:int(fields[k]) for k in ("NoNewPrivs", "Seccomp")} |
                               {"pid_depth":len(fields["NSpid"].split())})
            if fields["Name"].strip() != "WPEWebProcess":
                continue
            require(int(fields["Uid"].split()[0]) != 0 and int(fields["CapEff"], 16) == 0
                    and int(fields["NoNewPrivs"]) == 1 and int(fields["Seccomp"]) == 2
                    and len(fields["NSpid"].split()) > 1, "web process lacks sandbox controls")
            seen += 1
        except (FileNotFoundError, ProcessLookupError):
            continue
    require(seen, "missing sandboxed web process")
    print("SANDBOX nonroot no_caps no_new_privs seccomp nested_pid", seen, flush=True)
    require(network, "missing network process")
    print("NETWORK nonroot no_caps", json.dumps(network), flush=True)
    print("ISOLATION network_loopback_only no_new_privs", len(network), flush=True)


def presented():
    """Verify the synthetic page reached the compositor independently of WebKit."""
    import struct
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        frame = subprocess.check_output(["xwd", "-root", "-silent"], timeout=5)
        header = struct.unpack_from(">25I", frame)
        data = frame[header[0] + 12 * header[19]:]
        if header[11] == 32 and header[7] == 0 and data.count(b"\x20\xe0\x00") > 15000:
            print("PRESENTED synthetic panel", flush=True)
            return
        time.sleep(0.1)
    raise AssertionError("synthetic panel never reached X11")


def wheel_fixture(client, fixture):
    tab, before = client.open_fixture(fixture.url.replace("/fixture", "/wheel"), "Wheel target",
                                      return_page=True)
    original = json.loads(before["text"].partition("trace:")[2])
    start = time.time_ns() // 1000000
    try:
        moved = client.success("scroll", {"tab_id": tab, "delta_y": 120})
    except AssertionError:
        state = client.success("get_page_text", {"tab_id":tab})
        print("WHEEL unconfirmed", client.connection, tab, original, state, flush=True)
        raise
    receipt = moved["scroll"]
    require(moved["delivered"] and receipt["y"] > 0, "no wheel movement", moved)
    read = client.success("scroll", {"tab_id": tab, "delta_y": 0})
    state = client.success("get_page_text", {"tab_id": tab})
    trace = json.loads(state["text"].partition("trace:")[2])
    print("WHEEL_TRACE", client.connection, tab, start, json.dumps(trace), flush=True)
    require(state["tab_id"] == tab and state["url"] == before["url"] and
            original["doc"] == trace["doc"] and not original["events"] and
            len(trace["events"]) == 1 and trace["events"][0][:3] == [True, True, "visible"],
            "wheel delivery changed the original document, focus or hit", trace)
    require(not read["delivered"] and
            state["title"] == "wheel:1:120:surface", "wheel count, delta or target mismatch", state)
    print("WHEEL trusted=1 delta=120 first_y=", receipt["y"], "read_y=", read["scroll"]["y"], flush=True)
    # This plain page has no scroll snapping, handlers that cancel input,
    # inner scroller or boundary near the destination. Reject a kinetic fling.
    require(receipt["y"] == read["scroll"]["y"] == 120 and
            receipt["x"] == read["scroll"]["x"] == 0, "wheel overshoot or drift", read)
    client.success("close_tab", {"tab_id": tab})


def watch_marker(colour, seen, stop, pixels):
    """Sample the two ends of the fixture's heading on the guest X11 root."""
    import ctypes as c
    lib = c.CDLL("libX11.so.6")
    ptr, word, num = c.c_void_p, c.c_ulong, c.c_int

    def api(name, result, *args):
        fn = getattr(lib, name)
        fn.restype, fn.argtypes = result, args
        return fn

    display = api("XOpenDisplay", ptr, c.c_char_p)(None)
    require(display, "no X11 destination")
    try:
        root = api("XDefaultRootWindow", word, ptr)(display)
        capture = api("XGetImage", ptr, ptr, word, num, num, c.c_uint, c.c_uint, word, num)
        pixel = api("XGetPixel", word, ptr, num, num)
        destroy = api("XDestroyImage", num, ptr)
        while not stop.is_set():
            image = capture(display, root, 640, 36, 401, 1, 0xFFFFFFFF, 2)
            require(image, "X11 capture failed")
            try:
                if pixel(image, 0, 0) == colour and pixel(image, 400, 0) == colour:
                    pixels.append((colour, time.monotonic_ns() // 1000000))
                    seen.set()
                    return
            finally:
                destroy(image)
            stop.wait(0.04)
    finally:
        api("XCloseDisplay", num, ptr)(display)


def first_click(client, tab, handle, before, phase, marker):
    """One write only. Read back even an ambiguous click; never convert it to success."""
    if phase == "presented":
        require(marker.wait(12), "missing destination marker before first input")
    start = time.monotonic_ns() // 1000000
    wall = time.time_ns() // 1000000
    answer = client.tool("click", {"tab_id":tab, "handle":handle})
    end = time.monotonic_ns() // 1000000
    code = answer.get("structuredContent", {}).get("code", "ok")
    print("FIRST_RESULT", phase, code, start, end, "wall_ms", wall, flush=True)
    after = client.success("get_page_text", {"tab_id":tab, "limit":4096})
    print("FIRST_READ", phase, after["title"], after["text"].partition("trace:")[2], flush=True)
    result = client.decode("click", answer)
    require(result["delivered"], "missing click acknowledgement", result)
    trace = json.loads(after["text"].partition("trace:")[2])
    previous = json.loads(before["text"].partition("trace:")[2])
    require(before["tab_id"] == after["tab_id"] == tab and before["url"] == after["url"] and
            previous["doc"] == trace["doc"] and
            not previous["events"] and after["title"] == "Pressed" and
            [event[:3] for event in trace["events"]] ==
            [[kind, True, True] for kind in ("mousedown", "mouseup", "click")],
            "expected exactly one trusted sequence on the original document and button", trace)
    if marker is not None:
        require(marker.wait(12), "destination marker never reached X11")


def web_cpu_ticks():
    """Group guest CPU ticks by thread role; retain no process names or IDs."""
    totals = [0, 0, 0]
    for proc in Path("/proc").glob("[0-9]*"):
        try:
            if (proc / "comm").read_text().strip() != "WPEWebProcess":
                continue
            for task in (proc / "task").iterdir():
                name, _, fields = (task / "stat").read_text().rpartition(") ")
                role = 0 if task.name == proc.name else 1 if "Composit" in name else 2
                totals[role] += sum(map(int, fields.split()[11:13]))
        except (FileNotFoundError, ProcessLookupError):
            continue
    return totals


def paint_controls(client, fixture):
    """Fresh views on a separate service. No dispatch or extension of a wait."""
    wheel = fixture.url.replace("/fixture", "/wheel")
    for extra in (0, 2):
        if extra:
            for _ in range(extra):
                client.open_fixture(fixture.url, "WPE Fixture")
        order = ("compact", "tall", "no-bar")
        for variant in reversed(order) if extra else order:
            tab = client.open_blank()
            url = wheel + "?" + variant
            prior = web_cpu_ticks()
            start = time.monotonic_ns() // 1000
            client.success("navigate", {"tab_id":tab, "url":url})
            result = client.success("wait_for_navigation", {"tab_id":tab, "timeout_ms":5000})
            end = time.monotonic_ns() // 1000
            ticks = [b-a for a,b in zip(prior, web_cpu_ticks())]
            print("PAINT_US", variant, extra, start, end, int(result["timed_out"]),
                  int(result["is_loading"]), os.sysconf("SC_CLK_TCK"), *ticks, flush=True)
            page = client.success("get_page_text", {"tab_id":tab})
            require(result["tab_id"] == page["tab_id"] == tab and
                    result["url"] == page["url"] == url and page["title"] == "Wheel target",
                    "paint control identity changed")
            if not result["timed_out"]:
                # A very short read can expire while the native view stays idle.
                short = client.success("wait_for_navigation", {"tab_id":tab, "timeout_ms":1})
                print("IDLE_PROBE", int(short["timed_out"]), int(short["is_loading"]), flush=True)
                require(short["tab_id"] == tab and short["is_loading"] is False,
                        "idle timeout invented a load")
            client.success("close_tab", {"tab_id":tab})


def agent(binary, support, fixture, guest, phase="cold"):
    marker = watcher = None
    pixels = []
    done = threading.Event()
    log = (support / "service.log").open("wb")
    process = None
    client = None
    try:
        process = subprocess.Popen(
            [str(binary), "--agent", "--support-dir", str(support),
             "--url", "about:blank", "--sandbox"],
            env=dict(os.environ, CRAB_WPE_SYNTHETIC_TIMING="1" if guest else "0"),
            stdout=log, stderr=subprocess.STDOUT,
        )
        discovery_path = support / "rust-agent-headless.json"
        deadline = time.monotonic() + 20
        # The endpoint reserves the file before writing its single JSON line.
        # A complete malformed line must still fail immediately.
        while True:
            require(process.poll() is None, "WPE agent exited before discovery",
                    {"returncode": process.returncode,
                     "log": (support / "service.log").read_text(errors="replace")[-2000:]})
            require(time.monotonic() < deadline, "WPE MCP discovery timed out")
            if discovery_path.exists():
                record = discovery_path.read_bytes()
                if record.endswith(b"\n"):
                    discovery = json.loads(record)
                    break
            time.sleep(0.05)
        require(discovery.get("pid") == process.pid, "discovery names a different service")
        require(discovery.get("scope") == "headless-agent-browser", "wrong endpoint scope", discovery)
        client = Client(discovery)
        if phase == "paint":
            paint_controls(client, fixture)
            return client.open_unknown

        advertised = {entry["name"] for entry in client.call("tools/list", {})["tools"]}
        caps = client.success("capabilities")
        names = {tool["name"] for tool in caps.get("tools", [])}
        require("capabilities" in names, "capabilities tool missing", names)
        require(advertised == names, "tools/list disagrees with capabilities", advertised ^ names)
        implemented = names - {"capabilities"}
        require(implemented == WPE_TOOLS, "WPE implemented-tools surface differs from the contract",
                {"missing": sorted(WPE_TOOLS - implemented),
                 "unexpected": sorted(implemented - WPE_TOOLS)})

        refused(client, "get_console", {"tab_id": "si_missing"}, {"state_unavailable"})
        refused(client, "list_downloads", {}, {"state_unavailable"})
        refused(client, "open_tab", {"url": "data:text/plain,unsupported"}, {"denied", "unknown_value"})
        refused(client, "open_tab", {"space_id": "sp_elsewhere"}, {"foreign_space"})
        if guest and os.environ.get("CRAB_HEADLESS_HEADED") == "1":
            marker = threading.Event()
            watcher = threading.Thread(target=watch_marker, args=(FIRST_MARKERS[phase], marker, done, pixels))
            watcher.start()
        url = fixture.url + ("?presented" if phase == "presented" else "")
        tab = client.open_fixture(url, "WPE Fixture")
        if guest:
            sandbox_witness()
        # These catalogued tools are intentionally hidden from WPE discovery.
        # Call them directly on a real owned tab and require the endpoint's
        # exact unsupported-tool refusal, with no page-derived payload.
        for tool in ("get_console", "list_frames", "list_downloads"):
            unimplemented(client, tool, {"tab_id": tab})
        other = Client(discovery)
        try:
            refused(other, "get_page_text", {"tab_id": tab}, {"foreign_item"})
            refused(other, "get_dom_outline", {"tab_id": tab}, {"foreign_item"})
            refused(other, "upload_file", {"tab_id":tab, "selector":"#upload", "name":"hello.txt"}, {"foreign_item"})
            refused(other, "scroll", {"tab_id":tab, "delta_y":120}, {"foreign_item"})
            refused(other, "scroll_into_view", {"tab_id": tab, "handle": "eh_foreign"}, {"foreign_item"})
        finally:
            other.close()
        require(fixture.requests() >= 1, "initial navigation did not fetch the loopback fixture")
        selector = client.success("wait_for_selector", {
            "tab_id": tab, "selector": "#press", "timeout_ms": 5000,
        })
        require(selector.get("found") is True, "selector did not settle", selector)
        quiet = client.success("wait_for_content_quiet", {
            "tab_id": tab, "quiet_ms": 80, "timeout_ms": 5000,
        })
        require(quiet.get("settled") is True, "static page did not settle", quiet)
        text = client.success("get_page_text", {"tab_id": tab, "limit": 4096})
        require("WPE synthetic fixture" in text.get("text", ""), "fixture text missing", text)
        handles = client.success("get_element_handles", {"tab_id": tab, "max_handles": 5})
        elements = handles.get("elements", [])
        require(elements and elements[0].get("handle"), "fixture button handle missing", handles)
        old_handle = elements[0]["handle"]
        before_click_text = client.success("get_page_text", {"tab_id": tab, "limit": 4096})
        require("ready" in before_click_text.get("text", ""),
                "fixture changed before the independent handle read", before_click_text)
        repeated = client.success("get_element_handles", {"tab_id": tab, "max_handles": 5})
        repeated_handles = [element.get("handle") for element in repeated.get("elements", [])]
        require(repeated_handles == [old_handle],
                "unchanged node did not retain handle identity across independent discovery", repeated)
        first_click(client, tab, old_handle, before_click_text, phase, marker)
        if phase == "presented":
            return client.open_unknown

        deadline = time.monotonic() + 5
        while True:
            observed = client.success("get_tab", {"tab_id": tab})
            if observed.get("tab", {}).get("title") == "Pressed":
                break
            require(time.monotonic() < deadline, "click did not change actual tab title", observed)
            time.sleep(0.05)
        after = client.success("get_page_text", {"tab_id": tab, "limit": 4096})
        require("clicked" in after.get("text", ""), "fixture click effect not observed", after)
        # Resolve the detached reference before another discovery can prune it.
        refused(client, "click", {"tab_id": tab, "handle": old_handle}, {"stale_handle"})
        replacement_text = client.success("get_page_text", {"tab_id": tab})
        require(replacement_text.get("title") == "Pressed" and "Replacement" in replacement_text["text"],
                "stale handle affected the replacement", replacement_text)
        replaced = client.success("get_element_handles", {"tab_id": tab, "max_handles": 5})
        replaced_handles = [element.get("handle") for element in replaced.get("elements", [])]
        require(len(replaced_handles) == 1 and replaced_handles[0] and old_handle not in replaced_handles,
                "replacement node reused the original node handle", replaced)
        still_live_old_document_handle = replaced_handles[0]
        # A caller-supplied frame identity must be refused, never silently
        # redirected to the top document in this main-frame-only adapter.
        refused(client, "get_page_text", {"tab_id": tab, "frame_id": "fr_synthetic"},
                {"state_unavailable"})

        previous_gets = fixture.requests()
        fresh_url = fixture.url + "?fresh=1"
        client.success("navigate", {"tab_id": tab, "url": fresh_url})
        navigation = client.success("wait_for_navigation", {"tab_id": tab, "timeout_ms": 5000})
        require(navigation.get("timed_out") is not True, "fresh fixture navigation timed out", navigation)
        require(fixture.requests() > previous_gets, "new document did not issue a fresh fixture GET")
        fresh = client.success("get_page_text", {"tab_id": tab, "limit": 4096})
        require(fresh.get("title") == "WPE Fixture" and "ready" in fresh.get("text", "")
                and "clicked" not in fresh.get("text", ""),
                "fresh document did not reset to the fixed fixture", fresh)
        refused(client, "click", {"tab_id": tab, "handle": still_live_old_document_handle},
                {"stale_handle"})
        fresh_handles = client.success("get_element_handles", {"tab_id": tab, "max_handles": 5})
        new_handles = [element.get("handle") for element in fresh_handles.get("elements", [])]
        require(len(new_handles) == 1 and new_handles[0] and new_handles[0] not in (old_handle, still_live_old_document_handle),
                "fresh document reused its prior live-node handle", fresh_handles)
        untouched = client.success("get_page_text", {"tab_id": tab, "limit": 4096})
        require(untouched.get("title") == "WPE Fixture" and "ready" in untouched.get("text", "")
                and "clicked" not in untouched.get("text", ""),
                "stale handle attempt changed the fresh fixture", untouched)
        refused(client, "screenshot", {"tab_id": tab, "full_page": True}, {"state_unavailable"})
        screenshot = client.success("screenshot", {"tab_id": tab, "max_pixel_size": 640})
        png = base64.b64decode(screenshot.get("data", ""), validate=True)
        require(png.startswith(b"\x89PNG\r\n\x1a\n"), "MCP screenshot is not a PNG", screenshot)
        require(0 < max(screenshot["width"], screenshot["height"]) <= 640,
                "viewport size exceeded requested bound")
        client.success("close_tab", {"tab_id": tab})
        remaining = client.success("list_tabs")
        require(all(item.get("id") != tab for item in remaining.get("tabs", [])),
            "closed fixture tab remains listed", remaining)
        print("UNIX original journey and ownership checks passed", flush=True)
        interaction_fixture(client, fixture, guest, support)
        session_revocation_fixture(discovery, fixture)
        print("REVOCATION session tabs retired, survivor live", flush=True)
        wheel_fixture(client, fixture)
        if guest:
            with subprocess.Popen([str(binary.with_name("crab-mcp")), "--support-dir", str(support)],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proxy:
                stdio = Client(discovery, proxy)
                try:
                    require({row["name"] for row in stdio.call("tools/list", {})["tools"]} == advertised,
                            "stdio discovery mismatch")
                    wheel_fixture(stdio, fixture)
                    interaction_fixture(stdio, fixture, guest, support)
                finally:
                    stdio.close()
            print("STDIO interaction and wheel passed", flush=True)
    finally:
        done.set()
        if watcher is not None:
            watcher.join(timeout=3)
            # Only the main thread writes records. Preserve the sampling time.
            for colour, observed_ms in pixels:
                print("FIRST_PIXEL", hex(colour), observed_ms, flush=True)
        if client is not None:
            client.close()
        stop(process)
        log.close()
        if guest:
            for line in (support / "service.log").read_text(errors="replace").splitlines():
                if line.startswith(("NAV_US ", "TRANSFER ")):
                    print(phase, line, flush=True)
            if phase == "cold" and sys.exc_info()[0] is None:
                transfers = [line for line in (support / "service.log").read_text(errors="replace").splitlines()
                             if line.startswith("TRANSFER ")]
                require(transfers == ["TRANSFER 6 cancelled=1 destination=0 bytes=0"],
                        "expected exactly one cancelled transfer on the survivor view", transfers)
        if process is not None:
            require(process.returncode == 0 and not discovery_path.exists(), "unclean service shutdown")
    return client.open_unknown


def observation_fixture(client, foreign, tab, fixture):
    def navigate(path):
        url = fixture.url.replace("/fixture", path)
        client.success("navigate", {"tab_id":tab, "url":url})
        status = client.success("wait_for_navigation", {"tab_id":tab, "timeout_ms":5000})
        require(status["tab_id"] == tab and status["url"] == url and
                not status["is_loading"] and not status["timed_out"], "observation navigation", status)
        page = client.success("get_page_text", {"tab_id":tab})
        require(page["url"] == url and page["tab_id"] == tab, "observation readback target")
        return page["observation"]

    first = navigate("/observation")
    require(first and first["scope"] == "main" and first["document_id"] and first["child_contexts"] == 1
            and first["seen"] == 21 and first["script_errors"] == 1 and first["dropped"] == 5
            and first["recent"] == [{"kind":"input","trusted":False}] * 15 + [{"kind":"error","trusted":True}],
            "incorrect top-frame signals, attribution or loss", first)
    refused(foreign, "get_page_text", {"tab_id":tab}, {"foreign_item"})
    refused(client, "get_page_text", {"tab_id":tab, "frame_id":"fr_child"}, {"state_unavailable"})
    handles = client.success("get_element_handles", {"tab_id":tab, "selector":"#detach"})
    client.success("click", {"tab_id":tab, "handle":handles["elements"][0]["handle"]})
    after = client.success("get_page_text", {"tab_id":tab})
    require(after["title"] == "Detached" and after["observation"] == dict(first, child_contexts=0),
            "detachment or loss readback failed", after)
    fresh = navigate("/fixture?restored")
    require(fresh["document_id"] != first["document_id"] and fresh["seen"] == fresh["dropped"] == 0
            and not fresh["recent"] and not fresh["child_contexts"], "stale observation", fresh)
    print("OBSERVATION main errors=1 seen=21 dropped=5 children=1->0 reset=1", flush=True)


def session_revocation_fixture(discovery, fixture):
    """Verify ownership is per connection even when every grant is identical."""
    retiring = Client(discovery)
    survivor = Client(discovery)
    foreign = Client(discovery)
    retired_tabs = []
    survivor_tab = None
    try:
        # The endpoint gives every connection the same headless grant; only
        # connection ownership may distinguish these otherwise equal sessions.
        retired_tabs.append(retiring.open_fixture(fixture.url, "WPE Fixture"))
        retired_tabs.append(retiring.open_fixture(fixture.url, "WPE Fixture"))
        survivor_tab = survivor.open_fixture(fixture.url, "WPE Fixture")
        retired_handles = retiring.success("get_element_handles", {
            "tab_id": retired_tabs[0], "max_handles": 5,
        })["elements"]
        survivor_handles = survivor.success("get_element_handles", {
            "tab_id": survivor_tab, "max_handles": 5,
        })["elements"]
        require(retired_handles and survivor_handles, "session fixture handles missing")

        for retired_tab in retired_tabs:
            refused(foreign, "get_page_text", {"tab_id": retired_tab}, {"foreign_item"})
            refused(foreign, "click", {
                "tab_id": retired_tab, "handle": retired_handles[0]["handle"],
            }, {"foreign_item"})

        # A handle is bound to its originating tab/document, not just its owner.
        refused(survivor, "click", {
            "tab_id": survivor_tab, "handle": retired_handles[0]["handle"],
        }, {"stale_handle"})
        intact = survivor.success("get_page_text", {"tab_id": survivor_tab})
        require(intact.get("title") == "WPE Fixture" and "ready" in intact.get("text", ""),
                "cross-tab stale handle changed the surviving tab", intact)

        retiring.close()
        retiring = None
        deadline = time.monotonic() + 5
        while True:
            listed = survivor.success("list_tabs").get("tabs", [])
            remaining = {item.get("id") for item in listed}
            if not any(tab in remaining for tab in retired_tabs):
                break
            require(time.monotonic() < deadline, "disconnected session tabs were not retired", listed)
            time.sleep(0.05)

        for retired_tab in retired_tabs:
            refused(foreign, "get_page_text", {"tab_id": retired_tab}, {"no_such_tab"})
            refused(foreign, "click", {
                "tab_id": retired_tab, "handle": retired_handles[0]["handle"],
            }, {"no_such_tab"})
        live = survivor.success("get_page_text", {"tab_id": survivor_tab})
        require(live.get("title") == "WPE Fixture" and "ready" in live.get("text", ""),
                "retiring a different session disrupted the survivor", live)
        survivor.success("click", {
            "tab_id": survivor_tab, "handle": survivor_handles[0]["handle"],
        })
        require(survivor.success("get_page_text", {"tab_id":survivor_tab})["title"] == "Pressed",
                "surviving tab lost its action target")
        observation_fixture(survivor, foreign, survivor_tab, fixture)
    finally:
        if retiring is not None:
            retiring.close()
        foreign.close()
        survivor.close()


def upload_fixture(client, tab, support):
    inbox = support / "agent-uploads"
    inbox.mkdir(mode=0o700, exist_ok=True)
    (inbox / "hello.txt").write_bytes(b"synthetic-inbox")
    args = {"tab_id":tab, "name":"hello.txt", "selector":"#upload"}
    refused(client, "upload_file", dict(args, name="../escape"), {"unknown_value"})
    refused(client, "upload_file", dict(args, frame_id="fr_invalid"), {"state_unavailable"})
    refused(client, "upload_file", dict(args, selector=".files"), {"ambiguous_element"})
    refused(client, "upload_file", dict(args, selector="#password"), {"not_actionable"})
    refused(client, "upload_file", dict(args, selector="#missing"), {"no_such_element"})
    refused(client, "upload_file", dict(args, name="missing"), {"no_such_file"})
    # A directory symlink must not redirect the service's upload root.
    saved = support / "fixture-inbox"
    inbox.rename(saved)
    try:
        inbox.symlink_to(saved, target_is_directory=True)
        refused(client, "upload_file", args, {"no_such_file"})
    finally:
        inbox.unlink(missing_ok=True)
        saved.rename(inbox)
    link = inbox / "link"
    link.symlink_to("hello.txt")
    refused(client, "upload_file", dict(args, name="link"), {"no_such_file"})
    link.unlink()
    (inbox / "large").write_bytes(b"X" * (1024 * 1024 + 1))
    refused(client, "upload_file", dict(args, name="large"), {"out_of_range"})
    # The first event replaces the element. No change event may reach its replacement.
    unknown = refused(client, "upload_file", dict(args, selector="#replaced"), {"outcome_unknown"})
    require(not unknown["retryable"], "ambiguous file assignment permitted retry")
    result = client.success("upload_file", args)
    require(result["files"] == ["hello.txt"] and result["verified"], "file verification failed", result)
    marker = client.success("wait_for_selector", {"tab_id":tab, "selector":"#file-ok", "timeout_ms":5000})
    require(marker["found"], "page did not observe expected bytes and exact event counts")
    print("UPLOAD regular file, exact readback, refusals and replacement", flush=True)


def interaction_fixture(client, fixture, guest, support):
    """Exercise newly exposed DOM tools against a bounded synthetic loopback page."""
    tab, initial = client.open_fixture(fixture.url.replace("/fixture", "/interactions"),
                                       "WPE Interactions", return_page=True)
    outline = client.success("get_dom_outline", {"tab_id": tab, "max_nodes": 40})
    require(any(item.get("text") == "Interaction fixture" for item in outline.get("headings", [])),
            "DOM outline omitted fixture heading", outline)

    bounded = client.success("get_dom_outline", {"tab_id": tab, "max_nodes": 1})
    require(bounded["node_count"] == len(bounded["outline"]) == 1 and bounded["is_truncated"],
            "outline bound was ignored", bounded)
    refused(client, "get_dom_outline", {"tab_id": tab, "frame_id": "fr_x"}, {"state_unavailable"})

    def handle(selector):
        result = client.success("get_element_handles", {
            "tab_id": tab, "selector": selector, "max_handles": 5,
        })
        require(len(result.get("elements", [])) == 1, "fixture selector was not unique", result)
        return result["elements"][0]

    if guest and os.environ.get("CRAB_HEADLESS_HEADED") == "1":
        presented()
    toggle = {"tab_id":tab, "handle":handle("#toggle")["handle"]}
    client.success("click", toggle)
    # The marker changes only once, before the property-only measurement.
    started = client.success("wait_for_selector", {
        "tab_id":tab, "selector":"#signal[data-started=yes]", "timeout_ms":5000,
    })
    require(started["tab_id"] == tab and started["found"], "edit stream never started", started)
    window = {"tab_id":tab, "quiet_ms":300, "timeout_ms":1000}
    begin = time.time_ns() // 1000000
    busy = client.success("wait_for_content_quiet", window)
    end = time.time_ns() // 1000000
    client.success("click", toggle)
    stopped = client.success("get_page_text", {"tab_id":tab})
    title = stopped["title"]
    trace, _ = json.JSONDecoder().raw_decode(stopped["text"].partition("cadence:")[2])
    samples = [begin, *(t for t in trace["ticks"] if begin <= t <= end), end]
    gap = max(b-a for a, b in zip(samples, samples[1:]))
    print("QUIET_TRACE", client.connection, tab, begin, end, "max_gap_ms", gap,
          json.dumps(trace, separators=(",", ":")), flush=True)
    require("cadence:" + trace["doc"] in initial["text"] and
            stopped["url"] == initial["url"] and stopped["tab_id"] == busy["tab_id"] == tab,
            "quiet wait changed tab or document", busy)
    require(busy["timed_out"] and not busy["settled"], "input events counted as quiet", busy)
    require(trace["active"] <= begin and gap < window["quiet_ms"],
            "fixture did not sustain input cadence", gap)
    require(title.startswith("signals:") and int(title.split(":")[1]) > 1, "no edits", title)
    still = client.success("wait_for_content_quiet", window)
    require(still["tab_id"] == tab and still["settled"] and not still["timed_out"], "stopped edits never settled", still)
    print("QUIET property edits reset interval; stopped edits settled", flush=True)
    field = handle("#name")
    filled = client.success("fill", {
        "tab_id": tab, "handle": field["handle"], "text": "loopback-🍋", "diff": "none",
    })
    require(filled.get("characters") == len("loopback-🍋"), "fill did not report exact input", filled)
    page = client.success("get_page_text", {"tab_id": tab, "limit": 4096})
    require("value: loopback-🍋" in page.get("text", ""), "fill did not change visible input", page)

    def key(name):
        result = client.success("press_key", {"tab_id":tab, "handle":field["handle"],
                                              "key":name, "diff":"none"})
        require(result["delivered"], "missing trusted key pair", name)
    refused(client, "press_key", {"tab_id":tab, "handle":field["handle"], "key":"Tab"},
            {"unsupported_key", "state_unavailable"})
    for name in ("Home", "ArrowRight", "a", "7", "Space", "ArrowLeft", "Backspace"):
        key(name)
    typed = client.success("get_page_text", {"tab_id":tab})
    require("value: la oopback-🍋" in typed["text"], "native key edits or caret placement failed", typed)
    key("End")
    key(".")
    require("value: la oopback-🍋." in client.success("get_page_text", {"tab_id":tab})["text"],
            "End did not move the caret to the end")
    print("KEYBOARD trusted editing and selection effects", flush=True)
    client.success("fill", {"tab_id":tab, "handle":field["handle"], "text":"loopback-🍋", "diff":"none"})

    upload_fixture(client, tab, support)
    choice = handle("#choice")
    selected = client.success("select_option", {
        "tab_id": tab, "handle": choice["handle"], "value": "b", "diff": "none",
    })
    require(selected.get("verified") and client.success("get_page_text", {"tab_id":tab})["title"] == "choice:b",
            "handle/value selection failed", selected)
    selected = client.success("select_option", {
        "tab_id": tab, "selector": "#by-label", "label": "Gamma", "diff": "none",
    })
    require(selected.get("verified") and client.success("get_page_text", {"tab_id":tab})["title"] == "label:y",
            "selector/label selection failed", selected)
    refused(client, "select_option", {"tab_id":tab, "selector":"#choice", "value":"c"}, {"disabled_option"})

    submit = handle("#submit")
    refused(client, "press_key", {"tab_id":tab, "handle":submit["handle"], "key":"Enter",
                                   "modifiers":"shift"}, {"state_unavailable"})
    client.success("press_key", {
        "tab_id": tab, "handle": submit["handle"], "key": "Enter", "diff": "none",
    })
    page = client.success("get_page_text", {"tab_id": tab, "limit": 4096})
    require(page["title"] == "down:Enter up:Enter", "trusted Enter pair missing", page)
    require("submitted:loopback-🍋" in page.get("text", ""), "Enter did not submit focused ordinary control", page)

    coordinate = handle("#coordinate")["box"]
    clicked = client.success("click_at", {
        "tab_id": tab, "x": coordinate["x"] + coordinate["width"] / 2,
        "y": coordinate["y"] + coordinate["height"] / 2, "diff": "none",
    })
    require(clicked.get("delivered") is True, "CSS-coordinate click was not delivered", clicked)
    page = client.success("get_page_text", {"tab_id": tab, "limit": 4096})
    require("coordinate-clicked" in page.get("text", ""), "CSS-coordinate click had no effect", page)

    refused(client, "fill", {"tab_id":tab, "handle":field["handle"], "text":"wrong"}, {"stale_handle"})
    refused(client, "click_at", {"tab_id":tab, "x":99999, "y":10}, {"outside_viewport"})
    far = handle("#far")
    require(far.get("box", {}).get("y", 0) > 600, "scroll target was not initially offscreen", far)
    brought = client.success("scroll_into_view", {"tab_id": tab, "handle": far["handle"]})
    require(brought.get("in_viewport") is True and brought["scroll"]["y"] > 0, "same handle was not brought into view", brought)

    visible = handle("#far")
    require(visible["handle"] == far["handle"] and visible["in_viewport"], "target not visible", visible)
    client.success("click", {"tab_id":tab, "handle":far["handle"]})
    require("far-clicked" in client.success("get_page_text", {"tab_id":tab})["text"], "far target click failed")

    disabled = handle("#disabled")
    refused(client, "fill", {
        "tab_id": tab, "handle": disabled["handle"], "text": "no", "diff": "none",
    }, {"disabled"})
    password = handle("#password")
    refused(client, "press_key", {"tab_id":tab, "handle":password["handle"], "key":"a"}, {"forbidden_field"})
    refused(client, "fill", {
        "tab_id": tab, "handle": password["handle"], "text": "no", "diff": "none",
    }, {"forbidden_field"})
    refused(client, "select_option", {
        "tab_id": tab, "selector": ".duplicate", "value": "1", "diff": "none",
    }, {"ambiguous_element"})
    client.success("close_tab", {"tab_id": tab})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--guest", action="store_true", help="run guest-only process, presentation and stdio checks")
    args = parser.parse_args()
    require(sys.platform.startswith("linux"), "this integration gate is Linux-only")
    binary = args.binary.resolve()
    require(binary.is_file() and os.access(binary, os.X_OK), "binary must exist and be executable", binary)
    # First child process invocation: identify WPE before any browser mode starts.
    help_result = subprocess.run(
        [str(binary), "--help"], capture_output=True, text=True, timeout=5, check=False,
    )
    require(help_result.returncode == 0 and "Linux WPE" in help_result.stdout,
            "binary help did not identify the Linux WPE build; refusing to start any browser",
            {"code": help_result.returncode, "stdout": help_result.stdout[-1000:]})
    with tempfile.TemporaryDirectory(prefix="crab-wpe-integration-") as temporary:
        root = Path(temporary)
        broken_keymap(binary, root)
        errors = []
        try:
            journey(binary, root / "journey")
        except AssertionError as failure:
            errors.append(failure)
        # Keep the independent service checks available even after a failed
        # journey. Every phase gets a fresh service and page; no click replay.
        phases = ["cold"]
        if args.guest and os.environ.get("CRAB_HEADLESS_HEADED") == "1":
            phases.append("presented")
        if args.guest:
            phases.append("paint")
        with LocalFixture() as fixture:
            for phase in phases:
                support = root / phase
                support.mkdir(mode=0o700)
                try:
                    count = agent(binary, support, fixture, args.guest, phase)
                    if phase == "cold":
                        unknown = count
                except Exception as failure:
                    failure.add_note(f"first input: {phase}")
                    errors.append(failure)
        if errors:
            raise ExceptionGroup("WPE integration failures", errors)
    print(json.dumps({"result": "pass", "checks": ["broken-keymap-refusal", "journey", "sandboxed-unix-mcp", "fixture-input", "interaction-effects", "upload", "wheel", "disconnect-revocation"],
                      "open_tab_outcome_unknown": unknown}))


if __name__ == "__main__":
    main()
