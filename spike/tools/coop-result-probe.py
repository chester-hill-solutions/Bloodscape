#!/usr/bin/env python3
"""Isolated native work-result fixture; the person explicitly shares its tab in UI.

The local peer fills one fixture field and submits a claim for review. It never
submits the fixture form. Operate Check result and the form through native UI;
quit the app normally or create .stop in the printed support directory to finish.
No existing profile, global client configuration, or outside website is used.
"""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import threading
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    args = parser.parse_args()
    executable = args.app.resolve() / "Contents/MacOS/CrabApp"
    if not executable.is_file():
        parser.error("--app must contain Contents/MacOS/CrabApp")
    helper = runpy.run_path(str(Path(__file__).with_name("coop-handoff-probe.py")))
    browser_type = runpy.run_path(str(Path(__file__).with_name("coop-engine-probe.py")))["Browser"]
    support = Path(tempfile.mkdtemp(prefix="crab-result-ui-", dir="/private/tmp"))
    server = ThreadingHTTPServer(("127.0.0.1", 0), helper["FixtureHandler"])
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_port}/form"
    (support / "settings.json").write_text(json.dumps({"settings": {
        "persistAgentSessions": False, "remoteDebuggingEnabled": False,
        "agentHTTPEnabled": False, "restoreSessionOnLaunch": True,
        "homepage": url, "newTabURL": "about:blank"}}), encoding="utf-8")
    environment = os.environ.copy()
    for key in tuple(environment):
        if key.startswith("CRAB_COOP_"):
            environment.pop(key)
    environment.update(CRAB_SUPPORT_DIR=str(support), CRAB_CDP="off", CRAB_AGENT_HTTP="off",
                       CRAB_CDP_PORT="0", CRAB_HTTP_PORT="0")
    events = []
    process = None
    peer = None
    work_id = None
    resubmitted = False
    outcome = 0

    def record(kind, **values):
        event = {"event": kind, **values}
        events.append(event)
        (support / "result-peer-events.json").write_text(json.dumps(events, indent=2, ensure_ascii=False), encoding="utf-8")
        print(json.dumps(event, ensure_ascii=False), flush=True)

    print("Support:", support, flush=True)
    print("Fixture:", url, flush=True)
    try:
        with (support / "app.log").open("ab") as log:
            process = subprocess.Popen([str(executable)], env=environment,
                stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        record("app_started", pid=process.pid)
        while not (support / ".stop").exists():
            if process.poll() is not None:
                record("app_exited", code=process.returncode)
                outcome = 0 if process.returncode == 0 else 1
                break
            if peer is None and (support / "agent-surface.json").exists():
                peer = browser_type(support, client_name="Result QA agent")
                record("peer_connected")
            if peer is not None and work_id is None:
                shared = peer.call("get_cooperation").get("sharedTabs", [])
                # The person must explicitly grant this fixture tab through the native controls.
                if shared:
                    tab_id = shared[0]["tabID"]
                    text = peer.text(tab_id)
                    if "The Cedar shuttle leaves at 09:15" not in text:
                        raise AssertionError("the explicitly shared tab is not the local fixture")
                    handle = peer.handle(tab_id, "#draft")
                    peer.call("fill", tab_id=tab_id, handle=handle, text="native result 🦀")
                    deadline = time.monotonic() + 5
                    while "Draft: native result 🦀" not in peer.text(tab_id):
                        if time.monotonic() >= deadline:
                            raise AssertionError("the fixture never echoed the prepared input")
                        time.sleep(0.05)
                    result = peer.call("submit_work", title="Prepared shuttle draft",
                        summary="The draft is prepared for your review. The form has not been submitted by this fixture agent.",
                        tab_ids=json.dumps([tab_id]))
                    work_id = result["id"]
                    record("claim_submitted", work_id=work_id, tab_id=tab_id)
            if peer is not None and work_id is not None and (support / ".check-wire").exists():
                (support / ".check-wire").unlink()
                payload = peer.call("list_work")
                (support / "agent-work-payload.json").write_text(json.dumps(payload, indent=2), encoding="utf-8")
                record("agent_work_payload_captured")
            if peer is not None and work_id is not None and not resubmitted and (support / ".resubmit-without-pages").exists():
                items = peer.call("list_work").get("items", [])
                work = next((item for item in items if item.get("id") == work_id), None)
                if work is not None and work.get("state") == "changesRequested":
                    peer.call("submit_work", work_id=work_id, title="Updated shuttle claim",
                        summary="This revised fixture claim has no referenced page. Review it before checking again.",
                        tab_ids="[]")
                    resubmitted = True
                    record("claim_resubmitted_without_pages", work_id=work_id)
            time.sleep(0.15)
    except Exception as error:
        if process is not None and process.poll() == 0:
            record("app_exited", code=0)
        else:
            record("fixture_failed", error=str(error))
            outcome = 1
    finally:
        if peer is not None:
            try:
                peer.close()
            except Exception:
                pass
        helper["stop_owned_process"](process)
        server.shutdown()
        server.server_close()
        record("fixture_stopped")
    return outcome


if __name__ == "__main__":
    raise SystemExit(main())
