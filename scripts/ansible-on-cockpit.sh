#!/usr/bin/env bash
# Run committed playbooks, read-only probes, inventory queries and the checkout sync through
# the control node (cockpit), with no inline ssh quoting. All quoting lives here, so the access
# hook never sees a complex command line.
#
# Since 2026-12-07 (Lester, "option 1") the claude account's only sudo rule on cockpit is the
# /usr/local/sbin/claude-ansible wrapper (source: scripts/claude-ansible), which runs COMMITTED
# playbooks and probes only and checks every argument. So: change -> PR -> merge -> sync -> run.
# Uncommitted playbooks and ad-hoc modules cannot be run any more (run-working-tree.sh is gone).
#
# Usage:
#   scripts/ansible-on-cockpit.sh probe list
#   scripts/ansible-on-cockpit.sh probe <name> [pattern]
#   scripts/ansible-on-cockpit.sh playbook [--apply] playbooks/<play>.yml [options]
#   scripts/ansible-on-cockpit.sh inventory --list|--graph [group]|--host <host> [--vars]
#   scripts/ansible-on-cockpit.sh sync
#
# probe     runs the committed scripts/probes/<name>.sh on the matching hosts and prints one
#           line per host. Probes are read-only. A new probe must be merged and synced first.
#           Default pattern is all:!api_managed, because api_managed hosts (opnsense, litellm)
#           use a local connection and would silently run on cockpit.
# playbook  runs a playbook from the committed checkout (/opt/ansible), dry run (--check
#           --diff) unless --apply. Allowed options and -e switches: see scripts/claude-ansible.
# inventory runs ansible-inventory with --list, --graph or --host.
# sync      fast-forwards /opt/ansible to GitHub main.
#
# Notes:
#   * Probe output is reduced to one line per host; a failed host prints its error and the
#     command exits 1. Hosts with sudo or login noise still show only the probe's own line.

set -euo pipefail

CONTROL_HOST="${CONTROL_HOST:-claude@cockpit}"
REPO="/opt/ansible"
WRAPPER="sudo -n -H -u ansible /usr/local/sbin/claude-ansible"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
probes_dir="$here/probes"

die() { echo "$*" >&2; exit 2; }
usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

quote_args() {
  local out="" a
  for a in "$@"; do out+=" $(printf '%q' "$a")"; done
  printf '%s' "$out"
}

remote() {
  # $1 = claude-ansible subcommand, rest = its args
  ssh "$CONTROL_HOST" "cd $REPO && $WRAPPER$(quote_args "$@")"
}

list_probes() {
  for f in "$probes_dir"/[!_]*.sh; do
    n="$(basename "$f" .sh)"
    d="$(sed -n '2s/^# *//p' "$f")"
    printf '  %-22s %s\n' "$n" "$d"
  done
}

cmd="${1:-}"
[ -n "$cmd" ] || { usage >&2; exit 2; }
shift

case "$cmd" in
  -h|--help|help) usage ;;

  inventory)
    remote inventory "$@"
    ;;

  sync)
    remote sync
    ;;

  playbook)
    apply=0
    if [ "${1:-}" = "--apply" ]; then apply=1; shift; fi
    [ $# -ge 1 ] || die "playbook: give a playbook path"
    args=("$@")
    [ "$apply" -eq 1 ] || args+=(--check --diff)
    remote playbook "${args[@]}"
    ;;

  probe)
    name="${1:-}"
    [ -n "$name" ] || die "probe: give a name (try: probe list)"
    shift
    if [ "$name" = "list" ]; then list_probes; exit 0; fi
    [ -f "$probes_dir/$name.sh" ] || { echo "no such probe: $name. Available:" >&2; list_probes >&2; exit 2; }
    # -o output (one line per host); _format.py reduces it to "host  probe-output".
    remote probe "$name" "$@" 2>&1 | python3 -I "$probes_dir/_format.py"
    ;;

  *) usage >&2; die "unknown command: $cmd" ;;
esac
