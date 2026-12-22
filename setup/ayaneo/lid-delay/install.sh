#!/usr/bin/bash
set -euo pipefail
[ "$UID" -eq 0 ] || { echo "Run with sudo"; exit 1; }
cd "$(dirname "$0")"
install -m 755 lid-delay-hibernate /usr/local/bin/lid-delay-hibernate
install -m 644 lid-delay-hibernate.service /etc/systemd/system/
restorecon -F /usr/local/bin/lid-delay-hibernate /etc/systemd/system/lid-delay-hibernate.service
systemctl daemon-reload
systemctl enable --now lid-delay-hibernate.service
sleep 2
systemctl --no-pager status lid-delay-hibernate.service | head -5
systemd-inhibit --list --no-pager | grep -E "WHO|lid-delay"
echo "Test: close lid <30s and reopen (should stay awake), then close >30s (should hibernate)."
echo "Log: journalctl -u lid-delay-hibernate -f"
