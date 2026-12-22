#!/usr/bin/bash
# Bisect which running-Linux component makes USB-C charging flap.
# Phases are cumulative; each runs $DUR seconds and counts AC dropouts.
# Everything is restored on exit (including Ctrl-C).
set -uo pipefail
[ "$UID" -eq 0 ] || { echo "Run with sudo"; exit 1; }
DUR=${DUR:-120}
NHI="0000:c6:00.5 0000:c6:00.6"
AC=/sys/class/power_supply/ACAD/online
BAT=/sys/class/power_supply/BAT0

restore() {
  echo; echo "== restoring =="
  for d in $NHI; do
    [ -e /sys/bus/pci/drivers/thunderbolt/$d ] || echo "$d" > /sys/bus/pci/drivers/thunderbolt/bind 2>/dev/null
  done
  systemctl start powerstation.service 2>/dev/null
  modprobe ayaneo_ec 2>/dev/null
  echo "thunderbolt: $(ls /sys/bus/pci/drivers/thunderbolt | grep -c 0000)/2 bound," \
       "powerstation: $(systemctl is-active powerstation)," \
       "ayaneo_ec: $(lsmod | grep -q ^ayaneo_ec && echo loaded || echo MISSING)"
}
trap restore EXIT

watch_phase() {  # $1 = label
  local drops=0 ups=0 prev cur maxw=0 w
  prev=$(cat $AC)
  echo "-- $1 (${DUR}s, start AC=$prev)"
  for ((i = 0; i < DUR * 2; i++)); do
    cur=$(cat $AC)
    w=$(( $(cat $BAT/power_now) / 1000000 ))
    [ "$cur" = 1 ] && [ "$w" -gt "$maxw" ] && maxw=$w
    if [ "$cur" != "$prev" ]; then
      echo "   $(date +%T) AC=$cur $(cat $BAT/status) ${w}W"
      [ "$cur" = 0 ] && drops=$((drops + 1)) || ups=$((ups + 1))
      prev=$cur
    fi
    sleep 0.5
  done
  printf "   RESULT %-28s dropouts=%d  max charge seen=%dW  end AC=%s\n" "$1" "$drops" "$maxw" "$prev"
}

echo "Leave the charger plugged in and the device idle."
watch_phase "0 baseline"

modprobe -r ayaneo_ec && echo "unloaded ayaneo_ec" || echo "!! could not unload ayaneo_ec (in use?)"
watch_phase "1 -ayaneo_ec"

systemctl stop powerstation.service && echo "stopped powerstation"
watch_phase "2 -ayaneo_ec -powerstation"

for d in $NHI; do echo "$d" > /sys/bus/pci/drivers/thunderbolt/unbind 2>/dev/null && echo "unbound $d"; done
watch_phase "3 -ayaneo_ec -powerstation -usb4"
