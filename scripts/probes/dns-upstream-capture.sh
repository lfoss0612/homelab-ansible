#!/bin/sh
# Captures 4s of DNS packets while resolving uncached names, to show which upstream answered. Read-only.
command -v tcpdump >/dev/null || { echo "no tcpdump (uid $(id -u))"; exit 0; }
f=$(mktemp)
timeout 4 tcpdump -i any -n -l 'udp port 53 and not host 127.0.0.53' > "$f" 2>/dev/null &
sleep 1
resolvectl flush-caches 2>/dev/null
resolvectl query api.telegram.org >/dev/null 2>&1
resolvectl query opnsense.home.lan >/dev/null 2>&1
wait
q() { grep -E "> $1\.53:" "$f" | grep -oE '[A-Z]+\?* [^ ]+\.' | sort -u | tr '\n' ' '; }
echo "uid=$(id -u) to-1.1.1.1/1.0.0.1: $(q 1.1.1.1) $(q 1.0.0.1) | to-10.0.5.1: $(q 10.0.5.1)"
rm -f "$f"
