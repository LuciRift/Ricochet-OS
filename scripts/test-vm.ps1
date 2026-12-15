<#
.SYNOPSIS
  Boots the newest Ricochet OS ISO in QEMU to test boot, live session and the installer.
  NVIDIA can't be tested here (no GPU passthrough on Windows); pick
  "safe graphics" in the boot menu, or rely on the Mesa fallback.
  Without the Windows Hypervisor Platform feature this runs on TCG and is very
  slow; scripts/test-vm.sh (KVM inside WSL2) is the fast option.
.EXAMPLE
  .\scripts\test-vm.ps1                 # UEFI boot from the ISO
  .\scripts\test-vm.ps1 -Bios           # legacy BIOS boot
  .\scripts\test-vm.ps1 -FromDisk       # boot the installed system on the test disk
  .\scripts\test-vm.ps1 -ResetDisk      # start over with an empty 64 GB disk
  .\scripts\test-vm.ps1 -Headless       # no window; QEMU monitor on 127.0.0.1:4444
                                        # (screendump / sendkey), serial log in out\serial.log
#>
param(
  [string]$Iso,
  [switch]$Bios,
  [switch]$FromDisk,
  [switch]$ResetDisk,
  [switch]$Headless,
  [int]$MonitorPort = 4444,
  [int]$MemoryGB = 8,
  [int]$Cpus = 4
)
$ErrorActionPreference = "Stop"

$qemuDir = "C:\Program Files\qemu"
$qemu = Join-Path $qemuDir "qemu-system-x86_64.exe"
$qemuImg = Join-Path $qemuDir "qemu-img.exe"
if (-not (Test-Path $qemu)) { throw "QEMU not found. Run: winget install -e --id SoftwareFreedomConservancy.QEMU" }

$repo = Split-Path -Parent $PSScriptRoot
$out = Join-Path $repo "out"
New-Item -ItemType Directory -Force $out | Out-Null

if (-not $Iso -and -not $FromDisk) {
  $Iso = Get-ChildItem $out -Filter *.iso | Sort-Object LastWriteTime | Select-Object -Last 1 -ExpandProperty FullName
  if (-not $Iso) { throw "No ISO in $out. Run .\scripts\build.ps1 first." }
}

$disk = Join-Path $out "test-disk.qcow2"
$vars = Join-Path $out "test-uefi-vars.fd"
if ($ResetDisk) {
  # A fresh disk also needs fresh UEFI boot entries.
  foreach ($f in $disk, $vars) { if (Test-Path $f) { Remove-Item $f } }
}
if (-not (Test-Path $disk)) { & $qemuImg create -f qcow2 $disk 64G | Out-Null }

$qargs = @(
  "-machine", "q35",
  "-accel", "whpx,kernel-irqchip=off", "-accel", "tcg",
  "-cpu", "max",
  "-smp", "$Cpus",
  "-m", "$($MemoryGB)G",
  "-device", "virtio-vga",
  "-device", "qemu-xhci", "-device", "usb-tablet", "-device", "usb-kbd",
  "-nic", "user,model=virtio-net-pci",
  "-drive", "file=$disk,if=virtio,format=qcow2"
)

if (-not $Bios) {
  $code = Join-Path $qemuDir "share\edk2-x86_64-code.fd"
  $varsTemplate = Join-Path $qemuDir "share\edk2-i386-vars.fd"
  if (-not (Test-Path $vars)) { Copy-Item $varsTemplate $vars }
  $qargs += @(
    "-drive", "if=pflash,format=raw,readonly=on,file=$code",
    "-drive", "if=pflash,format=raw,file=$vars"
  )
}

if (-not $FromDisk) {
  $qargs += @("-cdrom", $Iso, "-boot", "order=d")
}

# QEMU monitor (localhost only) for screendump/sendkey automation, plus a
# serial log, in both windowed and headless mode.
$serial = Join-Path $out "serial.log"
$qargs += @(
  "-monitor", "tcp:127.0.0.1:$MonitorPort,server,nowait",
  "-serial", "file:$serial",
  "-display", $(if ($Headless) { "none" } else { "sdl" })
)
Write-Host ">> Monitor on 127.0.0.1:$MonitorPort, serial log $serial"

Write-Host ">> Booting $(if ($FromDisk) { 'test disk' } else { $Iso }) ($(if ($Bios) { 'BIOS' } else { 'UEFI' }))"
& $qemu @qargs
