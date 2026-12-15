<#
.SYNOPSIS
  Builds the Ricochet OS ISO from Windows using WSL Debian.
.EXAMPLE
  .\scripts\build.ps1            # incremental build
  .\scripts\build.ps1 -Clean     # also wipe the package cache
  .\scripts\build.ps1 -Setup     # (re)install build tools in WSL first
#>
param(
  [switch]$Clean,
  [switch]$Setup,
  [string]$Distro = "Debian"
)
$ErrorActionPreference = "Stop"

if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
  throw "WSL is not installed. In an Administrator PowerShell run: winget install -e --id Microsoft.WSL ; wsl --install -d Debian"
}
$distros = (wsl.exe --list --quiet) -replace "`0", "" | Where-Object { $_.Trim() }
if ($distros -notcontains $Distro) {
  throw "WSL distro '$Distro' not found. Run: wsl --install -d Debian"
}

# From here on, failures are judged by WSL's exit codes. With "Stop", Windows
# PowerShell 5.1 aborts on any stderr line from a Linux tool (e.g. rustup's
# "info:" messages) as soon as the output is redirected or piped to a log.
$ErrorActionPreference = "Continue"

$repo = Split-Path -Parent $PSScriptRoot
$wslRepo = (wsl.exe -d $Distro -u root -- wslpath -a ($repo -replace '\\', '/')).Trim()

$hasLb = wsl.exe -d $Distro -u root -- sh -c "command -v lb >/dev/null && command -v rsvg-convert >/dev/null && echo yes"
if ($Setup -or $hasLb -ne "yes") {
  Write-Host ">> Setting up build tools in WSL $Distro (asks for your Linux sudo password)"
  wsl.exe -d $Distro -u root -- sh "$wslRepo/scripts/setup-wsl.sh"
  if ($LASTEXITCODE -ne 0) { throw "WSL setup failed" }
}

$cleanFlag = if ($Clean) { "1" } else { "0" }
wsl.exe -d $Distro -u root -- env CLEAN=$cleanFlag sh "$wslRepo/scripts/build.sh"
if ($LASTEXITCODE -ne 0) { throw "Build failed. See the build log in out\ or ~/ricochet-build/build.log in WSL." }

Get-ChildItem (Join-Path $repo "out") -Filter *.iso | Sort-Object LastWriteTime | Select-Object -Last 1 |
  ForEach-Object { Write-Host ">> ISO ready: $($_.FullName)  ($([math]::Round($_.Length / 1GB, 2)) GB)" }
