#!/usr/bin/env python3
"""Verify the latest live CEF navigation session from its native callback log."""
import json
import re
import sys
from datetime import datetime
from pathlib import Path
from urllib.parse import urlparse
from zoneinfo import ZoneInfo
from capture_provenance import session_provenance


ROOT = Path(__file__).resolve().parent
args = sys.argv[1:]
log_arg = next((arg.split('=', 1)[1] for arg in args if arg.startswith('--log=')), None)
log_path = Path(log_arg).expanduser() if log_arg else ROOT / '.cache/cef-window.log'
if not log_path.is_absolute():
    log_path = Path.cwd() / log_path
log = log_path.read_text()
runtime_marker = 'RUNE_CEF_RUNTIME_READY cdp=off profile=incognito'
assert runtime_marker in log, f'No live CEF runtime session in {log_path}'
session = log[log.rfind(runtime_marker):]
provenance = session_provenance(ROOT, session)
lines = session.splitlines()


def json_events(prefix):
    events = []
    for index, line in enumerate(lines):
        if line.startswith(prefix + ' '):
            events.append((index, json.loads(line[len(prefix) + 1:])))
    return events


def line_events(prefix):
    return [(i, line) for i, line in enumerate(lines) if line.startswith(prefix + ' ')]


attached = []
for line in lines:
    if line.startswith('RUNE_CEF_ATTACHED '):
        match = re.search(r'slot=(left|right) id=(\d+)', line)
        assert match, f'Malformed browser attachment: {line}'
        attached.append((match.group(1), int(match.group(2))))
assert len(attached) == 2, f'Expected two browser attachments, saw {attached}'
ids = dict(attached)
assert set(ids) == {'left', 'right'} and len(set(ids.values())) == 2, \
    f'Pane slots must have distinct stable browser IDs: {attached}'

requests = json_events('RUNE_CEF_NAVIGATION_REQUESTED')
states = json_events('RUNE_CEF_NAVIGATION_STATE')
actions = json_events('RUNE_CEF_NAVIGATION_ACTION')
assert requests and states and actions, 'Navigation request, state, or action callbacks were not recorded'


def check_identity(events, label):
    for _, event in events:
        slot = event.get('slot')
        assert slot in ids, f'{label} has unknown pane slot: {event}'
        assert event.get('browser_id') == ids[slot], \
            f'{label} changed browser identity for {slot}: {event}'


check_identity(requests, 'Navigation request')
check_identity(states, 'Navigation state')
check_identity(actions, 'Navigation action')
for _, state in states:
    assert isinstance(state.get('url'), str) and isinstance(state.get('loading'), bool), \
        f'Malformed CEF navigation state: {state}'
    assert isinstance(state.get('can_go_back'), bool) and isinstance(state.get('can_go_forward'), bool), \
        f'Missing CEF history availability in state: {state}'
    assert isinstance(state.get('error'), str), f'Missing CEF load error state: {state}'


def url_path(value):
    return urlparse(value).path


def find_request(slot, path, after=-1):
    return next(((i, event) for i, event in requests
                 if i > after and event['slot'] == slot and url_path(event['url']) == path), None)


def find_state(slot, predicate, after=-1):
    return next(((i, event) for i, event in states
                 if i > after and event['slot'] == slot and predicate(event)), None)


def find_action(slot, action, after=-1):
    return next(((i, event) for i, event in actions
                 if i > after and event['slot'] == slot and event.get('action') == action), None)


checks = {}
initial_a = {}
for slot in ('left', 'right'):
    found = find_request(slot, '/page/a')
    assert found, f'{slot} pane was not explicitly navigated to /page/a'
    initial_a[slot] = found[0]
    committed = find_state(slot, lambda state: url_path(state['url']) == '/page/a', found[0])
    assert committed, f'{slot} pane did not report /page/a from a CEF URL/loading callback'
checks['both_panes_navigated_to_page_a'] = True

# The left pane follows the fixture link to B, then exercises native back/forward.
page_b_from_link = find_state('left', lambda state: url_path(state['url']) == '/page/b', initial_a['left'])
assert page_b_from_link, 'Left pane never committed the fixture link destination /page/b'
back = find_action('left', 0, page_b_from_link[0])
assert back, 'Native Back action was not recorded after reaching Page B'
back_state = find_state('left', lambda state: url_path(state['url']) == '/page/a', back[0])
assert back_state, 'CEF did not report Page A after native Back'
forward = find_action('left', 1, back_state[0])
assert forward, 'Native Forward action was not recorded after Back'
assert any(state['slot'] == 'left' and url_path(state['url']) == '/page/a' and state.get('can_go_forward')
           for index, state in states if back[0] < index < forward[0]), \
    'CEF never reported Forward available after Back'
forward_state = find_state('left', lambda state: url_path(state['url']) == '/page/b', forward[0])
assert forward_state, 'CEF did not report Page B after native Forward'
checks['link_back_forward'] = True

redirect = find_request('left', '/redirect', forward_state[0])
assert redirect, 'Left pane was not explicitly navigated through the fixture redirect'
redirect_target = find_state('left', lambda state: url_path(state['url']) == '/page/b', redirect[0])
assert redirect_target, 'CEF did not report the redirect destination /page/b'
checks['redirect_committed'] = True

slow = find_request('left', '/slow', redirect_target[0])
assert slow, 'Left pane was not navigated to the slow response fixture'
slow_loading = find_state('left', lambda state: url_path(state['url']) == '/slow' and state['loading'], slow[0])
assert slow_loading, 'CEF never reported the slow route as loading before Stop'
stop = find_action('left', 3, slow_loading[0])
assert stop, 'Native Stop action was not recorded after slow navigation began'
checks['slow_stop'] = True

reload = find_action('left', 2, stop[0])
assert reload, 'Native Reload action was not recorded after Stop'
reload_state = find_state('left', lambda state: state['url'] and not state['loading'], reload[0])
assert reload_state, 'CEF did not report a completed navigation after Reload'
checks['reload'] = True

error_page = find_request('left', '/error503', reload_state[0])
assert error_page, 'Left pane was not navigated to the HTTP 503 fixture'
error_page_state = find_state('left', lambda state: url_path(state['url']) == '/error503', error_page[0])
assert error_page_state, 'CEF did not report the committed HTTP 503 fixture URL'
checks['http_503_committed'] = True

failed_loads = []
for index, line in line_events('RUNE_CEF_LOAD_FAILED'):
    match = re.search(r'slot=(left|right) id=(\d+) code=(-?\d+) error=(.*)', line)
    if match:
        slot, browser_id, code, error = match.groups()
        assert int(browser_id) == ids[slot], f'Load failure changed browser identity: {line}'
        failed_loads.append((index, slot, int(code), error))
refused = next((item for item in failed_loads
               if item[1] == 'left' and 'ERR_CONNECTION_REFUSED' in item[3]), None)
assert refused, 'No left-pane ERR_CONNECTION_REFUSED callback was recorded'
failure_state = next(((index, state) for index, state in reversed(states)
                      if error_page_state[0] < index < refused[0]
                      and state['slot'] == 'left' and state['error']), None)
assert failure_state, 'CEF did not publish a nonempty navigation error state after connection refusal'
checks['connection_refused_error'] = True

quit_audits = line_events('RUNE_CEF_QUIT_AUDIT')
finish = 'RUNE_CEF_FINISH_CLICKED' in session
if quit_audits:
    fields = dict(re.findall(r'(initialized|owned_browsers)=(\d+)', quit_audits[-1][1]))
    assert fields == {'initialized': '0', 'owned_browsers': '0'}, \
        f'CEF remained active or owned a browser at quit: {fields}'
    cleanup = 'native-quit-audit'
else:
    assert finish and 'RUNE_CEF_SHUTDOWN_COMPLETE' in session, \
        'Final CEF cleanup was not observed through native quit audit or Finish'
    for slot, browser_id in ids.items():
        assert f'RUNE_CEF_SLOT_CLOSED slot={slot} id={browser_id}' in session, \
            f'{slot} browser did not close during Finish'
    cleanup = 'finish'
checks['cef_cleanup'] = True


print(json.dumps({
    'tested_at': datetime.now(ZoneInfo('America/Toronto')).isoformat(timespec='seconds'),
    'log_path': str(log_path),
    'scope': 'two-pane-live-cef-navigation',
    'log_checks_passed': True,
    'browser_ids': ids,
    'navigation_requests': [event for _, event in requests],
    'navigation_actions': [event for _, event in actions],
    'navigation_state_count': len(states),
    'checks': checks,
    'cleanup': cleanup,
    'voiceover_validated': False,
    'ime_validated': False,
    'production_migration_gate_passed': False,
    'source_sha256': provenance['source_sha256'],
    'source_files_sha256': provenance['source_files'],
    'runtime_source_sha256': provenance['runtime_source_sha256'],
    'binary_sha256': provenance['binary_sha256'],
    'build_binary_sha256': provenance['build_binary_sha256'],
    'native_library_sha256': provenance['native_library_sha256'],
}, indent=2))
