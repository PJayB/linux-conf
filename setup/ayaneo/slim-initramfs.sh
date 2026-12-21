#!/usr/bin/bash
# Slim the Bazzite initramfs for an all-AMD handheld by omitting drivers (and their
# firmware) for hardware that isn't present. Keeps the image generic otherwise.
# Builds a *staged* deployment; verifies it; rolls back if essentials are missing.
set -euo pipefail
[ "$UID" -eq 0 ] || { echo "Run with sudo"; exit 1; }

CONF=/etc/dracut.conf.d/90-ayaneo-slim.conf
cat > "$CONF" <<'EOF'
# AYANEO Flip KB: all-AMD, NVMe. Omit drivers (+ their firmware) for absent hardware.
# NVIDIA / Intel GPUs (nouveau alone pulls ~100 MB of GSP firmware)
omit_drivers+=" nouveau nvidia nvidia_drm nvidia_modeset nvidia_uvm nvidia_peermem i915 xe ast mgag200 "
# Server/cluster filesystems
omit_drivers+=" xfs ocfs2 gfs2 cifs "
# Enterprise SCSI / RAID / FC / iSCSI HBAs
omit_drivers+=" lpfc qla2xxx qla4xxx mpt3sas mpi3mr megaraid_sas hpsa smartpqi aacraid pm80xx be2iscsi bnx2fc bnx2i qedf qedi "
EOF
echo "Wrote $CONF"

echo "== building new initramfs (takes a few minutes) =="
rpm-ostree initramfs --enable

K=$(uname -r)
# ostree files all have mtime 0, so locate the staged deployment via rpm-ostree.
DEP=$(rpm-ostree status --json | python3 -c 'import json,sys
d=[x for x in json.load(sys.stdin)["deployments"] if x.get("staged")]
print("%s.%s" % (d[0]["checksum"], d[0]["serial"]) if d else "")')
[ -n "$DEP" ] || { echo "!! No staged deployment found"; exit 1; }
NEW=/ostree/deploy/default/deploy/$DEP/usr/lib/modules/$K/initramfs.img
OLD=/usr/lib/modules/$K/initramfs.img
echo "old: $(du -h "$OLD" | cut -f1)   new: $(du -h "$NEW" | cut -f1)   ($NEW)"

echo "== verifying essentials in new image =="
LIST=$(lsinitrd "$NEW")
BUILTIN=/usr/lib/modules/$K/modules.builtin
fail=0
check() {  # $1 = pattern in initramfs, $2 = builtin module name (optional)
  if grep -qE "$1" <<<"$LIST"; then echo "  ok   $1"
  elif [ -n "${2:-}" ] && grep -q "/$2.ko" "$BUILTIN"; then echo "  ok   $2 (built-in)"
  else echo "  MISSING $1"; fail=1; fi
}
check '/nvme\.ko' nvme
check '/dm-crypt\.ko' dm-crypt
check '/btrfs\.ko' btrfs
check '/amdgpu\.ko' amdgpu
check 'firmware/amdgpu/'
check '/tpm_crb\.ko' tpm_crb
check 'libtss2-esys'
check 'systemd-cryptsetup'
check 'ostree-prepare-root'
check 'systemd-hibernate-resume'
if grep -qE '/(nouveau|i915|xe)\.ko|firmware/nvidia/' <<<"$LIST"; then
  echo "  WARN omitted drivers/firmware still present"
fi

if [ "$fail" -ne 0 ]; then
  echo "!! Verification failed — discarding staged deployment and reverting."
  rpm-ostree cleanup -p || true
  rpm-ostree initramfs --disable || true
  rpm-ostree cleanup -p || true
  rm -f "$CONF"
  exit 1
fi
echo "All essentials present. Reboot when ready (Esc at boot shows GRUB for rollback)."
