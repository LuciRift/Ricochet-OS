#!/bin/sh
# Runs inside the trixie build chroot (started by cosmic/build-cosmic.sh).
# Builds every cosmic-epoch component that carries Debian packaging, plus the
# Pop!_OS packages COSMIC's packaging depends on and Debian doesn't have:
# pop-fonts, pop-icon-theme, pop-sound-theme (gtk-theme), adw-gtk3,
# appstream-data-pop and cosmic-theme-bundles.
set -e
export DEBIAN_FRONTEND=noninteractive
TAG="$COSMIC_EPOCH_TAG"
SRC=/build/src
DEBS=/build/debs

apt-get update
apt-get install -y --no-install-recommends \
  git-lfs \
  build-essential devscripts equivs debhelper git ca-certificates curl \
  pkg-config clang lld perl

# Debian 13's rustc is older than COSMIC needs. Each component pins its own
# toolchain in rust-toolchain.toml; rustup installs whichever is asked for.
if [ ! -x /root/.cargo/bin/rustup ]; then
  curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable
fi
export PATH="/root/.cargo/bin:$PATH"
rustup update stable
# COSMIC's justfiles use module syntax (cargo::build-debug) that Debian 13's
# just is too old to parse, so use the current just from crates.io.
command -v just >/dev/null 2>&1 && [ "$(command -v just)" = /root/.cargo/bin/just ] ||
  cargo install --locked just

mkdir -p "$SRC" "$DEBS"
# Components already built for this tag are kept (a failed run can resume);
# a new tag starts from scratch.
if [ "$(cat "$DEBS/.tag" 2>/dev/null)" != "$TAG" ]; then
  rm -f "$DEBS"/*.deb "$DEBS"/.built-*
  echo "$TAG" > "$DEBS/.tag"
fi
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

# Pop!_OS repositories COSMIC depends on (default branch; the build log
# records each commit).
POP_EXTRA="icon-theme gtk-theme adw-gtk3 appstream-data cosmic-theme-bundles"
mkdir -p pop
for r in $POP_EXTRA; do
  if [ -d "pop/$r/.git" ]; then
    git -C "pop/$r" pull --ff-only
  else
    git clone --depth 1 "https://github.com/pop-os/$r.git" "pop/$r"
  fi
  echo ">> pop-os/$r at $(git -C "pop/$r" rev-parse --short HEAD)"
done

# Install a package's build dependencies, minus cargo, rustc and just
# (rustup and cargo provide them; Debian's are too old and would only
# conflict). The Build-Depends field is rewritten as one clean line.
build_deps() { # dir
  ctl="$(mktemp -d)"
  mkdir -p "$ctl/debian"
  perl -0777 -pe '
    s{^(Build-Depends(?:-Arch|-Indep)?):(.*?)(?=^\S|^$|\z)}{
      my ($f, $v) = ($1, $2);
      my @d = grep { length && !/^(cargo|rustc|just|rust-[\w.+-]+)(\s|\(|\[|$)/ }
              map { s/^\s+|\s+$//gr } split /,/, $v;
      "$f: " . join(", ", @d) . "\n"
    }gmse' "$1/debian/control" > "$ctl/debian/control"
  if ! (cd "$ctl" && mk-build-deps -i -r -t 'apt-get -y --no-install-recommends' debian/control); then
    echo "ERROR: build dependencies of $(basename "$1") could not be installed" >&2
    sed -n '/^Build-Depends/,/^$/p' "$ctl/debian/control" >&2
    rm -rf "$ctl"
    return 1
  fi
  rm -rf "$ctl"
}

failed=""
build_one() { # dir
  d="$1"; name="$(basename "$d")"
  [ -f "$d/debian/control" ] || { echo ">> skip $name (no Debian packaging)"; return 0; }
  rev="$(git -C "$d" rev-parse --short HEAD 2>/dev/null || echo none)"
  # Repos that keep images in Git LFS (cosmic-wallpapers) check out as
  # 130-byte pointer files; fetch the real files before packaging.
  if grep -qs 'filter=lfs' "$d/.gitattributes"; then
    git -C "$d" lfs install --local >/dev/null
    git -C "$d" lfs pull || { echo "ERROR: $name: git lfs pull failed" >&2; failed="$failed $name"; return 0; }
    rev="$rev-lfs"
  fi
  if [ -f "$DEBS/.built-$name-$rev" ]; then echo ">> $name already built ($rev)"; return 0; fi
  echo ">> Building $name ($rev)"
  if ! build_deps "$d"; then failed="$failed $name"; return 0; fi
  (
    cd "$d"
    # The packaging only vendors crates outside a chroot ("ischroot ||
    # just vendor"), so vendor them here, then build offline from vendor/.
    # (`just --show` also finds recipes that live in an imported module,
    # such as "vendor: cargo::vendor".)
    # Some components use a Makefile ("make vendor") instead of a justfile.
    if [ -f justfile ] && just --show vendor >/dev/null 2>&1; then
      just vendor
    elif [ -f Makefile ] && grep -q '^vendor:' Makefile; then
      make vendor
    fi
    if grep -qs 'vendor-extract\|vendor\.tar' justfile Makefile debian/rules ./*.just &&
       [ ! -f vendor.tar ]; then
      echo "ERROR: $name: vendoring did not produce vendor.tar" >&2
      exit 1
    fi
    CLEAN=0 VENDOR=1 dpkg-buildpackage -b -us -uc -d
  ) || { failed="$failed $name"; return 0; }
  mv "$SRC"/cosmic-epoch/*.deb "$SRC"/pop/*.deb "$SRC"/*.deb "$DEBS"/ 2>/dev/null || true
  touch "$DEBS/.built-$name-$rev"
  # Run the result through the same build next time without stale artifacts.
  rm -f "$SRC"/cosmic-epoch/*.buildinfo "$SRC"/cosmic-epoch/*.changes "$SRC"/cosmic-epoch/*.ddeb \
        "$SRC"/pop/*.buildinfo "$SRC"/pop/*.changes "$SRC"/pop/*.ddeb
}

for d in "$SRC"/cosmic-epoch/*/; do
  build_one "${d%/}"
done
build_one "$SRC/fonts"
for r in $POP_EXTRA; do
  build_one "$SRC/pop/$r"
done

ls "$DEBS"
if [ -n "$failed" ]; then
  echo "ERROR: these COSMIC components failed to build:$failed" >&2
  exit 1
fi
