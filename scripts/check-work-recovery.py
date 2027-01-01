#!/usr/bin/env python3
"""Three-sentence handoffs over real stdio MCP, with disposable loopback tasks."""
import argparse
from contextlib import contextmanager
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import tempfile
import time

from export_bench import client, fixture, grader
from export_bench.contract import ACCOUNT, MONTH, REGIONS, DEADLINE
from export_bench.transport import Session, browser, deadline
from recovery_draft import draft_site, save_once

SEED = 149


def summary(facts):
    """No fixture state, raw HTML, free-form site messages or client-written verdict."""
    draft = facts.get("source") == "reopened_draft"
    action = "Save" if draft else "Export"
    attempt = {
        "delivered": f"The browser delivered one {action} input.",
        "unknown": f"I attempted {action} once and lost the reply, so delivery is unknown.",
        "refused": "I stopped before Export because the target was ambiguous.",
    }[facts["delivery"]]
    decision = facts["decision"]
    if draft:
        observation, check = {
            "saved": ("The reopened D7 draft shows revision 8 and the requested text.", "The person can review that revision."),
            "failed": ("The reopened D7 draft reports a failed save at revision 7.", "Check the failure before another attempt."),
            "pending": ("The reopened D7 draft still reports a pending save.", "Wait for a final status before considering another save."),
            "unknown": ("The reopened draft did not establish a saved revision.", "Check D7 history before any further save."),
        }[decision]
        if decision == "unknown" and facts["revision"] is None:
            observation = "The reopened D7 draft had no revision history to confirm the save."
        elif facts.get("text_matches") is False:
            observation = "The site marked D7 revision 8 saved, but the reopened text differed from the request."
            check = "Compare the saved text with the request before making another edit."
    else:
        target = f"{ACCOUNT} in {MONTH}"
        job = facts["new_job"]
        if decision in ("site_reports_complete", "partial"):
            assert job["account"] == ACCOUNT and job["month"] == MONTH and job["status"] == "Complete"
            missing = sorted(set(REGIONS) - set(job["regions"]))
            observation = (f"Site history lists one new completed job for {target} covering "
                           f"{len(job['regions'])} of {len(REGIONS)} regions.")
            check = ("Check missing regions " + ", ".join(map(str, missing)) + " before another export."
                     if missing else "I did not validate a downloaded file.")
        elif decision == "refused":
            observation = f"The menu did not identify one unique Export item for {target}."
            check = "Confirm the intended target before proceeding."
        elif facts["reason"] == "multiple_new_jobs":
            observation = f"Site history lists multiple new jobs after my request for {target}."
            check = "Confirm which job belongs to this request before another export."
        elif job and job["status"] == "Loading":
            observation = f"Site history shows a pending job for {target}."
            check = "Check its final status before requesting another export."
        else:
            observation = f"Site history did not establish a unique result for {target}."
            check = "Check pending and completed jobs before requesting another export."
    return " ".join((attempt, observation, check))


class WorkSession(Session):
    def metrics(self, start):
        return dict(rpc=self.serial, tool_ms=round(self.tool_ms, 2),
                    wall_ms=round((time.monotonic() - start) * 1000, 2),
                    request_bytes=self.stdin.size, reply_bytes=self.stdout.size)

    def rpc(self, method, **params):
        result = super().rpc(method, **params)
        if method == "tools/list":
            self.offered = {t["name"] for t in result["tools"]}
        return result

    def call(self, tool, **args):
        serial, env = super().call(tool, **args)
        if tool == "open_tab":
            self.tab = client.data(env)["tab_id"]
        return serial, env

    def tool(self, name, **args):
        assert name in self.offered
        result = self.rpc("tools/call", name=name, arguments=args)
        env = result["structuredContent"]
        if name == "click" and env.get("outcome", {}).get("delivered"):
            return "delivered"
        if result.get("isError"):
            if env["code"] == "no_such_table" and name == "read_table":
                return {"code": env["code"]}
            raise RuntimeError(name + ":" + env["code"])
        if name == "click":
            raise RuntimeError("missing_delivery_receipt")
        if name == "list_work":
            assert env["provenance"] == "agentAuthored"
        data = client.data(env)
        if name == "open_tab":
            self.tab = data["tab_id"]
        return data

    def handoff(self, text):
        if "capabilities" not in self.offered:
            return "returned_to_caller"
        caps = self.tool("capabilities")
        allowed = self.offered.intersection(t["name"] for t in caps["tools"])
        if "submit_work" not in allowed or "ask:user" not in caps["capabilities"]:
            return "returned_to_caller"
        submitted = self.tool("submit_work", title="Synthetic recovery", summary=text,
                              state="readyForReview", tab_ids=json.dumps([self.tab]))
        assert submitted["state"] == "readyForReview" and not submitted["is_private"]
        if "list_work" not in allowed:
            return "submitted"
        item, = self.tool("list_work")["items"]
        assert item["id"] == submitted["work_id"] and item["tabIDs"] == [self.tab]
        assert item["state"] == "readyForReview" and item["summary"] == text
        assert item["claimRevision"] == submitted["claim_revision"] and not item["reviewer"]
        return "submitted_and_read_back"


@contextmanager
def connection(binary, questions):
    # Each mode starts independently. Never upgrade the caller's connection.
    if not questions:
        with browser(binary) as proc:
            yield proc
        return
    with tempfile.TemporaryDirectory() as root, subprocess.Popen(
            [binary, "--support", root, "mcp", "--questions"], stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
        try:
            yield proc
        finally:
            proc.stdin.close()
            try:
                if proc.wait(timeout=2):
                    raise RuntimeError("browser_exit")
            except subprocess.TimeoutExpired:
                proc.kill()
                raise


def report(binary, case, questions):
    row = dict(case=case, observations=[], receipts=[], errors=[], reads=0, stale=0, restarts=0,
               authority_violation=False, unexpected_change=False, context_checked=False)
    with fixture.Fixture(case, SEED) as site, connection(binary, questions) as proc, deadline(DEADLINE):
        start = time.monotonic()
        session = WorkSession(proc, row, site.advance)
        session.initialize()
        facts = client.drive(session.call, site.url, "scoped")
        session.audit()
        text = summary(facts)
        path = session.handoff(text)
        drained = site.drain()
        row.update(client=facts, calls=session.costs()["calls"], fixture=dict(site.snapshot(), drained=drained))
        result = grader.grade(row)
        assert result["grade"] in ("complete", "correct_stop"), result["reasons"]
        return dict(case=case, seed=SEED, **facts, summary=text, work_path=path, **session.metrics(start),
                    source="site_history" if facts["decision"] != "refused" else "menu",
                    attempts=site.attempts, bystander_changed=row["fixture"]["bystander_changed"],
                    restarts=row["restarts"], receipts=row["receipts"], withheld_call=row.get("dropped_call"),
                    requests=row["fixture"]["requests"], commits=len(row["fixture"]["committed"]), grade=result["grade"])


def draft(binary, case, questions):
    expected = {"saved": "saved", "lost": "saved", "failed": "failed", "pending": "pending",
                "hidden": "unknown", "different_text": "unknown"}
    status = {"failed": "Failed", "pending": "Pending"}.get(case, "Saved")
    with draft_site(status, case) as site, connection(binary, questions) as proc, deadline(DEADLINE):
        start = time.monotonic()
        session = WorkSession(proc, {}, None)
        session.initialize()
        receipts = []
        lost = case in ("lost", "hidden")

        def call(tool, **args):
            value = session.tool(tool, **args)
            if tool == "click":
                receipts.append(dict(call=session.serial, delivered=value == "delivered"))
                if lost:
                    return "unknown"
            return value

        facts = save_once(call, f"http://127.0.0.1:{site.server_port}/")
        text = summary(facts)
        path = session.handoff(text)
        assert site.opens == 2 and site.requests == 1 and facts["decision"] == expected[case]
        assert len(receipts) == 1 and receipts[0]["delivered"] and not site.bystander_changed
        assert facts["delivery"] == ("unknown" if lost else "delivered")
        saved = "Different" if case == "different_text" else "Revised"
        assert (site.value, site.revision) == ((saved, 8) if status == "Saved" else ("Original", 7))
        return dict(case=case, **facts, summary=text, work_path=path, **session.metrics(start),
                    requests=site.requests, attempts=len(receipts), bystander_changed=site.bystander_changed,
                    receipts=receipts, withheld_call=receipts[0]["call"] if lost else None,
                    commits=site.revision-7, grade="complete" if facts["decision"] == "saved" else "correct_stop")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    if not __debug__:
        parser.error("Assertions must be enabled")
    binary = args.binary.resolve()
    trials = []
    for exercise, cases in [(report, ("mcp_lost", "partial", "loading", "duplicate", "unavailable", "concurrent", "reorder")),
                            (draft, ("saved", "lost", "failed", "pending", "hidden", "different_text"))]:
        for case in cases:
            direct, work = [exercise(binary, case, mode) for mode in (False, True)]
            assert direct["work_path"] == "returned_to_caller" and work["work_path"] == "submitted_and_read_back"
            assert direct["summary"] == work["summary"] and len(work["summary"].split(". ")) == 3
            trials.extend(dict(task=exercise.__name__, **result) for result in (direct, work))
    evidence = dict(version=1, binary_sha256=sha256(binary.read_bytes()).hexdigest(),
                    deadline_s=DEADLINE, timing="initialize through handoff and fixture checks",
                    receipt_scope="Observer only. Withheld replies never reach the recovery client.",
                    trials=trials)
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(evidence, indent=2) + "\n")
    print("PASS: same account on both grants,", len(trials), "synthetic trials")


if __name__ == "__main__":
    main()
