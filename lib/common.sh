#!/bin/bash
# lib/common.sh -- logging, dry-run plumbing, and the rollback journal.
#
# Sourced by lunex-setup and by bin/lunex-*. Never executed directly.

# Guard against double-sourcing.
[[ -n "${LUNEX_COMMON_SOURCED:-}" ]] && return 0
LUNEX_COMMON_SOURCED=1

LUNEX_STATE_DIR="${LUNEX_STATE_DIR:-/var/lib/lunex}"
LUNEX_BACKUP_DIR="$LUNEX_STATE_DIR/backup"
LUNEX_JOURNAL="$LUNEX_STATE_DIR/journal"
LUNEX_LOG_DIR="${LUNEX_LOG_DIR:-/var/log/lunex}"

DRY_RUN="${DRY_RUN:-0}"
ASSUME_YES="${ASSUME_YES:-0}"

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
    C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
    C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
    C_BLUE=$'\033[34m'; C_CYAN=$'\033[36m'
else
    C_RESET=''; C_BOLD=''; C_DIM=''
    C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''; C_CYAN=''
fi

LUNEX_WARNINGS=0
# Modules run in subshells, so a shell variable cannot carry the count back to
# the parent. Append to a file and count the lines at the end.
LUNEX_WARN_FILE="${LUNEX_WARN_FILE:-}"

step()  { printf '\n%s==>%s %s%s%s\n' "$C_BLUE" "$C_RESET" "$C_BOLD" "$*" "$C_RESET"; }
info()  { printf '    %s\n' "$*"; }
ok()    { printf '    %s[ ok ]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
note()  { printf '    %s%s%s\n' "$C_DIM" "$*" "$C_RESET"; }
warn()  {
    LUNEX_WARNINGS=$((LUNEX_WARNINGS + 1))
    [[ -n "$LUNEX_WARN_FILE" ]] && printf '%s\n' "$*" >> "$LUNEX_WARN_FILE" 2>/dev/null
    printf '    %s[warn]%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2
}
err()   { printf '    %s[fail]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; }
die()   { err "$*"; printf '\n%sAborted.%s Nothing further was changed.\n' "$C_RED" "$C_RESET" >&2; exit 1; }

# Dry-run output goes to stderr on purpose: it must not land inside a
# $(command substitution) that a caller is reading a value out of.
dry()   { printf '    %s[dry ]%s %s\n' "$C_CYAN" "$C_RESET" "$*" >&2; }

# ---------------------------------------------------------------------------
# Running things
# ---------------------------------------------------------------------------

# run CMD...  -- execute, or print under --dry-run.
run() {
    if (( DRY_RUN )); then
        dry "$*"
        return 0
    fi
    "$@"
}

# run_quiet CMD... -- as run(), but swallow stdout on success and show it on
# failure. For chatty commands whose output only matters when they break.
run_quiet() {
    if (( DRY_RUN )); then
        dry "$*"
        return 0
    fi
    # Collected through an || list: a plain assignment from a failing command
    # substitution would trip set -e before we can report the output.
    local out rc=0
    out="$("$@" 2>&1)" || rc=$?
    if (( rc != 0 )); then
        printf '%s\n' "$out" >&2
    fi
    return $rc
}

require_root() {
    [[ "$(id -u)" -eq 0 ]] && return 0
    die "This needs root. Re-run it with sudo."
}

confirm() {
    local prompt="$1"
    (( ASSUME_YES )) && return 0
    (( DRY_RUN )) && { dry "would ask: $prompt"; return 0; }
    local reply
    read -r -p "    $prompt [y/N] " reply
    [[ "$reply" =~ ^[Yy]$ ]]
}

have() { command -v "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------------------
# Rollback journal
#
# Every file this kit creates or replaces is recorded here, with a copy of
# whatever was there before. 90-uninstall replays it in reverse. The format is
# one tab-separated record per line:
#
#   <action>\t<path>\t<detail>
#
#   newfile  <path>  -          we created it; uninstall deletes it
#   replaced <path>  <backup>   we overwrote it; uninstall restores <backup>
#   pkgs     <module> <list>    packages we installed; uninstall may remove
#   note     <module> <text>    something a human must undo manually
# ---------------------------------------------------------------------------

journal_init() {
    (( DRY_RUN )) && return 0
    install -d -m 0755 "$LUNEX_STATE_DIR" "$LUNEX_BACKUP_DIR" "$LUNEX_LOG_DIR"
    [[ -f "$LUNEX_JOURNAL" ]] || : > "$LUNEX_JOURNAL"
    chmod 0644 "$LUNEX_JOURNAL"
}

journal_record() {
    local action="$1" path="$2" detail="${3:--}"
    if (( DRY_RUN )); then
        dry "journal: $action $path $detail"
        return 0
    fi
    printf '%s\t%s\t%s\n' "$action" "$path" "$detail" >> "$LUNEX_JOURNAL"
}

# install_file SRC DEST [MODE]
#
# Copies SRC to DEST, backing up any existing DEST first and journalling the
# change. Skips the write when the content is already identical, which is what
# makes re-running the kit a no-op rather than a churn of pointless backups.
install_file() {
    local src="$1" dest="$2" mode="${3:-0644}"

    [[ -f "$src" ]] || die "internal: missing source file $src"

    if [[ -f "$dest" ]] && cmp -s "$src" "$dest"; then
        note "unchanged: $dest"
        return 0
    fi

    if [[ -e "$dest" ]]; then
        local backup="$LUNEX_BACKUP_DIR/${dest//\//_}.$(date +%Y%m%d%H%M%S)"
        if (( DRY_RUN )); then
            dry "back up $dest then replace it"
        else
            install -d -m 0755 "$(dirname "$backup")"
            cp -a "$dest" "$backup"
            journal_record replaced "$dest" "$backup"
        fi
        info "replacing $dest (previous version saved)"
    else
        journal_record newfile "$dest" -
        info "creating $dest"
    fi

    if (( DRY_RUN )); then
        dry "install -D -m $mode $src $dest"
    else
        install -D -m "$mode" "$src" "$dest"
    fi
}

# write_file DEST MODE <<'EOF' ... EOF
#
# Like install_file but takes content on stdin, for files generated from
# config values rather than copied verbatim.
write_file() {
    local dest="$1" mode="${2:-0644}"
    local tmp
    tmp="$(mktemp)"
    cat > "$tmp"
    install_file "$tmp" "$dest" "$mode"
    rm -f "$tmp"
}

# record_packages MODULE PKG...
record_packages() {
    local module="$1"; shift
    [[ $# -eq 0 ]] && return 0
    journal_record pkgs "$module" "$*"
}

record_note() {
    local module="$1"; shift
    journal_record note "$module" "$*"
}

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

# The human who invoked sudo, for per-user settings. Falls back to the first
# normal login account, because `sudo -i` loses SUDO_USER.
target_user() {
    if [[ -n "${SUDO_USER:-}" ]] && [[ "$SUDO_USER" != "root" ]]; then
        printf '%s\n' "$SUDO_USER"
        return 0
    fi
    if [[ -n "${LUNEX_USER:-}" ]]; then
        printf '%s\n' "$LUNEX_USER"
        return 0
    fi
    # UID 1000 is the account the Ubuntu/Zorin installer creates.
    local u
    u="$(getent passwd 1000 2>/dev/null | cut -d: -f1 || true)"
    [[ -n "$u" ]] && printf '%s\n' "$u"
    # Always succeed: callers read the output and decide. Returning non-zero
    # here would abort the caller's assignment under set -e.
    return 0
}

target_home() {
    local u="${1:-$(target_user)}"
    [[ -n "$u" ]] || return 0
    getent passwd "$u" 2>/dev/null | cut -d: -f6 || true
    return 0
}

# as_user USER CMD... -- run a command as that user with a usable session bus,
# which gsettings needs.
as_user() {
    local u="$1"; shift
    if (( DRY_RUN )); then
        dry "as $u: $*"
        return 0
    fi
    local uid
    uid="$(id -u "$u")" || return 1
    sudo -u "$u" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
        XDG_RUNTIME_DIR="/run/user/$uid" \
        "$@"
}

version_ge() {
    [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" == "$2" ]]
}
