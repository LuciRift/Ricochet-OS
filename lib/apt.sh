#!/bin/bash
# lib/apt.sh -- apt wrappers that fail loudly instead of quietly.
#
# apt-get -y exits 0 in several situations where it did not do what you asked,
# so every helper here checks the result rather than trusting the exit code.

[[ -n "${LUNEX_APT_SOURCED:-}" ]] && return 0
LUNEX_APT_SOURCED=1

export DEBIAN_FRONTEND=noninteractive
APT_UPDATED=0

apt_update() {
    local force="${1:-}"
    if (( APT_UPDATED )) && [[ "$force" != "force" ]]; then
        return 0
    fi
    step "Refreshing package lists"
    if (( DRY_RUN )); then
        dry "apt-get update"
        APT_UPDATED=1
        return 0
    fi

    # Checked in two separate steps on purpose. Piping apt-get into grep makes
    # the pipeline's status grep's (or, under pipefail, ambiguous), so a failed
    # update could read as "no errors found".
    # An assignment from a failing command substitution trips set -e, so the
    # status is collected through an || list instead.
    local out rc=0
    out="$(apt-get update 2>&1)" || rc=$?
    printf '%s\n' "$out" | sed 's/^/    /'

    if (( rc != 0 )); then
        warn "apt-get update exited $rc"
    fi
    if printf '%s\n' "$out" | grep -qE '^(Err:|W: Failed|E: )'; then
        warn "apt-get update reported repository errors (see above)."
        warn "Installing anything now may use stale package lists."
    fi
    APT_UPDATED=1
}

# pkg_exists NAME -- is there an installation candidate?
pkg_exists() {
    apt-cache policy -- "$1" 2>/dev/null | grep -q '^  Candidate: [^(]'
}

# pkg_installed NAME
pkg_installed() {
    [[ "$(dpkg-query -W -f='${db:Status-Status}' -- "$1" 2>/dev/null)" == "installed" ]]
}

# pkg_candidate NAME -- print the candidate version, or nothing.
pkg_candidate() {
    apt-cache policy -- "$1" 2>/dev/null | awk '/^  Candidate:/{print $2}'
}

# pkg_is_transitional NAME -- Ubuntu files transitional stubs under oldlibs.
# Installing one of those instead of the real package is a silent downgrade.
pkg_is_transitional() {
    local section
    section="$(apt-cache show -- "$1" 2>/dev/null | awk -F': ' '/^Section:/{print $2; exit}')"
    [[ "$section" == *oldlibs* ]]
}

# apt_install PKG... -- hard requirement. Dies if any package will not install.
apt_install() {
    [[ $# -eq 0 ]] && return 0
    local missing=()
    local p
    for p in "$@"; do
        pkg_exists "$p" || missing+=("$p")
    done
    if (( ${#missing[@]} )); then
        die "required package(s) not available in this release: ${missing[*]}"
    fi

    local todo=()
    for p in "$@"; do
        pkg_installed "$p" || todo+=("$p")
    done
    if (( ${#todo[@]} == 0 )); then
        note "already installed: $*"
        return 0
    fi

    info "installing: ${todo[*]}"
    if (( DRY_RUN )); then
        dry "apt-get install -y ${todo[*]}"
        return 0
    fi

    if ! apt-get install -y -- "${todo[@]}"; then
        die "apt-get install failed for: ${todo[*]}"
    fi

    # Trust nothing: confirm each one actually landed.
    local failed=()
    for p in "${todo[@]}"; do
        pkg_installed "$p" || failed+=("$p")
    done
    (( ${#failed[@]} )) && die "apt reported success but these are not installed: ${failed[*]}"
    return 0
}

# apt_install_optional PKG... -- best effort. Missing packages are a warning.
apt_install_optional() {
    [[ $# -eq 0 ]] && return 0
    local available=() p
    for p in "$@"; do
        if pkg_exists "$p"; then
            available+=("$p")
        else
            warn "not in this release, skipping: $p"
        fi
    done
    (( ${#available[@]} == 0 )) && return 0

    local todo=()
    for p in "${available[@]}"; do
        pkg_installed "$p" || todo+=("$p")
    done
    if (( ${#todo[@]} == 0 )); then
        note "already installed: ${available[*]}"
        return 0
    fi

    info "installing (optional): ${todo[*]}"
    if (( DRY_RUN )); then
        dry "apt-get install -y ${todo[*]}"
        return 0
    fi

    if ! apt-get install -y -- "${todo[@]}"; then
        warn "optional install failed, continuing: ${todo[*]}"
        return 0
    fi
    for p in "${todo[@]}"; do
        pkg_installed "$p" || warn "optional package did not install: $p"
    done
    return 0
}

# apt_would_remove PKG... -- print what an install would REMOVE.
#
# This is the guard against apt "solving" a conflict by taking the graphics
# driver away. Callers refuse to proceed when this is non-empty and
# unexpected.
apt_would_remove() {
    apt-get install -s -- "$@" 2>/dev/null | awk '/^Remv /{print $2}' || true
    return 0
}

# apt_install_guarded ALLOW_REMOVE_REGEX PKG...
#
# Installs, but aborts first if apt plans to remove anything that does not
# match ALLOW_REMOVE_REGEX. Pass '^$' to allow no removals at all.
apt_install_guarded() {
    local allow="$1"; shift
    [[ $# -eq 0 ]] && return 0

    # The simulation is run here rather than through apt_would_remove, because
    # a command substitution is a subshell: a status set inside one cannot be
    # read back out. We need both the removal list and whether apt could solve
    # the request at all.
    local sim sim_rc=0
    sim="$(apt-get install -s -- "$@" 2>&1)" || sim_rc=1

    # A failed simulation means apt has no way to install this. Saying so here,
    # with apt's own explanation, is far more useful than letting the real
    # install fail a moment later with the same message buried in a log.
    if (( sim_rc )); then
        err "apt cannot work out how to install: $*"
        printf '%s\n' "$sim" | tail -20 | sed 's/^/        /' >&2
        die "unresolvable dependencies"
    fi

    local removals unexpected=()
    removals="$(printf '%s\n' "$sim" | awk '/^Remv /{print $2}')"

    if [[ -n "$removals" ]]; then
        local r
        while IFS= read -r r; do
            [[ -z "$r" ]] && continue
            if [[ "$r" =~ $allow ]]; then
                note "apt will remove (expected): $r"
            else
                unexpected+=("$r")
            fi
        done <<< "$removals"
    fi

    if (( ${#unexpected[@]} )); then
        err "apt wants to remove packages this module did not expect:"
        local u
        for u in "${unexpected[@]}"; do err "    $u"; done
        err "Refusing to continue. Inspect with:"
        err "    apt-get install -s $*"
        die "unexpected package removals"
    fi

    apt_install "$@"
}

# apt_purge PKG... -- used only by the uninstall module.
apt_purge() {
    [[ $# -eq 0 ]] && return 0
    local todo=() p
    for p in "$@"; do
        pkg_installed "$p" && todo+=("$p")
    done
    (( ${#todo[@]} == 0 )) && return 0
    info "removing: ${todo[*]}"
    if (( DRY_RUN )); then
        dry "apt-get purge -y ${todo[*]}"
        return 0
    fi
    apt-get purge -y -- "${todo[@]}" || warn "purge failed for: ${todo[*]}"
}

# debconf_preseed "pkg question type value"
debconf_preseed() {
    if (( DRY_RUN )); then
        dry "debconf-set-selections <<< '$*'"
        return 0
    fi
    printf '%s\n' "$*" | debconf-set-selections
}

# apt_source_has COMPONENT -- is a component enabled for the current release?
# Handles both sources.list and the deb822 .sources format Ubuntu 24.04 uses.
apt_source_has() {
    local component="$1"
    apt-cache policy 2>/dev/null | grep -qE "/${component}[[:space:]]" && return 0
    return 1
}
