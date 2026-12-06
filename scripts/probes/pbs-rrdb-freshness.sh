#!/bin/sh
# Read-only: how fresh the PBS RRD data is (rrdb/host/* files and rrd.journal), who owns it, and
# whether the zabbix agent user could stat it for a vfs.file.time item. Non-PBS hosts print "not-pbs".
d=/var/lib/proxmox-backup/rrdb
[ -d "$d" ] || { echo "not-pbs"; exit 0; }
main() {
  now=$(date +%s)
  echo "pbs: $(proxmox-backup-manager versions 2>/dev/null | head -1) proxy=$(systemctl is-active proxmox-backup-proxy 2>/dev/null)"
  for p in /var/lib/proxmox-backup "$d" "$d/host" "$d/rrd.journal" "$d/host/cpu" "$d/host/load" "$d/host/memtotal"; do
    [ -e "$p" ] && echo "$(stat -c '%A %U:%G' "$p") age=$(( now - $(stat -c %Y "$p") ))s $p"
  done
  echo "host files: $(ls "$d/host" 2>/dev/null | tr '\n' ' ')"
  echo "newest under rrdb: $(find "$d" -type f -printf '%T@ %P\n' | sort -n | tail -1 | awk -v n="$now" '{printf "%ds %s", n-$1, $2}')"
  echo "zbx-service: agent2=$(systemctl is-active zabbix-agent2 2>/dev/null) agentd=$(systemctl is-active zabbix-agent 2>/dev/null)"
  for p in "$d/rrd.journal" "$d/host/cpu"; do
    echo "zabbix can stat $p: $(su -s /bin/sh zabbix -c "stat -c %Y '$p' >/dev/null 2>&1 && echo yes || echo no" 2>/dev/null)"
  done
}
main 2>&1 | paste -sd"~" -
