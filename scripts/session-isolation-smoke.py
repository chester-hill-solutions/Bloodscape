#!/usr/bin/env python3
"""Test two agents preparing separate drafts, plus a read-only observer.

Run: python3 scripts/session-isolation-smoke.py --app dist/CrabScape.app
Uses synthetic pages and a disposable profile; retains logs and JSON evidence.
"""

import argparse
import http.server
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import threading
import time
import traceback


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=Path("dist/CrabScape.app"))
    args = parser.parse_args()
    executable = args.app.resolve() / "Contents/MacOS/CrabApp"
    if not executable.is_file():
        parser.error("--app must contain Contents/MacOS/CrabApp")

    repo = Path(__file__).resolve().parents[1]
    driver = runpy.run_path(str(repo / "spike/tools/coop-engine-probe.py"))
    browser, tool_error = driver["Browser"], driver["ToolError"]
    support = Path(tempfile.mkdtemp(prefix="crab-session-isolation-", dir="/private/tmp"))
    (support / "settings.json").write_text(json.dumps({"settings": {
        "persistAgentSessions": False, "remoteDebuggingEnabled": False,
        "agentHTTPEnabled": False, "restoreSessionOnLaunch": False,
        "homepage": "about:blank", "newTabURL": "about:blank"}}))
    environment = {key: value for key, value in os.environ.items() if not key.startswith("CRAB_")}
    environment.update(CRAB_SUPPORT_DIR=str(support), CRAB_CDP="off", CRAB_AGENT_HTTP="off")
    peers = []
    results = []
    process = None
    server = None
    stage = "fresh browser startup"

    def passed(name, detail):
        results.append({"case": name, "passed": True, "detail": detail})
        print("PASS " + name, flush=True)

    def refused(peer, tool, reason, **arguments):
        try:
            peer.call(tool, **arguments)
        except tool_error as error:
            if reason not in str(error):
                raise AssertionError(f"{tool} failed for an unexpected reason: {error}") from error
        else:
            raise AssertionError(f"{tool} unexpectedly succeeded")

    print("Evidence directory:", support, flush=True)
    try:
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                body = driver["FIXTURE"].encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *_arguments):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        with (support / "app.log").open("wb") as log:
            process = subprocess.Popen([str(executable)], env=environment,
                stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
            deadline = time.monotonic() + 20
            while not (support / "agent-surface.json").is_file():
                if process.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("disposable browser did not publish discovery")
                time.sleep(0.05)

            stage = "connect agent A"
            first = browser(support, client_name="Draft agent A")
            peers.append(first)
            stage = "connect agent B"
            second = browser(support, client_name="Draft agent B")
            peers.append(second)
            page = f"http://127.0.0.1:{server.server_port}/"
            stage = "open agent A's page"
            tab_a = first.call("open_tab", url=page)["tab_id"]
            stage = "open agent B's page"
            tab_b = second.call("open_tab", url=page)["tab_id"]
            stage = "locate both draft fields"
            field_a = first.handle(tab_a, "#field")
            field_b = second.handle(tab_b, "#field")

            stage = "two agents independently prepare Unicode drafts"
            first.call("fill", tab_id=tab_a, handle=field_a, text="Agent A 🦀")
            second.call("fill", tab_id=tab_b, handle=field_b, text="Agent B café")
            assert "Value: Agent A 🦀" in first.text(tab_a)
            assert "Value: Agent B café" in second.text(tab_b)
            passed(stage, "Both live sessions filled and read their own renderer-backed fields.")

            stage = "another agent cannot read, edit, navigate or close the first draft"
            for tool, arguments in (
                ("get_page_text", {}),
                ("fill", {"handle": field_a, "text": "wrong agent"}),
                ("navigate", {"url": "about:blank"}),
                ("close_tab", {}),
            ):
                refused(second, tool, "another session", tab_id=tab_a, **arguments)
            assert "Value: Agent A 🦀" in first.text(tab_a)
            passed(stage, "Four cross-session operations were refused and the original draft remained intact.")

            stage = "a read-only observer can inspect metadata but cannot acquire a writer"
            observer = browser(support, client_name="Read-only reviewer", read_only=True)
            peers.append(observer)
            assert observer.call("list_tabs")["count"] >= 2
            refused(observer, "fill", "read-only connection", tab_id=tab_b,
                    handle=field_b, text="observer must not write")
            refused(observer, "open_tab", "read-only connection", url="about:blank")
            assert "Value: Agent B café" in second.text(tab_b)
            passed(stage, "Observer metadata remained available; writes and new tabs were denied.")

            stage = "submitted review work stays with its originating agent"
            work = first.call("submit_work", title="Agent A draft", summary="Prepared, not submitted.",
                              tab_ids=json.dumps([tab_a]))
            assert work["id"] in {item["id"] for item in first.call("list_work")["items"]}
            assert not second.call("list_work")["items"]
            passed(stage, "Agent A could retrieve its claim; Agent B could not see it.")

            stage = "one agent disconnects while the other keeps working"
            first.close()
            peers.remove(first)
            second.call("fill", tab_id=tab_b, handle=field_b, text="Agent B continues 🦀")
            assert "Value: Agent B continues 🦀" in second.text(tab_b)
            assert observer.call("list_tabs")["count"] >= 1
            passed(stage, "Agent B's next edit and the observer's metadata read both succeeded.")

            stage = "a replacement connection does not inherit private work"
            replacement = browser(support, client_name="Replacement agent A")
            peers.append(replacement)
            assert not replacement.call("list_work")["items"]
            passed(stage, "Reconnecting did not transfer the earlier session's review claims.")
        return 0
    except Exception as error:
        results.append({"case": stage, "passed": False, "detail": str(error)})
        print(f"FAIL {stage}: {error}", flush=True)
        traceback.print_exc()
        return 1
    finally:
        for peer in reversed(peers):
            peer.close()
        if process is not None and process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=3)
                print("Fixture cleanup required force termination; graceful quit was not tested.", flush=True)
        if server is not None:
            server.shutdown()
            server.server_close()
        (support / "session-isolation.json").write_text(json.dumps(results, indent=2) + "\n")
        print("Retained evidence:", support, flush=True)


if __name__ == "__main__":
    raise SystemExit(main())
