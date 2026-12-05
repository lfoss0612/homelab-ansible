#!/bin/bash
# Report how stale this Proxmox node's own pvestatd RRD data is, to Zabbix.
#
# Deployed by playbooks/pve-rrd-freshness-monitor.yml to /usr/local/bin/pve-rrd-freshness
# and run by pve-rrd-freshness.timer. Server-side item and triggers:
# playbooks/pve-rrd-freshness-zabbix-setup.yml.
#
# Why this exists: homelab-vault TODO.md hardening item 5. When pvestatd or rrdcached
# hangs, the Proxmox GUI graphs silently flatline and nothing alerts.
#
# Why a root timer and not a Zabbix agent item (checked live 2026-12-05 on PVE 9.3.1):
#   * The data is in /var/lib/rrdcached/db/pve-node-9.0/<short hostname>, and that
#     directory is root:root 0750, so zabbix-agent2 (user zabbix) cannot even stat it.
#     vfs.file.time would be NOTSUPPORTED.
#   * File mtimes lag by up to ~5 minutes on a healthy node because rrdcached batches
#     writes (-B). Asking rrdcached itself (RRDs::last over its socket) gives the real
#     last update, normally under ~70s old (pvestatd updates every 10s, 60s RRD step).
#   * The rrdtool CLI is not installed on PVE, but librrds-perl is a pve-manager
#     dependency, so perl -MRRDs is always there.
#   * Only the node's own file is watched. pve-storage-9.0 keeps files for storages that
#     were removed long ago (over a year old), so "any stale RRD" would never clear.
#
# Sends pve.rrd.node.age = seconds since the last RRD update. If rrdcached cannot be
# asked, falls back to the file's mtime (which then goes stale on its own if rrdcached
# is dead). If neither works, sends nothing and the nodata trigger fires.
#
# Exit status: 0 when a value was sent, 1 otherwise.
set -uo pipefail

ZABBIX_SERVER="${ZABBIX_SERVER:-10.0.5.9}"
ZABBIX_PORT="${ZABBIX_PORT:-10051}"
ZABBIX_CONFS="${ZABBIX_CONFS:-/etc/zabbix/zabbix_agent2.conf /etc/zabbix/zabbix_agentd.conf}"
RRD_SOCKET="${RRD_SOCKET:-/var/run/rrdcached.sock}"
RRD_FILE="${RRD_FILE:-/var/lib/rrdcached/db/pve-node-9.0/$(hostname -s)}"
KEY="pve.rrd.node.age"

log() { printf '%s\n' "$*" >&2; }

resolve_hostname() {
	local conf name
	if [ -n "${ZABBIX_HOSTNAME:-}" ]; then
		printf '%s' "$ZABBIX_HOSTNAME"
		return
	fi
	for conf in $ZABBIX_CONFS; do
		[ -r "$conf" ] || continue
		name=$(sed -n 's/^[[:space:]]*Hostname=[[:space:]]*//p' "$conf" | tail -1)
		if [ -n "$name" ]; then
			printf '%s' "$name"
			return
		fi
	done
	hostname -f
}

ERR=$(mktemp) || exit 1
trap 'rm -f "$ERR"' EXIT

now=$(date +%s)
last=""
source="rrdcached"

if [ -e "$RRD_FILE" ]; then
	last=$(perl -MRRDs -e '
		my $t = RRDs::last("--daemon", "unix:$ARGV[0]", $ARGV[1]);
		my $e = RRDs::error();
		if ($e) { print STDERR "$e\n"; exit 1 }
		print $t;' "$RRD_SOCKET" "$RRD_FILE" 2>"$ERR") || last=""
	if ! [[ "$last" =~ ^[0-9]+$ ]]; then
		log "WARNING: rrdcached query failed: $(cat "$ERR")"
		last=$(stat -c %Y "$RRD_FILE" 2>/dev/null) || last=""
		source="mtime"
	fi
else
	log "ERROR: $RRD_FILE does not exist (PVE RRD layout changed?)"
fi

if ! [[ "$last" =~ ^[0-9]+$ ]]; then
	log "ERROR: could not read the last RRD update time; sending nothing."
	exit 1
fi

age=$(( now - last ))
[ "$age" -lt 0 ] && age=0
host=$(resolve_hostname)

if zabbix_sender -z "$ZABBIX_SERVER" -p "$ZABBIX_PORT" -s "$host" -k "$KEY" -o "$age" >/dev/null; then
	log "Sent $KEY=$age for $host (source: $source, file: $RRD_FILE)"
	exit 0
fi
log "ERROR: zabbix_sender failed for $host ($KEY=$age)"
exit 1
