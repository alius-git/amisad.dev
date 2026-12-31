#!/bin/bash
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 42cdea5e-5625-48dd-8d2b-9fef9861e44b
# See https://yuruna.link/42010605-00c5
# --- REGION: Initialize environment
set -euo pipefail

REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)
if [ -z "$REAL_HOME" ]; then
    echo "ERROR: no home directory found for guest user ${REAL_USER}." >&2
    exit 1
fi

echo "== non-admin demo users (maya, elena, tom, priya, marcel, kai, pat, alex, sam, dana, ingrid) =="
for u in maya elena tom priya marcel kai pat alex sam dana ingrid; do
    if ! id -u "$u" >/dev/null 2>&1; then
        sudo adduser --disabled-password --gecos "" "$u"
    fi
done
# The accounts are NOT in sudoers. The passwords come from the sensitive step.

echo "== core->edge demo SSH keypair for the admin (made here, the private key stays on this VM) =="
SSH_DIR="$REAL_HOME/.ssh"
DEMO_KEY="$SSH_DIR/amisad-demo-key"
mkdir -p "$SSH_DIR"
chmod 700 "$SSH_DIR"
# A key that parses with an empty passphrase stays: it is possible that the
# edges authorize it. All other keys (missing, truncated, passphrase-protected)
# are replaced, together with the .pub.
if [ -f "$DEMO_KEY" ] && ssh-keygen -y -P '' -f "$DEMO_KEY" >/dev/null 2>&1; then
    echo "keeping the existing demo key"
else
    rm -f "$DEMO_KEY" "$DEMO_KEY.pub"
    ssh-keygen -q -t ed25519 -N '' -C 'amisad-demo' -f "$DEMO_KEY"
fi
# The .pub always comes from the private key. Thus a previous or hand-edited
# copy cannot disagree with the key. With the comment field (amisad-demo),
# authorized_keys of an edge replaces this key and does not collect previous
# ones.
ssh-keygen -y -P '' -f "$DEMO_KEY" > "$DEMO_KEY.pub"
chmod 600 "$DEMO_KEY"
chmod 644 "$DEMO_KEY.pub"
chown -R "$REAL_USER:$REAL_USER" "$SSH_DIR"
echo "demo key fingerprint: $(ssh-keygen -lf "$DEMO_KEY.pub")"

echo "AmisAd cluster VM demo users provisioned"
