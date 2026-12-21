#!/usr/bin/bash
# Read-only diagnostics: initramfs contents, TPM enrollment/SRK, audio driver errors.
[ "$UID" -eq 0 ] || { echo "Run with sudo"; exit 1; }
K=$(uname -r)
IMG=/usr/lib/modules/$K/initramfs.img

echo "== initramfs: $(du -h "$IMG" | cut -f1) compressed =="
lsinitrd "$IMG" 2>/dev/null | awk '$1 ~ /^-/ {
    n=$NF; sub(/^\.\//,"",n); split(n,p,"/")
    key=p[1]"/"p[2]"/"p[3]
    if (n ~ /^usr\/lib\/firmware\//) key="firmware/"p[4]
    if (n ~ /^usr\/lib\/modules\//)  key="modules/"p[5]"/"p[6]"/"p[7]
    s[key]+=$5; t+=$5 }
  END { for (k in s) printf "%8.1f MB  %s\n", s[k]/1048576, k; printf "%8.1f MB  TOTAL (uncompressed)\n", t/1048576 }' \
  | sort -rn | head -25

echo "== LUKS tokens =="
DEV=/dev/disk/by-uuid/e4e94c84-2c5e-4a92-a800-3bed7673128b
cryptsetup luksDump "$DEV" | sed -n '/^Tokens:/,/^Digests:/p' | grep -vE "^Digests"
echo -n "token uses persistent SRK: "
cryptsetup luksDump --dump-json-metadata "$DEV" 2>/dev/null | grep -q '"tpm2_srk"' && echo yes || echo no

echo "== TPM persistent handles =="
tpm2_getcap handles-persistent 2>&1
ls -l /var/lib/systemd/tpm2-srk-public-key.* 2>/dev/null || echo "(no systemd SRK files)"

echo "== TPM unseal timing this boot =="
journalctl -b -o short-monotonic --no-pager | grep -E "systemd-cryptsetup@|Unseal|tpm2" | grep -vE "skipped|Slice" | cut -c1-160

echo "== audio driver messages (errors/warnings) =="
journalctl -b -k --no-pager | grep -iE "aw87xxx.*(fail|err|timeout)|snd_hda.*(fail|err|timeout|spurious)|ALC269|azx_|hda-intel.*(fail|err)" | cut -c1-180 | head -20
