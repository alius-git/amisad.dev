#!/bin/bash
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 4205cef9-61eb-4b15-b1da-abb05c09eb52
# See https://yuruna.link/42010605-00c1
# --- REGION: Initialize environment
set -euo pipefail

REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)
if [ -z "$REAL_HOME" ]; then
    echo "ERROR: no home directory found for guest user ${REAL_USER}." >&2
    exit 1
fi
POC="$REAL_HOME/amisad.dev/poc"
cd "$POC"
# --- REGION: Load scenario helpers
# shellcheck source=../amisad-scenario.sh
. "$POC/test/amisad-scenario.sh"

# --- REGION: Resolve service endpoints
NODE_IP=$(hostname -I | awk '{print $1}')
LEDGER="http://${NODE_IP}:30081"
RESOURCE="http://${NODE_IP}:30082"
SELLER="http://${NODE_IP}:30083"
CONNECT="http://${NODE_IP}:30088"

echo "== slice-runtime (edge amisad-edge-a) =="
amisad_start_slice_runtime "$LEDGER" "$RESOURCE"

export COORDINATOR_URL="http://${NODE_IP}:30080" IDENTITY_URL="http://${NODE_IP}:30084"
amisad_curl -X POST "${RESOURCE}/v1/edges" -d "{\"region\":\"region-a\",\"endpoint\":\"${SLICE_EP}\"}"

echo "== Alex registers + certifies a connector (sandbox only) =="
PARTNER=$(amisad_curl -X POST "${CONNECT}/v1/partners" -d '{"name":"alex-erp-connector"}')
PARTNER_ID=$(echo "$PARTNER" | python3 -c 'import sys,json;print(json.load(sys.stdin)["partner_id"])')
echo "$PARTNER" | python3 -c 'import sys,json;assert json.load(sys.stdin)["access"]=="sandbox";print("ASSERT sandbox access only OK")'
resp=$(amisad_curl -X POST "${CONNECT}/v1/partners/certify" -d "{\"partner_id\":\"${PARTNER_ID}\"}")
echo "$resp" | python3 -c 'import sys,json;assert json.load(sys.stdin)["certified"] is True;print("ASSERT connector certified OK")'

echo "== Elena grants scoped access (catalog, inventory, orders) =="
GRANT=$(amisad_curl -X POST "${CONNECT}/v1/grants" \
    -d "{\"tenant\":\"elena-atelier\",\"partner_id\":\"${PARTNER_ID}\",\"scopes\":[\"catalog\",\"inventory\",\"orders\"]}")
CRED=$(echo "$GRANT" | python3 -c 'import sys,json;print(json.load(sys.stdin)["credential"])')
echo "ASSERT scoped credential issued OK"

echo "== connector syncs the ERP catalog (scope catalog) =="
# erp-lamp-01 has the lower price (which wins) and is the unit that goes to
# zero. erp-clock-02 is the in-stock alternative.
amisad_curl -X POST "${CONNECT}/v1/sync/catalog" -d "{\"credential\":\"${CRED}\",\"offers\":[
  {\"offer_id\":\"erp-lamp-01\",\"tenant\":\"elena-atelier\",\"title\":\"ERP table lamp\",\"category\":\"housewares\",\"region\":\"region-a\",\"price_cents\":8000,\"deliver_by_days\":5,\"auto_close\":true},
  {\"offer_id\":\"erp-clock-02\",\"tenant\":\"elena-atelier\",\"title\":\"ERP wall clock\",\"category\":\"housewares\",\"region\":\"region-a\",\"price_cents\":9000,\"deliver_by_days\":5,\"auto_close\":true}
]}" | python3 -c 'import sys,json;assert json.load(sys.stdin)["synced"]==2;print("ASSERT catalog synced OK")'
resp=$(amisad_curl "${SELLER}/v1/offers/region/region-a")
echo "$resp" | python3 -c "
import sys, json
ids = {o['offer_id'] for o in json.load(sys.stdin)['offers']}
assert {'erp-lamp-01','erp-clock-02'} <= ids, ids
print('ASSERT synced offers matchable OK')
"

echo "== an external sale zeroes the last unit of erp-lamp-01 (scope inventory) =="
DELTA_TS=$(date +%s)
amisad_curl -X POST "${CONNECT}/v1/sync/inventory" \
    -d "{\"credential\":\"${CRED}\",\"offer_id\":\"erp-lamp-01\",\"stock\":0,\"delta_ts\":${DELTA_TS}}" \
    | python3 -c 'import sys,json;assert json.load(sys.stdin)["stock"]==0;print("ASSERT inventory delta applied OK")'
resp=$(amisad_curl "${SELLER}/v1/offers/region/region-a")
echo "$resp" | python3 -c "
import sys, json
ids = {o['offer_id'] for o in json.load(sys.stdin)['offers']}
assert 'erp-lamp-01' not in ids, ids  # zeroed -> not matchable
assert 'erp-clock-02' in ids, ids
print('ASSERT zeroed item left the catalog OK')
"

echo "== Target verification point: a buyer need matches only the in-stock alternative =="
RESULT=$(target/release/buyer-client submit)
MATCH_ID=$(echo "$RESULT" | python3 -c 'import sys,json;print(json.load(sys.stdin)["match_id"])')
echo "$RESULT" | python3 -c "
import sys, json
r = json.load(sys.stdin)
assert r['offer']['offer_id'] == 'erp-clock-02', r  # NOT the cheaper zeroed lamp
print('ASSERT match went to the in-stock alternative OK')
"
# The delta set erp-lamp-01 to zero before the match. Assert that the delta is
# recorded with its timestamp and that the match did not use this item.
resp=$(amisad_curl "${CONNECT}/v1/deltas")
echo "$resp" | python3 -c "
import sys, json
d = json.load(sys.stdin)['deltas']
zeroed = [x for x in d if x['offer_id'] == 'erp-lamp-01' and x['stock'] == 0]
assert len(zeroed) == 1 and zeroed[0]['delta_ts'] <= ${DELTA_TS} + 5, d
print('ASSERT inventory delta timestamped OK')
"

echo "== the in-stock match closes, and the order states mirror to the ERP =="
amisad_curl -X POST "${SELLER}/v1/orders/advance" -d "{\"match_id\":\"${MATCH_ID}\",\"state\":\"provisioning\"}"
amisad_curl -X POST "${SELLER}/v1/orders/advance" -d "{\"match_id\":\"${MATCH_ID}\",\"state\":\"fulfilled\"}"
# The order-event webhooks are async (detached thread). Wait until the ERP
# mirror agrees with the seller state.
for _ in $(seq 1 15); do
    erp=$(curl --max-time 2 -sf "${CONNECT}/v1/erp/orders/${MATCH_ID}" 2>/dev/null | python3 -c 'import sys,json;print(json.load(sys.stdin).get("state",""))' 2>/dev/null || true)
    if [ "$erp" = "settled" ]; then break; fi
    sleep 2
done
resp=$(amisad_curl "${SELLER}/v1/orders/match/${MATCH_ID}")
SELLER_STATE=$(echo "$resp" | python3 -c 'import sys,json;print(json.load(sys.stdin)["state"])')
if [ "$erp" != "settled" ] || [ "$SELLER_STATE" != "settled" ]; then
    echo "ERP order replica ($erp) and seller ($SELLER_STATE) not both settled" >&2
    exit 9
fi
echo "ASSERT ERP order replica equals seller state at settlement OK"

echo "== Target verification point: an out-of-scope call is refused and logged, nothing returned =="
OOS_CODE=$(curl -s -o /tmp/oos.out -w '%{http_code}' -X POST "${CONNECT}/v1/query" \
    -d "{\"credential\":\"${CRED}\",\"resource\":\"settlement\"}")
if [ "$OOS_CODE" != "403" ]; then
    echo "out-of-scope call not refused (got ${OOS_CODE})" >&2
    exit 9
fi
if grep -q '"ok"' /tmp/oos.out; then
    echo "out-of-scope call returned data" >&2
    exit 9
fi
resp=$(amisad_curl "${CONNECT}/v1/audit")
echo "$resp" | python3 -c "
import sys, json
a = json.load(sys.stdin)['audit']
assert any(e['scope'] == 'settlement' and e['event'] == 'out-of-scope' for e in a), a
print('ASSERT out-of-scope refused and logged OK')
"

echo "== Target verification point: a replayed webhook delivery produces no duplicate effect =="
amisad_curl -X POST "${CONNECT}/v1/webhooks/replay" -d "{\"match_id\":\"${MATCH_ID}\",\"state\":\"settled\"}" \
    | python3 -c 'import sys,json;assert json.load(sys.stdin)["duplicate"] is True;print("ASSERT replay is idempotent OK")'

echo "== Elena revokes the integration grant -> credentials die =="
amisad_curl -X POST "${CONNECT}/v1/grants/revoke" -d "{\"credential\":\"${CRED}\"}" \
    | python3 -c 'import sys,json;assert json.load(sys.stdin)["revoked"] is True'
REVOKED_CODE=$(curl -s -o /dev/null -w '%{http_code}' -X POST "${CONNECT}/v1/sync/inventory" \
    -d "{\"credential\":\"${CRED}\",\"offer_id\":\"erp-clock-02\",\"stock\":0,\"delta_ts\":$(date +%s)}")
if [ "$REVOKED_CODE" != "401" ]; then
    echo "sync after revoke did not fail auth (got ${REVOKED_CODE})" >&2
    exit 9
fi
# The catalog stays complete and hand-editable (the clock is there).
resp=$(amisad_curl "${SELLER}/v1/offers/region/region-a")
echo "$resp" | python3 -c "
import sys, json
ids = {o['offer_id'] for o in json.load(sys.stdin)['offers']}
assert 'erp-clock-02' in ids, ids
print('ASSERT credentials die on revoke; catalog intact OK')
"

echo "== Target verification point: no buyer identity or need content on the integration surface =="
for ep in audit deltas; do
    resp=$(amisad_curl "${CONNECT}/v1/${ep}")
    echo "$resp" | python3 -c "
import sys, json
text = json.dumps(json.load(sys.stdin)).lower()
for marker in ['maya', 'wedding gift', 'budget_cents', 'deadline_days', 'envelope']:
    assert marker not in text, f'integration surface leaked: {marker}'
"
done
echo "ASSERT zero buyer signal on the integration surface OK"

echo "s007.inventory HAPPY PATH PASSED"
