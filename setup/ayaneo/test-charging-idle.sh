#!/usr/bin/bash
# Does deep CPU idle / PCIe ASPM (load transients) make USB-C charging flap?
#  A: cpuidle states deeper than the first (POLL/C1) disabled
#  B: A + PCIe ASPM policy = performance
# Everything is restored on exit (including Ctrl-C).
set -uo pipefail
[ "$UID" -eq 0 ] || { echo "Run with sudo"; exit 1; }
DUR=${DUR:-180}
AC=/sys/class/power_supply/ACAD/online
BAT=/sys/class/power_supply/BAT0
ASPM=/sys/module/pcie_aspm/parameters/policy
ASPM_ORIG=$(grep -o '\[[a-z_]*\]' "$ASPM" | tr -d '[]')

declare -A IDLE_ORIG
for f in /sys/devices/system/cpu/cpu*/cpuidle/state*/disable; do IDLE_ORIG[$f]=$(cat "$f"); done

restore() {
  echo; echo "== restoring =="
  for f in "${!IDLE_ORIG[@]}"; do echo "${IDLE_ORIG[$f]}" > "$f" 2>/dev/null; done
  echo "$ASPM_ORIG" > "$ASPM" 2>/dev/null
  echo "cpuidle restored; aspm policy: $(cat $ASPM)"
}
trap restore EXIT

watch_phase() {  # $1 = label
  local drops=0 prev cur maxw=0 w longest=0 since=$SECONDS
  prev=$(cat $AC)
  echo "-- $1 (${DUR}s, start AC=$prev)"
  for ((i = 0; i < DUR * 2; i++)); do
    cur=$(cat $AC)
    w=$(( $(cat $BAT/power_now) / 1000000 ))
    [ "$cur" = 1 ] && [ "$w" -gt "$maxw" ] && maxw=$w
    if [ "$cur" != "$prev" ]; then
      echo "   $(date +%T) AC=$cur ${w}W"
      if [ "$cur" = 0 ]; then
        drops=$((drops + 1))
        [ $((SECONDS - since)) -gt "$longest" ] && longest=$((SECONDS - since))
      else since=$SECONDS; fi
      prev=$cur
    fi
    sleep 0.5
  done
  [ "$prev" = 1 ] && [ $((SECONDS - since)) -gt "$longest" ] && longest=$((SECONDS - since))
  printf "   RESULT %-24s dropouts=%d  longest-on=%ds  max charge=%dW  end AC=%s\n" \
         "$1" "$drops" "$longest" "$maxw" "$prev"
}

echo "Leave the charger plugged in and the device idle (~6 min)."
echo "cpuidle states: $(cat /sys/devices/system/cpu/cpu0/cpuidle/state*/name | tr '\n' ' ')"
for c in /sys/devices/system/cpu/cpu*/cpuidle; do
  for s in "$c"/state[1-9]*; do
    [ "$(cat "$s/name")" = "C1" ] || echo 1 > "$s/disable"
  done
done
echo "enabled now: $(for s in /sys/devices/system/cpu/cpu0/cpuidle/state*; do [ "$(cat $s/disable)" = 0 ] && echo -n "$(cat $s/name) "; done)"
sleep 3
watch_phase "A no deep C-states"

echo performance > "$ASPM" && echo "aspm policy: $(cat $ASPM)"
sleep 3
watch_phase "B +ASPM performance"
