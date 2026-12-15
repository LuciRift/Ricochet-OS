#!/bin/sh
# Builds the Ricochet OS ISO. Runs inside WSL Debian (or any Debian 13 host).
# Usage: scripts/build.sh            (incremental: reuses the package cache)
#        CLEAN=1 scripts/build.sh    (also wipes the package cache)
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
# live-build needs root, and the image tree must be owned by root.
[ "$(id -u)" = 0 ] || exec sudo -E sh "$0" "$@"
SUDO=""
export LC_ALL=C.UTF-8

REPO="$(cd "$(dirname "$0")/.." && pwd)"
# Build on the Linux filesystem: chroots on /mnt/c (NTFS) lose permissions.
WORK="${WORK:-$HOME/ricochet-build}"
VERSION="$(cat "$REPO/VERSION")"
NVIDIA_REPO="https://developer.download.nvidia.com/compute/cuda/repos/debian13/x86_64"

for tool in lb rsync rsvg-convert curl gpg dpkg-deb grub-mkfont; do
  command -v "$tool" >/dev/null || { echo "missing $tool: run scripts/setup-wsl.sh first" >&2; exit 1; }
done

echo ">> COSMIC desktop (built from source, cached per epoch tag)"
sh "$REPO/cosmic/build-cosmic.sh"

echo ">> Syncing live-build tree to $WORK"
mkdir -p "$WORK"
# Files from C: show up as 0777 in WSL. Normalise to root:root 755/644 so the
# image never ships world-writable files; scripts get +x below.
rsync -rlpt --delete --chown=root:root --chmod=D755,F644 \
  --exclude=/cache --exclude=/chroot --exclude=/binary --exclude=/.build \
  --exclude=/build.log --exclude='*.iso' \
  "$REPO/live/" "$WORK/"
chmod +x "$WORK"/auto/* "$WORK"/config/hooks/normal/*.hook.* \
  "$WORK"/config/includes.chroot/usr/lib/ricochet/* \
  "$WORK"/config/includes.chroot/usr/lib/live/config/* \
  "$WORK"/config/includes.chroot/usr/lib/ricochet/installer/ricochet-install-backend \
  "$WORK"/config/includes.chroot/usr/bin/* \
  "$WORK"/config/includes.chroot/usr/lib/systemd/user-environment-generators/*

echo ">> Version $VERSION"
grep -rl '@VERSION@' "$WORK/config" | xargs -r sed -i "s/@VERSION@/$VERSION/g"

echo ">> Rendering branding"
INC="$WORK/config/includes.chroot"
CAL="$INC/etc/calamares/branding/ricochet"
mkdir -p "$INC/usr/share/backgrounds/ricochet" "$INC/usr/share/icons/hicolor/256x256/apps" \
  "$INC/usr/share/icons/hicolor/scalable/apps" "$INC/usr/share/pixmaps"
rsvg-convert -w 256 -h 256 "$REPO/branding/logo.svg"    -o "$CAL/logo.png"
rsvg-convert -w 800 -h 440 "$REPO/branding/slide1.svg"  -o "$CAL/welcome.png"
for n in 1 2 3; do
  rsvg-convert -w 1600 -h 880 "$REPO/branding/slide$n.svg" -o "$CAL/slide$n.png"
done
# Same slides for the Ricochet installer (Calamares is removed from installs).
mkdir -p "$INC/usr/share/ricochet/installer"
cp "$CAL"/slide[123].png "$INC/usr/share/ricochet/installer/"
# Wallpapers: branding/wallpapers/*.svg -> /usr/share/backgrounds/ricochet/<name>.png.
# "ricochet" is the default and also becomes wallpaper.png (lock screen, GDM).
BG="$INC/usr/share/backgrounds/ricochet"
HUB="$INC/usr/share/ricochet/hub"
mkdir -p "$HUB"
for svg in "$REPO"/branding/wallpapers/*.svg; do
  n="$(basename "$svg" .svg)"
  rsvg-convert -w 3840 -h 2160 "$svg" -o "$BG/$n.png"
  rsvg-convert -w 640 -h 360 "$svg" -o "$HUB/wp-$n.png"
done
cp "$BG/ricochet.png" "$BG/wallpaper.png"
cp "$CAL/logo.png" "$INC/usr/share/icons/hicolor/256x256/apps/ricochet.png"
cp "$CAL/logo.png" "$INC/usr/share/pixmaps/ricochet.png"
cp "$REPO/branding/logo.svg" "$INC/usr/share/icons/hicolor/scalable/apps/ricochet.svg"

# Artwork that replaces Debian's logos, icons and desktop-base theme
# (hooks/normal/0310-debrand.hook.chroot puts it in place).
RB="$INC/usr/share/ricochet/branding"
mkdir -p "$RB"
cp "$REPO/branding/logo.svg" "$RB/logo.svg"
cp "$REPO/branding/plymouth-logo.svg" "$RB/logo-text.svg"
cp "$REPO/branding/wallpapers/ricochet.svg" "$RB/wallpaper.svg"
cp "$INC/usr/share/backgrounds/ricochet/wallpaper.png" "$RB/wallpaper.png"
rsvg-convert -w 1920 -h 1080 "$REPO/branding/grub-background.svg" -o "$RB/grub.png"
for s in 16 22 24 32 48 64 128 256; do
  rsvg-convert -w $s -h $s "$REPO/branding/logo.svg" -o "$RB/logo-$s.png"
done
for s in 64 128 256; do   # logo with wordmark, $s px tall
  rsvg-convert -h $s "$REPO/branding/plymouth-logo.svg" -o "$RB/logo-text-$s.png"
done

# Boot splash logo (Plymouth theme in includes.chroot/usr/share/plymouth/themes/ricochet).
rsvg-convert -w 520 -h 300 "$REPO/branding/plymouth-logo.svg" \
  -o "$INC/usr/share/plymouth/themes/ricochet/watermark.png"

# GRUB boot menu theme: background, menu highlight, command-line box, fonts.
# The ISO (hooks/normal/0500-boot-menu.hook.binary) and installed systems
# (hooks/normal/0300-branding.hook.chroot) both use this copy.
GT="$INC/usr/share/grub/themes/ricochet"
rm -rf "$GT"; mkdir -p "$GT"
cp "$REPO/branding/grub/theme.txt" "$GT/theme.txt"
rsvg-convert -w 1920 -h 1080 "$REPO/branding/grub-background.svg" -o "$GT/background.png"
svgpix() { # name width height svg-body
  printf '<svg xmlns="http://www.w3.org/2000/svg" width="%s" height="%s">%s</svg>' "$2" "$3" "$4" > "$tmpdir_svg/$1.svg"
  rsvg-convert "$tmpdir_svg/$1.svg" -o "$GT/$1.png"
}
tmpdir_svg="$(mktemp -d)"
# Selected entry: blue bar on the left, soft tinted body, rounded right end.
svgpix select_w 6 52 '<rect x="0" y="0" width="4" height="52" rx="2" fill="#00318A"/><rect x="4" y="0" width="2" height="52" fill="#00318A" fill-opacity="0.55"/>'
svgpix select_c 4 52 '<rect width="4" height="52" fill="#00318A" fill-opacity="0.55"/>'
svgpix select_e 10 52 '<rect x="-10" y="0" width="20" height="52" rx="8" fill="#00318A" fill-opacity="0.55"/>'
# Command line / edit box: dark panel with a subtle border.
for p in n s e w ne nw se sw; do svgpix "terminal_box_$p" 4 4 '<rect width="4" height="4" fill="#1c2440"/>'; done
svgpix terminal_box_c 4 4 '<rect width="4" height="4" fill="#0a0d14"/>'
rm -rf "$tmpdir_svg"
DJ=/usr/share/fonts/truetype/dejavu
for s in 16 22; do
  grub-mkfont -s $s -o "$GT/dejavu_sans_$s.pf2" "$DJ/DejaVuSans.ttf"
  grub-mkfont -s $s -o "$GT/dejavu_sans_bold_$s.pf2" "$DJ/DejaVuSans-Bold.ttf"
done
grub-mkfont -s 16 -o "$GT/dejavu_sans_mono_16.pf2" "$DJ/DejaVuSansMono.ttf"

echo ">> Fetching NVIDIA repository signing key"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# NVIDIA's CDN sometimes drops TLS handshakes, so each download retries with
# backoff. The keyring .deb is located (and its SHA256 checked) through the
# repo's Packages index rather than the HTML directory listing.
fetch() { # url dest
  i=0
  while [ $i -lt 8 ]; do
    curl -fsSL --connect-timeout 20 "$1" -o "$2" && return 0
    i=$((i + 1)); echo "   retry $i/8: $1" >&2; sleep $((i * 5))
  done
  echo "ERROR: could not download $1" >&2
  return 1
}
fetch "$NVIDIA_REPO/Packages.gz" "$tmp/Packages.gz" || exit 1
gunzip -c "$tmp/Packages.gz" | awk '
  /^Package: cuda-keyring$/ {p=1; next}
  /^Package:/ {p=0}
  p && /^Filename:/ {f=$2}
  p && /^SHA256:/ {print f, $2}' | sort -V | tail -n1 > "$tmp/keyring.txt"
read -r keyring_deb keyring_sha < "$tmp/keyring.txt" || true
[ -n "$keyring_deb" ] || { echo "ERROR: cuda-keyring not listed in $NVIDIA_REPO/Packages.gz" >&2; exit 1; }
fetch "$NVIDIA_REPO/${keyring_deb#./}" "$tmp/keyring.deb" || exit 1
echo "$keyring_sha  $tmp/keyring.deb" | sha256sum -c - >/dev/null ||
  { echo "ERROR: $keyring_deb checksum mismatch" >&2; exit 1; }
dpkg-deb -x "$tmp/keyring.deb" "$tmp/x"
gpgfile="$(find "$tmp/x" -name '*.gpg' | head -n1)"
gpg --batch --no-default-keyring --keyring "$gpgfile" --export --armor > "$WORK/config/archives/nvidia-cuda.key.chroot"
grep -q 'BEGIN PGP PUBLIC KEY' "$WORK/config/archives/nvidia-cuda.key.chroot"
cp "$WORK/config/archives/nvidia-cuda.key.chroot" "$WORK/config/archives/nvidia-cuda.key.binary"

# Newest driver branch in NVIDIA's repo. Its nvidia-driver-pinning-<branch>
# package keeps installed systems on that branch (NVIDIA's 590+ branch lock),
# so an update never jumps to a branch Ricochet wasn't built and tested with.
newest="$(gunzip -c "$tmp/Packages.gz" | awk '/^Package: /{p=$2} p=="nvidia-open" && /^Version: /{print $2}' | sort -V | tail -n1)"
[ -n "$newest" ] || { echo "ERROR: nvidia-open not found in $NVIDIA_REPO" >&2; exit 1; }
branch="${newest%%.*}"
echo ">> NVIDIA driver: newest is $newest (branch $branch)"
[ "$branch" -ge 595 ] || { echo "ERROR: NVIDIA's newest driver ($newest) is older than 595" >&2; exit 1; }
if gunzip -c "$tmp/Packages.gz" | grep -qx "Package: nvidia-driver-pinning-$branch"; then
  echo "nvidia-driver-pinning-$branch" > "$WORK/config/package-lists/nvidia-pinning.list.chroot"
else
  echo "WARNING: no nvidia-driver-pinning-$branch package; driver branch not locked" >&2
fi

. "$REPO/branding/upstream.conf"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/ricochet"
mkdir -p "$CACHE"
fetch_pinned() { # url sha256 dest (cached)
  [ -s "$3" ] && echo "$2  $3" | sha256sum -c - >/dev/null 2>&1 && return 0
  fetch "$1" "$3" || return 1
  echo "$2  $3" | sha256sum -c - >/dev/null || { echo "ERROR: checksum mismatch for $1" >&2; rm -f "$3"; return 1; }
}

echo ">> Adding adw-gtk3 (dark libadwaita look for GTK3 apps)"
fetch_pinned "$ADW_GTK3_URL" "$ADW_GTK3_SHA256" "$CACHE/$(basename "$ADW_GTK3_URL")" || exit 1
mkdir -p "$INC/usr/share/themes" "$INC/usr/share/icons"
rm -rf "$INC/usr/share/themes/adw-gtk3" "$INC/usr/share/themes/adw-gtk3-dark"
tar -xJf "$CACHE/$(basename "$ADW_GTK3_URL")" -C "$INC/usr/share/themes"
[ -d "$INC/usr/share/themes/adw-gtk3-dark" ] || { echo "ERROR: adw-gtk3-dark not in $ADW_GTK3_URL" >&2; exit 1; }

echo ">> Fetching Brave repository signing key"
fetch_pinned "$BRAVE_KEY_URL" "$BRAVE_KEY_SHA256" "$CACHE/brave-browser-archive-keyring.gpg" || exit 1
gpg --batch --no-default-keyring --keyring "$CACHE/brave-browser-archive-keyring.gpg" --export --armor \
  > "$WORK/config/archives/brave.key.chroot"
grep -q 'BEGIN PGP PUBLIC KEY' "$WORK/config/archives/brave.key.chroot"
cp "$WORK/config/archives/brave.key.chroot" "$WORK/config/archives/brave.key.binary"

echo ">> Fetching Proton VPN repository signing key"
fetch_pinned "$PROTONVPN_KEY_URL" "$PROTONVPN_KEY_SHA256" "$CACHE/protonvpn-public_key.asc" || exit 1
gpg --batch --no-default-keyring --keyring "$tmp/protonvpn.kbx" --import "$CACHE/protonvpn-public_key.asc" 2>/dev/null
gpg --batch --no-default-keyring --keyring "$tmp/protonvpn.kbx" --export --armor \
  > "$WORK/config/archives/protonvpn.key.chroot"
grep -q 'BEGIN PGP PUBLIC KEY' "$WORK/config/archives/protonvpn.key.chroot"
cp "$WORK/config/archives/protonvpn.key.chroot" "$WORK/config/archives/protonvpn.key.binary"

fetch_pinned512() { # url sha512 dest (cached)
  [ -s "$3" ] && echo "$2  $3" | sha512sum -c - >/dev/null 2>&1 && return 0
  fetch "$1" "$3" || return 1
  echo "$2  $3" | sha512sum -c - >/dev/null || { echo "ERROR: checksum mismatch for $1" >&2; rm -f "$3"; return 1; }
}

echo ">> Adding Proton Mail desktop (.deb)"
PM="$CACHE/protonmail-$(basename "$(dirname "$PROTONMAIL_DEB_URL")").deb"
fetch_pinned512 "$PROTONMAIL_DEB_URL" "$PROTONMAIL_DEB_SHA512" "$PM" || exit 1
mkdir -p "$WORK/config/packages.chroot"
cp "$PM" "$WORK/config/packages.chroot/"
# live-build only makes config/packages.chroot available; the package list
# is what installs it, so name it by the .deb's own Package field.
dpkg-deb -f "$PM" Package > "$WORK/config/package-lists/proton-mail.list.chroot"

echo ">> Adding Proton-GE for Steam"
GE="$CACHE/$(basename "$PROTON_GE_URL")"
fetch_pinned512 "$PROTON_GE_URL" "$PROTON_GE_SHA512" "$GE" || exit 1
CT="$INC/usr/share/steam/compatibilitytools.d"
rm -rf "$CT"; mkdir -p "$CT"
tar -xzf "$GE" -C "$CT"
ls "$CT"/*/compatibilitytool.vdf >/dev/null || { echo "ERROR: $PROTON_GE_URL is not a Proton build" >&2; exit 1; }

chown -R root:root "$INC/usr/share/themes" "$INC/usr/share/icons"
find "$INC/usr/share/themes" "$INC/usr/share/icons" -type d -exec chmod 755 {} +
find "$INC/usr/share/themes" "$INC/usr/share/icons" -type f -exec chmod 644 {} +

echo ">> Building (this takes 20-60 minutes the first time)"
cd "$WORK"
if [ "${CLEAN:-0}" = 1 ]; then $SUDO lb clean --purge; else $SUDO lb clean; fi
# Never pick up an ISO left over from an earlier build.
rm -f "$WORK"/*.iso "$WORK"/*.hybrid.iso
lb config
$SUDO lb build

# lb build can exit 0 even when a hook failed, so check its log as well.
if grep -qE '^E: .*(failed|exit non-zero)' "$WORK/build.log"; then
  grep -E '^E: |^ERROR' "$WORK/build.log" >&2
  echo "build failed; see $WORK/build.log" >&2; exit 1
fi
iso="$(ls -t "$WORK"/*.iso 2>/dev/null | head -n1)"
[ -n "$iso" ] || { echo "build finished without an ISO; see $WORK/build.log" >&2; exit 1; }
mkdir -p "$REPO/out"
stamp="$(date +%Y%m%d-%H%M)"
out="$REPO/out/ricochet-os-$VERSION-$stamp-amd64.iso"
# WSL's /mnt/c bridge sometimes fails a large `cp` with "Cannot allocate
# memory"; dd in 16 MiB blocks is reliable. Retry once, then verify the copy.
copy_iso() { dd if="$iso" of="$out" bs=16M status=none; }
copy_iso || { echo ">> ISO copy failed, retrying"; rm -f "$out"; sleep 5; copy_iso; }
sum="$(sha256sum "$iso" | cut -d' ' -f1)"
[ "$(sha256sum "$out" | cut -d' ' -f1)" = "$sum" ] ||
  { echo "ERROR: copied ISO does not match the build (checksum)" >&2; exit 1; }
echo "$sum  $(basename "$out")" > "$out.sha256"
cp "$WORK/build.log" "$REPO/out/build-$stamp.log"
echo ">> Done: out/ricochet-os-$VERSION-$stamp-amd64.iso"
grep -E 'nvidia open modules OK|desktop OK|wayland-only OK|default apps OK|WARNING' "$WORK/build.log" || true
