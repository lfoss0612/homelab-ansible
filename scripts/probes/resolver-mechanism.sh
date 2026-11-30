#!/bin/sh
# Shows how DNS resolution is configured (resolved / netplan / resolv.conf). Read-only.
out=""
add() { out="$out | $*"; }
add "resolv.conf -> $(readlink -f /etc/resolv.conf 2>/dev/null || echo plain)"
add "nameservers: $(grep -E '^(nameserver|search)' /etc/resolv.conf 2>/dev/null | tr '\n' ';')"
add "resolved: $(systemctl is-active systemd-resolved 2>/dev/null)"
add "networkd: $(systemctl is-active systemd-networkd 2>/dev/null)"
add "NM: $(systemctl is-active NetworkManager 2>/dev/null)"
add "resolvconf-pkg: $(dpkg-query -W -f='${Status}' resolvconf 2>/dev/null || echo none)"
add "netplan files: $(ls /etc/netplan 2>/dev/null | tr '\n' ' ')"
for f in /etc/netplan/*.yaml; do [ -f "$f" ] && add "$f: $( { sudo -n cat "$f" 2>/dev/null || cat "$f" 2>/dev/null; } | grep -vE "^\s*$" | tr -s " " | tr "\n" "~")"; done
add "ifupdown: $(grep -hE 'dns-|iface' /etc/network/interfaces /etc/network/interfaces.d/* 2>/dev/null | tr '\n' ';')"
add "resolved.conf.d: $(ls /etc/systemd/resolved.conf.d 2>/dev/null | tr '\n' ' ') main: $(grep -E '^(DNS|FallbackDNS)=' /etc/systemd/resolved.conf 2>/dev/null | tr '\n' ';')"
command -v resolvectl >/dev/null && add "resolvectl: $(resolvectl status 2>/dev/null | grep -E 'Link|DNS Servers|Current DNS|resolv.conf mode' | tr -s ' ' | tr '\n' ';')"
for f in /etc/systemd/network/*.network /run/systemd/network/*.network; do [ -f "$f" ] && add "$f: $(grep -vE "^\s*(#|$)" "$f" | tr "\n" "~")"; done
add "os: $(. /etc/os-release; echo $PRETTY_NAME)"
echo "$out"
