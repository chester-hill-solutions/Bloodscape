#!/usr/bin/env python3
"""Disposable native setup fixture with independently controlled connection stages.

Launch a separately identified QA app with --app PATH. In the printed support
directory, create .connect, .pickup and .reply in order to release those stages.
Create .disconnect to end the peer, and .stop to clean up. The native UI is
operated separately; this fixture never clicks, captures, or changes UI focus.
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
    helpers = runpy.run_path(str(Path(__file__).with_name("coop-handoff-probe.py")))
    browser_type = runpy.run_path(str(Path(__file__).with_name("coop-engine-probe.py")))["Browser"]
    support = Path(tempfile.mkdtemp(prefix="crab-setup-ui-", dir="/private/tmp"))
    server = ThreadingHTTPServer(("127.0.0.1", 0), helpers["FixtureHandler"])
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
    process = None
    peer = None
    pending = {}
    answered = set()
    events = []
    outcome = 0

    def record(kind, **values):
        event = {"event": kind, **values}
        events.append(event)
        (support / "setup-peer-events.json").write_text(json.dumps(events, indent=2), encoding="utf-8")
        print(json.dumps(event), flush=True)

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
                if process.returncode != 0:
                    outcome = 1
                break
            if (support / ".disconnect").exists():
                if peer is not None:
                    peer.close()
                    peer = None
                    record("peer_disconnected")
            elif peer is None and (support / ".connect").exists() and (support / "agent-surface.json").exists():
                peer = browser_type(support, client_name="Setup QA agent")
                record("peer_connected")
            if peer is not None and (support / ".pickup").exists():
                turns = peer.call("get_person_turns", limit="20").get("turns", [])
                if not any(event["event"] == "pickup_observed" for event in events):
                    record("pickup_observed")
                for turn in turns:
                    if turn["id"] not in pending:
                        pending[turn["id"]] = turn
                        record("request_received", id=turn["id"], question=turn["question"],
                               context_url=turn["context"]["url"], context_text=turn["context"]["text"])
                if (support / ".reply").exists():
                    for turn_id, turn in pending.items():
                        if turn_id in answered:
                            continue
                        quote = "The Cedar shuttle leaves at 09:15 and carries six passengers."
                        excerpt = turn["context"]["text"]
                        peer.call("answer_turn", turn_id=turn_id,
                            answer="The Cedar shuttle leaves at 09:15 and carries six passengers. This is a local setup QA reply.",
                            source_quotes=json.dumps([quote] if quote in excerpt else []))
                        answered.add(turn_id)
                        record("reply_accepted", id=turn_id)
            time.sleep(0.1)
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
        helpers["stop_owned_process"](process)
        server.shutdown()
        server.server_close()
        record("fixture_stopped")
    return outcome


if __name__ == "__main__":
    raise SystemExit(main())
