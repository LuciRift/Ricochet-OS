#!/bin/sh
# Runs inside the trixie build chroot (started by cosmic/build-cosmic.sh).
# Builds every cosmic-epoch component that carries Debian packaging, plus
# pop-fonts (a cosmic-session dependency Debian doesn't have).
set -e
export DEBIAN_FRONTEND=noninteractive
TAG="$COSMIC_EPOCH_TAG"
SRC=/build/src
DEBS=/build/debs

apt-get update
apt-get install -y --no-install-recommends \
  build-essential devscripts equivs debhelper git ca-certificates curl just \
  pkg-config clang lld

# Debian 13's rustc is older than COSMIC needs. Each component pins its own
# toolchain in rust-toolchain.toml; rustup installs whichever is asked for.
if [ ! -x /root/.cargo/bin/rustup ]; then
  curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable
fi
export PATH="/root/.cargo/bin:$PATH"
rustup update stable

mkdir -p "$SRC" "$DEBS"
rm -f "$DEBS"/*.deb
cd "$SRC"
if [ -d cosmic-epoch/.git ]; then
  git -C cosmic-epoch fetch --depth 1 origin "refs/tags/$TAG:refs/tags/$TAG"
  git -C cosmic-epoch checkout -f "$TAG"
else
  git clone --depth 1 --branch "$TAG" https://github.com/pop-os/cosmic-epoch.git
fi
git -C cosmic-epoch submodule sync
git -C cosmic-epoch submodule update --init --depth 1 --jobs 8

if [ ! -d fonts/.git ]; then
  git clone https://github.com/pop-os/fonts.git
fi
[ -n "$POP_FONTS_COMMIT" ] && git -C fonts checkout -f "$POP_FONTS_COMMIT"

# Install a package's build dependencies, minus cargo/rustc (rustup provides
# them; Debian's are too old and would only conflict).
build_deps() { # dir
  ctl="$(mktemp -d)"
  mkdir -p "$ctl/debian"
  sed -E '/^Build-Depends/,/^[A-Z][^:]*:/ { s/(^|[ ,])(cargo|rustc|rust-[a-z0-9-]*)( *\([^)]*\))?[ ]*,?/\1/g }' \
    "$1/debian/control" > "$ctl/debian/control"
  (cd "$ctl" && mk-build-deps -i -r -t 'apt-get -y --no-install-recommends' debian/control)
  rm -rf "$ctl"
}

failed=""
build_one() { # dir
  d="$1"; name="$(basename "$d")"
  [ -f "$d/debian/control" ] || { echo ">> skip $name (no Debian packaging)"; return 0; }
  echo ">> Building $name"
  if ! build_deps "$d"; then failed="$failed $name"; return 0; fi
  (
    cd "$d"
    # The packaging only vendors crates outside a chroot ("ischroot ||
    # just vendor"), so vendor them here, then build offline from vendor/.
    if [ -f justfile ] && just --summary 2>/dev/null | tr ' ' '\n' | grep -qx vendor; then
      just vendor
    fi
    CLEAN=0 VENDOR=1 dpkg-buildpackage -b -us -uc -d
  ) || { failed="$failed $name"; return 0; }
  mv "$SRC"/cosmic-epoch/*.deb "$SRC"/*.deb "$DEBS"/ 2>/dev/null || true
  # Run the result through the same build next time without stale artifacts.
  rm -f "$SRC"/cosmic-epoch/*.buildinfo "$SRC"/cosmic-epoch/*.changes "$SRC"/cosmic-epoch/*.ddeb
}

for d in "$SRC"/cosmic-epoch/*/; do
  build_one "${d%/}"
done
build_one "$SRC/fonts"

ls "$DEBS"
if [ -n "$failed" ]; then
  echo "ERROR: these COSMIC components failed to build:$failed" >&2
  exit 1
fi
