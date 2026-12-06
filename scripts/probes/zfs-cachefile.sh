#!/bin/sh
# Shows ZFS pool cachefile settings, what /etc/zfs/zpool.cache holds, the import units and boot-time import errors. Read-only.
main() {
  zpool list -H -o name,health 2>&1 | sed 's/^/pool: /'
  zpool get -H -o name,value cachefile 2>&1 | sed 's/^/cachefile-prop: /'
  ls -la --time-style=+%F_%T /etc/zfs/zpool.cache 2>&1 | sed 's/^/cache-file: /'
  [ -s /etc/zfs/zpool.cache ] && zdb -C -U /etc/zfs/zpool.cache 2>/dev/null | grep -E "^[^ ].*:$" | sed 's/^/cache-contains: /'
  for u in zfs-import-cache zfs-import-scan zfs-import.target zfs-mount; do
    echo "unit $u: enabled=$(systemctl is-enabled $u 2>&1) active=$(systemctl is-active $u 2>&1)"
  done
  for u in $(systemctl list-units --all --plain --no-legend 'zfs-import@*' 2>/dev/null | awk '{print $1}'); do
    echo "unit $u: enabled=$(systemctl is-enabled $u 2>&1) active=$(systemctl is-active $u 2>&1)"
  done
  echo "boot: $(journalctl --list-boots --no-pager 2>/dev/null | tail -1)"
  journalctl -b --no-pager -o short-iso 2>/dev/null | grep -iE "zfs-import|zpool|no such pool|cannot import" | head -15 | sed 's/^/journal: /'
  echo "initramfs-cache: $(lsinitramfs /boot/initrd.img-$(uname -r) 2>/dev/null | grep -c zpool.cache)"
  grep -E "^(ZPOOL_IMPORT|ZPOOL_CACHE)" /etc/default/zfs 2>/dev/null | sed 's/^/default-zfs: /'
  echo "rootfs: $(findmnt -n -o SOURCE,FSTYPE /)"
}
main 2>&1 | paste -sd"~" -
