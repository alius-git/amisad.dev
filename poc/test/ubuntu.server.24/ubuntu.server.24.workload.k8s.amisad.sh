#!/bin/bash
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026 by Alisson Sol et al.
# GUID: 42d0b04a-d061-440b-b09b-4a3303f612b8
# AmisAd POC - build all service images and deploy the skeleton charts (idempotent).
# --- REGION: Initialize environment
set -euo pipefail

REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)
if [ -z "$REAL_HOME" ]; then
    echo "ERROR: no home directory found for guest user ${REAL_USER}." >&2
    exit 1
fi
sudo chown -R "$REAL_USER:$REAL_USER" "$REAL_HOME/.kube" 2>/dev/null || true

POC="$REAL_HOME/yuruna/data/work/project/poc"

SERVICES="seller-svc resource-svc ads-svc insights-svc platform-svc audit-svc connect-svc fabric-coordinator identity-mock ledger-svc"

# Only the guest can push images to the registry.
REGISTRY_IMAGE="registry:3.1.5"
REGISTRY_DIGEST="sha256:4462e9291b968e7103f505f94c7613450e6939a5e74809470b3984353f116e8e"

registry_image_matches() {
    docker image inspect -f '{{range .RepoDigests}}{{println .}}{{end}}' "$1" 2>/dev/null |
        cut -s -d '@' -f 2 | grep -Fx "$REGISTRY_DIGEST" >/dev/null
}

start_registry() {
    local binding image volume=""
    if docker inspect --type container registry >/dev/null 2>&1; then
        binding=$(docker inspect -f '{{range (index .HostConfig.PortBindings "5000/tcp")}}{{.HostIp}}:{{.HostPort}} {{end}}' registry)
        image=$(docker inspect -f '{{.Image}}' registry)
        if [ "$binding" = "127.0.0.1:5000 " ] && registry_image_matches "$image"; then
            docker start registry
            return
        fi
        # Distribution 3 can read the image data in the Distribution 2 volume.
        volume=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/var/lib/registry"}}{{if eq .Type "volume"}}{{.Name}}{{else if eq .Type "bind"}}{{.Source}}{{end}}{{end}}{{end}}' registry)
        if [ -z "$volume" ]; then
            echo "Cannot replace the registry. No volume or bind mount at /var/lib/registry." >&2
            return 1
        fi
    fi
    if ! registry_image_matches "$REGISTRY_IMAGE"; then
        docker pull "$REGISTRY_IMAGE"
        if ! registry_image_matches "$REGISTRY_IMAGE"; then
            echo "The registry image does not match the SHA-256 digest." >&2
            return 1
        fi
    fi
    if [ -n "$volume" ]; then
        docker rm -f registry >/dev/null
    fi
    docker run -d -p 127.0.0.1:5000:5000 --pull=never --restart=always --name registry \
        -v "${volume:+$volume:}/var/lib/registry" "$REGISTRY_IMAGE"
}

start_registry

cd "$POC"
for svc in $SERVICES; do
    docker build -f "components/services/${svc}/Dockerfile" \
        -t "localhost:5000/amisad/${svc}:latest" .
    docker push "localhost:5000/amisad/${svc}:latest"
    helm upgrade --install "$svc" "workloads/services/${svc}" \
        --namespace amisad --create-namespace \
        --set "image=localhost:5000/amisad/${svc}:latest"
done

kubectl -n amisad get deployments
echo "AmisAd POC skeletons deployed"
