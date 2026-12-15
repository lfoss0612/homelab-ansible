#!/bin/sh
# Every wall-clock schedule on the host and the timezone it runs in: timedatectl, OnCalendar timers, crontabs, smartd -s, PVE vzdump/replication jobs, PBS datastore/prune/verify/sync schedules, OMV timezone and cron. Read-only.
# Written for the fleet move to UTC (Lester, 2026-12-09): lists what would shift when the
# timezone changes. Interval timers (OnUnitActiveSec/OnBootSec) do not shift and are left out.
main() {
  echo "tz: $(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null) now=$(date '+%F %H:%M %Z') ntp=$(timedatectl show -p NTPSynchronized --value 2>/dev/null)"

  # systemd timers with a calendar spec (any unit dir, drop-ins included, as systemd sees them)
  for t in $(systemctl list-timers --all --no-legend --plain 2>/dev/null | awk '{for(i=1;i<=NF;i++) if ($i ~ /\.timer$/) print $i}' | sort -u); do
    cal=$(systemctl show -p TimersCalendar --value "$t" 2>/dev/null | sed -n 's/.*OnCalendar=\([^;]*\);.*/\1/p' | paste -sd"," -)
    [ -n "$cal" ] && echo "timer $t: $cal next=$(systemctl show -p NextElapseUSecRealtime --value "$t" 2>/dev/null)"
  done

  # crontabs: system, cron.d, per-user
  for f in /etc/crontab /etc/cron.d/* /var/spool/cron/crontabs/*; do
    [ -f "$f" ] || continue
    grep -vE '^[[:space:]]*(#|$)|^[A-Z_]+=' "$f" 2>/dev/null | sed "s|^|cron $f: |"
  done

  # smartd self-test schedules
  [ -f /etc/smartd.conf ] && grep -vE '^[[:space:]]*(#|$)' /etc/smartd.conf | grep -oE '(^/[^ ]+|-s [^ ]+)' | paste -sd" " - | sed 's/^/smartd: /'

  # Proxmox VE: vzdump and other cluster jobs, replication. Print the whole value: a schedule
  # such as "sun 01:00" has a space in it, and $2 alone dropped the time (fixed 2026-12-15).
  if [ -f /etc/pve/jobs.cfg ]; then
    awk '/^[a-z]+: /{id=$0} /^[[:space:]]+(schedule|enabled|storage|node) /{k=$1; sub(/^[[:space:]]*[a-z-]+[[:space:]]+/, ""); print "pve-job " id " " k "=" $0}' /etc/pve/jobs.cfg
  fi
  [ -f /etc/pve/replication.cfg ] && awk '/^[a-z]+: /{id=$0} /^[[:space:]]+schedule /{sub(/^[[:space:]]*schedule[[:space:]]+/, ""); print "pve-replication " id " schedule=" $0}' /etc/pve/replication.cfg
  [ -f /etc/pve/vzdump.cron ] && grep -vE '^[[:space:]]*(#|$)|^[A-Z_]+=' /etc/pve/vzdump.cron | sed 's/^/pve-vzdump-cron: /'

  # Proxmox Backup Server: datastore GC/prune/verify schedules and the job configs
  for f in /etc/proxmox-backup/datastore.cfg /etc/proxmox-backup/prune.cfg /etc/proxmox-backup/verification.cfg /etc/proxmox-backup/sync.cfg /etc/proxmox-backup/tape-job.cfg; do
    [ -f "$f" ] && awk -v f="$(basename "$f" .cfg)" '/^[a-z-]+: /{id=$0} /^[[:space:]]+[a-z-]*schedule /{print "pbs-" f " " id " " $1 "=" substr($0, index($0,$2))}' "$f"
  done

  # OpenMediaVault keeps its own timezone and cron jobs in its config DB (edits outside it are reverted)
  if command -v omv-confdbadm >/dev/null 2>&1; then
    echo "omv-time: $(omv-confdbadm read conf.system.time 2>/dev/null | tr -d '\n')"
    echo "omv-cron: $(omv-confdbadm read --prettify conf.system.cron.job 2>/dev/null | grep -E '"(enable|execution|minute|hour|dayofmonth|month|dayofweek|comment)"' | tr -s ' ' | tr -d '\n')"
  fi
}
main 2>&1 | paste -sd"~" -
