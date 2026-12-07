#!/bin/bash
# lib/nvidia.sh -- driver branch and kernel-module package resolution.
#
# Shared by modules 20-nvidia and 30-kernel, and by bin/lunex-verify. Package
# names are resolved by probing the archive, never hardcoded, because the
# branch numbers move and the open/proprietary split is encoded in the name.

[[ -n "${LUNEX_NVIDIA_SOURCED:-}" ]] && return 0
LUNEX_NVIDIA_SOURCED=1

# Every nvidia-driver-<N>-open branch with a real (non-transitional)
# installation candidate, highest first.
nvidia_open_branches() {
    apt-cache search --names-only '^nvidia-driver-[0-9]+-open$' 2>/dev/null \
        | awk '{print $1}' \
        | while IFS= read -r pkg; do
              pkg_exists "$pkg" || continue
              pkg_is_transitional "$pkg" && continue
              printf '%s\n' "$pkg" | grep -oE '[0-9]+'
          done \
        | sort -rn
}

# The branch this run should use: the configured one, or the newest open
# branch that is new enough for a Blackwell card.
nvidia_pick_branch() {
    if [[ "${LUNEX_NVIDIA_BRANCH:-auto}" != "auto" ]]; then
        printf '%s\n' "$LUNEX_NVIDIA_BRANCH"
        return 0
    fi
    local b
    while IFS= read -r b; do
        [[ -z "$b" ]] && continue
        if (( b >= ${LUNEX_NVIDIA_MIN_BRANCH:-570} )); then
            printf '%s\n' "$b"
            return 0
        fi
    done < <(nvidia_open_branches)
    return 1
}

# The branch currently installed, if any.
nvidia_installed_branch() {
    # grep exits non-zero when nothing matches, and under pipefail that would
    # abort the caller's assignment, so the whole pipeline is made to succeed.
    dpkg-query -W -f='${binary:Package} ${db:Status-Status}\n' 'nvidia-driver-*' 2>/dev/null \
        | awk '$2=="installed"{print $1}' \
        | grep -oE 'nvidia-driver-[0-9]+' \
        | grep -oE '[0-9]+$' | sort -rn | head -1 || true
    return 0
}

# Exact-ABI signed module package for a given kernel release.
nvidia_signed_abi_pkg() {
    printf 'linux-modules-nvidia-%s-open-%s\n' "$1" "$2"
}

# ABI-tracking metapackage candidates for a kernel flavour, most likely first.
#
# Installing one of these is what keeps the signed modules in step across a
# kernel ABI bump. Without it, a routine kernel update leaves the module
# behind and the driver silently stops working.
nvidia_signed_meta_pkgs() {
    local branch="$1" flavour="$2"
    local base="linux-modules-nvidia-${branch}-open"
    case "$flavour" in
        oem)
            printf '%s-oem-24.04\n' "$base"
            ;;
        generic)
            printf '%s-generic-hwe-24.04\n' "$base"
            printf '%s-generic\n' "$base"
            ;;
        lowlatency)
            printf '%s-lowlatency-hwe-24.04\n' "$base"
            printf '%s-lowlatency\n' "$base"
            ;;
        *)
            printf '%s-%s\n' "$base" "$flavour"
            ;;
    esac
}

# First existing signed-module package for (branch, kernel release, flavour),
# preferring the exact ABI then the tracking metapackage. Prints nothing and
# returns 1 when none exists.
nvidia_find_signed_pkgs() {
    local branch="$1" release="$2" flavour="$3"
    local found=0 pkg meta

    pkg="$(nvidia_signed_abi_pkg "$branch" "$release")"
    if pkg_exists "$pkg"; then
        printf '%s\n' "$pkg"
        found=1
    fi
    while IFS= read -r meta; do
        [[ -z "$meta" ]] && continue
        if pkg_exists "$meta"; then
            printf '%s\n' "$meta"
            found=1
            break
        fi
    done < <(nvidia_signed_meta_pkgs "$branch" "$flavour")

    (( found )) || return 1
    return 0
}

# The versioned kernel a metapackage resolves to, e.g.
#   linux-image-generic-hwe-24.04 -> 7.0.0-42-generic
# ABI numbers change with every kernel update, so this is always resolved at
# run time rather than written down.
kernel_abi_for_meta() {
    apt-cache depends -- "$1" 2>/dev/null \
        | awk '/Depends: linux-image-[0-9]/{sub(/^.*linux-image-/, "", $0); print $0; exit}'
}
