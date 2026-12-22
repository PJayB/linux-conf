#!/usr/bin/bash
# Follow-up: isolate the USB4 (thunderbolt) driver's effect on USB-C charging flaps.
#  A: driver bound, USB4 router runtime PM disabled   (cheap fix if it works)
#  B: driver unbound                                  (blacklist fix if it works)
# Everything is restored on exit (including Ctrl-C).
set -uo pipefail
[ "$UID" -eq 0 ] || { echo "Run with sudo"; exit 1; }
DUR_A=${DUR_A:-180}
DUR_B=${DUR_B:-300}
NHI="0000:c6:00.5 0000:c6:00.6"
AC=/sys/class/power_supply/ACAD/online
BAT=/sys/class/power_supply/BAT0

restore() {
  echo; echo "== restoring =="
  for d in $NHI; do
    [ -e /sys/bus/pci/drivers/thunderbolt/$d ] || echo "$d" > /sys/bus/pci/drivers/thunderbolt/bind 2>/dev/null
  done
  sleep 2
  for r in /sys/bus/thunderbolt/devices/[0-9]-0; do echo auto > "$r/power/control" 2>/dev/null; done
  echo "thunderbolt: $(ls /sys/bus/pci/drivers/thunderbolt | grep -c 0000)/2 bound;" \
       "routers: $(cat /sys/bus/thunderbolt/devices/[0-9]-0/power/control 2>/dev/null | tr '\n' ' ')"
}
trap restore EXIT

watch_phase() {  # $1 = label, $2 = seconds
  local drops=0 prev cur maxw=0 w longest=0 since=$SECONDS
  prev=$(cat $AC)
  echo "-- $1 (${2}s, start AC=$prev)"
  for ((i = 0; i < $2 * 2; i++)); do
    cur=$(cat $AC)
    w=$(( $(cat $BAT/power_now) / 1000000 ))
    [ "$cur" = 1 ] && [ "$w" -gt "$maxw" ] && maxw=$w
    if [ "$cur" != "$prev" ]; then
      echo "   $(date +%T) AC=$cur ${w}W"
      if [ "$cur" = 0 ]; then
        drops=$((drops + 1))
        [ $((SECONDS - since)) -gt "$longest" ] && longest=$((SECONDS - since))
      else
        since=$SECONDS
      fi
      prev=$cur
    fi
    sleep 0.5
  done
  [ "$prev" = 1 ] && [ $((SECONDS - since)) -gt "$longest" ] && longest=$((SECONDS - since))
  printf "   RESULT %-26s dropouts=%d  longest-on=%ds  max charge=%dW  end AC=%s\n" \
         "$1" "$drops" "$longest" "$maxw" "$prev"
}

echo "Leave the charger plugged in and the device idle (~8 min)."
for r in /sys/bus/thunderbolt/devices/[0-9]-0; do
  echo on > "$r/power/control" && echo "router $(basename "$r"): $(cat "$r/power/runtime_status")"
done
sleep 3
watch_phase "A usb4 routers PM off" "$DUR_A"

for r in /sys/bus/thunderbolt/devices/[0-9]-0; do echo auto > "$r/power/control" 2>/dev/null; done
for d in $NHI; do echo "$d" > /sys/bus/pci/drivers/thunderbolt/unbind 2>/dev/null && echo "unbound $d"; done
sleep 8   # let the unbind transient settle before counting
watch_phase "B usb4 driver unbound" "$DUR_B"
