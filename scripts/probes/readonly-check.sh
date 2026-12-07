#!/bin/sh
# For claude and openclaw: groups, sudo rules, and system paths they could write through a supplementary group (outside their home, /tmp, /var/tmp, /dev, /proc, /sys, /run). Read-only.
main() {
for u in claude openclaw; do
  getent passwd "$u" >/dev/null || { echo "$u: no account"; continue; }
  g=$(id -nG "$u" | tr ' ' '\n' | grep -vx "$u" | tr '\n' ' ')
  s=$(sudo -l -U "$u" 2>/dev/null | sed -n '/may run the following/,$p' | grep -v 'may run' | sed 's/^ *//' | paste -sd';' -)
  echo "$u groups: ${g:-none} | sudo: ${s:-none}"
  for grp in $g; do
    f=$(find / -xdev \( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path /tmp -o -path /var/tmp -o -path "/home/$u" \) -prune -o -group "$grp" -perm -g+w -print 2>/dev/null | head -200)
    n=$(printf '%s' "$f" | grep -c .)
    f=$(printf "%s\n" "$f" | while IFS= read -r p; do [ -n "$p" ] && runuser -u "$u" -- test -w "$p" && echo "$p"; done); n=$(printf "%s" "$f" | grep -c .)
    [ "$n" -gt 0 ] && echo "$u writable via $grp: $n e.g. $(printf '%s\n' "$f" | head -3 | tr '\n' ' ')"
  done
done
}
main 2>&1 | paste -sd"~" -
