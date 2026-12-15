# Real-hardware test checklist

Run this from the **live USB** on the PC you plan to install on, before
installing. The reference machine is a Ryzen 7 9700X, RTX 5070 Ti, Gigabyte
B650 UD AX-Y1 (RTL8125 Ethernet, RTL8851BE Wi-Fi/Bluetooth, ALC897), 32 GB
RAM, a 1080p 169 Hz main monitor plus a second display, Windows 11 on the
2 TB NVMe and the 1 TB SATA SSD free for Ricochet.

**Firmware settings first** (Gigabyte: Del at power-on): Above 4G Decoding
**on**, Re-Size BAR **on**, CSM **off** (UEFI only), EXPO **on** for
DDR5-6000. Resizable BAR lets the RTX 5070 Ti map all its VRAM at once. Nothing here changes your disks. Tick each box; anything that
fails, note what you saw (a photo of the screen is fine) and stop before
installing.

## 0. Make the USB

1. Use the newest ISO in `out\` (check it against its `.sha256` file:
   `Get-FileHash out\ricochet-os-*.iso -Algorithm SHA256`).
2. Write it with **Rufus** in **DD image** mode (Rufus asks when you pick the
   ISO: choose *DD Image*), or with balenaEtcher. The ISO is about 7.5 GB, so a
   16 GB or larger USB is
   needed. Writing erases the USB stick.
3. Boot the PC from the USB (the boot menu key is usually F11, F12 or F8).

## 1. Boot

- [ ] The Ricochet boot menu appears (logo, "Ricochet OS" entries).
- [ ] **Ricochet OS** starts to the COSMIC desktop with the Hub open.
- [ ] If the screen stays black or freezes: reboot, pick
      **Ricochet OS (safe graphics)**, and note that the normal entry failed.

## 2. NVIDIA driver

First boot with **Secure Boot off** (firmware setup, usually Del or F2).
The live USB can't load the NVIDIA modules with Secure Boot on; that's
expected, and is fixed by the key the installer sets up.

- [ ] Hub, **Graphics & Driver**: shows your GPU, the NVIDIA driver in use,
      and the open kernel modules.
- [ ] In a terminal:
  ```sh
  nvidia-smi                       # RTX 5070 Ti, driver 595 or newer
  modinfo -F license nvidia        # Dual MIT/GPL
  echo $XDG_SESSION_TYPE           # wayland
  dpkg -l 'xserver-xorg*' 2>&1 | grep ^ii   # nothing (Wayland only)
  nvidia-smi -q | grep -A2 'BAR1'  # BAR1 total = full VRAM (16384 MiB) with ReBAR on
  cat /sys/devices/system/cpu/amd_pstate/status   # active
  ```
- [ ] Moving windows and the workspaces view is smooth at your monitor's
      refresh rate.

## 3. Secure Boot (only if you will keep it on)

- [ ] Turn Secure Boot **on** and boot the USB again: it should still reach
      the desktop (on the fallback driver, which is expected here).
- After installing with Secure Boot on, the first reboot shows a blue
  **MOK management** screen: **Enroll MOK**, **Continue**, **Yes**, the
  one-time password the installer showed on its last page, **Reboot** (the
  screen waits; there is no countdown).
  Then `nvidia-smi` must work on the installed system, and Ricochet Hub >
  Graphics & Driver should say "On, driver key enrolled". If you skipped the
  screen, click **Enroll key** on that row, choose a one-time password,
  restart, and enroll.

## 4. Network

- [ ] Ethernet connects by itself (if you use it).
- [ ] Wi-Fi (RTL8851BE, `rtw89_8851be`): your network is listed in the panel's
      network applet, connects, and a web page loads in Brave Origin.
- [ ] Bluetooth (if you use it): a headset or controller pairs.

## 5. Audio

- [ ] Volume keys or the quick settings slider change the volume.
- [ ] Sound plays from your speakers or headphones (COSMIC Settings, Sound).
- [ ] HDMI/DisplayPort audio (if you use your monitor's speakers): pick it as
      the output in COSMIC Settings, Sound.
- [ ] A microphone or headset mic shows input level in COSMIC Settings, Sound.

## 6. Monitors

- [ ] Every monitor lights up at its native resolution.
- [ ] The main monitor runs at **169 Hz** after first login
      (`cosmic-randr list` marks the current mode). If not: Ricochet Hub >
      Graphics & Driver > Fastest refresh rate > Apply.
- [ ] With two monitors: COSMIC Settings, Displays can change the arrangement
      and both show the panel.
- [ ] Variable refresh rate, if you rely on it (COSMIC Settings, Displays).

## 7. Gaming quick check

- [ ] Steam opens and signs in.
- [ ] One installed game starts (a small free game is fine) and
      `gamemoded -s` reports *active* while it runs.
- [ ] Steam > a game's Properties > Compatibility lists **GE-Proton**.
- [ ] A controller works in Steam's controller settings.

## 8. Before you install

- [ ] Back up anything you need from the target disk. The Ricochet installer
      **erases the whole disk** you choose: pick the **1 TB SATA SSD**
      (Samsung 870 QVO), never the NVMe marked *has Windows*. Windows stays
      bootable from the GRUB menu. For dual boot or your own
      partitions, use **Something else** on its Disk page.
- [ ] Decide on Secure Boot (on: enroll the key on first reboot; off: nothing
      to do).
- [ ] Note your firmware's boot menu key, in case you need to pick the disk.
