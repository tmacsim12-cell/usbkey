#requires -Version 5.1
# Install or update the Windows profile of usbkey (files + scheduled tasks).
# Run in an elevated PowerShell:
#   powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
# Does not erase any USB drive or change BitLocker/autologon yet.
param()

$ErrorActionPreference = 'Stop'

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw 'Run install.ps1 from an elevated PowerShell (Run as Administrator).'
}
if (-not (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue)) {
  throw 'The ScheduledTasks module was not found; this profile requires Windows 10 or 11 (Windows PowerShell 5.1).'
}

. (Join-Path $PSScriptRoot 'lib\usbkey-common.ps1')

$paths = Get-UsbKeyPaths
Protect-UsbKeyDataDir
$libDir = Join-Path $paths.Root 'lib'
New-Item -ItemType Directory -Path $libDir -Force | Out-Null

$files = @(
  'usbkey-watch.ps1',
  'usbkey-pre.ps1',
  'usbkey-first-login.ps1',
  'usbkey-user-agent.ps1',
  'usbkey.ps1'
)
foreach ($f in $files) {
  Copy-Item -LiteralPath (Join-Path $PSScriptRoot $f) -Destination (Join-Path $paths.Root $f) -Force
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'lib\usbkey-common.ps1') -Destination (Join-Path $libDir 'usbkey-common.ps1') -Force
Protect-UsbKeyDataDir

try {
  if (-not [System.Diagnostics.EventLog]::SourceExists('usbkey')) {
    New-EventLog -LogName Application -Source 'usbkey'
  }
} catch {
  Write-Warning ('Could not create the "usbkey" event log source: ' + $_.Exception.Message)
}

$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$settings = New-ScheduledTaskSettingsSet `
  -AllowStartIfOnBatteries `
  -DontStopIfGoingOnBatteries `
  -StartWhenAvailable `
  -ExecutionTimeLimit ([TimeSpan]::Zero) `
  -RestartCount 999 `
  -RestartInterval (New-TimeSpan -Minutes 1) `
  -MultipleInstances IgnoreNew

function Register-UsbKeyTask {
  param(
    [Parameter(Mandatory = $true)][string]$Name,
    [Parameter(Mandatory = $true)][string]$ScriptName,
    [Parameter(Mandatory = $true)]$Trigger,
    [Parameter(Mandatory = $true)]$TaskPrincipal,
    [Parameter(Mandatory = $true)]$TaskSettings
  )
  $scriptPath = Join-Path $paths.Root $ScriptName
  $arg = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $scriptPath + '"'
  $action = New-ScheduledTaskAction -Execute $psExe -Argument $arg
  Register-ScheduledTask -TaskName $Name -Action $action -Trigger $Trigger `
    -Principal $TaskPrincipal -Settings $TaskSettings -Force | Out-Null
  Write-Host "Scheduled task installed: $Name"
}

$systemPrincipal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$startupTrigger = New-ScheduledTaskTrigger -AtStartup
Register-UsbKeyTask -Name 'usbkey-pre' -ScriptName 'usbkey-pre.ps1' `
  -Trigger $startupTrigger -TaskPrincipal $systemPrincipal -TaskSettings $settings
Register-UsbKeyTask -Name 'usbkey-watch' -ScriptName 'usbkey-watch.ps1' `
  -Trigger $startupTrigger -TaskPrincipal $systemPrincipal -TaskSettings $settings

$logonTrigger = New-ScheduledTaskTrigger -AtLogOn
Register-UsbKeyTask -Name 'usbkey-first-login' -ScriptName 'usbkey-first-login.ps1' `
  -Trigger $logonTrigger -TaskPrincipal $systemPrincipal -TaskSettings $settings

$usersPrincipal = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Limited
Register-UsbKeyTask -Name 'usbkey-user-agent' -ScriptName 'usbkey-user-agent.ps1' `
  -Trigger $logonTrigger -TaskPrincipal $usersPrincipal -TaskSettings $settings

if (Test-Path -LiteralPath $paths.ConfigPath) {
  Start-ScheduledTask -TaskName 'usbkey-watch'
}

Write-Host ''
Write-Host 'usbkey (Windows profile) installed in:' $paths.Root
Write-Host 'Next: plug in a spare USB flash drive, list disks with "Get-Disk", then run elevated:'
Write-Host ('  powershell -ExecutionPolicy Bypass -File "' + (Join-Path $paths.Root 'usbkey.ps1') + '" enroll -DiskNumber <N> [-UseBitLocker]')
Write-Host 'Warning: enroll erases the selected USB disk completely.'
