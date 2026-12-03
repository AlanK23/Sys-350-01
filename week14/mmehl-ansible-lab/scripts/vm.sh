#!/usr/bin/env bash
# scripts/vm.sh - the libvirt side of main.tf Phase 4. Called by terraform:
#   vm.sh create    (env: VM_NAME VM_OS VM_IP VM_MAC VIEWER_PORT GOLDEN BOOT
#                         DISK_BUS NIC_MODEL MEMORY_MB VCPU NETWORK DISK_DIR)
#   vm.sh destroy   (env: VM_NAME VM_IP VM_MAC NETWORK DISK_DIR)
#
# Shared-host rules: touches only the domain named $VM_NAME, its overlay disk
# under $DISK_DIR, and its own DHCP host reservation. The golden image is only
# ever a read-only backing file.
set -Eeuo pipefail
export LIBVIRT_DEFAULT_URI=qemu:///system
HERE=$(cd "$(dirname "$0")" && pwd)
DISK="$DISK_DIR/$VM_NAME.qcow2"
MARK="$DISK_DIR/$VM_NAME.bootstrapped"

log() { echo "[vm.sh $VM_NAME] $*"; }
die() { echo "[vm.sh $VM_NAME] ERROR: $*" >&2; exit 1; }
if virsh list --all >/dev/null 2>&1; then V() { virsh "$@"; }; else V() { sudo -n virsh "$@"; }; fi
S() { sudo -n "$@"; }

host_xml() { printf "<host mac='%s' name='%s' ip='%s'/>" "$VM_MAC" "$VM_NAME" "$VM_IP"; }

# Print "mac name ip" for every DHCP host reservation on $NETWORK.
reservations() {
  V net-dumpxml "$NETWORK" | python3 -c '
import sys, xml.etree.ElementTree as ET
for h in ET.parse(sys.stdin).getroot().iter("host"):
    if h.get("ip"):
        print((h.get("mac") or "-").lower(), h.get("name") or "-", h.get("ip"))'
}

reserve() {
  local mac name ip
  while read -r mac name ip; do
    if [ "$mac" = "${VM_MAC,,}" ] || [ "$name" = "$VM_NAME" ]; then
      if [ "$ip" = "$VM_IP" ] && [ "$mac" = "${VM_MAC,,}" ] && [ "$name" = "$VM_NAME" ]; then
        log "DHCP reservation already present ($VM_MAC -> $VM_IP)"; return 0
      fi
      log "replacing my stale reservation $mac $name $ip"
      V net-update "$NETWORK" delete ip-dhcp-host "<host mac='$mac' name='$name' ip='$ip'/>" --live --config >/dev/null
    elif [ "$ip" = "$VM_IP" ]; then
      die "$VM_IP is reserved by someone else ($name $mac) -- rerun the main script; it picks the next free address"
    fi
  done < <(reservations)
  V net-update "$NETWORK" add ip-dhcp-host "$(host_xml)" --live --config >/dev/null
  log "DHCP reservation added: $VM_MAC -> $VM_IP ($VM_NAME)"
}

osinfo_variant() {
  # generic keeps virt-install from adding devices the golden image never had
  # (TPM, Secure Boot policy); the Hyper-V enlightenments are added by hand.
  echo generic
}

READY="$DISK_DIR/$VM_NAME.ready"

create() {
  # mmehl-ansible.sh pre-creates the VM itself (same script, same steps) when a
  # sudo ticket does not reach processes started by terraform; then there is
  # nothing left to do here.
  if ! sudo -n true 2>/dev/null; then
    [ -f "$READY" ] && { log "already created by mmehl-ansible.sh (pre-stage)"; return 0; }
    die "sudo needs a password in this context; run mmehl-ansible.sh, which pre-stages the VM"
  fi
  [ -r "$GOLDEN" ] || S test -r "$GOLDEN" || die "golden image $GOLDEN not readable"
  S mkdir -p "$DISK_DIR"
  reserve

  if V dominfo "$VM_NAME" >/dev/null 2>&1; then
    if [ "$(V domstate "$VM_NAME" | sed -n 1p)" != "running" ]; then
      log "domain exists, starting it"; V start "$VM_NAME" >/dev/null
    else
      log "domain exists and is running"
    fi
    S touch "$READY"
    return 0
  fi

  if ! S test -f "$DISK"; then
    local fmt
    fmt=$(S qemu-img info -U --output=json "$GOLDEN" | python3 -c 'import sys,json;print(json.load(sys.stdin)["format"])')
    S qemu-img create -q -f qcow2 -F "$fmt" -b "$GOLDEN" "$DISK"
    S rm -f "$MARK"
    log "overlay $DISK -> backing $GOLDEN ($fmt, read-only)"
  fi

  if ! S test -f "$MARK"; then
    S bash "$HERE/winrm-bootstrap.sh" "$DISK" "$DISK_BUS"
    S touch "$MARK"
  fi

  local graphics="spice,listen=127.0.0.1"
  : # virt-install rejects SPICE ports below 5900, so libvirt picks a free one
  local args=(
    --connect qemu:///system --name "$VM_NAME"
    --memory "$MEMORY_MB" --vcpus "$VCPU" --cpu host-passthrough --machine q35
    --import
    --disk "path=$DISK,format=qcow2,bus=$DISK_BUS"
    --network "network=$NETWORK,mac=$VM_MAC,model=$NIC_MODEL"
    --graphics "$graphics" --video qxl
    --os-variant "$(osinfo_variant)"
    --noautoconsole
  )
  [ "$BOOT" = "uefi" ] && args+=(--boot uefi)
  local hv=(--features "hyperv.relaxed.state=on,hyperv.vapic.state=on,hyperv.spinlocks.state=on,hyperv.spinlocks.retries=8191"
            --clock "offset=localtime,hypervclock_present=yes")
  log "virt-install ${args[*]} ${hv[*]}"
  if ! S virt-install "${args[@]}" "${hv[@]}"; then
    V dominfo "$VM_NAME" >/dev/null 2>&1 && die "virt-install failed after defining $VM_NAME"
    log "retrying without the Hyper-V enlightenments"
    S virt-install "${args[@]}" --clock offset=localtime
  fi
  S touch "$READY"
  log "started (SPICE 127.0.0.1:${VIEWER_PORT:-auto}); first boot on new hardware takes a few minutes"
}

destroy() {
  if V dominfo "$VM_NAME" >/dev/null 2>&1; then
    V destroy "$VM_NAME" >/dev/null 2>&1 || true
    V undefine "$VM_NAME" --nvram >/dev/null 2>&1 || V undefine "$VM_NAME" >/dev/null 2>&1 || true
    log "domain undefined"
  fi
  local mac name ip
  while read -r mac name ip; do
    if [ "$name" = "$VM_NAME" ] || [ "$mac" = "${VM_MAC,,}" ]; then
      V net-update "$NETWORK" delete ip-dhcp-host "<host mac='$mac' name='$name' ip='$ip'/>" --live --config >/dev/null 2>&1 || true
      log "DHCP reservation removed ($mac $ip)"
    fi
  done < <(reservations 2>/dev/null || true)
  S rm -f "$DISK" "$MARK" "$READY" 2>/dev/null || true
  log "overlay removed (golden image untouched)"
}

case "${1:-}" in
  create)  create ;;
  destroy) destroy ;;
  *) echo "usage: vm.sh create|destroy" >&2; exit 2 ;;
esac
