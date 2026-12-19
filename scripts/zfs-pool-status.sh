#!/bin/bash
#
# Zabbix UserParameter helper: one number per ZFS pool, read with `zpool`.
#
#   zfs-pool-status capacity <pool>   percent of the pool in use (zpool list capacity)
#   zfs-pool-status errors   <pool>   READ + WRITE + CKSUM error counters summed over every
#                                     vdev, plus 1 when zpool status reports data errors
#   zfs-pool-status scrub-age <pool>  seconds since the last scrub finished (or was
#                                     cancelled); 0 while one is running; -1 when the pool
#                                     has never been scrubbed; -2 when the scan line is a
#                                     resilver or something this script does not parse
#
# Why not /proc/spl/kstat/zfs/<pool>: that file gives the pool state without touching the
# pool (playbooks/zabbix-zfs-pool-health-monitoring.yml uses it for exactly that reason). It
# has no capacity, error counters or scrub time, so these three need `zpool`. Both zpool list
# and zpool status work as the unprivileged zabbix user (they read /dev/zfs, which is 0666).
# `zpool status` can hang on a SUSPENDED pool, so every call is wrapped in timeout; a hung or
# failed call prints nothing and exits 1, which Zabbix records as NOTSUPPORTED rather than a
# made-up 0. The pool state trigger (High) is what reports a suspended pool.
#
# Deliberately NOT `set -e`: a failure here must print nothing, not half an answer.

set -uo pipefail

cmd="${1:-}"
pool="${2:-}"
case "$pool" in
	"" | *[!A-Za-z0-9_.:-]*) echo "usage: $0 capacity|errors|scrub-age <pool>" >&2; exit 2 ;;
esac

zp() { timeout 20 zpool "$@"; }

case "$cmd" in
	capacity)
		out=$(zp list -H -o capacity "$pool") || exit 1
		out=$(printf '%s' "$out" | tr -dc '0-9')
		[ -n "$out" ] || exit 1
		printf '%s\n' "$out"
		;;
	errors)
		out=$(zp status -p "$pool") || exit 1
		printf '%s\n' "$out" | awk '
			/^config:/        { cfg = 1; next }
			/^errors:/        { cfg = 0; if ($0 !~ /No known data errors/) data = 1; next }
			cfg && NF >= 5 && $3 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/ && $5 ~ /^[0-9]+$/ { sum += $3 + $4 + $5 }
			END { print sum + data }'
		;;
	scrub-age)
		out=$(zp status -p "$pool") || exit 1
		scan=$(printf '%s\n' "$out" | sed -n 's/^[[:space:]]*scan:[[:space:]]*//p' | head -1)
		case "$scan" in
			"") exit 1 ;;
			*"none requested"*) echo -1 ;;
			*"scrub in progress"*) echo 0 ;;
			*scrub*" on "* | *scrub*"canceled"*)
				when="${scan##* on }"
				ts=$(date -d "$when" +%s 2>/dev/null) || { echo -2; exit 0; }
				echo $(($(date +%s) - ts))
				;;
			*) echo -2 ;;
		esac
		;;
	*)
		echo "usage: $0 capacity|errors|scrub-age <pool>" >&2
		exit 2
		;;
esac
