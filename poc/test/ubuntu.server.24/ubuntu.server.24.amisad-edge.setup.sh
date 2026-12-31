#!/bin/bash
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 42f32af5-d323-43ac-a15e-0cb36badcab5
# See https://yuruna.link/42010605-00c7
# --- REGION: Initialize environment
set -euo pipefail

if [ -r /etc/yuruna/host.env ]; then
    # shellcheck disable=SC1091
    . /etc/yuruna/host.env
fi
if [ -z "${YURUNA_HOST_SERVICE_IP:-}" ] || [ -z "${YURUNA_HOST_SERVICE_PORT:-}" ]; then
    echo "no host.env - cannot locate the host service" >&2
    exit 2
fi

echo "== boot-time IP reporter =="
# Sends the IP of this VM to the log-upload sink of the host service at each boot (and
# now). Thus the cluster VM finds the edge without DNS: GET /log/handoff/<hostname>.ip.txt
sudo tee /usr/local/lib/amisad-ip-report.sh >/dev/null <<'EOS'
#!/bin/bash
set -eu
for _ in $(seq 1 30); do
    # The two ends of this report can change during it. Each attempt reads
    # host.env again, because yuruna-host-locate updates it when the HOST gets a
    # new address. It also reads the address of THIS VM again, which the same
    # DHCP server can change. If they are read only before the loop, a retry
    # sends a previous value to a previous address.
    if [ -r /etc/yuruna/host.env ]; then
        . /etc/yuruna/host.env
    fi
    ip=$(hostname -I | awk '{print $1}')
    if [ -n "$ip" ] && [ -n "${YURUNA_HOST_SERVICE_IP:-}" ] && [ -n "${YURUNA_HOST_SERVICE_PORT:-}" ]; then
        curl -fsS --noproxy '*' --connect-timeout 5 --max-time 15 -X PUT --data "$ip" \
            "http://${YURUNA_HOST_SERVICE_IP}:${YURUNA_HOST_SERVICE_PORT}/log-upload/handoff/$(hostname).ip.txt" && exit 0
    fi
    sleep 5
done
exit 1
EOS
sudo chmod 755 /usr/local/lib/amisad-ip-report.sh

sudo tee /etc/systemd/system/amisad-ip-report.service >/dev/null <<'EOS'
# --- REGION: [Unit]
[Unit]
Description=Report this edge VM's IP to the Yuruna host service
Wants=network-online.target
After=network-online.target

# --- REGION: [Service]
[Service]
Type=oneshot
ExecStart=/usr/local/lib/amisad-ip-report.sh

# --- REGION: [Install]
[Install]
WantedBy=multi-user.target
EOS
sudo tee /etc/systemd/system/amisad-ip-report.timer >/dev/null <<'EOS'
# --- REGION: [Unit]
[Unit]
Description=Keep this edge VM's reported IP current

# --- REGION: [Timer]
[Timer]
# See https://yuruna.link/42010605-00c6
OnBootSec=45s
OnUnitActiveSec=30s
AccuracySec=5s

# --- REGION: [Install]
[Install]
WantedBy=timers.target
EOS
sudo systemctl daemon-reload
sudo systemctl enable amisad-ip-report.service amisad-ip-report.timer
sudo systemctl start amisad-ip-report.service
sudo systemctl start amisad-ip-report.timer

# A snapshot without writeback does not include the new IP-reporter units: see
# poc/test.md "Snapshot page-cache flush".
sync

echo "amisad edge setup complete"
