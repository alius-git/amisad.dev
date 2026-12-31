#!/bin/bash
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 42d5bed9-d8ba-46bb-a127-13df1ba7e0bb
# See https://yuruna.link/42010605-00c3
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
SELLER="http://${NODE_IP}:30083"
INSIGHTS="http://${NODE_IP}:30085"
ADS="http://${NODE_IP}:30087"

echo "== seed demand: region-a housewares ABOVE threshold, region-b BELOW =="
# The anonymity threshold is 5. region-a housewares gets 6 needs (published).
# region-b housewares gets 2 needs (suppressed). region-a also gets 2 offers
# thus more needs than offers -> an unmet-demand gap in the
# high-volume region.
for _ in $(seq 1 6); do
    amisad_curl -X POST "${INSIGHTS}/v1/insights/record" -d '{"category":"housewares","region":"region-a","kind":"need"}' >/dev/null
done
for _ in $(seq 1 2); do
    amisad_curl -X POST "${INSIGHTS}/v1/insights/record" -d '{"category":"housewares","region":"region-a","kind":"offer"}' >/dev/null
    amisad_curl -X POST "${INSIGHTS}/v1/insights/record" -d '{"category":"housewares","region":"region-b","kind":"need"}' >/dev/null
done

echo "== Dana's workbench: high-volume region visible, below-threshold SUPPRESSED =="
resp=$(amisad_curl "${INSIGHTS}/v1/workbench")
echo "$resp" | python3 -c "
import sys, json
w = json.load(sys.stdin)
assert w['threshold'] == 5, w
cells = {(a['category'], a['region']): a['demand'] for a in w['aggregates']}
assert cells.get(('housewares','region-a')) == 6, w
assert ('housewares','region-b') not in cells, w  # suppressed, not zeroed
print('ASSERT below-threshold region suppressed from the workbench OK')
"

echo "== Dana publishes a demand outlook =="
resp=$(amisad_curl -X POST "${INSIGHTS}/v1/outlooks" -d '{"version":"2026-Q3"}')
echo "$resp" | python3 -c "
import sys, json
o = json.load(sys.stdin)
regions = {a['region'] for a in o['aggregates']}
assert regions == {'region-a'}, o
print('ASSERT published outlook carries only above-threshold figures OK')
"

echo "== Target verification point: seller + ads views carry IDENTICAL published figures =="
SELLER_VIEW=$(amisad_curl "${SELLER}/v1/demand-outlook/2026-Q3")
ADS_VIEW=$(amisad_curl "${ADS}/v1/demand-view/2026-Q3")
INSIGHTS_VIEW=$(amisad_curl "${INSIGHTS}/v1/outlooks/2026-Q3")
python3 -c "
import json
s = json.loads('''${SELLER_VIEW}''')
a = json.loads('''${ADS_VIEW}''')
i = json.loads('''${INSIGHTS_VIEW}''')
assert s == a == i, (s, a, i)  # identical by construction (same version)
assert s['version'] == '2026-Q3'
print('ASSERT seller view == ads view == published outlook OK')
"

echo "== unmet-demand flags the seeded gap, category+region only =="
resp=$(amisad_curl "${INSIGHTS}/v1/unmet-demand")
echo "$resp" | python3 -c "
import sys, json
u = json.load(sys.stdin)['unmet']
flags = {(f['category'], f['region']) for f in u}
assert ('housewares','region-a') in flags, u   # needs 6 > offers 2, above threshold
assert ('housewares','region-b') not in flags, u  # below threshold: not shown
for f in u:
    assert set(f.keys()) == {'category','region'}, f  # no figures
print('ASSERT unmet-demand flag (category+region only) OK')
"

echo "== Target verification point: no below-threshold (region-b) figure appears in ANY view =="
for view in "$SELLER_VIEW" "$ADS_VIEW" "$INSIGHTS_VIEW" "$(amisad_curl "${INSIGHTS}/v1/workbench")" "$(amisad_curl "${INSIGHTS}/v1/unmet-demand")"; do
    echo "$view" | python3 -c "
import sys
assert 'region-b' not in sys.stdin.read(), 'below-threshold region leaked downstream'
"
done
echo "ASSERT below-threshold region appears nowhere downstream OK"

echo "s009.suppression HAPPY PATH PASSED"
