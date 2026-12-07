#!/bin/sh
# Lists SHA256 fingerprints and comments of root's authorized_keys (and where the file points) and root's own public keys. Never prints key material. Read-only.
main() {
  f=/root/.ssh/authorized_keys
  if [ -e "$f" ]; then
    echo "file: $(readlink -f "$f") lines=$(grep -c . "$f") bytes=$(wc -c < "$f")"
    grep -o 'command="[^"]*"' "$f" | sort -u | sed 's/^/forced: /'
    ssh-keygen -lf "$f" 2>&1 | awk '{print "auth: " $2 " " $3 " " $4}'
  else
    echo "auth: none"
  fi
  for p in /root/.ssh/*.pub; do
    [ -f "$p" ] && ssh-keygen -lf "$p" 2>&1 | awk -v f="$(basename "$p")" '{print "own " f ": " $2 " " $3 " " $4}'
  done
}
main 2>&1 | paste -sd"~" -
