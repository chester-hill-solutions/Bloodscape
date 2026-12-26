#!/usr/bin/env python3
"""Drive a running CrabScape shell over its local control socket.

The app opens `<support>/shell-control.sock` with `--agent-ui` (or
`CRAB_RUST_AGENT_UI=1`). Requests are JSON lines; each is applied on the UI
thread, in call order, and answered with the shell's state.

  shell-control.py --support /tmp/x state
  shell-control.py --support /tmp/x new_window [url]
  shell-control.py --support /tmp/x --window <id> focus_window
  shell-control.py --support /tmp/x --window <id> tear_out [item-id]
  shell-control.py --support /tmp/x --window <id> move_tab_to_window <target-window> [item-id]
  shell-control.py --support /tmp/x --window <id> close_window
  shell-control.py --support /tmp/x reopen_window
  shell-control.py --support /tmp/x --window <id> reopen_tab
  shell-control.py --support /tmp/x navigate https://example.com
  shell-control.py --support /tmp/x split [row|column]
  shell-control.py --support /tmp/x rotate_panes
  shell-control.py --support /tmp/x resize_split <split-id> 0.35
  shell-control.py --support /tmp/x equalize_panes
  shell-control.py --support /tmp/x move_tab_beside <item> <target> left|right|top|bottom|center
  shell-control.py --support /tmp/x pane_menu <item>
  shell-control.py --support /tmp/x move_tab left|right [item]
  shell-control.py --support /tmp/x new_tab
  shell-control.py --support /tmp/x select_tab <item-id>
  shell-control.py --support /tmp/x focus_page <item-id>
  shell-control.py --support /tmp/x close_tab [item-id]
  shell-control.py --support /tmp/x toggle_sidebar
  shell-control.py --support /tmp/x quit
"""

import argparse
import json
import socket
import sys
from pathlib import Path


def request(path: Path, payload: dict) -> dict:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(15)
        client.connect(str(path))
        client.sendall((json.dumps(payload) + "\n").encode())
        data = b""
        while not data.endswith(b"\n"):
            chunk = client.recv(65536)
            if not chunk:
                break
            data += chunk
    return json.loads(data.decode() or "{}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--support", type=Path, required=True)
    parser.add_argument("--window", help="Browser window ID from state (defaults to the focused window)")
    parser.add_argument("op")
    parser.add_argument("args", nargs="*")
    namespace = parser.parse_args()
    payload = {"op": namespace.op}
    if namespace.window:
        payload["window_id"] = namespace.window
    match namespace.op:
        case "navigate" | "new_window" | "new_tab":
            if namespace.args:
                payload["url"] = namespace.args[0]
        case "move_tab_to_window":
            if not namespace.args:
                parser.error("move_tab_to_window needs a target window")
            payload["target_window"] = namespace.args[0]
            if len(namespace.args) > 1:
                payload["item"] = namespace.args[1]
        case "select_tab" | "close_tab" | "focus_page" | "tear_out":
            if namespace.args:
                payload["item"] = namespace.args[0]
        case "resize_split":
            payload["split"], payload["fraction"] = namespace.args[0], float(namespace.args[1])
        case "split":
            if namespace.args:
                payload["axis"] = namespace.args[0]
        case "pane_menu":
            payload["item"] = namespace.args[0]
        case "move_tab":
            payload["direction"] = namespace.args[0]
            if len(namespace.args) > 1:
                payload["item"] = namespace.args[1]
        case "move_tab_beside":
            payload["item"], payload["target"], payload["position"] = (
                namespace.args[0],
                namespace.args[1],
                namespace.args[2],
            )
    reply = request(namespace.support / "shell-control.sock", payload)
    print(json.dumps(reply, indent=2))
    return 0 if reply.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
