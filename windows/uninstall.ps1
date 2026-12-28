#requires -Version 5.1
# Remove the Windows profile of usbkey: scheduled tasks, configuration and
# state, optional BitLocker StartupKey protector, and restore autologon if a
# gated boot is still pending. Does not touch files on the USB drive itself.
param([switch]$Force)

$ErrorActionPreference = 'Stop'

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = (New-Object Security.Principal.WindowsPrincipal($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
  throw 'Run uninstall.ps1 from an elevated PowerShell (Run as Administrator).'
}

. (Join-Path $PSScriptRoot 'lib\usbkey-common.ps1')

$config = Read-UsbKeyConfig
if (-not $Force) {
  $answer = Read-Host 'Disable usbkey on Windows and remove its tasks/configuration? Type YES to continue'
  if ($answer -ne 'YES') {
    Write-Host 'Cancelled.'
    exit 0
  }
}

$paths = Get-UsbKeyPaths

if ($config -and $config.BitLockerStartupKeyId) {
  Remove-UsbKeyBitLockerProtector -Id ([string]$config.BitLockerStartupKeyId)
}

# Restore original autologon before removing state.
if (Test-Path -LiteralPath $paths.AutologonBackupFile) {
  [void](Restore-UsbKeyAutologon)
}

# Remove the config first so running watcher/agent scripts exit on their own.
foreach ($name in @('usbkey-watch', 'usbkey-pre', 'usbkey-first-login', 'usbkey-user-agent')) {
  try { Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue } catch { }
  try { Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue } catch { }
  Write-Host "Scheduled task removed: $name"
}

if (Test-Path -LiteralPath $paths.Root) {
  Remove-Item -LiteralPath $paths.Root -Recurse -Force
}
Write-Host 'usbkey (Windows profile) disabled/removed.'
