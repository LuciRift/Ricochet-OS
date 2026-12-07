#!/bin/bash
# MODULE-DESC: optional -- #00318A accent colour and dark default (only desktop change)
#
# This is the one module that touches the desktop, and it is deliberately
# minimal. Zorin owns the desktop: the layout, the panel, the theme and the
# icons are all left exactly as Zorin ships them. All this does is recolour the
# accent and default to dark.
#
# It is per-user and additive. Rather than overwriting gtk.css -- which Zorin
# or you may already be using -- it writes its own lunex-accent.css and adds a
# single @import line to gtk.css, so removing it restores the original exactly.
#
# Skip with:  sudo ./lunex-setup --skip 70-appearance
#   or set LUNEX_APPLY_ACCENT="no" in the config.

module_main() {
    step "Accent colour and dark mode"

    if [[ "$LUNEX_APPLY_ACCENT" != "yes" ]]; then
        note "LUNEX_APPLY_ACCENT=no -- Zorin's appearance left completely alone"
        return 0
    fi

    local user home
    user="$(target_user)"
    if [[ -z "$user" ]]; then
        warn "could not work out which user to configure."
        warn "Run with: sudo LUNEX_USER=yourname ./lunex-setup --only 70-appearance"
        return 0
    fi
    home="$(target_home "$user")"
    if [[ -z "$home" ]] || [[ ! -d "$home" ]]; then
        warn "no home directory for $user -- skipping"
        return 0
    fi
    info "configuring appearance for $user ($home)"

    # ---------------------------------------------------------------------
    # The palette.
    #
    # #00318A has a relative luminance of about 0.033. Against white that is
    # roughly 12.7:1, so as a FILLED BACKGROUND with white text it is
    # excellent. Against a dark window background it is about 1.5:1, which is
    # unreadable -- so accent *text*, links and icons use a lighter tint of
    # the same hue instead. Two tokens, two jobs.
    # ---------------------------------------------------------------------
    local bg="$LUNEX_ACCENT_BG" fg="$LUNEX_ACCENT_FG" text="$LUNEX_ACCENT_TEXT"
    info "accent fill  $bg  (white text on it: ~12.7:1)"
    info "accent text  $text  (readable on dark: ~6:1)"

    accent_css_write "$user" "$home" "$bg" "$fg" "$text"
    accent_set_dark "$user"

    ok "Accent applied"
    note "Already-running GTK apps need restarting. Zorin's own Appearance app"
    note "may reset the accent if you change a theme there -- re-run this module."
}

# Write the accent stylesheet for both GTK versions and hook it in.
accent_css_write() {
    local user="$1" home="$2" bg="$3" fg="$4" text="$5"
    local ver

    for ver in 3.0 4.0; do
        local dir="$home/.config/gtk-${ver}"
        local ours="$dir/lunex-accent.css"
        local main="$dir/gtk.css"

        # GTK4/libadwaita needs both spellings. libadwaita 1.6+ reads CSS
        # custom properties on :root and deprecates the named colours, but
        # older apps -- and all of GTK3 -- understand only @define-color. Set
        # both and every app picks up at least one.
        local body
        body="$(cat <<EOF
/* Written by lunex. Do not edit: re-running lunex-setup overwrites it.
 * Remove with: sudo lunex-setup --uninstall
 *
 * Accent fill is ${bg}. Accent TEXT is ${text}, a lighter tint of the same
 * hue, because ${bg} on a dark background is about 1.5:1 and unreadable.
 */

@define-color accent_bg_color ${bg};
@define-color accent_fg_color ${fg};
@define-color accent_color ${text};

/* GTK3 names for the same roles. */
@define-color theme_selected_bg_color ${bg};
@define-color theme_selected_fg_color ${fg};
@define-color selected_bg_color ${bg};
@define-color selected_fg_color ${fg};
@define-color link_color ${text};
@define-color success_color #3BD16F;
@define-color warning_color #F2A23B;
@define-color error_color #E0484F;

/* libadwaita 1.6+ custom properties. */
:root {
  --accent-bg-color: ${bg};
  --accent-fg-color: ${fg};
  --accent-color: ${text};
}
EOF
)"
        if (( DRY_RUN )); then
            dry "write $ours as $user"
        else
            install -d -m 0755 -o "$user" -g "$user" "$dir"
            local tmp; tmp="$(mktemp)"
            printf '%s\n' "$body" > "$tmp"
            if [[ -f "$ours" ]] && cmp -s "$tmp" "$ours"; then
                note "unchanged: $ours"
            else
                [[ -f "$ours" ]] || journal_record newfile "$ours" -
                install -m 0644 -o "$user" -g "$user" "$tmp" "$ours"
                ok "wrote $ours"
            fi
            rm -f "$tmp"
        fi

        # Hook it in without clobbering an existing gtk.css. GTK only reads
        # gtk.css, so a one-line @import is the least invasive way in.
        local import_line='@import url("lunex-accent.css");'
        if (( DRY_RUN )); then
            dry "ensure $main starts with: $import_line"
            continue
        fi

        if [[ ! -f "$main" ]]; then
            journal_record newfile "$main" -
            printf '%s\n' "$import_line" > "$main"
            chown "$user:$user" "$main"
            chmod 0644 "$main"
            ok "created $main"
        elif grep -qF 'lunex-accent.css' "$main"; then
            note "$main already imports the accent stylesheet"
        else
            # @import has to come first in CSS, so prepend rather than append.
            local backup="$LUNEX_BACKUP_DIR/${main//\//_}.$(date +%Y%m%d%H%M%S)"
            install -d -m 0755 "$LUNEX_BACKUP_DIR"
            cp -a "$main" "$backup"
            journal_record replaced "$main" "$backup"
            local tmp; tmp="$(mktemp)"
            { printf '%s\n' "$import_line"; cat "$main"; } > "$tmp"
            install -m 0644 -o "$user" -g "$user" "$tmp" "$main"
            rm -f "$tmp"
            ok "added the import to your existing $main (original saved)"
        fi
    done
}

accent_set_dark() {
    local user="$1"

    if ! have gsettings; then
        warn "gsettings not available -- skipping the dark-mode and accent settings"
        return 0
    fi

    if [[ "$LUNEX_FORCE_DARK" == "yes" ]]; then
        local current
        current="$(as_user "$user" gsettings get org.gnome.desktop.interface color-scheme 2>/dev/null | tr -d "'" || true)"
        if [[ "$current" == "prefer-dark" ]]; then
            ok "colour scheme is already prefer-dark"
        else
            record_note 70-appearance "color-scheme for $user changed from '${current:-unset}' to prefer-dark"
            as_user "$user" gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark' \
                && ok "dark mode set as the default" \
                || warn "could not set color-scheme"
        fi
    fi

    # GNOME's built-in accent-color is an enum of named presets, not a hex
    # value, and it only exists from GNOME 47. Where it exists, set it to the
    # nearest preset so anything that reads only the enum -- and ignores our
    # CSS -- at least lands on blue.
    if as_user "$user" gsettings range org.gnome.desktop.interface accent-color >/dev/null 2>&1; then
        local acc
        acc="$(as_user "$user" gsettings get org.gnome.desktop.interface accent-color 2>/dev/null | tr -d "'" || true)"
        if [[ "$acc" == "blue" ]]; then
            ok "GNOME accent enum already 'blue'"
        else
            record_note 70-appearance "accent-color for $user changed from '${acc:-unset}' to blue"
            as_user "$user" gsettings set org.gnome.desktop.interface accent-color 'blue' \
                && ok "GNOME accent enum set to 'blue' (fallback for apps that ignore CSS)" \
                || warn "could not set accent-color"
        fi
    else
        note "this GNOME has no accent-color setting -- the CSS above is the whole"
        note "mechanism, which is fine; it is what libadwaita apps actually read"
    fi
}
