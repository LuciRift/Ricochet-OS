# Ricochet OS

A gaming-first Linux distribution based on **Debian 13 "trixie"** with the **COSMIC** desktop (from System76's Pop!_OS), **Wayland only**, built around **NVIDIA GPUs**, with RTX 50 series (Blackwell) and newer supported out of the box.

It runs on any 64-bit PC (UEFI or BIOS, any GPU or none). It is tuned for one reference machine: **Ryzen 7 9700X, RTX 5070 Ti, Gigabyte B650 UD AX-Y1, 32 GB DDR5-6000**, Realtek RTL8125 2.5GbE, Realtek RTL8851BE Wi-Fi 6 + Bluetooth, ALC897 audio, a 1080p 169 Hz main monitor, Windows on the 2 TB NVMe and Ricochet on the 1 TB SATA SSD. Other machines work too; the tuning just matters less there.

## What's inside

| Area | What Ricochet OS does |
|---|---|
| **Desktop** | **COSMIC epoch 1.12** built from source for Debian 13 (Debian has no COSMIC packages; see `cosmic/`). cosmic-greeter is the login screen. Dark mode, Ricochet wallpaper and accent are system-wide defaults in `/usr/share/cosmic`. |
| **Wayland only** | No X server, no X sessions, no X display managers: apt is pinned so they can't be installed (`live/config/archives/no-x11.pref.*`), and the build fails if any slip in. **Xwayland** stays, started on demand inside the Wayland session, because Steam and Proton/Wine games still need it. Electron, Qt, SDL and Firefox-based apps default to native Wayland. |
| **NVIDIA driver** | The **newest** driver branch in NVIDIA's official `debian13` apt repo (620 when this was written; the build refuses anything older than 595), using the **open kernel modules** the RTX 5070 Ti needs. The branch is locked with NVIDIA's `nvidia-driver-pinning-<branch>` package, so updates stay on it. Built with DKMS; the build fails if the open `nvidia.ko` is missing. EGL-GBM and EGL-Wayland for COSMIC's compositor. |
| **Kernel** | trixie-backports kernel and firmware (Zen 5, Blackwell and rtw89 Wi-Fi need a current kernel), with `amd_pstate=active` (EPP) and `preempt=full`. Not a custom-compiled kernel: that would break Debian's Secure Boot signing for a 1–3% gain. |
| **Gaming** | Steam (with 32-bit NVIDIA and Mesa drivers), **Proton-GE** preinstalled for Steam, Proton NVAPI/DLSS enabled, GameMode (CPU to performance while playing), MangoHud + GOverlay, vkBasalt, gamescope, Wine, controller udev rules. Heroic, Lutris, ProtonUp-Qt and Flatseal from Flathub. |
| **Tuning** | First login sets every monitor to its native resolution at its **highest refresh rate** with VRR (`ricochet-display-tune`). `vm.max_map_count=2147483642` (SteamOS value), split-lock mitigation off, zram swap (25%, zstd), `none` I/O scheduler on SSDs, weekly TRIM, BBR, Wi-Fi power saving off, 5 ms PipeWire latency, a 12 GB shader cache. |
| **Default apps** | **Brave Origin** (Brave without AI, crypto, Rewards or VPN; free on Linux) as the browser, **Proton Mail** (official `.deb`) for mail links, **Proton VPN** (official apt repo), **Proton Pass** (Flathub). No Firefox, no other mail client. |
| **Installer** | The Ricochet installer (GTK4 / libadwaita): erase a disk, ext4 or btrfs (zstd), optional LUKS2 encryption, UEFI with Secure Boot or legacy BIOS. Disks with Windows on them are flagged and never pre-selected. Its "Something else" option opens Calamares for dual boot on one disk and manual partitions. With Secure Boot on, each install gets its **own** module-signing key and a random one-time enrollment password (see below). |
| **Any PC** | Nothing to set up by hand, with or without an NVIDIA GPU. AMD, Intel and virtual graphics use Mesa (OpenGL + Vulkan, 32-bit too); NVIDIA cards older than RTX 20 (not supported by NVIDIA's open modules) get the open-source nouveau driver automatically (`ricochet-gpu-fallback`, every boot, so swapping cards works). NVIDIA services and environment variables only switch on with an NVIDIA GPU, and the installer only asks for the Secure Boot key when one is present. Also built in: printing (driverless USB/network printers), firmware updates (fwupd, in COSMIC Store), phones and network shares in Files, AppImages, auto-rotate, Intel thermal management, a low-memory guard (systemd-oomd), automatic Debian security updates and daily Flatpak updates (never while a game runs). |
| **Fallback** | The boot menu's *safe graphics* entry blacklists NVIDIA and uses `nomodeset`, for when a GPU driver misbehaves. |

## Default apps on first run

- **Brave Origin**: on first launch, choose **Proceed with Origin for free on Linux** (Brave sells Origin on other systems; on Linux it is free).
- **Proton Mail / Proton VPN / Proton Pass**: sign in with your Proton account.

## Building (Windows host)

The ISO is built with Debian's `live-build` inside **WSL2 Debian**.

**1. One-time tools.** QEMU, Rufus and 7-Zip can be installed from a normal PowerShell. WSL needs an **Administrator** PowerShell and possibly a reboot:

```powershell
winget install -e --id Microsoft.WSL
```

```powershell
wsl --install -d Debian
```

```powershell
winget install -e --id SoftwareFreedomConservancy.QEMU
```

```powershell
winget install -e --id Rufus.Rufus
```

```powershell
winget install -e --id 7zip.7zip
```

**2. Build.** The first run installs `live-build` and friends inside WSL (and upgrades WSL Debian to 13 if needed), builds COSMIC from source, then builds the ISO:

```powershell
.\scripts\build.ps1
```

The ISO, its `.sha256` and the build log land in `out\`. The first build downloads about 6 GB. Building COSMIC (about 25 Rust programs) takes 1–3 hours the first time; it is cached per COSMIC release and only rebuilt when `COSMIC_EPOCH_TAG` in `branding/upstream.conf` changes (`FORCE=1 cosmic/build-cosmic.sh` forces it). The ISO itself takes another 20–60 minutes. Later builds reuse the package cache; `-Clean` wipes it.

**Updating versions.** Third-party pieces are pinned in `branding/upstream.conf`: the COSMIC release tag, Brave/Proton repository keys (SHA256), the Proton Mail `.deb` and Proton-GE (SHA512). The NVIDIA driver needs no pin: every build takes the newest branch in NVIDIA's repo.

The build runs in `~/ricochet-build` inside WSL, not on `C:`, because chroots on NTFS lose Linux permissions.

On a Debian 13 machine, run `scripts/setup-wsl.sh` once, then `scripts/build.sh`.

## Testing

**In a VM** (checks boot, the live session and the installer; the NVIDIA driver can't be tested because the GPU can't be passed through):

Fastest: KVM inside WSL2, in a window on your desktop (WSLg):

```powershell
wsl -u root -- sh scripts/test-vm.sh
```

Add `DISK=1` to attach a 64 GB install disk and `RESET=1` to start over (e.g. `wsl -u root -- env DISK=1 sh scripts/test-vm.sh`).

Without KVM, `.\scripts\test-vm.ps1` uses Windows QEMU (slow unless Windows Hypervisor Platform is on). Pick **Ricochet OS (safe graphics)** in the boot menu. After installing, boot the virtual disk with `.\scripts\test-vm.ps1 -FromDisk`. `-Bios` tests legacy boot.

**On real hardware:** write the ISO (about 7.5 GB: use a 16 GB or larger USB stick) with Rufus in **DD mode**, boot it, then go through [docs/HARDWARE-TEST.md](docs/HARDWARE-TEST.md) (driver, Secure Boot, network, audio, monitors) before installing. The quick version:

```sh
nvidia-smi                                     # GPU listed, driver 595+
cat /sys/module/nvidia_drm/parameters/modeset  # Y
modinfo -F license nvidia                      # Dual MIT/GPL (open modules)
echo $XDG_SESSION_TYPE                         # wayland
dpkg -l 'xserver-xorg*' 2>&1 | grep ^ii         # nothing: no X server
cat /sys/devices/system/cpu/amd_pstate/status  # active
gamemoded -s                                   # while a game runs: active
```

## Secure Boot

The live ISO boots with Secure Boot through Debian's signed shim and GRUB. The NVIDIA modules on the ISO are **not** trusted by your firmware, so with Secure Boot on the *live* session uses the fallback driver. Disable Secure Boot for a full-speed live session.

When you **install** with Secure Boot on, the installer creates a signing key unique to your machine, re-signs the NVIDIA modules with it, and queues the key for enrollment with a **random one-time password**, shown on the installer's last page (write it down). It is never stored on disk or in the install log. On the first reboot a blue **MOK management** screen appears and waits for you (no countdown):

1. Choose **Enroll MOK**, then **Continue**, then **Yes**.
2. Type the one-time password from the installer.
3. Choose **Reboot**.

If you skipped it, or turn Secure Boot on later, open **Ricochet Hub > Graphics & Driver**: the Secure Boot row shows whether the key is enrolled and has an **Enroll key** button, which asks you to choose a new one-time password (or run `sudo /usr/lib/ricochet/mok-enroll`). Then restart and follow the steps above. Calamares installs (**Something else**) always use the Hub button, since Calamares can't show the password.

Your PC's boot menu lists the installed system as **Ricochet OS**. On the EFI partition its files live in `EFI/debian`, because Debian's Secure Boot-signed GRUB only looks there (Mint, Pop!_OS and Zorin use `EFI/ubuntu` for the same reason). Because of that, Ricochet OS and a regular Debian install can't share one EFI partition.

**Boot loader updates.** Ricochet doesn't install Debian's `grub-efi-amd64` / `grub-pc` packages: their upgrade script would name the EFI folder after the distributor (`EFI/ricochet`), where the signed GRUB can't find its config. Instead, after every apt run `/usr/lib/ricochet/bootloader-sync` checks whether GRUB or shim was upgraded and, if so, reruns the installer's own `grub-install` (`EFI/debian` with Secure Boot, or the BIOS disk from `/etc/ricochet/bootloader`). Kernel updates refresh the boot menu through GRUB's usual `zz-update-grub` hook. Calamares installs (**Something else**) get it on UEFI; on legacy BIOS they don't, because Calamares lets you put GRUB on any disk (after a GRUB upgrade there, run `sudo grub-install /dev/<disk>`).

## Layout

```
cosmic/                        builds COSMIC from source into live/config/packages.chroot
live/auto/                     live-build config (lb config flags)
live/config/archives/          apt sources + pins (trixie-backports, NVIDIA, Brave, Proton VPN, no-X11)
live/config/package-lists/     packages in the image
live/config/hooks/normal/      build-time scripts (multiarch + Steam, NVIDIA checks, desktop, branding, cleanup)
live/config/includes.chroot/   files copied into the image (Hub, installer, COSMIC defaults, tuning, services)
branding/                      SVG art (rendered to PNG at build time)
scripts/                       build.ps1 / build.sh / setup-wsl.sh / test-vm.sh / test-vm.ps1
```

The version comes from `VERSION`.
