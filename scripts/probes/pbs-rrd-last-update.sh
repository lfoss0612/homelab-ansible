#!/bin/sh
# Read-only: prints the stored last_update of every PBS RRD file under /var/lib/proxmox-backup/rrdb whose value is
# missing or more than a day away from now, plus how many rrd.journal lines mention host/cpu. Pairs with
# pbs-rrd-time-in-past.sh. Output is one line: "ok" or "path=last_update;..." Non-PBS hosts print "not-pbs".
d=/var/lib/proxmox-backup/rrdb
[ -d "$d" ] || { echo "not-pbs"; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "no-python3"; exit 0; }
python3 -I - "$d" <<'EOF'
import os, struct, sys, time
d = sys.argv[1]
now = time.time()
bad = []
for root, _, names in os.walk(d):
    for n in names:
        p = os.path.join(root, n)
        rel = os.path.relpath(p, d)
        if rel == "rrd.journal":
            continue
        b = open(p, "rb").read()
        i = b.find(b"last_update")
        if i < 0:
            bad.append(f"{rel}=no-key")
            continue
        j = i + len(b"last_update")
        tag = b[j]
        if tag == 0xFB:
            v = struct.unpack(">d", b[j + 1:j + 9])[0]
        elif tag == 0x1B:
            v = struct.unpack(">Q", b[j + 1:j + 9])[0]
        elif tag == 0x1A:
            v = struct.unpack(">I", b[j + 1:j + 5])[0]
        else:
            bad.append(f"{rel}=tag{tag:#x}")
            continue
        if abs(v - now) > 86400 and v > now:
            bad.append(f"{rel}={v:.0f}")
j = open(os.path.join(d, "rrd.journal"), "rb").read().decode("utf-8", "replace").splitlines()
cpu = [l for l in j if l.endswith(":host/cpu")]
odd = [l[:80] for l in j if l.count(":") != 3][:3]
print(("FUTURE " + "; ".join(bad) if bad else "ok") + f" || journal_lines={len(j)} host_cpu_lines={len(cpu)} odd_lines={odd}")
EOF
