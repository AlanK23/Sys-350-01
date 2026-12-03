#!/usr/bin/env bash
# scripts/inspect-golden.sh IMAGE - read-only look inside a golden image (run as root).
# Prints key=value lines the main script turns into terraform.tfvars:
#   product=   Windows edition (from the image's registry)
#   boot=      uefi (GPT disk) | bios (MBR disk)
#   disk_bus=  virtio if the virtio storage driver (viostor) is a boot-start
#              driver in the image, else sata (inbox AHCI driver)
#   nic_model= virtio if the virtio NIC driver (netkvm) is installed, else e1000e
# The image is opened read-only; nothing in it changes.
set -Eeuo pipefail
IMG=${1:?image}
export LIBGUESTFS_BACKEND=direct
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
fmt=$(qemu-img info -U --output=json "$IMG" | python3 -c 'import sys,json;print(json.load(sys.stdin)["format"])')
GF=(guestfish --ro --format="$fmt" -a "$IMG")

out=$("${GF[@]}" run : inspect-os : part-get-parttype /dev/sda 2>"$TMP/err" || true)
root=$(sed -n 1p <<<"$out"); pt=$(sed -n 2p <<<"$out")
case "$root" in
  /dev/*) ;;
  *) # No readable Windows. A BitLocker volume starts with the signature
     # -FVE-FS- at byte 3; then C: (and its registry) cannot be read, so the
     # caller takes the hardware settings from elsewhere and WinRM is enabled
     # from the VM console instead of offline.
     pt=$(sed -n 1p <<<"$out")
     for part in $("${GF[@]}" run : list-partitions 2>/dev/null); do
       if "${GF[@]}" run : pread-device "$part" 8 3 2>/dev/null | grep -q 'FVE-FS'; then
         echo "product=unknown (BitLocker-encrypted $part)"
         echo "encrypted=$part"
         [ "$pt" = "gpt" ] && echo "boot=uefi" || echo "boot=bios"
         echo "disk_bus=unknown"
         echo "nic_model=unknown"
         exit 0
       fi
     done
     fs=$(virt-filesystems --format="$fmt" -a "$IMG" --filesystems --long 2>/dev/null | awk 'NR>1{print $3}' | sort -u | tr '\n' ' ')
     echo "error=no bootable Windows found in $IMG (filesystems: ${fs:-none})"; exit 3 ;;
esac
[ -n "$pt" ] || pt=$(sed -n 1p <<<"$out")

out=$("${GF[@]}" run : inspect-os : inspect-get-product-name "$root" : mount-ro "$root" / \
      : case-sensitive-path /windows/system32/config/system)
product=$(sed -n 2p <<<"$out"); hive=$(sed -n 3p <<<"$out")
"${GF[@]}" run : mount-ro "$root" / : download "$hive" "$TMP/SYSTEM"

hreg() { hivexregedit --export --prefix 'HKEY_LOCAL_MACHINE\SYSTEM' "$TMP/SYSTEM" "$1" 2>/dev/null | tr -d '\r' || true; }
cur=$(hreg '\Select' | sed -n 's/^"Current"=dword:0*\([0-9a-f]*\)$/\1/p')
cs=$(printf 'ControlSet%03d' $((16#${cur:-1})))
viostor=$(hreg "\\$cs\\Services\\viostor" | sed -n 's/^"Start"=dword:\([0-9a-f]*\)$/\1/p')
netkvm=$(hreg "\\$cs\\Services\\netkvm")

echo "product=$product"
echo "root=$root"
echo "control_set=$cs"
[ "$pt" = "gpt" ] && echo "boot=uefi" || echo "boot=bios"
if [ -n "$viostor" ] && [ $((16#$viostor)) -eq 0 ]; then echo "disk_bus=virtio"; else echo "disk_bus=sata"; fi
if grep -qi '\\services\\netkvm\]$' <<<"$netkvm"; then echo "nic_model=virtio"; else echo "nic_model=e1000e"; fi
