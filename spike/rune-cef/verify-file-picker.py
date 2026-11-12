#!/usr/bin/env python3
"""Verify real file-input selection retention and trusted Cancel events."""
import argparse
import hashlib
import json
import re
import unicodedata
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
assert runtime_marker in log, f'No live CEF runtime session in {log_path}'
session = log[log.rfind(runtime_marker):]
provenance = session_provenance(ROOT, session)
lines = session.splitlines()

attached = []
for line in lines:
    if line.startswith('RUNE_CEF_ATTACHED '):
        match = re.search(r'slot=(left|right) id=(\d+)', line)
        assert match, f'Malformed browser attachment: {line}'
        attached.append((match.group(1), int(match.group(2))))
assert len(attached) == 2, f'Expected two stable pane attachments, found {attached}'
browser_ids = dict(attached)
assert set(browser_ids) == {'left', 'right'} and len(set(browser_ids.values())) == 2, \
    f'Pane identities are not distinct and stable: {attached}'

events = []
prefix = 'RUNE_CEF_PAGE_CONSOLE '
for index, line in enumerate(lines):
    if not line.startswith(prefix):
        continue
    match = re.match(r'slot=(left|right) id=(\d+) message=(.*)$', line[len(prefix):])
    if not match or not match.group(3).startswith('RUNE_CEF_FILE_SELECTION '):
        continue
    slot, browser_id, message = match.groups()
    event = json.loads(message[len('RUNE_CEF_FILE_SELECTION '):])
    assert slot in browser_ids and int(browser_id) == browser_ids[slot], \
        f'File selection event has unknown browser identity: {line}'
    events.append((index, slot, int(browser_id), event))


def normalized_files(event):
    files = event.get('files')
    assert isinstance(files, list), f'File snapshot missing list: {event}'
    normalized = []
    for file in files:
        assert isinstance(file.get('name'), str) and isinstance(file.get('size'), int), \
            f'Malformed file entry: {event}'
        normalized.append((unicodedata.normalize('NFC', file['name']), file['size']))
    return sorted(normalized)


def require_one(records, input_id, event_name, description):
    found = [(index, event) for index, event in records
             if event.get('input_id') == input_id and event.get('event') == event_name]
    assert len(found) == 1, f'Expected exactly one {description} for {input_id}, got {len(found)}'
    return found[0]


expected = {
    'upload-file': [('crab-upload-fixture.txt', 50)],
    'upload-files': [('café-日本.txt', 45), ('crab-upload-fixture.txt', 50)],
}
checked = {}
for input_id, expected_list in expected.items():
    records = [(index, event) for index, slot, browser_id, event in events
               if slot == 'left' and browser_id == browser_ids['left']
               and event.get('input_id') == input_id]
    assert records, f'No file selection events for {input_id}'

    # The first trusted selection must generate one input and one change event.
    input_index, input_event = require_one(records, input_id, 'input', 'input event')
    change_index, change_event = require_one(records, input_id, 'change', 'change event')
    assert input_index < change_index, f'{input_id} change preceded input'
    assert input_event.get('trusted') is True and change_event.get('trusted') is True, \
        f'{input_id} selection events were not trusted'
    assert normalized_files(input_event) == expected_list, \
        f'{input_id} input event had unexpected selection: {input_event}'
    assert normalized_files(change_event) == expected_list, \
        f'{input_id} change event had unexpected selection: {change_event}'
    assert input_event.get('event_counts') == {'input': 1, 'change': 0, 'cancel': 0}
    assert change_event.get('event_counts') == {'input': 1, 'change': 1, 'cancel': 0}

    manual_reads = [(index, event) for index, event in records
                    if event.get('event') == 'manual-read']
    assert len(manual_reads) == 2, \
        f'Expected pre- and post-cancel manual reads for {input_id}, got {len(manual_reads)}'
    (before_index, before_event), (after_index, after_event) = manual_reads
    assert change_index < before_index, f'{input_id} was read before selection completed'
    assert before_event.get('trusted') is True
    assert before_event.get('event_counts') == {'input': 1, 'change': 1, 'cancel': 0}
    assert normalized_files(before_event) == expected_list, \
        f'{input_id} pre-cancel manual read differed from the selection'

    cancel_index, cancel_event = require_one(records, input_id, 'cancel', 'trusted cancel event')
    assert cancel_index > before_index, f'{input_id} Cancel preceded its manual read'
    assert cancel_event.get('trusted') is True, f'{input_id} Cancel event was not trusted'
    assert cancel_event.get('event_counts') == {'input': 1, 'change': 1, 'cancel': 1}, \
        f'{input_id} Cancel fired unexpected input/change events: {cancel_event}'
    assert normalized_files(cancel_event) == expected_list, \
        f'{input_id} Cancel did not retain the selected files: {cancel_event}'

    assert after_index > cancel_index, f'{input_id} post-cancel read preceded Cancel'
    assert after_event.get('trusted') is True
    assert after_event.get('event_counts') == cancel_event.get('event_counts'), \
        f'{input_id} manual read changed event counts after Cancel'
    assert normalized_files(after_event) == expected_list, \
        f'{input_id} post-cancel read did not retain the selected files'

    checked[input_id] = {
        'expected_files_nfc': [{'name': name, 'size': size} for name, size in expected_list],
        'trusted_selection_input_change': True,
        'trusted_cancel_retained_files': True,
        'post_cancel_read_confirmed': True,
        'event_counts': after_event['event_counts'],
    }

shutdown_indices = [index for index, line in enumerate(lines)
                    if line.startswith('RUNE_CEF_SHUTDOWN_COMPLETE')]
assert shutdown_indices, 'CEF did not complete shutdown'
quit_indices = [index for index, line in enumerate(lines)
                if line.startswith('RUNE_CEF_QUIT_AUDIT ')]
assert quit_indices and quit_indices[-1] > shutdown_indices[-1], \
    'No final post-shutdown quit audit was recorded'
quit_fields = dict(re.findall(r'(initialized|owned_browsers)=(\d+)', lines[quit_indices[-1]]))
assert quit_fields == {'initialized': '0', 'owned_browsers': '0'}, \
    f'Runtime or browsers remained active at quit: {quit_fields}'

print(json.dumps({
    'tested_at': datetime.now(ZoneInfo('America/Toronto')).isoformat(timespec='seconds'),
    'log_path': str(log_path),
    'scope': 'trusted-single-and-multiple-file-selection-cancel-retention',
    'log_checks_passed': True,
    'browser_ids': browser_ids,
    'inputs': checked,
    'cef_shutdown_and_quit_audit_clean': True,
    'bounded_file_picker_cancel_passed': True,
    'full_FILE03_passed': False,
    'production_migration_gate_passed': False,
    'source_sha256': provenance['source_sha256'],
    'source_files_sha256': provenance['source_files'],
    'runtime_source_sha256': provenance['runtime_source_sha256'],
    'binary_sha256': provenance['binary_sha256'],
    'build_binary_sha256': provenance['build_binary_sha256'],
    'native_library_sha256': provenance['native_library_sha256'],
    'verifier_sha256': hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
}, indent=2))
