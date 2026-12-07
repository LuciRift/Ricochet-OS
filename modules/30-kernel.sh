#!/bin/bash
# MODULE-DESC: install Ubuntu's HWE kernel alongside Zorin's, Zorin's stays default
#
# Zorin 18.1 ships a 6.17 OEM kernel. Ubuntu 24.04's HWE stack is newer, so
# this module adds it as a second, selectable kernel -- it never replaces the
# one Zorin shipped.
#
# The shipped kernel stays the GRUB default on purpose. It is the kernel with
# prebuilt, Canonical-signed NVIDIA modules, so it is the one that works under
# Secure Boot with no MOK enrollment. If the new kernel turns out to have no
# signed module, or simply does not boot, the default is still good.
#
# Skip this module entirely with:  sudo ./lunex-setup --skip 30-kernel

HWE_IMAGE_META="linux-image-generic-hwe-24.04"
HWE_META="linux-generic-hwe-24.04"
HWE_HEADERS_META="linux-headers-generic-hwe-24.04"
GRUB_DROPIN="/etc/default/grub.d/99-lunex-kernel.cfg"

module_main() {
    step "Additional kernel"

    if [[ "$LUNEX_INSTALL_HWE_KERNEL" != "yes" ]]; then
        note "LUNEX_INSTALL_HWE_KERNEL=no -- leaving the kernel alone"
        return 0
    fi

    apt_update

    if ! pkg_exists "$HWE_META"; then
        warn "$HWE_META is not available in this release -- skipping"
        return 0
    fi

    local hwe_abi
    hwe_abi="$(kernel_abi_for_meta "$HWE_IMAGE_META")"
    if [[ -z "$hwe_abi" ]]; then
        warn "could not resolve which kernel $HWE_IMAGE_META installs -- skipping"
        return 0
    fi
    info "$HWE_META currently resolves to kernel $hwe_abi"

    if [[ "$hwe_abi" == "$KERNEL_RELEASE" ]]; then
        ok "you are already running the HWE kernel ($KERNEL_RELEASE) -- nothing to add"
        return 0
    fi

    # The kernel Zorin shipped, which must remain the default.
    local keep_kernel="$KERNEL_RELEASE"
    info "keeping $keep_kernel as the GRUB default; $hwe_abi will be a menu entry"

    # --- install -----------------------------------------------------------
    # Guard against apt deciding the way to install a new kernel is to remove
    # the running one.
    local removals
    removals="$(apt_would_remove "$HWE_META" "$HWE_HEADERS_META")"
    if printf '%s\n' "$removals" | grep -q "linux-image.*${keep_kernel}"; then
        err "apt wants to remove the running kernel ($keep_kernel) to install the HWE one."
        err "Refusing -- that would leave no known-good kernel to fall back to."
        die "unsafe kernel transition"
    fi

    apt_install "$HWE_META" "$HWE_HEADERS_META"
    record_packages 30-kernel "$HWE_META $HWE_HEADERS_META"

    # --- NVIDIA modules for the new kernel ---------------------------------
    if (( HAS_NVIDIA )); then
        step "NVIDIA modules for kernel $hwe_abi"
        local branch
        if branch="$(nvidia_pick_branch)"; then
            local signed=()
            # The HWE kernel is a -generic flavour whatever Zorin's is.
            # nvidia_find_signed_pkgs prints nothing when there is no signed
            # package; mapfile always succeeds, so test the array, not the status.
            mapfile -t signed < <(nvidia_find_signed_pkgs "$branch" "$hwe_abi" generic 2>/dev/null)
            if (( ${#signed[@]} )); then
                info "signed modules are available for $hwe_abi"
                apt_install_optional "${signed[@]}"
                record_packages 30-kernel "${signed[*]}"
                ok "kernel $hwe_abi has Canonical-signed NVIDIA modules -- Secure Boot is fine on it too"
            else
                warn "No prebuilt signed NVIDIA modules exist for $hwe_abi."
                local dkms_pkg="nvidia-dkms-${branch}-open"
                if pkg_exists "$dkms_pkg"; then
                    apt_install_optional "$dkms_pkg"
                    record_packages 30-kernel "$dkms_pkg"
                    info "installed $dkms_pkg so DKMS builds a module for $hwe_abi"
                fi
                if [[ "$SB_STATE" == "enabled" ]]; then
                    warn "Secure Boot is ENABLED, so the DKMS module on $hwe_abi"
                    warn "will be refused unless you enroll a key:"
                    warn "    sudo lunex-secureboot"
                    warn "Your default kernel ($keep_kernel) is unaffected and still"
                    warn "uses the signed modules."
                    record_note 30-kernel "kernel $hwe_abi needs MOK enrollment under Secure Boot"
                fi
            fi
        else
            warn "could not determine an NVIDIA branch -- skipping modules for $hwe_abi"
        fi

        # nova_core is live from 6.13 on and will fight for the card.
        install_file "$LUNEX_ROOT/files/etc/modprobe.d/lunex-nova-blacklist.conf" \
                     /etc/modprobe.d/lunex-nova-blacklist.conf 0644
    fi

    if (( DRY_RUN )); then
        dry "update-initramfs -u -k all"
    else
        run_quiet update-initramfs -u -k all || warn "update-initramfs reported a problem"
    fi

    # --- GRUB default ------------------------------------------------------
    grub_pin_default "$keep_kernel" "$hwe_abi"

    step "Kernels installed"
    if (( DRY_RUN )); then
        dry "list installed kernels"
    else
        dpkg-query -W -f='${binary:Package}\n' 'linux-image-[0-9]*' 2>/dev/null \
            | sed 's/^/        /' || true
    fi
    ok "default kernel: $keep_kernel   also available: $hwe_abi"
    note "Pick the other kernel from GRUB's 'Advanced options' at boot."
    note "After booting it, run lunex-verify again -- it checks that kernel's module."
}

# Pin GRUB's default to a specific kernel.
#
# GRUB_DEFAULT=0 is not good enough here: grub-mkconfig sorts kernels
# newest-first, so once the HWE kernel is installed, entry 0 becomes the new
# kernel and the safe one is buried. Instead we read the menu entry ids that
# grub actually generated and pin to that exact id. GRUB_SAVEDEFAULT is also
# deliberately avoided -- it makes a one-off choice sticky, which is the
# opposite of a fallback.
grub_pin_default() {
    local keep="$1" other="$2"
    step "GRUB default"

    if [[ ! -d /etc/default/grub.d ]]; then
        warn "/etc/default/grub.d does not exist; not editing GRUB"
        warn "Select the kernel manually at boot, or set GRUB_DEFAULT by hand."
        return 0
    fi

    if (( DRY_RUN )); then
        dry "update-grub, then pin GRUB_DEFAULT to the $keep entry in $GRUB_DROPIN"
        return 0
    fi

    # Regenerate first so grub.cfg contains an entry for the new kernel, then
    # read the ids back out of it.
    run_quiet update-grub || warn "update-grub reported a problem"

    local cfg=/boot/grub/grub.cfg
    if [[ ! -r "$cfg" ]]; then
        warn "cannot read $cfg -- leaving GRUB_DEFAULT alone"
        return 0
    fi

    local submenu entry
    submenu="$(awk -F"'" '/^submenu /{print $4; exit}' "$cfg")"
    entry="$(awk -F"'" -v k="$keep" '
        /^\t*menuentry / && $0 ~ k && $0 ~ /advanced/ {print $4; exit}' "$cfg")"

    # Fall back to a top-level entry if there is no Advanced submenu.
    if [[ -z "$entry" ]]; then
        entry="$(awk -F"'" -v k="$keep" '/^menuentry / && $0 ~ k {print $4; exit}' "$cfg")"
        submenu=""
    fi

    if [[ -z "$entry" ]]; then
        warn "could not find a GRUB menu entry for $keep in $cfg."
        warn "GRUB_DEFAULT left as it was: the newest kernel ($other) will boot by default."
        warn "Pick $keep from 'Advanced options' if the new kernel misbehaves."
        record_note 30-kernel "GRUB default could not be pinned to $keep"
        return 0
    fi

    local target
    if [[ -n "$submenu" ]]; then
        target="${submenu}>${entry}"
    else
        target="$entry"
    fi

    write_file "$GRUB_DROPIN" 0644 <<EOF
# Installed by lunex. Remove with: sudo lunex-setup --uninstall
#
# Pin the default to the kernel Zorin shipped ($keep) rather than the newest
# installed one ($other). The shipped kernel is the one with prebuilt,
# Canonical-signed NVIDIA modules, so it boots cleanly under Secure Boot.
#
# The menu entry id below was read out of /boot/grub/grub.cfg at install time.
# If you remove that kernel, delete this file and run update-grub.
GRUB_DEFAULT="${target}"

# Always show the menu, briefly, so the other kernel is reachable without
# guessing a keypress.
GRUB_TIMEOUT=5
GRUB_TIMEOUT_STYLE=menu
GRUB_DISABLE_SUBMENU=false

# Show the Windows entry if os-prober finds one. Ubuntu disables os-prober by
# default; on a dual-boot machine that silently hides Windows.
GRUB_DISABLE_OS_PROBER=false
EOF

    run_quiet update-grub || warn "update-grub reported a problem"

    if grep -q "set default=\"${target}\"" "$cfg"; then
        ok "GRUB default pinned to $keep"
    else
        warn "GRUB_DEFAULT was written but grub.cfg does not show it taking effect."
        warn "Check: grep 'set default' $cfg"
    fi

    if grep -qi 'windows' "$cfg"; then
        ok "a Windows entry is present in the GRUB menu"
    else
        note "no Windows entry found by os-prober."
        note "If you dual-boot, see docs/INSTALL-ZORIN.md -- os-prober needs the"
        note "Windows ESP to be visible and 'ntfs-3g' installed."
    fi
}
