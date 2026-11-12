#!/usr/bin/env python3
"""Verify opt-in retained tabs from one completed, provenance-bound live session."""
import argparse
import hashlib
import json
import re
from datetime import datetime
from pathlib import Path

from capture_provenance import session_provenance


ROOT = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--log', type=Path, default=ROOT / '.cache/cef-window.log')
parser.add_argument('--lifecycle', choices=('tabs', 'quit', 'queued-quit'), default='tabs')
args = parser.parse_args()
log = args.log.read_text()
marker = 'RUNE_CEF_RUNTIME_READY cdp=off profile=incognito'
assert marker in log, 'No native CEF session'
session = log[log.rfind(marker):]
provenance = session_provenance(ROOT, session)
lines = session.splitlines()


def events(name):
    prefix = name + ' '
    return [(i, json.loads(line[len(prefix):])) for i, line in enumerate(lines)
            if line.startswith(prefix)]


created = events('RUNE_CEF_TAB_CREATED')
selected = events('RUNE_CEF_TAB_SELECTED')
closed = events('RUNE_CEF_TAB_CLOSED')
assert len(created) >= 2, 'Create at least two real tabs through the UI'
tabs = {}
for _, event in created:
    tab_id = event['tab_id']
    assert isinstance(tab_id, int) and tab_id not in tabs, 'Tab identity reused'
    ids = event['browser_ids']
    assert len(ids) == 2 and len(set(ids)) == 2 and all(i >= 0 for i in ids)
    assert not set(ids).intersection(i for group in tabs.values() for i in group), 'Browser identity reused'
    tabs[tab_id] = ids
assert list(tabs) == sorted(tabs), 'New tabs must use monotonic identities'
ownership = {browser_id: tab_id for tab_id, ids in tabs.items() for browser_id in ids}
attached = [int(re.search(r' id=(\d+)', line)[1]) for line in lines
            if line.startswith('RUNE_CEF_ATTACHED ')]
assert len(attached) == len(ownership) and set(attached) == set(ownership), \
    'A tab switch recreated, omitted, or duplicated a browser attachment'
assert all(event['tab_id'] in tabs for _, event in selected)
assert all(event['browser_ids'] == tabs[event['tab_id']] for _, event in selected), \
    'A tab selection changed its browser identities'

received = events('RUNE_CEF_DIALOG_RECEIVED')
reviewed = events('RUNE_CEF_DIALOG_REVIEWED')
for records in (received, reviewed, events('RUNE_CEF_INPUT'), events('RUNE_CEF_CLICK')):
    for _, event in records:
        assert event['tab_id'] == ownership[event['browser_id']], 'Callback routed to another tab'

closed_ids = [event['tab_id'] for _, event in closed]
assert len(closed_ids) == len(set(closed_ids)) and set(closed_ids) == set(tabs), \
    'Every created tab must finish closing exactly once'
for tab_id, ids in tabs.items():
    for browser_id in ids:
        assert sum(bool(re.match(rf'RUNE_CEF_SLOT_CLOSED slot=\w+ id={browser_id}(?: |$)', line))
                   for line in lines) == 1, 'A browser did not close exactly once'

cancelled = events('RUNE_CEF_CLOSE_CANCELLED')
assert cancelled, 'No beforeunload Stay cancellation was tested'
for _, event in received:
    matches = [answer for _, answer in reviewed if answer['request_id'] == event['request_id']]
    assert len(matches) == 1, 'A page request was not deliberately reviewed exactly once'
    assert matches[0]['browser_id'] == event['browser_id'] and matches[0]['epoch'] == event['epoch']

checks = {'stable_tab_and_browser_identity': True, 'single_close_per_browser_and_tab': True,
          'callback_tab_identity': True, 'stay_cancellation_observed': True}
if args.lifecycle == 'tabs':
    first, second = list(tabs)[:2]
    visits = [event['tab_id'] for _, event in selected]
    assert visits.count(first) >= 2 and visits.count(second) >= 2, 'Repeat switching both ways'
    inputs = events('RUNE_CEF_INPUT')
    expected = {(first, 'left'): 'tab-one-left-kept', (first, 'right'): 'tab-one-right-kept',
                (second, 'left'): 'tab-two-left-kept', (second, 'right'): 'tab-two-right-kept'}
    for (tab_id, slot), value in expected.items():
        assert any(event['tab_id'] == tab_id and event['slot'] == slot
                   and event.get('value') == value and event.get('trusted') is True
                   for _, event in inputs), f'Missing trusted draft for tab {tab_id}/{slot}'
    alerts = [(i, event) for i, event in received
              if event['tab_id'] == first and event['kind'] == 'alert']
    assert alerts, 'No background-tab alert tested'
    checks_focus = events('RUNE_CEF_DIALOG_FOCUS_CHECK')
    hidden_alert = None
    for i, event in alerts:
        earlier = [(j, selection) for j, selection in selected if j < i]
        if earlier and earlier[-1][1]['tab_id'] == second:
            focus = [f for j, f in checks_focus if j > i and f['request_id'] == event['request_id']]
            assert len(focus) == 1 and focus[0]['same_responder'] is True
            assert focus[0]['app_active_before'] == focus[0]['app_active_after']
            assert focus[0]['window_key_before'] == focus[0]['window_key_after']
            answer = next((j for j, a in reviewed if a['request_id'] == event['request_id']), None)
            assert answer is not None and any(i < j < answer and s['tab_id'] == first for j, s in selected), \
                'Background request was answered without deliberate tab selection'
            hidden_alert = event
            break
    assert hidden_alert is not None, 'Alert arrived before the requesting tab was backgrounded'
    audits = events('RUNE_CEF_AX_AUDIT')
    for tab_id in (first, second):
        for slot in ('left', 'right'):
            hidden = [a for _, a in audits if a.get('tab_id') == tab_id and a.get('slot') == slot
                      and a.get('reason') == 'tab-hidden']
            shown = [a for _, a in audits if a.get('tab_id') == tab_id and a.get('slot') == slot
                     and a.get('reason') == 'tab-shown']
            assert any(a['this_host_occurrences'] == 0 and not a['combined_contains_this_host_page_button']
                       and a['live_host_count'] == 2 for a in hidden), 'Inactive host leaked into AX'
            assert any(a['this_host_occurrences'] == 1 and a['combined_contains_this_host_page_button']
                       and a['live_host_count'] == 2 for a in shown), 'Selected host missing from AX'
    checks.update({'trusted_drafts_entered_in_both_tabs': True,
                   'background_alert_arrived_without_focus_change': True,
                   'hidden_and_shown_native_ax_ownership': True})
    auth = events('RUNE_CEF_AUTH_RECEIVED')
    auth_answers = events('RUNE_CEF_AUTH_REVIEWED')
    assert auth, 'Test an authentication callback in the second tab'
    for i, event in auth:
        assert event['tab_id'] == ownership[event['browser_id']] == second
        answers = [(j, a) for j, a in auth_answers if a['request_id'] == event['request_id']]
        assert len(answers) == 1 and answers[0][0] > i
        assert answers[0][1]['browser_id'] == event['browser_id']
        assert answers[0][1]['tab_id'] == second and answers[0][1]['accepted'] is True
        focus = [f for j, f in events('RUNE_CEF_AUTH_FOCUS_CHECK')
                 if j > i and f['request_id'] == event['request_id']]
        assert len(focus) == 1 and focus[0]['same_responder'] is True
    assert any('RUNE_CEF_AUTH_FIXTURE_ACCEPTED' in line
               and any(f'id={browser_id} message=' in line for browser_id in tabs[second])
               for line in lines), 'Second-tab authentication did not reach the fixture'
    checks['second_tab_authentication_callback_identity_and_success'] = True
else:
    assert session.count('RUNE_CEF_NATIVE_QUIT_REQUESTED') >= 2, 'Retry native quit after Stay'
    assert any(event.get('window_close_cancelled') is True for _, event in cancelled)
    checks['all_tab_quit_cancel_and_retry'] = True
    if args.lifecycle == 'queued-quit':
        close_requests = events('RUNE_CEF_TAB_CLOSE_REQUESTED')
        assert len(close_requests) == 2, 'Exercise Stay and Leave on two scoped close attempts'
        (first_close, target), (second_close, retry) = close_requests
        assert target['tab_id'] == retry['tab_id']
        target_id = target['tab_id']
        command_q = [i for i, line in enumerate(lines)
                     if line.startswith('RUNE_CEF_NATIVE_CMD_Q_CONSUMED ')]
        answers = [(i, a) for i, a in reviewed
                   if a['tab_id'] == target_id and a['kind'] == 'before-unload']
        assert len(answers) == 2
        (stay_i, stay), (leave_i, leave) = answers
        assert stay['accepted'] is False and leave['accepted'] is True
        assert any(first_close < i < stay_i for i in command_q), 'Closing renderer swallowed first Quit'
        assert stay_i < second_close < leave_i
        assert any(second_close < i < leave_i for i in command_q), 'Closing renderer swallowed retry Quit'
        all_requests = [i for i, line in enumerate(lines) if line.startswith('RUNE_CEF_CLOSE_REQUESTED')]
        assert not any(stay_i < i < second_close for i in all_requests), 'Stay reissued queued Quit'
        tab_end = next(i for i, c in closed if c['tab_id'] == target_id)
        assert any(tab_end < i for i in all_requests), 'Leave failed to continue queued all-tab Quit'
        assert any(a['tab_id'] != target_id and a['kind'] == 'before-unload'
                   and i > tab_end for i, a in received), 'Other tab did not receive queued Quit'
        checks['cmd_q_from_closing_renderer_consumed_before_cef'] = True
        checks['stay_cancels_queued_quit_leave_continues_it'] = True

assert 'RUNE_CEF_SHUTDOWN_COMPLETE' in session
assert re.search(r'RUNE_CEF_QUIT_AUDIT (?:owner_id=\d+ )?initialized=0 owned_browsers=0', session), \
    'CEF quit audit did not report zero initialized runtime and owned browsers'
print(json.dumps({'tested_at': datetime.now().astimezone().isoformat(),
                  'scope': 'retained-two-pane-tabs-' + args.lifecycle,
                  'log_checks_passed': True, 'checks': checks, 'tabs': tabs,
                  'source_sha256': provenance['source_sha256'],
                  'provenance': provenance, 'log_sha256': hashlib.sha256(session.encode()).hexdigest(),
                  'verifier_sha256': hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
                  'full_TAB01_passed': False, 'full_TAB03_passed': False,
                  'multiple_windows_validated': False, 'production_migration_gate_passed': False}, indent=2))
