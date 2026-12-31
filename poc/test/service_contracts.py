#!/usr/bin/env python3
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 428f76de-f1df-49e3-8c60-f8ba79aaf13a
"""Native service contracts. First, build the Rust binaries. If necessary, set AMISAD_BIN_DIR."""
import contextlib
import http.client
import http.server
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import tempfile
import threading
import time
import unittest

BIN = Path(os.environ.get('AMISAD_BIN_DIR', Path(__file__).resolve().parents[1] / 'target/debug'))
CATALOG = Path(__file__).resolve().parents[1] / 'components/lib/amisad-common/locales/en-US.json'
OFFER = dict(offer_id='o1', tenant='tenant-b', title='Dress', category='dress', region='eu', price_cents=100)
INSTRUCTION = dict(match_id='m1', value_cents=100, splits=dict(seller_cents=80, network_cents=10, platform_cents=10, ads_cents=0))
# The ledger write token for services that start with one, and the header that contains
# it.
WRITE_TOKEN = 'contract-write-token'
BEARER = {'Authorization': f'Bearer {WRITE_TOKEN}'}
# identity-mock tokens for the contract actors. The support case writes of
# platform-svc take the token of Sam (the support agent) in the body.
ACTORS = {'sam-token': 'sam', 'maya-token': 'maya'}
SAM = {'token': 'sam-token'}


def identity(path, body):
    """A peer handler that answers as /v1/verify of identity-mock for ACTORS."""
    if path == '/v1/verify' and body.get('token') in ACTORS:
        return 200, {'actor': ACTORS[body['token']], 'class': 'person'}
    return 404, {'error': 'unknown token'}


def exchange(url, path, body=None, headers=None, timeout=3):
    """call() that also returns the response headers."""
    conn = http.client.HTTPConnection(url.removeprefix('http://'), timeout=timeout)
    try:
        conn.request('GET' if body is None else 'POST', path, None if body is None else json.dumps(body), headers or {})
        response = conn.getresponse()
        return response.status, json.loads(response.read()), response.headers
    finally:
        conn.close()


def call(url, path, body=None, headers=None):
    return exchange(url, path, body, headers)[:2]


@contextlib.contextmanager
def peer(handler, seen=None):
    """A stub service. If the caller gives `seen`, it collects (path, headers) of each
    request. A handler result in bytes goes out unchanged, all other results as JSON."""
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if seen is not None:
                seen.append((self.path, self.headers))
            status, result = handler(self.path, None)
            self.reply(status, result)

        def do_POST(self):
            if seen is not None:
                seen.append((self.path, self.headers))
            body = json.loads(self.rfile.read(int(self.headers.get('Content-Length', '0'))) or b'{}')
            status, result = handler(self.path, body)
            self.reply(status, result)

        def reply(self, status, result):
            data = result if isinstance(result, bytes) else json.dumps(result).encode()
            self.send_response(status)
            self.send_header('Content-Length', str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def log_message(self, *args):
            pass

    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f'http://127.0.0.1:{server.server_port}'
    finally:
        server.shutdown()
        server.server_close()
        thread.join()


@contextlib.contextmanager
def service(name, log=None, **env):
    """A built service. If the caller gives `log`, that open binary file collects its output."""
    with socket.socket() as port_socket:
        port_socket.bind(('127.0.0.1', 0))
        port = port_socket.getsockname()[1]
    url = f'http://127.0.0.1:{port}'
    with contextlib.nullcontext(log) if log else tempfile.TemporaryFile() as log:
        process = subprocess.Popen([str(BIN / name)], stdout=log, stderr=log,
                                   env={**os.environ, 'PORT': str(port), 'DATABASE_URL': '', **env})
        try:
            for _ in range(100):
                if process.poll() is not None:
                    log.seek(0)
                    raise RuntimeError(log.read().decode())
                try:
                    if call(url, '/health')[0] == 200:
                        break
                except (OSError, http.client.HTTPException):
                    time.sleep(.02)
            else:
                raise TimeoutError(name)
            yield url
        finally:
            process.terminate()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


class Contracts(unittest.TestCase):
    def test_buyer_help_distinguishes_consent_actions(self):
        usage = subprocess.run([BIN / 'buyer-client'], capture_output=True, text=True, timeout=5)
        self.assertNotEqual(usage.returncode, 0)
        self.assertIn('Pause revokes participation only.', usage.stderr)
        self.assertIn('Resume grants both participation and contribution.', usage.stderr)
        self.assertIn('Withdraw revokes contribution.', usage.stderr)

    def test_buyer_help_lists_each_command_with_its_arguments(self):
        source = Path(__file__).resolve().parents[1] / 'components/apps/buyer-client/src/main.rs'
        commands = re.findall(r'^        Some\("([a-z-]+)"\) =>', source.read_text(encoding='utf-8'), re.MULTILINE)
        prefix = 'usage: buyer-client '
        general = subprocess.run([BIN / 'buyer-client'], capture_output=True, text=True, timeout=5).stderr
        listed = general.split(prefix, 1)[1].splitlines()[0].split(' | ')
        with self.subTest('commands'):
            self.assertEqual(sorted(entry.split()[0] for entry in listed), sorted(commands))
        # If its arguments are missing, each of these commands shows its usage and sends no request.
        for command in ['wait', 'book', 'notifications', 'open', 'grant-mandate', 'revoke-mandate',
                        'workspace', 'delegate-need', 'approve', 'disclose']:
            with self.subTest(command=command):
                one = subprocess.run([BIN / 'buyer-client', command], capture_output=True, text=True, timeout=5)
                self.assertNotEqual(one.returncode, 0)
                self.assertIn(one.stderr.split(prefix, 1)[-1].strip(), listed)

    def test_http_bounds_and_service_survival(self):
        with service('connect-svc') as url:
            for wire in [
                b'POST /v1/partners HTTP/1.1\r\nContent-Length: 18446744073709551615\r\n\r\n',
                b'POST /v1/partners HTTP/1.1\r\nContent-Length: 2\r\nContent-Length: 3\r\n\r\n{}x',
                b'POST /v1/partners HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n',
                b'GET /health HTTP/1.1\r\nX-Fill: ' + b'a' * 33000 + b'\r\n\r\n',
            ]:
                with self.subTest(wire=wire[:90]), socket.create_connection(('127.0.0.1', int(url.rsplit(':', 1)[1])), timeout=3) as sock:
                    sock.sendall(wire)
                    response = sock.recv(1024)
                    self.assertTrue(response.startswith(b'HTTP/1.1 4'), response)
                    self.assertEqual(call(url, '/health')[0], 200)

    def test_tenant_scope_and_offer_ownership(self):
        with peer(lambda *_: (200, {})) as sink, service('seller-svc', COORDINATOR_URL=sink, CONNECT_URL=sink) as seller, service('connect-svc', SELLER_URL=seller) as connect:
            self.assertEqual(call(seller, '/v1/offers', OFFER)[0], 201)
            partner = call(connect, '/v1/partners', {'name': 'ERP'})[1]['partner_id']
            call(connect, '/v1/partners/certify', {'partner_id': partner})
            credential = call(connect, '/v1/grants', dict(partner_id=partner, tenant='tenant-a', scopes=['catalog', 'inventory']))[1]['credential']
            for offer in [OFFER, {**OFFER, 'tenant': 'tenant-a'}]:
                with self.subTest(offer=offer):
                    self.assertIn(call(connect, '/v1/sync/catalog', dict(credential=credential, offers=[offer]))[0], (403, 409))
            self.assertIn(call(connect, '/v1/sync/inventory', dict(credential=credential, offer_id='o1', stock=0))[0], (403, 409))
            visible = call(seller, '/v1/offers/region/eu')[1]['offers']
            self.assertEqual(visible, [OFFER])
            own = {**OFFER, 'offer_id': 'own', 'tenant': 'tenant-a'}
            self.assertEqual(call(connect, '/v1/sync/catalog', dict(credential=credential, offers=[own]))[0], 200)
            self.assertEqual(call(connect, '/v1/sync/inventory', dict(credential=credential, offer_id='own', stock=0))[0], 200)

    def test_inventory_versions_reject_stale_and_conflicting_replays(self):
        with peer(lambda *_: (200, {})) as sink, service('seller-svc', COORDINATOR_URL=sink, CONNECT_URL=sink) as seller:
            self.assertEqual(call(seller, '/v1/offers', OFFER)[0], 201)
            base = dict(tenant=OFFER['tenant'], offer_id=OFFER['offer_id'])
            for stock, stamp, expected in [(0, 20, 200), (5, 10, 409), (5, 20, 409), (0, 20, 200)]:
                self.assertEqual(call(seller, '/v1/offers/inventory', dict(base, stock=stock, delta_ts=stamp))[0], expected)
            self.assertEqual(call(seller, '/v1/offers/region/eu')[1]['offers'], [])
            self.assertEqual(call(seller, '/v1/offers/inventory', dict(base, stock=5, delta_ts=30))[0], 200)
            self.assertEqual(call(seller, '/v1/offers/region/eu')[1]['offers'], [OFFER])

    def test_connector_inventory_preserves_version(self):
        with peer(lambda *_: (200, {})) as sink, service('seller-svc', COORDINATOR_URL=sink, CONNECT_URL=sink) as seller, service('connect-svc', SELLER_URL=seller) as connect:
            self.assertEqual(call(seller, '/v1/offers', OFFER)[0], 201)
            partner = call(connect, '/v1/partners', {'name': 'ERP'})[1]['partner_id']
            call(connect, '/v1/partners/certify', {'partner_id': partner})
            credential = call(connect, '/v1/grants', dict(partner_id=partner, tenant=OFFER['tenant'], scopes=['inventory']))[1]['credential']
            base = dict(credential=credential, offer_id=OFFER['offer_id'])
            self.assertEqual(call(connect, '/v1/sync/inventory', dict(base, stock=0, delta_ts=20))[0], 200)
            self.assertEqual(call(connect, '/v1/sync/inventory', dict(base, stock=5, delta_ts=10))[0], 409)
            self.assertEqual(call(connect, '/v1/sync/inventory', dict(base, stock=0, delta_ts=20))[0], 200)
            self.assertEqual(call(seller, '/v1/offers/region/eu')[1]['offers'], [])

    def test_settlement_failure_is_retryable(self):
        answer = [503]
        with peer(lambda *_: (answer[0], {})) as ledger, service('seller-svc', LEDGER_URL=ledger, COORDINATOR_URL=ledger, CONNECT_URL=ledger) as seller:
            call(seller, '/v1/offers', OFFER)
            call(seller, '/v1/orders', dict(match_id='m1', offer_id='o1', tenant='tenant-b'))
            self.assertEqual(call(seller, '/v1/orders/advance', dict(match_id='m1', state='provisioning'))[0], 200)
            self.assertEqual(call(seller, '/v1/orders/advance', dict(match_id='m1', state='fulfilled'))[0], 503)
            self.assertEqual(call(seller, '/v1/orders/match/m1')[1]['state'], 'provisioning')
            answer[0] = 201
            self.assertEqual(call(seller, '/v1/orders/advance', dict(match_id='m1', state='fulfilled'))[1]['state'], 'settled')

    def test_only_a_confirmation_from_the_ledger_settles_an_order(self):
        # The ledger gives 200 if a previous attempt confirmed the settlement. It does not give 409 to a confirmation.
        answer = [409]
        with peer(lambda *_: (answer[0], {'error': 'already confirmed'})) as ledger, service('seller-svc', LEDGER_URL=ledger, COORDINATOR_URL=ledger, CONNECT_URL=ledger) as seller:
            call(seller, '/v1/offers', OFFER)
            call(seller, '/v1/orders', dict(match_id='m1', offer_id='o1', tenant='tenant-b'))
            self.assertEqual(call(seller, '/v1/orders/advance', dict(match_id='m1', state='provisioning'))[0], 200)
            status, body = call(seller, '/v1/orders/advance', dict(match_id='m1', state='fulfilled'))
            self.assertEqual((status, body.get('code')), (503, 'settlement_unavailable'))
            self.assertEqual(call(seller, '/v1/orders/match/m1')[1]['state'], 'provisioning')
            answer[0] = 200
            self.assertEqual(call(seller, '/v1/orders/advance', dict(match_id='m1', state='fulfilled'))[1]['state'], 'settled')

    def test_refund_replay_preserves_chain(self):
        with service('ledger-svc') as ledger:
            call(ledger, '/v1/settlements/instructions', INSTRUCTION)
            call(ledger, '/v1/settlements/confirm', {'match_id': 'm1'})
            payload = dict(match_id='m1', case_id='c1')
            first = call(ledger, '/v1/settlements/adjust', payload)
            before = call(ledger, '/v1/settlements')[1]
            again = call(ledger, '/v1/settlements/adjust', payload)
            self.assertEqual(again[1], first[1])
            self.assertEqual(call(ledger, '/v1/settlements')[1], before)
            self.assertEqual(call(ledger, '/v1/settlements/adjust', dict(match_id='m1', case_id='c2'))[0], 409)
            self.assertEqual(call(ledger, '/v1/settlements')[1], before)

    def test_booking_writes_are_idempotent_and_conflicts_rejected(self):
        with peer(lambda *_: (200, {})) as sink, service('seller-svc', COORDINATOR_URL=sink, CONNECT_URL=sink) as seller, service('ledger-svc') as ledger:
            call(seller, '/v1/offers', OFFER)
            for attempt, expected in enumerate([201, 200]):
                self.assertEqual(call(ledger, '/v1/settlements/instructions', INSTRUCTION)[0], expected)
                self.assertEqual(call(seller, '/v1/orders', dict(match_id='m1', offer_id='o1', tenant='tenant-b'))[0], expected)
            self.assertEqual(call(seller, '/v1/orders', dict(match_id='m1', offer_id='o1', tenant='tenant-a'))[0], 409)
            changed = {**INSTRUCTION, 'splits': dict(seller_cents=70, network_cents=20, platform_cents=10, ads_cents=0)}
            self.assertEqual(call(ledger, '/v1/settlements/instructions', changed)[0], 409)

    def test_audit_rejects_missing_and_malformed_chain_evidence(self):
        dump = [{}]
        with peer(lambda *_: (200, dump[0])) as ledger, service('audit-svc', LEDGER_URL=ledger) as audit:
            for malformed in [{}, [], {'entries': None}, {'entries': []}, {'entries': [], 'head': 'f' * 64}, {'entries': [{}], 'head': '0' * 64}]:
                with self.subTest(dump=malformed):
                    dump[0] = malformed
                    self.assertEqual(call(audit, '/v1/certify', {})[0], 502)
            dump[0] = {'entries': [], 'head': '0' * 64, 'instructions': []}
            self.assertTrue(call(audit, '/v1/certify', {})[1]['certified'])

    def test_booking_recovers_from_seller_failure_and_response_loss(self):
        for lose_response in [False, True]:
            with self.subTest(lose_response=lose_response), peer(lambda *_: (200, {})) as sink, service('seller-svc', COORDINATOR_URL=sink, CONNECT_URL=sink) as seller, service('ledger-svc') as ledger:
                call(seller, '/v1/offers', OFFER)
                failed = [False]
                dispatched = [0]
                def upstream(path, body):
                    if path == '/v1/verify':
                        return 200, dict(actor='buyer', **{'class': 'person'})
                    if path == '/v1/placements':
                        return 200, dict(endpoint=stub)
                    if path == '/v1/environments':
                        dispatched[0] += 1
                        return 201, dict(environment_id=f'e{dispatched[0]}', need_context='dress', shortlist=[OFFER])
                    if path.startswith('/v1/campaigns/'):
                        return 200, dict(campaigns=[])
                    if path == '/v1/orders' and not failed[0]:
                        failed[0] = True
                        if lose_response:
                            self.assertEqual(call(seller, path, body)[0], 201)
                        return 503, {}
                    return call(seller, path, body)
                with peer(upstream) as stub, service('fabric-coordinator', IDENTITY_URL=stub, RESOURCE_URL=stub, ADS_URL=stub, SELLER_URL=stub, LEDGER_URL=ledger) as coordinator:
                    status, need = call(coordinator, '/v1/needs', dict(token='token', jurisdiction='eu', envelope='sealed'))
                    self.assertEqual(status, 201, need)
                    booking = dict(handle=need['handle'], offer_id='o1')
                    self.assertEqual(call(coordinator, '/v1/bookings', booking)[0], 502)
                    status, result = call(coordinator, '/v1/bookings', booking)
                    self.assertEqual(status, 201, result)
                    self.assertEqual(call(coordinator, '/v1/bookings', booking), (200, result))
                    self.assertEqual(len(call(coordinator, '/v1/notifications/' + need['handle'])[1]['notifications']), 2)
                    self.assertEqual(call(seller, '/v1/orders')[1]['count'], 1)
                    self.assertEqual(call(ledger, '/v1/settlements/match/' + result['match_id'])[1]['value_cents'], 100)
                    uses = [e['payload'] for e in call(ledger, '/v1/consents')[1]['entries'] if e['payload']['action'] == 'use']
                    self.assertTrue(uses and all(u['grant_type'] == 'participation' and u['match_id'] == result['match_id'] for u in uses), uses)
                    with service('audit-svc', LEDGER_URL=ledger) as audit:
                        self.assertTrue(call(audit, '/v1/certify', {})[1]['consent']['ok'])
                    # A shortlist issued before a revoke cannot be booked after it.
                    status, later = call(coordinator, '/v1/needs', dict(token='token', jurisdiction='eu', envelope='sealed-later'))
                    self.assertEqual(status, 201, later)
                    call(coordinator, '/v1/consents', dict(token='token', grant_type='participation', action='revoke'))
                    status, refused = call(coordinator, '/v1/bookings', dict(handle=later['handle'], offer_id='o1'))
                    self.assertEqual((status, refused.get('reason')), (403, 'participation revoked'), refused)
                    after = [e['payload'] for e in call(ledger, '/v1/consents')[1]['entries'] if e['payload']['action'] == 'use']
                    self.assertEqual(after, uses)
                    self.assertEqual(call(seller, '/v1/orders')[1]['count'], 1)

    def test_http_exact_body_boundary_truncation_and_language(self):
        with service('connect-svc') as url:
            host, port = url.removeprefix('http://').split(':')
            conn = http.client.HTTPConnection(host, port, timeout=3)
            payload = b'{"name":"ERP"}'
            conn.request('POST', '/v1/partners', payload + b' ' * (1024 * 1024 - len(payload)))
            response = conn.getresponse()
            self.assertEqual(response.status, 201)
            response.read()
            conn.close()
            with socket.create_connection((host, int(port)), timeout=3) as sock:
                sock.sendall(b'POST /v1/partners HTTP/1.1\r\nContent-Length: 5\r\n\r\n{}')
                sock.shutdown(socket.SHUT_WR)
                self.assertTrue(sock.recv(1024).startswith(b'HTTP/1.1 400'))
            for locale in ['en-US', 'pt-BR', 'zh-CN', 'he-IL']:
                conn = http.client.HTTPConnection(host, port, timeout=3)
                # The declared limit is rejected before reading a body. A late
                # body can race that response and reset the socket on Windows.
                conn.request('POST', '/v1/partners', headers={'Accept-Language': locale, 'Content-Length': str(1024 * 1024 + 1)})
                response = conn.getresponse()
                body = json.loads(response.read())
                self.assertEqual(response.status, 413)
                self.assertEqual(body['code'], 'request_too_large')
                catalog = json.loads((Path(__file__).resolve().parents[1] / 'components/lib/amisad-common/locales' / (locale + '.json')).read_text(encoding='utf-8'))
                self.assertEqual(body['error'], catalog['messages']['request_too_large']['text'])
                conn.close()

    def test_http_total_deadline_survives_slow_body(self):
        with service('connect-svc') as url:
            with socket.create_connection(('127.0.0.1', int(url.rsplit(':', 1)[1])), timeout=25) as sock:
                sock.sendall(b'POST /v1/partners HTTP/1.1\r\nContent-Length: 50\r\n\r\n{')
                def drip():
                    for _ in range(22):
                        time.sleep(1)
                        try:
                            sock.sendall(b' ')
                        except OSError:
                            return
                writer = threading.Thread(target=drip, daemon=True)
                writer.start()
                started = time.monotonic()
                response = sock.recv(1024)
                self.assertTrue(response.startswith(b'HTTP/1.1 408'), response)
                self.assertLess(time.monotonic() - started, 23)
            writer.join(timeout=2)
            self.assertEqual(call(url, '/health')[0], 200)

    def test_four_and_five_way_splits_keep_recipient_names_and_hash_continuity(self):
        import hashlib
        with service('ledger-svc') as ledger:
            previous = '0' * 64
            count = 0
            for match_id, parties in [('m1', dict(seller=80, network=10, platform=10, ads=0)),
                                      ('m2', dict(seller=75, network=10, platform=10, agency=3, creator=2))]:
                instruction = dict(match_id=match_id, value_cents=100,
                                   splits={p + '_cents': n for p, n in parties.items()})
                self.assertEqual(call(ledger, '/v1/settlements/instructions', instruction)[0], 201)
                self.assertEqual(call(ledger, '/v1/settlements/confirm', dict(match_id=match_id))[0], 201)
                chain = call(ledger, '/v1/settlements')[1]
                entries = chain['entries'][count:]
                self.assertEqual(len(entries), len(parties))
                self.assertEqual({e['payload']['party']: e['payload']['amount_cents'] for e in entries}, parties)
                for entry in entries:
                    self.assertEqual(entry['prev'], previous)
                    payload = json.dumps(entry['payload'], separators=(',', ':'))
                    previous = hashlib.sha256((previous + payload).encode()).hexdigest()
                    self.assertEqual(entry['hash'], previous)
                self.assertEqual(chain['head'], previous)
                count += len(parties)
            self.assertTrue(call(ledger, '/v1/verify')[1]['settlement_ok'])

    def test_audit_validates_lifecycle_order_and_settlement_amounts(self):
        import hashlib
        def chain(payloads):
            previous = '0' * 64
            entries = []
            for payload in payloads:
                digest = hashlib.sha256((previous + json.dumps(payload, separators=(',', ':'))).encode()).hexdigest()
                entries.append(dict(payload=payload, prev=previous, hash=digest))
                previous = digest
            return dict(entries=entries, head=previous)
        parties = dict(seller=80, network=10, platform=10, ads=0)
        instructions = dict(instructions=[dict(match_id='m1', value_cents=100, confirmed=True,
            splits=[dict(party=p, amount_cents=n) for p, n in parties.items()])])
        events = [dict(environment_id='e1', lifecycle=e, jurisdiction='eu', region='eu')
            for e in ['created', 'attested', 'executed', 'destroyed']]
        splits = [dict(match_id='m1', party=p, amount_cents=n) for p, n in parties.items()]
        refund = [dict(match_id='m1', party=p, amount_cents=-n, entry_type='adjustment', case_id='c1') for p, n in parties.items()]
        use = dict(subject='s1', grant_type='participation', action='use', match_id='m1', ts=2)
        evidence = {'/v1/attestations': chain(events), '/v1/settlements': chain(splits),
                    '/v1/consents': chain([use]), '/v1/settlements/instructions': instructions}
        with peer(lambda path, _: (200, evidence[path])) as ledger, service('audit-svc', LEDGER_URL=ledger) as audit:
            for broken in [list(reversed(events)), events + [events[-1]], events[:2] + [events[0]] + events[2:]]:
                evidence['/v1/attestations'] = chain(broken)
                self.assertFalse(call(audit, '/v1/certify', {})[1]['certified'])
            evidence['/v1/attestations'] = chain(events)
            for broken in [splits + refund + refund, [{**splits[0], 'amount_cents': 81}] + splits[1:], splits[:-1]]:
                evidence['/v1/settlements'] = chain(broken)
                self.assertFalse(call(audit, '/v1/certify', {})[1]['certified'])
            for valid in [splits, splits + refund]:
                evidence['/v1/settlements'] = chain(valid)
                self.assertTrue(call(audit, '/v1/certify', {})[1]['certified'])
            revoke = dict(subject='s1', grant_type='participation', action='revoke', ts=1)
            for broken in [[], [revoke, use], [{**use, 'match_id': 'm2'}]]:
                evidence['/v1/consents'] = chain(broken)
                result = call(audit, '/v1/certify', {})[1]
                self.assertFalse(result['consent']['ok'], broken)
                self.assertFalse(result['certified'], broken)

    def test_offer_published_event_survives_two_failed_deliveries(self):
        # The coordinator matches only on this event. Without it, a fitting
        # open need gets no match.
        posts = []
        def coordinator(path, body):
            posts.append((path, body))
            return (503, {}) if len(posts) <= 2 else (200, {'rematched': 0})
        with peer(coordinator) as fabric, peer(lambda *_: (200, {})) as sink, service('seller-svc', COORDINATOR_URL=fabric, CONNECT_URL=sink) as seller:
            self.assertEqual(call(seller, '/v1/offers', OFFER)[0], 201)
            deadline = time.monotonic() + 10
            while len(posts) < 3 and time.monotonic() < deadline:
                time.sleep(.05)
            self.assertEqual(posts, [('/v1/offers/published', OFFER)] * 3)

    def test_a_refused_offer_event_is_not_resent(self):
        posts = []
        def coordinator(path, body):
            posts.append(path)
            return 400, {'error': 'refused'}
        with peer(coordinator) as fabric, peer(lambda *_: (200, {})) as sink, service('seller-svc', COORDINATOR_URL=fabric, CONNECT_URL=sink) as seller:
            self.assertEqual(call(seller, '/v1/offers', OFFER)[0], 201)
            time.sleep(4)
            self.assertEqual(posts, ['/v1/offers/published'])

    MANDATE = dict(token='maya', delegate='pat', category='housewares', per_item_cents=14000)
    DELEGATED_NEED = dict(token='pat', principal='maya', category='housewares', jurisdiction='eu', envelope='sealed')

    def test_delegated_approval_survives_commit_failure_and_replay(self):
        # The hold stays until its commit is successful. A retry records a new
        # mandate use and continues the writes, and identical replays
        # answer 200. After a committed approval, there is no hold to approve.
        vase = {**OFFER, 'offer_id': 'vase', 'category': 'housewares', 'price_cents': 18000}
        entry = dict(offer_id='vase', tenant='tenant-b', category='housewares', price_cents=18000)
        for lose_response in [False, True]:
            with self.subTest(lose_response=lose_response):
                self.approve_after_a_failed_order(vase, entry, lose_response)

    def approve_after_a_failed_order(self, vase, entry, lose_response):
        # The ledger accepts appends only with the ledger write token. Thus the
        # commit shows that the delegated writes of the coordinator contain it.
        with peer(lambda *_: (200, {})) as sink, service('seller-svc', COORDINATOR_URL=sink, CONNECT_URL=sink) as seller, service('ledger-svc', LEDGER_WRITE_TOKEN=WRITE_TOKEN) as ledger:
            self.assertEqual(call(seller, '/v1/offers', vase)[0], 201)
            failed = [False]
            def upstream(path, body):
                if path == '/v1/verify':
                    return 200, {'actor': body['token'], 'class': 'person'}
                if path == '/v1/placements':
                    return 200, dict(endpoint=stub)
                if path.startswith('/v1/campaigns/'):
                    return 200, dict(campaigns=[])
                if path == '/v1/environments':
                    return 201, dict(environment_id='e-vase', need_context='vase', shortlist=[entry])
                if path == '/v1/orders' and not failed[0]:
                    failed[0] = True
                    if lose_response:
                        self.assertEqual(call(seller, path, body)[0], 201)
                    return 503, {}
                return call(seller, path, body)
            with peer(upstream) as stub, service('fabric-coordinator', IDENTITY_URL=stub, RESOURCE_URL=stub, ADS_URL=stub, SELLER_URL=stub, LEDGER_URL=ledger, LEDGER_WRITE_TOKEN=WRITE_TOKEN) as coordinator:
                self.assertEqual(call(coordinator, '/v1/mandates', self.MANDATE)[0], 201)
                status, held = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
                self.assertEqual((status, held.get('status')), (201, 'held-for-approval'), held)
                approval = dict(token='maya', handle=held['handle'])
                status, failure = call(coordinator, '/v1/mandates/approve', approval)
                self.assertEqual(status, 502, failure)
                status, committed = call(coordinator, '/v1/mandates/approve', approval)
                self.assertEqual((status, committed.get('via')), (201, 'approval'), committed)
                status, replay = call(coordinator, '/v1/mandates/approve', approval)
                self.assertEqual((status, replay.get('code')), (404, 'held_match_not_found'), replay)
                self.assertEqual(failure.get('code'), 'upstream_failed', failure)
                self.assertEqual(call(seller, '/v1/orders')[1]['count'], 1)
                instructions = call(ledger, '/v1/settlements/instructions')[1]['instructions']
                self.assertEqual([(i['match_id'], i['value_cents']) for i in instructions], [(committed['match_id'], 18000)])
                uses = [e['payload'] for e in call(ledger, '/v1/consents')[1]['entries'] if e['payload']['action'] == 'use']
                self.assertEqual([(u['grant_type'], u['via'], u['match_id']) for u in uses],
                                 [('mandate', 'approval', committed['match_id'])] * 2)
                with service('audit-svc', LEDGER_URL=ledger) as audit:
                    self.assertTrue(call(audit, '/v1/certify', {})[1]['consent']['ok'])

    def test_delegated_need_is_dispatched_manual_and_never_auto_closes(self):
        # Only the coordinator can close a delegated need. It compares the price with the
        # per-item limit of the mandate. If an environment closes the need, the services
        # make no record of it.
        pot = {**OFFER, 'offer_id': 'pot', 'category': 'housewares', 'price_cents': 12000}
        entry = dict(offer_id='pot', tenant='tenant-b', category='housewares', price_cents=12000)
        dispatches, closes = [], [False]
        with peer(lambda *_: (200, {})) as sink, service('seller-svc', COORDINATOR_URL=sink, CONNECT_URL=sink) as seller, service('ledger-svc') as ledger:
            self.assertEqual(call(seller, '/v1/offers', pot)[0], 201)
            def upstream(path, body):
                if path == '/v1/verify':
                    return 200, {'actor': body['token'], 'class': 'person'}
                if path == '/v1/placements':
                    return 200, dict(endpoint=stub)
                if path.startswith('/v1/campaigns/'):
                    return 200, dict(campaigns=[])
                if path == '/v1/environments':
                    dispatches.append(body)
                    environment = f'e{len(dispatches)}'
                    if body.get('policy') == 'manual' and not closes[0]:
                        return 201, dict(environment_id=environment, need_context='pot', shortlist=[entry])
                    return 201, dict(environment_id=environment, need_context='pot', match_id='m-' + environment, offer=entry)
                return call(seller, path, body)
            with peer(upstream) as stub, service('fabric-coordinator', IDENTITY_URL=stub, RESOURCE_URL=stub, ADS_URL=stub, SELLER_URL=stub, LEDGER_URL=ledger) as coordinator:
                self.assertEqual(call(coordinator, '/v1/mandates', self.MANDATE)[0], 201)
                status, result = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
                self.assertEqual((status, result.get('status'), result.get('via')), (201, 'committed', 'delegate'), result)
                self.assertEqual([d.get('policy') for d in dispatches], ['manual'])
                consents = call(ledger, '/v1/consents')[1]
                uses = [e['payload'] for e in consents['entries'] if e['payload']['action'] == 'use']
                self.assertEqual([(u['grant_type'], u.get('via'), u['match_id']) for u in uses],
                                 [('mandate', 'delegate', result['match_id'])])
                self.assertEqual(call(seller, '/v1/orders')[1]['count'], 1)
                closes[0] = True
                status, refused = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
                self.assertEqual((status, refused.get('code')), (502, 'manual_dispatch_ignored'), refused)
                self.assertEqual([d.get('policy') for d in dispatches], ['manual', 'manual'])
                self.assertEqual(call(ledger, '/v1/consents')[1], consents)
                self.assertEqual(call(seller, '/v1/orders')[1]['count'], 1)

    def test_a_held_match_is_not_approved_after_its_mandate_expires(self):
        # The approval uses the mandate, which must be valid at that time: a
        # recorded use after its expiry is a violation for the auditor.
        vase = {**OFFER, 'offer_id': 'vase', 'category': 'housewares', 'price_cents': 18000}
        entry = dict(offer_id='vase', tenant='tenant-b', category='housewares', price_cents=18000)
        with peer(lambda *_: (200, {})) as sink, service('seller-svc', COORDINATOR_URL=sink, CONNECT_URL=sink) as seller, service('ledger-svc') as ledger:
            self.assertEqual(call(seller, '/v1/offers', vase)[0], 201)
            def upstream(path, body):
                if path == '/v1/verify':
                    return 200, {'actor': body['token'], 'class': 'person'}
                if path == '/v1/placements':
                    return 200, dict(endpoint=stub)
                if path.startswith('/v1/campaigns/'):
                    return 200, dict(campaigns=[])
                if path == '/v1/environments':
                    return 201, dict(environment_id='e-vase', need_context='vase', shortlist=[entry])
                return call(seller, path, body)
            with peer(upstream) as stub, service('fabric-coordinator', IDENTITY_URL=stub, RESOURCE_URL=stub, ADS_URL=stub, SELLER_URL=stub, LEDGER_URL=ledger) as coordinator:
                expiry = int(time.time()) + 2
                self.assertEqual(call(coordinator, '/v1/mandates', dict(self.MANDATE, expiry_ts=expiry))[0], 201)
                status, held = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
                self.assertEqual((status, held.get('status')), (201, 'held-for-approval'), held)
                consents = call(ledger, '/v1/consents')[1]
                while time.time() < expiry:
                    time.sleep(.05)
                approval = dict(token='maya', handle=held['handle'])
                for _ in range(2):
                    status, refused = call(coordinator, '/v1/mandates/approve', approval)
                    self.assertEqual((status, refused.get('code')), (403, 'mandate_not_valid'), refused)
                self.assertEqual(call(ledger, '/v1/consents')[1], consents, 'no mandate use after expiry')
                self.assertEqual(call(ledger, '/v1/settlements/instructions')[1]['instructions'], [])
                self.assertEqual(call(seller, '/v1/orders')[1]['count'], 0)
                with service('audit-svc', LEDGER_URL=ledger) as audit:
                    self.assertTrue(call(audit, '/v1/certify', {})[1]['consent']['ok'])

    def test_a_held_match_is_not_approved_under_a_mandate_re_granted_for_another_category(self):
        # The approval also examines the mandate scope again. After the mandate
        # expired, a re-grant for a different category does not include the
        # held match, and the approval is rejected without a record. A re-grant
        # for the category of the match approves it.
        vase = {**OFFER, 'offer_id': 'vase', 'category': 'housewares', 'price_cents': 18000}
        entry = dict(offer_id='vase', tenant='tenant-b', category='housewares', price_cents=18000)
        with peer(lambda *_: (200, {})) as sink, service('seller-svc', COORDINATOR_URL=sink, CONNECT_URL=sink) as seller, service('ledger-svc') as ledger:
            self.assertEqual(call(seller, '/v1/offers', vase)[0], 201)
            def upstream(path, body):
                if path == '/v1/verify':
                    return 200, {'actor': body['token'], 'class': 'person'}
                if path == '/v1/placements':
                    return 200, dict(endpoint=stub)
                if path.startswith('/v1/campaigns/'):
                    return 200, dict(campaigns=[])
                if path == '/v1/environments':
                    return 201, dict(environment_id='e-vase', need_context='vase', shortlist=[entry])
                return call(seller, path, body)
            with peer(upstream) as stub, service('fabric-coordinator', IDENTITY_URL=stub, RESOURCE_URL=stub, ADS_URL=stub, SELLER_URL=stub, LEDGER_URL=ledger) as coordinator:
                expiry = int(time.time()) + 2
                self.assertEqual(call(coordinator, '/v1/mandates', dict(self.MANDATE, expiry_ts=expiry))[0], 201)
                status, held = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
                self.assertEqual((status, held.get('status')), (201, 'held-for-approval'), held)
                while time.time() < expiry:
                    time.sleep(.05)
                self.assertEqual(call(coordinator, '/v1/mandates', dict(self.MANDATE, category='dresses'))[0], 201)
                consents = call(ledger, '/v1/consents')[1]
                approval = dict(token='maya', handle=held['handle'])
                for _ in range(2):
                    status, refused = call(coordinator, '/v1/mandates/approve', approval)
                    self.assertEqual((status, refused.get('code')), (403, 'mandate_not_valid'), refused)
                self.assertEqual(call(ledger, '/v1/consents')[1], consents, 'no mandate use out of scope')
                self.assertEqual(call(ledger, '/v1/settlements/instructions')[1]['instructions'], [])
                self.assertEqual(call(seller, '/v1/orders')[1]['count'], 0)
                self.assertEqual(call(coordinator, '/v1/mandates', self.MANDATE)[0], 201)
                status, committed = call(coordinator, '/v1/mandates/approve', approval)
                self.assertEqual((status, committed.get('via')), (201, 'approval'), committed)
                self.assertEqual(call(seller, '/v1/orders')[1]['count'], 1)
                with service('audit-svc', LEDGER_URL=ledger) as audit:
                    self.assertTrue(call(audit, '/v1/certify', {})[1]['consent']['ok'])

    def test_an_under_cap_delegated_commit_resumes_after_a_failed_order(self):
        # After a partial failure, the commit stays pending for the same need.
        # The retry of the delegate continues it with the same environment,
        # offer and match id, and makes no new dispatch. Thus the instruction
        # from the first attempt gets its order, and no item is written two
        # times.
        for lose_response in [False, True]:
            with self.subTest(lose_response=lose_response):
                self.retry_under_cap_after_a_failed_order(lose_response)

    def test_a_revoked_mandate_drops_its_pending_under_cap_commit(self):
        # The mandate also applies to the retry, thus a revoked mandate
        # rejects it. Revocation removes the pending commit and the holds, and
        # a re-grant dispatches the need again.
        with self.under_cap_lab(503) as (coordinator, seller, ledger, dispatches):
            self.assertEqual(call(coordinator, '/v1/mandates/revoke', dict(token='maya', delegate='pat'))[0], 201)
            status, refused = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
            self.assertEqual((status, refused.get('reason')), (403, 'no valid mandate'), refused)
            self.assertEqual(len(dispatches), 1)
            self.assertEqual(self.instructions(ledger), [(self.pot_match(1), 12000)])
            self.assertEqual(call(seller, '/v1/orders')[1]['count'], 0)
            self.assertEqual(call(coordinator, '/v1/mandates', self.MANDATE)[0], 201)
            status, committed = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
            self.assertEqual((status, committed.get('status')), (201, 'committed'), committed)
            self.assertEqual((len(dispatches), committed['match_id']), (2, self.pot_match(2)), 'dispatched anew')
            self.assertEqual(self.instructions(ledger), [(self.pot_match(1), 12000), (self.pot_match(2), 12000)])
            self.assertEqual(call(seller, '/v1/orders')[1]['count'], 1)

    def test_an_expired_mandate_refuses_the_under_cap_retry_and_keeps_the_commit(self):
        # The coordinator compares the retry with the mandate before it looks
        # for the pending commit. Thus, after expiry, it rejects the retry
        # without a dispatch or record. Revocation drops the commit, but expiry
        # keeps it: a new grant continues the same match without a new
        # dispatch.
        with self.under_cap_lab(503) as (coordinator, seller, ledger, dispatches):
            expiry = int(time.time()) + 1
            self.assertEqual(call(coordinator, '/v1/mandates', dict(self.MANDATE, expiry_ts=expiry))[0], 201)
            consents = call(ledger, '/v1/consents')[1]
            while time.time() < expiry:
                time.sleep(.05)
            for _ in range(2):
                status, refused = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
                self.assertEqual((status, refused.get('reason')), (403, 'no valid mandate'), refused)
            self.assertEqual(call(ledger, '/v1/consents')[1], consents, 'no mandate use after expiry')
            self.assertEqual(len(dispatches), 1)
            self.assertEqual(call(seller, '/v1/orders')[1]['count'], 0)
            self.assertEqual(call(coordinator, '/v1/mandates', self.MANDATE)[0], 201)
            status, resumed = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
            self.assertEqual((status, resumed.get('status'), resumed.get('match_id')), (201, 'committed', self.pot_match(1)), resumed)
            self.assertEqual(len(dispatches), 1, 'the retry resumed instead of dispatching anew')
            self.assertEqual(self.instructions(ledger), [(self.pot_match(1), 12000)])
            self.assertEqual(call(seller, '/v1/orders')[1]['count'], 1)
            with service('audit-svc', LEDGER_URL=ledger) as audit:
                self.assertTrue(call(audit, '/v1/certify', {})[1]['consent']['ok'])

    def test_a_definitive_order_refusal_leaves_nothing_pending(self):
        # If a seller rejects the order (409, or 400 for an offer that it no
        # longer knows), it also rejects each continued retry. Thus the next
        # statement of the need makes a new dispatch. A 5xx keeps the commit
        # pending.
        for refusal in [409, 400]:
            with self.subTest(refusal=refusal), self.under_cap_lab(refusal) as (coordinator, seller, ledger, dispatches):
                status, committed = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
                self.assertEqual((status, committed.get('status')), (201, 'committed'), committed)
                self.assertEqual((len(dispatches), committed['match_id']), (2, self.pot_match(2)), 'dispatched anew')
                self.assertEqual(call(seller, '/v1/orders')[1]['count'], 1)

    def test_only_the_same_need_resumes_a_pending_commit(self):
        # The pending commit is for one need of one delegate. A different
        # envelope, or a different delegate with the same envelope, makes a
        # new dispatch. After that, the first need continues its match.
        with self.under_cap_lab(503) as (coordinator, seller, ledger, dispatches):
            status, other = call(coordinator, '/v1/delegate/needs', dict(self.DELEGATED_NEED, envelope='another'))
            self.assertEqual((status, other.get('match_id')), (201, self.pot_match(2)), other)
            self.assertEqual(call(coordinator, '/v1/mandates', dict(self.MANDATE, delegate='quinn'))[0], 201)
            status, quinn = call(coordinator, '/v1/delegate/needs', dict(self.DELEGATED_NEED, token='quinn'))
            self.assertEqual((status, quinn.get('match_id')), (201, self.pot_match(3)), quinn)
            status, resumed = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
            self.assertEqual((status, resumed.get('match_id')), (201, self.pot_match(1)), resumed)
            self.assertEqual(len(dispatches), 3)
            self.assertEqual(call(seller, '/v1/orders')[1]['count'], 3)

    def test_a_pending_commit_the_re_granted_mandate_no_longer_covers_is_not_resumed(self):
        # At a resume, the coordinator compares the need with the per-item limit and the
        # scope of the new mandate. With a limit below the price, the coordinator makes a
        # new dispatch and holds the match. With a different category, the match is out of
        # scope.
        cases = [(dict(per_item_cents=10000), {}, (201, 'held-for-approval', None)),
                 (dict(category='dresses'), dict(category='dresses'), (403, 'refused', 'out of mandate scope'))]
        for regrant, need, expected in cases:
            with self.subTest(regrant=regrant), self.under_cap_lab(503) as (coordinator, seller, ledger, dispatches):
                self.assertEqual(call(coordinator, '/v1/mandates', dict(self.MANDATE, **regrant))[0], 201)
                status, result = call(coordinator, '/v1/delegate/needs', dict(self.DELEGATED_NEED, **need))
                self.assertEqual((status, result.get('status'), result.get('reason')), expected, result)
                self.assertEqual(len(dispatches), 2, 'dispatched anew')
                self.assertEqual(call(seller, '/v1/orders')[1]['count'], 0)

    def test_a_match_above_the_available_monthly_budget_waits_for_approval(self):
        # Each match counts one time in the budget: from its mandate use, thus also while
        # its commit is pending. A price within the per-item limit is not sufficient. After
        # an approval, the match also counts. A new grant starts a new budget.
        with self.under_cap_lab(503, monthly_budget_cents=25000) as (coordinator, seller, ledger, dispatches):
            def available():
                scope = call(coordinator, '/v1/delegate/workspace', dict(token='pat'))[1]['principals'][0]
                self.assertEqual((scope['per_item_cents'], scope['monthly_budget_cents']), (14000, 25000), scope)
                return scope['available_budget_cents']
            self.assertEqual(available(), 13000, 'a pending commit uses the budget')
            status, other = call(coordinator, '/v1/delegate/needs', dict(self.DELEGATED_NEED, envelope='another'))
            self.assertEqual((status, other.get('status')), (201, 'committed'), other)
            self.assertEqual(available(), 1000)
            status, resumed = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
            self.assertEqual((status, resumed.get('status'), resumed.get('match_id')), (201, 'committed', self.pot_match(1)), resumed)
            self.assertEqual(available(), 1000, 'the retry counts its match one time')
            consents = call(ledger, '/v1/consents')[1]
            status, held = call(coordinator, '/v1/delegate/needs', dict(self.DELEGATED_NEED, envelope='a third need'))
            self.assertEqual((status, held.get('status')), (201, 'held-for-approval'), held)
            self.assertEqual(call(ledger, '/v1/consents')[1], consents, 'no mandate use before the approval')
            self.assertEqual((call(seller, '/v1/orders')[1]['count'], available()), (2, 1000))
            status, approved = call(coordinator, '/v1/mandates/approve', dict(token='maya', handle=held['handle']))
            self.assertEqual((status, approved.get('status'), approved.get('via')), (201, 'committed', 'approval'), approved)
            self.assertEqual((call(seller, '/v1/orders')[1]['count'], available()), (3, 0))
            status, granted = call(coordinator, '/v1/mandates', dict(self.MANDATE, monthly_budget_cents=25000))
            self.assertEqual((status, granted.get('monthly_budget_cents')), (201, 25000), granted)
            self.assertEqual(available(), 25000, 'a new grant starts a new budget')
            for match_id, _ in self.instructions(ledger):
                self.assertEqual(call(ledger, '/v1/settlements/confirm', dict(match_id=match_id), BEARER)[0], 201)
            with service('audit-svc', LEDGER_URL=ledger) as audit:
                self.assertTrue(call(audit, '/v1/certify', {})[1]['consent']['ok'])

    def test_a_rejected_order_does_not_use_the_monthly_budget(self):
        with self.under_cap_lab(409, monthly_budget_cents=12000) as (coordinator, seller, ledger, dispatches):
            status, committed = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
            self.assertEqual((status, committed.get('status')), (201, 'committed'), committed)
            self.assertEqual((len(dispatches), committed['match_id']), (2, self.pot_match(2)))
            status, held = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
            self.assertEqual((status, held.get('status')), (201, 'held-for-approval'), held)
            self.assertEqual(call(seller, '/v1/orders')[1]['count'], 1)
            self.assertEqual(call(ledger, '/v1/settlements/confirm', dict(match_id=committed['match_id']), BEARER)[0], 201)
            with service('audit-svc', LEDGER_URL=ledger) as audit:
                self.assertTrue(call(audit, '/v1/certify', {})[1]['consent']['ok'])

    def test_an_incorrect_monthly_budget_is_refused_and_no_budget_stays_possible(self):
        def upstream(path, body):
            return 200, {'actor': body['token'], 'class': 'person'}
        with peer(upstream) as identity_peer, service('ledger-svc') as ledger, service('fabric-coordinator', IDENTITY_URL=identity_peer, LEDGER_URL=ledger) as coordinator:
            for budget in [0, -1, 1.5, '25000', None]:
                with self.subTest(budget=budget):
                    status, refused = call(coordinator, '/v1/mandates', dict(self.MANDATE, monthly_budget_cents=budget))
                    self.assertEqual((status, refused.get('code')), (400, 'invalid_request'), refused)
            self.assertEqual(call(ledger, '/v1/consents')[1]['entries'], [])
            self.assertEqual(call(coordinator, '/v1/mandates', self.MANDATE)[0], 201)
            scope = call(coordinator, '/v1/delegate/workspace', dict(token='pat'))[1]['principals'][0]
            self.assertEqual([field for field in scope if 'budget' in field], [])

    def test_a_campaign_boosts_only_between_its_times_and_keeps_its_credit(self):
        # The coordinator gets a campaign only between its start and its end. A buyer can
        # accept a boosted offer after the end. The ledger and the ads service then have the
        # same credit.
        dispatches = []
        with peer(lambda *_: (200, {})) as sink, service('seller-svc', COORDINATOR_URL=sink, CONNECT_URL=sink) as seller, service('ledger-svc') as ledger, service('ads-svc') as ads:
            self.assertEqual(call(seller, '/v1/offers', OFFER)[0], 201)
            def activate(**times):
                campaign = dict(tenant='tenant-b', region='eu', category='dress', ad_cents_per_match=20, budget_cents=100)
                campaign_id = call(ads, '/v1/campaigns', dict(campaign, **times))[1]['campaign_id']
                asset_id = call(ads, '/v1/assets', dict(campaign_id=campaign_id, creator='kai'))[1]['asset_id']
                self.assertEqual(call(ads, '/v1/campaigns/activate', dict(campaign_id=campaign_id, asset_id=asset_id))[0], 200)
                return campaign_id
            def upstream(path, body):
                if path == '/v1/verify':
                    return 200, {'actor': body['token'], 'class': 'person'}
                if path == '/v1/placements':
                    return 200, dict(endpoint=stub)
                if path == '/v1/environments':
                    dispatches.append([c['campaign_id'] for c in body['campaigns']])
                    boost = [dict(campaign_id=c['campaign_id'], asset_id=c['asset_id'], ad_cents=c['ad_cents_per_match']) for c in body['campaigns']]
                    entry = dict(OFFER, campaign=boost[0]) if boost else OFFER
                    return 201, dict(environment_id=f'e{len(dispatches)}', need_context='dress', shortlist=[entry])
                return call(seller, path, body)
            with peer(upstream) as stub, service('fabric-coordinator', IDENTITY_URL=stub, RESOURCE_URL=stub, ADS_URL=ads, SELLER_URL=stub, LEDGER_URL=ledger) as coordinator:
                now = int(time.time())
                running = activate(start_ts=now - 60, end_ts=now + 3)
                activate(start_ts=now + 3600)
                need = dict(token='buyer', jurisdiction='eu', envelope='sealed')
                handle = call(coordinator, '/v1/needs', need)[1]['handle']
                self.assertEqual(dispatches, [[running]])
                while time.time() < now + 3:
                    time.sleep(.05)
                self.assertEqual(call(coordinator, '/v1/needs', dict(need, envelope='sealed-later'))[0], 201)
                self.assertEqual(dispatches, [[running], []])
                status, booking = call(coordinator, '/v1/bookings', dict(handle=handle, offer_id='o1'))
                self.assertEqual((status, booking.get('boosted')), (201, True), booking)
                splits = call(ledger, '/v1/settlements/instructions')[1]['instructions'][0]['splits']
                paid = {s['party']: s['amount_cents'] for s in splits}
                credit = call(ads, '/v1/attributions')[1]
                self.assertEqual((credit['closed_matches'], credit['agency_cents_total'], credit['creator_cents_total']),
                                 (1, paid['agency'], paid['creator']))

    @staticmethod
    def pot_match(dispatch):
        import hashlib
        return hashlib.sha256(f'e{dispatch}|pot'.encode()).hexdigest()

    @staticmethod
    def instructions(ledger):
        return [(i['match_id'], i['value_cents']) for i in call(ledger, '/v1/settlements/instructions')[1]['instructions']]

    @contextlib.contextmanager
    def under_cap_lab(self, first_order, lose_response=False, **mandate):
        """Seller, ledger and coordinator after an incomplete commit of Pat's pot need,
        with a price below the per-item limit. The first order answers `first_order`
        (with `lose_response`, the 201 of the seller is lost first), the instruction is
        recorded, and the coordinator answered 502. Each dispatch is environment e<n>.
        `mandate` adds fields to the grant. Gives (coordinator, seller, ledger, dispatches)."""
        pot = {**OFFER, 'offer_id': 'pot', 'category': 'housewares', 'price_cents': 12000}
        entry = dict(offer_id='pot', tenant='tenant-b', category='housewares', price_cents=12000)
        dispatches, failed = [], [False]
        with peer(lambda *_: (200, {})) as sink, service('seller-svc', COORDINATOR_URL=sink, CONNECT_URL=sink) as seller, service('ledger-svc', LEDGER_WRITE_TOKEN=WRITE_TOKEN) as ledger:
            self.assertEqual(call(seller, '/v1/offers', pot)[0], 201)
            def upstream(path, body):
                if path == '/v1/verify':
                    return 200, {'actor': body['token'], 'class': 'person'}
                if path == '/v1/placements':
                    return 200, dict(endpoint=stub)
                if path.startswith('/v1/campaigns/'):
                    return 200, dict(campaigns=[])
                if path == '/v1/environments':
                    dispatches.append(body)
                    return 201, dict(environment_id=f'e{len(dispatches)}', need_context='pot', shortlist=[entry])
                if path == '/v1/orders' and not failed[0]:
                    failed[0] = True
                    if lose_response:
                        self.assertEqual(call(seller, path, body)[0], 201)
                    return first_order, {'error': 'refused'}
                return call(seller, path, body)
            with peer(upstream) as stub, service('fabric-coordinator', IDENTITY_URL=stub, RESOURCE_URL=stub, ADS_URL=stub, SELLER_URL=stub, LEDGER_URL=ledger, LEDGER_WRITE_TOKEN=WRITE_TOKEN) as coordinator:
                self.assertEqual(call(coordinator, '/v1/mandates', dict(self.MANDATE, **mandate))[0], 201)
                status, failure = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
                self.assertEqual((status, failure.get('code')), (502, 'upstream_failed'), failure)
                self.assertEqual(self.instructions(ledger), [(self.pot_match(1), 12000)])
                yield coordinator, seller, ledger, dispatches

    def retry_under_cap_after_a_failed_order(self, lose_response):
        with self.under_cap_lab(503, lose_response) as (coordinator, seller, ledger, dispatches):
            first_match = self.pot_match(1)
            status, committed = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
            self.assertEqual((status, committed.get('status'), committed.get('via')), (201, 'committed', 'delegate'), committed)
            self.assertEqual(committed['match_id'], first_match)
            self.assertEqual(len(dispatches), 1, 'the retry resumed instead of dispatching anew')
            self.assertEqual(self.instructions(ledger), [(first_match, 12000)])
            self.assertEqual(call(seller, '/v1/orders')[1]['count'], 1)
            uses = [e['payload'] for e in call(ledger, '/v1/consents')[1]['entries'] if e['payload']['action'] == 'use']
            self.assertEqual([(u['grant_type'], u['via'], u['match_id']) for u in uses], [('mandate', 'delegate', first_match)] * 2)
            activity = call(coordinator, '/v1/activity', dict(token='maya'))[1]['activity']
            self.assertEqual([(a['kind'], a['match_id']) for a in activity], [('delegated-match', first_match)])
            with service('audit-svc', LEDGER_URL=ledger) as audit:
                self.assertTrue(call(audit, '/v1/certify', {})[1]['consent']['ok'])
            # A committed need has no pending data: the same need again is a new purchase.
            status, again = call(coordinator, '/v1/delegate/needs', self.DELEGATED_NEED)
            self.assertEqual((status, again.get('status')), (201, 'committed'), again)
            self.assertEqual((len(dispatches), again['match_id']), (2, self.pot_match(2)))

    def test_edge_lease_lapses_and_renews(self):
        edge = dict(region='eu', endpoint='http://edge-eu:8080', lease_secs=1)
        with service('resource-svc') as resource:
            self.assertEqual(call(resource, '/v1/edges', edge)[0], 201)
            self.assertEqual(call(resource, '/v1/placements', dict(jurisdiction='eu')), (200, dict(region='eu', endpoint=edge['endpoint'])))
            time.sleep(1.2)
            status, lapsed = call(resource, '/v1/placements', dict(jurisdiction='eu'))
            self.assertEqual((status, lapsed.get('code')), (409, 'no_compliant_edge'), lapsed)
            self.assertEqual(call(resource, '/v1/edges')[1]['edges'], [dict(region='eu', endpoint=edge['endpoint'], capacity=1, lease_remaining_secs=0)])
            self.assertEqual(call(resource, '/v1/edges', edge)[0], 201)
            self.assertEqual(call(resource, '/v1/placements', dict(jurisdiction='eu'))[0], 200)

    def test_coordinator_errors_are_coded_and_correlated(self):
        catalog = json.loads(CATALOG.read_text(encoding='utf-8'))['messages']
        with socket.socket() as closed:
            closed.bind(('127.0.0.1', 0))
            nobody = f'http://127.0.0.1:{closed.getsockname()[1]}'
        need = dict(token='buyer', jurisdiction='eu', envelope='sealed')
        with service('fabric-coordinator', IDENTITY_URL=nobody) as coordinator:
            # After 2 s, there is one retry of the rejected dial before the
            # error.
            status, body, headers = exchange(coordinator, '/v1/needs', need, {'X-Request-Id': 'contract-1'}, timeout=10)
            self.assertEqual((status, body.get('code')), (503, 'upstream_unavailable'), body)
            self.assertEqual(body['error'], catalog['upstream_unavailable']['text'])
            self.assertIn('identity unavailable', body['detail'])
            self.assertEqual((body['correlation_id'], headers['X-Request-Id']), ('contract-1', 'contract-1'))
            status, body, headers = exchange(coordinator, '/v1/bookings', dict(handle='unknown', offer_id='o1'))
            self.assertEqual((status, body.get('code')), (404, 'unknown_handle'), body)
            self.assertEqual(body['error'], catalog['unknown_handle']['text'])
            self.assertRegex(body['correlation_id'], r'^[0-9a-f]{16}$')
            self.assertEqual(headers['X-Request-Id'], body['correlation_id'])
        seen = []
        with peer(lambda *_: (500, {}), seen) as identity, service('fabric-coordinator', IDENTITY_URL=identity) as coordinator:
            status, body = call(coordinator, '/v1/needs', need, {'X-Request-Id': 'contract-2'})
            self.assertEqual((status, body.get('code'), body.get('correlation_id')), (401, 'unverified_actor', 'contract-2'), body)
            self.assertEqual([(path, headers['X-Request-Id']) for path, headers in seen], [('/v1/verify', 'contract-2')])

    def test_resource_errors_are_coded(self):
        with service('resource-svc') as resource:
            status, body = call(resource, '/v1/placements', {})
            self.assertEqual((status, body.get('code'), body.get('detail')), (400, 'invalid_request', 'jurisdiction required'), body)
            status, body = call(resource, '/v1/placements', dict(jurisdiction='eu'))
            self.assertEqual((status, body.get('code')), (409, 'no_compliant_edge'), body)
            status, body = call(resource, '/v1/nowhere')
            self.assertEqual((status, body.get('code')), (404, 'not_found'), body)

    def test_the_ledger_refuses_an_append_without_the_write_token(self):
        attestation = dict(environment_id='e1', lifecycle='created')
        with service('ledger-svc', LEDGER_WRITE_TOKEN=WRITE_TOKEN) as ledger:
            for headers in [{}, {'Authorization': 'Bearer wrong'}, {'Authorization': WRITE_TOKEN}]:
                status, body = call(ledger, '/v1/attestations', attestation, headers)
                self.assertEqual((status, body.get('code')), (401, 'write_token_required'), headers)
            status, body = call(ledger, '/v1/settlements/adjust', dict(match_id='m1', case_id='c1'))
            self.assertEqual((status, body.get('code')), (401, 'write_token_required'), body)
            self.assertEqual(call(ledger, '/v1/attestations')[1]['entries'], [], 'reads stay open, and rejected appends add no entries')
            self.assertEqual(call(ledger, '/v1/attestations', attestation, BEARER)[0], 201)
            self.assertEqual(len(call(ledger, '/v1/attestations')[1]['entries']), 1)
            self.assertTrue(call(ledger, '/v1/verify')[1]['attestation_ok'])

    def test_support_case_writes_need_the_support_agents_identity_token(self):
        # Only Sam can open, advance, refund and resolve a support case. A missing
        # token, a token unknown to identity, or the token of a different actor is
        # rejected with a code and changes no data. Reads stay open.
        refused = [({}, (401, 'unverified_actor')), ({'token': 'forged'}, (401, 'unverified_actor')),
                   ({'token': 'maya-token'}, (403, 'support_agent_required'))]
        with peer(identity) as idp, service('ledger-svc', LEDGER_WRITE_TOKEN=WRITE_TOKEN) as ledger, \
                service('platform-svc', LEDGER_URL=ledger, LEDGER_WRITE_TOKEN=WRITE_TOKEN, IDENTITY_URL=idp) as platform:
            self.assertEqual(call(ledger, '/v1/settlements/instructions', INSTRUCTION, BEARER)[0], 201)
            self.assertEqual(call(ledger, '/v1/settlements/confirm', {'match_id': 'm1'}, BEARER)[0], 201)
            for credential, expected in refused:
                status, body = call(platform, '/v1/support/cases', dict(match_id='m1', metadata={}, **credential))
                self.assertEqual((status, body.get('code')), expected, credential)
            status, opened = call(platform, '/v1/support/cases', dict(match_id='m1', metadata={}, **SAM))
            self.assertEqual((status, opened.get('case_id')), (201, 'support-0001'), 'a refused open made no case')
            case_id = opened['case_id']
            for path in ['/v1/support/cases/disclosure/request', '/v1/support/cases/refund', '/v1/support/cases/resolve']:
                for credential, expected in refused:
                    status, body = call(platform, path, dict(case_id=case_id, **credential))
                    self.assertEqual((status, body.get('code')), expected, (path, credential))
            status, case = call(platform, f'/v1/support/cases/{case_id}')
            self.assertEqual((status, case['stage'], case['lifecycle']), (200, 'opened', []), case)
            self.assertEqual(call(ledger, '/v1/settlements/match/m1')[1]['total_cents'], 100)
            self.assertEqual(call(platform, '/v1/support/cases/disclosure/request', dict(case_id=case_id, **SAM))[0], 200)
            self.assertEqual(call(platform, '/v1/support/cases/refund', dict(case_id=case_id, **SAM))[0], 201)
            self.assertEqual(call(platform, '/v1/support/cases/resolve', dict(case_id=case_id, **SAM))[0], 200)
            self.assertEqual(call(platform, f'/v1/support/cases/{case_id}')[1]['stage'], 'resolved')
            self.assertEqual(call(ledger, '/v1/settlements/match/m1')[1]['total_cents'], 0)

    def test_support_case_writes_fail_closed_when_identity_is_unreachable(self):
        with socket.socket() as closed:
            closed.bind(('127.0.0.1', 0))
            nobody = f'http://127.0.0.1:{closed.getsockname()[1]}'
        with service('platform-svc', IDENTITY_URL=nobody) as platform:
            # After 2 s, there is one retry of the rejected dial before the
            # error.
            status, body, _ = exchange(platform, '/v1/support/cases', dict(match_id='m1', metadata={}, **SAM), timeout=10)
            self.assertEqual((status, body.get('code')), (503, 'upstream_unavailable'), body)
            self.assertIn('identity unavailable', body['detail'])
            self.assertEqual(call(platform, '/v1/support/cases/support-0001')[0], 404, 'no case was created')

    def test_support_case_writes_fail_closed_when_identity_answers_an_unreadable_body(self):
        with peer(lambda *_: (200, b'not json')) as idp, service('platform-svc', IDENTITY_URL=idp) as platform:
            status, body = call(platform, '/v1/support/cases', dict(match_id='m1', metadata={}, **SAM))
            self.assertEqual((status, body.get('code')), (502, 'upstream_failed'), body)
            self.assertIn('bad identity', body['detail'])
            self.assertEqual(call(platform, '/v1/support/cases/support-0001')[0], 404, 'no case was created')

    def test_the_disclosure_grant_needs_the_write_token_when_one_is_configured(self):
        # Only the coordinator delivers a grant, with the per-build ledger write token
        # of the two services. Without a configured token, the route stays open.
        grant = dict(case_id='support-0001', artifact='carrier photo', expiry_ts=int(time.time()) + 60)
        with peer(identity) as idp, service('platform-svc', IDENTITY_URL=idp, LEDGER_WRITE_TOKEN=WRITE_TOKEN) as platform:
            self.assertEqual(call(platform, '/v1/support/cases', dict(match_id='m1', metadata={}, **SAM))[0], 201)
            for headers in [{}, {'Authorization': 'Bearer wrong'}, {'Authorization': f'Bearer {WRITE_TOKEN}x'},
                            {'Authorization': WRITE_TOKEN}]:
                status, body = call(platform, '/v1/support/cases/disclosure/grant', grant, headers)
                self.assertEqual((status, body.get('code')), (401, 'grant_token_required'), headers)
            status, case = call(platform, '/v1/support/cases/support-0001')
            self.assertEqual((status, case['stage'], case['lifecycle']), (200, 'opened', []), case)
            self.assertEqual(call(platform, '/v1/support/cases/support-0001/disclosure')[0], 404)
            self.assertEqual(call(platform, '/v1/support/cases/disclosure/grant', grant, BEARER)[0], 200)
            self.assertEqual(call(platform, '/v1/support/cases/support-0001/disclosure'), (200, dict(artifact='carrier photo')))
        with peer(identity) as idp, service('platform-svc', IDENTITY_URL=idp) as platform:
            self.assertEqual(call(platform, '/v1/support/cases', dict(match_id='m1', metadata={}, **SAM))[0], 201)
            self.assertEqual(call(platform, '/v1/support/cases/disclosure/grant', grant)[0], 200)

    def test_the_coordinator_delivers_a_disclosure_grant_with_the_write_token(self):
        # s008: Sam opens the case and requests a disclosure. The grant from
        # Maya goes through the coordinator, which records it and delivers the
        # artifact to the case with the ledger write token for platform-svc.
        token = dict(LEDGER_WRITE_TOKEN=WRITE_TOKEN)
        with peer(identity) as idp, service('ledger-svc', **token) as ledger, \
                service('platform-svc', LEDGER_URL=ledger, IDENTITY_URL=idp, **token) as platform, \
                service('fabric-coordinator', IDENTITY_URL=idp, LEDGER_URL=ledger, PLATFORM_URL=platform, **token) as coordinator:
            case_id = call(platform, '/v1/support/cases', dict(match_id='m1', metadata={}, **SAM))[1]['case_id']
            self.assertEqual(call(platform, '/v1/support/cases/disclosure/request', dict(case_id=case_id, **SAM))[0], 200)
            status, granted = call(coordinator, '/v1/disclosures', dict(token='maya-token', case_id=case_id, artifact='carrier photo', ttl_secs=60))
            self.assertEqual((status, granted.get('scope')), (201, case_id), granted)
            self.assertEqual(call(platform, f'/v1/support/cases/{case_id}')[1]['stage'], 'disclosed')
            self.assertEqual(call(platform, f'/v1/support/cases/{case_id}/disclosure'), (200, dict(artifact='carrier photo')))
            consents = [(e['payload']['grant_type'], e['payload']['action']) for e in call(ledger, '/v1/consents')[1]['entries']]
            self.assertEqual(consents, [('disclosure', 'grant'), ('disclosure', 'use')])

    def test_platform_refunds_a_case_through_the_ledger_with_the_write_token(self):
        with peer(identity) as idp, service('ledger-svc', LEDGER_WRITE_TOKEN=WRITE_TOKEN) as ledger, \
                service('platform-svc', LEDGER_URL=ledger, LEDGER_WRITE_TOKEN=WRITE_TOKEN, IDENTITY_URL=idp) as platform:
            self.assertEqual(call(ledger, '/v1/settlements/instructions', INSTRUCTION, BEARER)[0], 201)
            self.assertEqual(call(ledger, '/v1/settlements/confirm', {'match_id': 'm1'}, BEARER)[0], 201)
            self.assertEqual(call(platform, '/v1/support/cases/refund', {'case_id': 'support-0001', **SAM})[0], 404)
            case_id = call(platform, '/v1/support/cases', dict(match_id='m1', metadata={}, **SAM))[1]['case_id']
            status, refund = call(platform, '/v1/support/cases/refund', {'case_id': case_id, **SAM})
            self.assertEqual((status, refund), (201, dict(match_id='m1', case_id=case_id, adjustment_entries=4)))
            self.assertEqual(call(platform, '/v1/support/cases/refund', {'case_id': case_id, **SAM}), (200, refund))
            settlement = call(ledger, '/v1/settlements/match/m1')[1]
            self.assertEqual(settlement['total_cents'], 0, settlement)
            self.assertEqual({e['case_id'] for e in settlement['entries'] if e.get('entry_type') == 'adjustment'}, {case_id})
        # Without the token the ledger's refusal comes back as it was answered.
        with peer(identity) as idp, service('ledger-svc', LEDGER_WRITE_TOKEN=WRITE_TOKEN) as ledger, \
                service('platform-svc', LEDGER_URL=ledger, IDENTITY_URL=idp) as platform:
            case_id = call(platform, '/v1/support/cases', dict(match_id='m1', metadata={}, **SAM))[1]['case_id']
            status, body = call(platform, '/v1/support/cases/refund', {'case_id': case_id, **SAM})
            self.assertEqual((status, body.get('code')), (401, 'write_token_required'), body)

    def test_platform_refunds_the_case_match_whatever_the_body_names(self):
        other = {**INSTRUCTION, 'match_id': 'other'}
        with peer(identity) as idp, service('ledger-svc', LEDGER_WRITE_TOKEN=WRITE_TOKEN) as ledger, \
                service('platform-svc', LEDGER_URL=ledger, LEDGER_WRITE_TOKEN=WRITE_TOKEN, IDENTITY_URL=idp) as platform:
            for instruction in (INSTRUCTION, other):
                self.assertEqual(call(ledger, '/v1/settlements/instructions', instruction, BEARER)[0], 201)
                self.assertEqual(call(ledger, '/v1/settlements/confirm', {'match_id': instruction['match_id']}, BEARER)[0], 201)
            untouched = call(ledger, '/v1/settlements/match/other')[1]
            case_id = call(platform, '/v1/support/cases', dict(match_id='m1', metadata={}, **SAM))[1]['case_id']
            status, refund = call(platform, '/v1/support/cases/refund', {'case_id': case_id, 'match_id': 'other', **SAM})
            self.assertEqual((status, refund.get('match_id')), (201, 'm1'), refund)
            settlement = call(ledger, '/v1/settlements/match/m1')[1]
            self.assertEqual(settlement['total_cents'], 0, settlement)
            self.assertEqual({e['case_id'] for e in settlement['entries'] if e.get('entry_type') == 'adjustment'}, {case_id})
            self.assertEqual(call(ledger, '/v1/settlements/match/other')[1], untouched, 'the body named another match')

    def test_every_ledger_writer_carries_the_write_token(self):
        token = dict(LEDGER_WRITE_TOKEN=WRITE_TOKEN)
        with service('ledger-svc', **token) as ledger, peer(lambda *_: (200, {})) as sink, \
                service('seller-svc', COORDINATOR_URL=sink, CONNECT_URL=sink, LEDGER_URL=ledger, **token) as seller:
            self.assertEqual(call(seller, '/v1/offers', OFFER)[0], 201)

            def upstream(path, body):
                if path == '/v1/verify':
                    return 200, dict(actor='buyer', **{'class': 'person'})
                if path == '/v1/placements':
                    return 200, dict(endpoint=stub)
                if path == '/v1/environments':
                    return 201, dict(environment_id='e1', need_context='dress', shortlist=[OFFER])
                if path.startswith('/v1/campaigns/'):
                    return 200, dict(campaigns=[])
                return call(seller, path, body)
            with peer(upstream) as stub, peer(identity) as idp, \
                    service('fabric-coordinator', IDENTITY_URL=stub, RESOURCE_URL=stub, ADS_URL=stub, SELLER_URL=stub,
                            LEDGER_URL=ledger, **token) as coordinator, \
                    service('platform-svc', LEDGER_URL=ledger, IDENTITY_URL=idp, **token) as platform:
                status, need = call(coordinator, '/v1/needs', dict(token='token', jurisdiction='eu', envelope='sealed'))
                self.assertEqual(status, 201, need)
                status, booked = call(coordinator, '/v1/bookings', dict(handle=need['handle'], offer_id='o1'))
                self.assertEqual(status, 201, booked)
                for state in ('provisioning', 'fulfilled'):
                    status, order = call(seller, '/v1/orders/advance', dict(match_id=booked['match_id'], state=state))
                    self.assertEqual(status, 200, order)
                self.assertEqual(order['state'], 'settled')
                status, revoked = call(coordinator, '/v1/consents', dict(token='token', grant_type='participation', action='revoke'))
                self.assertEqual(status, 201, revoked)
                case_id = call(platform, '/v1/support/cases', dict(match_id=booked['match_id'], metadata={}, **SAM))[1]['case_id']
                self.assertEqual(call(platform, '/v1/support/cases/refund', {'case_id': case_id, **SAM})[0], 201)
                consents = [e['payload']['action'] for e in call(ledger, '/v1/consents')[1]['entries']]
                self.assertEqual(consents, ['use', 'revoke'])
                settlement = call(ledger, '/v1/settlements/match/' + booked['match_id'])[1]
                self.assertEqual((settlement['confirmed'], len(settlement['entries']), settlement['total_cents']),
                                 (True, 8, 0), settlement)
                with service('audit-svc', LEDGER_URL=ledger) as audit:
                    self.assertTrue(call(audit, '/v1/certify', {})[1]['consent']['ok'])


class DurableContracts(unittest.TestCase):
    """Run explicitly with an empty disposable schema in AMISAD_TEST_DATABASE_URL."""
    def test_tenant_ownership_with_stale_store(self):
        database = os.environ['AMISAD_TEST_DATABASE_URL']
        with peer(lambda *_: (200, {})) as sink, service('seller-svc', DATABASE_URL=database, COORDINATOR_URL=sink, CONNECT_URL=sink) as first, service('seller-svc', DATABASE_URL=database, COORDINATOR_URL=sink, CONNECT_URL=sink) as stale:
            offer = {**OFFER, 'offer_id': 'concurrent-offer'}
            self.assertEqual(call(first, '/v1/offers', offer)[0], 201)
            self.assertEqual(call(stale, '/v1/offers', {**offer, 'tenant': 'tenant-a'})[0], 403)
        with peer(lambda *_: (200, {})) as sink, service('seller-svc', DATABASE_URL=database, COORDINATOR_URL=sink, CONNECT_URL=sink) as reloaded:
            offers = call(reloaded, '/v1/offers/region/eu')[1]['offers']
            self.assertEqual(next(o for o in offers if o['offer_id'] == 'concurrent-offer')['tenant'], 'tenant-b')

    def test_inventory_version_survives_restart(self):
        database = os.environ['AMISAD_TEST_DATABASE_URL']
        offer = {**OFFER, 'offer_id': 'inventory-durable'}
        update = dict(tenant=offer['tenant'], offer_id=offer['offer_id'], stock=0, delta_ts=20)
        with peer(lambda *_: (200, {})) as sink:
            with service('seller-svc', DATABASE_URL=database, COORDINATOR_URL=sink, CONNECT_URL=sink) as seller:
                self.assertEqual(call(seller, '/v1/offers', offer)[0], 201)
                self.assertEqual(call(seller, '/v1/offers/inventory', update)[0], 200)
            with service('seller-svc', DATABASE_URL=database, COORDINATOR_URL=sink, CONNECT_URL=sink) as seller:
                self.assertNotIn(offer, call(seller, '/v1/offers/region/eu')[1]['offers'])
                self.assertEqual(call(seller, '/v1/offers/inventory', dict(update, stock=5, delta_ts=10))[0], 409)
                self.assertEqual(call(seller, '/v1/offers/inventory', update)[0], 200)
                self.assertEqual(call(seller, '/v1/offers/inventory', dict(update, stock=5, delta_ts=30))[0], 200)

    def test_replay_and_settlement_across_restart(self):
        database = os.environ['AMISAD_TEST_DATABASE_URL']
        order = dict(match_id='durable', offer_id='o1', tenant='tenant-b')
        instruction = {**INSTRUCTION, 'match_id': 'durable'}
        refund = dict(match_id='durable', case_id='durable-case')
        with peer(lambda *_: (503, {})) as failing:
            with service('seller-svc', DATABASE_URL=database, COORDINATOR_URL=failing, CONNECT_URL=failing, LEDGER_URL=failing) as seller, service('ledger-svc', DATABASE_URL=database) as ledger:
                self.assertEqual(call(seller, '/v1/offers', OFFER)[0], 201)
                self.assertEqual(call(ledger, '/v1/settlements/instructions', instruction)[0], 201)
                self.assertEqual(call(seller, '/v1/orders', order)[0], 201)
                call(seller, '/v1/orders/advance', dict(match_id='durable', state='provisioning'))
                self.assertEqual(call(seller, '/v1/orders/advance', dict(match_id='durable', state='fulfilled'))[0], 503)
                self.assertEqual(call(ledger, '/v1/settlements/confirm', {'match_id': 'durable'})[0], 201)
            with service('ledger-svc', DATABASE_URL=database) as ledger, service('seller-svc', DATABASE_URL=database, COORDINATOR_URL=failing, CONNECT_URL=failing, LEDGER_URL=ledger) as seller:
                self.assertEqual(call(seller, '/v1/orders/match/durable')[1]['state'], 'provisioning')
                self.assertEqual(call(seller, '/v1/orders/advance', dict(match_id='durable', state='fulfilled'))[1]['state'], 'settled')
                self.assertEqual(call(seller, '/v1/orders', order)[0], 200)
                self.assertEqual(call(ledger, '/v1/settlements/instructions', instruction)[0], 200)
                original = call(ledger, '/v1/settlements/adjust', refund)[1]
                chain = call(ledger, '/v1/settlements')[1]
            with service('ledger-svc', DATABASE_URL=database) as ledger, service('seller-svc', DATABASE_URL=database, COORDINATOR_URL=failing, CONNECT_URL=failing) as seller:
                self.assertEqual(call(ledger, '/v1/settlements/adjust', refund), (200, original))
                self.assertEqual(call(ledger, '/v1/settlements')[1], chain)
                self.assertEqual(call(ledger, '/v1/settlements/match/durable')[1]['total_cents'], 0)
                self.assertEqual(call(seller, '/v1/offers', {**OFFER, 'tenant': 'tenant-a'})[0], 403)
                self.assertEqual(call(seller, '/v1/orders/match/durable')[1]['state'], 'settled')

    def test_policy_survives_restart(self):
        # Edges register again after a restart. If the policy did not stay, its
        # jurisdiction can go to the region with more capacity, which is not
        # compliant.
        database = os.environ['AMISAD_TEST_DATABASE_URL']
        with service('resource-svc', DATABASE_URL=database) as resource:
            self.assertEqual(call(resource, '/v1/policies', dict(jurisdiction='durable-eu', regions=['durable-eu']))[0], 201)
        with service('resource-svc', DATABASE_URL=database) as resource:
            for region, capacity in [('durable-eu', 1), ('elsewhere', 10)]:
                self.assertEqual(call(resource, '/v1/edges', dict(region=region, endpoint=f'http://{region}:8080', capacity=capacity))[0], 201)
            self.assertEqual(call(resource, '/v1/placements', dict(jurisdiction='durable-eu')),
                             (200, dict(region='durable-eu', endpoint='http://durable-eu:8080')))

    def test_a_stored_policy_with_unreadable_regions_places_nothing(self):
        # Without a policy, a jurisdiction can use all regions. Thus a stored
        # row with unreadable regions must not load as no policy. The API
        # rejects such a row, thus the test writes it into the table. A new
        # write of the policy restores placement.
        database = os.environ['AMISAD_TEST_DATABASE_URL']
        psql = shutil.which('psql')
        if not psql:
            self.skipTest('psql is required to store a row that POST /v1/policies refuses')
        stored = {'durable-garbled': 'not json', 'durable-object': '{"regions":["durable-roomy"]}', 'durable-empty': '[]'}
        rows = ', '.join(f"('{jurisdiction}', '{regions}')" for jurisdiction, regions in stored.items())
        subprocess.run([psql, database, '-v', 'ON_ERROR_STOP=1', '-c',
                        f'INSERT INTO resource.allocation_policies (jurisdiction, regions) VALUES {rows} '
                        'ON CONFLICT (jurisdiction) DO UPDATE SET regions = EXCLUDED.regions'],
                       check=True, capture_output=True, timeout=30)
        edge = dict(region='durable-roomy', endpoint='http://durable-roomy:8080')
        with tempfile.TemporaryFile() as log:
            with service('resource-svc', log=log, DATABASE_URL=database) as resource:
                self.assertEqual(call(resource, '/v1/edges', edge)[0], 201)
                for jurisdiction in stored:
                    status, body = call(resource, '/v1/placements', dict(jurisdiction=jurisdiction))
                    self.assertEqual((status, body.get('code')), (409, 'no_compliant_edge'), jurisdiction)
                self.assertEqual(call(resource, '/v1/placements', dict(jurisdiction='durable-open'))[0], 200)
                self.assertEqual(call(resource, '/v1/policies', dict(jurisdiction='durable-garbled', regions=[edge['region']]))[0], 201)
                self.assertEqual(call(resource, '/v1/placements', dict(jurisdiction='durable-garbled'))[0], 200)
            log.seek(0)
            output = log.read().decode(errors='replace')
        for jurisdiction, regions in stored.items():
            self.assertIn(f'WARNING policy for {jurisdiction} has no usable regions ({regions})', output)


if __name__ == '__main__':
    unittest.main(defaultTest="Contracts")
