#!/usr/bin/bash
# No-root logger: AC state, battery power, temperatures once a second -> CSV.
# Usage: charge-thermal-log.sh [out.csv] [seconds]   (default ~/charge-thermal.csv, 2 h)
# Over SSH, start it with: systemd-run --user --unit=charge-thermal-log --collect ~/charge-thermal-log.sh
# (deck.conf sets KillUserProcesses=true, so nohup/setsid jobs die when the SSH session ends.)
# Battery temp isn't in sysfs; ec-capture.sh gets it from EC TBAT (0x6A).
OUT=${1:-$HOME/charge-thermal.csv}; DUR=${2:-7200}
PS=/sys/class/power_supply
hw() { for h in /sys/class/hwmon/hwmon*; do [ "$(cat $h/name)" = "$1" ] && cat $h/$2 && return; done; echo 0; }
echo "time,ac,status,bat_W,cap,tctl_C,gpu_edge_C,nvme_C,wifi_C,cpu_MHz" > "$OUT"
end=$((SECONDS + DUR))
while [ $SECONDS -lt $end ]; do
  mhz=$(awk '/cpu MHz/ {s+=$4; n++} END {printf "%d", s/n}' /proc/cpuinfo)
  printf '%s,%s,%s,%.1f,%s,%.1f,%.1f,%.1f,%.1f,%s\n' "$(date +%T)" "$(cat $PS/ACAD/online)" \
    "$(cat $PS/BAT0/status)" "$(echo "$(cat $PS/BAT0/power_now)/1000000" | bc -l)" "$(cat $PS/BAT0/capacity)" \
    "$(echo "$(hw k10temp temp1_input)/1000" | bc -l)" "$(echo "$(hw amdgpu temp1_input)/1000" | bc -l)" \
    "$(echo "$(hw nvme temp1_input)/1000" | bc -l)" "$(echo "$(hw iwlwifi_1 temp1_input)/1000" | bc -l)" "$mhz" >> "$OUT"
  sleep 1
done
