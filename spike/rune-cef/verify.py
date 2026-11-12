"""Verify real fixture/CEF output from the latest completed live probe session."""
import json
import re
import sys
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo
from capture_provenance import session_provenance

root = Path(__file__).resolve().parent
log = (root / '.cache/cef-window.log').read_text()
marker = 'RUNE_CEF_RUNTIME_READY cdp=off profile=incognito'
assert marker in log, 'No real CEF runtime session recorded'
session = log[log.rfind(marker):]
provenance = session_provenance(root, session)

def messages(prefix):
    return [json.loads(line[len(prefix):]) for line in session.splitlines() if line.startswith(prefix)]

args = sys.argv[1:]
control = '--ax-control' in args
lifecycle = next((arg.split('=', 1)[1] for arg in args if arg.startswith('--lifecycle=')), 'finish')
assert lifecycle in {'finish', 'window-close', 'native-quit'}, f'Unknown lifecycle mode: {lifecycle}'
panes = int(next((arg.split('=', 1)[1] for arg in args if arg.startswith('--panes=')), '2'))
assert panes in {1, 2}, '--panes must be 1 or 2'
expect_resize = '--expect-resize' in args
expect_pane_close = '--expect-pane-close' in args
expect_hide = '--expect-hide' in args
expect_dialogs = '--expect-dialogs' in args
expect_dialog_reset = '--expect-dialog-reset' in args
expect_paused_hide = '--expect-paused-hide' in args

inputs = messages('RUNE_CEF_INPUT ')
clicks = messages('RUNE_CEF_CLICK ')
audits = messages('RUNE_CEF_AX_AUDIT ')
assert 'RUNE_CEF_FIXTURE_READY' in session, 'Fixture never loaded'
for name in (['left'] if panes == 1 else ['left', 'right']):
    assert f'RUNE_CEF_FIXTURE_READY slot={name} ' in session, f'{name} fixture never loaded'
    assert f'RUNE_CEF_LOAD_DONE slot={name} ' in session, f'{name} browser did not finish loading'
    assert f'RUNE_CEF_ATTACHED slot={name} ' in session, f'{name} browser did not attach'
attached = [line for line in session.splitlines() if line.startswith('RUNE_CEF_ATTACHED ')]
assert len(attached) == panes, f'Expected {panes} stable pane slots, found {len(attached)}'
ids = {}
for line in attached:
    match = re.search(r'slot=(left|right) id=(\d+)', line)
    assert match, f'Malformed attach marker: {line}'
    slot, browser_id = match.groups()
    assert slot not in ids, f'{slot} attached more than once'
    ids[slot] = browser_id
assert len(set(ids.values())) == panes, 'Pane slots do not have distinct browser identities'

if lifecycle == 'finish':
    assert 'RUNE_CEF_FINISH_CLICKED' in session, 'Finish test action was not observed'
    assert 'RUNE_CEF_CLOSE_REQUESTED' in session, 'Finish test did not request all browsers to close'
    assert 'RUNE_CEF_SHUTDOWN_COMPLETE' in session, 'Finish test did not shut CEF down'
elif lifecycle == 'window-close':
    assert 'RUNE_CEF_WINDOW_CLOSE_REQUESTED' in session, 'Native window close was not observed'
    assert 'RUNE_CEF_CLOSE_REQUESTED' in session, 'Native close did not request all browsers to close'
    assert 'RUNE_CEF_SHUTDOWN_COMPLETE' in session, 'Native close did not shut CEF down'
else:
    quit_audits = [line for line in session.splitlines() if line.startswith('RUNE_CEF_QUIT_AUDIT ')]
    assert quit_audits, 'Native quit audit did not run'
    audit_fields = dict(re.findall(r'(initialized|owned_browsers)=(\d+)', quit_audits[-1]))
    assert audit_fields == {'initialized': '0', 'owned_browsers': '0'}, \
        f'CEF remained active or owned a browser at Rune quit: {audit_fields}'

viewport_lines = [line for line in session.splitlines() if line.startswith('RUNE_CEF_VIEWPORT ')]
viewport_events = []
for line in viewport_lines:
    match = re.search(r'slot=(left|right) id=(\d+) host=([\d.,-]+) browser=([\d.,-]+)', line)
    assert match, f'Malformed viewport event: {line}'
    viewport_events.append(match.groups())
if expect_resize:
    for slot in (['left'] if panes == 1 else ['left', 'right']):
        events = [event for event in viewport_events if event[0] == slot]
        assert len(events) >= 2, f'{slot} pane had no repeated native viewport layout'
        assert {event[1] for event in events} == {ids[slot]}, f'{slot} browser identity changed during resize'
        assert len({event[2] for event in events}) >= 2, f'{slot} viewport bounds did not change'

load_audits = [audit for audit in audits if audit.get('reason') == 'load']
if control:
    assert 'RUNE_CEF_AX_BRIDGE_INSTALLED' not in session, 'Control accidentally enabled the bridge'
    assert load_audits, 'No accessibility control audit recorded'
    assert load_audits[-1]['native_has_page_button'] and load_audits[-1]['combined_has_rune_button']
    assert not load_audits[-1]['combined_has_page_button'], 'Expected omission did not reproduce'
else:
    for slot in (['left'] if panes == 1 else ['left', 'right']):
        slot_audits = [audit for audit in load_audits if audit.get('slot') == slot]
        assert slot_audits, f'No ordinary-load AX audit for {slot}'
        audit = slot_audits[-1]
        for key in ['native_has_page_button', 'combined_contains_this_host_page_button',
                    'combined_has_rune_button', 'page_hit_test', 'rune_hit_test',
                    'content_view_preserved', 'page_parent_chain', 'rune_parent_chain']:
            assert audit.get(key), f'{slot} native AX regression: {key}'
        assert audit.get('this_host_occurrences') == 1, f'{slot} host was not exposed exactly once'
        assert audit.get('direct_native_host_occurrences') == panes, f'{slot} host registry count is wrong'
        assert audit.get('live_host_count') == panes, f'{slot} live host count is wrong'
        assert audit.get('native_host_page_button_count', 0) > 0, f'{slot} native page subtree missing'
        assert re.search(rf'RUNE_CEF_AX_BRIDGE_REMOVED slot={slot} id=\d+ clean=true', session), \
            f'{slot} native AX attachment did not detach cleanly'
    assert 'RUNE_CEF_AX_BRIDGE_INSTALLED slot=left' in session
    if panes == 2: assert 'RUNE_CEF_AX_BRIDGE_INSTALLED slot=right' in session
    # Panes can finish their final fixture loads independently. An earlier
    # pane's own load audit may legitimately see the peer on another page.
    # Require the final combined load audit to contain every fixture subtree.
    assert load_audits[-1].get('combined_page_button_count', 0) >= panes, \
        'Final combined tree omitted a pane subtree'
    assert inputs and all(event['trusted'] for event in inputs), 'Untrusted or missing page input recorded'
    assert clicks and all(event['trusted'] for event in clicks), 'Untrusted or missing page click recorded'
    for slot in (['left'] if panes == 1 else ['left', 'right']):
        slot_inputs = [event for event in inputs if event.get('slot') == slot
                       and event.get('browser_id') == int(ids[slot])]
        assert slot_inputs and slot_inputs[-1].get('value') == 'rune-cef-test', \
            f'{slot} latest page input was not the expected trusted value'
        assert any(event.get('slot') == slot and event.get('browser_id') == int(ids[slot])
                   for event in clicks), f'{slot} page received no trusted click'
    assert 'RenderWidgetHostViewCocoa' in session, 'Native page responder not observed'

if expect_pane_close:
    assert panes == 2, '--expect-pane-close requires --panes=2'
    assert f'RUNE_CEF_SLOT_CLOSED slot=left id={ids["left"]}' in session, 'Left pane did not close'
    close_audits = [audit for audit in audits if audit.get('slot') == 'left' and audit.get('reason') == 'close']
    assert close_audits, 'Left pane close audit missing'
    close_audit = close_audits[-1]
    assert close_audit.get('this_host_occurrences') == 0
    assert close_audit.get('live_host_count') == 1
    assert close_audit.get('direct_native_host_occurrences') == 1
    assert not close_audit.get('combined_contains_this_host_page_button')
    peer_audits = [audit for audit in audits if audit.get('slot') == 'right' and audit.get('reason') == 'peer-closed']
    assert peer_audits and peer_audits[-1].get('live_host_count') == 1
    assert peer_audits[-1].get('this_host_occurrences') == 1
    right_close = session.find('RUNE_CEF_SLOT_CLOSED slot=right ')
    shutdown = session.find('RUNE_CEF_SHUTDOWN_COMPLETE')
    assert right_close >= 0 and shutdown > right_close, 'Closing left shut down CEF before right closed'

if expect_hide:
    assert panes == 2, '--expect-hide requires --panes=2'
    visibility = re.findall(r'RUNE_CEF_SLOT_VISIBILITY slot=left id=(\d+) hidden=(true|false)', session)
    assert ('true' in [hidden for _, hidden in visibility] and 'false' in [hidden for _, hidden in visibility]), \
        'Left pane was not both hidden and shown'
    assert all(browser_id == ids['left'] for browser_id, _ in visibility), 'Left browser identity changed during hide/show'
    hidden = [audit for audit in audits if audit.get('slot') == 'left' and audit.get('reason') == 'hidden']
    shown = [audit for audit in audits if audit.get('slot') == 'left' and audit.get('reason') == 'shown']
    peer_hidden = [audit for audit in audits if audit.get('slot') == 'right' and audit.get('reason') == 'peer-hidden']
    peer_shown = [audit for audit in audits if audit.get('slot') == 'right' and audit.get('reason') == 'peer-shown']
    assert hidden and hidden[-1].get('live_host_count') == 1 and hidden[-1].get('this_host_occurrences') == 0
    assert not hidden[-1].get('combined_contains_this_host_page_button')
    assert shown and shown[-1].get('live_host_count') == 2 and shown[-1].get('this_host_occurrences') == 1
    assert shown[-1].get('combined_contains_this_host_page_button')
    assert peer_hidden and peer_hidden[-1].get('live_host_count') == 1 and peer_hidden[-1].get('this_host_occurrences') == 1
    assert peer_shown and peer_shown[-1].get('live_host_count') == 2 and peer_shown[-1].get('this_host_occurrences') == 1

dialog_received = messages('RUNE_CEF_DIALOG_RECEIVED ')
dialog_opened = messages('RUNE_CEF_DIALOG_REVIEW_OPENED ')
dialog_reviewed = messages('RUNE_CEF_DIALOG_REVIEWED ')
dialog_invalidated = messages('RUNE_CEF_DIALOG_INVALIDATED ')
dialog_focus_checks = messages('RUNE_CEF_DIALOG_FOCUS_CHECK ')
dialog_focus_returns = messages('RUNE_CEF_DIALOG_FOCUS_RETURN ')
peer_selections = messages('RUNE_CEF_PEER_SELECTION ')
dialog_results = messages('RUNE_CEF_DIALOG_RESULT ')
line_list = session.splitlines()

def marker_line(marker, request_id):
    return next((i for i, line in enumerate(line_list)
                if line.startswith(marker + ' ') and request_id in line), None)

paused_hide_verified = False
paused_hide_request_id = None
paused_hide_document_epoch = None
if expect_paused_hide:
    assert not control, '--expect-paused-hide requires the accessibility bridge'
    assert panes == 2, '--expect-paused-hide requires two panes'
    indexed_ax_audits = [
        (index, json.loads(line[len('RUNE_CEF_AX_AUDIT '):]))
        for index, line in enumerate(line_list)
        if line.startswith('RUNE_CEF_AX_AUDIT ')
    ]

    def audit_has_pending(audit, request_id):
        request_ids = audit.get('pending_request_ids')
        return (isinstance(request_ids, list) and request_id in request_ids
                and audit.get('pending_count', 0) >= 1)

    candidates = [event for event in dialog_received
                  if event.get('slot') == 'left' and event.get('kind') == 'alert'
                  and event.get('browser_id') == int(ids['left'])]
    assert candidates, 'No left-pane alert request was observed for paused hide/show'
    resolved_pairs = []
    for request in candidates:
        request_id = request['request_id']
        matching_reviews = [event for event in dialog_reviewed
                            if event.get('request_id') == request_id
                            and event.get('slot') == 'left'
                            and event.get('browser_id') == request['browser_id']
                            and event.get('epoch') == request['epoch']]
        review_index = marker_line('RUNE_CEF_DIALOG_REVIEWED', request_id)
        if len(matching_reviews) != 1 or review_index is None:
            continue
        reviewed = matching_reviews[0]
        result_index = next((index for index, line in enumerate(line_list)
                             if index > review_index and line.startswith('RUNE_CEF_DIALOG_RESULT ')
                             and (result := json.loads(line[len('RUNE_CEF_DIALOG_RESULT '):])).get('slot') == 'left'
                             and result.get('browser_id') == request['browser_id']
                             and result.get('kind') == 'alert'
                             and result.get('accepted') == reviewed.get('accepted')), None)
        if result_index is None:
            continue
        if request_id in {event.get('request_id') for event in dialog_invalidated}:
            continue
        if result_index <= review_index:
            continue
        for hidden_index, hidden_audit in indexed_ax_audits:
            if (hidden_audit.get('reason') != 'hidden' or hidden_audit.get('slot') != 'left'
                    or hidden_audit.get('browser_id') != request['browser_id']
                    or hidden_audit.get('document_epoch') != request['epoch']
                    or not audit_has_pending(hidden_audit, request_id)
                    or hidden_audit.get('live_host_count') != 1
                    or hidden_audit.get('this_host_occurrences') != 0
                    or hidden_audit.get('direct_native_host_occurrences') != 1
                    or hidden_audit.get('combined_contains_this_host_page_button')):
                continue
            for shown_index, shown_audit in indexed_ax_audits:
                if (shown_index <= hidden_index or shown_index >= review_index
                        or shown_audit.get('reason') != 'shown' or shown_audit.get('slot') != 'left'
                        or shown_audit.get('browser_id') != request['browser_id']
                        or shown_audit.get('document_epoch') != request['epoch']
                        or not audit_has_pending(shown_audit, request_id)):
                    continue
                if not (shown_audit.get('live_host_count') == 2
                        and shown_audit.get('this_host_occurrences') == 1
                        and shown_audit.get('direct_native_host_occurrences') == 2
                        and shown_audit.get('native_has_page_button')
                        and shown_audit.get('native_host_page_button_count', 0) > 0
                        and shown_audit.get('combined_contains_this_host_page_button')
                        and shown_audit.get('combined_page_button_count', 0) >= 2):
                    continue
                peer_id = int(ids['right'])
                peer_hidden = any(
                    index > hidden_index and index < shown_index
                    and audit.get('reason') == 'peer-hidden' and audit.get('slot') == 'right'
                    and audit.get('browser_id') == peer_id
                    and audit.get('live_host_count') == 1
                    and audit.get('this_host_occurrences') == 1
                    and audit.get('native_has_page_button')
                    and audit.get('combined_contains_this_host_page_button')
                    for index, audit in indexed_ax_audits
                )
                peer_shown = any(
                    index > shown_index and index < review_index
                    and audit.get('reason') == 'peer-shown' and audit.get('slot') == 'right'
                    and audit.get('browser_id') == peer_id
                    and audit.get('live_host_count') == 2
                    and audit.get('this_host_occurrences') == 1
                    and audit.get('direct_native_host_occurrences') == 2
                    and audit.get('native_has_page_button')
                    and audit.get('combined_contains_this_host_page_button')
                    for index, audit in indexed_ax_audits
                )
                if not peer_hidden or not peer_shown:
                    continue
                resolved_pairs.append((request, hidden_audit, shown_audit))
                break
            if resolved_pairs:
                break
        if resolved_pairs:
            break

    assert resolved_pairs, \
        'No hidden/shown AX audit pair preserved the same pending alert, restored the native subtree, and kept the peer exposed'
    request, _hidden_audit, _shown_audit = resolved_pairs[0]
    paused_hide_verified = True
    paused_hide_request_id = request['request_id']
    paused_hide_document_epoch = request['epoch']

if expect_dialogs:
    assert panes == 2, '--expect-dialogs requires two panes for peer-focus evidence'
    assert dialog_received, 'No page dialog request was retained'
    received_by_id = {event['request_id']: event for event in dialog_received}
    assert len(received_by_id) == len(dialog_received), 'A dialog request identity was reused'
    assert {event['kind'] for event in dialog_received} >= {'alert', 'confirm', 'prompt'}
    reviewed_by_id = {}
    for event in dialog_reviewed:
        request_id = event['request_id']
        assert request_id not in reviewed_by_id, f'Dialog callback resolved more than once: {request_id}'
        reviewed_by_id[request_id] = event
        request = received_by_id.get(request_id)
        assert request is not None, f'Review has no matching received request: {request_id}'
        for key in ['slot', 'browser_id', 'epoch', 'kind']:
            assert event[key] == request[key], f'Dialog identity mismatch for {request_id}: {key}'
        opened = [item for item in dialog_opened if item['request_id'] == request_id]
        assert len(opened) == 1, f'Dialog {request_id} did not have exactly one deliberate Review'
        received_line = marker_line('RUNE_CEF_DIALOG_RECEIVED', request_id)
        opened_line = marker_line('RUNE_CEF_DIALOG_REVIEW_OPENED', request_id)
        reviewed_line = marker_line('RUNE_CEF_DIALOG_REVIEWED', request_id)
        assert received_line is not None and opened_line is not None and reviewed_line is not None
        assert received_line < opened_line < reviewed_line, f'Dialog {request_id} was not reviewed after it arrived'
        assert any(i > received_line and i < opened_line and re.search(r'RUNE_CEF_PENDING_MASK mask=[1-3]', line)
                   for i, line in enumerate(line_list)), f'No passive pending status before Review for {request_id}'
        matching_focus = [item for item in dialog_focus_checks if item['request_id'] == request_id]
        assert matching_focus, f'No arrival focus audit for {request_id}'
        focus = matching_focus[-1]
        assert focus['same_responder'], f'Arrival changed the first responder for {request_id}'
        assert focus['app_active_before'] == focus['app_active_after'], f'Arrival changed app activation for {request_id}'
        assert focus['window_key_before'] == focus['window_key_after'], f'Arrival changed key window for {request_id}'
        snapshots = [item for item in peer_selections if item.get('request_id') == request_id]
        receipt_snapshot = next((item for item in snapshots if item.get('phase') == 'receipt'), None)
        after_snapshot = next((item for item in snapshots if item.get('phase') == 'after'), None)
        assert receipt_snapshot and receipt_snapshot.get('active_id') == 'entry' \
            and receipt_snapshot.get('selection_start') is not None \
            and receipt_snapshot.get('selection_end') is not None, \
            f'No focused peer editor snapshot at receipt for {request_id}'
        assert after_snapshot and after_snapshot.get('active_id') == 'entry' \
            and after_snapshot.get('selection_start') is not None \
            and after_snapshot.get('selection_end') is not None, \
            f'No peer editor snapshot after arrival for {request_id}'
        for key in ['active_id', 'selection_start', 'selection_end']:
            assert receipt_snapshot[key] == after_snapshot[key], f'Peer selection changed on arrival for {request_id}: {key}'
        returned = [item for item in dialog_focus_returns if item['request_id'] == request_id]
        assert returned, f'No deferred focus-return audit for {request_id}'
        focus_return = returned[-1]
        guarded_skips = {'app-inactive', 'window-not-key', 'receipt-view-hidden',
                         'receipt-target-gone', 'receipt-view-unavailable'}
        assert focus_return['restored'] or focus_return['same_responder'] \
            or focus_return['skip_reason'] in guarded_skips, \
            f'Focus restoration had an unguarded skip for {request_id}'
        next_review_line = min((line for other in dialog_reviewed if other['slot'] == event['slot']
                                and other['browser_id'] == event['browser_id']
                                and other['request_id'] != request_id
                                if (line := marker_line('RUNE_CEF_DIALOG_REVIEWED', other['request_id'])) is not None
                                and line > reviewed_line), default=len(line_list))
        page_result = None
        for i, line in enumerate(line_list):
            if not (reviewed_line < i < next_review_line) or not line.startswith('RUNE_CEF_DIALOG_RESULT '):
                continue
            result = json.loads(line[len('RUNE_CEF_DIALOG_RESULT '):])
            if result.get('slot') == event['slot'] and result.get('browser_id') == event['browser_id'] \
                    and result.get('kind') == event['kind'] and result.get('accepted') == event['accepted']:
                page_result = result
                break
        assert page_result is not None, \
            f'Page did not receive the reviewed {event["kind"]} result for {request_id}'
        if event['kind'] == 'prompt':
            expected_value = 'prototype-response' if event['accepted'] else None
            assert page_result.get('value') == expected_value, f'Prompt result text mismatch for {request_id}'
    invalidated_ids = {event['request_id'] for event in dialog_invalidated}
    assert not invalidated_ids.intersection(reviewed_by_id), 'An invalidated dialog was later resolved'
    for request_id, request in received_by_id.items():
        assert request_id in reviewed_by_id or request_id in invalidated_ids, \
            f'Dialog request was neither answered nor invalidated: {request_id}'
    for event in dialog_invalidated:
        request_id = event['request_id']
        received_line = marker_line('RUNE_CEF_DIALOG_RECEIVED', request_id)
        invalidated_line = marker_line('RUNE_CEF_DIALOG_INVALIDATED', request_id)
        assert received_line is not None and invalidated_line is not None and received_line < invalidated_line
        assert marker_line('RUNE_CEF_DIALOG_REVIEW_OPENED', request_id) is None, \
            f'Invalidated request {request_id} opened a sheet'
        assert any(i > received_line and i < invalidated_line and re.search(r'RUNE_CEF_PENDING_MASK mask=[1-3]', line)
                   for i, line in enumerate(line_list)), \
            f'No passive pending status before invalidating {request_id}'
    outcomes = {(event['kind'], event['accepted']) for event in dialog_reviewed}
    assert ('alert', True) in outcomes, 'Alert was not accepted'
    assert {('confirm', True), ('confirm', False)} <= outcomes, 'Confirm accept and cancel paths were not both exercised'
    assert {('prompt', True), ('prompt', False)} <= outcomes, 'Prompt accept and cancel paths were not both exercised'

if expect_dialog_reset:
    reset_events = [event for event in dialog_invalidated
                    if event['reason'] in {'cef-reset', 'navigation', 'explicit-reload'}]
    assert reset_events, 'No navigation/reset invalidated a pending dialog'
    for event in reset_events:
        assert event['request_id'] not in {item['request_id'] for item in dialog_reviewed}, \
            f'Stale dialog resolved after reset: {event["request_id"]}'
    pending_masks = [int(match.group(1)) for line in session.splitlines()
                     if (match := re.search(r'RUNE_CEF_PENDING_MASK mask=(\d+)', line))]
    assert 0 in pending_masks, \
        'Pending status did not clear after dialog invalidation'
    explicit_reloads = [event for event in reset_events if event['reason'] == 'explicit-reload']
    for event in explicit_reloads:
        resolved = [item for item in messages('RUNE_CEF_DIALOG_EXPLICIT_RELOAD_RESOLVED ')
                    if item['request_id'] == event['request_id']]
        assert len(resolved) == 1 and not resolved[0]['accepted'], \
            f'Explicit Reload did not cancel exactly once: {event["request_id"]}'
        assert resolved[0]['slot'] == 'left' and resolved[0]['browser_id'] == int(ids['left']) \
            and resolved[0]['epoch'] == event['epoch'], 'Explicit Reload targeted a replacement page'
        resolved_line = marker_line('RUNE_CEF_DIALOG_EXPLICIT_RELOAD_RESOLVED', event['request_id'])
        assert resolved_line is not None
        reload_line = next((i for i, line in enumerate(line_list)
                            if i > resolved_line and line.startswith(
                                f'RUNE_CEF_RELOAD_REQUESTED slot=left id={ids["left"]}')), None)
        assert reload_line is not None, \
            'Reload started before explicitly abandoning the pending page request'
        assert any(i > reload_line and line.startswith(f'RUNE_CEF_LOAD_DONE slot=left id={ids["left"]}')
                   for i, line in enumerate(line_list)), 'Explicit Reload did not complete on the same browser'

print(json.dumps({
    'tested_at': datetime.now(ZoneInfo('America/Toronto')).isoformat(timespec='seconds'),
    'rune_rev': 'cfd4340f700f4534bfd56af4923cde925a512682',
    'scope': 'accessibility-disabled-control' if control else f'{panes}-pane-live-accessibility',
    'log_checks_passed': True,
    'panes': panes,
    'browser_ids': ids,
    'trusted_input_events': len(inputs),
    'trusted_click_events': len(clicks),
    'lifecycle': lifecycle,
    'cef_shutdown_complete': lifecycle != 'native-quit' or audit_fields == {'initialized': '0', 'owned_browsers': '0'},
    'viewport_events': len(viewport_events),
    'resize_verified': expect_resize,
    'hide_show_verified': expect_hide,
    'paused_hide_verified': paused_hide_verified,
    'paused_hide_request_id': paused_hide_request_id,
    'paused_hide_document_epoch': paused_hide_document_epoch,
    'pane_close_verified': expect_pane_close,
    'dialog_verified': expect_dialogs,
    'dialog_reset_verified': expect_dialog_reset,
    'dialog_focus_return_observations': dialog_focus_returns,
    'focus_return_audit_scope': 'Deferred one main-queue turn; inactive/non-key focus skips are reported with a reason and require live CUA confirmation.',
    'ax_audits': audits,
    'expected_omission_reproduced': control,
    'mixed_accessibility_passed': not control,
    'production_migration_gate_passed': False,
    'remaining_work': 'Complete basic-browser validation, including real VoiceOver, IME and overlays',
    'source_sha256': provenance['source_sha256'],
    'source_files_sha256': provenance['source_files'],
    'runtime_source_sha256': provenance['runtime_source_sha256'],
    'binary_sha256': provenance['binary_sha256'],
    'build_binary_sha256': provenance['build_binary_sha256'],
    'native_library_sha256': provenance['native_library_sha256'],
}, indent=2))
