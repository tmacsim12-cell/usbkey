#requires -Version 5.1
# Per-user agent for the Windows profile of usbkey. Started at logon by the
# scheduled task usbkey-user-agent (all interactive users).
#
#  * Without the verified USB key the workstation is locked continuously, so
#    the desktop cannot be used even after typing a password, and it relocks
#    immediately if the user unlocks without the key.
#  * Clearing the one-time password gate and restoring autologon after a gated
#    boot is done by the SYSTEM task usbkey-first-login (the state directory
#    and HKLM Winlogon are not writable by a normal user).
param(
  [int]$PollMilliseconds = 750
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\usbkey-common.ps1')

$config = Read-UsbKeyConfig
if (-not $config) { exit 0 }

$wasPresent = $null
$lockedLogged = $false
$lastConfigCheck = Get-Date
Write-UsbKeySystemLog ('usbkey-user-agent started for ' + $env:USERNAME)

while ($true) {
  try {
    $now = Get-Date
    if (($now - $lastConfigCheck).TotalSeconds -ge 5) {
      $config = Read-UsbKeyConfig
      if (-not $config) {
        Write-UsbKeySystemLog 'usbkey is no longer configured; user agent exiting'
        exit 0
      }
      $lastConfigCheck = $now
    }

    $drive = Find-UsbKeyDrive -Config $config
    if (-not $drive) {
      $wasPresent = $false
      # Keep requesting a lock: if the user unlocks without the key, the next
      # pass (under a second later) locks the session again.
      [void](Lock-UsbKeyWorkstation)
      if (-not $lockedLogged) {
        $lockedLogged = $true
        Write-UsbKeySystemLog ('USB key absent: locked session of ' + $env:USERNAME)
      }
    } else {
      $reappeared = ($wasPresent -eq $false)
      $wasPresent = $true
      $lockedLogged = $false
      if ($reappeared) {
        Write-UsbKeySystemLog 'USB key present again: session may be unlocked with the key inserted'
      }

      # Password-gate clearing and autologon restore are done by the SYSTEM
      # task usbkey-first-login (the state directory and HKLM Winlogon are not
      # writable by a normal user).
    }
  } catch {
    Write-UsbKeySystemLog ('usbkey-user-agent error: ' + $_.Exception.Message) 'Warning'
  }
  Start-Sleep -Milliseconds $PollMilliseconds
}
