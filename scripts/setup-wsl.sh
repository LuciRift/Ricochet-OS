#!/bin/sh
# One-time setup of the WSL Debian build host. Safe to re-run.
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
if [ "$(id -u)" = 0 ]; then SUDO=""; else SUDO=sudo; fi

major="$(cut -d. -f1 /etc/debian_version 2>/dev/null || echo 0)"
case "$major" in
  ''|*[!0-9]*) major=13 ;;   # "trixie/sid" style strings: already 13+
esac
if [ "$major" -lt 13 ]; then
  echo ">> WSL Debian is $major; upgrading the build host to Debian 13 (trixie)"
  $SUDO sed -i 's/bookworm/trixie/g' /etc/apt/sources.list
  [ -d /etc/apt/sources.list.d ] && $SUDO sed -i 's/bookworm/trixie/g' /etc/apt/sources.list.d/* 2>/dev/null || true
  $SUDO apt-get update
  $SUDO env DEBIAN_FRONTEND=noninteractive apt-get -y full-upgrade
fi

$SUDO apt-get update
$SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y \
  live-build debootstrap xorriso squashfs-tools mtools dosfstools \
  grub-efi-amd64-bin grub-pc-bin isolinux syslinux-common \
  ca-certificates curl gnupg rsync librsvg2-bin dpkg-dev grub-common fonts-dejavu-core \
  qemu-system-x86 qemu-utils ovmf socat

echo ">> live-build $(lb --version)"
