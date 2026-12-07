#!/bin/bash
# lib/detect.sh -- everything the kit needs to know about the machine.
#
# All detection happens once, up front, and is printed before anything is
# changed. Nothing here writes to the system.

[[ -n "${LUNEX_DETECT_SOURCED:-}" ]] && return 0
LUNEX_DETECT_SOURCED=1

# Populated by detect_all()
OS_ID=""; OS_ID_LIKE=""; OS_NAME=""; OS_VERSION_ID=""; OS_PRETTY=""
UBUNTU_BASE=""; ZORIN_EDITION=""
KERNEL_RELEASE=""; KERNEL_FLAVOUR=""; KERNEL_VERSION=""
CPU_MODEL=""; CPU_VENDOR=""
HAS_NVIDIA=0; NVIDIA_PCI_IDS=""; NVIDIA_NAMES=""; NVIDIA_IS_BLACKWELL=0
HAS_AMDGPU=0; AMD_NAMES=""
SB_STATE="unknown"; FIRMWARE="unknown"
REBAR_STATE="unknown"
INSTALLED_NVIDIA_PKGS=""; INSTALLED_NVIDIA_BRANCH=""
ROOT_FREE_GB=0

detect_os() {
    [[ -r /etc/os-release ]] || die "no /etc/os-release; this is not a Linux system the kit understands"
    # shellcheck disable=SC1091
    OS_ID="$(. /etc/os-release && printf '%s' "${ID:-}")"
    OS_ID_LIKE="$(. /etc/os-release && printf '%s' "${ID_LIKE:-}")"
    OS_NAME="$(. /etc/os-release && printf '%s' "${NAME:-}")"
    OS_VERSION_ID="$(. /etc/os-release && printf '%s' "${VERSION_ID:-}")"
    OS_PRETTY="$(. /etc/os-release && printf '%s' "${PRETTY_NAME:-}")"
    UBUNTU_BASE="$(. /etc/os-release && printf '%s' "${UBUNTU_CODENAME:-}")"

    # Zorin records the edition separately. Logged for context only -- the kit
    # never branches on it, because it only touches drivers and gaming.
    if [[ -r /etc/zorin-os/edition ]]; then
        ZORIN_EDITION="$(tr -d '\n' < /etc/zorin-os/edition)"
    elif [[ -r /etc/os-release ]]; then
        ZORIN_EDITION="$(. /etc/os-release && printf '%s' "${ZORIN_EDITION:-}")"
    fi
    [[ -z "$ZORIN_EDITION" ]] && ZORIN_EDITION="unknown"

    # Fall back to lsb_release if UBUNTU_CODENAME is absent.
    if [[ -z "$UBUNTU_BASE" ]] && have lsb_release; then
        UBUNTU_BASE="$(lsb_release -cs 2>/dev/null || true)"
    fi
}

detect_kernel() {
    KERNEL_RELEASE="$(uname -r)"
    # 6.17.0-1033-oem -> oem ; 7.0.0-42-generic -> generic
    KERNEL_FLAVOUR="${KERNEL_RELEASE##*-}"
    KERNEL_VERSION="$(printf '%s' "$KERNEL_RELEASE" | cut -d- -f1)"
}

detect_cpu() {
    CPU_MODEL="$(awk -F': ' '/^model name/{print $2; exit}' /proc/cpuinfo)"
    CPU_VENDOR="$(awk -F': ' '/^vendor_id/{print $2; exit}' /proc/cpuinfo)"
}

detect_gpu() {
    have lspci || { warn "lspci not available; GPU detection skipped"; return 0; }

    local line
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        HAS_NVIDIA=1
        local id name
        id="$(printf '%s' "$line" | grep -oE '\[10de:[0-9a-f]{4}\]' | tr -d '[]')"
        name="$(printf '%s' "$line" | sed -E 's/^[0-9a-f:.]+ [^:]+: //; s/ \[[0-9a-f]{4}:[0-9a-f]{4}\].*$//')"
        NVIDIA_PCI_IDS="${NVIDIA_PCI_IDS:+$NVIDIA_PCI_IDS }${id}"
        NVIDIA_NAMES="${NVIDIA_NAMES:+$NVIDIA_NAMES; }${name}"
    done < <(lspci -nn 2>/dev/null | grep -Ei 'vga|3d|display' | grep -i '10de:')

    # Blackwell consumer parts are device ids 2b.. / 2c.. / 2d.. (RTX 50xx).
    # Used only to decide whether the open kernel modules are mandatory.
    if [[ "$NVIDIA_PCI_IDS" =~ 10de:2[bcd][0-9a-f]{2} ]]; then
        NVIDIA_IS_BLACKWELL=1
    fi

    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        HAS_AMDGPU=1
        AMD_NAMES="${AMD_NAMES:+$AMD_NAMES; }$(printf '%s' "$line" | sed -E 's/^[0-9a-f:.]+ [^:]+: //')"
    done < <(lspci -nn 2>/dev/null | grep -Ei 'vga|3d|display' | grep -i '1002:')
}

detect_secureboot() {
    if ! have mokutil; then
        SB_STATE="unknown (mokutil not installed)"
        return 0
    fi
    local out
    out="$(mokutil --sb-state 2>&1 || true)"
    case "$out" in
        *"enabled"*)         SB_STATE="enabled" ;;
        *"disabled"*)        SB_STATE="disabled" ;;
        *"not supported"*)   SB_STATE="not supported" ;;
        *)                   SB_STATE="unknown" ;;
    esac
}

detect_firmware() {
    if [[ -d /sys/firmware/efi ]]; then
        FIRMWARE="UEFI"
    else
        FIRMWARE="BIOS/CSM"
    fi
}

# Resizable BAR: with ReBAR on, the NVIDIA card exposes a prefetchable memory
# BAR sized to its whole VRAM. Without it the largest is 256M. Worth real
# frames on Blackwell, and it is a BIOS setting, not something we can fix.
detect_rebar() {
    (( HAS_NVIDIA )) || { REBAR_STATE="n/a"; return 0; }
    have lspci || { REBAR_STATE="unknown"; return 0; }

    local slot sizes largest
    slot="$(lspci -D -nn 2>/dev/null | grep -Ei 'vga|3d' | grep -i '10de:' | head -1 | cut -d' ' -f1 || true)"
    [[ -z "$slot" ]] && { REBAR_STATE="unknown"; return 0; }

    # Values look like "size=256M" / "size=16G".
    sizes="$(lspci -s "$slot" -vv 2>/dev/null | grep -oE 'size=[0-9]+[KMG]' | sed 's/size=//' || true)"
    [[ -z "$sizes" ]] && { REBAR_STATE="unknown (needs root)"; return 0; }

    if printf '%s\n' "$sizes" | grep -qE '^[0-9]+G$'; then
        largest="$(printf '%s\n' "$sizes" | grep -E '^[0-9]+G$' | sort -rn | head -1)"
        if [[ "${largest%G}" -ge 2 ]]; then
            REBAR_STATE="likely enabled (BAR $largest)"
            return 0
        fi
    fi
    REBAR_STATE="likely DISABLED"
}

detect_installed_nvidia() {
    have dpkg-query || return 0
    INSTALLED_NVIDIA_PKGS="$(dpkg-query -W -f='${binary:Package} ${db:Status-Status}\n' \
        'nvidia-driver-*' 'nvidia-dkms-*' 'linux-modules-nvidia-*' 2>/dev/null \
        | awk '$2=="installed"{print $1}' | sort || true)"

    # Highest branch number among installed nvidia-driver-* packages.
    INSTALLED_NVIDIA_BRANCH="$(printf '%s\n' "$INSTALLED_NVIDIA_PKGS" \
        | grep -oE '^nvidia-driver-[0-9]+' \
        | grep -oE '[0-9]+$' | sort -rn | head -1 || true)"
}

detect_space() {
    ROOT_FREE_GB="$(df -BG --output=avail / 2>/dev/null | tail -1 | tr -dc '0-9' || true)"
    [[ -z "$ROOT_FREE_GB" ]] && ROOT_FREE_GB=0
}

detect_all() {
    detect_os
    detect_kernel
    detect_cpu
    detect_gpu
    detect_secureboot
    detect_firmware
    detect_rebar
    detect_installed_nvidia
    detect_space
}

report_system() {
    step "System"
    info "OS              $OS_PRETTY  (ID=$OS_ID, base=${UBUNTU_BASE:-?})"
    info "Edition         $ZORIN_EDITION"
    info "Kernel          $KERNEL_RELEASE  (flavour: $KERNEL_FLAVOUR)"
    info "CPU             ${CPU_MODEL:-unknown}"
    info "Firmware        $FIRMWARE"
    info "Secure Boot     $SB_STATE"
    info "Free on /       ${ROOT_FREE_GB} GB"
    if (( HAS_NVIDIA )); then
        info "NVIDIA GPU      $NVIDIA_NAMES"
        info "                PCI $NVIDIA_PCI_IDS$( (( NVIDIA_IS_BLACKWELL )) && printf ' -- Blackwell, open modules required')"
        info "Resizable BAR   $REBAR_STATE"
    else
        info "NVIDIA GPU      none detected"
    fi
    if (( HAS_AMDGPU )); then
        info "AMD graphics    $AMD_NAMES"
    else
        info "AMD graphics    none visible (iGPU may be disabled in BIOS)"
    fi
    if [[ -n "$INSTALLED_NVIDIA_PKGS" ]]; then
        info "NVIDIA packages already installed:"
        printf '%s\n' "$INSTALLED_NVIDIA_PKGS" | sed 's/^/                /'
    else
        info "NVIDIA packages none installed yet"
    fi
}
