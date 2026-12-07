# Installing Zorin OS alongside Windows

Written for this machine specifically: Gigabyte B650 UD AX-Y1, Ryzen 7 9700X,
RTX 5070 Ti, Windows 11 on a 2 TB NVMe, a 1 TB SATA SSD free for Linux.

Do this part before running the Lunex kit. The kit assumes a working Zorin
install.

## 0. Back up the SATA SSD

The install target (`D:` in Windows, the Samsung 870 QVO) **has about 56 GB of
data on it**. Installing Zorin there destroys it. Copy anything you want off
first.

The Windows NVMe is not touched by any step below, but a backup of anything
irreplaceable is cheap insurance against a mis-click in the partitioner.

## 1. Windows side

Two Windows features interfere with dual booting. Both are one command.

**Turn off Fast Startup.** It leaves NTFS in a dirty state that Linux will
refuse to mount read-write, and it can leave the EFI partition inconsistent:

```powershell
powercfg /h off
```

**Suspend BitLocker** if the system drive is encrypted. Adding a boot entry
changes the measured boot state, and BitLocker then demands a recovery key on
the next Windows boot:

```powershell
Suspend-BitLocker -MountPoint "C:" -RebootCount 3
```

If you do not know whether BitLocker is on, run `manage-bde -status C:`. Either
way, **find your recovery key and write it down before you continue.**

Record the current boot order so you can tell what changed:

```powershell
bcdedit /enum firmware | Select-String "description"
```

## 2. BIOS settings

Enter the BIOS (Del at power-on). Check for a firmware newer than **FA8**
(2026-05-20) on Gigabyte's support page for the B650 UD AX first — a BIOS
update after Linux is installed is a boot-order reset waiting to happen.

| Setting | Value | Why |
|---|---|---|
| **Above 4G Decoding** | Enabled | Required before Resizable BAR can be enabled |
| **Re-Size BAR Support** | Enabled | Real performance on Blackwell. `lunex-verify` reports whether it took |
| **CSM Support** | Disabled | Legacy boot off; needed for a clean UEFI-only setup |
| **Secure Boot** | note the state | Either works. Write down what it is — the kit's behaviour depends on it |
| **Integrated Graphics** | Enabled (not Auto) | Keeps the 9700X's iGPU alive as a fallback display and a second video-decode path. On Auto it is disabled whenever a discrete card is present |
| **XMP/EXPO Profile** | Profile 1 | Your DDR5-6000 runs at 4800 otherwise |
| **Boot order** | note it | So you can restore it if Windows reasserts itself |

Secure Boot: leaving it **on** is fine and is the better default. Canonical
ships signed NVIDIA modules for Zorin's kernel, so it works untouched. You only
need `lunex-secureboot` if you boot the extra HWE kernel.

## 3. Write the installer

Download **Zorin OS 18.1 Core** (free) from <https://zorin.com/os/download/>.

Write it with [Rufus](https://rufus.ie) in **DD mode**, not ISO mode. ISO mode
rewrites the bootloader and causes odd failures on UEFI-only systems:

1. Select the ISO.
2. Rufus asks "ISO Image mode" or "DD Image mode" — choose **DD**.
3. Partition scheme GPT, target system UEFI.

The 60 GB SD card already in the machine works, as does any USB stick of 4 GB
or more. Verify the download's checksum against Zorin's published one first.

On Linux: `sudo dd if=Zorin-OS-18.1-Core-64-bit.iso of=/dev/sdX bs=4M status=progress oflag=sync`

## 4. Boot the installer

At power-on press F12 and pick the USB device in UEFI mode.

At Zorin's boot menu, choose **"Try or Install Zorin OS (modern NVIDIA
drivers)"**. On a Blackwell card the standard entry may give you a black screen
or a low-resolution fallback.

If both entries fail to reach a desktop, add `nomodeset` to the kernel line
(press `e` at the GRUB entry) to get in with software rendering. That is enough
to complete the install; the kit fixes the driver afterwards.

## 5. Partition — the step to be careful at

Choose **"Something else"** / manual partitioning. Do not use "Erase disk".

Identify the disks before touching anything:

```bash
lsblk -o NAME,SIZE,MODEL,PARTTYPENAME
```

- The 2 TB **WD Blue SN5000** (`nvme0n1`) is Windows. **Leave it entirely
  alone.**
- The 1 TB **Samsung 870 QVO** (`sda`) is the target.

On the Samsung, create:

| Partition | Size | Type | Mount |
|---|---|---|---|
| 1 | **1 GiB** | EFI System Partition | `/boot/efi` |
| 2 | rest | ext4 | `/` |

Swap is unnecessary with 32 GB of RAM; the kit sets up zram instead.

**Make a new ESP on the Samsung rather than reusing Windows'.** The Windows EFI
partition is about 100 MB and nearly full. Two kernels plus the NVIDIA
initramfs images do not fit, and sharing it is the usual way a dual boot breaks
during a Windows feature update.

Set **"Device for boot loader installation"** to the **Samsung's ESP**
(`/dev/sda1`), not `/dev/nvme0n1`.

## 6. After the install

Boot Zorin. Then:

```bash
sudo apt update && sudo apt full-upgrade
sudo apt install -y os-prober ntfs-3g
sudo update-grub
```

`update-grub` should print a line mentioning **Windows Boot Manager**. If it
does not, Windows will not appear in the GRUB menu. Usually `os-prober` is
missing or `GRUB_DISABLE_OS_PROBER` is set — the kit's `30-kernel` module sets
that to `false`, so running the kit also fixes it.

Check the firmware boot order and that Zorin is first:

```bash
sudo efibootmgr -v
```

To change it: `sudo efibootmgr -o 0003,0001` with the entry numbers you want,
in order. Windows feature updates sometimes put Windows back at the front —
this is the command that fixes it, and it is worth noting down now.

Confirm Windows still boots before going any further.

## 7. Run the kit

```bash
git clone https://github.com/LuciRift/Ricochet-OS.git lunex
cd lunex
sudo ./lunex-setup --dry-run
sudo ./lunex-setup
sudo reboot
lunex-verify
```

Then work through `HARDWARE-TEST.md`.

## If the GPU gives you a black screen

Pick **Advanced options** at the GRUB menu and boot an older kernel, or press
`e` on the entry and add `nomodeset` to the `linux` line. From a working
session:

```bash
lunex-gpu-info          # what is actually loaded
lunex-verify            # what is wrong
sudo lunex-setup --only 20-nvidia
```

If Secure Boot is on and `lunex-verify` reports the module is unsigned, either
run `sudo lunex-secureboot` or turn Secure Boot off in the BIOS — both work.
