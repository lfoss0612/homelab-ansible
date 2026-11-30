#!/bin/sh
# Shows resolved routing (link domains, DefaultRoute) and who answers internal/public names. Read-only.
out=""
add() { out="$out | $*"; }
add "status: $(resolvectl status 2>&1 | grep -E 'Global|Link|Current DNS|DNS Servers|DNS Domain|Default Route|Protocols' | tr -s ' ' | tr '\n' ';')"
for n in zabbix.home.lan opnsense.home.lan grafana.fosshomelab.duckdns.org api.telegram.org github.com; do
  add "$n: $(resolvectl query "$n" 2>&1 | tr -s ' ' | tr '\n' ';')"
done
add "ptr 10.0.5.1: $(resolvectl query 10.0.5.1 2>&1 | tr -s ' ' | tr '\n' ';')"
add "hosts: $(grep -v '^#' /etc/hosts | grep -E 'zabbix|home.lan' | tr -s ' ' | tr '\n' ';')"
add "zabbix-server: $(systemctl is-active zabbix-server 2>/dev/null) agent2: $(systemctl is-active zabbix-agent2 2>/dev/null) agent: $(systemctl is-active zabbix-agent 2>/dev/null)"
add "ui: $(curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://127.0.0.1/zabbix/ 2>&1)"
echo "$out"
