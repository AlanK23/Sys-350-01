#!/usr/bin/env bash
# tests/smoke.sh <student> vms|all - prove the Windows guests answer.
#   bash ../tests/smoke.sh mmehl vms        (run from ansible/)
# Checks, per guest: the libvirt domain is running, TCP 5985 answers on the
# inventory address, and Ansible gets pong over WinRM. Then the domain checks:
# the DC is a domain controller for <student>.local and the client is joined.
set -uo pipefail
student=${1:?usage: smoke.sh <student> vms|all}; mode=${2:-vms}
LAB=$(cd "$(dirname "$0")/.." && pwd)
[ -x "$LAB/.venv/bin/ansible" ] && export PATH="$LAB/.venv/bin:$PATH"
export LIBVIRT_DEFAULT_URI=qemu:///system
cd "$LAB/ansible" || exit 2
case "$mode" in
  vms|all) ;;
  services|linux) echo "SKIP  $mode: the companion Linux lab's checks (not part of this lab)"; exit 0 ;;
  *) echo "usage: smoke.sh <student> vms|all" >&2; exit 2 ;;
esac
if virsh list --all >/dev/null 2>&1; then V() { virsh "$@"; }; else V() { sudo -n virsh "$@"; }; fi
pass=0; fail=0
ok()  { printf 'PASS  %s\n' "$*"; pass=$((pass + 1)); }
bad() { printf 'FAIL  %s\n' "$*"; fail=$((fail + 1)); }
inv() { awk -v h="$1" '$1 == h { sub("ansible_host=", "", $2); print $2 }' inventory.ini; }
var() { sed -n "s/^$1=//p" inventory.ini; }

[ -f inventory.ini ] || { bad "ansible/inventory.ini missing (run terraform apply)"; exit 1; }
domain=$(var ad_domain)
[ "$domain" = "$student.local" ] && ok "inventory ad_domain=$domain" || bad "inventory ad_domain=$domain (expected $student.local)"

for pair in "dc:$student-win2025core" "client:$student-win11"; do
  host=${pair%%:*}; vm=${pair#*:}; ip=$(inv "$host")
  st=$(V domstate "$vm" 2>/dev/null | sed -n 1p)
  [ "$st" = "running" ] && ok "$vm is running" || bad "$vm state: ${st:-missing}"
  if timeout 5 bash -c "exec 3<>/dev/tcp/$ip/5985" 2>/dev/null; then ok "$host $ip TCP 5985 open"; else bad "$host $ip TCP 5985 closed"; fi
  r=$(ansible -i inventory.ini "$host" -m ansible.windows.win_ping -o 2>/dev/null)
  if grep -qE '"ping": ?"pong"' <<<"$r"; then
    ok "$host win_ping pong"
  else
    bad "$host win_ping"
  fi
done

r=$(ansible -i inventory.ini dc -m ansible.windows.win_shell -o \
     -a '$c = Get-CimInstance Win32_ComputerSystem; "$($c.Name) role=$($c.DomainRole) domain=$($c.Domain)"' 2>/dev/null)
grep -qiE "role=(4|5) domain=$domain" <<<"$r" && ok "dc is a domain controller for $domain" || bad "dc domain check: $r"
r=$(ansible -i inventory.ini client -m ansible.windows.win_shell -o \
     -a '$c = Get-CimInstance Win32_ComputerSystem; "$($c.Name) joined=$($c.PartOfDomain) domain=$($c.Domain)"' 2>/dev/null)
grep -qiE "joined=True domain=$domain" <<<"$r" && ok "client is joined to $domain" || bad "client domain check: $r"

echo
if [ "$fail" -eq 0 ]; then echo "SMOKE PASSED: $pass checks"; exit 0; fi
echo "SMOKE FAILED: $fail of $((pass + fail)) checks"; exit 1
