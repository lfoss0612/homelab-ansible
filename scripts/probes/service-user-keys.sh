#!/bin/sh
# For the ansible, claude and openclaw accounts: shell, password status, authorized_keys fingerprints and own public keys. Never prints key material. Read-only.
for u in ansible claude openclaw; do
  e=$(getent passwd "$u")
  if [ -z "$e" ]; then echo "$u: no account"; continue; fi
  h=$(echo "$e" | cut -d: -f6); sh=$(echo "$e" | cut -d: -f7)
  pw=$(passwd -S "$u" 2>/dev/null | awk '{print $2}')
  echo "$u: shell=$sh pw=${pw:-?}"
  if [ -f "$h/.ssh/authorized_keys" ]; then
    n=$(grep -cvE '^[[:space:]]*(#|$)' "$h/.ssh/authorized_keys")
    echo "$u auth count=$n"
    ssh-keygen -lf "$h/.ssh/authorized_keys" 2>/dev/null | awk -v u="$u" '{print u " auth: " $2 " " $3 " " $4}'
  else
    echo "$u auth: none"
  fi
  for p in "$h"/.ssh/*.pub; do
    [ -f "$p" ] && ssh-keygen -lf "$p" 2>&1 | awk -v u="$u" -v f="$(basename "$p")" '{print u " own " f ": " $2 " " $3 " " $4}'
  done
done 2>&1 | paste -sd"~" -
