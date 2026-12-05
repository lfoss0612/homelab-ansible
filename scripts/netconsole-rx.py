#!/usr/bin/python3 -I
"""Receive netconsole (kernel log over UDP) and append it to a file with wall-clock timestamps.

Deployed to pbs by playbooks/pve-hang-recovery.yml as /usr/local/bin/netconsole-rx and run by
netconsole-rx.service. Usage: netconsole-rx <port> <logfile> <allowed-ip> [<allowed-ip> ...]

Each output line is "<local ISO time> <sender ip> <kernel line>". The kernel line keeps its own
[uptime] stamp; the wall-clock stamp is what lets a hang be lined up with Zabbix and peers.
The file is opened O_APPEND and unbuffered, so logrotate's copytruncate is safe and a hang on
the sender loses nothing that was already received. Datagrams from any other address are dropped
here as well as by the unit's IPAddressAllow=.
"""
import datetime
import socket
import sys


def main() -> None:
    port = int(sys.argv[1])
    path = sys.argv[2]
    allowed = set(sys.argv[3:])
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("0.0.0.0", port))
    with open(path, "ab", buffering=0) as out:
        while True:
            data, (ip, _port) = sock.recvfrom(65535)
            if allowed and ip not in allowed:
                continue
            stamp = datetime.datetime.now().astimezone().isoformat(timespec="milliseconds")
            prefix = f"{stamp} {ip} ".encode()
            lines = data.rstrip(b"\n").split(b"\n")
            out.write(b"".join(prefix + line + b"\n" for line in lines))


if __name__ == "__main__":
    main()
