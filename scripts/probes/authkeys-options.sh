#!/bin/sh
# Per authorized_keys line of the ansible, claude and openclaw accounts: fingerprint, comment and option names (from= value shown, command= value hidden). Lines that are not keys show only their first word. Never prints key material. Read-only.
main() {
for u in ansible claude openclaw; do
  h=$(getent passwd "$u" | cut -d: -f6); [ -n "$h" ] || continue
  f="$h/.ssh/authorized_keys"; [ -f "$f" ] || continue
  n=0
  grep -vE '^[[:space:]]*(#|$)' "$f" | while IFS= read -r line; do
    n=$((n+1))
    fp=$(printf '%s\n' "$line" | ssh-keygen -lf /dev/stdin 2>/dev/null | awk '{print $2 " " $3}')
    first=$(printf '%s\n' "$line" | awk '{print $1}')
    case "$first" in ssh-*|ecdsa-*|sk-*) opts="-" ;; *) opts=$(printf '%s' "$first" | sed -e 's/command="[^"]*"/command=".."/g') ;; esac
    if [ -n "$fp" ]; then echo "$u $n: $fp opts=$opts"; else echo "$u $n: NOT A KEY (starts: $(printf '%s' "$first" | cut -c1-12))"; fi
  done
done
}
main 2>&1 | paste -sd"~" -
