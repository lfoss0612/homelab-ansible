#!/bin/bash
# CUDA toolkit upgrade planning dump (gzip+base64 on one line; decode locally with base64 -d | gunzip).
# Read-only: no apt-get update, only apt-get -s (simulate). Run through:
#   scripts/ansible-on-cockpit.sh probe cuda-upgrade-plan k8s-worker-2.home.lan
out=$(mktemp)
{
  s() { echo; echo "===== $* ====="; }
  s "nvidia-smi (header)"; nvidia-smi 2>&1 | head -12
  s "nvidia-smi -q | grep driver/cuda"; nvidia-smi -q 2>&1 | grep -i -E 'driver version|cuda'
  s "uname -r"; uname -r
  s "readlink -f /usr/local/cuda"; readlink -f /usr/local/cuda
  s "nvcc --version | tail -2"; /usr/local/cuda/bin/nvcc --version 2>&1 | tail -2
  s "update-alternatives --display cuda"; update-alternatives --display cuda 2>&1
  s "ls -d /usr/local/cuda*"; ls -d /usr/local/cuda* 2>&1
  s "dpkg-query cuda-related"; dpkg-query -W -f='${db:Status-Abbrev} ${Package} ${Version}\n' 2>/dev/null | grep -E 'cuda|nvidia|nsight|cudnn|nccl|tensorrt'
  s "apt-cache policy"; apt-cache policy cuda-toolkit-13-5 cuda-toolkit-13-4 cuda-toolkit cuda-13-5 nvidia-driver-620-open 2>&1
  s "apt-cache madison cuda-toolkit-13-5 | head"; apt-cache madison cuda-toolkit-13-5 2>&1 | head
  s "ls -la /var/lib/apt/lists/ | grep -i cuda"; ls -la /var/lib/apt/lists/ | grep -i cuda
  sim=$(apt-get -s install cuda-toolkit-13-5 2>&1)
  s "apt-get -s install cuda-toolkit-13-5 (Inst/Remv/Conf, first 150)"; echo "$sim" | grep -E '^(Inst|Remv|Conf)' | awk '{print $1,$2,$3,$4}' | head -150
  s "simulation counts"; echo "Inst=$(echo "$sim" | grep -c '^Inst ') Remv=$(echo "$sim" | grep -c '^Remv ') Conf=$(echo "$sim" | grep -c '^Conf ')"
  s "simulation non-Inst/Conf lines (errors/notes)"; echo "$sim" | grep -v -E '^(Inst|Conf) ' | tail -25
  s "FLAG: Remv lines"; echo "$sim" | grep '^Remv ' || echo "(none)"
  s "FLAG: driver/kernel packages in Inst"; echo "$sim" | grep '^Inst ' | grep -E 'nvidia-driver|libnvidia|nvidia-dkms|nvidia-kernel|linux-image|linux-headers|linux-modules' || echo "(none)"
  s "apt-mark showhold"; apt-mark showhold
  s "df -h / /usr/local"; df -h / /usr/local
  s "free -h"; free -h
  s "processes mapping /usr/local/cuda"
  for f in $(grep -l '/usr/local/cuda' /proc/[0-9]*/maps 2>/dev/null | head); do
    p=${f#/proc/}; p=${p%/maps}; echo "$p $(cat /proc/$p/comm 2>/dev/null) $(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null | cut -c1-150)"
  done
  echo "(end)"
  s "ls /etc/ld.so.conf.d/"; ls /etc/ld.so.conf.d/
  s "cat /etc/ld.so.conf.d/*cuda*"; cat /etc/ld.so.conf.d/*cuda* 2>/dev/null
  s "grep -rl cuda systemd/profile.d/environment"; grep -rl 'cuda' /etc/systemd/system /etc/profile.d /etc/environment 2>/dev/null; echo "(end)"
} > "$out" 2>&1
gzip -c "$out" | base64 -w0; echo
rm -f "$out"
