#!/bin/bash
# scripts/selftest.sh -- assertions for the parsing logic, against realistic
# sample data.
#
# None of this touches a real system, so it runs anywhere bash does, including
# Git Bash on Windows. It exists because the fiddly parts of this kit are the
# awk/sed expressions that read lspci, apt-cache and grub.cfg output, and those
# are exactly the parts that cannot be exercised without the real machine.
#
#   ./scripts/selftest.sh

set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT

DRY_RUN=0; ASSUME_YES=1
# shellcheck source=../lib/common.sh
source lib/common.sh
# shellcheck source=../lib/apt.sh
source lib/apt.sh
# shellcheck source=../lib/nvidia.sh
source lib/nvidia.sh

fails=0
t() { # t NAME EXPECTED ACTUAL
  if [[ "$2" == "$3" ]]; then printf 'ok    %s\n' "$1"
  else printf 'FAIL  %s\n        expected: %s\n        actual:   %s\n' "$1" "$2" "$3"; fails=$((fails+1)); fi
}
# --- 1. kernel release parsing (lib/detect.sh logic) ---------------------
for pair in "6.17.0-1033-oem|oem|6.17.0" "7.0.0-42-generic|generic|7.0.0" "6.8.0-147-lowlatency|lowlatency|6.8.0"; do
  IFS='|' read -r rel exp_fl exp_ver <<< "$pair"
  fl="${rel##*-}"; ver="$(printf '%s' "$rel" | cut -d- -f1)"
  t "flavour of $rel" "$exp_fl" "$fl"
  t "version of $rel" "$exp_ver" "$ver"
done

# --- 2. signed-module metapackage names ---------------------------------
t "meta names (oem)" "linux-modules-nvidia-615-open-oem-24.04" \
  "$(nvidia_signed_meta_pkgs 615 oem | tr '\n' ' ' | sed 's/ $//')"
t "meta names (generic)" "linux-modules-nvidia-615-open-generic-hwe-24.04 linux-modules-nvidia-615-open-generic" \
  "$(nvidia_signed_meta_pkgs 615 generic | tr '\n' ' ' | sed 's/ $//')"
t "exact ABI name" "linux-modules-nvidia-615-open-6.17.0-1033-oem" \
  "$(nvidia_signed_abi_pkg 615 6.17.0-1033-oem)"

# --- 3. kernel_abi_for_meta awk, against real apt-cache depends output ---
cat > "$TMPD/depends.txt" <<'OUT'
linux-image-generic-hwe-24.04
  Depends: linux-image-7.0.0-42-generic
  Depends: linux-firmware
  Recommends: thermald
OUT
t "kernel_abi_for_meta" "7.0.0-42-generic" \
  "$(awk '/Depends: linux-image-[0-9]/{sub(/^.*linux-image-/, "", $0); print $0; exit}' "$TMPD/depends.txt")"

# --- 4. grub.cfg menu entry parsing (modules/30-kernel.sh) --------------
printf '%s\n' \
"menuentry 'Zorin OS' --class zorin --class gnu-linux \$menuentry_id_option 'gnulinux-simple-abc-123' {" \
"	linux /boot/vmlinuz-7.0.0-42-generic root=UUID=abc-123 ro quiet splash" \
"}" \
"submenu 'Advanced options for Zorin OS' \$menuentry_id_option 'gnulinux-advanced-abc-123' {" \
"	menuentry 'Zorin OS, with Linux 7.0.0-42-generic' --class zorin \$menuentry_id_option 'gnulinux-7.0.0-42-generic-advanced-abc-123' {" \
"	}" \
"	menuentry 'Zorin OS, with Linux 6.17.0-1033-oem' --class zorin \$menuentry_id_option 'gnulinux-6.17.0-1033-oem-advanced-abc-123' {" \
"	}" \
"}" \
"menuentry 'Windows Boot Manager (on /dev/nvme0n1p1)' --class windows \$menuentry_id_option 'osprober-efi-A1B2' {" \
"}" > "$TMPD/grub.cfg"

keep="6.17.0-1033-oem"
sub="$(awk -F"'" '/^submenu /{print $4; exit}' "$TMPD/grub.cfg")"
ent="$(awk -F"'" -v k="$keep" '/^\t*menuentry / && $0 ~ k && $0 ~ /advanced/ {print $4; exit}' "$TMPD/grub.cfg")"
t "grub submenu id" "gnulinux-advanced-abc-123" "$sub"
t "grub entry id"   "gnulinux-6.17.0-1033-oem-advanced-abc-123" "$ent"
t "grub target"     "gnulinux-advanced-abc-123>gnulinux-6.17.0-1033-oem-advanced-abc-123" "$sub>$ent"
if grep -qi 'windows' "$TMPD/grub.cfg"; then t "windows entry found" yes yes; else t "windows entry found" yes no; fi

# --- 5. lspci parsing (lib/detect.sh) ------------------------------------
line='01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GB203 [GeForce RTX 5070 Ti] [10de:2c05] (rev a1)'
id="$(printf '%s' "$line" | grep -oE '\[10de:[0-9a-f]{4}\]' | tr -d '[]')"
name="$(printf '%s' "$line" | sed -E 's/^[0-9a-f:.]+ [^:]+: //; s/ \[[0-9a-f]{4}:[0-9a-f]{4}\].*$//')"
t "pci id"   "10de:2c05" "$id"
t "gpu name" "NVIDIA Corporation GB203 [GeForce RTX 5070 Ti]" "$name"
if [[ "$id" =~ 10de:2[bcd][0-9a-f]{2} ]]; then t "blackwell detect" yes yes; else t "blackwell detect" yes no; fi
old='01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GA104 [GeForce RTX 3070] [10de:2484] (rev a1)'
oid="$(printf '%s' "$old" | grep -oE '\[10de:[0-9a-f]{4}\]' | tr -d '[]')"
if [[ "$oid" =~ 10de:2[bcd][0-9a-f]{2} ]]; then t "ampere not blackwell" no yes; else t "ampere not blackwell" no no; fi

amd='14:00.0 VGA compatible controller [0300]: Advanced Micro Devices, Inc. [AMD/ATI] Raphael [1002:164e] (rev c8)'
aname="$(printf '%s' "$amd" | sed -E 's/^[0-9a-f:.]+ [^:]+: //')"
t "amd name kept" "Advanced Micro Devices, Inc. [AMD/ATI] Raphael [1002:164e] (rev c8)" "$aname"

# --- 6. ReBAR size parsing ----------------------------------------------
check_rebar() { # stdin = lspci -vv text
  local sizes largest
  sizes="$(grep -oE 'size=[0-9]+[KMG]' | sed 's/size=//' || true)"
  if printf '%s\n' "$sizes" | grep -qE '^[0-9]+G$'; then
    largest="$(printf '%s\n' "$sizes" | grep -E '^[0-9]+G$' | sort -rn | head -1)"
    [[ "${largest%G}" -ge 2 ]] && { echo "enabled:$largest"; return; }
  fi
  echo "disabled"
}
t "rebar on"  "enabled:16G" "$(printf 'Region 0: Memory at (64-bit, prefetchable) [size=16M]\nRegion 1: Memory at (64-bit, prefetchable) [size=16G]\n' | check_rebar)"
t "rebar off" "disabled"    "$(printf 'Region 0: Memory at (64-bit, prefetchable) [size=16M]\nRegion 1: Memory at (64-bit, prefetchable) [size=256M]\n' | check_rebar)"

# --- 7. version_ge -------------------------------------------------------
version_ge 615.71.09 570 && t "version_ge 615>=570" yes yes || t "version_ge 615>=570" yes no
version_ge 550 570 && t "version_ge 550>=570" no yes || t "version_ge 550>=570" no no

# --- 8. branch extraction from apt-cache search output -------------------
cat > "$TMPD/search.txt" <<'OUT'
nvidia-driver-570-open - NVIDIA driver metapackage
nvidia-driver-580-open - NVIDIA driver metapackage
nvidia-driver-615-open - NVIDIA driver metapackage
nvidia-driver-595-open - NVIDIA driver metapackage
OUT
t "branches sorted desc" "615 595 580 570" \
  "$(awk '{print $1}' "$TMPD/search.txt" | grep -oE '[0-9]+' | sort -rn | tr '\n' ' ' | sed 's/ $//')"

# --- 9. config validation regex (lunex-setup load_config) ---------------
printf '%s\n' '# comment' '' 'LUNEX_ACCENT_BG="#00318A"' 'LUNEX_ZRAM_PERCENT="25"' > "$TMPD/good.conf"
printf '%s\n' 'LUNEX_X="1"' 'rm -rf /' > "$TMPD/bad.conf"
if grep -qvE '^[[:space:]]*(#|$|[A-Z_][A-Z0-9_]*=)' "$TMPD/good.conf"; then t "good config accepted" yes no; else t "good config accepted" yes yes; fi
if grep -qvE '^[[:space:]]*(#|$|[A-Z_][A-Z0-9_]*=)' "$TMPD/bad.conf"; then t "bad config rejected" yes yes; else t "bad config rejected" yes no; fi

printf '\n'
if (( fails )); then printf '%d FAILURE(S)\n' "$fails"; exit 1; fi
printf 'all assertions passed\n'
