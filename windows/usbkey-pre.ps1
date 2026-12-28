#requires -Version 5.1
# Runs at startup as SYSTEM before the logon screen (scheduled task usbkey-pre).
# If the USB key was removed earlier, autologon is switched off for this boot
# only and a gated marker is written. usbkey-first-login clears the requirement
# and restores the original autologon configuration after a successful
# password login with the verified key inserted.
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\usbkey-common.ps1')

$config = Read-UsbKeyConfig
if (-not $config) { exit 0 }

try {
  $drive = Find-UsbKeyDrive -Config $config

  # The previous session ended with the key present, but it is absent now: it
  # was pulled out while the computer was off or during shutdown. The time is
  # only known approximately (boot time), which is the best available.
  if (((Get-UsbKeyState 'key-state') -eq 'present') -and (-not $drive)) {
    Invoke-UsbKeyRemoval (Get-Date -Format o)
    Write-UsbKeySystemLog 'USB key absent at boot; previous session counts as removed'
  }

  if (Test-UsbKeyPasswordPending) {
    Disable-UsbKeyAutologon
    Set-UsbKeyState 'gated' (Get-Date -Format o)
    Write-UsbKeySystemLog 'USB key was removed earlier: autologin disabled, user password required on this boot'
  } else {
    Remove-UsbKeyState 'gated'
  }
} catch {
  Write-UsbKeySystemLog ('usbkey-pre error: ' + $_.Exception.Message) 'Error'
}
exit 0
