#!/bin/sh
# Lists SHA256 fingerprints and comments of lfoss's authorized_keys and of lfoss's own public keys (~/.ssh/*.pub). Never prints key material. Read-only.
main() {
  h=$(getent passwd lfoss | cut -d: -f6)
  [ -n "$h" ] || { echo "no lfoss account"; return; }
  if [ -f "$h/.ssh/authorized_keys" ]; then
    ssh-keygen -lf "$h/.ssh/authorized_keys" 2>&1 | awk '{print "auth: " $2 " " $3 " " $4}'
  else
    echo "auth: none"
  fi
  for p in "$h"/.ssh/*.pub; do
    [ -f "$p" ] && ssh-keygen -lf "$p" 2>&1 | awk -v f="$(basename "$p")" '{print "own " f ": " $2 " " $3 " " $4}'
  done
}
main 2>&1 | paste -sd"~" -
