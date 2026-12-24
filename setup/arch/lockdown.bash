#!/bin/bash
# Basic hardening for a laptop that leaves the house. Idempotent; re-run freely.
#   - nftables: drop all unsolicited inbound traffic
#   - NetworkManager: per-network Wi-Fi MAC address, random MAC while scanning
#     (SSIDs passed as arguments keep the hardware MAC)
#   - systemd-boot: disable the boot-menu command-line editor
#   - sshd: stop and disable
#
# Usage: sudo lockdown.bash [SSID ...]
set -euo pipefail

die() { echo "$*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "Must be root."
( . /etc/os-release; [[ " $ID ${ID_LIKE:-} " == *" arch "* ]] ) || die "This script is for Arch-based distros only."

#
# Firewall
#
# Uses its own table instead of 'flush ruleset', so rules added by Docker,
# libvirt, Tailscale etc. survive a reload of nftables.service.
#
echo "Configuring nftables firewall..."
command -v nft &>/dev/null || pacman -S --needed --noconfirm nftables

if [[ -f /etc/nftables.conf ]] && ! grep -q 'table inet lockdown' /etc/nftables.conf; then
  cp /etc/nftables.conf "/etc/nftables.conf.bak.$(date +%Y%m%d%H%M%S)"
fi

cat > /etc/nftables.conf <<'EOF'
#!/usr/bin/nft -f
# Managed by linux-conf/setup/lockdown.bash. Default-deny inbound.

table inet lockdown
delete table inet lockdown

table inet lockdown {
  chain input {
    type filter hook input priority filter; policy drop;

    ct state established,related accept
    ct state invalid drop
    iif lo accept

    # ICMP: ping, path-MTU discovery, and IPv6 neighbour discovery/RA
    meta l4proto { icmp, ipv6-icmp } accept

    # DHCPv6 replies to our client
    ip6 saddr fe80::/10 udp sport 547 udp dport 546 accept

    # Add any deliberate exceptions here, e.g.:
    # tcp dport 22 accept
  }
}
EOF

nft -c -f /etc/nftables.conf
systemctl enable nftables.service
systemctl restart nftables.service

#
# Wi-Fi MAC randomisation
#
# 'stable' = a different MAC per network, constant for that network, so
# captive portals and DHCP leases still work. Ethernet is left alone.
#
if [[ -d /etc/NetworkManager ]]; then
  echo "Configuring NetworkManager MAC randomisation..."
  mkdir -p /etc/NetworkManager/conf.d
  cat > /etc/NetworkManager/conf.d/50-mac-randomize.conf <<'EOF'
# Managed by linux-conf/setup/lockdown.bash
[device-mac-randomization]
wifi.scan-rand-mac-address=yes

[connection-mac-randomization]
wifi.cloned-mac-address=stable
EOF
  systemctl reload NetworkManager.service 2>/dev/null || true
  echo "  (takes effect the next time each Wi-Fi network connects)"

  # SSIDs given as arguments keep the real hardware MAC (e.g. home network
  # with a DHCP reservation). Per-connection settings override the default.
  for ssid in "$@"; do
    found=0
    while IFS=: read -r uuid type; do
      [[ $type == 802-11-wireless ]] || continue
      [[ $(nmcli -g 802-11-wireless.ssid connection show "$uuid") == "$ssid" ]] || continue
      nmcli connection modify "$uuid" 802-11-wireless.cloned-mac-address permanent
      echo "  '$ssid': keeping hardware MAC"
      found=1
    done < <(nmcli -t -f UUID,TYPE connection show)
    (( found )) || echo "  '$ssid': no saved connection with that SSID; skipped" >&2
  done
fi

#
# systemd-boot: no editing the kernel command line from the menu
#
LOADER_CONF=""
for p in /boot/loader/loader.conf /efi/loader/loader.conf /boot/efi/loader/loader.conf; do
  [[ -f $p ]] && { LOADER_CONF=$p; break; }
done
if [[ -n $LOADER_CONF ]]; then
  echo "Disabling boot-menu editor in $LOADER_CONF..."
  if grep -qE '^\s*editor\b' "$LOADER_CONF"; then
    sed -i -E 's/^\s*editor\b.*/editor no/' "$LOADER_CONF"
  else
    echo "editor no" >> "$LOADER_CONF"
  fi
else
  echo "No systemd-boot loader.conf found; skipping boot editor."
fi

#
# sshd
#
echo "Disabling sshd..."
for unit in sshd.service sshd.socket; do
  if systemctl list-unit-files "$unit" &>/dev/null; then
    systemctl disable --now "$unit" 2>/dev/null || true
  fi
done

#
# Report
#
echo
echo "== Inbound listeners (should be loopback or ephemeral app sockets) =="
ss -tulnH | awk '{print $1, $5}' | sort -u
echo
echo "Done. Still manual: BIOS admin password + disable USB boot."
