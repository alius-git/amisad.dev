#!/bin/bash
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 422f9d39-9a89-4cab-bf15-8f0033037d9f
# See https://yuruna.link/42010605-00cc
# --- REGION: Initialize environment
set -euo pipefail

REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)
if [ -z "$REAL_HOME" ]; then
    echo "ERROR: no home directory found for guest user ${REAL_USER}." >&2
    exit 1
fi
. "$REAL_HOME/.cargo/env"

# --- REGION: Load retry helpers
# See https://yuruna.link/4220a755-0003
# fetch-and-execute.sh exports these functions. A direct run loads them from the
# library of the guest. Without that library, each command runs one time.
if ! declare -F apt_retry >/dev/null 2>&1 && [ -r /usr/local/lib/yuruna/yuruna-retry.sh ]; then
    # shellcheck disable=SC1091
    . /usr/local/lib/yuruna/yuruna-retry.sh
fi
if ! declare -F apt_retry >/dev/null 2>&1; then
    apt_retry() { "$@"; }
fi

echo "== obtain project tree (lab: host-served tarball of amisad.dev HEAD) =="
if [ -r /etc/yuruna/host.env ]; then
    # shellcheck disable=SC1091
    . /etc/yuruna/host.env
fi
if [ -z "${YURUNA_HOST_SERVICE_IP:-}" ] || [ -z "${YURUNA_HOST_SERVICE_PORT:-}" ]; then
    echo "no host.env - cannot locate the host service" >&2
    exit 2
fi

# --- REGION: amisad_host_fetch
# See https://yuruna.link/4220a755-004d
amisad_host_fetch() {
    local dest="$1" path="$2" attempt
    for attempt in 1 2; do
        if [ "$attempt" -eq 2 ] && [ -x /usr/local/lib/yuruna/yuruna-host-locate.sh ]; then
            /usr/local/lib/yuruna/yuruna-host-locate.sh >/dev/null || return 1
        fi
        if [ -r /etc/yuruna/host.env ]; then
            # shellcheck disable=SC1091
            . /etc/yuruna/host.env
        fi
        if [ -n "${YURUNA_HOST_SERVICE_IP:-}" ] && [ -n "${YURUNA_HOST_SERVICE_PORT:-}" ] && \
           wget --no-proxy --timeout=30 --tries=2 -qO "$dest" \
                "http://${YURUNA_HOST_SERVICE_IP}:${YURUNA_HOST_SERVICE_PORT}/${path}"; then
            return 0
        fi
        if [ "$attempt" -eq 1 ]; then
            echo "host fetch of '${path}' failed. The script finds the host coordinates again and retries." >&2
        fi
    done
    return 1
}

# --- REGION: amisad_sha256
# See https://yuruna.link/42010605-00cb
amisad_sha256() { # <file> -> its SHA-256 on stdout, lowercase hex
    local file="$1" out
    out=$(sha256sum "$file" 2>/dev/null) || out=$(shasum -a 256 "$file" 2>/dev/null) || return 1
    printf '%s' "${out%% *}" | tr 'A-F' 'a-f'
}

# --- REGION: amisad_verify_download
# amisad_verify_download <file> <expected sha256> <label> <variable name>
#
# Returns 0 if the bytes match (or if the digest is missing and the override is
# set). If not, it returns 1 and deletes the download to prevent its reuse.
amisad_verify_download() {
    local file="$1" expected="${2:-}" label="$3" variable="$4" actual
    if [ -z "$expected" ]; then
        if [ "${AMISAD_ALLOW_UNVERIFIED:-}" = "1" ]; then
            {
                echo ""
                echo "!! UNVERIFIED DOWNLOAD (AMISAD_ALLOW_UNVERIFIED=1)"
                echo "!!   input:  ${label}"
                echo "!!   cause:  ${variable} is empty. Thus there is no proof that this is the file from the host"
                echo "!!   effect: the script uses the download without a check. This override is for manual runs."
                echo "!!           A sequence does not set it."
                echo ""
            } >&2
            return 0
        fi
        rm -f -- "$file"
        {
            echo ""
            echo "!! DOWNLOAD NOT VERIFIED -- refusing to use ${label}"
            echo "!!   cause:  ${variable} is empty. The sequence puts the expected SHA-256 in the launch"
            echo "!!           command of this script. If it is empty, the host did not calculate it (see the"
            echo "!!           digest warning in the host log), or a person started this script."
            echo "!!   by hand: set ${variable}=<sha256>, or AMISAD_ALLOW_UNVERIFIED=1 to use the download"
            echo "!!           without verification (the script shows a warning banner)."
            echo ""
        } >&2
        return 1
    fi
    if [ "${#expected}" -ne 64 ] || [ -n "${expected//[0-9A-Fa-f]/}" ]; then
        rm -f -- "$file"
        echo "!! DOWNLOAD NOT VERIFIED -- ${variable} is not a SHA-256 (64 hex characters): ${expected}" >&2
        return 1
    fi
    expected=$(printf '%s' "$expected" | tr 'A-F' 'a-f')
    actual=$(amisad_sha256 "$file") || actual=''
    if [ "$actual" = "$expected" ]; then
        echo "  integrity: sha256 verified (${label})"
        return 0
    fi
    rm -f -- "$file"
    {
        echo ""
        echo "!! INTEGRITY MISMATCH -- refusing to use ${label}"
        echo "!!   expected: ${expected}"
        echo "!!   actual:   ${actual:-<unreadable>}"
        echo "!!   The download was deleted. Either the bytes changed after the host hashed them (the"
        echo "!!   clone moved, or something on the path answered instead of the host service) or"
        echo "!!   the host and this guest disagree about which input this is."
        echo ""
    } >&2
    return 1
}
# End download verification

# Downloads go to a private directory (mode 0700), not directly to /tmp. In
# /tmp, a different local user can replace a file between its digest check and
# its use.
AMISAD_WORK=$(mktemp -d "${TMPDIR:-/tmp}/amisad-fetch.XXXXXX")
trap 'rm -rf -- "$AMISAD_WORK"' EXIT

# Why this endpoint (and not /yuruna-repo/*): see poc/test.md "Repo delivery".
# The previous tree is replaced only after the new archive verified.
amisad_host_fetch "$AMISAD_WORK/project-poc.tar.gz" "yuruna-project-archive.tar.gz?nocache=${RANDOM}"
amisad_verify_download "$AMISAD_WORK/project-poc.tar.gz" "${AMISAD_PROJECT_ARCHIVE_SHA256:-}" \
    "the project archive (yuruna-project-archive.tar.gz)" AMISAD_PROJECT_ARCHIVE_SHA256 || exit 7
rm -rf "$REAL_HOME/amisad.dev"
mkdir -p "$REAL_HOME/amisad.dev"
tar -xzf "$AMISAD_WORK/project-poc.tar.gz" -C "$REAL_HOME/amisad.dev"
rm -f "$AMISAD_WORK/project-poc.tar.gz"

POC="$REAL_HOME/amisad.dev/poc"
cd "$POC"

echo "== stash reachability (fail fast, before the ~20-min build) =="
# See https://yuruna.link/42010605-00ca
if [ -z "${STASH_HOST:-}" ]; then
    echo "STASH_HOST is empty. The sequence supplies it from \${ext:stash-service.ResolveStashServiceAddress(...)}, and the warm-up of the cycle publishes the address after its check. The script cannot upload the binaries, thus it stops before the build." >&2
    exit 3
fi
curl -fsS --noproxy '*' --connect-timeout 20 "http://${STASH_HOST}/healthz" >/dev/null || {
    echo "STASH UNREACHABLE at http://${STASH_HOST} - cannot upload the binaries, thus the script stops before the build." >&2
    exit 3
}

echo "== build (bazel gate, cargo fallback ONLY on registry TLS trust) =="
# The lab caching proxy intercepts HTTPS with a CA that is not in the bundled
# JVM truststore of Bazel (PKIX on bcr.bazel.build/crates.io). Only THAT
# failure can fall back to cargo. All other bazel failures (incorrect
# MODULE.bazel, lock out of sync, MSRV) must stop the script, because this
# gate also examines the crate_universe wiring.
apt_retry sudo apt-get install -y ca-certificates-java >/dev/null || {
    echo "The script cannot install ca-certificates-java. Bazel uses the certificate store that this package makes." >&2
    exit 5
}
BAZEL_LOG=/tmp/bazel-gate.log
: > "$BAZEL_LOG"
if bazel --host_jvm_args=-Djavax.net.ssl.trustStore=/etc/ssl/certs/java/cacerts build //... >"$BAZEL_LOG" 2>&1; then
    echo "bazel gate: PASS"
elif grep -qE 'PKIX|trustAnchors|SSLHandshake' "$BAZEL_LOG"; then
    echo "WARNING: bazel gate skipped (registry TLS trust). The script uses cargo build"
else
    echo "bazel gate FAILED for a non-TLS reason. Last 40 lines:" >&2
    tail -40 "$BAZEL_LOG" >&2
    exit 5
fi

echo "== test + release build (produces all 12 binaries) =="
cargo test --workspace
cargo build --release --workspace

echo "== pack binaries =="
BINS="seller-svc resource-svc ads-svc insights-svc platform-svc audit-svc connect-svc fabric-coordinator identity-mock ledger-svc slice-runtime buyer-client"
# Label amisad-<arch>-binaries: see poc/test.md "Stash artifact naming".
ARCH=$(uname -m)
TARBALL="/tmp/amisad-${ARCH}-binaries.tgz"
# shellcheck disable=SC2086
tar czf "$TARBALL" -C target/release $BINS
ls -l "$TARBALL"
# The stash sink truncates each file at 100 MB without a message (exits 0), and
# only a gunzip error on amisad-core shows this. Thus stop with an error here.
SZ=$(stat -c%s "$TARBALL")
if [ "$SZ" -ge 104857600 ]; then
    echo "binaries tarball ${SZ}B is larger than the stash limit of 100MB for each file. Strip the binaries or split the tarball." >&2
    exit 4
fi

echo "== upload binaries to the stash service =="
# See https://yuruna.link/42010605-00c9
SCP_LOG=/tmp/scp-upload.log
SCP_ATTEMPTS=3
SCP_BACKOFF=5
scp_try=1
scp_rc=0
while [ "$scp_try" -le "$SCP_ATTEMPTS" ]; do
    echo "scp upload attempt ${scp_try}/${SCP_ATTEMPTS}: ${TARBALL} -> amisad-poc@${STASH_HOST}"
    scp_rc=0
    scp -O -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=20 \
        "$TARBALL" "amisad-poc@${STASH_HOST}:/amisad/amisad-${ARCH}-binaries.tgz" \
        2>"$SCP_LOG" || scp_rc=$?
    if [ "$scp_rc" -eq 0 ]; then
        break
    fi
    echo "scp upload attempt ${scp_try}/${SCP_ATTEMPTS} failed (rc=${scp_rc}). Output of scp:" >&2
    sed 's/^/    /' "$SCP_LOG" >&2
    if [ "$scp_try" -lt "$SCP_ATTEMPTS" ]; then
        echo "scp upload: retrying in ${SCP_BACKOFF}s" >&2
        sleep "$SCP_BACKOFF"
    fi
    scp_try=$((scp_try + 1))
done
if [ "$scp_rc" -ne 0 ]; then
    echo "scp upload failed after ${SCP_ATTEMPTS} attempts. The binaries are not on stash ${STASH_HOST}, and amisad-core has no binaries to deploy." >&2
    exit 6
fi
echo "uploaded amisad-${ARCH}-binaries.tgz to stash ${STASH_HOST} (label amisad-poc)"

echo "amisad-build COMPILE+UPLOAD PASSED"
