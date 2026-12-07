# Lunex

A gaming and driver kit for **Zorin OS 18.x** (Ubuntu 24.04 LTS base).

It makes a stock Zorin install drive modern hardware properly — in particular an
**NVIDIA RTX 50-series (Blackwell)** card — and sets up a complete gaming stack.

**It does not change Zorin.** No remastered ISO, no rebranding, no replacement
desktop. Your layout, panel, theme and icons stay exactly as Zorin ships them,
and Zorin keeps updating itself normally. The only exception is an opt-out
module that recolours the accent to `#00318A` and defaults to dark.

## What it actually does

| Module | What |
|---|---|
| `00-preflight` | Verifies the base is Ubuntu 24.04 "noble", reports your hardware, and refuses to run on a system it does not understand. Changes nothing. |
| `10-repos` | Asserts `restricted`/`universe`/`multiverse` are enabled and turns on i386 multiarch. **Adds no third-party repository.** |
| `20-nvidia` | Installs the newest `nvidia-driver-<N>-open` from Ubuntu's own archive, prefers Canonical's **prebuilt signed** kernel modules so Secure Boot needs no key enrollment, adds the 32-bit libraries Steam needs, VA-API/NVENC, and the modprobe and session settings. Then proves the built module is the *open* one. |
| `30-kernel` | Adds Ubuntu's HWE kernel **alongside** the one Zorin shipped, and pins the shipped kernel as the GRUB default so there is always a known-good boot. |
| `40-gaming` | Steam, Lutris, Wine, Proton tooling, MangoHud, GameMode, gamescope, plus Heroic / ProtonUp-Qt / Flatseal via Flatpak. |
| `50-tuning` | `vm.max_map_count`, file-descriptor limits, zram, shader cache, TRIM, and the **NVIDIA suspend/resume units** that almost everyone forgets. |
| `60-tools` | Installs `lunex-verify`, `lunex-gpu-info`, `lunex-secureboot` to `/usr/local/bin`. |
| `70-appearance` | Optional. `#00318A` accent and dark by default. The only module that touches the desktop. |

## Why an `-open` driver

The RTX 5070 Ti is Blackwell (GB203, PCI `10de:2c05`). Blackwell works **only**
with NVIDIA's open kernel modules — the proprietary module does not drive it.
So the kit installs an `-open` package and then checks the result rather than
trusting apt:

```
modinfo -F license nvidia
```

must print `Dual MIT/GPL`. The proprietary module prints `NVIDIA`. If it is the
wrong one, `20-nvidia` fails the run rather than leaving you to discover it at
the next boot.

Ubuntu's archive carries these drivers directly, so **no PPA and no NVIDIA
repository is added**. The `graphics-drivers` PPA is deliberately not used: for
noble it publishes older branches with no `-open` flavours, which would be a
downgrade.

## Secure Boot

Canonical ships **prebuilt, signed** `linux-modules-nvidia-*` packages per
kernel ABI. Where one exists for your kernel, the kit uses it and Secure Boot
needs no Machine Owner Key at all. That is also why the Zorin-shipped kernel
stays the GRUB default: it is the one with signed modules.

If a kernel has no signed module — likely for the extra HWE kernel — the kit
falls back to DKMS, **says so**, and `lunex-secureboot` walks you through
enrolling a key. The enrollment password is asked for at that moment and used
once; it is never stored and never hardcoded anywhere in this repo.

## Install

On the Zorin machine (not on Windows — these scripts run on Zorin):

```bash
git clone https://github.com/LuciRift/Ricochet-OS.git lunex
cd lunex
sudo ./lunex-setup --dry-run      # read what it would do
sudo ./lunex-setup                # do it
sudo reboot
lunex-verify                      # confirm it worked
```

Running it again is safe and is the normal way to apply an update or to fix
something after a kernel upgrade.

### Options

```
sudo ./lunex-setup --dry-run          show every action, change nothing
sudo ./lunex-setup --only 20-nvidia   run one module
sudo ./lunex-setup --skip 30-kernel   run everything except one
sudo ./lunex-setup --skip 70-appearance   leave Zorin's colours alone
sudo ./lunex-setup --uninstall        put everything back
     ./lunex-setup --list             list the modules
```

Copy `lunex.conf.example` to `/etc/lunex/lunex.conf` to change the driver
branch, the accent colour, zram size and so on. Every value in that file is
already the default, so an empty config behaves identically.

## Checking it

```bash
lunex-verify        # PASS/FAIL table; exits non-zero if anything failed
lunex-gpu-info      # the graphics stack in detail, no judgements
```

Run `lunex-verify` after any kernel update, and again after booting the other
kernel from GRUB — it checks the kernel you are actually running.

`docs/HARDWARE-TEST.md` covers the things a script cannot assert: suspend and
resume, a real game under Proton, DLSS, both monitors, 2.5GbE.

## Undoing it

```bash
sudo ./lunex-setup --uninstall
```

Every file the kit creates or replaces is recorded in
`/var/lib/lunex/journal`, with a copy of whatever was there before in
`/var/lib/lunex/backup/`. The uninstall replays that in reverse.

Packages are listed but **not** removed automatically — taking the graphics
driver off a machine that currently boots with it is riskier than leaving it
there. See `docs/ROLLBACK.md`.

## Before you install Zorin

`docs/INSTALL-ZORIN.md` covers the BIOS settings that matter (Resizable BAR,
Above 4G Decoding, CSM, EXPO), suspending BitLocker and disabling Fast Startup
on the Windows side, and installing to a second disk without touching the
Windows one.

## Requirements

- Zorin OS 18.x, or any Ubuntu 24.04 "noble" derivative
- An internet connection and about 25 GB free on `/`
- Root

Tested against Zorin OS 18.1 Core on a Ryzen 7 9700X with an RTX 5070 Ti.

## Developing

These scripts run on Zorin but are usually edited elsewhere. Two checks run
anywhere bash does, including Git Bash on Windows, so a broken script never
reaches the machine:

```bash
./scripts/lint.sh        # CRLF, syntax, shebangs, strict mode, exec bits, shellcheck
./scripts/selftest.sh    # assertions for the lspci / apt-cache / grub.cfg parsing
```

`lint.sh` runs `shellcheck` too when it is installed — worth doing on the Zorin
box (`sudo apt install shellcheck`) for the deeper analysis.

Line endings matter more than usual here: a single `\r` in a shell script gives
`bad interpreter: /bin/bash^M`, and the error does not mention line endings.
`.gitattributes` forces LF on every text file whatever the authoring host, and
`lint.sh` fails on any CRLF that gets through anyway.

### Layout

```
lunex-setup            entry point: arg parsing, config, module runner
lib/common.sh          logging, dry-run, the rollback journal
lib/apt.sh             apt wrappers that fail loudly
lib/detect.sh          all hardware/OS detection, run once up front
lib/nvidia.sh          driver branch and module package resolution
modules/NN-name.sh     each defines module_main(); run in order, in a subshell
files/                 everything installed into /etc and /usr, mirrored by path
bin/                   the standalone tools, copied to /usr/local/bin
```

Conventions worth keeping:

- Modules are **sourced**, so they must not set `set -e` themselves —
  `lunex-setup` already runs each one in a subshell with `set -euo pipefail`.
- Never write a file directly. Use `install_file` or `write_file`, which back up
  what was there and record it in the journal. That is the whole basis of
  `--uninstall`.
- Package names are **resolved by probing** the archive, never hardcoded.
  Branch numbers move, and the open/proprietary split is encoded in the name.
- Anything that cannot be undone automatically gets a `record_note`, so the
  uninstall can tell the user about it instead of guessing.
