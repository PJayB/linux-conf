#!/usr/bin/bash
# Faster hibernate resume: smaller image + lz4 compression; report GRUB timeout.
set -euo pipefail
[ "$UID" -eq 0 ] || { echo "Run with sudo"; exit 1; }

echo "== hibernate tuning (persistent via tmpfiles) =="
cat > /etc/tmpfiles.d/hibernate-tuning.conf <<'EOF'
# Minimal hibernation image: drop page cache before snapshot (smaller write/read)
w /sys/power/image_size - - - - 0
# lz4 decompresses faster than the default lzo. The image header records the
# algorithm, so the resuming kernel needs no matching boot parameter.
w /sys/module/hibernate/parameters/compressor - - - - lz4
EOF
systemd-tmpfiles --create /etc/tmpfiles.d/hibernate-tuning.conf
echo "image_size=$(cat /sys/power/image_size)  compressor=$(cat /sys/module/hibernate/parameters/compressor)"

echo "== GRUB timeout (read-only report) =="
grub2-editenv - list 2>/dev/null | grep -E "menu_auto_hide|boot_success|boot_indeterminate" || echo "(no auto-hide vars in grubenv)"
grep -nE "timeout|menu_auto_hide|timeout_style" /boot/grub2/grub.cfg | head -20
grep -hE "^GRUB_TIMEOUT|^GRUB_TIMEOUT_STYLE" /etc/default/grub 2>/dev/null || true
echo "Done."
