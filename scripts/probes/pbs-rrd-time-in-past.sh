#!/bin/sh
# Read-only triage for PBS "rrd update failed: time in past" (homelab-vault TODO, hardening item 7).
# Prints one line (fields separated by " || "): clock and NTP state, how often the error fired in the last
# hour, the newest matching journal lines, and every file under /var/lib/proxmox-backup/rrdb with its size and
# mtime. Non-PBS hosts print "not-pbs". Run: scripts/ansible-on-cockpit.sh probe pbs-rrd-time-in-past pbs.home.lan
d=/var/lib/proxmox-backup/rrdb
[ -d "$d" ] || { echo "not-pbs"; exit 0; }
now="now=$(date -u +%FT%TZ) epoch=$(date +%s)"
ntp="ntp=$(timedatectl show -p NTPSynchronized --value 2>/dev/null) tz=$(timedatectl show -p Timezone --value 2>/dev/null)"
cnt="errors_last_hour=$(journalctl --since -1h --no-pager -o cat 2>/dev/null | grep -c 'time in past')"
first="first_seen=$(journalctl --no-pager -o short-iso 2>/dev/null | grep -m1 'time in past' | cut -c1-25)"
lines="recent=$(journalctl --since -10min --no-pager -o short-iso 2>/dev/null | grep -i 'rrd' | tail -n 6 | tr '\n' '~')"
files="files=$(find "$d" -type f -printf '%P %s %TY-%Tm-%TdT%TH:%TM ' 2>/dev/null)"
echo "$now || $ntp || $cnt || $first || $lines || $files"
