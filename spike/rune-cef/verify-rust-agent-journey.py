#!/usr/bin/env python3
"""Exercise only the opt-in disposable Rust owned-tab provider through its actual MCP socket."""
import argparse
import hashlib
import http.server
import json
from pathlib import Path
import socket
import stat
import threading
import time


class Client:
    def __init__(self, discovery, name):
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.settimeout(35)
        self.socket.connect(discovery["socket"])
        self.file = self.socket.makefile("rb")
        self.history = []
        self.sequence = 0
        self.call("initialize", {"protocolVersion": "2025-11-25", "clientInfo": {"name": name}})

    def send(self, method, params):
        self.sequence += 1
        request = {"jsonrpc": "2.0", "id": self.sequence, "method": method, "params": params}
        self.socket.sendall((json.dumps(request) + "\n").encode())
        return request

    def call(self, method, params):
        request = self.send(method, params)
        raw = self.file.readline(4 * 1024 * 1024)
        assert raw.endswith(b"\n"), "complete bounded response required"
        response = json.loads(raw)
        assert response["id"] == request["id"] and "error" not in response, response
        self.history.append({"request": request, "response": response})
        return response["result"]

    def tool(self, name, arguments=None):
        return self.call("tools/call", {"name": name, "arguments": arguments or {}})

    def success(self, name, arguments=None):
        answer = self.tool(name, arguments)
        assert not answer.get("isError"), answer
        envelope = json.loads(answer["content"][0]["text"])
        assert answer["structuredContent"] == envelope
        assert envelope["tool"] == name and envelope["call_id"].startswith("call_")
        return envelope, json.loads(envelope["data"])

    def success_after_context_ready(self, name, arguments, timeout=30):
        deadline = time.monotonic() + timeout
        while True:
            answer = self.tool(name, arguments)
            if not answer.get("isError"):
                envelope = json.loads(answer["content"][0]["text"])
                assert answer["structuredContent"] == envelope, answer
                assert envelope["tool"] == name and envelope["call_id"].startswith("call_")
                return envelope, json.loads(envelope["data"])
            details = answer.get("structuredContent", {})
            retryable_context = (
                details.get("code") == "state_unavailable"
                and "request context" in details.get("hint", "")
                and "still initializing" in details.get("hint", "")
            )
            assert retryable_context and time.monotonic() < deadline, answer
            time.sleep(0.25)

    def refused(self, name, arguments, code):
        answer = self.tool(name, arguments)
        assert answer["isError"] is True and answer["structuredContent"]["code"] == code, answer
        return answer

    def denied_for_capability(self, name, arguments, capability):
        answer = self.tool(name, arguments)
        assert answer["isError"] is True, answer
        details = answer["structuredContent"]
        assert details["code"] == "denied", answer
        assert details["missing_capability"] == capability, answer
        return answer

    def close(self):
        self.file.close()
        self.socket.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--discovery", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--hold", type=float, default=0)
    parser.add_argument(
        "--mixed-profiles",
        action="store_true",
        help="verify agent reads/refusals against the integrated A/B/private + agent topology",
    )
    args = parser.parse_args()
    assert not args.output.exists(), "Choose a fresh evidence output"
    discovery = json.loads(args.discovery.read_text())
    assert discovery["scope"] == "disposable-agent-profile-journey-preview"
    assert discovery["read_only"] is False
    for path, mode in ((args.discovery, 0o600), (Path(discovery["socket"]), 0o600),
                       (Path(discovery["socket"]).parent, 0o700)):
        assert stat.S_IMODE(path.stat().st_mode) == mode
    fixture = Path(__file__).with_name("rust-agent-fixture.html").read_bytes()

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/redirect":
                self.send_response(302)
                self.send_header("Location", "/page-two")
                self.end_headers()
                return
            body = fixture
            if self.path == "/page-two":
                body = body.replace(b"Rust agent journey fixture", b"Rust agent page two")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    origin = f"http://127.0.0.1:{server.server_port}"
    clients = []
    completed_histories = []
    try:
        first = Client(discovery, "Owned-tab acceptance A")
        clients.append(first)
        _, capabilities = first.success("capabilities")
        assert capabilities["read_only"] is False
        assert capabilities["capabilities"] == ["act:tabs(own)", "read:page", "read:sidebar"]
        assert capabilities["tool_count"] == 11
        tools = first.call("tools/list", {})["tools"]
        expected = (Path(__file__).resolve().parents[2] / "Tests/AgentSurfaceTests/Fixtures/tool-name-contract.txt").read_text().splitlines()
        assert sorted(tool["name"] for tool in tools) == expected
        _, initial = first.success("get_active_context")
        mixed_summary = None
        if args.mixed_profiles:
            mixed_summary, peer = verify_mixed_profiles(first, initial)
        else:
            peer = initial["tab"]["id"]
        first.refused("navigate", {"tab_id": peer, "url": origin}, "foreign_item")
        first.refused("get_page_text", {"tab_id": peer}, "foreign_item")
        envelope, opened = first.success_after_context_ready(
            "open_tab", {"url": origin + "/fixture?mode=mutating&autofocus=1"}
        )
        assert envelope["provenance"] == "appState"
        owned = opened["tab_id"]
        print(json.dumps({"phase": "opened", **({} if args.mixed_profiles else {"owned_tab": owned})}), flush=True)
        _, waited = first.success("wait_for_navigation", {"tab_id": owned})
        assert waited["timed_out"] is False and waited["is_loading"] is False
        envelope, page = first.success("get_page_text", {"tab_id": owned, "limit": 256})
        assert envelope["provenance"] == "pageContent"
        assert page["bytes"] == len(page["text"].encode()) <= 256
        assert page["status"] == "more" and page["truncated"] is True
        assert "\ufffd" not in page["text"]
        _, following = first.success("get_page_text", {"tab_id": owned, "limit": 256,
            "offset": page["next_offset"], "mutation_gen": page["mutation_gen"]})
        assert following["offset"] == page["next_offset"] and following["mutation_gen"] == page["mutation_gen"]
        second = Client(discovery, "Owned-tab acceptance B")
        clients.append(second)
        second.refused("navigate", {"tab_id": owned, "url": origin}, "foreign_item")
        second.refused("get_page_text", {"tab_id": owned}, "foreign_item")
        second.refused("wait_for_navigation", {"tab_id": owned}, "foreign_item")
        time.sleep(6)
        _, stale = first.success("get_page_text", {"tab_id": owned, "limit": 256,
            "offset": page["next_offset"], "mutation_gen": page["mutation_gen"]})
        assert stale["status"] == "stale" and stale["text"] == "" and stale["next_offset"] == 0
        _, full = first.success("get_page_text", {"tab_id": owned, "limit": 32768})
        assert full["status"] == "end" and full["truncated"] is False
        assert "The document changed after the first read." in full["text"]
        assert "Visible café 日本 🙂" in full["text"]
        for hidden in ("HIDDEN_TEXT_MUST_NOT_APPEAR", "SCRIPT_TEXT_MUST_NOT_APPEAR", "PASSWORD_VALUE_MUST_NOT_APPEAR"):
            assert hidden not in full["text"]
        assert "40 options collapsed" in full["text"] and "OPTION_39" not in full["text"]
        _, expanded = first.success("get_page_text", {"tab_id": owned, "limit": 32768, "include_option_lists": True})
        assert "OPTION_39" in expanded["text"]
        first.success("navigate", {"tab_id": owned, "url": origin + "/redirect"})
        _, redirected = first.success("wait_for_navigation", {"tab_id": owned})
        assert redirected["url"].endswith("/page-two") and not redirected["timed_out"]
        _, after_redirect = first.success("get_page_text", {"tab_id": owned, "limit": 32768})
        assert after_redirect["url"].endswith("/page-two") and after_redirect["title"] == "Rust agent page two"
        first.refused("navigate", {"tab_id": owned, "url": "file:///private/tmp/not-authorized"}, "denied")
        first.refused("navigate", {"tab_id": owned, "url": "javascript:alert(1)"}, "denied")
        first.refused("click", {"tab_id": owned, "handle": "eh_not_granted"}, "denied")
        first.refused("ask_user", {"question": "not granted"}, "denied")
        first.refused("navigate", {"tab_id": owned, "url": origin, "wait_for": "content_quiet"}, "unavailable")
        first.refused("get_page_text", {"tab_id": owned, "offset": 1}, "missing")
        first.refused("get_page_text", {"tab_id": owned, "frame_id": "fr_unmapped"}, "unavailable")
        first.success("navigate", {"tab_id": owned, "url": origin + "/fixture?mode=late-report"})
        first.success("wait_for_navigation", {"tab_id": owned})
        first.refused("get_page_text", {"tab_id": owned}, "timed_out")
        _, timed_out = first.success("get_tab", {"tab_id": owned})
        assert timed_out["live"]["unresponsive"] is True and timed_out["live"]["last_page_read_timed_out_at"]
        time.sleep(2)
        first.success("navigate", {"tab_id": owned, "url": origin + "/page-two"})
        first.success("wait_for_navigation", {"tab_id": owned})
        first.success("get_page_text", {"tab_id": owned})
        _, recovered = first.success("get_tab", {"tab_id": owned})
        assert recovered["live"]["unresponsive"] is False
        assert "last_page_read_timed_out_at" not in recovered["live"]
        _, disposable = second.success("open_tab", {"url": origin + "/fixture?mode=late-report"})
        detached = disposable["tab_id"]
        second.success("wait_for_navigation", {"tab_id": detached})
        abandoned_request = second.send("tools/call", {"name": "get_page_text", "arguments": {"tab_id": detached}})
        time.sleep(0.8)
        second.close()
        completed_histories.append(second.history)
        clients.remove(second)
        time.sleep(0.4)
        first.refused("navigate", {"tab_id": detached, "url": origin}, "foreign_item")
        first.refused("get_page_text", {"tab_id": detached}, "foreign_item")
        _, retained = first.success("get_tab", {"tab_id": detached})
        assert retained["tab"]["id"] == detached and retained["live"]["unresponsive"] is False
        _, final_context = first.success("get_active_context")
        for key in ("window_id", "space_id", "pane_id"):
            assert final_context[key] == initial[key], "background actions must not change the active context"
        if initial.get("tab"):
            assert final_context.get("tab", {}).get("id") == initial["tab"]["id"]
        else:
            assert "tab" not in final_context
        print(json.dumps({"phase": "passed", "requests": len(first.history), "holding": args.hold}), flush=True)
        if args.hold:
            time.sleep(args.hold)
        histories = completed_histories + [client.history for client in clients]
        first.close()
        clients.remove(first)
        time.sleep(0.5)
        observer = Client(discovery, "Post-disconnect ownership check")
        clients.append(observer)
        observer.refused("navigate", {"tab_id": owned, "url": origin}, "foreign_item")
        observer.refused("get_page_text", {"tab_id": owned}, "foreign_item")
        _, still_there = observer.success("get_tab", {"tab_id": owned})
        assert still_there["tab"]["id"] == owned
        histories.append(observer.history)
        observer.close()
        clients.remove(observer)
        audit = args.discovery.with_name("rust-agent-audit.jsonl")
        raw = audit.read_bytes()
        assert b"http://" not in raw and b"Visible caf" not in raw
        assert b"LATE_REPORT_BODY_MARKER" not in raw and stat.S_IMODE(audit.stat().st_mode) == 0o600
        payload = {"result": "pass", "scope": "disposable actual CEF owned-tab action/wait/rendered-read",
                   "discovery": discovery, "origin": origin, "audit_sha256": hashlib.sha256(raw).hexdigest(),
                   "audit_entries": len(raw.splitlines()), "all_clients_disconnected": True}
        if args.mixed_profiles:
            payload["scope"] = "disposable actual CEF mixed-profile authority + owned-tab action/wait/rendered-read"
            payload["mixed_profiles"] = mixed_summary
            payload["requests"] = summarize_requests(histories)
            payload["abandoned_pending_read"] = {"sent": True, "client_disconnected": True}
        else:
            payload["owned_tab"] = owned
            payload["detached_tab"] = detached
            payload["requests"] = histories
            payload["abandoned_pending_read"] = abandoned_request
        args.output.parent.mkdir(parents=True, exist_ok=True)
        with args.output.open("x") as file:
            json.dump(payload, file, ensure_ascii=False, indent=2)
            file.write("\n")
        print(args.output, flush=True)
    finally:
        for client in clients:
            client.close()
        server.shutdown()
        server.server_close()


def verify_mixed_profiles(client, initial_context):
    _, profile_result = client.success("list_profiles")
    profiles = profile_result["profiles"]
    agent = [p for p in profiles if p["is_agent_profile"] and not p["is_incognito"]]
    assert len(agent) == 1, "exactly one dedicated nonprivate agent profile is expected"
    agent_id = agent[0]["id"]
    assert agent_id == "pf_rust_agent_profile"
    people = [p for p in profiles if not p["is_agent_profile"] and not p["is_incognito"]]
    private_profiles = [p for p in profiles if p["is_incognito"]]
    assert len(people) >= 2 and len(private_profiles) >= 1, "mixed topology needs person A/B and private profiles"
    assert {"pf_rust_profile_a", "pf_rust_profile_b"} <= {p["id"] for p in people}

    _, spaces_result = client.success("list_spaces")
    spaces = spaces_result["spaces"]
    agent_spaces = [s for s in spaces if s["profile_id"] == agent_id]
    personal_spaces = [s for s in spaces if s["profile_id"] in {p["id"] for p in people}]
    private_spaces = [s for s in spaces if s["profile_id"] in {p["id"] for p in private_profiles}]
    assert agent_spaces and len(personal_spaces) >= 2 and private_spaces
    assert {"sp_rust_profile_a", "sp_rust_profile_b"} <= {s["id"] for s in personal_spaces}

    _, own_tabs = client.success("list_tabs")
    assert all(tab["profile_id"] == agent_id for tab in own_tabs["tabs"])
    assert own_tabs["tabs"], "the dedicated agent profile should have its restore tab"

    assert initial_context.get("tab", {}).get("profile_id", agent_id) == agent_id, (
        "a foreign active page must be omitted from get_active_context"
    )
    for profile in people + private_profiles:
        # Explicit profile targeting is rejected by the endpoint policy before
        # provider dispatch; keep the policy's stable act:profile refusal shape.
        client.denied_for_capability(
            "list_tabs", {"profile_id": profile["id"]}, "act:profile"
        )

    foreign_tabs = []
    for space in personal_spaces + private_spaces:
        client.refused("list_tabs", {"space_id": space["id"]}, "foreign_space")
        for pane in space.get("panes", []):
            item_id = pane.get("item_id")
            if isinstance(item_id, str) and item_id.startswith("si_"):
                foreign_tabs.append((space, item_id))
    assert foreign_tabs, "mixed topology must expose at least one active foreign pane target for refusal checks"
    checked = set()
    for space, item_id in foreign_tabs:
        if item_id in checked:
            continue
        checked.add(item_id)
        client.refused("get_tab", {"tab_id": item_id}, "foreign_item")
        client.refused("get_page_text", {"tab_id": item_id}, "foreign_item")
        client.refused("navigate", {"tab_id": item_id, "url": "http://127.0.0.1/"}, "foreign_item")
        client.refused("wait_for_navigation", {"tab_id": item_id}, "foreign_item")
        client.refused("open_tab", {"space_id": space["id"]}, "foreign_item")

    # The initial restored agent item belongs to the profile, but not to this new session.
    # It remains visible through the model without granting the session page control.
    peer = own_tabs["tabs"][0]["id"]
    client.refused("navigate", {"tab_id": peer, "url": "http://127.0.0.1/"}, "foreign_item")
    client.refused("get_page_text", {"tab_id": peer}, "foreign_item")
    return {
        "agent_profile": True,
        "personal_profiles": len(people),
        "private_profiles": len(private_profiles),
        "agent_spaces": len(agent_spaces),
        "personal_spaces": len(personal_spaces),
        "private_spaces": len(private_spaces),
        "foreign_items_refused": len(checked),
        "active_context_tab_withheld": "tab" not in initial_context,
    }, peer


def summarize_requests(histories):
    summaries = []
    for history in histories:
        for item in history:
            request = item["request"]
            response = item["response"]
            result = response.get("result", {})
            structured = result.get("structuredContent", {}) if isinstance(result, dict) else {}
            params = request.get("params", {})
            summaries.append({
                "method": request.get("method"),
                "tool": params.get("name"),
                "is_error": result.get("isError", False) if isinstance(result, dict) else False,
                "code": structured.get("code") if isinstance(structured, dict) else None,
            })
    return summaries


if __name__ == "__main__":
    main()
