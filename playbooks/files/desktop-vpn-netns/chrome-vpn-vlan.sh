#!/bin/bash

#exec sudo /usr/sbin/ip netns exec vpn-vlan sudo -u lfoss \
#  google-chrome --user-data-dir=/home/lfoss/.chrome-vpn-vlan "$@"

exec sudo /usr/sbin/ip netns exec vpn-vlan \
  sudo -u lfoss \
  env DISPLAY=:0 \
      XDG_RUNTIME_DIR=/run/user/1000 \
      DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus \
      XDG_CURRENT_DESKTOP=KDE \
      google-chrome --user-data-dir=/home/lfoss/.chrome-vpn-vlan "$@"
