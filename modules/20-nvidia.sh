#!/bin/bash
# MODULE-DESC: NVIDIA open-kernel-module driver, signed modules, 32-bit, VA-API
#
# The RTX 5070 Ti is Blackwell (GB203). Blackwell works ONLY with NVIDIA's
# open kernel modules, so this module installs an "-open" driver package and
# then proves the loaded module is the open one rather than trusting apt.
#
# Secure Boot: Canonical ships prebuilt, signed linux-modules-nvidia-* packages
# for each kernel ABI. Where one exists for the running kernel we use it, and
# then Secure Boot needs no MOK enrollment at all. DKMS is the fallback, and
# the module says so loudly when it has to take that path.

# ---------------------------------------------------------------------------

module_main() {
    step "NVIDIA driver"

    if ! (( HAS_NVIDIA )); then
        warn "No NVIDIA GPU detected -- skipping the driver entirely."
        note "Nothing was installed. If you expected a GPU here, check that it"
        note "is seated and visible in: lspci -nn | grep -i vga"
        return 0
    fi

    apt_update

    # --- choose a branch ---------------------------------------------------
    local branch
    if ! branch="$(nvidia_pick_branch)"; then
        err "No nvidia-driver-<N>-open package new enough (>= $LUNEX_NVIDIA_MIN_BRANCH) is available."
        err "Available open branches:"
        nvidia_open_branches | sed 's/^/        nvidia-driver-/;s/$/-open/' >&2
        die "no suitable open-module driver in the archive"
    fi

    local driver_pkg="nvidia-driver-${branch}-open"
    if ! pkg_exists "$driver_pkg"; then
        die "requested branch $branch has no package $driver_pkg in this release"
    fi
    if pkg_is_transitional "$driver_pkg"; then
        die "$driver_pkg is a transitional stub in this release; pick another branch"
    fi

    local driver_version
    driver_version="$(pkg_candidate "$driver_pkg")"
    ok "selected $driver_pkg ($driver_version)"

    if (( NVIDIA_IS_BLACKWELL )) && (( branch < 570 )); then
        die "branch $branch cannot drive a Blackwell card; 570 or newer is required"
    fi

    # --- what is already here ----------------------------------------------
    # Zorin bundles an NVIDIA driver and its installer offers a "modern NVIDIA
    # drivers" boot option, so a branch is usually already present. We
    # transition with apt rather than purging first: a purge that is followed
    # by a failed install leaves the machine with no driver at all.
    if [[ -n "$INSTALLED_NVIDIA_BRANCH" ]]; then
        if [[ "$INSTALLED_NVIDIA_BRANCH" == "$branch" ]] && pkg_installed "$driver_pkg"; then
            ok "$driver_pkg is already installed"
        else
            info "currently installed branch: $INSTALLED_NVIDIA_BRANCH -> moving to $branch"
            info "(apt handles the transition; nothing is purged first)"
        fi
    fi

    # --- signed prebuilt modules, preferred --------------------------------
    local signed_pkgs=() use_dkms=0
    if [[ "$LUNEX_NVIDIA_PREFER_SIGNED" == "yes" ]]; then
        local abi_pkg meta
        abi_pkg="$(nvidia_signed_abi_pkg "$branch" "$KERNEL_RELEASE")"

        if pkg_exists "$abi_pkg"; then
            signed_pkgs+=("$abi_pkg")
            ok "prebuilt signed modules for this kernel: $abi_pkg"
        else
            note "no exact-ABI signed package ($abi_pkg)"
        fi

        while IFS= read -r meta; do
            [[ -z "$meta" ]] && continue
            if pkg_exists "$meta"; then
                signed_pkgs+=("$meta")
                ok "ABI-tracking metapackage: $meta"
                break
            fi
        done < <(nvidia_signed_meta_pkgs "$branch" "$KERNEL_FLAVOUR")

        if (( ${#signed_pkgs[@]} == 0 )); then
            use_dkms=1
            warn "No prebuilt signed NVIDIA modules exist for kernel $KERNEL_RELEASE."
            warn "Falling back to DKMS, which builds an UNSIGNED module."
            if [[ "$SB_STATE" == "enabled" ]]; then
                warn "Secure Boot is ENABLED, so that module will be refused at boot."
                warn "After this finishes, run 'sudo lunex-secureboot' to enroll a"
                warn "key -- or turn Secure Boot off in the BIOS."
            fi
        fi
    else
        use_dkms=1
        note "LUNEX_NVIDIA_PREFER_SIGNED=no -- using DKMS by configuration"
    fi

    # --- install -----------------------------------------------------------
    # Install the module packages first. Ubuntu's driver metapackage is
    # satisfied by either DKMS or a linux-modules-nvidia package, so doing the
    # signed set first keeps DKMS out of the picture.
    #
    # The guard allows apt to remove other nvidia/libnvidia packages -- that is
    # the branch transition doing its job -- but refuses if it wants to remove
    # anything else, which would mean the resolver has found a "solution" that
    # takes away something we care about.
    local allow_removals='^(nvidia-|libnvidia-|linux-modules-nvidia-|linux-objects-nvidia-|linux-signatures-nvidia-|xserver-xorg-video-nvidia)'

    if (( ${#signed_pkgs[@]} )); then
        apt_install_guarded "$allow_removals" "${signed_pkgs[@]}"
        record_packages 20-nvidia "${signed_pkgs[@]}"
    fi

    apt_install_guarded "$allow_removals" "$driver_pkg"
    record_packages 20-nvidia "$driver_pkg"

    if (( use_dkms )); then
        local dkms_pkg="nvidia-dkms-${branch}-open"
        if pkg_exists "$dkms_pkg"; then
            apt_install_guarded "$allow_removals" "$dkms_pkg"
            record_packages 20-nvidia "$dkms_pkg"
        else
            note "$dkms_pkg not present; the driver metapackage pulled its own module source"
        fi
    fi

    # Did the old branch actually go away?
    if ! (( DRY_RUN )) && [[ -n "$INSTALLED_NVIDIA_BRANCH" ]] && [[ "$INSTALLED_NVIDIA_BRANCH" != "$branch" ]]; then
        local leftovers
        leftovers="$(dpkg-query -W -f='${binary:Package} ${db:Status-Status}\n' \
            "nvidia-driver-${INSTALLED_NVIDIA_BRANCH}*" "nvidia-dkms-${INSTALLED_NVIDIA_BRANCH}*" 2>/dev/null \
            | awk '$2=="installed"{print $1}' || true)"
        if [[ -n "$leftovers" ]]; then
            warn "packages from the old branch $INSTALLED_NVIDIA_BRANCH are still installed:"
            printf '%s\n' "$leftovers" | sed 's/^/        /' >&2
            warn "two driver branches side by side can load the wrong module."
            warn "Check with: lunex-verify   Remove with: apt purge $leftovers"
        else
            ok "old branch $INSTALLED_NVIDIA_BRANCH fully replaced"
        fi
    fi

    # --- 32-bit, for Steam and Proton --------------------------------------
    if [[ "$LUNEX_NVIDIA_I386" == "yes" ]]; then
        step "NVIDIA 32-bit libraries"
        local gl32="libnvidia-gl-${branch}:i386"
        if pkg_exists "$gl32"; then
            # Hard requirement, not optional. Without the driver's 32-bit GL
            # and Vulkan, every 32-bit game silently renders on llvmpipe --
            # it "works", at a few frames a second.
            apt_install_guarded "$allow_removals" "$gl32"
            record_packages 20-nvidia "$gl32"
            ok "$gl32 installed"
        else
            err "$gl32 is not available."
            err "Without it 32-bit games fall back to software rendering."
            err "Check that i386 multiarch is enabled (module 10-repos)."
            die "32-bit NVIDIA GL unavailable"
        fi

        # Kept deliberately short. Steam's own container runtime supplies the
        # rest, and long i386 lists are where apt dependency resolution goes
        # wrong on a mixed-arch system.
        apt_install_optional \
            libgl1:i386 libglx-mesa0:i386 libgl1-mesa-dri:i386 \
            mesa-vulkan-drivers:i386 libvulkan1:i386 \
            libasound2-plugins:i386 libsdl2-2.0-0:i386
        record_packages 20-nvidia "libgl1:i386 mesa-vulkan-drivers:i386 libvulkan1:i386"
    fi

    # --- decode/encode and inspection tools --------------------------------
    step "Video acceleration and tools"
    apt_install_optional \
        nvidia-settings libnvidia-egl-wayland1 \
        vulkan-tools mesa-utils libva-utils vdpauinfo nvtop mokutil
    record_packages 20-nvidia "nvidia-settings vulkan-tools mesa-utils libva-utils vdpauinfo nvtop mokutil"

    if pkg_exists nvidia-vaapi-driver; then
        apt_install_optional nvidia-vaapi-driver
        record_packages 20-nvidia nvidia-vaapi-driver
        ok "nvidia-vaapi-driver installed (NVENC/NVDEC via VA-API)"
    else
        warn "nvidia-vaapi-driver is not in this release."
        warn "Hardware video decode in browsers will be unavailable; everything"
        warn "else, including NVENC through ffmpeg, still works."
        warn "See docs/HARDWARE-TEST.md for building it from source if you need it."
    fi

    # --- configuration files -----------------------------------------------
    step "NVIDIA kernel and session configuration"
    install_file "$LUNEX_ROOT/files/etc/modprobe.d/lunex-nvidia.conf" \
                 /etc/modprobe.d/lunex-nvidia.conf 0644
    install_file "$LUNEX_ROOT/files/usr/lib/systemd/user-environment-generators/60-lunex-nvidia" \
                 /usr/lib/systemd/user-environment-generators/60-lunex-nvidia 0755

    # GPU launcher helpers. No nvidia-prime: prime-select is a laptop muxless
    # tool that rewrites Xorg config from a GDM hook, which is a liability on a
    # desktop with the monitors already on the discrete card.
    write_file /usr/local/bin/lunex-run-dgpu 0755 <<'EOF'
#!/bin/sh
# Installed by lunex. Run a command on the discrete NVIDIA GPU.
exec env __NV_PRIME_RENDER_OFFLOAD=1 \
         __GLX_VENDOR_LIBRARY_NAME=nvidia \
         __VK_LAYER_NV_optimus=NVIDIA_only \
         "$@"
EOF
    write_file /usr/local/bin/lunex-run-igpu 0755 <<'EOF'
#!/bin/sh
# Installed by lunex. Run a command on the AMD integrated GPU, if enabled.
exec env DRI_PRIME=1 "$@"
EOF

    # modeset=1 means the nvidia modules belong in the initramfs, otherwise
    # the handover from Plymouth to the display server flickers or blanks.
    step "Rebuilding the initramfs"
    if (( DRY_RUN )); then
        dry "update-initramfs -u -k all"
    else
        run_quiet update-initramfs -u -k all || warn "update-initramfs reported a problem"
        ok "initramfs rebuilt for all installed kernels"
    fi

    # --- prove it ----------------------------------------------------------
    nvidia_verify_build "$branch"
}

# Checks that matter, done here rather than left to a reboot:
#   - a module file exists for the running kernel
#   - its licence is the OPEN one (proprietary reports "NVIDIA")
#   - whether it is signed, and by whom
nvidia_verify_build() {
    local branch="$1"
    step "Verifying the built module"

    if (( DRY_RUN )); then
        dry "modinfo checks for kernel $KERNEL_RELEASE"
        return 0
    fi

    local ko
    ko="$(modinfo -k "$KERNEL_RELEASE" -n nvidia 2>/dev/null || true)"
    if [[ -z "$ko" ]]; then
        err "No nvidia kernel module found for the running kernel $KERNEL_RELEASE."
        if [[ -n "$(command -v dkms)" ]]; then
            err "dkms status:"
            dkms status 2>&1 | sed 's/^/        /' >&2 || true
        fi
        die "the driver installed but produced no kernel module"
    fi
    ok "module file: $ko"

    local lic
    lic="$(modinfo -k "$KERNEL_RELEASE" -F license nvidia 2>/dev/null | head -1 || true)"
    case "$lic" in
        *"Dual MIT/GPL"*|*MIT*)
            ok "licence: $lic  -- this is the OPEN kernel module"
            ;;
        *)
            err "licence: ${lic:-unknown}"
            err "That is the PROPRIETARY module. A Blackwell card (RTX 50-series)"
            err "will not work with it -- expect no display or a software fallback."
            if (( NVIDIA_IS_BLACKWELL )); then
                die "proprietary module built for a Blackwell GPU"
            else
                warn "your GPU is not Blackwell, so this may still work, but it is"
                warn "not what this kit intends to install"
            fi
            ;;
    esac

    local signer
    signer="$(modinfo -k "$KERNEL_RELEASE" -F signer nvidia 2>/dev/null | head -1 || true)"
    if [[ -n "$signer" ]]; then
        ok "signed by: $signer"
        if [[ "$SB_STATE" == "enabled" ]]; then
            case "$signer" in
                *Canonical*|*Ubuntu*)
                    ok "Secure Boot is enabled and this module is Canonical-signed -- no MOK enrollment needed"
                    ;;
                *)
                    warn "Secure Boot is enabled but the module is signed by '$signer'."
                    warn "If that key is not enrolled, the module will be refused at boot."
                    warn "Run: sudo lunex-secureboot"
                    ;;
            esac
        fi
    else
        if [[ "$SB_STATE" == "enabled" ]]; then
            err "The module is UNSIGNED and Secure Boot is ENABLED."
            err "It will be refused at boot and you will get no NVIDIA display."
            err "Before rebooting, do one of:"
            err "    sudo lunex-secureboot          enroll a key (guided)"
            err "    disable Secure Boot in the BIOS"
            record_note 20-nvidia "unsigned NVIDIA module with Secure Boot enabled; MOK enrollment required"
        else
            note "module is unsigned, but Secure Boot is $SB_STATE -- it will load"
        fi
    fi

    note "The running kernel still has the old (or no) module loaded."
    note "nvidia-smi will be meaningful after a reboot."
}
