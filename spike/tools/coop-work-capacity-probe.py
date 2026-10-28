#!/usr/bin/env python3
"""Verify bounded work pagination through the bundled stdio client in a disposable app.

No existing profile, external site, model, or global configuration is used. Evidence remains
in a fresh /private/tmp directory; the runner stops only its own app and client processes.
"""

import argparse
import json
import os
from pathlib import Path
import runpy
import selectors
import subprocess
import sys
import tempfile
import time


class Proxy:
    def __init__(self, executable, environment, log):
        self.process = subprocess.Popen([str(executable)], env=environment, stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=log, text=True, bufsize=1)
        self.sequence = 0
        self.maximum_response_bytes = 0
        self.rpc('initialize', {'protocolVersion':'2024-11-05', 'capabilities':{},
            'clientInfo':{'name':'coop-work-capacity-probe','version':'1'}})
        self.process.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
        self.process.stdin.flush()

    def rpc(self, method, params):
        self.sequence += 1
        self.process.stdin.write(json.dumps({'jsonrpc':'2.0','id':self.sequence,
            'method':method,'params':params}) + '\n')
        self.process.stdin.flush()
        while True:
            with selectors.DefaultSelector() as poller:
                poller.register(self.process.stdout, selectors.EVENT_READ)
                if not poller.select(30):
                    raise RuntimeError('Bundled client did not answer within 30 seconds')
            line = self.process.stdout.readline()
            if not line:
                raise RuntimeError('Bundled client disconnected before delivering its response')
            self.maximum_response_bytes = max(self.maximum_response_bytes, len(line.encode('utf-8')))
            response = json.loads(line)
            if response.get('id') == self.sequence:
                return response

    def call(self, name, **arguments):
        response = self.rpc('tools/call', {'name':name,'arguments':arguments})
        result = response.get('result', {})
        if response.get('error') or result.get('isError'):
            raise RuntimeError(f'{name} was refused')
        envelope = json.loads(''.join(block.get('text','') for block in result.get('content', [])))
        payload = envelope.get('data', {})
        return json.loads(payload) if isinstance(payload, str) else payload


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, default=Path(__file__).resolve().parents[2] / 'dist/CrabScape.app')
    parser.add_argument('--native-input', action='store_true', help='Also run the real-renderer input regressions before the capacity check')
    args = parser.parse_args()
    executable = args.app.resolve() / 'Contents/MacOS'
    helpers = runpy.run_path(str(Path(__file__).with_name('coop-handoff-probe.py')))
    stop = helpers['stop_owned_process']
    support = Path(tempfile.mkdtemp(prefix='crab-work-capacity-', dir='/private/tmp'))
    print('Evidence directory:', support, flush=True)
    (support / 'settings.json').write_text(json.dumps({'settings': {
        'persistAgentSessions':True, 'remoteDebuggingEnabled':False, 'agentHTTPEnabled':False,
        'restoreSessionOnLaunch':False, 'homepage':'about:blank', 'newTabURL':'about:blank'}}))
    environment = os.environ.copy()
    environment.update(CRAB_SUPPORT_DIR=str(support), CRAB_CDP='off', CRAB_AGENT_HTTP='off',
        CRAB_CDP_PORT='0', CRAB_HTTP_PORT='0')
    environment.pop('CRAB_COOP_SMOKE_URL', None)
    environment.pop('CRAB_COOP_REAL_AGENT', None)
    app = first = second = None
    try:
        with (support / 'app.log').open('wb') as app_log, (support / 'client.log').open('wb') as client_log:
            app = subprocess.Popen([str(executable / 'CrabApp')], env=environment,
                stdout=app_log, stderr=subprocess.STDOUT, start_new_session=True)
            deadline = time.monotonic() + 25
            while not (support / 'agent-surface.json').exists():
                if app.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError('Disposable app did not become ready')
                time.sleep(.05)
            if args.native_input:
                with (support / 'native-input.log').open('wb') as native_log:
                    native = subprocess.run([sys.executable, str(Path(__file__).with_name('coop-engine-probe.py')),
                        '--support-dir', str(support)], stdout=native_log, stderr=subprocess.STDOUT,
                        timeout=120)
                if native.returncode:
                    raise RuntimeError('Native input regressions failed; see native-input.log')
                print('PASS real-renderer native input regressions', flush=True)
            first = Proxy(executable / 'crab-mcp', environment, client_log)
            submitted = set()
            for index in range(150):
                # Exercise both ordinary payloads and the nested JSON escape expansion.
                summary = 'x' * 32768 if index < 147 else '\0' * 32768
                work = first.call('submit_work', title=f'Fixture result {index}', summary=summary)
                submitted.add(work['id'])
            print('PASS 150 valid maximum-size work submissions', flush=True)
            page = first.call('list_work', limit='50')
            cursor = page.get('next_cursor')
            if not cursor:
                raise RuntimeError('Large work list was not paginated')
            original_cursor = cursor
            newer = first.call('submit_work', title='New work after snapshot', summary='Fresh listing only')
            received = []
            pages = 0
            while True:
                pages += 1
                received += [item['id'] for item in page['items']]
                cursor = page.get('next_cursor')
                if page['has_more'] != bool(cursor):
                    raise RuntimeError('Pagination metadata disagreed')
                if not cursor:
                    break
                if pages > 160:
                    raise RuntimeError('Cursor did not make progress')
                page = first.call('list_work', limit='50', cursor=cursor)
            if set(received) != submitted or len(received) != len(submitted) or newer['id'] in received:
                raise RuntimeError('Snapshot pagination lost, duplicated or added work')
            fresh = first.call('list_work', limit='50')
            fresh_ids = [item['id'] for item in fresh['items']]
            while fresh.get('next_cursor'):
                fresh = first.call('list_work', limit='50', cursor=fresh['next_cursor'])
                fresh_ids += [item['id'] for item in fresh['items']]
            if set(fresh_ids) != submitted | {newer['id']}:
                raise RuntimeError('Fresh listing did not include the new submission')
            if first.maximum_response_bytes > 1024 * 1024 or first.process.poll() is not None:
                raise RuntimeError('Response exceeded its wire budget or the client disconnected')
            # Tier 1 deliberately permits one connected client. Reconnect explicitly to verify
            # the old signed cursor and stored claims do not transfer to the replacement session.
            stop(first.process)
            time.sleep(.2)
            second = Proxy(executable / 'crab-mcp', environment, client_log)
            refused = second.rpc('tools/call', {'name':'list_work','arguments':{'cursor':original_cursor}})
            if not (refused.get('error') or refused.get('result', {}).get('isError')):
                raise RuntimeError('Replacement session accepted the work cursor')
            if second.call('list_work')['items']:
                raise RuntimeError('Replacement session saw private session work')
            print('PASS cursor and work are session scoped after explicit reconnect', flush=True)
            result = {'passed':True,'snapshot_items':len(received),'fresh_items':len(fresh_ids),
                'pages':pages,'maximum_response_bytes':first.maximum_response_bytes}
            (support / 'work-capacity.json').write_text(json.dumps(result, indent=2))
            print('PASS complete bounded snapshot and fresh listing; client remains connected', flush=True)
            print(json.dumps(result), flush=True)
        return 0
    finally:
        for client in (second, first):
            if client is not None:
                stop(client.process)
        stop(app)


if __name__ == '__main__':
    raise SystemExit(main())
