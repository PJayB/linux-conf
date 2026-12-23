#!/usr/bin/bash
# Boot/resume polish for phillipa (README §10). Idempotent.
# 1. Hide the GRUB menu: /boot/grub2/custom.cfg (bootupd's grub.cfg sources it last).
# 2. Splash during unlock/resume: karg plymouth.use-simpledrm (Plymouth draws on the firmware
#    framebuffer from ~1.4 s instead of waiting for amdgpu). Removes rd.driver.pre=amdgpu, which
#    made the text console print kernel messages before the splash.
# 3. Keep the splash on screen until gamescope draws (plymouth quit --retain-splash).
# 4. Install the 30 s lid-close grace (../lid-delay) if not already enabled.
# Also removes the earlier grub-mark-boot-ok service (useless with bootupd's grub.cfg).
# Undo: rm /boot/grub2/custom.cfg (remount /boot rw first)
#       rpm-ostree kargs --delete=plymouth.use-simpledrm
#       rm /etc/systemd/system/plymouth-quit.service.d/50-retain-splash.conf
set -euo pipefail
[ "$UID" -eq 0 ] || { echo "Run with sudo"; exit 1; }
cd "$(dirname "$0")"

if [ -e /etc/systemd/system/grub-mark-boot-ok.service ]; then
  echo "== removing grub-mark-boot-ok =="
  systemctl disable --now grub-mark-boot-ok.timer grub-mark-boot-ok.service 2>/dev/null || true
  rm -f /etc/systemd/system/grub-mark-boot-ok.{service,timer} /usr/local/bin/grub-mark-boot-ok
  systemctl daemon-reload
fi

echo "== 1. hide GRUB menu =="
if ! cmp -s custom.cfg /boot/grub2/custom.cfg; then
  ro=$(findmnt -no OPTIONS /boot | grep -qw ro && echo 1 || true)
  [ -n "$ro" ] && mount -o remount,rw /boot
  install -m 600 custom.cfg /boot/grub2/custom.cfg
  restorecon -F /boot/grub2/custom.cfg 2>/dev/null || true
  [ -n "$ro" ] && mount -o remount,ro /boot
fi
grep -q 'source $prefix/custom.cfg' /boot/grub2/grub.cfg && echo "custom.cfg installed and sourced" \
  || echo "!! grub.cfg doesn't source custom.cfg"

echo "== 2. kargs =="
args=()
rpm-ostree kargs | grep -qw rd.driver.pre=amdgpu && args+=(--delete=rd.driver.pre=amdgpu)
rpm-ostree kargs | grep -qw plymouth.use-simpledrm || args+=(--append=plymouth.use-simpledrm)
if [ ${#args[@]} -gt 0 ]; then rpm-ostree kargs "${args[@]}"; else echo "kargs already set"; fi

echo "== 3. retain splash until gamescope =="
install -D -m 644 plymouth-quit-retain.conf /etc/systemd/system/plymouth-quit.service.d/50-retain-splash.conf
restorecon -RF /etc/systemd/system/plymouth-quit.service.d
systemctl daemon-reload
systemctl cat plymouth-quit.service | grep ExecStart | tail -1

if [ -x ../lid-delay/install.sh ] && ! systemctl -q is-enabled lid-delay-hibernate 2>/dev/null; then
  echo "== 4. lid-close 30 s grace =="
  ../lid-delay/install.sh
fi
echo
echo "Done. Reboot (real reboot): GRUB should stay hidden; the splash should appear ~1 s after the"
echo "firmware logo. Tap Esc at power-on if you ever need the menu."
