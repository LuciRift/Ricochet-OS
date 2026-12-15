#!/bin/sh
# Boot the newest Ricochet OS ISO under KVM inside WSL2, in a visible WSLg
# window (UEFI via OVMF). Much faster than Windows QEMU without WHPX.
#
#   wsl -u root -- sh scripts/test-vm.sh            # boot the live ISO
#   DISK=1 wsl -u root -- sh scripts/test-vm.sh     # also attach a 64G install disk
#   RESET=1 ...                                     # fresh disk + UEFI vars
#   NOCD=1 DISK=1 ...                               # boot the installed system
#   SB=1 ...      # UEFI with Secure Boot on (Microsoft keys, like a real PC)
#   BIOS=1 ...    # legacy BIOS (SeaBIOS) instead of UEFI
# Use the same SB/BIOS setting (and RESET=1 when switching) for install and boot.
#
# Monitor socket: /var/lib/ricochet-vm/mon.sock (e.g. "screendump /tmp/x.png -f png"),
# QMP socket: /var/lib/ricochet-vm/qmp.sock (input-send-event for scripted clicks).
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
REPO="$(cd "$(dirname "$0")/.." && pwd)"
ISO="${ISO:-$(ls -t "$REPO"/out/ricochet-os-*.iso 2>/dev/null | head -1)}"
[ -f "$ISO" ] || { echo "No ISO in $REPO/out; build first." >&2; exit 1; }
[ -e /dev/kvm ] || { echo "/dev/kvm missing: KVM is not available in this WSL." >&2; exit 1; }

# Not /tmp: in WSL that is a small RAM disk.
W=/var/lib/ricochet-vm; mkdir -p "$W"
[ "${RESET:-0}" = 1 ] && rm -f "$W/vars.fd" "$W/disk.qcow2"
MACHINE=q35
if [ "${BIOS:-0}" = 1 ]; then
  FW="BIOS"
  set --
elif [ "${SB:-0}" = 1 ]; then
  # Secure Boot firmware needs SMM; the .ms vars have Microsoft's keys enrolled
  # and Secure Boot switched on.
  FW="UEFI, Secure Boot"
  MACHINE=q35,smm=on
  [ -f "$W/vars.fd" ] || cp /usr/share/OVMF/OVMF_VARS_4M.ms.fd "$W/vars.fd"
  set -- -global driver=cfi.pflash01,property=secure,value=on \
         -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.secboot.fd \
         -drive if=pflash,format=raw,file="$W/vars.fd"
else
  FW="UEFI"
  [ -f "$W/vars.fd" ] || cp /usr/share/OVMF/OVMF_VARS_4M.fd "$W/vars.fd"
  set -- -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
         -drive if=pflash,format=raw,file="$W/vars.fd"
fi
# NOCD=1 boots the installed system from the disk only.
if [ "${NOCD:-0}" != 1 ]; then
  set -- "$@" -drive file="$ISO",media=cdrom,readonly=on,if=none,id=cd -device ide-cd,drive=cd,bootindex=1
fi
if [ "${DISK:-0}" = 1 ]; then
  [ -f "$W/disk.qcow2" ] || qemu-img create -f qcow2 "$W/disk.qcow2" 64G >/dev/null
  # bootindex matters: OVMF drops NVRAM boot entries for disks without one.
  set -- "$@" -drive file="$W/disk.qcow2",if=none,id=hd,format=qcow2 -device virtio-blk-pci,drive=hd,bootindex=2
fi
rm -f "$W/mon.sock" "$W/qmp.sock"
echo ">> Booting $(basename "$ISO") (KVM, $FW)"
exec qemu-system-x86_64 -name "Ricochet OS" -enable-kvm -machine "$MACHINE" -cpu host \
  -smp 4 -m 8G -device virtio-vga,xres=1920,yres=1080 -display gtk,zoom-to-fit=off \
  -device qemu-xhci -device usb-tablet -device usb-kbd \
  -nic user,model=virtio-net-pci \
  -monitor unix:"$W/mon.sock",server,nowait -qmp unix:"$W/qmp.sock",server,nowait \
  -serial file:"$W/serial.log" \
  "$@"
