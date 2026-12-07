#!/bin/bash
# MODULE-DESC: enable required apt components and i386 multiarch
#
# Deliberately adds no third-party repository. Everything this kit installs is
# in Ubuntu's own archive:
#   restricted  -- nvidia-driver-*-open and linux-modules-nvidia-*
#   multiverse  -- steam-installer
#   universe    -- lutris, mangohud, gamescope, zram-tools
#
# The graphics-drivers PPA is specifically NOT used: for noble it publishes
# older branches (570/575/580) and no -open flavours, so it would be a
# downgrade from the archive.

module_main() {
    step "Repositories and multiarch"

    # Zorin enables all four components, but assert rather than assume -- a
    # missing component shows up much later as a confusing "no candidate".
    local component
    for component in main restricted universe multiverse; do
        if apt_source_has "$component"; then
            ok "component enabled: $component"
        else
            warn "component '$component' does not appear to be enabled"
            if have add-apt-repository; then
                run add-apt-repository -y "$component"
                APT_UPDATED=0
            else
                warn "add-apt-repository is unavailable; enable '$component' by hand"
                warn "in /etc/apt/sources.list.d/ and re-run"
            fi
        fi
    done

    # i386 must exist before the NVIDIA module, because the 32-bit GL and
    # Vulkan libraries Steam and Proton need are a separate architecture.
    if dpkg --print-foreign-architectures 2>/dev/null | grep -qx i386; then
        ok "i386 multiarch already enabled"
    else
        info "enabling i386 multiarch (Steam and 32-bit Proton titles need it)"
        run dpkg --add-architecture i386
        record_note 10-repos "i386 multiarch was enabled by lunex"
        APT_UPDATED=0
    fi

    apt_update force

    # A clean apt state before the driver work starts. A half-configured
    # package here turns into a mystery failure in module 20.
    if ! (( DRY_RUN )); then
        if dpkg-query -W -f='${db:Status-Status}\n' 2>/dev/null | grep -qv '^installed$'; then
            warn "dpkg reports packages that are not fully installed."
            info "attempting 'dpkg --configure -a' and 'apt-get -f install'"
            run dpkg --configure -a || true
            run apt-get -f install -y || true
        fi
    fi

    ok "apt is ready"
}
