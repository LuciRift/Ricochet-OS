# Undoing Lunex

## The short version

```bash
sudo ./lunex-setup --uninstall
sudo reboot
lunex-verify
```

That restores every file the kit created or replaced, regenerates the
initramfs, sysctl state and GRUB config, and lists anything that needs a human
decision.

## What is tracked

Before any file is written, the kit saves whatever was there and records the
change in `/var/lib/lunex/journal`, one tab-separated line each:

| Action | Meaning | Undo |
|---|---|---|
| `newfile` | the kit created it | deleted |
| `replaced` | the kit overwrote it | restored from `/var/lib/lunex/backup/` |
| `pkgs` | packages installed | **listed, not removed** |
| `note` | a system change that needs judgement | printed for you to decide |

Read it before uninstalling if you want to know exactly what will happen:

```bash
column -t -s $'\t' /var/lib/lunex/journal
```

## Why packages are not removed automatically

Removing a graphics driver from a machine that currently boots with it can
leave you with no display. Which driver `apt` would fall back to depends on
what else is installed, and `apt autoremove` on a driver stack has a habit of
taking the kernel modules with it.

So the uninstall prints the exact command instead. Read the list before running
it, and make sure a kernel you can boot stays installed:

```bash
sudo apt-get purge <the list it printed>
sudo apt-get autoremove
```

If you want to go back to whatever Zorin shipped, the safer order is: install
Zorin's driver first, confirm it boots, and only then remove the rest.

## Undoing one module

```bash
sudo ./lunex-setup --only 70-appearance --dry-run   # see what it would redo
```

There is no per-module uninstall, but most modules are a small number of files
you can remove by hand. The ones worth knowing:

**Accent colour (`70-appearance`).** Delete the stylesheet and the one import
line it added:

```bash
rm ~/.config/gtk-{3,4}.0/lunex-accent.css
sed -i '/lunex-accent.css/d' ~/.config/gtk-{3,4}.0/gtk.css
gsettings reset org.gnome.desktop.interface color-scheme
gsettings reset org.gnome.desktop.interface accent-color
```

Then set the accent you want in Zorin Appearance.

**The extra kernel (`30-kernel`).** Remove the GRUB pin first, otherwise GRUB
still points at an entry that may be gone:

```bash
sudo rm /etc/default/grub.d/99-lunex-kernel.cfg
sudo apt-get purge linux-generic-hwe-24.04 linux-headers-generic-hwe-24.04
sudo apt-get autoremove          # read the list; keep a bootable kernel
sudo update-grub
```

**Tuning (`50-tuning`).**

```bash
sudo rm -f /etc/sysctl.d/90-lunex-gaming.conf \
           /etc/security/limits.d/90-lunex.conf \
           /etc/systemd/{system,user}.conf.d/90-lunex-limits.conf \
           /etc/environment.d/90-lunex.conf
sudo sysctl --system
```

**NVIDIA settings (`20-nvidia`)**, without removing the driver:

```bash
sudo rm -f /etc/modprobe.d/lunex-nvidia.conf \
           /etc/modprobe.d/lunex-nova-blacklist.conf \
           /usr/lib/systemd/user-environment-generators/60-lunex-nvidia
sudo update-initramfs -u -k all
```

## The MOK key

If you ran `lunex-secureboot`, a signing key exists at
`/var/lib/shim-signed/mok/` and may be enrolled in your firmware. The uninstall
leaves both alone, deliberately — removing a key that signed modules still
depend on would stop them loading.

To check and remove it:

```bash
mokutil --list-enrolled | grep -i lunex
sudo mokutil --delete /var/lib/shim-signed/mok/MOK.der   # asks for a password, takes effect at reboot
sudo rm -f /etc/dkms/framework.conf.d/lunex-mok.conf
```

Do that only once nothing relies on it, or turn Secure Boot off at the same
time.

## Cleaning up the backups

Once you are satisfied:

```bash
sudo rm -rf /var/lib/lunex/backup
sudo rm -f /var/lib/lunex/journal.undone-*
sudo rm -rf /var/log/lunex
```

## If something is badly broken

Boot an older kernel from GRUB's **Advanced options**, or add `nomodeset` to
the kernel line (press `e` at the GRUB entry) to get a session with software
rendering. From there `lunex-gpu-info` and `lunex-verify` both work, and
`sudo ./lunex-setup --uninstall` can run.

Last resort, with Secure Boot in the way: turn Secure Boot off in the BIOS. An
unsigned module loads fine then, which is enough to get a desktop back.
