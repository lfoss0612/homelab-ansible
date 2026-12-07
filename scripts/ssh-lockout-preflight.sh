#!/bin/sh
# Lockout guard for sshd changes (used by playbooks/deploy-ssh-root-key-only.yml, also fine to run
# by hand as root). Read-only. Prints one "FAIL: ..." line per problem and exits 1 if there is
# any, so the play stops on that host BEFORE it changes anything.
#
# Checks that lfoss can still get in and become root after root loses password SSH:
#   - lfoss's authorized_keys holds the fleet key ($1, a SHA256 fingerprint)
#   - sshd StrictModes would accept it (home, .ssh and authorized_keys owned by lfoss/root and
#     not group/other-writable)
#   - lfoss has a usable password (the fallback) and sshd allows password + publickey for lfoss
#   - lfoss can sudo to root (sudoers.d/lfoss or the sudo/wheel group)
# and, with "post" as $2, that sshd now gives root prohibit-password and lfoss unchanged access.
want_fp="$1"; phase="${2:-pre}"
fail=0
bad() { echo "FAIL: $*"; fail=1; }

h=$(getent passwd lfoss | cut -d: -f6)
[ -n "$h" ] || { echo "FAIL: no lfoss account"; exit 1; }
ak="$h/.ssh/authorized_keys"

if [ -f "$ak" ]; then
  ssh-keygen -lf "$ak" 2>/dev/null | awk '{print $2}' | grep -qxF "$want_fp" || bad "fleet key $want_fp not in $ak"
else
  bad "$ak missing"
fi

for p in "$h" "$h/.ssh" "$ak"; do
  [ -e "$p" ] || continue
  o=$(stat -c %U "$p"); m=$(stat -c %a "$p")
  case "$o" in lfoss|root) ;; *) bad "$p owned by $o (StrictModes rejects)";; esac
  # group- or other-writable (2nd/3rd octal digit has the 2 bit)
  g=$(( (0$m / 8) % 8 )); w=$(( 0$m % 8 ))
  [ $((g & 2)) -eq 0 ] && [ $((w & 2)) -eq 0 ] || bad "$p mode $m is group/other-writable (StrictModes rejects)"
done

pw=$(getent shadow lfoss | cut -d: -f2)
case "$pw" in ''|'!'*|'*'*) bad "lfoss has no usable password (no fallback if the key fails)";; esac

t=$(/usr/sbin/sshd -T -C user=lfoss,host=desktop.home.lan,addr=10.10.5.198 2>&1)
eff() { echo "$t" | awk -v k="$1" '$1==k{print $2}'; }
[ "$(eff passwordauthentication)" = yes ] || bad "sshd does not allow password login for lfoss"
[ "$(eff pubkeyauthentication)" = yes ] || bad "sshd does not allow key login for lfoss"

if grep -qsE '^\s*lfoss\s+ALL\s*=\s*\(ALL(:ALL)?\)' /etc/sudoers.d/lfoss; then :
elif id -nG lfoss | tr ' ' '\n' | grep -qxE 'sudo|wheel'; then :
else bad "lfoss cannot sudo to root"
fi

if [ "$phase" = post ]; then
  r=$(/usr/sbin/sshd -T -C user=root,host=desktop.home.lan,addr=10.10.5.198 2>&1 | awk '$1=="permitrootlogin"{print $2}')
  case "$r" in prohibit-password|without-password) ;; *) bad "root PermitRootLogin is '$r' after the change";; esac
  systemctl is-active --quiet ssh.service || systemctl is-active --quiet ssh.socket || bad "ssh is not running"
fi

[ $fail -eq 0 ] && echo "OK ($phase): lfoss key + password + sudo usable"
exit $fail
