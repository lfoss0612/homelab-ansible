#!/bin/sh
# Shows effective PermitRootLogin, where it is set, and whether sshd_config includes sshd_config.d before that line (so a drop-in would win). Read-only.
main() {
  echo "effective: $(/usr/sbin/sshd -T -C user=root,host=desktop.home.lan,addr=10.10.5.198 2>&1 | awk '$1=="permitrootlogin"{print $2}')"
  grep -nE '^\s*(Include|PermitRootLogin|Match)\b' /etc/ssh/sshd_config 2>&1 | sed 's/^/main: /'
  grep -HnE '^\s*PermitRootLogin\b' /etc/ssh/sshd_config.d/*.conf 2>/dev/null | sed 's/^/dropin: /'
  echo "root keys: $(grep -cE '^[^#]*(ssh-|ecdsa-|sk-)' /root/.ssh/authorized_keys 2>/dev/null || echo 0)"
  [ -d /etc/openmediavault ] && echo "openmediavault: yes"
  echo "ssh units: service=$(systemctl is-active ssh.service 2>&1) socket=$(systemctl is-active ssh.socket 2>&1)"
}
main 2>&1 | paste -sd"~" -
