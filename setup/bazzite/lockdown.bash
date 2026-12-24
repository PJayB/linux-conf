#!/bin/bash
# SSH hardening for a Bazzite Steam machine that stays at home. Idempotent;
# re-run freely.
#   - public keys only, no root login
#   - logins only from the addresses in ALLOWED_FROM
#
# The firewall is deliberately left alone so that games are never affected.
# This means other machines can still reach port 22, but can't log in.
#
# Usage: sudo lockdown.bash
# Undo:  sudo rm /etc/ssh/sshd_config.d/10-lockdown.conf && sudo systemctl reload sshd
set -euo pipefail

die() { echo "$*" >&2; exit 1; }

ALLOWED_FROM=(192.168.4.20{1..7})
SSHD_CONF=/etc/ssh/sshd_config.d/10-lockdown.conf

[[ $EUID -eq 0 ]] || die "Must be root."
( . /etc/os-release; [[ " $ID ${ID_LIKE:-} " == *" bazzite "* ]] ) || die "This script is for Bazzite only."

# Check this before changing anything: without a key, key-only SSH is a lockout.
LOGIN_USER=${SUDO_USER:-}
[[ -n $LOGIN_USER && $LOGIN_USER != root ]] || die "Run this with sudo from the account you SSH in as."
KEYS=$(getent passwd "$LOGIN_USER" | cut -d: -f6)/.ssh/authorized_keys
ssh-keygen -lf "$KEYS" &>/dev/null || die "No valid SSH keys in $KEYS; add one first (ssh-copy-id)."

# sshd keeps the first value it reads, so this must sort before 50-redhat.conf.
# IPv4 only, because the allowed addresses are: clients that try IPv6 first
# then fall back to IPv4 instead of being refused.
echo "Restricting sshd..."
cat > "$SSHD_CONF" <<EOF
# Managed by linux-conf/setup/bazzite/lockdown.bash
AddressFamily inet
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
GSSAPIAuthentication no
PermitRootLogin no
AllowUsers ${ALLOWED_FROM[*]/#/*@}
EOF
chmod 600 "$SSHD_CONF"

if ! sshd -t; then
  rm -f "$SSHD_CONF"
  die "sshd rejected the config; removed $SSHD_CONF."
fi

# Confirm nothing in the main config overrides us. Keyword case varies between
# OpenSSH versions.
effective=$(sshd -T)
wanted=("addressfamily inet" "pubkeyauthentication yes" "passwordauthentication no"
        "kbdinteractiveauthentication no" "permitrootlogin no")
for ip in "${ALLOWED_FROM[@]}"; do wanted+=("allowusers *@$ip"); done
for want in "${wanted[@]}"; do
  grep -qixF "$want" <<<"$effective" ||
    die "sshd isn't using '$want'; check /etc/ssh/sshd_config. sshd was not reloaded."
done
systemctl try-reload-or-restart sshd.service

echo "Done. SSH logins need a key and one of: ${ALLOWED_FROM[*]}"
echo "Keep this session open and check that a new SSH login works."
