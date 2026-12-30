#!/bin/bash
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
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

# --- REGION: registry_image_matches
registry_image_matches() {
    docker image inspect -f '{{range .RepoDigests}}{{println .}}{{end}}' "$1" 2>/dev/null |
        cut -s -d '@' -f 2 | grep -Fx "$REGISTRY_DIGEST" >/dev/null
}

# --- REGION: Registry readiness and recovery
# A proxy or a redirect can give HTTP 200 when the local registry is not in operation.
registry_ready() {
    local attempt code
    for ((attempt=1; attempt<=10; attempt++)); do
        if code=$(curl -q --noproxy '*' --max-time 2 -s -o /dev/null -w '%{http_code}' http://127.0.0.1:5000/v2/) && [ "$code" = 200 ]; then
            return 0
        fi
        if [ "$attempt" -lt 10 ]; then sleep 1; fi
    done
    echo "The local registry did not return HTTP 200 for /v2/." >&2
    return 1
}

restore_registry() {
    local candidate="$1" previous="$2" saved="$3" running="$4" binding="$5"
    if [ -n "$previous" ]; then
        docker rm -f "$candidate" >/dev/null || return 1
    else
        docker rm -fv "$candidate" >/dev/null || return 1
    fi
    if [ "$saved" = true ]; then
        docker rename "$previous" registry || return 1
        # Do not start a container that can publish the registry on a different interface.
        if [ "$binding" != "127.0.0.1:5000 " ]; then
            echo "The script does not restart the previous registry. Check its ports before a manual start." >&2
            echo "Docker can start the registry automatically when the daemon starts again." >&2
        elif [ "$running" = true ]; then
            docker start "$previous" >/dev/null || return 1
        fi
    fi
}

# Keep the previous container until the new one can serve requests.
# The subshell limits the recovery trap to this operation.
activate_registry() (
    local candidate="$1" previous="$2" binding="$3" saved=false running=false image_id
    trap 'restore_registry "$candidate" "$previous" "$saved" "$running" "$binding" || echo "Cannot complete registry recovery." >&2' EXIT

    # A different process can change the image tag after the download.
    image_id=$(docker inspect -f '{{.Image}}' "$candidate") || return 1
    registry_image_matches "$image_id" || return 1
    if [ -n "$previous" ]; then
        # The operator can replace or stop the registry during the download.
        if [ "$(docker inspect -f '{{.Id}}' registry)" != "$previous" ]; then
            echo "The registry container changed. The installation stopped." >&2
            return 1
        fi
        docker rename "$previous" registry-previous || return 1
        saved=true
        running=$(docker inspect -f '{{.State.Running}}' "$previous") || return 1
        docker stop "$previous" >/dev/null || return 1
    fi
    docker rename "$candidate" registry || return 1
    docker start "$candidate" >/dev/null || return 1
    registry_ready || return 1
    trap - EXIT
    if [ "$saved" = true ]; then docker rm "$previous" >/dev/null; fi
)

# --- REGION: Start local registry
start_registry() {
    local binding="" image volume="" running candidate previous
    if previous=$(docker inspect --type container -f '{{.Id}}' registry 2>/dev/null); then
        binding=$(docker inspect -f '{{if and (ne .HostConfig.NetworkMode "host") (not .HostConfig.PublishAllPorts) (eq (len .HostConfig.PortBindings) 1)}}{{range (index .HostConfig.PortBindings "5000/tcp")}}{{.HostIp}}:{{.HostPort}} {{end}}{{end}}' "$previous")
        image=$(docker inspect -f '{{.Image}}' "$previous")
        if [ "$binding" = "127.0.0.1:5000 " ] && registry_image_matches "$image"; then
            running=$(docker inspect -f '{{.State.Running}}' "$previous")
            if docker start "$previous" && registry_ready; then return 0; fi
            if [ "$running" = false ]; then docker stop "$previous" >/dev/null; fi
            return 1
        fi
        # Distribution 3 can read the image data in the Distribution 2 volume.
        volume=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/var/lib/registry"}}{{if eq .Type "volume"}}{{.Name}}{{else if eq .Type "bind"}}{{.Source}}{{end}}{{end}}{{end}}' "$previous")
        if [ -z "$volume" ]; then
            echo "Cannot replace the registry. No volume or bind mount at /var/lib/registry." >&2
            return 1
        fi
    fi
    if ! registry_image_matches "$REGISTRY_IMAGE"; then
        # The image index can change for the same release tag. Use the digest for
        # the download. Keep the tag for the local container.
        docker pull "registry@$REGISTRY_DIGEST"
        docker tag "registry@$REGISTRY_DIGEST" "$REGISTRY_IMAGE"
        if ! registry_image_matches "$REGISTRY_IMAGE"; then
            echo "The registry image does not match the SHA-256 digest." >&2
            return 1
        fi
    fi
    candidate=$(docker create -p 127.0.0.1:5000:5000 --pull=never --restart=always \
        -v "${volume:+$volume:}/var/lib/registry" "$REGISTRY_IMAGE")
    activate_registry "$candidate" "$previous" "$binding"
}

start_registry

# --- REGION: Build and deploy services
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
