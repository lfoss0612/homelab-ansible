#!/bin/sh
# Shows the Claude access-control state: sshd drop-ins and effective settings for claude/lfoss, sudoers.d files and parse warnings, claude account, key options (keys stripped), audit timer/units. Read-only.
main() {
  ls -l /etc/ssh/sshd_config.d/ 2>&1 | sed 's/^/dropin-dir: /'
  for f in /etc/ssh/sshd_config.d/*.conf; do
    [ -f "$f" ] && grep -v '^\s*#' "$f" | grep -v '^\s*$' | sed "s|^|dropin $(basename "$f"): |"
  done
  grep -nEv '^\s*(#|$)' /etc/ssh/sshd_config 2>&1 | sed 's/^/sshd_config: /'
  for u in claude lfoss; do
    /usr/sbin/sshd -T -C user=$u,host=desktop.home.lan,addr=10.10.5.198 2>&1 \
      | grep -E '^(loglevel|authenticationmethods|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|allowtcpforwarding|allowagentforwarding|x11forwarding|permitrootlogin|allowusers|allowgroups|usepam) ' \
      | sed "s/^/sshd-T $u: /"
  done
  echo "sshd-t: $(/usr/sbin/sshd -t 2>&1 && echo ok)"
  echo "ssh units: service=$(systemctl is-active ssh.service 2>&1) socket=$(systemctl is-active ssh.socket 2>&1) socket-enabled=$(systemctl is-enabled ssh.socket 2>&1)"
  ls -l /etc/sudoers.d/ 2>&1 | sed 's/^/sudoers.d: /'
  for f in /etc/sudoers.d/*; do
    [ -f "$f" ] && grep -nEv '^\s*(#|$)' "$f" | sed "s|^|sudoers $(basename "$f"): |"
  done
  /usr/sbin/visudo -c 2>&1 | sed 's/^/visudo-c: /'
  echo "sudo: $(sudo -V 2>&1 | head -1) | alt=$(readlink -f /usr/bin/sudo)"
  echo "getent claude: $(getent passwd claude)"
  echo "groups claude: $(id -nG claude 2>&1)"
  h=$(getent passwd claude | cut -d: -f6)
  [ -n "$h" ] && ls -la "$h/.ssh" 2>&1 | sed 's/^/claude .ssh: /'
  [ -f "$h/.ssh/authorized_keys" ] && awk '{for(i=1;i<=NF;i++) if($i ~ /^ssh-|^ecdsa-/){print "claude key: opts=[" (i>1?$1:"") "] type=" $i " comment=" $(i+2); break}}' "$h/.ssh/authorized_keys"
  lh=$(getent passwd lfoss | cut -d: -f6)
  [ -n "$lh" ] && echo "lfoss authorized_keys lines: $(grep -c . "$lh/.ssh/authorized_keys" 2>&1)"
  systemctl list-timers --all --no-pager 2>/dev/null | grep -i claude | sed 's/^/timer: /'
  ls /etc/systemd/system 2>/dev/null | grep -i claude | sed 's/^/unit-file: /'
  ls /usr/local/bin 2>/dev/null | grep -i claude | sed 's/^/usr-local-bin: /'
  [ -f /opt/ansible/playbooks/audit-claude-access.yml ] && echo "audit playbook in /opt/ansible: present"
  echo "zabbix_sender: $(command -v zabbix_sender || echo missing)"
}
main 2>&1 | paste -sd"~" -
