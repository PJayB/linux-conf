#!/usr/bin/bash
# Hibernate-on-lid-close setup for Bazzite (btrfs-on-LUKS, SELinux enforcing)
set -euo pipefail
[ "$UID" -eq 0 ] || { echo "Run with sudo"; exit 1; }

SWAPDIR=/var/swap
SWAPFILE=$SWAPDIR/swapfile
SIZE=16g

echo "== 1. swap subvolume + file =="
if [ ! -d "$SWAPDIR" ]; then
  btrfs subvolume create "$SWAPDIR"
fi
# SELinux: label the directory/file as swapfile_t (persistent rule)
if ! semanage fcontext -l -C | grep -q "^$SWAPDIR"; then
  semanage fcontext -a -t swapfile_t "$SWAPDIR(/.*)?"
fi
if [ ! -f "$SWAPFILE" ]; then
  btrfs filesystem mkswapfile --size "$SIZE" "$SWAPFILE"
fi
restorecon -RF "$SWAPDIR"
ls -lZ "$SWAPFILE"

echo "== 2. fstab + activate (low priority; zram stays preferred) =="
if ! grep -q "^$SWAPFILE " /etc/fstab; then
  echo "$SWAPFILE none swap defaults,pri=0,nofail 0 0" >> /etc/fstab
fi
systemctl daemon-reload
swapon --show=NAME | grep -qx "$SWAPFILE" || swapon -p 0 "$SWAPFILE"
swapon --show

echo "== 3. lid close -> hibernate =="
mkdir -p /etc/systemd/logind.conf.d
cat > /etc/systemd/logind.conf.d/60-lid-hibernate.conf <<'EOF'
# Firmware lacks LPS0/amd_pmc, so s2idle leaves fan+screen on. Hibernate instead.
[Login]
HandleLidSwitch=hibernate
HandleLidSwitchExternalPower=hibernate
HandleLidSwitchDocked=ignore
EOF
systemctl reload systemd-logind
busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager HandleLidSwitch HandleLidSwitchExternalPower

echo "== 4. checks =="
echo -n "CanHibernate: "; busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanHibernate
echo -n "resume module in current initramfs: "
lsinitrd "/usr/lib/modules/$(uname -r)/initramfs.img" 2>/dev/null | grep -cE "systemd-hibernate-resume|resume" || true
echo "Done. Next: test with 'systemctl hibernate' with the lid open."
