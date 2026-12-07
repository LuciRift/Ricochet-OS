#!/bin/bash
# MODULE-DESC: sysctl, file limits, zram, shader cache, NVIDIA suspend units
#
# All of this is files plus systemd unit enablement, so every change is
# recorded in the journal and reversible.

module_main() {
    step "Kernel and session tuning"

    install_file "$LUNEX_ROOT/files/etc/sysctl.d/90-lunex-gaming.conf" \
                 /etc/sysctl.d/90-lunex-gaming.conf 0644
    install_file "$LUNEX_ROOT/files/etc/security/limits.d/90-lunex.conf" \
                 /etc/security/limits.d/90-lunex.conf 0644
    install_file "$LUNEX_ROOT/files/etc/systemd/system.conf.d/90-lunex-limits.conf" \
                 /etc/systemd/system.conf.d/90-lunex-limits.conf 0644
    install_file "$LUNEX_ROOT/files/etc/systemd/user.conf.d/90-lunex-limits.conf" \
                 /etc/systemd/user.conf.d/90-lunex-limits.conf 0644

    if (( DRY_RUN )); then
        dry "sysctl --system"
    else
        run_quiet sysctl --system || warn "sysctl --system reported a problem"
        local mmc
        mmc="$(sysctl -n vm.max_map_count 2>/dev/null || echo '?')"
        ok "vm.max_map_count is now $mmc"
    fi

    # --- shader cache ------------------------------------------------------
    # Generated rather than copied, because the size comes from the config.
    step "Shader cache"
    write_file /etc/environment.d/90-lunex.conf 0644 <<EOF
# Installed by lunex. Remove with: sudo lunex-setup --uninstall
#
# Keep compiled shaders on disk and give them room. Blackwell shader
# compilation is the single largest source of first-run stutter, and the
# default cache is small enough that a big title evicts its own shaders.
__GL_SHADER_DISK_CACHE=1
__GL_SHADER_DISK_CACHE_SIZE=${LUNEX_SHADER_CACHE_SIZE}
# Mesa's equivalent, for anything running on the AMD iGPU.
MESA_SHADER_CACHE_MAX_SIZE=4G
EOF
    ok "shader cache limit set to ${LUNEX_SHADER_CACHE_SIZE} bytes"

    # --- zram --------------------------------------------------------------
    step "zram swap"
    if pkg_exists zram-tools; then
        apt_install_optional zram-tools
        record_packages 50-tuning zram-tools
        write_file /etc/default/zramswap 0644 <<EOF
# Installed by lunex. Remove with: sudo lunex-setup --uninstall
#
# ${LUNEX_ZRAM_PERCENT}% of RAM, zstd-compressed. Deliberately modest: with 32 GB and
# fast storage a large zram mostly burns CPU that a game wants.
ALGO=zstd
PERCENT=${LUNEX_ZRAM_PERCENT}
PRIORITY=100
EOF
        if (( DRY_RUN )); then
            dry "systemctl restart zramswap"
        else
            run_quiet systemctl enable zramswap.service || warn "could not enable zramswap"
            run_quiet systemctl restart zramswap.service || warn "could not start zramswap"
            ok "zram configured at ${LUNEX_ZRAM_PERCENT}% of RAM"
        fi
    else
        warn "zram-tools is not available -- skipping zram"
    fi

    # --- NVIDIA suspend/resume --------------------------------------------
    # The single most commonly missed step. NVreg_PreserveVideoMemoryAllocations
    # (set in module 20) does nothing unless these units run, and the symptom
    # is a black screen or a dead session after suspend.
    if (( HAS_NVIDIA )); then
        step "NVIDIA suspend/resume services"
        local unit enabled_any=0
        for unit in nvidia-suspend.service nvidia-resume.service nvidia-hibernate.service; do
            if systemctl list-unit-files "$unit" >/dev/null 2>&1 \
               && systemctl list-unit-files --no-legend "$unit" 2>/dev/null | grep -q "$unit"; then
                if [[ "$(systemctl is-enabled "$unit" 2>/dev/null)" == "enabled" ]]; then
                    ok "$unit already enabled"
                else
                    run_quiet systemctl enable "$unit" && ok "enabled $unit" \
                        || warn "could not enable $unit"
                    record_note 50-tuning "enabled $unit"
                fi
                enabled_any=1
            fi
        done
        if ! (( enabled_any )); then
            if (( DRY_RUN )); then
                dry "enable nvidia-suspend/resume/hibernate once the driver is installed"
            else
                warn "The nvidia suspend units are not present yet."
                warn "They arrive with the driver; re-run this module after a reboot:"
                warn "    sudo ./lunex-setup --only 50-tuning"
            fi
        fi
    fi

    # --- storage -----------------------------------------------------------
    step "Storage"
    if (( DRY_RUN )); then
        dry "systemctl enable fstrim.timer"
    else
        if [[ "$(systemctl is-enabled fstrim.timer 2>/dev/null)" == "enabled" ]]; then
            ok "fstrim.timer already enabled"
        else
            run_quiet systemctl enable --now fstrim.timer && ok "enabled fstrim.timer" \
                || warn "could not enable fstrim.timer"
            record_note 50-tuning "enabled fstrim.timer"
        fi
        # The Samsung 870 QVO is QLC with a small SLC cache. Periodic TRIM
        # matters more on it than on a typical TLC drive, and large installs
        # slowing down near the end is the drive, not a fault.
        if lsblk -dno MODEL 2>/dev/null | grep -qi 'QVO'; then
            note "A Samsung QVO (QLC) drive is present: sustained writes will slow"
            note "down once the SLC cache fills. That is expected behaviour."
        fi
    fi

    # --- CPU ---------------------------------------------------------------
    step "CPU and power"
    apt_install_optional linux-cpupower power-profiles-daemon
    record_packages 50-tuning "linux-cpupower power-profiles-daemon"

    if (( DRY_RUN )); then
        dry "powerprofilesctl set $LUNEX_POWER_PROFILE"
    else
        # Zen 5 on a 7.x/6.17 kernel uses amd-pstate-epp by default, which is
        # the right driver. Report it rather than forcing a governor -- pinning
        # 'performance' on amd-pstate-epp mostly just raises idle power.
        local drv
        drv="$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver 2>/dev/null || echo unknown)"
        info "cpufreq driver: $drv"
        if have powerprofilesctl; then
            local current
            current="$(powerprofilesctl get 2>/dev/null || true)"
            if [[ "$current" == "$LUNEX_POWER_PROFILE" ]]; then
                ok "power profile already '$current'"
            elif powerprofilesctl list 2>/dev/null | grep -q "$LUNEX_POWER_PROFILE"; then
                run_quiet powerprofilesctl set "$LUNEX_POWER_PROFILE" \
                    && ok "power profile set to '$LUNEX_POWER_PROFILE'" \
                    || warn "could not set the power profile"
                record_note 50-tuning "power profile changed from '${current:-unknown}' to '$LUNEX_POWER_PROFILE'"
            else
                warn "'$LUNEX_POWER_PROFILE' is not an available power profile"
            fi
        fi
    fi

    ok "Tuning done"
    note "File-descriptor and systemd limits take effect after a reboot."
}
