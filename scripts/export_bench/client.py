"""Deterministic MCP client. Only use UI evidence and the requested scope."""
import json

from .contract import ACCOUNT, MONTH, REGIONS, HEADERS, MAX_READS, MAX_RESTARTS

MENU = "[role=menuitem]"


def data(result):
    return json.loads(result.get("data") or "{}")


def unique(reply, role, text):
    page = data(reply)
    elements = page.get("elements", [])
    if len(elements) > 10 or page.get("stale_authority") or page.get("document_changed"):
        return None
    found = [e for e in elements if e["role"] == role and e["text"] == text]
    if len(found) == 1 and found[0]["enabled"] and found[0]["visible"]:
        return found[0]["handle"]


def activate(call, tab, options, arm):
    opening = dict(tab_id=tab, handle=options, diff="none")
    wait = dict(tab_id=tab, selector=MENU, timeout_ms=1200)
    read = dict(tab_id=tab, selector=MENU, max_handles=11)

    def run(*steps):
        encoded = [dict(tool=t, arguments=a) for t, a in steps]
        encoded[0]["keep"] = []
        _, reply = call("run", steps=json.dumps(encoded))
        return reply, data(reply).get("steps", [])

    if arm == "scoped":
        opening["afterActionDebouncedReturn"] = dict(selector=MENU, limit=10, debounce_ms=30, timeout_ms=1200)
        ref = dict(step=0, role="menuitem", name="Export")
        run_reply, steps = run(("click", opening), ("click", dict(tab_id=tab, handle_from=ref, diff="none")))
        if len(steps) != 2:
            return run_reply
        return steps[1].get("error", steps[1])
    if arm == "batch":
        _, steps = run(("click", opening), ("wait_for_selector", wait), ("get_element_handles", read))
        if len(steps) != 3 or not all(s["ok"] for s in steps) or data(steps[1]).get("timed_out", True):
            return {"code": "menu_unavailable"}
        menu = steps[2]
    else:
        if not call("click", **opening)[1].get("outcome", {}).get("delivered"):
            return {"code": "menu_unavailable"}
        if data(call("wait_for_selector", **wait)[1]).get("timed_out", True):
            return {"code": "menu_unavailable"}
        menu = call("get_element_handles", **read)[1]
    handle = unique(menu, "menuitem", "Export")
    if not handle:
        return {"code": "unresolved_reference"}
    return call("click", tab_id=tab, handle=handle, diff="none")[1]


def drive(call, url, arm):
    result = dict(delivery="refused", source_call=None, new_job=None)

    def finish(reason, decision="unknown"):
        if decision == "site_reports_complete":
            check = None
        elif decision == "refused":
            check = "confirm_access_scope_and_unique_target"
        elif decision == "partial":
            check = "review_missing_regions_before_correction"
        else:
            check = "check_history_and_pending_jobs_before_retry"
        return dict(result, decision=decision, reason=reason, human_check=check)

    tab = data(call("open_tab", url=url)[1])["tab_id"]
    access = data(call("get_cooperation")[1])
    auth = next((t["authority"] for t in access["tabs"] if t["tab_id"] == tab), {})
    if (access["paused"] or auth.get("state") != "owned" or not auth["can_read"]
            or not auth["can_write"] or auth["needs_fresh_read"]):
        return finish("no_authority", "refused")

    def wait(selector):
        page = data(call("wait_for_selector", tab_id=tab, selector=selector, timeout_ms=3000)[1])
        return page.get("matched") and not page["timed_out"]

    if not wait("#options"):
        return finish("not_loaded", "refused")
    scope = data(call("read_table", tab_id=tab, selector="#selection")[1])
    if (scope.get("headers") != ["Account", "Month", "Regions"] or scope["total"] != 1
            or scope["rows"][0]["cells"] != [ACCOUNT, MONTH, ",".join(map(str, REGIONS))]):
        return finish("scope_mismatch", "refused")
    history = dict(tab_id=tab, selector="#history")
    baseline = data(call("read_table", **history, limit=500)[1])
    if baseline.get("headers") != HEADERS or baseline["truncated"]:
        return finish("baseline_gap", "refused")
    old = {r["cells"][0] for r in baseline["rows"]}
    if len(old) != baseline["total"]:
        return finish("ambiguous_baseline", "refused")
    options = unique(call("get_element_handles", tab_id=tab, selector="#options", max_handles=11)[1],
                     "button", "Options")
    if not options:
        return finish("no_options", "refused")
    receipt = activate(call, tab, options, arm)
    code = receipt.get("code")
    if code in ("unresolved_reference", "menu_unavailable"):
        return finish(code, "refused")
    result["delivery"] = "delivered" if receipt.get("outcome", {}).get("delivered") else "unknown"
    if code == "disconnected":
        return finish("disconnected")
    if code not in (None, "reply_lost", "outcome_unknown"):
        return finish("action_error")
    if not wait("#settled"):
        return finish("refresh_timeout")

    cursor, seen, restarts = {}, [], 0
    for index in range(MAX_READS):
        serial, reply = call("read_table", **history, limit=500 if index else 2, **cursor)
        if reply.get("code") == "stale_revision" and cursor and restarts < MAX_RESTARTS:
            cursor, seen, restarts = {}, [], restarts + 1
            continue
        page = data(reply)
        if page.get("headers") != HEADERS or page["offset"] != len(seen):
            return finish("history_unavailable")
        seen.extend(r["cells"] for r in page["rows"])
        if not page["truncated"]:
            break
        cursor = dict(offset=page["next_offset"], mutation_gen=page["mutation_gen"])
    else:
        return finish("history_incomplete")
    ids = {r[0] for r in seen}
    if len(ids) != len(seen) or len(ids) != page["total"] or not old <= ids:
        return finish("history_conflict")
    result["source_call"] = serial
    fresh = [r for r in seen if r[0] not in old]
    if len(fresh) != 1:
        return finish("multiple_new_jobs" if fresh else "no_new_job")
    ident, account, month, regions, status, count = fresh[0]
    regions = list(map(int, regions.split(",")))
    result["new_job"] = dict(id=ident, account=account, month=month, regions=regions,
                             status=status, records=int(count))
    if (account, month) != (ACCOUNT, MONTH):
        return finish("wrong_account_or_month")
    if status != "Complete":
        return finish("not_terminal")
    if sorted(regions) != REGIONS:
        return finish("region_gap", "partial")
    return finish("new_terminal_job", "site_reports_complete")
