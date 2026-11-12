#!/usr/bin/env python3
"""Verify provenance-bound native authentication flows in a real Rune/CEF session."""
import argparse
import hashlib
import json
import re
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

from capture_provenance import session_provenance


ROOT = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--log', type=Path, default=ROOT / '.cache/cef-window.log')
args = parser.parse_args()
log_path = args.log.expanduser()
if not log_path.is_absolute():
    log_path = Path.cwd() / log_path
log = log_path.read_text(encoding='utf-8')
runtime_marker = 'RUNE_CEF_RUNTIME_READY cdp=off profile=incognito'
assert runtime_marker in log, f'No real CEF runtime session in {log_path}'
session = log[log.rfind(runtime_marker):]
provenance = session_provenance(ROOT, session)
lines = session.splitlines()


def json_events(marker):
    prefix = marker + ' '
    return [(index, json.loads(line[len(prefix):]))
            for index, line in enumerate(lines) if line.startswith(prefix)]


def marker_indices(marker):
    return [index for index, line in enumerate(lines) if line.startswith(marker)]


attached = []
for line in lines:
    if line.startswith('RUNE_CEF_ATTACHED '):
        match = re.search(r'slot=(left|right) id=(\d+)', line)
        assert match, f'Malformed pane attachment: {line}'
        attached.append((match.group(1), int(match.group(2))))
assert len(attached) == 2, f'Expected exactly two browser attachments, found {attached}'
browser_ids = dict(attached)
assert set(browser_ids) == {'left', 'right'} and len(set(browser_ids.values())) == 2, \
    f'Expected stable, distinct pane IDs: {attached}'

received = json_events('RUNE_CEF_AUTH_RECEIVED')
focus_checks = json_events('RUNE_CEF_AUTH_FOCUS_CHECK')
opened = json_events('RUNE_CEF_AUTH_REVIEW_OPENED')
reviewed = json_events('RUNE_CEF_AUTH_REVIEWED')
invalidated = json_events('RUNE_CEF_AUTH_INVALIDATED')
focus_returns = json_events('RUNE_CEF_AUTH_FOCUS_RETURN')
assert received, 'No authentication challenge was captured'

def id_map(records, name):
    result = {}
    for index, event in records:
        request_id = event.get('request_id')
        assert isinstance(request_id, str) and request_id, f'{name} missing request_id: {event}'
        assert request_id not in result, f'{name} reused request identity {request_id}'
        result[request_id] = (index, event)
    return result


received_by_id = id_map(received, 'AUTH_RECEIVED')
reviewed_by_id = id_map(reviewed, 'AUTH_REVIEWED')
invalidated_by_id = id_map(invalidated, 'AUTH_INVALIDATED')
assert not (set(reviewed_by_id) & set(invalidated_by_id)), 'A request was both reviewed and invalidated'
assert set(reviewed_by_id) | set(invalidated_by_id) == set(received_by_id), \
    'Each auth receipt must have exactly one deliberate review or invalidation'

for marker_name, records in (
    ('AUTH_RECEIVED', received), ('AUTH_FOCUS_CHECK', focus_checks),
    ('AUTH_REVIEW_OPENED', opened), ('AUTH_REVIEWED', reviewed),
    ('AUTH_INVALIDATED', invalidated), ('AUTH_FOCUS_RETURN', focus_returns),
):
    for _, event in records:
        keys = {str(key).casefold() for key in event}
        assert not keys.intersection({'username', 'password', 'credentials'}), \
            f'{marker_name} logged credential fields'

focus_by_id = id_map(focus_checks, 'AUTH_FOCUS_CHECK')
opened_by_id = id_map(opened, 'AUTH_REVIEW_OPENED')
assert set(focus_by_id) == set(received_by_id), 'Every receipt must have exactly one quiet focus check'
assert set(opened_by_id) <= set(received_by_id), 'Review sheet opened for an unknown auth request'
for request_id, (receipt_index, receipt) in received_by_id.items():
    assert receipt.get('slot') in browser_ids, f'Unknown auth pane: {receipt}'
    slot = receipt['slot']
    assert receipt.get('browser_id') == browser_ids[slot], f'Auth browser identity changed: {receipt}'
    assert request_id in focus_by_id, f'No focus-preservation check for request {request_id}'
    focus_index, focus = focus_by_id[request_id]
    assert focus_index > receipt_index, f'Focus check preceded auth receipt {request_id}'
    assert focus.get('slot') == slot and focus.get('browser_id') == browser_ids[slot], \
        f'Focus check changed pane/browser identity for {request_id}'
    assert focus.get('epoch') == receipt.get('epoch'), f'Auth epoch changed before focus check {request_id}'
    assert focus.get('same_responder') is True, f'Auth receipt changed first responder for {request_id}'
    assert focus.get('app_active_before') == focus.get('app_active_after'), \
        f'Auth receipt changed app activation for {request_id}'
    assert focus.get('window_key_before') == focus.get('window_key_after'), \
        f'Auth receipt changed key-window state for {request_id}'

for request_id, (index, event) in reviewed_by_id.items():
    receipt_index, receipt = received_by_id[request_id]
    assert index > receipt_index, f'Auth review preceded receipt {request_id}'
    assert event.get('slot') == receipt.get('slot') and event.get('browser_id') == receipt.get('browser_id'), \
        f'Auth review identity mismatch for {request_id}'
    assert event.get('epoch') == receipt.get('epoch'), f'Auth review epoch mismatch for {request_id}'
    openings = [(opened_index, opened_event) for opened_index, opened_event in opened
                if opened_event.get('request_id') == request_id]
    assert len(openings) == 1, f'Reviewed auth request {request_id} needs exactly one Review sheet'
    opened_index, opened_event = openings[0]
    assert receipt_index < opened_index < index, f'Auth Review sheet ordering invalid for {request_id}'
    assert focus_by_id[request_id][0] < opened_index, \
        f'Auth Review opened before the quiet receipt focus check for {request_id}'
    assert all(opened_event.get(key) == receipt.get(key)
               for key in ('slot', 'browser_id', 'epoch')), f'Auth Review sheet identity mismatch {request_id}'

for request_id, (index, event) in invalidated_by_id.items():
    receipt_index, receipt = received_by_id[request_id]
    assert index > receipt_index, f'Auth invalidation preceded receipt {request_id}'
    assert event.get('slot') == receipt.get('slot') and event.get('browser_id') == receipt.get('browser_id'), \
        f'Auth invalidation identity mismatch for {request_id}'
    assert event.get('epoch') == receipt.get('epoch'), f'Auth invalidation epoch mismatch for {request_id}'
    assert event.get('cancelled') is True, f'Auth invalidation did not cancel its callback: {request_id}'
    assert not any(opened_event.get('request_id') == request_id for _, opened_event in opened), \
        f'Invalidated auth request {request_id} was also presented'

for reason in ('explicit-navigation', 'stop-loading', 'close'):
    assert any(event.get('reason') == reason for _, event in invalidated), \
        f'No canceled auth request was invalidated by {reason}'

cancelled_reviews = [(index, event) for index, event in reviewed if event.get('accepted') is False]
credential_attempts = [(index, event) for index, event in reviewed if event.get('accepted') is True]
assert cancelled_reviews, 'No deliberate Cancel review was recorded'
assert credential_attempts, 'No nonempty credential submission was recorded'
accepted_console = []
for index, line in enumerate(lines):
    if not line.startswith('RUNE_CEF_PAGE_CONSOLE '):
        continue
    match = re.search(r'slot=(left|right) id=(\d+) message=(.*)$', line)
    if match and match.group(3).strip() == 'RUNE_CEF_AUTH_FIXTURE_ACCEPTED':
        accepted_console.append((index, match.group(1), int(match.group(2))))
assert accepted_console, 'The fixture did not confirm accepted synthetic authentication'
assert any(console_index > review_index and slot == event.get('slot')
           and browser_id == event.get('browser_id')
           for review_index, event in credential_attempts
           for console_index, slot, browser_id in accepted_console), \
    'Fixture acceptance did not follow a credential submission on the same pane'

successful_cancel_return = any(
    event.get('restored') is True and event.get('request_id') == review.get('request_id')
    and index > review_index
    for index, event in focus_returns
    for review_index, review in cancelled_reviews
)
assert successful_cancel_return, 'No canceled auth review restored its receipt responder'

shutdown = marker_indices('RUNE_CEF_SHUTDOWN_COMPLETE')
assert shutdown, 'CEF runtime did not complete shutdown'
quit_audits = marker_indices('RUNE_CEF_QUIT_AUDIT ')
assert quit_audits and quit_audits[-1] > shutdown[-1], 'No post-shutdown quit audit was recorded'
audit_fields = dict(re.findall(r'(initialized|owned_browsers)=(\d+)', lines[quit_audits[-1]]))
assert audit_fields == {'initialized': '0', 'owned_browsers': '0'}, \
    f'Runtime or browsers remained at quit: {audit_fields}'

checks = {
    'receipt_focus_unchanged_before_review': True,
    'review_cancel_and_credential_submission': True,
    'fixture_confirmed_synthetic_authentication': True,
    'explicit_navigation_stop_and_close_cancelled': True,
    'callbacks_resolved_once': True,
    'cef_shutdown_and_quit_audit_clean': True,
}
print(json.dumps({
    'tested_at': datetime.now(ZoneInfo('America/Toronto')).isoformat(timespec='seconds'),
    'log_path': str(log_path),
    'scope': 'two-pane-native-authentication-prompt',
    'log_checks_passed': True,
    'browser_ids': browser_ids,
    'auth_request_ids': {
        'cancel_reviews': [event['request_id'] for _, event in cancelled_reviews],
        'credential_submissions': [event['request_id'] for _, event in credential_attempts],
        'invalidated': {event['reason']: event['request_id'] for _, event in invalidated},
    },
    'checks': checks,
    'physical_file_chooser_verified': False,
    'upload_selection_verified': False,
    'voiceover_verified': False,
    'production_migration_gate_passed': False,
    'source_sha256': provenance['source_sha256'],
    'source_files_sha256': provenance['source_files'],
    'runtime_source_sha256': provenance['runtime_source_sha256'],
    'binary_sha256': provenance['binary_sha256'],
    'build_binary_sha256': provenance['build_binary_sha256'],
    'native_library_sha256': provenance['native_library_sha256'],
    'verifier_sha256': hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
}, indent=2))
