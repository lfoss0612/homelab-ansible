#!/bin/sh
# Can claude or openclaw act as lfoss? sudo/su runas lfoss, lfoss home and dotfiles writable or private keys readable by them, lfoss password state. Read-only.
main() {
  h=$(getent passwd lfoss | cut -d: -f6); [ -n "$h" ] || { echo "no lfoss"; return; }
  echo "lfoss home $(stat -c '%a %U:%G' "$h") ssh $(stat -c '%a' "$h/.ssh" 2>/dev/null) pw=$(passwd -S lfoss | awk '{print $2}')"
  for u in claude openclaw; do
    getent passwd "$u" >/dev/null || { echo "$u: no account"; continue; }
    r=""
    sudo -l -U "$u" 2>/dev/null | grep -qE '\((ALL|lfoss|root)[,)]|\(ALL :' && r="$r sudo-runas-lfoss-or-root"
    for p in "$h" "$h/.ssh" "$h/.ssh/authorized_keys" "$h/.bashrc" "$h/.profile" "$h/.bash_profile" "$h/.config" "$h/.config/systemd" "$h/.local/bin"; do
      [ -e "$p" ] || continue
      runuser -u "$u" -- test -w "$p" 2>/dev/null && r="$r write:$p"
    done
    for k in "$h"/.ssh/id_* "$h"/.ssh/*/id_* "$h"/.ssh/retired-*/*; do
      [ -f "$k" ] && runuser -u "$u" -- test -r "$k" 2>/dev/null && r="$r read:$k"
    done
    w=$(find "$h" -xdev -maxdepth 4 \( -perm -o+w -o -perm -g+w \) ! -type l 2>/dev/null | while IFS= read -r p; do runuser -u "$u" -- test -w "$p" 2>/dev/null && echo "$p"; done | head -3 | tr '\n' ' ')
    [ -n "$w" ] && r="$r writable-in-home: $w"
    for s in /run/user/$(id -u lfoss)/*; do [ -S "$s" ] && runuser -u "$u" -- test -w "$s" 2>/dev/null && r="$r socket:$s"; done
    echo "$u -> lfoss: ${r:-none}"
  done
}
main 2>&1 | paste -sd"~" -
