# Hardware acceptance test

`lunex-verify` covers everything a script can assert. This is the rest — the
checks that need a display, a game, or a suspend cycle.

Target machine: Ryzen 7 9700X, Gigabyte B650 UD AX-Y1, 32 GB DDR5-6000,
RTX 5070 Ti, Realtek RTL8125 2.5GbE, Realtek ALC897, two displays.

Work through it after `sudo ./lunex-setup` and a reboot.

## 1. Automated first

```bash
lunex-verify
```

Fix every `FAIL` before continuing — the tests below assume the driver works.
`lunex-gpu-info` gives the detail behind any line you want to understand.

## 2. The driver is the open one

This is the check that matters most on a Blackwell card, and it is worth doing
by hand once:

```bash
modinfo -F license nvidia       # must be: Dual MIT/GPL
modinfo -F version nvidia       # the branch, e.g. 615.71.09
modinfo -F signer  nvidia       # Canonical Ltd. -> Secure Boot is fine
nvidia-smi                      # must name the RTX 5070 Ti
awk '{print and($1,1)}' /proc/sys/kernel/tainted   # must be 0
```

`Dual MIT/GPL` is the open module. `NVIDIA` is the proprietary one, which does
not drive Blackwell. The taint check is an independent confirmation: the open
module taints the kernel only as out-of-tree, never as proprietary.

GSP firmware, which Blackwell requires, should show up in the log:

```bash
sudo dmesg | grep -i gsp
```

## 3. Rendering

```bash
vulkaninfo --summary | grep -E 'deviceName|driverName'
glxinfo -B | grep -E 'OpenGL (vendor|renderer)'
vkcube                           # a spinning cube on the NVIDIA GPU
```

`OpenGL renderer` naming `llvmpipe` means software rendering — the driver is
not being used. If the iGPU is enabled you should see **two** devices in
`vulkaninfo`: the 5070 Ti and a `radeonsi` device.

Session type should be Wayland unless you chose otherwise:

```bash
echo "$XDG_SESSION_TYPE"
```

## 4. Video decode and encode

```bash
vainfo | grep -E 'Driver version|VAProfile(H264|HEVC|AV1)'
vdpauinfo | head -20
ffmpeg -f lavfi -i testsrc=duration=5:size=1920x1080:rate=60 -c:v hevc_nvenc /tmp/nvenc.mp4
ffmpeg -f lavfi -i testsrc=duration=5:size=1920x1080:rate=60 -c:v av1_nvenc /tmp/av1.mp4
```

AV1 encode is a Blackwell feature; if `av1_nvenc` works, the driver is
genuinely using the hardware.

In Firefox, open `about:support` and check **HARDWARE_VIDEO_DECODING** is
available, then play a 4K video and watch GPU decode load in `nvtop`.

## 5. Displays

- Both monitors light up at native resolution and refresh rate.
- Settings → Displays offers each panel's maximum refresh rate.
- **Variable refresh rate**: on Wayland with NVIDIA this is still
  experimental. If Settings offers it, turn it on and watch for flicker on the
  desktop. Turn it back off if anything looks wrong — it is not worth a
  flickering desktop.
- Unplug and replug a cable; the session should recover without a logout.

## 6. Suspend and resume — do this three times

The most common way an NVIDIA desktop is subtly broken.

```bash
systemctl suspend
# wake it, then:
nvidia-smi
journalctl -b -u systemd-suspend --no-pager | tail -20
```

Repeat three times. The GPU must still be there each time and the session must
still be responsive. If it is not:

```bash
systemctl is-enabled nvidia-suspend.service nvidia-resume.service nvidia-hibernate.service
```

All three must say `enabled`. `sudo ./lunex-setup --only 50-tuning` fixes it.

## 7. Network, audio, Bluetooth

```bash
ip -br link
sudo ethtool enp*  | grep -E 'Speed|Link detected'   # expect 2500Mb/s
pactl list short sinks                               # ALC897 analog AND NVIDIA HDMI/DP
bluetoothctl show
nmcli device wifi list | head                         # Wi-Fi scans
```

Then actually use them: play audio out of the analog jack **and** out of a
monitor over DisplayPort/HDMI, pair a Bluetooth device, and run a speed test on
the wired link.

## 8. Gaming

```bash
mangohud vkcube                  # the overlay appears and names the GPU
gamemoded -t                     # self-test passes
gamescope -W 1920 -H 1080 -- vkcube
vkmark                           # a rough benchmark number to keep
```

Then a real title in Steam:

1. Settings → Compatibility → **Enable Steam Play for all other titles**.
2. Launch a DX12 game. Set its launch options to
   `PROTON_ENABLE_NVAPI=1 mangohud %command%`.
3. Check the overlay shows the 5070 Ti and a sane frame time.
4. Turn on **DLSS** in the game's settings — it should be offered. If it is
   not, NVAPI is not reaching the game; check
   `systemctl --user show-environment | grep NVAPI`.
5. Watch for shader-compilation stutter on the first run and confirm it is gone
   on the second (that is the shader cache doing its job).

Flatpak games get the overlay too:

```bash
flatpak run --command=mangohud com.heroicgameslauncher.hgl --version
```

## 9. The second kernel

If `30-kernel` ran, there are two kernels installed.

1. Reboot, pick **Advanced options for Zorin OS** in GRUB, boot the newer
   kernel.
2. Run `lunex-verify` again — it checks the kernel you are *running*, so this
   is a genuinely different test.
3. If the NVIDIA module is missing or unsigned there, that is expected when no
   signed module exists for that ABI. Either run `sudo lunex-secureboot`, or
   just use the default kernel. The default kernel is unaffected either way.

## 10. Errors

```bash
journalctl -p err -b --no-pager
sudo dmesg | grep -iE 'firmware|fail|taint|nvrm'
```

Missing-firmware warnings for hardware you do not have are noise. `NVRM:`
messages are not.

## 11. Record the result

Worth keeping, so a later regression is obvious:

```bash
{
  date
  uname -a
  lunex-gpu-info
  lunex-verify
} > ~/lunex-baseline-$(date +%Y%m%d).txt 2>&1
```

## Known rough edges

- **`nvidia-vaapi-driver` may not be in Ubuntu 24.04.** If `vainfo` shows no
  profiles, browser hardware decode is unavailable. NVENC through ffmpeg still
  works. To build it:
  ```bash
  sudo apt install -y meson ninja-build pkg-config libva-dev libdrm-dev libegl-dev
  git clone https://github.com/elFarto/nvidia-vaapi-driver
  cd nvidia-vaapi-driver && meson setup build && sudo meson install -C build
  ```
  Check the commit you build against; this is the one piece of the stack not
  coming from a signed archive.
- **The Samsung 870 QVO is QLC.** Sustained writes slow down sharply once the
  SLC cache fills. A large game install crawling near the end is the drive, not
  a fault.
- **The iGPU may be invisible.** On this board *Integrated Graphics* set to Auto
  disables it when a discrete card is present. Nothing in the kit needs it.
