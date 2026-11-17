#!/usr/bin/env python3
"""Verify the explicit disposable Rust page-interaction endpoint against real CEF."""
import argparse
import hashlib
import http.server
import importlib.util
import json
from pathlib import Path
import stat
import threading
import time

BASE = Path(__file__).with_name('verify-rust-agent-journey.py')
SPEC = importlib.util.spec_from_file_location('crab_journey_acceptance', BASE)
JOURNEY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(JOURNEY)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--discovery', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--hold', type=float, default=0)
    args = parser.parse_args()
    assert not args.output.exists(), 'Use a fresh evidence path'
    discovery = json.loads(args.discovery.read_text())
    assert discovery['scope'] == 'disposable-agent-profile-interaction-preview'
    assert discovery['read_only'] is False
    for path, mode in ((args.discovery, 0o600), (Path(discovery['socket']), 0o600),
                       (Path(discovery['socket']).parent, 0o700)):
        assert stat.S_IMODE(path.stat().st_mode) == mode
    fixture = Path(__file__).with_name('rust-agent-interaction-fixture.html').read_bytes()

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header('Content-Type', 'text/html; charset=utf-8')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(fixture)))
            self.end_headers()
            self.wfile.write(fixture)

        def log_message(self, *_args):
            pass

    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    origin = f'http://127.0.0.1:{server.server_port}'
    clients = []
    checks = []
    histories = []
    try:
        first = JOURNEY.Client(discovery, 'Rust interaction acceptance A')
        clients.append(first)
        second = JOURNEY.Client(discovery, 'Rust interaction acceptance B')
        clients.append(second)
        _, caps = first.success('capabilities')
        assert caps['capabilities'] == ['act:page', 'act:tabs(own)', 'read:page', 'read:sidebar'], caps
        assert caps['tool_count'] == 20, caps
        tools = first.call('tools/list', {})['tools']
        expected = (Path(__file__).resolve().parents[2] / 'rust/crab-protocol/tests/fixtures/tool-name-contract.txt').read_text().splitlines()
        assert sorted(t['name'] for t in tools) == sorted(expected)
        assert 'get_dom_outline' in {tool['name'] for tool in tools}
        checks.append('explicit interaction grant; 20 executable tools; unchanged 69 descriptors')
        _, initial = first.success('get_active_context')
        mixed, peer = JOURNEY.verify_mixed_profiles(first, initial)
        for verb, extra in (('get_element_handles', {}), ('click', {'handle': 'eh_missing'}),
                            ('fill', {'handle': 'eh_missing', 'text': 'blocked'})):
            first.refused(verb, {'tab_id': peer, **extra}, 'foreign_item')
        checks.append('foreign personal/private profile authority remains refused')
        _, opened = first.success_after_context_ready('open_tab', {'url': origin + '/fixture'})
        tab = opened['tab_id']
        first.success('wait_for_navigation', {'tab_id': tab})

        def elements(selector=None, maximum=None):
            request = {'tab_id': tab}
            if selector is not None:
                request['selector'] = selector
            if maximum is not None:
                request['max_handles'] = maximum
            envelope, payload = first.success('get_element_handles', request)
            assert envelope['provenance'] == 'pageContent'
            assert payload['tab_id'] == tab
            assert payload['stale_authority'] is False and payload['document_changed'] is False
            assert isinstance(payload['elements'], list) and isinstance(payload['truncated'], bool)
            assert 'PASSWORD_VALUE_MUST_NOT_APPEAR' not in json.dumps(envelope)
            assert 'HIDDEN_TEXT_MUST_NOT_APPEAR' not in json.dumps(envelope)
            return payload

        def handle(selector):
            payload = elements(selector)
            assert len(payload['elements']) == 1, payload
            row = payload['elements'][0]
            assert row['handle'].startswith('eh_'), row
            return row['handle']

        def text_contains(expected_text):
            deadline = time.monotonic() + 5
            while True:
                _, payload = first.success('get_page_text', {'tab_id': tab, 'limit': 8192})
                if expected_text in payload['text']:
                    return
                assert time.monotonic() < deadline, payload
                time.sleep(0.1)

        _, outline = first.success('get_dom_outline', {'tab_id': tab})
        assert outline['title'] == 'Rust agent interaction fixture', outline
        assert outline['url'] == origin + '/fixture', outline
        assert outline['headings'] == [] and outline['links'] == [], outline
        outline_nodes = outline['outline']
        by_id = {node.get('id'): node for node in outline_nodes}
        assert by_id['agent-field']['tag'] == 'input', by_id.get('agent-field')
        assert by_id['agent-click']['tag'] == 'button', by_id.get('agent-click')
        assert outline['node_count'] == len(outline_nodes), outline
        assert isinstance(outline['viewport']['x'], (int, float))
        assert isinstance(outline['viewport']['y'], (int, float))
        _, short_outline = first.success('get_dom_outline', {'tab_id': tab, 'max_nodes': 5})
        assert short_outline['node_count'] <= 5 and short_outline['is_truncated'] is True, short_outline
        assert len(short_outline['outline']) == short_outline['node_count'], short_outline
        first.refused(
            'get_dom_outline', {'tab_id': tab, 'frame_id': 'fr_unsupported'}, 'unavailable'
        )
        checks.append('bounded top-document DOM outline, CSS viewport, and typed frame refusal')

        payload = elements(maximum=1)
        assert len(payload['elements']) == 1 and payload['truncated'] is True
        row = elements('#plain-row')
        assert len(row['elements']) == 1 and row['elements'][0].get('id') == 'plain-row', row
        field = handle('#agent-field')
        for verb, extra in (('get_element_handles', {}), ('click', {'handle': field}),
                            ('fill', {'handle': field, 'text': 'blocked'})):
            second.refused(verb, {'tab_id': tab, **extra}, 'foreign_item')
        first.refused('fill', {'tab_id': tab, 'handle': 'eh_unknown', 'text': 'blocked'}, 'no_such_handle')
        first.refused('get_element_handles', {'tab_id': tab, 'frame_id': 'fr_unsupported'}, 'unavailable')
        first.refused('get_element_handles', {'tab_id': tab, 'max_handles': 0}, 'out_of_range')
        first.refused('fill', {'tab_id': tab, 'handle': field, 'text': '\u00e9' * 16385}, 'out_of_range')
        checks.append('bounded selector reads, row identity, no field-value leakage, cross-session refusals and argument bounds')
        print(json.dumps({'phase': 'interaction-ready', 'holding': args.hold}), flush=True)
        if args.hold:
            time.sleep(args.hold)

        # ASCII-escaped JSON for this valid UTF-8 boundary exceeds the old 64 KiB wire cap.
        largest = '\u00e9' * 16384
        field = handle('#agent-field')
        _, maximum_fill = first.success('fill', {'tab_id': tab, 'handle': field, 'text': largest, 'diff': 'none'})
        assert maximum_fill['characters'] == len(largest)
        _, first_page = first.success('get_page_text', {'tab_id': tab, 'limit': 32768})
        assert first_page['status'] == 'more'
        _, tail = first.success('get_page_text', {'tab_id': tab, 'limit': 8192,
                                               'offset': first_page['next_offset'], 'mutation_gen': first_page['mutation_gen']})
        assert '; trusted: true' in tail['text'], tail
        checks.append('32 KiB UTF-8 fill survives ASCII-escaped JSON transport and native trusted insertion')

        for value in ('Agent caf\u00e9 \u65e5\u672c \U0001f642', ''):
            field = handle('#agent-field')
            envelope, payload = first.success('fill', {'tab_id': tab, 'handle': field, 'text': value, 'diff': 'none'})
            assert payload['tab_id'] == tab and payload['handle'] == field
            assert payload['characters'] == len(value), payload
            assert envelope['provenance'] == 'pageContent'
            assert envelope.get('change') is None, envelope
            text_contains('Input: ' + value + '; trusted: true')
        checks.append('trusted native Unicode replacement and empty-field clearing; diff none has no change payload')

        clicked = handle('#agent-click')
        envelope, payload = first.success('click', {'tab_id': tab, 'handle': clicked})
        assert payload['handle'] == clicked and payload['click_count'] == 1
        assert isinstance(payload['point']['x'], (int, float)) and isinstance(payload['point']['y'], (int, float))
        assert envelope['outcome']['delivered'] is True, envelope
        text_contains('Clicked: 1; trusted: true')
        change = envelope.get('change')
        assert change is not None, envelope
        assert len(change['added']) <= 20 and len(change['removed']) <= 20
        assert all(len(x['name']) <= 120 for x in change['added'] + change['removed'])
        assert len(json.dumps(change, ensure_ascii=False).encode()) <= 4096
        clicked = handle('#agent-click')
        envelope, _ = first.success('click', {'tab_id': tab, 'handle': clicked, 'diff': 'full'})
        text_contains('Clicked: 2; trusted: true')
        assert envelope.get('change') is not None
        checks.append('trusted click, actual DOM feedback and bounded default/full change evidence')

        select = handle('#agent-select')
        envelope, payload = first.success(
            'select_option', {'tab_id': tab, 'handle': select, 'label': 'Second'}
        )
        assert envelope['outcome']['delivered'] is True, envelope
        assert payload['selection']['value'] == 'two', payload
        assert payload['selection']['label'] == 'Second', payload
        assert payload['selection']['verified'] is True, payload
        text_contains('Select: two; label: Second; trusted: false')
        envelope, payload = first.success(
            'select_option',
            {'tab_id': tab, 'selector': '#agent-select', 'value': 'one', 'diff': 'none'},
        )
        assert payload['selection']['value'] == 'one', payload
        assert envelope.get('change') is None, envelope
        text_contains('Select: one; label: First; trusted: false')
        answer = first.tool(
            'select_option', {'tab_id': tab, 'selector': '#agent-select', 'value': 'dup'}
        )
        assert answer.get('isError') is True and answer['structuredContent']['code'] == 'not_actionable', answer
        disabled_select = handle('#disabled-select')
        answer = first.tool(
            'select_option', {'tab_id': tab, 'handle': disabled_select, 'label': 'X'}
        )
        assert answer.get('isError') is True and answer['structuredContent']['code'] == 'not_actionable', answer
        checks.append('programmatic select by handle and selector, trusted change events, duplicate/disabled refusals')

        key_target = handle('#key-target')
        envelope, payload = first.success(
            'press_key',
            {'tab_id': tab, 'handle': key_target, 'key': 'a', 'modifiers': 'shift', 'diff': 'none'},
        )
        assert payload['key'] == 'a' and payload['modifiers'] == 8, payload
        assert envelope['outcome']['delivered'] is True, envelope
        text_contains('Key: A; shift: true; trusted: true')
        key_target = handle('#key-target')
        first.success(
            'press_key', {'tab_id': tab, 'handle': key_target, 'key': 'Space', 'diff': 'none'}
        )
        text_contains('Key: ; shift: false; trusted: true')
        covered = handle('#covered')
        answer = first.tool('press_key', {'tab_id': tab, 'handle': covered, 'key': 'Enter'})
        assert answer.get('isError') is True and answer['structuredContent']['code'] in {
            'not_actionable', 'not_editable'
        }, answer
        checks.append('focus-based trusted key delivery with modifiers and covered-target refusal')

        _, zero_scroll = first.success('scroll', {'tab_id': tab, 'delta_y': 0})
        assert zero_scroll['scroll']['y'] == 0, zero_scroll
        envelope, moved = first.success('scroll', {'tab_id': tab, 'delta_y': 600})
        assert moved['delta']['y'] == 600, moved
        assert moved['scroll']['y'] > 0, moved
        assert envelope['outcome']['delivered'] is True, envelope
        _, back = first.success('scroll', {'tab_id': tab, 'delta_y': -600})
        assert back['scroll']['y'] < moved['scroll']['y'], back
        _, clamped = first.success('scroll', {'tab_id': tab, 'delta_y': 5001})
        assert clamped['delta']['y'] == 5000, clamped
        _, restored = first.success('scroll', {'tab_id': tab, 'delta_y': -5000})
        assert restored['scroll']['y'] == 0, restored
        checks.append('bounded wheel scroll reports post-scroll offsets and clamps deltas to the contract bound')

        offscreen = handle('#offscreen')
        _, brought = first.success(
            'scroll_into_view', {'tab_id': tab, 'handle': offscreen}
        )
        assert brought['handle'] == offscreen, brought
        assert brought['in_viewport'] is True, brought
        assert brought['scroll']['y'] > 0, brought
        assert brought['box']['width'] >= 0 and brought['box']['height'] >= 0, brought
        first.refused(
            'scroll_into_view', {'tab_id': tab, 'handle': 'eh_unknown'}, 'no_such_handle'
        )
        first.success(
            'scroll_into_view', {'tab_id': tab, 'handle': handle('#agent-field')}
        )
        checks.append('scroll_into_view re-derives the handle, reports box/in-viewport/scroll and restores the top')

        # Agent tabs run in a background space; a tab with no displayed surface is
        # refused rather than answered with a black image. Capture itself needs a
        # person watching the agent space, so it is not exercised here.
        first.refused(
            'screenshot', {'tab_id': tab, 'max_pixel_size': 200}, 'not_displayed'
        )
        checks.append('screenshot refuses a tab with no displayed surface instead of returning pixels')

        # Every refusal must precede effects; a reported delivery is never treated as site success.
        for selector, verb, allowed in (
            ('#disabled-field', 'fill', {'not_actionable', 'not_displayed'}),
            ('#readonly-field', 'fill', {'not_editable'}),
            ('#native-picker', 'click', {'not_actionable', 'not_editable', 'unavailable'}),
            ('#covered', 'click', {'not_actionable'}),
            ('#offscreen', 'click', {'outside_viewport'}),
        ):
            target = handle(selector)
            request = {'tab_id': tab, 'handle': target, 'diff': 'none'}
            if verb == 'fill':
                request['text'] = 'REFUSED_INPUT_MUST_NOT_APPEAR'
            answer = first.tool(verb, request)
            assert answer.get('isError') is True and answer['structuredContent']['code'] in allowed, (selector, answer)
        checks.append('disabled, readonly, native-picker, covered and offscreen controls refuse input')

        stale = handle('#agent-field')
        replace = handle('#replace-field')
        first.success('click', {'tab_id': tab, 'handle': replace, 'diff': 'none'})
        answer = first.tool('fill', {'tab_id': tab, 'handle': stale, 'text': 'stale input'})
        assert answer.get('isError') and answer['structuredContent']['code'] in {'no_such_handle', 'document_changed'}, answer
        fresh = handle('#agent-field')
        first.success('fill', {'tab_id': tab, 'handle': fresh, 'text': 'fresh replacement', 'diff': 'none'})
        text_contains('Input: fresh replacement; trusted: true')
        before_navigation = handle('#agent-field')
        first.success('navigate', {'tab_id': tab, 'url': origin + '/new-document'})
        answer = first.tool('fill', {'tab_id': tab, 'handle': before_navigation, 'text': 'stale document'})
        assert answer.get('isError') and answer['structuredContent']['code'] in {'no_such_handle', 'document_changed'}, answer
        checks.append('replaced-node and navigated-document handles refused; fresh handles recover')
        first.success('wait_for_navigation', {'tab_id': tab})
        first.refused('get_element_handles', {'tab_id': tab, 'selector': '['}, 'invalid_selector')
        checks.append('invalid CSS selector is a typed refusal, never an empty page')

        _, final_context = first.success('get_active_context')
        assert final_context['window_id'] == initial['window_id'] and final_context['space_id'] == initial['space_id']
        assert final_context.get('tab', {}).get('id') == initial.get('tab', {}).get('id')
        checks.append('background effects preserve the personal active context')
        for client in clients:
            histories.extend(client.history)
            client.close()
        clients.clear()
        time.sleep(0.5)
        audit_path = args.discovery.parent / 'rust-agent-audit.jsonl'
        audit = audit_path.read_bytes()
        markers = [b'Agent caf', b'fresh replacement', b'REFUSED_INPUT_MUST_NOT_APPEAR', origin.encode()]
        assert all(marker not in audit for marker in markers)
        rows = audit.splitlines(keepends=True)
        entries = [json.loads(line) for line in rows]
        assert all('argumentsDigest' in row and 'arguments' not in row for row in entries)
        summary = [{'method': h['request']['method'], 'tool': h['request'].get('params', {}).get('name'),
                    'is_error': h['response']['result'].get('isError', False),
                    'code': h['response']['result'].get('structuredContent', {}).get('code')}
                   for h in histories]
        result = {'result': 'pass', 'scope': 'disposable actual CEF connection-owned element inspection and trusted input',
                  'discovery': discovery, 'checks': checks, 'requests': summary, 'mixed_profiles': mixed,
                  'all_clients_disconnected': True, 'audit_entries': len(rows), 'audit_sha256': hashlib.sha256(audit).hexdigest(),
                  'limits': ['Top document only; no hosted integration or iframe qualification',
                             'Native personal typing/focus and process cleanup need separate CUA/lifecycle captures']}
        args.output.write_text(json.dumps(result, indent=2) + '\n')
        print(json.dumps({'phase': 'passed', 'requests': len(summary), 'checks': len(checks)}), flush=True)
    finally:
        for client in clients:
            client.close()
        server.shutdown()
        server.server_close()


if __name__ == '__main__':
    main()
