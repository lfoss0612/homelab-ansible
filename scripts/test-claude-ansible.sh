#!/usr/bin/env bash
# Tests for scripts/claude-ansible's allow list. Runs locally against a throwaway fake repo;
# nothing is executed (CLAUDE_ANSIBLE_TEST=1 prints the command instead). Exit 1 on any failure.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
wrapper="$here/claude-ansible"
fake="$(mktemp -d)"
trap 'rm -rf "$fake"' EXIT
mkdir -p "$fake/playbooks/users" "$fake/scripts/probes"
touch "$fake/playbooks/site.yml" "$fake/playbooks/users/lfoss-user.yml" "$fake/scripts/probes/versions.sh"

fails=0
caller=claude
check() {
  # $1 = expect (ok|deny), rest = wrapper args
  local expect="$1"; shift
  if CLAUDE_ANSIBLE_TEST=1 CLAUDE_ANSIBLE_TEST_REPO="$fake" CLAUDE_ANSIBLE_TEST_CALLER="$caller" "$wrapper" "$@" >/dev/null 2>&1; then got=ok; else got=deny; fi
  if [ "$got" != "$expect" ]; then
    echo "FAIL [$caller] ($expect expected, got $got): $*"; fails=$((fails + 1))
  fi
}

# allowed
check ok   playbook playbooks/site.yml
check ok   playbook playbooks/site.yml --check --diff
check ok   playbook playbooks/users/lfoss-user.yml --tags keys -e confirm_pve_router=true
check ok   playbook playbooks/site.yml --limit 'all:!api_managed' -v
check ok   playbook playbooks/site.yml -l 'zabbix.home.lan:vscode.home.lan' --skip-tags gateway
check ok   playbook playbooks/site.yml -e ansible_user=ansible
check ok   playbook playbooks/site.yml -e snapshot_name=pre-cuda-13-5-20261206 -e reboot_go=true
check ok   playbook playbooks/site.yml -e rke2_node=k8s-worker.home.lan -e rke2_target=v1.36.7+rke2r1 -e rke2_go=true
check ok   playbook playbooks/site.yml -e rke2_node=k8s-master.home.lan -e rke2_target=v1.36.7+rke2r1 -e rke2_allow_control_plane=true -e rke2_etcd_save=true
check ok   playbook playbooks/site.yml -e k8s_prebackup_label=argocd-10-20-12 -e k8s_prebackup_argocd=true -e k8s_prebackup_namespaces=open-webui,yugabytedb -e k8s_prebackup_ysql_db=openwebui -e k8s_prebackup_max_gb=100 -e k8s_prebackup_go=true
check ok   playbook playbooks/site.yml -e k8s_engine_version=v1.13.1 -e k8s_engine_volume=pvc-a33fecf3-0af3-4b7c-b613-7db2919ef955,pvc-d3bf9031-restored -e k8s_engine_timeout=300 -e k8s_engine_go=true
check ok   playbook playbooks/site.yml -e openclaw_version=2026.12.3 -e openclaw_approve_confirm=true -e target_host=pve.home.lan
check ok   playbook playbooks/site.yml -e os_update_hosts=zabbix.home.lan -e confirm_protected_vmids=106,104 -e bootstrap_vmid=120
check ok   playbook playbooks/site.yml -e vm_host=pve.home.lan -e vm_vmid=111 -e vm_power_target=start
check ok   playbook playbooks/site.yml -e vm_host=pve.home.lan -e vm_vmid=111 -e vm_power_target=stop -e vm_stop_go=true -e confirm_protected_vmids=true
check ok   probe versions
check ok   probe versions 'zabbix.home.lan'
check ok   inventory --list
check ok   inventory --graph openclaw_nodes
check ok   inventory --host zabbix.home.lan --vars
check ok   sync

# denied: paths
check deny playbook /tmp/x.yml
check deny playbook playbooks/../tmp/x.yml
check deny playbook playbooks/missing.yml
check deny playbook playbooks//site.yml
check deny playbook playbooks/site.yml playbooks/site.yml
# denied: options that load code, keys or other inventories
check deny playbook playbooks/site.yml -i /tmp/inv
check deny playbook playbooks/site.yml --vault-password-file /tmp/p
check deny playbook playbooks/site.yml --private-key /tmp/k
check deny playbook playbooks/site.yml -u root
check deny playbook playbooks/site.yml --become-user root
check deny playbook playbooks/site.yml --ssh-common-args=-oProxyCommand=x
check deny playbook playbooks/site.yml -M /tmp/modules
# denied: extra vars
check deny playbook playbooks/site.yml -e @/tmp/vars.yml
check deny playbook playbooks/site.yml -e 'x={{ lookup("pipe","id") }}'
check deny playbook playbooks/site.yml -e lfoss_key_files=/tmp/evil.pub
check deny playbook playbooks/site.yml -e ansible_ssh_executable=x
check deny playbook playbooks/site.yml -e ansible_become_user=root
check deny playbook playbooks/site.yml -e ansible_user=root
check deny playbook playbooks/site.yml -e 'a=b c'
check deny playbook playbooks/site.yml -e claude_extra_groups=ansible
check deny playbook playbooks/site.yml -e claude_hosts=all
check deny playbook playbooks/site.yml -e openclaw_sudo_commands=ALL
check deny playbook playbooks/site.yml -e openclaw_read_groups=sudo
check deny playbook playbooks/site.yml -e openclaw_key_from=0.0.0.0
check deny playbook playbooks/site.yml -e zabbix_api_cred=x
check deny playbook playbooks/site.yml -e smart_monitor_exec_on_error=x
check deny playbook playbooks/site.yml -e openclaw_decommission_purge_user=true
check deny playbook playbooks/site.yml -e some_new_switch=1
check deny playbook playbooks/site.yml -e
check deny playbook playbooks/site.yml --extra-vars '{"a":1}'
# denied: limit/tags injection
check deny playbook playbooks/site.yml --limit @/tmp/hosts
check deny playbook playbooks/site.yml --limit '~.*'
check deny playbook playbooks/site.yml --tags 'a b'
# denied: probes and inventory
check deny probe ../x
check deny probe missing
check deny probe versions '@/tmp/x'
check deny probe versions all extra
check deny inventory -i /tmp/inv --list
check deny inventory --list --output /tmp/x
check deny inventory
# denied: other subcommands
check deny adhoc all -m shell -a id
check deny sync now
check deny ''

# openclaw: dry runs, probes and inventory only
caller=openclaw
check ok   playbook playbooks/site.yml --check --diff
check ok   playbook playbooks/site.yml -C -l zabbix.home.lan
check ok   playbook playbooks/site.yml --list-hosts
check ok   probe versions
check ok   inventory --list
check deny playbook playbooks/site.yml
check deny playbook playbooks/site.yml --diff
check deny playbook playbooks/site.yml -e reboot_go=true
check deny sync
check deny playbook playbooks/site.yml --check -i /tmp/inv
caller=claude

if [ "$fails" -eq 0 ]; then echo "claude-ansible: all checks passed"; else echo "$fails check(s) failed"; exit 1; fi
