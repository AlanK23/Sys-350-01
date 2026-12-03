#!/usr/bin/env bash
# scripts/winrm-bootstrap.sh DISK DISK_BUS - offline WinRM bootstrap (run as root).
#
# The guide bootstraps each golden image by hand from its SPICE console. This
# does the same thing without a console, on the VM's OWN overlay disk (the
# golden image is never opened read-write):
#   1. copy winrm-bootstrap.ps1 to C:\mmehl-winrm-bootstrap.ps1
#   2. register a one-shot LocalSystem service (AlankWinRMBootstrap) that runs
#      it at boot; the script disables the service once it has succeeded
#   3. for a SATA disk, make sure the inbox AHCI driver (storahci) loads at
#      boot, so an image installed on virtio still finds its boot disk
set -Eeuo pipefail
DISK=${1:?disk}; BUS=${2:-virtio}
HERE=$(cd "$(dirname "$0")" && pwd)
export LIBGUESTFS_BACKEND=direct
log() { echo "[winrm-bootstrap $(basename "$DISK")] $*"; }
die() { echo "[winrm-bootstrap $(basename "$DISK")] ERROR: $*" >&2; exit 1; }
GF=(guestfish --format=qcow2 -a "$DISK")
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

ROOT=$("${GF[@]}" --ro run : inspect-os | sed -n 1p)
if [ -z "$ROOT" ]; then
  for part in $("${GF[@]}" --ro run : list-partitions 2>/dev/null); do
    if "${GF[@]}" --ro run : pread-device "$part" 8 3 2>/dev/null | grep -q 'FVE-FS'; then
      log "C: is BitLocker-encrypted ($part): no offline bootstrap; WinRM is enabled from the VM console"
      exit 0
    fi
  done
fi
[ -n "$ROOT" ] || die "no Windows installation found on the disk (BitLocker-encrypted?)"
log "Windows root filesystem: $ROOT"

# Copy the script. A Windows that was shut down with Fast Startup leaves a
# hibernation file, and ntfs-3g then mounts read-only; remove_hiberfile makes
# the next boot a cold boot, which is all a hibernated logged-off session is.
cp "$HERE/winrm-bootstrap.ps1" "$TMP/b.ps1"
copied=""
for opts in "" "remove_hiberfile"; do
  if "${GF[@]}" --rw run : mount-options "$opts" "$ROOT" / : upload "$TMP/b.ps1" /mmehl-winrm-bootstrap.ps1 2>"$TMP/err"; then
    copied=1; [ -n "$opts" ] && log "hibernation file removed (Fast Startup)"; break
  fi
done
if [ -z "$copied" ]; then
  "${GF[@]}" --rw run : ntfsfix "$ROOT" >/dev/null 2>&1 || true
  "${GF[@]}" --rw run : mount "$ROOT" / : upload "$TMP/b.ps1" /mmehl-winrm-bootstrap.ps1 2>"$TMP/err" \
    || die "cannot write to the Windows disk: $(cat "$TMP/err")"
fi
log "copied C:\\mmehl-winrm-bootstrap.ps1"

# Registry: write into the control set Windows boots from (HKLM\SYSTEM\Select
# Current). virt-win-reg can only add keys whose parent already exists.
reg() { virt-win-reg --format=qcow2 "$DISK" "$1" 2>/dev/null | tr -d '\r'; }
cur=$(reg 'HKLM\SYSTEM\Select' | sed -n 's/^"Current"=dword:0*\([0-9a-f]*\)$/\1/p')
[ -n "$cur" ] || die "cannot read HKLM\\SYSTEM\\Select from the image"
cs=$(printf 'ControlSet%03d' $((16#$cur)))
log "current control set: $cs"
ahci=""
if [ "$BUS" = "sata" ]; then
  ahci_key=$(reg "HKLM\\SYSTEM\\$cs\\Services\\storahci")
  grep -q '^"Start"' <<<"$ahci_key" && ahci=1
fi

{
  echo 'Windows Registry Editor Version 5.00'
  echo
  echo "[HKEY_LOCAL_MACHINE\\SYSTEM\\$cs\\Services\\AlankWinRMBootstrap]"
  echo '"Type"=dword:00000010'
  echo '"Start"=dword:00000002'
  echo '"ErrorControl"=dword:00000000'
  echo '"DisplayName"="Alank WinRM bootstrap (one-shot)"'
  echo '"ObjectName"="LocalSystem"'
  # cmd starts PowerShell detached and exits at once, so the service control
  # manager's 30-second start timeout never kills the bootstrap mid-run.
  echo '"ImagePath"="C:\\Windows\\System32\\cmd.exe /c start \"mmehl\" /b C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\\mmehl-winrm-bootstrap.ps1"'
  if [ -n "$ahci" ]; then
    echo
    echo "[HKEY_LOCAL_MACHINE\\SYSTEM\\$cs\\Services\\storahci]"
    echo '"Start"=dword:00000000'
    echo
    echo "[HKEY_LOCAL_MACHINE\\SYSTEM\\$cs\\Services\\storahci\\StartOverride]"
    echo '"0"=dword:00000000'
  fi
} > "$TMP/b.reg"
virt-win-reg --format=qcow2 --merge "$DISK" "$TMP/b.reg"
log "registered the one-shot service AlankWinRMBootstrap in $cs"
if [ -n "$ahci" ]; then log "storahci set to boot-start for the SATA disk"; fi
log "done"
