#!/bin/sh
# What the claude account can do on this host: shell, groups, sudo rules, sshd forcecommand/forwarding, password state. Read-only.
main() {
  e=$(getent passwd claude) || { echo "no claude account"; return; }
  echo "shell=$(echo "$e" | cut -d: -f7) pw=$(passwd -S claude 2>/dev/null | awk '{print $2}')"
  echo "groups: $(id -nG claude)"
  sudo -l -U claude 2>&1 | sed -n '/may run the following/,$p' | grep -v 'may run the following' | sed 's/^ */sudo: /' | head -12
  sudo -l -U claude 2>&1 | grep -q 'not allowed' && echo "sudo: none"
  /usr/sbin/sshd -T -C user=claude,host=desktop.home.lan,addr=10.10.5.198 2>/dev/null | grep -E '^(forcecommand|allowtcpforwarding|permittty|chrootdirectory) ' | sed 's/^/sshd: /'
}
main 2>&1 | paste -sd"~" -
