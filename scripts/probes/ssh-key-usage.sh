#!/bin/sh
# Which keys actually logged in over the last 30 days: counts of sshd "Accepted publickey" by user, source IP and fingerprint, plus password logins by user. Read-only.
main() {
  { journalctl -q --since "-30d" _COMM=sshd 2>/dev/null; journalctl -q --since "-30d" _COMM=sshd-session 2>/dev/null; } \
   | awk '/Accepted publickey for/ { for(i=1;i<=NF;i++){ if($i=="for")u=$(i+1); if($i=="from")ip=$(i+1); if($i ~ /^SHA256:/)fp=substr($i,8,6) } print "key " u " " ip " " fp }
          /Accepted password for/ { for(i=1;i<=NF;i++){ if($i=="for")u=$(i+1); if($i=="from")ip=$(i+1) } print "pw " u " " ip }' \
   | sort | uniq -c | sort -rn | awk '{c=$1; $1=""; print substr($0,2) " x" c}'
}
main 2>&1 | paste -sd"~" -
