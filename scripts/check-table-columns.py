#!/usr/bin/env python3
"""Measure read_table column projection against synthetic loopback data only.

Run from the repository root:
  uv run --offline --no-project python -B scripts/check-table-columns.py /path/to/crab --report PATH
"""

import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, HTTPServer
import itertools
import json
from pathlib import Path
import statistics
import sys
import threading
import time

from export_bench.transport import Session, browser, deadline

HEADERS = ["ID", "Status", "Owner", "Team", "Updated", "Priority", "Category", "Region", "Queue", "Note"]
SELECTED = ["ID", "Status"]
LIMITS = (1, 250, 500)
WARM_PAIRS = 30
RUN_DEADLINE = 180


def cell_values(i):
    return [f"R{i:04d}", ("Open", "Review", "Done")[i % 3],
            ("M. Chen", "A. Singh", "J. Park")[i % 3], ("North", "Central", "West")[i % 3],
            f"2026-{(i % 12) + 1:02d}-{(i % 27) + 1:02d}", ("High", "Normal", "Low")[i % 3],
            ("Access", "Billing", "Records")[i % 3], ("Cedar", "Maple", "Lake")[i % 3],
            ("Intake", "Follow-up", "Review")[i % 3], ("Needs review", "Waiting", "Assigned")[i % 3]]


ROWS = [cell_values(i) for i in range(500)]


def fixture():
    head = "".join(f"<th>{h}</th>" for h in HEADERS)
    body = "".join("<tr>" + "".join(f"<td>{c}</td>" for c in row) + "</tr>" for row in ROWS)
    # Extra tables exist solely for real wire-level refusal checks.
    dup = "<table id=duplicate><thead><tr><th>ID</th><th>ID</th></tr></thead><tbody><tr><td>A</td><td>B</td></tr></tbody></table>"
    span = "<table id=spanned><thead><tr><th colspan=2>ID</th></tr></thead><tbody><tr><td>A</td><td>B</td></tr></tbody></table>"
    return ("<!doctype html><meta charset=utf-8><table id=records><thead><tr>" + head +
            "</tr></thead><tbody>" + body + "</tbody></table>" + dup + span).encode()


class Page(BaseHTTPRequestHandler):
    content = fixture()

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(self.content)))
        self.end_headers()
        self.wfile.write(self.content)

    def log_message(self, *_):
        pass


class Trial(Session):
    def negotiate(self):
        self.initialize()
        tools = self.rpc("tools/list")["tools"]
        schema = next((t["inputSchema"] for t in tools if t["name"] == "read_table"), {})
        prop = schema.get("properties", {}).get("columns", {})
        if prop.get("type") != "array" or prop.get("items", {}).get("type") != "string":
            raise SystemExit("Setup refused: read_table_columns_unsupported")
        if (prop.get("minItems"), prop.get("maxItems"), prop.get("uniqueItems")) != (1, 32, True):
            raise SystemExit("Setup refused: unexpected_column_bounds")
        caps = self.tool("capabilities")
        if not any(t["name"] == "read_table" for t in caps["tools"]):
            raise SystemExit("Setup refused: read_table_unavailable")
        return schema

    def tool(self, name, error=None, **args):
        result = self.rpc("tools/call", name=name, arguments=args)
        env = result["structuredContent"]
        if env.get("code") != error or bool(result.get("isError")) != bool(error):
            raise RuntimeError("unexpected_" + name + "_result")
        if error:
            detail = json.loads(env["data"])
            if detail.get("code") != error or "rows" in detail or env.get("retryable"):
                raise RuntimeError("unexpected_error_payload")
            return error
        if json.loads(result["content"][0]["text"]) != env:
            raise RuntimeError("wire_disagreement")
        if name == "read_table" and env["provenance"] != "pageContent":
            raise RuntimeError("unexpected_provenance")
        self.decoded = len(env["data"].encode())
        return json.loads(env["data"])

    def pair(self, base, limit, handles, reverse):
        samples, pages = {"first": "selected" if reverse else "full"}, {}
        for arm in (("selected", "full") if reverse else ("full", "selected")):
            req, rep, ms = self.stdin.size, self.stdout.size, self.tool_ms
            # The baseline omits columns entirely, exactly as on M3.
            opts = {"columns": SELECTED} if arm == "selected" else {}
            page = self.tool("read_table", **base, limit=limit, include_row_handles=handles, **opts)
            samples[arm] = dict(rows=len(page["rows"]), request_bytes=self.stdin.size-req, reply_bytes=self.stdout.size-rep,
                                decoded_bytes=self.decoded, tool_ms=round(self.tool_ms-ms, 3))
            verify(page, opts.get("columns", HEADERS), limit, handles)
            pages[arm] = page
        if [r["cells"][:2] for r in pages["full"]["rows"]] != [r["cells"] for r in pages["selected"]["rows"]]:
            raise RuntimeError("cells_mismatch")
        if [r["handle"] for r in pages["full"]["rows"]] != [r["handle"] for r in pages["selected"]["rows"]]:
            raise RuntimeError("row_handles_mismatch")
        return samples


def verify(page, columns, limit, handles=False, offset=0):
    if page["headers"] != columns or any(len(row["cells"]) != len(columns) for row in page["rows"]):
        raise RuntimeError("headers_or_width_mismatch")
    if not 0 < page["mutation_gen"] < 2**53:
        raise RuntimeError("cursor_revision")
    end = min(offset + limit, len(ROWS))
    if (page["offset"], page["next_offset"], page["total"], page["truncated"]) != (offset, end, len(ROWS), end < len(ROWS)):
        raise RuntimeError("cursor_or_total_mismatch")
    indices = [HEADERS.index(c) for c in columns]
    if [r["cells"] for r in page["rows"]] != [[r[i] for i in indices] for r in ROWS[offset:end]]:
        raise RuntimeError("cells_mismatch")
    refs = [r["handle"] for r in page["rows"]]
    if handles:
        if len(set(refs)) != len(refs) or not all(h and ":ehrow_" in h for h in refs):
            raise RuntimeError("row_handles_mismatch")
    elif any(h is not None for h in refs):
        raise RuntimeError("unexpected_handles")


def summarize(values):
    return {"median": round(statistics.median(values), 2), "low": round(min(values), 2),
            "high": round(max(values), 2)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    binary = args.binary.resolve()
    if not binary.is_file():
        raise SystemExit("Setup refused: binary_not_found")

    measures, cold, rejection = {}, {}, {}
    schema = None
    with deadline(RUN_DEADLINE):
        with HTTPServer(("127.0.0.1", 0), Page) as server:
            thread = threading.Thread(target=server.serve_forever, args=(0.02,), daemon=True)
            thread.start()
            try:
                url = f"http://127.0.0.1:{server.server_port}/"
                # A fresh process and profile per configuration isolates startup,
                # handle registries and rate budgets. No retries in timed paths.
                for limit, handles in itertools.product(LIMITS, (False, True)):
                    start = time.monotonic()
                    with browser(str(binary)) as proc:
                        trial = Trial(proc, {}, None)
                        current = trial.negotiate()
                        if schema is not None and current != schema:
                            raise RuntimeError("unexpected_schema_change")
                        schema = current
                        tab = trial.tool("open_tab", url=url)["tab_id"]
                        base = {"tab_id": tab, "selector": "#records"}
                        if not trial.tool("wait_for_rows", **base, min_rows=500, timeout_ms=5000)["met"]:
                            raise RuntimeError("missing_fixture")
                        key = f"limit_{limit}_handles_{str(handles).lower()}"
                        setup_ms = round((time.monotonic()-start)*1000, 2)
                        cold[key] = dict(setup_ms=setup_ms, **trial.pair(base, limit, handles, False))
                        measures[key] = [trial.pair(base, limit, handles, n % 2) for n in range(WARM_PAIRS)]
                        if rejection:
                            continue
                        for selector, columns, code in (
                                ("#records", [], "invalid_columns"), ("#records", ["Absent"], "missing_column"),
                                ("#duplicate", ["ID"], "ambiguous_column"), ("#spanned", ["ID"], "unsupported_layout")):
                            rejection[code] = trial.tool("read_table", error=code, tab_id=tab, selector=selector, columns=columns)
                        first = trial.tool("read_table", **base, columns=SELECTED, limit=200)
                        verify(first, SELECTED, 200)
                        cursor = dict(offset=first["next_offset"], mutation_gen=first["mutation_gen"])
                        last = trial.tool("read_table", **base, **cursor, columns=SELECTED, limit=300)
                        verify(last, SELECTED, 300, offset=200)
                        if first["mutation_gen"] != last["mutation_gen"]:
                            raise RuntimeError("stale_revision_missing")
                        trial.tool("read_table", **base, **cursor, columns=SELECTED[::-1], limit=1, error="stale_revision")
            finally:
                server.shutdown()
                thread.join()

    summary = {}
    for key, pairs in measures.items():
        summary[key] = {}
        for arm in ("full", "selected"):
            summary[key][arm] = {metric: summarize([p[arm][metric] for p in pairs])
                                 for metric in ("request_bytes", "reply_bytes", "decoded_bytes", "tool_ms")}
        summary[key]["pairs"] = pairs
        totals = {arm: sum(p[arm]["reply_bytes"] for p in pairs) for arm in ("full", "selected")}
        summary[key]["total_reply_bytes"] = totals
        full_bytes, selected_bytes = totals["full"], totals["selected"]
        full_ms, selected_ms = (statistics.median(p[arm]["tool_ms"] for p in pairs) for arm in ("full", "selected"))
        summary[key]["reply_reduction_pct"] = round((1 - selected_bytes / full_bytes) * 100, 2)
        summary[key]["latency_flag"] = selected_ms - full_ms > 2 and selected_ms > full_ms * 1.15
    gates = {}
    for h in ("false", "true"):
        totals = summary[f"limit_500_handles_{h}"]["total_reply_bytes"]
        gates[f"500_rows_handles_{h}_40pct_reply_reduction"] = 5 * totals["selected"] <= 3 * totals["full"]
    gates["latency"] = not any(v["latency_flag"] for v in summary.values())
    report = {"version": 1, "binary_sha256": sha256(binary.read_bytes()).hexdigest(),
              "schema_sha256": sha256(json.dumps(schema, sort_keys=True, separators=(",", ":")).encode()).hexdigest(),
              "schema": {"tool": "read_table", "properties": sorted(schema.get("properties", {})),
                         "required": schema.get("required", []), "columns_type": schema["properties"]["columns"].get("type")},
              "fixture": {"rows": 500, "columns": 10, "selected": SELECTED, "warm_pairs_per_case": WARM_PAIRS,
                          "sha256": sha256(Page.content).hexdigest()},
              "transport": "stdio MCP; UTF-8 bytes for all lines through the matching reply, including framing",
              "checks": "Exact headers, widths, ordered cells, handles and cursors on every pair",
              "cold_pairs": cold, "warm": summary, "rejections": rejection,
              "paging": {"continuation": "pass", "stale_revision": "pass"}, "gates": gates}
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, separators=(",", ":"), allow_nan=False) + "\n")
    print(json.dumps({"report": str(args.report), "binary_sha256": report["binary_sha256"],
                      "gates": gates, "rejections": rejection,
                      "reductions": {k: v["reply_reduction_pct"] for k, v in summary.items()}}, sort_keys=True))
    if not all(gates.values()):
        sys.exit("Gate requires investigation")


if __name__ == "__main__":
    try:
        main()
    except TimeoutError:
        sys.exit("Setup refused: deadline_exceeded")
    except (OSError, KeyError, ValueError, TypeError) as exc:
        sys.exit("Check failed: " + type(exc).__name__)
