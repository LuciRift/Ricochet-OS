#!/bin/bash
# MODULE-DESC: verify the base, report the hardware, refuse a wrong system
#
# This module changes nothing. Its job is to stop the run before anything is
# touched if the machine is not what the rest of the kit assumes.

module_main() {
    step "Preflight"

    # --- base OS -----------------------------------------------------------
    # Every package name in this kit is Ubuntu 24.04 (noble) specific. On any
    # other base they would either not exist or mean something different, so
    # this is a hard stop rather than a warning.
    if [[ "$UBUNTU_BASE" != "noble" ]]; then
        err "This kit targets Zorin OS 18.x, which is Ubuntu 24.04 'noble'."
        err "Detected base: '${UBUNTU_BASE:-unknown}' (from $OS_PRETTY)"
        err "Package names differ between Ubuntu releases, so running here"
        err "would install the wrong things or nothing at all."
        die "unsupported base release"
    fi
    ok "Ubuntu base: noble (24.04 LTS)"

    if [[ "$OS_ID" == "zorin" ]]; then
        ok "Zorin OS detected: $OS_PRETTY (edition: $ZORIN_EDITION)"
        case "$OS_VERSION_ID" in
            18|18.*) : ;;
            *) warn "Zorin $OS_VERSION_ID is not the 18.x this kit was built against."
               warn "The noble base matches, so it will most likely work, but"
               warn "check the driver branch and kernel afterwards with lunex-verify." ;;
        esac
    elif [[ "$OS_ID_LIKE" == *ubuntu* ]] || [[ "$OS_ID" == "ubuntu" ]]; then
        warn "This is $OS_PRETTY, not Zorin OS."
        warn "The base is noble so everything here applies, but nothing has"
        warn "been tested on this distribution."
        confirm "Continue anyway?" || die "stopped at your request"
    else
        die "not a Zorin or Ubuntu system (ID=$OS_ID, ID_LIKE=$OS_ID_LIKE)"
    fi

    # --- firmware ----------------------------------------------------------
    if [[ "$FIRMWARE" == "UEFI" ]]; then
        ok "Booted in UEFI mode"
    else
        warn "Not booted via UEFI ($FIRMWARE)."
        warn "Nothing here requires UEFI, but Secure Boot and the dual-boot"
        warn "notes in docs/INSTALL-ZORIN.md assume it."
    fi

    # --- Secure Boot -------------------------------------------------------
    case "$SB_STATE" in
        enabled)
            info "Secure Boot is ENABLED."
            info "The NVIDIA module will come from Canonical's prebuilt, signed"
            info "packages where one exists for this kernel, which needs no MOK"
            info "enrollment. If the kit has to fall back to DKMS it will say so"
            info "and point you at lunex-secureboot."
            ;;
        disabled)
            ok "Secure Boot is disabled -- module signing is not a concern"
            ;;
        *)
            warn "Could not determine Secure Boot state ($SB_STATE)."
            warn "Install mokutil for a definite answer: apt install mokutil"
            ;;
    esac

    # --- GPU ---------------------------------------------------------------
    if (( HAS_NVIDIA )); then
        ok "NVIDIA GPU present: $NVIDIA_NAMES"
        if (( NVIDIA_IS_BLACKWELL )); then
            info "This is a Blackwell (RTX 50-series) card. It works only with"
            info "the OPEN kernel modules, so the kit installs an -open driver"
            info "package and verifies the built module reports Dual MIT/GPL."
        fi
        case "$REBAR_STATE" in
            *DISABLED*)
                warn "Resizable BAR looks disabled."
                warn "Turn on 'Re-Size BAR Support' and 'Above 4G Decoding' in"
                warn "your Gigabyte BIOS. It is worth real performance on"
                warn "Blackwell and the kit cannot set it for you."
                ;;
            *enabled*) ok "Resizable BAR: $REBAR_STATE" ;;
            *)         note "Resizable BAR: $REBAR_STATE" ;;
        esac
    else
        warn "No NVIDIA GPU found. The driver module will skip itself."
    fi

    if (( HAS_AMDGPU )); then
        ok "AMD graphics present: $AMD_NAMES"
    else
        note "No AMD graphics visible. On a B650 board with a discrete card,"
        note "'Integrated Graphics' set to Auto in BIOS disables the iGPU."
        note "Nothing here needs it; it is only a useful fallback display."
    fi

    # --- resources ---------------------------------------------------------
    if (( ROOT_FREE_GB < 25 )); then
        die "only ${ROOT_FREE_GB} GB free on / -- the driver, kernel and gaming stack need about 25 GB"
    fi
    ok "Free space on /: ${ROOT_FREE_GB} GB"

    # --- network -----------------------------------------------------------
    # Everything downstream is an apt install, so fail here rather than
    # halfway through a driver transition.
    if (( DRY_RUN )); then
        note "skipping the network check in dry-run mode"
    elif have getent && getent hosts archive.ubuntu.com >/dev/null 2>&1; then
        ok "archive.ubuntu.com resolves"
    else
        die "cannot resolve archive.ubuntu.com -- check networking before running this"
    fi

    # --- tools we rely on --------------------------------------------------
    local missing=()
    local t
    for t in lspci dpkg-query apt-cache apt-get awk sed grep; do
        have "$t" || missing+=("$t")
    done
    if (( ${#missing[@]} )); then
        info "installing missing base tools: ${missing[*]}"
        apt_update
        apt_install_optional pciutils
    fi

    ok "Preflight passed"
}
