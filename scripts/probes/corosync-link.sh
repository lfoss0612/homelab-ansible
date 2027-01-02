#!/bin/sh
# Read-only: corosync/knet link health on a Proxmox node, to explain one node not receiving another's
# status broadcasts. Prints link status, knet per-link stats (PMTU, latency, errors), totem config,
# UDP error counters, NIC/VLAN offloads and error counters for the corosync interface, firewall state
# and the last corosync link/PMTU log lines. Non-Proxmox hosts print "not-pve". One line (newlines as ~).
main() {
command -v corosync-cfgtool >/dev/null 2>&1 || { echo not-pve; return; }
echo "== host $(hostname) $(pveversion 2>/dev/null | head -1) =="
echo "== members =="; cat /etc/pve/.members 2>/dev/null
echo "== cfgtool -s =="; corosync-cfgtool -s 2>&1 | head -30
echo "== totem/nodelist config =="; grep -vE '^\s*(#|$)' /etc/pve/corosync.conf 2>/dev/null
echo "== knet stats =="; corosync-cmapctl -m stats 2>&1 | grep -E 'knet\.|totem\.(mtu|retransmit|orf|rx|tx|token)' | grep -vE 'pong|ping_(timed|tim)' | head -70
echo "== knet runtime config =="; corosync-cmapctl 2>&1 | grep -E '^(totem\.(interface|knet|netmtu|transport|token|join|max_messages|window)|runtime\.config\.totem)' | head -30
echo "== UDP counters =="; nstat -az 2>/dev/null | grep -E 'Udp(In|Out|NoPorts|RcvbufErrors|SndbufErrors|InCsumErrors)|IpReasm|IpFrag|IcmpInDestUnreachs|IcmpOutDestUnreachs'
echo "== 5405 sockets =="; ss -uanp 2>/dev/null | grep -E 'corosync|:540[0-9]'
for i in $(grep -E 'ring[0-9]_addr' /etc/pve/corosync.conf 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | sort -u); do
  dev=$(ip -o addr show | awk -v a="$i/" 'index($4,a)==1 {print $2}' | head -1)
  [ -n "$dev" ] || continue
  base=${dev%%@*}; parent=${base%%.*}
  echo "== iface $base (addr $i) =="; ip -d -s link show "$base" 2>&1 | head -14
  echo "== offloads $base =="; ethtool -k "$base" 2>&1 | grep -E 'checksum|segmentation|receive-offload|vlan|scatter' | tr -s ' ' | head -20
  if [ "$parent" != "$base" ]; then
    echo "== iface $parent =="; ip -s link show "$parent" 2>&1 | head -8
    echo "== offloads $parent =="; ethtool -k "$parent" 2>&1 | grep -E 'checksum|segmentation|receive-offload|vlan|scatter' | tr -s ' ' | head -20
    echo "== driver $parent =="; ethtool -i "$parent" 2>&1 | head -4
    echo "== nic stats $parent =="; ethtool -S "$parent" 2>&1 | grep -E 'err|drop|miss|fifo|crc|discard|reset|timeout' | grep -vE ': 0$' | head -30
  fi
done
echo "== firewall =="; pve-firewall status 2>&1 | head -3; nft list ruleset 2>/dev/null | grep -cE 'drop|reject' | sed 's/^/nft-drop-rules=/'; iptables -S 2>/dev/null | grep -E '540[0-9]' | head
echo "== corosync log =="; journalctl -u corosync --no-pager -o short-iso -n 400 2>/dev/null | grep -iE 'pmtu|mtu|link|host [0-9]|retransmit|TOTEM|knet|error|fail' | tail -25
echo "== corosync service =="; systemctl show corosync -p ActiveEnterTimestamp -p MainPID -p NRestarts 2>&1
}
main 2>&1 | paste -sd'~' -
