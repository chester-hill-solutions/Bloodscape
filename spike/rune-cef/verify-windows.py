#!/usr/bin/env python3
"""Verify bounded owner routing and lifecycle for a provenance-bound Rune/CEF session."""

import argparse
import hashlib
import json
import re
from datetime import datetime
from pathlib import Path

from capture_provenance import session_provenance


ROOT = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--log", type=Path, default=ROOT / ".cache/cef-window.log")
parser.add_argument("--lifecycle", choices=("windows", "quit"), default="windows")
parser.add_argument("--require-clean-stay-tabs", action="store_true",
                    help="require each Stay cancellation to include a clean owner tab-state snapshot")
args = parser.parse_args()
log = args.log.read_text(encoding="utf-8")
ready = "RUNE_CEF_RUNTIME_READY cdp=off profile=incognito"
assert ready in log, "No native CEF session"
session = log[log.rfind(ready):]
provenance = session_provenance(ROOT, session)
lines = session.splitlines()


def events(marker):
    prefix = marker + " "
    result = []
    for index, line in enumerate(lines):
        if line.startswith(prefix):
            payload = json.loads(line[len(prefix):])
            assert isinstance(payload, dict), f"{marker} payload must be a JSON object"
            result.append((index, payload))
    return result


def integer(record, name):
    value = record.get(name)
    assert isinstance(value, int) and not isinstance(value, bool), f"Missing integer {name}: {record}"
    return value


def positive_flag(record, name):
    value = record.get(name)
    return value is True or (type(value) is int and value == 1)


attached = events("OWNER_ATTACHED")
assert len(attached) >= 2, "Attach at least two native Rune windows"
owners = {}
for index, record in attached:
    owner_id = integer(record, "owner_id")
    browser_ids = record.get("browser_ids")
    assert isinstance(browser_ids, list) and len(browser_ids) == 2
    assert all(isinstance(browser_id, int) and browser_id >= 0 for browser_id in browser_ids)
    assert len(set(browser_ids)) == 2 and owner_id not in owners, "Owner/browser attachment reused"
    owners[owner_id] = {"index": index, "initial_browser_ids": set(browser_ids), "tabs": {}}
assert 1 in owners and 2 in owners, "The initial owner and first secondary owner must be attached"

tab_creations = events("RUNE_CEF_TAB_CREATED")
for index, record in tab_creations:
    owner_id = integer(record, "owner_id")
    tab_id = integer(record, "tab_id")
    browser_ids = record.get("browser_ids")
    assert owner_id in owners and isinstance(browser_ids, list) and len(browser_ids) == 2
    assert all(isinstance(browser_id, int) and browser_id >= 0 for browser_id in browser_ids)
    assert len(set(browser_ids)) == 2
    tabs = owners[owner_id]["tabs"]
    if tab_id in tabs:
        assert tabs[tab_id] == set(browser_ids), "A tab changed its browser ownership"
    else:
        tabs[tab_id] = set(browser_ids)
for owner_id, owner in owners.items():
    initial = [ids for ids in owner["tabs"].values() if ids == owner["initial_browser_ids"]]
    assert len(initial) == 1, f"Owner {owner_id} initial browsers lack one matching tab record"
    assert len(owner["tabs"]) >= 1

browser_owner = {}
for owner_id, owner in owners.items():
    for tab_id, browser_ids in owner["tabs"].items():
        for browser_id in browser_ids:
            assert browser_id not in browser_owner, "One CEF browser was assigned to multiple owner/tab pairs"
            browser_owner[browser_id] = (owner_id, tab_id)
assert all(owner["initial_browser_ids"].issubset(set(browser_owner)) for owner in owners.values()), \
    "An attached owner is missing from the browser ownership map"

attached_lines = []
for line in lines:
    if line.startswith("RUNE_CEF_ATTACHED "):
        match = re.search(r"\bid=(\d+)\b", line)
        assert match, f"Malformed browser attach line: {line}"
        attached_lines.append(int(match.group(1)))
assert len(attached_lines) == len(set(attached_lines)) and set(attached_lines) == set(browser_owner), \
    "Browser attach callbacks do not match the stable owner/tab inventory"

inputs = events("RUNE_CEF_INPUT")
clicks = events("RUNE_CEF_CLICK")
received = events("RUNE_CEF_DIALOG_RECEIVED")
review_opened = events("RUNE_CEF_DIALOG_REVIEW_OPENED")
reviewed = events("RUNE_CEF_DIALOG_REVIEWED")
peer_selection = events("RUNE_CEF_PEER_SELECTION")
callbacks = inputs + clicks + received + review_opened + reviewed + peer_selection
for _, record in callbacks:
    browser_id = integer(record, "browser_id")
    assert browser_id in browser_owner, f"Callback references unknown browser {browser_id}"
    owner_id, tab_id = browser_owner[browser_id]
    assert integer(record, "owner_id") == owner_id, "Callback routed to the wrong native window owner"
    assert integer(record, "tab_id") == tab_id, "Callback routed to the wrong owner-local tab"
for _, record in events("RUNE_CEF_DIALOG_FOCUS_CHECK"):
    browser_id = integer(record, "browser_id")
    owner_id, tab_id = browser_owner[browser_id]
    assert integer(record, "owner_id") == owner_id and integer(record, "tab_id") == tab_id

request_ids = [record.get("request_id") for _, record in received]
assert all(isinstance(request_id, str) and request_id for request_id in request_ids)
assert len(request_ids) == len(set(request_ids)), "A dialog request identity was reused"
for received_index, request in received:
    request_id = request["request_id"]
    opened = [(index, record) for index, record in review_opened
              if record.get("request_id") == request_id]
    answers = [(index, record) for index, record in reviewed
               if record.get("request_id") == request_id]
    assert len(opened) == len(answers) == 1, "Every received dialog must be deliberately reviewed once"
    assert received_index < opened[0][0] < answers[0][0], "Dialog review was absent or out of order"
    for _, record in (opened[0], answers[0]):
        assert record.get("owner_id") == request["owner_id"]
        assert record.get("browser_id") == request["browser_id"]
        assert record.get("epoch") == request["epoch"]

first_tab = {
    owner_id: next(tab_id for tab_id, ids in owner["tabs"].items()
                   if ids == owner["initial_browser_ids"])
    for owner_id, owner in owners.items()
}
expected_values = {
    (1, "left"): "window-one-left-kept",
    (1, "right"): "window-one-right-kept",
    (2, "left"): "window-two-left-kept",
    (2, "right"): "window-two-right-kept",
}
for (owner_id, slot), expected in expected_values.items():
    assert any(record["owner_id"] == owner_id and record["tab_id"] == first_tab[owner_id]
               and record.get("slot") == slot and record.get("value") == expected
               and record.get("trusted") is True for _, record in inputs), \
        f"Missing trusted initial draft {owner_id}/{slot}"
for owner_id in owners:
    assert any(record["owner_id"] == owner_id and record.get("trusted") is True
               for _, record in clicks), f"Missing trusted page click for owner {owner_id}"

audits = events("RUNE_CEF_AX_AUDIT")
for owner_id in owners:
    owner_audits = [record for _, record in audits if record.get("owner_id") == owner_id]
    assert any(record.get("live_host_count") == 2
               and record.get("direct_native_host_occurrences") == 2
               and record.get("this_host_occurrences") == 1
               and positive_flag(record, "native_has_page_button")
               and positive_flag(record, "combined_contains_this_host_page_button")
               and positive_flag(record, "combined_has_rune_button")
               and positive_flag(record, "page_hit_test") and positive_flag(record, "rune_hit_test")
               and positive_flag(record, "content_view_preserved")
               and positive_flag(record, "page_parent_chain") and positive_flag(record, "rune_parent_chain")
               for record in owner_audits), f"Owner {owner_id} lacks a two-host native AX audit"

background = [(index, record) for index, record in received
              if record["owner_id"] == 1 and record.get("kind") == "alert"]
assert background, "No owner-1 alert arrived while owner 2 was in the foreground"
focus_checks = events("RUNE_CEF_DIALOG_FOCUS_CHECK")
background_request = None
for request_index, request in background:
    focus = [(index, record) for index, record in focus_checks
             if record.get("request_id") == request.get("request_id")]
    if len(focus) != 1:
        continue
    focus_index, record = focus[0]
    if focus_index <= request_index:
        continue
    assert integer(record, "receipt_owner_id") == 2
    assert integer(record, "key_owner_id_before") == 2 and integer(record, "key_owner_id_after") == 2
    assert record.get("same_responder") is True
    assert record.get("app_active_before") is True and record.get("app_active_after") is True
    assert record.get("window_key_before") is True and record.get("window_key_after") is True
    peer = [(index, item) for index, item in peer_selection
            if item.get("request_id") == request.get("request_id") and item.get("owner_id") == 2
            and item.get("browser_id") in owners[2]["initial_browser_ids"]]
    receipts = [(index, item) for index, item in peer if item.get("phase") == "receipt"]
    afters = [(index, item) for index, item in peer if item.get("phase") == "after"]
    assert len(receipts) == len(afters) == 1
    assert request_index < receipts[0][0] < afters[0][0]
    assert integer(receipts[0][1], "browser_id") == integer(afters[0][1], "browser_id"), \
        "Peer selection snapshots must come from the same owner-2 browser"
    receipt_selection, after_selection = receipts[0][1], afters[0][1]
    assert isinstance(receipt_selection.get("active_id"), str) and receipt_selection["active_id"]
    assert receipt_selection.get("active_id") == after_selection.get("active_id")
    assert isinstance(receipt_selection.get("selection_start"), int)
    assert isinstance(receipt_selection.get("selection_end"), int)
    assert receipt_selection["selection_end"] > receipt_selection["selection_start"]
    assert receipt_selection.get("selection_start") == after_selection.get("selection_start")
    assert receipt_selection.get("selection_end") == after_selection.get("selection_end")
    matching_opened = [(index, item) for index, item in review_opened
                       if item.get("request_id") == request.get("request_id")]
    matching_review = [(index, item) for index, item in reviewed
                       if item.get("request_id") == request.get("request_id")]
    assert len(matching_opened) == len(matching_review) == 1
    assert matching_opened[0][0] < matching_review[0][0]
    assert afters[0][0] < matching_review[0][0]
    assert matching_review[0][1]["owner_id"] == 1
    assert matching_review[0][1]["browser_id"] == request["browser_id"]
    background_request = (request_index, request, matching_review[0][0])
    break
assert background_request is not None, "Background alert did not preserve owner-2 focus and deliberate Review"
alert_index, alert_request, alert_review_index = background_request
assert any(index > alert_index and index < alert_review_index and record.get("owner_id") == 2
           and record.get("browser_id") in owners[2]["initial_browser_ids"]
           and record.get("value") == "window-two-after-alert" and record.get("trusted") is True
           for index, record in inputs), "Foreground owner 2 did not retain trusted typing during the alert"

owner_drained = events("OWNER_DRAINED")
drained_by_owner = {}
for index, record in owner_drained:
    owner_id = integer(record, "owner_id")
    assert owner_id in owners
    expected_browser_ids = set(browser_id for browser_id, pair in browser_owner.items()
                               if pair[0] == owner_id)
    assert set(record.get("browser_ids", [])) == expected_browser_ids, \
        f"Owner {owner_id} did not report its complete browser set at drain"
    drained_by_owner.setdefault(owner_id, []).append(index)
assert all(len(drained_by_owner.get(owner_id, [])) == 1 for owner_id in owners), \
    "Every attached owner must drain exactly once"
closed_browser_ids = [int(match.group(1)) for line in lines
                      if (match := re.match(r"RUNE_CEF_SLOT_CLOSED slot=\w+ id=(\d+)(?: |$)", line))]
assert len(closed_browser_ids) == len(set(closed_browser_ids)) and set(closed_browser_ids) == set(browser_owner), \
    "Every owner/tab browser must close exactly once"

shutdown = events("RUNE_CEF_SHUTDOWN_COMPLETE")
assert len(shutdown) == 1, "Expected one global CEF shutdown"
shutdown_index = shutdown[0][0]
assert all(drained_by_owner[owner_id][0] < shutdown_index for owner_id in owners), \
    "Global CEF shutdown preceded an owner drain"
quit_audits = [(index, line) for index, line in enumerate(lines)
               if line.startswith("RUNE_CEF_QUIT_AUDIT ")]
assert quit_audits, "No Rune on_quit cleanup audit was captured"
for index, line in quit_audits:
    assert index > shutdown_index, "Rune quit audit ran before CEF shutdown"
    match = re.fullmatch(r"RUNE_CEF_QUIT_AUDIT owner_id=(\d+) initialized=(\d+) owned_browsers=(\d+)", line)
    assert match and match.group(2) == "0" and match.group(3) == "0", \
        f"Quit audit did not report a drained global runtime: {line}"

checks = {
    "unique_browser_ownership_by_owner_and_tab": True,
    "trusted_input_and_click_callbacks_routed_by_owner": True,
    "background_owner_alert_kept_foreground_owner_focus": True,
    "deliberate_review_resolved_requesting_owner": True,
    "each_owner_native_ax_tree_preserved": True,
    "all_owners_drained_before_single_global_shutdown": True,
    "quit_audits_zero_runtime_and_browsers": True,
}

if args.lifecycle == "windows":
    owner_one_drain = drained_by_owner[1][0]
    assert any(index > owner_one_drain and record.get("owner_id") == 2
               and record.get("slot") in ("left", "right")
               and record.get("value") == "window-two-after-peer-close"
               and record.get("trusted") is True for index, record in inputs), \
        "Owner 2 did not remain editable after owner 1 drained"
    checks["owner_local_close_left_peer_usable"] = True
else:
    global_requests = events("GLOBAL_QUIT_REQUESTED")
    global_cancels = events("GLOBAL_QUIT_CANCELLED")
    assert global_requests and global_cancels, "Test global quit, Stay, and retry"
    close_cancellations = events("RUNE_CEF_CLOSE_CANCELLED")
    cancellation = None
    for cancel_index, cancel in global_cancels:
        cancel_owner = integer(cancel, "owner_id")
        matches = []
        for close_index, close_event in close_cancellations:
            if close_index <= cancel_index or close_event.get("owner_id") != cancel_owner \
                    or close_event.get("window_close_cancelled") is not True:
                continue
            request_id = close_event.get("request_id")
            stayed = [(index, record) for index, record in reviewed
                      if record.get("request_id") == request_id and record.get("owner_id") == cancel_owner
                      and record.get("kind") == "before-unload" and record.get("accepted") is False]
            opened = [(index, record) for index, record in review_opened
                      if record.get("request_id") == request_id and record.get("owner_id") == cancel_owner]
            starts = [index for index, _ in global_requests if index < cancel_index]
            if len(stayed) == len(opened) == 1 and starts and opened[0][0] < cancel_index \
                    and close_index < stayed[0][0]:
                stay_received = next((index for index, record in received
                                      if record.get("request_id") == request_id), None)
                prior_owner_close = any(
                    accepted_index < stay_received
                    and accepted_record.get("owner_id") != cancel_owner
                    and any(drain_index < stay_received
                            for drain_index in drained_by_owner[accepted_record["owner_id"]])
                    for accepted_index, accepted_record in reviewed
                    if accepted_record.get("kind") == "before-unload"
                    and accepted_record.get("accepted") is True
                    and accepted_record.get("owner_id") in drained_by_owner
                ) if stay_received is not None else False
                retry_after_cancel = any(index > cancel_index for index, _ in global_requests)
                if prior_owner_close and retry_after_cancel:
                    matches.append((close_index, stayed[0][0], request_id, stay_received))
        if matches:
            cancellation = (cancel_index, cancel_owner, matches[-1][1], matches[-1][2], matches[-1][3])
            break
    assert cancellation is not None, "Global quit cancellation did not match a beforeunload Stay"
    cancel_index, _, _, _, _ = cancellation
    retries = [index for index, _ in global_requests if index > cancel_index]
    assert retries, "Global quit was not retried after Stay"
    successful_start = retries[-1]
    accepted = [(index, record) for index, record in reviewed
                if index > global_requests[0][0] and record.get("kind") == "before-unload"
                and record.get("accepted") is True]
    accepted_before_stay = [(index, record) for index, record in accepted if index < cancellation[0]]
    accepted_after_retry = [(index, record) for index, record in accepted if index > successful_start]
    assert accepted_before_stay and accepted_after_retry, \
        "Exercise accepted owner close before Stay and a successful close after quit retry"
    assert any(record["owner_id"] == cancellation[1] for _, record in accepted_after_retry), \
        "Retry must close the owner whose beforeunload Stay canceled quit"
    for index, record in accepted:
        owner_id = record["owner_id"]
        assert any(drain_index > index for drain_index in drained_by_owner[owner_id]), \
            f"Accepted beforeunload did not drain owner {owner_id}"
    stay_owner = cancellation[1]
    stay_request_id = cancellation[3]
    stay_received = cancellation[4]
    prior_closed = [(index, record) for index, record in accepted_before_stay
                    if record["owner_id"] != stay_owner
                    and drained_by_owner[record["owner_id"]][0] < stay_received]
    assert prior_closed, "Quit must drain an accepted owner before presenting the next owner's Stay"
    already_drained = {owner_id for owner_id, indices in drained_by_owner.items()
                       if indices[0] < successful_start}
    assert not any(record["owner_id"] in already_drained for _, record in accepted_after_retry), \
        "Retry reopened an owner that had already drained"
    checks["global_quit_stay_cancels_and_retry_closes_owners_sequentially"] = True

if args.require_clean_stay_tabs:
    stay_cancellations = [(index, record) for index, record in events("RUNE_CEF_CLOSE_CANCELLED")
                          if record.get("window_close_cancelled") is True]
    assert stay_cancellations, "No Stay cancellation with a tab-state snapshot was observed"
    for _, record in stay_cancellations:
        owner_id = integer(record, "owner_id")
        state = record.get("tabs_state")
        assert isinstance(state, dict), "Stay cancellation is missing tabs_state"
        assert integer(state, "owner_id") == owner_id, "Stay tab-state snapshot belongs to another owner"
        assert state.get("close_in_progress") is False, "Stay left close_in_progress set"
        tabs = state.get("tabs")
        assert isinstance(tabs, list) and tabs, "Stay tab-state snapshot has no tabs"
        active_tab_id = state.get("active_tab_id")
        assert isinstance(active_tab_id, int) and not isinstance(active_tab_id, bool), \
            "Stay tab-state snapshot has no active tab"
        tab_ids = []
        for tab in tabs:
            assert isinstance(tab, dict), "Malformed tab entry in Stay snapshot"
            tab_ids.append(integer(tab, "id"))
            assert tab.get("closing") is False, "Stay left a tab marked closing"
        assert len(tab_ids) == len(set(tab_ids)) and active_tab_id in tab_ids, \
            "Stay active tab is absent or duplicated"
    checks["stay_cancellation_restores_clean_owner_tab_state"] = True

print(json.dumps({
    "tested_at": datetime.now().astimezone().isoformat(),
    "scope": "bounded-multi-window-owner-routing-" + args.lifecycle,
    "log_checks_passed": True,
    "owners": sorted(owners),
    "browser_owner_tab_map": {str(browser): {"owner_id": owner, "tab_id": tab}
                               for browser, (owner, tab) in sorted(browser_owner.items())},
    "checks": checks,
    "provenance": provenance,
    "log_sha256": hashlib.sha256(session.encode()).hexdigest(),
    "verifier_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
    "full_TAB04_passed": False,
    "multiple_windows_bounded_passed": True,
    "production_migration_gate_passed": False,
}, indent=2))
