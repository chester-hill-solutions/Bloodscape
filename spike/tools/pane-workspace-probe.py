#!/usr/bin/env python3
"""Verify mixed pane layouts against real CEF using only disposable local state.

    python3 spike/tools/pane-workspace-probe.py --app dist/CrabScape-Panes.app
    python3 spike/tools/pane-workspace-probe.py --app /private/tmp/CrabScape-Pane-QA.app --native-qa
    python3 spike/tools/pane-workspace-probe.py --app /private/tmp/CrabScape-Pane-QA.app --cursor-qa corner
    python3 spike/tools/pane-workspace-probe.py --app /private/tmp/CrabScape-Pane-QA.app --focus-qa

The ordinary run requires two natural process exits and checks saved placement after
relaunch. Native QA leaves three unfinished forms open for computer-use interaction,
publishes bounded read-only state, then quits when its printed finish marker is created.
No existing browsing profile, model inference, or OS event injection is used.
"""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time


class FixtureHandler(BaseHTTPRequestHandler):
    cursor_qa_mode = None
    cursor_dark_page = False

    def do_GET(self):
        names = {"/pane/a": "a", "/pane/b": "b", "/pane/c": "c", "/pane/foreign": "foreign"}
        name = names.get(self.path)
        if name is None:
            self.send_error(404)
            return
        content = """<!doctype html><meta charset="utf-8"><title>Pane %s</title>
<style>body{margin:20px;font:15px sans-serif}input{width:160px;max-width:80vw}button{display:block;margin-top:12px}</style>
<h1>Pane fixture %s</h1><p>Independent live page: %s 🦀</p>
<input id="draft" aria-label="Unfinished draft %s" oninput="document.querySelector('#echo').textContent='Draft: '+this.value">
<p id="echo">Draft: </p><button onclick="document.querySelector('#submitted').textContent='Submitted'">Submit</button>
<p id="submitted">Not submitted</p>
""" % (name.upper(), name, name, name)
        if self.cursor_qa_mode is not None and name == "a":
            content += """<p id="cursor-action">Input clicks: 0</p>
<script>{let clicks=0;document.querySelector('#draft').addEventListener('click',()=>{
document.querySelector('#cursor-action').textContent='Input clicks: '+(++clicks)})}</script>"""
        if self.cursor_qa_mode == "corner" and name == "a":
            content += """<button id="cursor-corner" aria-label="Harmless corner target"
style="position:fixed;right:2px;bottom:2px;width:18px;height:18px;padding:0;margin:0;overflow:hidden;font-size:5px"
onclick="document.querySelector('#cursor-action').textContent='Corner clicks: 1'">Corner</button>"""
        if self.cursor_dark_page and name == "a":
            content += "<style>body{background:#16181d;color:#f5f6fa}input,button{background:#f5f6fa;color:#16181d}</style>"
        content = content.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(content)

    def log_message(self, *_arguments):
        pass


def wait_for_file(process, path, timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.is_file():
            return
        status = process.poll()
        if status is not None:
            raise RuntimeError(f"browser exited with status {status} before writing {path.name}")
        time.sleep(0.1)
    raise RuntimeError(f"no {path.name} within {timeout} seconds; the app must contain the DEBUG pane probe")


def report(path):
    steps = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(steps, list) or not steps:
        raise RuntimeError("pane probe did not return a nonempty step report")
    complete = False
    failed = False
    for step in steps:
        if not isinstance(step, dict) or not isinstance(step.get("name"), str):
            raise RuntimeError("malformed pane probe step")
        passed = step.get("status") == "passed"
        print(f"{'PASS' if passed else 'FAIL'} {step['name']}", flush=True)
        if not passed:
            failed = True
            print("  " + str(step.get("detail", "missing detail")), flush=True)
        if step["name"] == "complete" and passed:
            complete = True
    if not complete:
        print("FAIL no successful complete step", flush=True)
    return complete and not failed


def require_graceful_exit(process, support, phase):
    started = time.monotonic()
    try:
        status = process.wait(timeout=10)
    except subprocess.TimeoutExpired as error:
        sample_path = support / f"{phase}-quit-sample.txt"
        diagnostics_path = support / f"{phase}-quit-diagnostics.json"
        diagnostics = {"pid": process.pid, "quit_deadline_seconds": 10,
                       "status_before_sample": process.poll(), "sample_path": str(sample_path),
                       "sample_diagnostic_bound_seconds": 30}
        sampling_started = time.monotonic()
        try:
            sampled = subprocess.run(["/usr/bin/sample", str(process.pid), "1", "1", "-mayDie", "-file", str(sample_path)],
                                     capture_output=True, text=True, timeout=30)
            diagnostics.update({"sample_returncode": sampled.returncode,
                                "sample_stdout": sampled.stdout[-4_096:], "sample_stderr": sampled.stderr[-4_096:]})
        except OSError as sampling_error:
            diagnostics["sample_error"] = str(sampling_error)
        except subprocess.TimeoutExpired as sampling_error:
            diagnostics["sample_error"] = "sample exceeded its thirty-second diagnostic bound"
            for name, output in (("sample_stdout", sampling_error.stdout), ("sample_stderr", sampling_error.stderr)):
                if output:
                    diagnostics[name] = (output.decode("utf-8", errors="replace") if isinstance(output, bytes) else output)[-4_096:]
        diagnostics.update({"sampling_elapsed_seconds": round(time.monotonic() - sampling_started, 3),
                            "sample_file_exists": sample_path.is_file(),
                            "status_after_sample": process.poll()})
        diagnostics_path.write_text(json.dumps(diagnostics, indent=2) + "\n", encoding="utf-8")
        exit_note = ("still running" if diagnostics["status_after_sample"] is None
                     else f"exited with status {diagnostics['status_after_sample']} during diagnostics")
        raise RuntimeError(f"{phase}: browser exceeded the 10-second quit deadline ({exit_note}); diagnostic {diagnostics_path}") from error
    if status != 0:
        raise RuntimeError(f"{phase}: browser exited with status {status}")
    print(f"PASS {phase} natural process exit ({time.monotonic() - started:.2f}s observed wait)", flush=True)


def stop_owned_process(process):
    if process is None or process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=3)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=3)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=Path(__file__).resolve().parents[2] / "dist/CrabScape-Panes.app")
    parser.add_argument("--native-qa", action="store_true", help="Leave a disposable native fixture open until its finish marker appears")
    parser.add_argument("--cursor-qa", choices=("click", "type", "corner"),
                        help="Prepare one authorized synthetic agent action and leave its pointer visible; implies --native-qa")
    parser.add_argument("--cursor-dark-page", action="store_true",
                        help="Use a dark synthetic page for cursor contrast inspection; requires --cursor-qa")
    parser.add_argument("--focus-qa", action="store_true",
                        help="Start the disposable native fixture with A expanded; implies --native-qa")
    args = parser.parse_args()
    if args.cursor_dark_page and not args.cursor_qa:
        parser.error("--cursor-dark-page requires --cursor-qa")
    if args.cursor_qa or args.focus_qa:
        args.native_qa = True
    executable = args.app.expanduser().resolve() / "Contents/MacOS/CrabApp"
    if not executable.is_file() or not os.access(executable, os.X_OK):
        parser.error(f"missing app executable: {executable}")

    support = Path(tempfile.mkdtemp(prefix="crab-pane-workspace-", dir="/private/tmp"))
    result = support / "pane-workspace-smoke.json"
    log_path = support / "app.log"
    (support / "settings.json").write_text(json.dumps({"settings": {
        "restoreSessionOnLaunch": True,
        "remoteDebuggingEnabled": False,
        "agentHTTPEnabled": False,
        "persistAgentSessions": False,
        "homepage": "about:blank",
        "newTabURL": "about:blank",
    }}, indent=2) + "\n", encoding="utf-8")
    print(f"Evidence directory: {support}", flush=True)
    print(f"App log: {log_path}", flush=True)
    server = None
    server_thread = None
    process = None
    outcome = 1
    try:
        FixtureHandler.cursor_qa_mode = args.cursor_qa
        FixtureHandler.cursor_dark_page = args.cursor_dark_page
        server = ThreadingHTTPServer(("127.0.0.1", 0), FixtureHandler)
        server_thread = threading.Thread(target=server.serve_forever, daemon=True)
        server_thread.start()
        environment = os.environ.copy()
        for key in list(environment):
            if key.startswith("CRAB_COOP_") or key.startswith("CRAB_PANE_"):
                environment.pop(key)
        environment.update({
            "CRAB_SUPPORT_DIR": str(support),
            "CRAB_PANE_SMOKE_URL": f"http://127.0.0.1:{server.server_port}/pane",
            "CRAB_PANE_SMOKE_PHASE": "write",
            "CRAB_CDP": "off",
            "CRAB_AGENT_HTTP": "off",
            "CRAB_CDP_PORT": "0",
            "CRAB_HTTP_PORT": "0",
        })
        if args.native_qa:
            environment["CRAB_PANE_NATIVE_QA"] = "1"
        if args.cursor_qa:
            environment["CRAB_PANE_CURSOR_QA"] = args.cursor_qa
        if args.focus_qa:
            environment["CRAB_PANE_FOCUS_QA"] = "1"
        with log_path.open("wb") as log:
            process = subprocess.Popen([str(executable)], env=environment, stdout=log,
                                       stderr=subprocess.STDOUT, start_new_session=True)
            print(f"Disposable browser PID: {process.pid}", flush=True)
            if args.native_qa:
                ready = support / "pane-native.ready"
                state = support / "pane-native-state.json"
                finish = support / "pane-native.finish"
                wait_for_file(process, ready, 90)
                print(f"Native fixture ready: {ready}", flush=True)
                print(f"Read-only state: {state}", flush=True)
                print(f"Finish marker: {finish}", flush=True)
                # The app publishes state but never injects pointer/keyboard events. A caller
                # operates only this identified fixture, then creates the local finish marker.
                wait_for_file(process, result, 1_830)
                outcome = 0 if report(result) else 1
                if outcome == 0:
                    require_graceful_exit(process, support, "native-qa")
            else:
                wait_for_file(process, result, 90)
                if not report(result):
                    raise RuntimeError("first pane workspace run failed")
                require_graceful_exit(process, support, "first-launch")
                (support / "first-launch-smoke.json").write_bytes(result.read_bytes())
                result.unlink()
                environment["CRAB_PANE_SMOKE_PHASE"] = "read"
                process = subprocess.Popen([str(executable)], env=environment, stdout=log,
                                           stderr=subprocess.STDOUT, start_new_session=True)
                print(f"Relaunched disposable browser PID: {process.pid}", flush=True)
                wait_for_file(process, result, 45)
                outcome = 0 if report(result) else 1
                if outcome == 0:
                    require_graceful_exit(process, support, "restored-launch")
    except KeyboardInterrupt:
        print("FAIL probe interrupted", flush=True)
        outcome = 130
    except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired) as error:
        print(f"FAIL {error}", flush=True)
        outcome = 1
    finally:
        try:
            stop_owned_process(process)
        except (OSError, subprocess.TimeoutExpired) as error:
            print(f"FAIL test-owned process cleanup: {error}", flush=True)
            outcome = 1
        if server is not None:
            server.shutdown()
            server.server_close()
        if server_thread is not None:
            server_thread.join(timeout=2)
        print(f"Retained evidence: {support}", flush=True)
    return outcome


if __name__ == "__main__":
    sys.exit(main())
