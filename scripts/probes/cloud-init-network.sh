#!/bin/sh
# Shows whether cloud-init manages network config (could rewrite netplan on boot). Read-only.
out="cloud-init: $(command -v cloud-init >/dev/null && echo installed || echo absent)"
out="$out | disable-cfg: $(grep -ls 'config: *disabled' /etc/cloud/cloud.cfg.d/* /etc/cloud/cloud.cfg 2>/dev/null | tr '\n' ' ')"
out="$out | disabled-marker: $(ls /etc/cloud/cloud-init.disabled 2>/dev/null || echo none)"
out="$out | ds: $(cat /run/cloud-init/cloud-id 2>/dev/null || echo none) | status: $(cloud-init status 2>/dev/null | tr '\n' ' ')"
out="$out | enabled-units: $(systemctl is-enabled cloud-init.service cloud-init-local.service 2>/dev/null | tr '\n' ' ')"
out="$out | netplan-file: $(stat -c '%U:%G %a %y' /etc/netplan/50-cloud-init.yaml 2>/dev/null)"
out="$out | header: $(head -5 /etc/netplan/50-cloud-init.yaml 2>/dev/null | grep '^#' | tr '\n' ' ')"
echo "$out"
