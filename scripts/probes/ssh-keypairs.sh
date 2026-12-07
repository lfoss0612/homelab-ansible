#!/bin/sh
# Lists every SSH key pair under /root/.ssh and /home/*/.ssh (path, fingerprint, comment; never key material) and where a key file name is referenced in ssh configs, cron, systemd units or /etc. Read-only.
main() {
  for d in /root/.ssh /home/*/.ssh; do
    [ -d "$d" ] || continue
    for k in "$d"/*; do
      [ -f "$k" ] || continue
      case "$k" in *.pub|*/authorized_keys*|*/known_hosts*|*/config*|*/environment) continue ;; esac
      head -c 40 "$k" 2>/dev/null | grep -q 'PRIVATE KEY' || continue
      fp=$(ssh-keygen -lf "$k.pub" 2>/dev/null || ssh-keygen -lf "$k" 2>/dev/null || echo "? (encrypted, no .pub)")
      enc=$(ssh-keygen -y -P '' -f "$k" >/dev/null 2>&1 && echo no-passphrase || echo passphrase-or-unreadable)
      echo "key: $k $(echo "$fp" | awk '{print $2, $3}') $enc mtime=$(date -r "$k" +%F)"
      b=$(basename "$k")
      refs=$(grep -rlsF "$b" "$d/config" /etc/ssh/ssh_config /etc/ssh/ssh_config.d /etc/cron* /var/spool/cron /etc/systemd/system /etc/pve/storage.cfg /etc/proxmox-backup /etc/openmediavault/config.xml 2>/dev/null | tr '\n' ' ')
      [ -n "$refs" ] && echo "  referenced-in: $refs"
    done
  done
}
main 2>&1 | paste -sd"~" -
