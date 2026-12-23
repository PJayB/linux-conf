#!/usr/bin/bash
# Charging-flap evidence capture (README §8, cross-check items 2-4). Read-only.
#  1. confirms no UCSI device/driver
#  2. dumps + decompiles the ACPI tables (acpidump/iasl ship with Bazzite)
#  3. for $DUR s, in parallel:
#     a. samples the EC RAM window every 0.25 s -> ec.csv (for ec-analyze.py). The firmware's AML
#        reads EC registers (ECWR = AC bit, CHGR, B1ST...) through this SystemMemory window at
#        0xFE800400 (DSDT EC0.ECF2), so /dev/mem byte reads see what ACPI sees. Read-only.
#        (Bazzite's kernel has no CONFIG_ACPI_EC_DEBUGFS, so ec_sys isn't an option.)
#     b. turns on dynamic debug for drivers/acpi/ec.c -> ec-trace.log (for ec-trace-analyze.py):
#        logs EC query events (_Q0A = AC change, _Q0B = battery...) with "ECCAP AC=n" markers.
# Leave the charger plugged in and the device idle while it runs.
# Output: ~/ec-capture/ (owned by the invoking user). Copy back with scp -r.
set -uo pipefail
[ "$UID" -eq 0 ] || { echo "Run with sudo"; exit 1; }
DUR=${DUR:-120}
OWNER=${SUDO_USER:-pete}
OUT=$(getent passwd "$OWNER" | cut -d: -f6)/ec-capture
DDC=/sys/kernel/debug/dynamic_debug/control
PS=/sys/class/power_supply
rm -rf "$OUT"; mkdir -p "$OUT/acpi"

dmesg_pid= ram_pid=
restore() {
  [ -n "$ram_pid" ] && kill "$ram_pid" 2>/dev/null
  [ -w "$DDC" ] && echo 'file drivers/acpi/ec.c -p' > "$DDC" 2>/dev/null && echo "EC debug off"
  [ -n "$dmesg_pid" ] && kill "$dmesg_pid" 2>/dev/null
  chown -R "$OWNER": "$OUT"
}
trap restore EXIT

echo "== 1. UCSI =="
{
  echo "ucsi modules loaded: $(lsmod | grep -ci ucsi)"
  echo "UCSI ACPI devices (PNP0CA0/USBC000): $(grep -liE 'PNP0CA0|USBC000' /sys/bus/acpi/devices/*/hid 2>/dev/null | wc -l)"
  echo "/sys/class/typec: $(ls /sys/class/typec 2>/dev/null | wc -l) entries"
  echo "BIOS: $(cat /sys/class/dmi/id/bios_version) $(cat /sys/class/dmi/id/bios_date)"
  echo "kernel: $(uname -r)"
} | tee "$OUT/info.txt"

echo "== 2. ACPI tables =="
( cd "$OUT/acpi" && acpidump -b >/dev/null && iasl -e ssdt*.dat -d dsdt.dat >/dev/null 2>&1
  for f in ssdt*.dat; do iasl -e dsdt.dat -d "$f" >/dev/null 2>&1; done )
echo "$(ls "$OUT"/acpi/*.dat | wc -l) tables, $(ls "$OUT"/acpi/*.dsl 2>/dev/null | wc -l) decompiled"

echo "== 3. EC transaction trace (${DUR}s) =="
mountpoint -q /sys/kernel/debug || mount -t debugfs none /sys/kernel/debug
[ -w "$DDC" ] || { echo "!! no dynamic debug control"; exit 1; }
[ "$(cat $PS/ACAD/online)" = 1 ] || echo "note: AC currently offline; make sure the charger is plugged in"
grep -c 'drivers/acpi/ec.c' "$DDC" | xargs echo "EC debug callsites:"
dmesg -w --time-format iso > "$OUT/ec-trace.log" 2>&1 & dmesg_pid=$!
python3 -I - "$OUT/ec.csv" "$DUR" <<'PY' & ram_pid=$!
import mmap, os, sys, time
BASE, OFF, N = 0xFE800000, 0x400, 0x100
PS = "/sys/class/power_supply/"
rd = lambda p: open(PS + p).read().strip()
try:
    fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
    m = mmap.mmap(fd, mmap.PAGESIZE, mmap.MAP_SHARED, mmap.PROT_READ, offset=BASE)
except OSError as e:
    sys.exit(f"!! EC RAM via /dev/mem not readable: {e}")
with open(sys.argv[1], "w") as f:
    f.write("t,ac,status,power_uW,ec_hex\n")
    end = time.monotonic() + float(sys.argv[2])
    while time.monotonic() < end:
        b = bytes(m[OFF + i] for i in range(N))   # single-byte reads, like the AML's ByteAcc
        f.write(f"{time.strftime('%T')}.{int(time.time()*1000)%1000:03d},{rd('ACAD/online')},"
                f"{rd('BAT0/status')},{rd('BAT0/power_now')},{b.hex()}\n")
        time.sleep(0.25)
PY
sleep 1
echo 'file drivers/acpi/ec.c +p' > "$DDC"
end=$((SECONDS + DUR)); prev_ac=; drops=0
while [ $SECONDS -lt $end ]; do
  ac=$(cat $PS/ACAD/online)
  if [ "$ac" != "$prev_ac" ]; then
    echo "ECCAP AC=$ac $(cat $PS/BAT0/status) $(( $(cat $PS/BAT0/power_now) / 1000000 ))W" > /dev/kmsg
    echo "   $(date +%T) AC=$ac"
    [ "$ac" = 0 ] && [ -n "$prev_ac" ] && drops=$((drops + 1))
    prev_ac=$ac
  fi
  sleep 0.2
done
echo 'file drivers/acpi/ec.c -p' > "$DDC"
sleep 1
wait "$ram_pid"; ram_pid=
echo "$drops dropouts; $(($(wc -l < "$OUT/ec.csv" 2>/dev/null || echo 1) - 1)) EC RAM samples;" \
     "$(grep -c 'ACPI: EC:' "$OUT/ec-trace.log") EC debug lines"
echo "Copy back: scp -r $OWNER@<ip>:~/ec-capture ."
