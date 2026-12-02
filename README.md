# Ricochet OS

A gaming-first Linux distribution based on **Debian 13 "trixie"** with the **GNOME** desktop, built around **NVIDIA GPUs**, with RTX 50 series (Blackwell) and newer supported out of the box.

## What's inside

| Area | What Ricochet OS does |
|---|---|
| **NVIDIA driver** | Newest driver branch (580+) from NVIDIA's official `debian13` apt repo, using the **open kernel modules** (required for RTX 50, recommended for RTX 20 and newer). Built with DKMS against the kernel at ISO build time; the build fails if the open `nvidia.ko` is missing. Only NVIDIA packages are pinned to NVIDIA's repo. |
| **Kernel** | trixie-backports kernel and firmware, so new GPUs and CPUs work. |
| **Wayland on NVIDIA** | `nvidia-drm.modeset=1 fbdev=1`, early KMS in the initramfs, preserved VRAM across suspend, and in-kernel suspend/resume handling (driver 620+, `NVreg_UseKernelSuspendNotifiers=1`). GDM's "no Wayland on NVIDIA" rule is turned off. |
| **Gaming** | Steam (with 32-bit NVIDIA and Mesa drivers), Proton NVAPI/DLSS enabled, GameMode, MangoHud (Right Shift + F12), gamescope and Wine. Heroic, Lutris, ProtonUp-Qt and Flatseal install from Flathub on first boot. |
| **Tuning** | `vm.max_map_count=2147483642` (SteamOS value), split-lock mitigation off, zram swap (zstd), BBR, high file descriptor limits for esync, a 12 GB shader cache, flat mouse acceleration, and VRR and fractional scaling enabled in GNOME. |
| **Installer** | The Ricochet installer (GTK4 / libadwaita): erase a disk, ext4 or btrfs (zstd), optional LUKS2 encryption, UEFI with Secure Boot or legacy BIOS. Its "Something else" option opens Calamares for dual boot and manual partitions. With Secure Boot on, each install gets its **own** module-signing key (see below). |
| **Look** | Dark mode only, GNOME's standard dark gray, Ricochet blue (#00318A) as the accent, pill-shaped buttons and rounded menus. |
| **Fallback** | The boot menu's *failsafe* entry blacklists NVIDIA and uses `nomodeset`, for VMs, AMD and Intel machines, and older GPUs. NVIDIA-only environment variables are only set when the NVIDIA driver is loaded. |

## Desktop layouts

Ricochet OS has two desktop layouts, and you can switch between them any time:

| Layout | Looks like |
|---|---|
| **Ricochet GNOME** (default) | Standard GNOME 48 with the Activities overview. |
| **Ricochet Windows** | A Windows-like desktop: one bottom taskbar with a start menu on the left, app icons, tray and clock on the right, minimize and maximize buttons. Same dark gray theme as Ricochet GNOME. |

You choose once at first login in the **Ricochet Hub**. After that, open **Ricochet Hub → Desktop Layout**, or use a terminal:

```sh
ricochet-layout windows   # Ricochet Windows
ricochet-layout gnome     # back to standard GNOME
```

Ricochet Windows is built from the same open-source parts Zorin's own desktop grew from: [Dash to Panel](https://github.com/home-sweet-gnome/dash-to-panel) (taskbar), [ArcMenu](https://gitlab.com/arcmenu/ArcMenu) (start menu). Both layouts use the same dark gray system theme with Ricochet blue as the accent. Ricochet OS is not affiliated with Zorin OS, and "Zorin" is a trademark of Zorin Technology Group Ltd.

Zorin OS's own taskbar and menu packages aren't used because they target Ubuntu 24.04's GNOME 46 and don't run on Debian 13's GNOME 48.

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

**2. Build.** The first run installs `live-build` and friends inside WSL (and upgrades WSL Debian to 13 if needed), then builds:

```powershell
.\scripts\build.ps1
```

The ISO, its `.sha256` and the build log land in `out\`. The first build downloads about 4 GB and takes 20–60 minutes. Later builds reuse the package cache; `-Clean` wipes it.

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

**On real hardware:** write the ISO with Rufus in **DD mode**, boot it, then go through [docs/HARDWARE-TEST.md](docs/HARDWARE-TEST.md) (driver, Secure Boot, network, audio, monitors) before installing. The quick version:

```sh
nvidia-smi                                     # GPU listed, driver 580+
cat /sys/module/nvidia_drm/parameters/modeset  # Y
modinfo -F license nvidia                      # Dual MIT/GPL (open modules)
echo $XDG_SESSION_TYPE                         # wayland
gamemoded -s                                   # while a game runs: active
```

## Secure Boot

The live ISO boots with Secure Boot through Debian's signed shim and GRUB. The NVIDIA modules on the ISO are **not** trusted by your firmware, so with Secure Boot on the *live* session uses the fallback driver. Disable Secure Boot for a full-speed live session.

When you **install** with Secure Boot on, the installer creates a signing key unique to your machine, re-signs the NVIDIA modules with it, and queues the key for enrollment. On the first reboot a blue **MOK management** screen appears and waits for you (no countdown):

1. Choose **Enroll MOK**, then **Continue**, then **Yes**.
2. Enter the password **`ricochet`**.
3. Choose **Reboot**.

If you skipped it, or turn Secure Boot on later, open **Ricochet Hub > Graphics & Driver**: the Secure Boot row shows whether the key is enrolled and has an **Enroll key** button (or run `sudo /usr/lib/ricochet/mok-enroll`). Then restart and follow the steps above.

Your PC's boot menu lists the installed system as **Ricochet OS**. On the EFI partition its files live in `EFI/debian`, because Debian's Secure Boot-signed GRUB only looks there (Mint, Pop!_OS and Zorin use `EFI/ubuntu` for the same reason). Because of that, Ricochet OS and a regular Debian install can't share one EFI partition.

**Boot loader updates.** Ricochet doesn't install Debian's `grub-efi-amd64` / `grub-pc` packages: their upgrade script would name the EFI folder after the distributor (`EFI/ricochet`), where the signed GRUB can't find its config. Instead, after every apt run `/usr/lib/ricochet/bootloader-sync` checks whether GRUB or shim was upgraded and, if so, reruns the installer's own `grub-install` (`EFI/debian` with Secure Boot, or the BIOS disk from `/etc/ricochet/bootloader`). Kernel updates refresh the boot menu through GRUB's usual `zz-update-grub` hook. Calamares installs (**Something else**) get it on UEFI; on legacy BIOS they don't, because Calamares lets you put GRUB on any disk (after a GRUB upgrade there, run `sudo grub-install /dev/<disk>`).

## Layout

```
live/auto/                     live-build config (lb config flags)
live/config/archives/          apt sources + pins (trixie-backports, NVIDIA repo)
live/config/package-lists/     packages in the image
live/config/hooks/normal/      build-time scripts (multiarch + Steam, NVIDIA checks, desktop, branding, cleanup)
live/config/includes.chroot/   files copied into the image (Hub, installer, shell look, tuning, services)
branding/                      SVG art (rendered to PNG at build time)
scripts/                       build.ps1 / build.sh / setup-wsl.sh / test-vm.sh / test-vm.ps1
```

The version comes from `VERSION`.
