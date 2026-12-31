#!/bin/bash
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 4266ae95-bb37-4c94-9abc-528abc09316f
# AmisAd POC - prepares the restored amisad-core for a scenario run. The
# apiserver and all NodePorts must answer, and the CNI must be able to make a
# sandbox. CoreDNS and all amisad deployments restart on new pods. It runs as a
# component step, thus a cluster that did not converge is replayed from the
# restore and does not stop the next scenario.
# --- REGION: Initialize environment
set -euo pipefail

REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)
if [ -z "$REAL_HOME" ]; then
    echo "ERROR: no home directory found for guest user ${REAL_USER}." >&2
    exit 1
fi

# --- REGION: amisad_wait_apiserver
# kubectl does not retry a refused TCP dial, and the static-pod apiserver of
# the snapshot answers only seconds after shell login. Thus poll a raw
# endpoint before other cluster requests. Put a limit on the dial and the
# retries. A black-holed API must not use more than the restore budget.
amisad_wait_apiserver() {
    local budget="${1:-300}" remaining max_time last_rc=0 response='' last_error=''
    local deadline=$((SECONDS + budget))
    while [ "$SECONDS" -lt "$deadline" ]; do
        remaining=$((deadline - SECONDS))
        max_time=2
        if [ "$remaining" -lt "$max_time" ]; then max_time="$remaining"; fi
        if response=$(kubectl --request-timeout="${max_time}s" get --raw='/readyz' 2>&1); then
            return 0
        else
            last_rc=$?
            last_error="${response:0:4096}"
        fi
        if [ "$SECONDS" -lt "$deadline" ]; then sleep 1; fi
    done
    echo "apiserver readiness budget (${budget}s) expired, last kubectl exit: ${last_rc}" >&2
    if [ -n "$last_error" ]; then printf '%s\n' "$last_error" >&2; fi
    return 1
}

# --- REGION: amisad_wait_flannel
# /run is a tmpfs. Thus this file is there only after flannel wrote it during
# THIS boot. Then the CNI can make a sandbox. A pod made before that stops
# with a missing subnet.env and then gets a new address.
amisad_wait_flannel() {
    local budget="${1:-300}" deadline
    deadline=$((SECONDS + budget))
    while [ "$SECONDS" -lt "$deadline" ]; do
        if [ -s /run/flannel/subnet.env ]; then return 0; fi
        sleep 1
    done
    return 1
}

echo "== restart the deployed services onto a known-live state (post-restore boot) =="
sudo chown -R "$REAL_USER:$REAL_USER" "$REAL_HOME/.kube" 2>/dev/null || true
amisad_wait_apiserver 300 || {
    echo "the apiserver never answered /readyz after the restore" >&2
    exit 9
}
amisad_wait_flannel 300 || {
    echo "flannel did not write /run/flannel/subnet.env. The pod network cannot place new sandboxes" >&2
    exit 9
}
SERVICES="seller-svc resource-svc ads-svc insights-svc platform-svc audit-svc connect-svc fabric-coordinator identity-mock ledger-svc"
# See https://yuruna.link/42010605-00ba
kubectl -n kube-system rollout restart deployment/coredns
kubectl -n amisad rollout restart deployment
kubectl -n kube-system rollout status deployment/coredns --timeout=600s
for svc in $SERVICES; do
    kubectl -n amisad rollout status "deployment/${svc}" --timeout=600s
done

# --- REGION: Resolve service endpoints
NODE_IP=$(hostname -I | awk '{print $1}')

# --- REGION: amisad_wait_nodeport
# Each request and retry is in the remaining readiness budget. With the
# default TCP timeout of curl, an obsolete NodePort can use more than a
# minute, also after its new pod is ready. These node-local checks must not
# use a host or guest HTTP proxy.
amisad_wait_nodeport() {
    local node_ip="$1" port="$2" budget="${3:-300}" remaining max_time last_rc=0
    local deadline=$((SECONDS + budget))
    while [ "$SECONDS" -lt "$deadline" ]; do
        remaining=$((deadline - SECONDS))
        max_time=2
        if [ "$remaining" -lt "$max_time" ]; then max_time="$remaining"; fi
        if curl --noproxy '*' --connect-timeout 1 --max-time "$max_time" \
            -sf "http://${node_ip}:${port}/health" >/dev/null 2>&1; then
            return 0
        else
            last_rc=$?
        fi
        if [ "$SECONDS" -lt "$deadline" ]; then sleep 1; fi
    done
    echo "NodePort ${port} health budget (${budget}s) expired, last curl exit: ${last_rc}" >&2
    return 1
}

echo "== wait for the NodePort services to actually answer (post-restore) =="
for port in 30080 30081 30082 30083 30084 30085 30086 30087 30088 30089; do
    amisad_wait_nodeport "$NODE_IP" "$port" || {
        echo "NodePort ${port} never answered - stale amisad-core snapshot? The deploy chain must be re-run (Invoke-AmisAdScenarioSuite.ps1 rebuilds it)." >&2
        exit 8
    }
done

echo "amisad-core is in position: deployments restarted, every NodePort answering."
