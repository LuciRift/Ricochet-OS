#!/bin/sh
# Builds the COSMIC desktop (pop-os/cosmic-epoch) from source as Debian 13
# packages. Debian has no COSMIC packages, so Ricochet OS builds its own.
#
# Runs inside WSL Debian (or any Debian 13 host), as root. Builds happen in a
# clean trixie chroot so the packages link against trixie's libraries and
# nothing from the build host leaks in.
#
#   cosmic/build-cosmic.sh          build when the epoch tag changed
#   FORCE=1 cosmic/build-cosmic.sh  rebuild everything
#
# Output: the .debs go to live/config/packages.chroot/, where live-build turns
# them into a local repository for the image build. A stamp file records the
# epoch tag they came from.
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
[ "$(id -u)" = 0 ] || exec sudo -E sh "$0" "$@"
export LC_ALL=C.UTF-8

REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/branding/upstream.conf"
TAG="${COSMIC_EPOCH_TAG:?COSMIC_EPOCH_TAG missing in branding/upstream.conf}"
CHROOT="${COSMIC_CHROOT:-$HOME/ricochet-cosmic-chroot}"
OUT="$REPO/live/config/packages.chroot"
STAMP="$OUT/.cosmic-epoch"
# The stamp is the release tag plus the build recipe, so changing either one
# reruns the build (finished components are cached inside the chroot).
WANT="$TAG $(cat "$REPO/cosmic/build-in-chroot.sh" "$0" | sha256sum | cut -c1-16)"

if [ "${FORCE:-0}" != 1 ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$WANT" ] &&
   ls "$OUT"/cosmic-session_*.deb >/dev/null 2>&1; then
  echo ">> COSMIC $TAG already built (FORCE=1 to rebuild)"
  exit 0
fi

for tool in debootstrap chroot; do
  command -v "$tool" >/dev/null || { echo "missing $tool: run scripts/setup-wsl.sh first" >&2; exit 1; }
done

if [ ! -x "$CHROOT/usr/bin/apt-get" ]; then
  echo ">> Creating trixie build chroot at $CHROOT"
  debootstrap --variant=buildd trixie "$CHROOT" http://deb.debian.org/debian
fi

cleanup() {
  for m in dev/pts dev proc sys; do
    mountpoint -q "$CHROOT/$m" && umount -l "$CHROOT/$m" || true
  done
}
trap cleanup EXIT INT TERM
mount --bind /dev "$CHROOT/dev"
mount --bind /dev/pts "$CHROOT/dev/pts"
mount -t proc proc "$CHROOT/proc"
mount -t sysfs sys "$CHROOT/sys"
cp /etc/resolv.conf "$CHROOT/etc/resolv.conf"

cat > "$CHROOT/etc/apt/sources.list" <<'EOF'
deb http://deb.debian.org/debian trixie main contrib non-free non-free-firmware
deb http://deb.debian.org/debian trixie-updates main contrib non-free non-free-firmware
deb http://deb.debian.org/debian-security trixie-security main contrib non-free non-free-firmware
EOF

cp "$REPO/cosmic/build-in-chroot.sh" "$CHROOT/build-in-chroot.sh"
chroot "$CHROOT" env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C.UTF-8 \
  COSMIC_EPOCH_TAG="$TAG" POP_FONTS_COMMIT="${POP_FONTS_COMMIT:-}" \
  sh /build-in-chroot.sh

echo ">> Collecting packages into live/config/packages.chroot"
mkdir -p "$OUT"
rm -f "$OUT"/*.deb
# Not in the image: debug symbols (-dbgsym), the Ubuntu live-CD variant of
# the first-run wizard (needs casper), and Pop's GNOME Shell bits.
find "$CHROOT/build/debs" -maxdepth 1 -name '*.deb' ! -name '*-dbgsym_*' ! -name '*-casper_*' \
  ! -name 'gnome-shell-extension-*' ! -name 'pop-gnome-shell-theme_*' -exec cp {} "$OUT/" \;
ls "$OUT"/cosmic-session_*.deb "$OUT"/cosmic-comp_*.deb "$OUT"/cosmic-greeter_*.deb >/dev/null ||
  { echo "ERROR: core COSMIC packages are missing from the build" >&2; exit 1; }
echo "$WANT" > "$STAMP"
echo ">> COSMIC $TAG: $(ls "$OUT"/*.deb | wc -l) packages"
