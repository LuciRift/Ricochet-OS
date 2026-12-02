# Real-hardware test checklist

Run this from the **live USB** on the PC you plan to install on, before
installing. Nothing here changes your disks. Tick each box; anything that
fails, note what you saw (a photo of the screen is fine) and stop before
installing.

## 0. Make the USB

1. Use the newest ISO in `out\` (check it against its `.sha256` file:
   `Get-FileHash out\ricochet-os-*.iso -Algorithm SHA256`).
2. Write it with **Rufus** in **DD image** mode (Rufus asks when you pick the
   ISO: choose *DD Image*), or with balenaEtcher. An 8 GB or larger USB is
   needed. Writing erases the USB stick.
3. Boot the PC from the USB (the boot menu key is usually F11, F12 or F8).

## 1. Boot

- [ ] The Ricochet boot menu appears (logo, "Ricochet OS" entries).
- [ ] **Ricochet OS** starts to the desktop with the Hub open.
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
  nvidia-smi                       # your GPU, driver 580 or newer
  modinfo -F license nvidia        # Dual MIT/GPL
  echo $XDG_SESSION_TYPE           # wayland
  ```
- [ ] Moving windows and the overview animation is smooth at your monitor's
      refresh rate (Settings, Displays shows the rate).

## 3. Secure Boot (only if you will keep it on)

- [ ] Turn Secure Boot **on** and boot the USB again: it should still reach
      the desktop (on the fallback driver, which is expected here).
- After installing with Secure Boot on, the first reboot shows a blue
  **MOK management** screen: **Enroll MOK**, **Continue**, **Yes**, password
  **`ricochet`**, **Reboot** (the screen waits; there is no countdown).
  Then `nvidia-smi` must work on the installed system, and Ricochet Hub >
  Graphics & Driver should say "On, driver key enrolled". If you skipped the
  screen, click **Enroll key** on that row, restart, and enroll.

## 4. Network

- [ ] Ethernet connects by itself (if you use it).
- [ ] Wi-Fi: your network is listed in quick settings, connects, and a web
      page loads in Brave.
- [ ] Bluetooth (if you use it): a headset or controller pairs.

## 5. Audio

- [ ] Volume keys or the quick settings slider change the volume.
- [ ] Sound plays from your speakers or headphones (Settings, Sound, *Test*).
- [ ] HDMI/DisplayPort audio (if you use your monitor's speakers): pick it as
      the output in Settings, Sound.
- [ ] A microphone or headset mic shows input level in Settings, Sound.

## 6. Monitors

- [ ] Every monitor lights up at its native resolution.
- [ ] Settings, Displays: the refresh rate can be set to the maximum
      (e.g. 144 Hz or 165 Hz).
- [ ] With several monitors: the arrangement and the primary monitor can be
      changed, and the top bar or taskbar is on the primary one.
- [ ] Variable refresh rate / HDR, if you rely on them (Settings, Displays).

## 7. Gaming quick check

- [ ] Steam opens and signs in.
- [ ] One installed game starts (a small free game is fine) and
      `gamemoded -s` reports *active* while it runs.
- [ ] A controller works in Steam's controller settings.

## 8. Before you install

- [ ] Back up anything you need from the target disk. The Ricochet installer
      **erases the whole disk** you choose. For dual boot or your own
      partitions, use **Something else** on its Disk page.
- [ ] Decide on Secure Boot (on: enroll the key on first reboot; off: nothing
      to do).
- [ ] Note your firmware's boot menu key, in case you need to pick the disk.
