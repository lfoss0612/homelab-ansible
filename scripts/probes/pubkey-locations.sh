#!/bin/sh
# Every *.pub and private key file under /root/.ssh and /home/*/.ssh (subfolders included), with its fingerprint. Never prints key material. Read-only.
main() {
  find /root/.ssh /home/*/.ssh -type f 2>/dev/null | while IFS= read -r f; do
    case "$f" in *authorized_keys*|*known_hosts*|*config*) continue ;; esac
    fp=$(ssh-keygen -lf "$f" 2>/dev/null | awk '{print $2}')
    [ -n "$fp" ] && echo "$f $fp"
  done
}
main 2>&1 | paste -sd"~" -
