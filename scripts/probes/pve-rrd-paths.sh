#!/bin/sh
# Shows where pvestatd writes RRD data, file ages, and the Zabbix agent config that could watch it. Read-only.
main() {
  now=$(date +%s)
  echo "pve-manager: $(pveversion 2>/dev/null | head -1)"
  echo "rrdcached: $(systemctl is-active rrdcached 2>/dev/null) pvestatd: $(systemctl is-active pvestatd 2>/dev/null)"
  grep -E '^(OPTS|BASE|JOURNAL|FLUSH|WRITE)' /etc/default/rrdcached 2>/dev/null | sed 's/^/rrdcached-default: /'
  for d in /var/lib/rrdcached/db/*; do
    [ -d "$d" ] || continue
    n=$(find "$d" -type f | wc -l)
    newest=$(find "$d" -type f -printf '%T@ %p\n' | sort -n | tail -1)
    oldest=$(find "$d" -type f -printf '%T@ %p\n' | sort -n | head -1)
    na=$(( now - ${newest%%.*} )); oa=$(( now - ${oldest%%.*} ))
    echo "dir $d files=$n newest_age=${na}s (${newest#* }) oldest_age=${oa}s (${oldest#* })"
  done
  h=$(hostname)
  for f in pve-node-9.0/$h pve2-node/$h; do
    p=/var/lib/rrdcached/db/$f
    [ -e "$p" ] && echo "node-file $p age=$(( now - $(stat -c %Y "$p") ))s size=$(stat -c %s "$p")"
  done
  echo "journal: $(ls -la /var/lib/rrdcached/journal 2>/dev/null | tail -n +2 | wc -l) entries"
  cfgs=$(ls /etc/zabbix/zabbix_agent2.conf /etc/zabbix/zabbix_agentd.conf /etc/zabbix/zabbix_agent2.d/*.conf /etc/zabbix/zabbix_agentd.d/*.conf /etc/zabbix/zabbix_agent2.d/plugins.d/*.conf 2>/dev/null)
  for c in $cfgs; do
    echo "zbx-cfg $c:"
    grep -vE '^\s*(#|$)' "$c" | grep -E '^(Server|ServerActive|Hostname|Include|UserParameter|AllowKey|DenyKey|Plugins\.SystemRun|EnableRemoteCommands|AllowRoot)' | sed 's/^/  /'
  done
  echo "zbx-service: agent2=$(systemctl is-active zabbix-agent2 2>/dev/null) agentd=$(systemctl is-active zabbix-agent 2>/dev/null) user=$(ps -o user= -C zabbix_agent2,zabbix_agentd 2>/dev/null | sort -u | tr '\n' ' ')"
  echo "zbx-can-read-node-file: $(su -s /bin/sh zabbix -c "test -r /var/lib/rrdcached/db/pve-node-9.0/$h && echo yes || echo no" 2>/dev/null)"
}
main 2>&1 | paste -sd"~" -
