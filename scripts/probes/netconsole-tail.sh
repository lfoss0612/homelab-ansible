#!/bin/sh
# Last lines of pve's netconsole kernel log where this host stores it: pve-ai
# (/var/log/pve-netconsole.log) and pbs (/var/log/netconsole/pve.log). Prints "none" on hosts
# without either file. The last 120 lines are shown; the probe takes no arguments, so edit the
# default here if more is needed. Output is one line per host (newlines shown as ~), as the
# probe runner expects. Read-only.
main() {
n=120
found=0
for f in /var/log/pve-netconsole.log /var/log/netconsole/pve.log; do
  [ -r "$f" ] || continue
  found=1
  echo "== $f ($(wc -l < "$f") lines, modified $(date -u -r "$f" +%FT%TZ)) =="
  tail -n "$n" "$f"
done
[ "$found" = 1 ] || echo none
}
main 2>&1 | paste -sd'~'
