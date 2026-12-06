#!/bin/sh
# Effective sshd auth settings per account (claude, lfoss, root, ansible), which accounts have authorized keys (counts and options, never keys), drop-ins that set auth options, and virt type. Read-only.
main() {
  echo "virt=$(systemd-detect-virt 2>/dev/null || echo none) os=$(. /etc/os-release; echo $ID$VERSION_ID) sshd=$(dpkg-query -W -f '${Version}' openssh-server 2>/dev/null)"
  for u in claude lfoss root ansible; do
    getent passwd $u >/dev/null || { echo "$u: no-account"; continue; }
    t=$(/usr/sbin/sshd -T -C user=$u,host=desktop.home.lan,addr=10.10.5.198 2>&1 | awk '$1~/^(passwordauthentication|kbdinteractiveauthentication|permitrootlogin|authenticationmethods|pubkeyauthentication)$/{printf "%s=%s ",substr($1,1,8),$2}')
    h=$(getent passwd $u | cut -d: -f6)
    k=0; [ -f "$h/.ssh/authorized_keys" ] && k=$(grep -cE '^[^#]*(ssh-|ecdsa-|sk-)' "$h/.ssh/authorized_keys")
    pw=$(getent shadow $u | cut -d: -f2 | cut -c1-1); case "$pw" in '!'|'*'|'') pw=locked/none;; *) pw=set;; esac
    echo "$u: keys=$k pw=$pw $t"
  done
  h=$(getent passwd claude | cut -d: -f6)
  [ -n "$h" ] && [ -f "$h/.ssh/authorized_keys" ] && awk '{for(i=1;i<=NF;i++) if($i ~ /^ssh-|^ecdsa-/){print "claude-key: opts=[" (i>1?$1:"") "] comment=" $(i+2); break}}' "$h/.ssh/authorized_keys"
  grep -HiE '^\s*(PasswordAuthentication|KbdInteractiveAuthentication|ChallengeResponseAuthentication|PermitRootLogin|AuthenticationMethods|Match)\b' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | sed 's/^/cfg: /'
}
main 2>&1 | paste -sd"~" -
