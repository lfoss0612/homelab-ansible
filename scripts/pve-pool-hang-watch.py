#!/usr/bin/env python3
"""Power pve off (or reboot it) when a ZFS pool suspends.

Deployed by playbooks/pve-pool-hang-watch.yml. When both of pve's NVMe drives drop, the pools
suspend and the host hangs, but the kernel stays partly alive. This process is locked into
memory and needs no disk: it reads the pool state from /proc, logs to /dev/kmsg (which reaches
netconsole) and acts through /proc/sysrq-trigger. A clean shutdown is not attempted, because
it would block on the suspended pools.
"""
import argparse
import ctypes
import os
import sys
import time

MCL_CURRENT, MCL_FUTURE = 1, 2
FIRST = {"poweroff": b"o", "reboot": b"b"}


def read_state(fds, root, pool):
    """Return the pool's state, or None while it cannot be read."""
    try:
        if pool not in fds:
            fds[pool] = os.open(f"{root}/{pool}/state", os.O_RDONLY)
        return os.pread(fds[pool], 64, 0).decode().strip()
    except OSError:
        fd = fds.pop(pool, None)
        if fd is not None:
            os.close(fd)
        return None


def main():
    p = argparse.ArgumentParser()
    p.add_argument("pools", nargs="+")
    p.add_argument("--action", choices=sorted(FIRST), default="poweroff")
    p.add_argument("--interval", type=float, default=5)
    p.add_argument("--confirm", type=int, default=3, help="suspended reads in a row before acting")
    p.add_argument("--fallback", type=float, default=60, help="seconds before a forced reboot")
    p.add_argument("--kstat", default="/proc/spl/kstat/zfs")
    p.add_argument("--sysrq", default="/proc/sysrq-trigger")
    p.add_argument("--kmsg", default="/dev/kmsg")
    args = p.parse_args()

    kmsg = os.open(args.kmsg, os.O_WRONLY | os.O_APPEND)
    sysrq = os.open(args.sysrq, os.O_WRONLY | os.O_APPEND)

    def log(level, text):
        os.write(kmsg, f"<{level}>pve-pool-hang-watch: {text}\n".encode())

    libc = ctypes.CDLL(None, use_errno=True)
    if libc.mlockall(MCL_CURRENT | MCL_FUTURE) != 0:
        log(3, f"mlockall failed (errno {ctypes.get_errno()}); not armed")
        sys.exit(1)

    fds, bad = {}, {}
    states = {pool: read_state(fds, args.kstat, pool) for pool in args.pools}
    log(4, f"armed, action={args.action}, pools: " + ", ".join(f"{k}={v}" for k, v in states.items()))
    while True:
        for pool in args.pools:
            if read_state(fds, args.kstat, pool) == "SUSPENDED":
                bad[pool] = bad.get(pool, 0) + 1
                log(1, f"{pool} is SUSPENDED ({bad[pool]}/{args.confirm})")
            else:
                bad[pool] = 0
        if max(bad.values()) >= args.confirm:
            break
        time.sleep(args.interval)

    log(0, f"forcing {args.action} now")
    time.sleep(min(args.interval, 2))  # let netconsole send the line
    os.write(sysrq, FIRST[args.action])
    time.sleep(args.fallback)
    log(0, "still running; forcing an immediate reboot")
    os.write(sysrq, b"b")


if __name__ == "__main__":
    main()
