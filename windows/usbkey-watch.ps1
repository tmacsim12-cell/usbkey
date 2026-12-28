#requires -Version 5.1
# SYSTEM watcher for the Windows profile of usbkey. Runs at startup (scheduled
# task usbkey-watch, SYSTEM, highest privileges) and polls for the enrolled USB
# key. It writes insert/remove events to <USB>:\usbkey.log and the Application
# event log (source "usbkey"); on removal it queues the timestamp, clears the
# present mark and arms the one-time password gate (state\require-password).
param(
  [int]$PollMilliseconds = 1000
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\usbkey-common.ps1')

$config = Read-UsbKeyConfig
if (-not $config) {
  Write-UsbKeySystemLog 'usbkey-watch started but usbkey is not enrolled; exiting'
  exit 0
}

$present = $false
$lastConfigCheck = Get-Date
Write-UsbKeySystemLog 'usbkey-watch started'

while ($true) {
  try {
    $now = Get-Date
    if (($now - $lastConfigCheck).TotalSeconds -ge 5) {
      $config = Read-UsbKeyConfig
      if (-not $config) {
        Write-UsbKeySystemLog 'usbkey is no longer configured; watcher exiting'
        exit 0
      }
      $lastConfigCheck = $now
    }

    $drive = Find-UsbKeyDrive -Config $config
    if ($drive) {
      if (-not $present) {
        $prev = Get-UsbKeyState 'key-state'
        Invoke-UsbKeyInserted -Drive $drive -Config $config | Out-Null
        if ($prev -ne 'present') {
          Write-UsbKeySystemLog ('USB key verified at ' + $drive.Root)
        }
        $present = $true
      } else {
        # Keep the marks fresh while the key stays inserted.
        if ((Get-UsbKeyState 'key-state') -ne 'present') {
          Set-UsbKeyState 'key-state' 'present'
        }
        if (-not (Test-Path -LiteralPath (Get-UsbKeyPaths).PresentFile)) {
          Set-UsbKeyState 'present' ([string]$drive.DeviceID)
        }
        if (Get-UsbKeyState 'pending-removal') {
          Invoke-UsbKeyInserted -Drive $drive -Config $config | Out-Null
        }
      }
    } else {
      if ($present -or ((Get-UsbKeyState 'key-state') -eq 'present') -or (Test-Path -LiteralPath (Get-UsbKeyPaths).PresentFile)) {
        Invoke-UsbKeyRemoval (Get-Date -Format o)
        $present = $false
      } elseif ((Get-UsbKeyState 'key-state') -ne 'absent') {
        # First start with no key ever seen: record absent state, but only arm
        # the password gate if there is evidence of a previous session.
        Set-UsbKeyState 'key-state' 'absent'
      }
    }
  } catch {
    Write-UsbKeySystemLog ('usbkey-watch error: ' + $_.Exception.Message) 'Warning'
  }
  Start-Sleep -Milliseconds $PollMilliseconds
}
