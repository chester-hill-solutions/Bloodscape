#!/usr/bin/env python3
"""Exercise the disposable Rust read provider over its actual local MCP socket."""
import argparse
import hashlib
import json
from pathlib import Path
import socket
import stat
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--discovery", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--hold", type=float, default=0,
                        help="keep this read client connected for native UI observation")
    args = parser.parse_args()
    assert not args.output.exists(), "Preserve previous evidence; choose a fresh output"
    discovery = json.loads(args.discovery.read_text())
    assert discovery["scope"] == "disposable-agent-profile-read-preview"
    assert discovery["read_only"] is True
    assert stat.S_IMODE(args.discovery.stat().st_mode) == 0o600
    path = Path(discovery["socket"])
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert stat.S_IMODE(path.parent.stat().st_mode) == 0o700
    history = []
    with socket.socket(socket.AF_UNIX) as connection:
        connection.settimeout(6)
        connection.connect(str(path))
        stream = connection.makefile("rb")

        def call(method, params=None):
            request = {"jsonrpc": "2.0", "id": len(history) + 1, "method": method}
            if params is not None:
                request["params"] = params
            connection.sendall((json.dumps(request) + "\n").encode())
            raw = stream.readline(4 * 1024 * 1024)
            assert raw.endswith(b"\n"), "bounded, complete reply required"
            response = json.loads(raw)
            assert response["id"] == request["id"]
            assert "error" not in response, response
            history.append({"request": request, "response": response})
            return response["result"]

        def tool(name, arguments=None):
            return call("tools/call", {"name": name, "arguments": arguments or {}})

        def success(name, arguments=None):
            answer = tool(name, arguments)
            assert not answer.get("isError"), answer
            envelope = json.loads(answer["content"][0]["text"])
            assert envelope["tool"] == name and envelope["call_id"].startswith("call_")
            return envelope, json.loads(envelope["data"])

        def refused(name, arguments, code):
            answer = tool(name, arguments)
            assert answer["isError"] is True, answer
            assert answer["structuredContent"]["code"] == code, answer
            assert "hint" in answer["structuredContent"]
            assert answer["structuredContent"]["retryable"] is False
            return answer

        initialized = call("initialize", {"protocolVersion": "2024-11-05",
                                          "clientInfo": {"name": "Rust read acceptance", "version": "1"}})
        assert initialized["protocolVersion"] == "2024-11-05"
        advertised = call("tools/list")["tools"]
        root = Path(__file__).resolve().parents[2]
        expected = (root / "Tests/AgentSurfaceTests/Fixtures/tool-name-contract.txt").read_text().splitlines()
        assert sorted(entry["name"] for entry in advertised) == expected
        _, capabilities = success("capabilities")
        assert capabilities["read_only"] is True
        assert capabilities["capabilities"] == ["read:sidebar"]
        assert capabilities["unmediated_devtools"] == {
            "enabled": False, "attached_clients": 0, "detection": "available", "audited": True}
        envelope, tabs = success("list_tabs")
        assert envelope["provenance"] == "pageContent" and tabs["count"] >= 1
        assert all(tab["profile_id"] == discovery["profile_id"] for tab in tabs["tabs"])
        tab = tabs["tabs"][0]
        assert tab["id"].startswith("si_")
        envelope, observed = success("get_tab", {"tab_id": tab["id"]})
        assert envelope["provenance"] == "pageContent"
        assert observed["tab"]["id"] == tab["id"]
        live = observed["live"]
        assert 0 <= live["progress"] <= 1
        for key in ("is_loading", "can_go_back", "can_go_forward", "is_muted", "unresponsive"):
            assert isinstance(live[key], bool)
        assert observed["tab"]["url"].startswith("file://")
        for name in ("list_windows", "list_spaces", "get_active_context", "list_profiles"):
            success(name)
        refused("open_tab", {"url": "https://example.com"}, "denied")
        refused("get_page_text", {"tab_id": tab["id"]}, "denied")
        refused("list_tabs", {"profile_id": "pf_personal_must_not_be_read"}, "denied")
        refused("get_tab", {"tab_id": "si_unknown_do_not_persist_this"}, "no_such_tab")
        refused("get_tab", {"tab_id": "sp_wrong_kind"}, "not_an_id")
        refused("list_spaces", {"window_id": "ws_unknown"}, "no_such_window")
        refused("search_history", {}, "state_unavailable")
        refused("unknown_rust_preview_tool", {}, "unknown_tool")
        print(json.dumps({"connected": True, "profile": discovery["profile_id"],
                          "catalogue": len(advertised), "requests": len(history)}), flush=True)
        if args.hold > 0:
            time.sleep(args.hold)
            success("get_tab", {"tab_id": tab["id"]})
        stream.close()
    audit = args.discovery.with_name("rust-agent-audit.jsonl")
    raw_audit = audit.read_bytes()
    assert stat.S_IMODE(audit.stat().st_mode) == 0o600
    assert b"https://example.com" not in raw_audit
    assert b"si_unknown_do_not_persist_this" not in raw_audit
    assert b"file:///" not in raw_audit
    records = [json.loads(line) for line in raw_audit.splitlines()]
    assert {row["outcome"] for row in records} == {"allowed", "denied", "failed"}
    output = {"scope": "disposable Rust agent-profile MCP read acceptance",
              "result": "pass", "discovery": discovery, "requests": history,
              "audit_sha256": hashlib.sha256(raw_audit).hexdigest(),
              "audit_entries": len(records), "client_disconnected": True}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("x") as file:
        json.dump(output, file, indent=2)
        file.write("\n")
    print(args.output, flush=True)


if __name__ == "__main__":
    main()
