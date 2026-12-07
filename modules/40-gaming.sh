#!/bin/bash
# MODULE-DESC: Steam, Lutris, Wine/Proton tooling, MangoHud, GameMode, gamescope
#
# Everything here comes from Ubuntu's archive except three Flatpaks for things
# Ubuntu does not package well. Zorin advertises bundled game optimisations, so
# each piece is checked before installing rather than installed blindly.

module_main() {
    step "Gaming stack"
    apt_update

    # --- Steam -------------------------------------------------------------
    if [[ "$LUNEX_INSTALL_STEAM" == "yes" ]]; then
        if pkg_installed steam-installer || pkg_installed steam || have steam; then
            ok "Steam is already installed"
        elif pkg_exists steam-installer; then
            # Preseed the licence, otherwise the install stops on an
            # interactive debconf prompt that nobody sees under a tee.
            debconf_preseed "steam steam/question select I AGREE"
            debconf_preseed "steam steam/license note "
            apt_install steam-installer
            record_packages 40-gaming steam-installer
            ok "Steam installed"
        else
            warn "steam-installer is not available -- is 'multiverse' enabled?"
        fi
    else
        note "Steam skipped by configuration"
    fi

    # --- launchers ---------------------------------------------------------
    if [[ "$LUNEX_INSTALL_LUTRIS" == "yes" ]]; then
        apt_install_optional lutris
        record_packages 40-gaming lutris
    fi

    # --- Wine / Proton -----------------------------------------------------
    if [[ "$LUNEX_INSTALL_WINE" == "yes" ]]; then
        step "Wine and Proton tooling"
        # wine64 and wine32 come in via the wine metapackage; naming them
        # explicitly as optional keeps the run going if one is renamed.
        apt_install_optional wine winetricks protontricks
        apt_install_optional wine64 wine32:i386
        record_packages 40-gaming "wine winetricks protontricks"
    fi

    # --- overlay, scheduling, compositor ------------------------------------
    step "Overlay and performance tools"
    apt_install_optional mangohud gamemode gamescope vkbasalt goverlay
    apt_install_optional mangohud:i386 libgamemode0:i386 libgamemodeauto0:i386
    record_packages 40-gaming "mangohud gamemode gamescope vkbasalt goverlay"

    # GameMode's daemon needs the user in its group to raise priorities.
    local user
    user="$(target_user)"
    if [[ -n "$user" ]] && getent group gamemode >/dev/null 2>&1; then
        if id -nG "$user" 2>/dev/null | tr ' ' '\n' | grep -qx gamemode; then
            ok "$user is already in the gamemode group"
        else
            run usermod -aG gamemode "$user"
            record_note 40-gaming "added $user to the gamemode group"
            info "added $user to the gamemode group (takes effect at next login)"
        fi
    fi

    # --- MangoHud default config -------------------------------------------
    # Into /etc/skel for future accounts, and into the current user's config
    # if they do not already have one of their own.
    install_file "$LUNEX_ROOT/files/etc/skel/.config/MangoHud/MangoHud.conf" \
                 /etc/skel/.config/MangoHud/MangoHud.conf 0644

    if [[ -n "$user" ]]; then
        local home conf
        home="$(target_home "$user")"
        conf="$home/.config/MangoHud/MangoHud.conf"
        if [[ -n "$home" ]] && [[ ! -f "$conf" ]]; then
            if (( DRY_RUN )); then
                dry "install MangoHud.conf for $user at $conf"
            else
                install -d -m 0755 -o "$user" -g "$user" "$(dirname "$conf")"
                install -m 0644 -o "$user" -g "$user" \
                    "$LUNEX_ROOT/files/etc/skel/.config/MangoHud/MangoHud.conf" "$conf"
                journal_record newfile "$conf" -
                ok "MangoHud config written for $user"
            fi
        elif [[ -f "$conf" ]]; then
            note "$user already has a MangoHud config -- left alone"
        fi
    fi

    # --- Flatpaks ----------------------------------------------------------
    if [[ "$LUNEX_INSTALL_FLATPAKS" == "yes" ]]; then
        step "Flatpak extras"
        if ! have flatpak; then
            apt_install_optional flatpak
        fi
        if ! have flatpak; then
            warn "flatpak is unavailable -- skipping Heroic, ProtonUp-Qt and Flatseal"
            return 0
        fi

        # Zorin ships Flathub configured. Assert rather than adding a remote
        # behind the user's back.
        if flatpak remotes --columns=name 2>/dev/null | grep -qx flathub; then
            ok "Flathub remote present"
        else
            warn "Flathub is not configured."
            if confirm "Add the Flathub remote?"; then
                run flatpak remote-add --if-not-exists flathub \
                    https://dl.flathub.org/repo/flathub.flatpakrepo
                record_note 40-gaming "added the flathub flatpak remote"
            else
                warn "skipping Flatpak extras"
                return 0
            fi
        fi

        # Only things Ubuntu does not package usefully.
        local fp
        for fp in com.heroicgameslauncher.hgl \
                  net.davidotek.pupgui2 \
                  com.github.tchx84.Flatseal; do
            if flatpak info "$fp" >/dev/null 2>&1; then
                note "already installed: $fp"
            else
                info "installing flatpak: $fp"
                if (( DRY_RUN )); then
                    dry "flatpak install -y --noninteractive flathub $fp"
                elif flatpak install -y --noninteractive flathub "$fp"; then
                    journal_record pkgs 40-gaming-flatpak "$fp"
                else
                    warn "flatpak install failed: $fp"
                fi
            fi
        done

        # Vulkan layers, so Flatpak'd games get the overlay and gamescope too.
        # Both are pinned to the runtime branch Flathub games use; a missing
        # branch is a warning, not a failure.
        local layer
        for layer in org.freedesktop.Platform.VulkanLayer.MangoHud \
                     org.freedesktop.Platform.VulkanLayer.gamescope; do
            if flatpak info "$layer" >/dev/null 2>&1; then
                note "already installed: $layer"
            else
                if (( DRY_RUN )); then
                    dry "flatpak install -y --noninteractive flathub $layer"
                elif flatpak install -y --noninteractive flathub "$layer" 2>/dev/null; then
                    journal_record pkgs 40-gaming-flatpak "$layer"
                    ok "installed $layer"
                else
                    warn "could not install $layer (branch may differ on Flathub)"
                fi
            fi
        done
    fi

    ok "Gaming stack done"
}
