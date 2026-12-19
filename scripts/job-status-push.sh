#!/bin/bash
#
# Push Proxmox VE backup (vzdump) and Proxmox Backup Server job results to Zabbix as trapper
# values, read from each product's own task list.
#
#   job-status-push pve   on a PVE node: that node's vzdump tasks (pvesh get /nodes/<n>/tasks)
#   job-status-push pbs   on the PBS host: proxmox-backup-manager task list --all
#
# Why polling the task list instead of the notification-webhook shim the TODO sketched: the
# task list already holds every finished job with its status, needs no listener and no
# notification-target change on the Proxmox side, and a dead timer is caught by nodata()
# triggers, which a webhook cannot do (a silent webhook looks exactly like a healthy one).
#
# Keys sent (all unsigned except the last):
#   pve:  job.pve.vzdump.failed24h      finished vzdump tasks in the last 24h whose status is
#                                       neither OK nor WARNINGS
#         job.pve.vzdump.lastok_age     seconds since the last vzdump task ended OK or with
#                                       warnings; -1 when none within the 14 day window
#         job.pve.vzdump.last_failure   text, only sent when a failure exists
#   pbs:  job.pbs.failed24h             failed backup/verify/GC/prune/sync tasks in the last 24h
#         job.pbs.backup.lastok_age     seconds since the last OK backup task; -1 when none
#         job.pbs.gc.lastok_age         same for garbage collection
#         job.pbs.last_failure          text, only sent when a failure exists
# "Failed" means a finished task whose status is neither OK nor starts with WARNINGS. A task
# still running has no status and is ignored. The 14 day window and the 500 task limit bound the
# lookback: a PBS that has rotated its task archive reports -1, which the triggers read as
# unknown, not stale.
#
# Deliberately NOT `set -e` (same reasoning as oom-kill-monitor.sh): a monitor must not exit
# early on the condition it exists to report. JOB_STATUS_DRY=1 prints the batch and sends
# nothing; JOB_STATUS_JSON=<file> reads the task list from a file (used for testing).

set -uo pipefail

MODE="${1:-}"
ZABBIX_SERVER="${ZABBIX_SERVER:-10.0.5.9}"
ZABBIX_PORT="${ZABBIX_PORT:-10051}"
ZABBIX_CONFS="${ZABBIX_CONFS:-/etc/zabbix/zabbix_agent2.conf /etc/zabbix/zabbix_agentd.conf}"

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

case "$MODE" in
	pve | pbs) ;;
	*) log "usage: $0 pve|pbs"; exit 2 ;;
esac

TASKS="$WORK_DIR/tasks.json"
if [ -n "${JOB_STATUS_JSON:-}" ]; then
	cp "$JOB_STATUS_JSON" "$TASKS"
elif [ "$MODE" = pve ]; then
	node=$(hostname -s)
	since=$(($(date +%s) - 14 * 86400))
	timeout 60 pvesh get "/nodes/$node/tasks" --typefilter vzdump --since "$since" --limit 500 \
		--output-format json > "$TASKS" 2> "$WORK_DIR/err" \
		|| { log "pvesh failed: $(cat "$WORK_DIR/err")"; exit 1; }
else
	timeout 60 proxmox-backup-manager task list --all --limit 500 --output-format json \
		> "$TASKS" 2> "$WORK_DIR/err" \
		|| { log "proxmox-backup-manager failed: $(cat "$WORK_DIR/err")"; exit 1; }
fi

# python3 does the JSON and the counting; it prints "key value" lines for the batch.
python3 - "$MODE" "$TASKS" > "$WORK_DIR/metrics" 2> "$WORK_DIR/py.err" <<'PY'
import json, sys, time

mode, path = sys.argv[1], sys.argv[2]
now = int(time.time())
tasks = json.load(open(path))
if isinstance(tasks, dict):          # some versions wrap the list in {"data": [...]}
    tasks = tasks.get("data", [])

def finished(t):
    return t.get("endtime") and t.get("status") is not None

def ok(t):
    s = str(t.get("status", ""))
    return s == "OK" or s.startswith("WARNINGS")

if mode == "pve":
    kinds = {"vzdump"}
    rows = [t for t in tasks if t.get("type") == "vzdump" and finished(t)]
    ttype = lambda t: t.get("type")
else:
    kinds = {"backup", "garbage_collection", "verificationjob", "verify", "prunejob", "prune",
             "syncjob", "sync"}
    rows = [t for t in tasks if t.get("worker_type") in kinds and finished(t)]
    ttype = lambda t: t.get("worker_type")

recent = [t for t in rows if int(t["endtime"]) > now - 86400]
failed = [t for t in recent if not ok(t)]
pfx = "job.pve.vzdump" if mode == "pve" else "job.pbs"
print(f"{pfx}.failed24h {len(failed)}")

def last_ok_age(types):
    ends = [int(t["endtime"]) for t in rows if ok(t) and ttype(t) in types]
    return now - max(ends) if ends else -1

if mode == "pve":
    print(f"{pfx}.lastok_age {last_ok_age({'vzdump'})}")
else:
    print(f"{pfx}.backup.lastok_age {last_ok_age({'backup'})}")
    print(f"{pfx}.gc.lastok_age {last_ok_age({'garbage_collection'})}")

if failed:
    t = max(failed, key=lambda x: int(x["endtime"]))
    what = ttype(t)
    ident = t.get("id") or t.get("worker_id") or ""
    when = time.strftime("%Y-%m-%d %H:%M:%SZ", time.gmtime(int(t["endtime"])))
    status = str(t.get("status", ""))[:200].replace('"', "'").replace("\\", "/")
    print(f'job.{mode}.last_failure "{when} {what} {ident}: {status}"')
PY
if [ $? -ne 0 ]; then
	log "could not parse the task list: $(cat "$WORK_DIR/py.err")"
	exit 1
fi

ZABBIX_HOST=$(resolve_hostname)
while read -r key rest; do
	[ -n "$key" ] || continue
	printf -- '- %s %s\n' "$key" "$rest" >> "$BATCH"
done < "$WORK_DIR/metrics"

if [ -n "${JOB_STATUS_DRY:-}" ]; then
	log "host=$ZABBIX_HOST (dry run, nothing sent)"
	cat "$BATCH"
	exit 0
fi

if ! command -v zabbix_sender >/dev/null 2>&1; then
	log "zabbix_sender not installed, skipping the Zabbix push"
	exit 1
fi

# The server accepts the connection but silently discards values for an unknown host or key, so
# read the counters back instead of trusting the exit status (same trap as oom-kill-monitor.sh).
sender_out=$(zabbix_sender -z "$ZABBIX_SERVER" -p "$ZABBIX_PORT" -s "$ZABBIX_HOST" -i "$BATCH" 2>&1)
log "zabbix_sender: $sender_out"
case "$sender_out" in
	*"failed: 0"*) ;;
	*)
		log "WARNING: Zabbix discarded values sent as host '$ZABBIX_HOST'."
		log "         Run playbooks/zabbix-job-status-monitoring.yml, or check Hostname= in the agent config."
		;;
esac
exit 0
