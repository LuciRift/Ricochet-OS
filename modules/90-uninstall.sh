#!/bin/bash
# MODULE-DESC: reverse everything the kit did
#
# Replays /var/lib/lunex/journal in reverse: files we created are deleted,
# files we replaced are restored from their backup, and anything that needs a
# human decision is listed rather than guessed at.
#
# Packages are NOT removed by default. Taking the graphics driver off a machine
# that currently boots with it is far more dangerous than leaving it, and you
# may well want to keep Steam. The module prints exactly what to run if you do
# want them gone.

module_main() {
    step "Uninstall"

    if [[ ! -f "$LUNEX_JOURNAL" ]]; then
        warn "no journal at $LUNEX_JOURNAL -- nothing recorded, nothing to undo"
        return 0
    fi

    local n_files n_pkgs n_notes
    n_files="$(awk -F'\t' '$1=="newfile"||$1=="replaced"' "$LUNEX_JOURNAL" | wc -l)"
    n_pkgs="$(awk -F'\t' '$1=="pkgs"' "$LUNEX_JOURNAL" | wc -l)"
    n_notes="$(awk -F'\t' '$1=="note"' "$LUNEX_JOURNAL" | wc -l)"

    info "journal: $n_files file change(s), $n_pkgs package record(s), $n_notes note(s)"

    if ! confirm "Restore every file lunex changed?"; then
        info "nothing done"
        return 0
    fi

    # --- files, newest first -----------------------------------------------
    step "Restoring files"
    local restored=0 removed=0
    local action path detail
    while IFS=$'\t' read -r action path detail; do
        case "$action" in
            replaced)
                if [[ -f "$detail" ]]; then
                    if (( DRY_RUN )); then
                        dry "restore $path from $detail"
                    else
                        install -D -m 0644 "$detail" "$path" 2>/dev/null \
                            && { ok "restored $path"; restored=$((restored+1)); } \
                            || warn "could not restore $path"
                        # Keep the original mode where we can tell what it was.
                        chmod --reference="$detail" "$path" 2>/dev/null || true
                    fi
                else
                    warn "backup missing for $path (expected $detail) -- left as it is"
                fi
                ;;
            newfile)
                if [[ -e "$path" ]]; then
                    if (( DRY_RUN )); then
                        dry "rm $path"
                    else
                        rm -f "$path" && { ok "removed $path"; removed=$((removed+1)); } \
                            || warn "could not remove $path"
                    fi
                else
                    note "already gone: $path"
                fi
                ;;
        esac
    done < <(tac "$LUNEX_JOURNAL")

    info "restored $restored, removed $removed"

    # --- regenerate what depends on those files ----------------------------
    step "Regenerating system state"
    if (( DRY_RUN )); then
        dry "sysctl --system; update-initramfs -u -k all; update-grub"
    else
        run_quiet sysctl --system || warn "sysctl --system reported a problem"
        run_quiet update-initramfs -u -k all || warn "update-initramfs reported a problem"
        if have update-grub; then
            run_quiet update-grub || warn "update-grub reported a problem"
        fi
        ok "sysctl, initramfs and GRUB regenerated"
    fi

    # --- things a human must decide ----------------------------------------
    if (( n_notes )); then
        step "Changes you may want to reverse by hand"
        awk -F'\t' '$1=="note"{printf "    [%s] %s\n", $2, $3}' "$LUNEX_JOURNAL"
    fi

    # --- packages, listed not removed --------------------------------------
    if (( n_pkgs )); then
        step "Packages lunex installed"
        local pkglist
        pkglist="$(awk -F'\t' '$1=="pkgs" && $2 !~ /flatpak/{print $3}' "$LUNEX_JOURNAL" \
                   | tr ' ' '\n' | sort -u | tr '\n' ' ')"
        local fplist
        fplist="$(awk -F'\t' '$1=="pkgs" && $2 ~ /flatpak/{print $3}' "$LUNEX_JOURNAL" \
                  | sort -u | tr '\n' ' ')"

        info "These are NOT removed automatically. Removing the graphics driver"
        info "from a machine that currently boots with it is riskier than leaving"
        info "it, and you probably want to keep some of the rest."
        printf '\n'
        if [[ -n "$pkglist" ]]; then
            printf '    apt packages:\n'
            printf '%s\n' "$pkglist" | tr ' ' '\n' | grep -v '^$' | sed 's/^/        /'
            printf '\n    To remove them (read the list first, and keep a kernel that boots):\n'
            printf '        sudo apt-get purge %s\n' "$pkglist"
            printf '        sudo apt-get autoremove\n'
        fi
        if [[ -n "$fplist" ]]; then
            printf '\n    flatpaks:\n'
            printf '%s\n' "$fplist" | tr ' ' '\n' | grep -v '^$' | sed 's/^/        /'
            printf '\n        flatpak uninstall %s\n' "$fplist"
        fi
        printf '\n'
    fi

    # --- retire the journal ------------------------------------------------
    if ! (( DRY_RUN )); then
        local stamp
        stamp="$(date +%Y%m%d-%H%M%S)"
        mv "$LUNEX_JOURNAL" "$LUNEX_JOURNAL.undone-$stamp"
        ok "journal archived as $LUNEX_JOURNAL.undone-$stamp"
        note "backups are kept in $LUNEX_BACKUP_DIR -- delete that directory when"
        note "you are satisfied nothing else is needed"
    fi

    step "Done"
    info "Reboot to pick up the restored initramfs, GRUB and limits."
    info "Then confirm with: lunex-verify"
}
