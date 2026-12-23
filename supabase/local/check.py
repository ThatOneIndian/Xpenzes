#!/usr/bin/env python3
"""Smoke test of the local test backend, run by backend.sh check. Standard library only.
Talks to 127.0.0.1 only. Leaves one chat message and one receipt object behind; reset clears them."""
import json, os, sys, urllib.error, urllib.request, uuid

API = os.environ.get('API', 'http://127.0.0.1:54321')
KEY = os.environ['PUBLISHABLE_KEY']
PASSWORD = os.environ['PASSWORD']
TRIP = '11111111-0000-4000-8000-000000000001'
if not API.startswith('http://127.0.0.1:'):
    sys.exit('check.py only runs against 127.0.0.1')
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def call(method, path, body=None, token=None, kind='application/json', headers=None):
    data = body if isinstance(body, bytes) else None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(API + path, data=data, method=method, headers={
        'apikey': KEY, 'Content-Type': kind, **({'Authorization': 'Bearer ' + token} if token else {}),
        **(headers or {})})
    try:
        with opener.open(req, timeout=30) as r:
            raw, status = r.read(), r.status
    except urllib.error.HTTPError as e:
        raw, status = e.read(), e.code
    try:
        return status, json.loads(raw) if raw else None
    except ValueError:
        return status, raw


failed = 0


def check(ok, what, detail=''):
    global failed
    failed += not ok
    print(('ok    ' if ok else 'FAIL  ') + what + ('' if ok else ': %s' % (detail,)))


tokens = {}
for name in ('alex', 'blair', 'casey'):
    status, r = call('POST', '/auth/v1/token?grant_type=password',
                     {'email': name + '@local.test', 'password': PASSWORD})
    tokens[name] = r.get('access_token') if isinstance(r, dict) else None
    check(status == 200 and tokens[name], 'sign in as ' + name, r)

s, r = call('GET', '/rest/v1/groups?select=id,name', token=tokens['blair'])
check(s == 200 and [g['id'] for g in r] == [TRIP], 'Blair sees the shared group', r)
s, r = call('GET', '/rest/v1/expenses?select=id')
check(s != 200 or r == [], 'signed out sees no expenses', r)
s, r = call('POST', '/rest/v1/rpc/get_pair_debts', {'p_group_ids': [TRIP]}, tokens['blair'])
check(s == 200 and len(r) >= 1, 'balances', r)
s, r = call('POST', '/rest/v1/group_messages', {'group_id': TRIP, 'body': 'Hello from check.py'},
            tokens['blair'], headers={'Prefer': 'return=minimal'})
check(s == 201, 'send a chat message', r)
s, r = call('POST', '/rest/v1/rpc/get_group_messages', {'p_group_id': TRIP}, tokens['alex'])
check(s == 200 and len(r) >= 1, 'Alex reads the chat', r)
path = '/storage/v1/object/receipts/%s/%s.jpg' % (TRIP, uuid.uuid4())
s, r = call('POST', path, b'\xff\xd8\xff\xe0 not a real photo \xff\xd9', tokens['alex'], 'image/jpeg')
check(s == 200, 'upload a receipt', r)
s, r = call('GET', path, token=tokens['blair'])
check(s == 200, 'Blair opens the receipt', r)

sys.exit('%d checks failed' % failed if failed else print('all checks passed'))
