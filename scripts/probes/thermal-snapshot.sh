#!/bin/sh
# One-line thermal snapshot: CPU/NVMe temps, fans, load, top live CPU processes, scrub/resilver, active vzdump. Read-only.
# Use when a host runs hot: `scripts/ansible-on-cockpit.sh probe thermal-snapshot pve.home.lan`.
out=""
if command -v sensors >/dev/null 2>&1; then
  t=$(sensors 2>/dev/null | grep -E '^(Tctl|Tccd[0-9]+|Package id|Composite|fan[0-9]+|edge|temp1):' | sed 's/  */ /g;s/(.*//' | tr '\n' ',' )
  out="sensors=[$t]"
fi
for d in /dev/nvme[0-9]; do
  [ -e "$d" ] || continue
  if command -v smartctl >/dev/null 2>&1; then
    s=$(smartctl -A "$d" 2>/dev/null | grep -E '^(Temperature:|Temperature Sensor|Warning  Comp|Critical Comp|Percentage Used|Data Units Written)' | sed 's/  */ /g' | tr '\n' ',')
    out="$out $(basename "$d")=[$s]"
  fi
done
out="$out load=[$(cut -d' ' -f1-3 /proc/loadavg)] cpus=$(nproc)"
# live (not lifetime) CPU: second iteration of top
p=$(top -b -n2 -d2 -o %CPU 2>/dev/null | awk '/^top -/{n++} n==2 && $1 ~ /^[0-9]+$/ {print $1":"$9"%:"$12; c++} c>=6{exit}' | tr '\n' ',')
out="$out top=[$p]"
# map kvm pids to vmids
k=$(for pid in $(pgrep -x kvm 2>/dev/null); do
  vm=$(tr '\0' ' ' < /proc/$pid/cmdline | sed -n 's/.* -id \([0-9]*\) .*/\1/p')
  echo "$pid=vm$vm"
done | tr '\n' ',')
[ -n "$k" ] && out="$out kvm=[$k]"
if command -v zpool >/dev/null 2>&1; then
  z=$(zpool status 2>/dev/null | grep -E 'pool:|scan:' | sed 's/^ *//;s/  */ /g' | tr '\n' ' ')
  out="$out zpool=[$z]"
fi
if command -v pvesh >/dev/null 2>&1; then
  v=$(pvesh get "/nodes/$(hostname)/tasks" --source active --output-format json 2>/dev/null | tr -d '\n ' | cut -c1-300)
  out="$out active-tasks=$v"
fi
echo "$out"
