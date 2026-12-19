#!/bin/bash
#
# Push ArgoCD Application sync and health counts to Zabbix as trapper values. Runs on the RKE2
# control-plane node (k8s-master) as root, reading the Application custom resources with the
# cluster's own kubectl and admin kubeconfig.
#
# Why this instead of the argocd_app_info Prometheus metric the TODO sketched: that metric lives
# on a ClusterIP metrics service that the Zabbix server cannot reach (it cannot reach pod or
# service IPs, see playbooks/os-update-status-push.yml). The Application CRs carry the same
# fields (status.sync.status, status.health.status), so the node reads them locally and pushes.
#
# Keys sent, host k8s-master.home.lan:
#   argocd.apps.total        Applications found
#   argocd.apps.outofsync    sync status is not Synced
#   argocd.apps.unhealthy    health status is not Healthy (Progressing, Degraded, Missing,
#                            Suspended, Unknown)
#   argocd.apps.problems     apps that are either, each counted once
#   argocd.apps.problem_list text, "name(Sync/Health) ..." for up to 20 apps, only sent
#                            while there are problems
# ARGOCD_IGNORE (space separated names) keeps known-bad apps out of the three problem counts.
#
# Deliberately NOT `set -e` (same reasoning as oom-kill-monitor.sh). ARGOCD_DRY=1 prints the
# batch and sends nothing; ARGOCD_JSON=<file> reads the Application list from a file (testing).

set -uo pipefail

ZABBIX_SERVER="${ZABBIX_SERVER:-10.0.5.9}"
ZABBIX_PORT="${ZABBIX_PORT:-10051}"
ZABBIX_CONFS="${ZABBIX_CONFS:-/etc/zabbix/zabbix_agent2.conf /etc/zabbix/zabbix_agentd.conf}"
KUBECTL="${KUBECTL:-/var/lib/rancher/rke2/bin/kubectl}"
KUBECONFIG="${KUBECONFIG:-/etc/rancher/rke2/rke2.yaml}"
export KUBECONFIG
ARGOCD_IGNORE="${ARGOCD_IGNORE:-}"
export ARGOCD_IGNORE

WORK_DIR=$(mktemp -d) || exit 1
BATCH="$WORK_DIR/batch"
: > "$BATCH"
trap 'rm -rf "$WORK_DIR"' EXIT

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

APPS="$WORK_DIR/apps.json"
if [ -n "${ARGOCD_JSON:-}" ]; then
	cp "$ARGOCD_JSON" "$APPS"
else
	timeout 60 "$KUBECTL" get applications.argoproj.io -A -o json > "$APPS" 2> "$WORK_DIR/err" \
		|| { log "kubectl failed: $(cat "$WORK_DIR/err")"; exit 1; }
fi

python3 - "$APPS" > "$BATCH" 2> "$WORK_DIR/py.err" <<'PY'
import json, os, sys

ignore = set(os.environ.get("ARGOCD_IGNORE", "").split())
items = json.load(open(sys.argv[1])).get("items", [])
total = len(items)
out = unh = 0
probs = []
for a in items:
    name = a["metadata"]["name"]
    if name in ignore:
        continue
    st = a.get("status", {})
    sync = st.get("sync", {}).get("status", "Unknown")
    health = st.get("health", {}).get("status", "Unknown")
    bad_sync, bad_health = sync != "Synced", health != "Healthy"
    out += bad_sync
    unh += bad_health
    if bad_sync or bad_health:
        probs.append(f"{name}({sync}/{health})")
print(f"- argocd.apps.total {total}")
print(f"- argocd.apps.outofsync {out}")
print(f"- argocd.apps.unhealthy {unh}")
print(f"- argocd.apps.problems {len(probs)}")
if probs:
    text = " ".join(probs[:20]) + (f" +{len(probs) - 20} more" if len(probs) > 20 else "")
    print('- argocd.apps.problem_list "' + text.replace("\\", "/").replace('"', "'") + '"')
PY
if [ $? -ne 0 ]; then
	log "could not parse the Application list: $(cat "$WORK_DIR/py.err")"
	exit 1
fi

ZABBIX_HOST=$(resolve_hostname)

if [ -n "${ARGOCD_DRY:-}" ]; then
	log "host=$ZABBIX_HOST (dry run, nothing sent)"
	cat "$BATCH"
	exit 0
fi

if ! command -v zabbix_sender >/dev/null 2>&1; then
	log "zabbix_sender not installed, skipping the Zabbix push"
	exit 1
fi

# k8s-master is monitored through the rke2-proxy, so ZABBIX_SERVER must be the proxy address
# (oom_zabbix_server in host_vars/k8s-master.home.lan.yml); the server refuses trapper data for a
# proxy-monitored host. Read the counters back: a rejected value still exits 0.
sender_out=$(zabbix_sender -z "$ZABBIX_SERVER" -p "$ZABBIX_PORT" -s "$ZABBIX_HOST" -i "$BATCH" 2>&1)
log "zabbix_sender: $sender_out"
case "$sender_out" in
	*"failed: 0"*) ;;
	*)
		log "WARNING: Zabbix discarded values sent as host '$ZABBIX_HOST'."
		log "         Run playbooks/zabbix-argocd-app-health-monitoring.yml, or check the proxy address."
		;;
esac
exit 0
