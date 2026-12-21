#!/usr/bin/bash
# Install the Gaming Mode Mute/Brightness key handler as a system service.
set -euo pipefail
[ "$UID" -eq 0 ] || { echo "Run with sudo"; exit 1; }
HERE=$(dirname "$(readlink -f "$0")")
install -m 0755 "$HERE/ayaneo-fnkeys.py" /usr/local/bin/ayaneo-fnkeys
install -m 0644 "$HERE/ayaneo-fnkeys.service" /etc/systemd/system/ayaneo-fnkeys.service
restorecon -F /usr/local/bin/ayaneo-fnkeys /etc/systemd/system/ayaneo-fnkeys.service
systemctl daemon-reload
systemctl enable --now ayaneo-fnkeys.service
sleep 1
systemctl --no-pager status ayaneo-fnkeys.service | head -8
