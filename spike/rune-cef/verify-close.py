#!/usr/bin/env python3
"""Verify the live, provenance-bound beforeunload close sequence."""
import hashlib
import json
import re
import sys
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

from capture_provenance import session_provenance


ROOT = Path(__file__).resolve().parent
log_arg = next((arg.split('=', 1)[1] for arg in sys.argv[1:] if arg.startswith('--log=')), None)
log_path = Path(log_arg).expanduser() if log_arg else ROOT / '.cache/cef-window.log'
if not log_path.is_absolute():
    log_path = Path.cwd() / log_path
log = log_path.read_text(encoding='utf-8')
runtime_marker = 'RUNE_CEF_RUNTIME_READY cdp=off profile=incognito'
assert runtime_marker in log, f'No real CEF runtime session in {log_path}'
session = log[log.rfind(runtime_marker):]
provenance = session_provenance(ROOT, session)
lines = session.splitlines()


def json_events(marker):
    return [(index, json.loads(line[len(marker) + 1:]))
            for index, line in enumerate(lines) if line.startswith(marker + ' ')]


def marker_indices(marker):
    return [index for index, line in enumerate(lines) if line.startswith(marker)]


attached = []
for line in lines:
    if line.startswith('RUNE_CEF_ATTACHED '):
        match = re.search(r'slot=(left|right) id=(\d+)', line)
        assert match, f'Malformed pane attachment: {line}'
        attached.append((match.group(1), int(match.group(2))))
assert len(attached) == 2, f'Expected exactly two browser attachments, found {attached}'
ids = dict(attached)
assert set(ids) == {'left', 'right'} and len(set(ids.values())) == 2, \
    f'Expected stable, distinct pane IDs: {attached}'


def parse_slot_markers(prefix):
    records = []
    for index, line in enumerate(lines):
        if not line.startswith(prefix + ' '):
            continue
        match = re.search(r'slot=(left|right) id=(\d+)', line)
        assert match, f'Malformed {prefix} marker: {line}'
        slot, browser_id = match.groups()
        assert int(browser_id) == ids[slot], f'{prefix} changed {slot} browser identity: {line}'
        records.append((index, slot, int(browser_id), line))
    return records


close_requests = parse_slot_markers('RUNE_CEF_SLOT_CLOSE_REQUESTED')
closed = parse_slot_markers('RUNE_CEF_SLOT_CLOSED')
native_closes = marker_indices('RUNE_CEF_NATIVE_CLOSE_REQUESTED')
chrome_closes = marker_indices('RUNE_CEF_CHROME_CLOSE_REQUESTED')
native_close_tests = marker_indices('RUNE_CEF_NATIVE_CLOSE_TEST_CLICKED')
native_cmd_w = marker_indices('RUNE_CEF_NATIVE_CMD_W_CONSUMED')
native_quits = marker_indices('RUNE_CEF_NATIVE_QUIT_REQUESTED')
assert native_close_tests, 'No diagnostic AppKit close control was used'
assert native_cmd_w, 'No host-consumed Cmd-W close was observed'
assert chrome_closes, 'No Rune window-menu Close request was observed'
assert len(native_quits) >= 2, 'Expected two Cmd-Q close attempts after Stay responses'
assert close_requests, 'No CEF browser close requests were observed'

received = json_events('RUNE_CEF_DIALOG_RECEIVED')
opened = json_events('RUNE_CEF_DIALOG_REVIEW_OPENED')
reviewed = json_events('RUNE_CEF_DIALOG_REVIEWED')
cancelled = json_events('RUNE_CEF_CLOSE_CANCELLED')
before_unload = {event['request_id']: (index, event) for index, event in received
                 if event.get('kind') == 'before-unload'}
assert len(before_unload) == sum(event.get('kind') == 'before-unload' for _, event in received), \
    'A beforeunload request identity was reused'
reviewed_before_unload = [event for _, event in reviewed if event.get('kind') == 'before-unload']
reviewed_ids = [event.get('request_id') for event in reviewed_before_unload]
assert len(reviewed_ids) == len(set(reviewed_ids)), 'A beforeunload callback was reviewed more than once'
assert set(reviewed_ids) == set(before_unload), 'A beforeunload callback was not deliberately reviewed exactly once'
for request_id in before_unload:
    assert sum(event.get('request_id') == request_id for _, event in opened) == 1, \
        f'Beforeunload request {request_id} did not open exactly one deliberate Review'


def reviewed_request(slot, accepted, after=-1, before=None):
    for index, event in reviewed:
        if (index <= after or (before is not None and index >= before)
                or event.get('kind') != 'before-unload'
                or event.get('slot') != slot or event.get('browser_id') != ids[slot]
                or event.get('accepted') is not accepted):
            continue
        request_id = event.get('request_id')
        received_record = before_unload.get(request_id)
        opened_records = [(opened_index, opened_event) for opened_index, opened_event in opened
                          if opened_event.get('request_id') == request_id]
        assert received_record, f'No matching beforeunload receipt for review {request_id}'
        assert received_record[0] < index, f'Beforeunload request {request_id} reviewed before receipt'
        assert len(opened_records) == 1 and opened_records[0][0] < index, \
            f'Beforeunload request {request_id} did not have exactly one deliberate Review'
        return index, event
    return None


def close_request(slot, after=-1, before=None):
    return next((record for record in close_requests
                 if record[0] > after and (before is None or record[0] < before)
                 and record[1] == slot), None)


def closed_slot(slot, after=-1):
    return next((record for record in closed
                 if record[0] > after and record[1] == slot), None)


def assert_left_stay(trigger_index, label, before):
    left_request = close_request('left', trigger_index, before)
    assert left_request, f'{label} did not request the left pane'
    stay = reviewed_request('left', False, after=left_request[0], before=before)
    assert stay, f'{label} was not canceled with Stay on the left pane'
    stay_index, event = stay
    cancel_record = next(((index, cancelled_event) for index, cancelled_event in cancelled
                          if cancelled_event.get('request_id') == event.get('request_id')
                          and cancelled_event.get('slot') == 'left'
                          and cancelled_event.get('browser_id') == ids['left']), None)
    assert cancel_record and cancel_record[1].get('window_close_cancelled') is True, \
        f'{label} Stay did not cancel the active window-close sequence'
    assert cancel_record[0] < stay_index, f'{label} cancellation marker came after its Review result'
    assert close_request('right', trigger_index, stay_index) is None, \
        f'{label} requested the right pane before left Stay'
    assert not any(index < stay_index for index, _, _, _ in closed), \
        f'A pane closed before {label} Stay canceled the close sequence'
    return stay_index, event['request_id']


appkit_clicked = native_close_tests[0]
appkit_close = next((index for index in native_closes if index > appkit_clicked), None)
assert appkit_close is not None, 'Diagnostic AppKit close did not reach the native close hook'
cmd_w_consumed = next((index for index in native_cmd_w if index > appkit_close), None)
assert cmd_w_consumed is not None, 'Host-consumed Cmd-W did not follow the AppKit Stay response'
appkit_stay_index, appkit_stay_id = assert_left_stay(
    appkit_close, 'Diagnostic AppKit close', cmd_w_consumed
)
menu_close = next((index for index in chrome_closes if index > cmd_w_consumed), None)
assert menu_close is not None, 'Rune window-menu Close did not follow the Cmd-W Stay response'
cmd_w_stay_index, cmd_w_stay_id = assert_left_stay(
    cmd_w_consumed, 'Host-consumed Cmd-W', menu_close
)

first_native_quit = next((index for index in native_quits if index > menu_close), None)
assert first_native_quit is not None, 'No Cmd-Q close attempt followed the window-menu Stay'
menu_stay_index, menu_stay_id = assert_left_stay(
    menu_close, 'Rune window-menu Close', first_native_quit
)
quit_after_first_stay = first_native_quit
left_second_close = close_request('left', quit_after_first_stay)
assert left_second_close, 'Cmd-Q did not retry close on the surviving left pane'
left_leave = reviewed_request('left', True, after=left_second_close[0])
assert left_leave, 'Second close attempt did not deliberately choose Leave on the left pane'
left_leave_index, left_leave_event = left_leave
left_closed = closed_slot('left', left_leave_index)
assert left_closed, 'Left browser did not close after its accepted Leave'

right_after_left = close_request('right', left_closed[0])
assert right_after_left, 'Sequential close did not request the right pane after left closed'
right_cancel = reviewed_request('right', False, after=right_after_left[0])
assert right_cancel, 'Second Cmd-Q attempt was not canceled with Stay on the right pane'
right_cancel_index, right_cancel_event = right_cancel
right_cancel_marker = next(((index, event) for index, event in cancelled
                            if event.get('request_id') == right_cancel_event.get('request_id')
                            and event.get('slot') == 'right'
                            and event.get('browser_id') == ids['right']), None)
assert right_cancel_marker and right_cancel_marker[1].get('window_close_cancelled') is True, \
    'Right Stay did not cancel its active window-close sequence'
quit_after_right_stay = next((index for index in native_quits if index > right_cancel_index), None)
assert quit_after_right_stay is not None, 'No final Cmd-Q close attempt followed the right Stay'
right_final_close = close_request('right', quit_after_right_stay)
assert right_final_close, 'Final Cmd-Q did not retry close on the surviving right pane'
right_leave = reviewed_request('right', True, after=right_final_close[0])
assert right_leave, 'Final close attempt did not deliberately choose Leave on the right pane'
right_closed = closed_slot('right', right_leave[0])
assert right_closed, 'Right browser did not close after its accepted Leave'

shutdown = marker_indices('RUNE_CEF_SHUTDOWN_COMPLETE')
assert shutdown and shutdown[-1] > right_closed[0], 'CEF shutdown did not follow the final browser close'
assert not any(index < shutdown[-1] for index in marker_indices('RUNE_CEF_WINDOW_CLOSE_REQUESTED')), \
    'Rune on_close ran before CEF shutdown; a close path bypassed the native veto'
quit_audits = marker_indices('RUNE_CEF_QUIT_AUDIT ')
assert quit_audits, 'Rune quit audit was not recorded'
audit_line = lines[quit_audits[-1]]
audit_fields = dict(re.findall(r'(initialized|owned_browsers)=(\d+)', audit_line))
assert audit_fields == {'initialized': '0', 'owned_browsers': '0'}, \
    f'Runtime or browsers remained at final quit: {audit_fields}'

checks = {
    'native_window_close_vetoed_before_rune_on_close': True,
    'appkit_close_via_diagnostic_control_kept_both_browsers_open': True,
    'cmd_w_stay_kept_both_browsers_open': True,
    'rune_window_menu_close_stay_kept_both_browsers_open': True,
    'first_retry_left_leave_then_sequential_right_request': True,
    'second_stay_kept_right_browser_open': True,
    'final_right_leave_closed_browser': True,
    'cef_shutdown_before_quit': True,
}
verifier_hash = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()
print(json.dumps({
    'tested_at': datetime.now(ZoneInfo('America/Toronto')).isoformat(timespec='seconds'),
    'log_path': str(log_path),
    'scope': 'two-pane-beforeunload-native-close-and-quit',
    'log_checks_passed': True,
    'browser_ids': ids,
    'checks': checks,
    'dialog_request_ids': {
        'appkit_close_left_stay': appkit_stay_id,
        'cmd_w_left_stay': cmd_w_stay_id,
        'window_menu_left_stay': menu_stay_id,
        'left_leave': left_leave_event['request_id'],
        'right_stay': right_cancel_event['request_id'],
        'final_right_leave': right_leave[1]['request_id'],
    },
    'quit_audit': audit_fields,
    'draft_value_preservation_verified': False,
    'voiceover_verified': False,
    'production_migration_gate_passed': False,
    'source_sha256': provenance['source_sha256'],
    'source_files_sha256': provenance['source_files'],
    'runtime_source_sha256': provenance['runtime_source_sha256'],
    'binary_sha256': provenance['binary_sha256'],
    'build_binary_sha256': provenance['build_binary_sha256'],
    'native_library_sha256': provenance['native_library_sha256'],
    'verifier_sha256': verifier_hash,
}, indent=2))
