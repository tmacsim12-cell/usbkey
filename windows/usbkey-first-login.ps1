#requires -Version 5.1
# SYSTEM task started at logon (usbkey-first-login, All users, Highest).
# On a gated boot (usbkey-pre disabled autologon after a removal), a successful
# password login with the verified USB key inserted fulfils the one-time
# password requirement. Clear it and restore the original autologon values.
# If the key is absent at logon (the user agent locks the desktop), keep
# waiting until the key is inserted, or until the gate/config disappears.
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\usbkey-common.ps1')

$paths = Get-UsbKeyPaths

while ($true) {
  $config = Read-UsbKeyConfig
  if (-not $config) { exit 0 }
  if ((-not (Test-UsbKeyPasswordPending)) -or (-not (Test-Path -LiteralPath $paths.GatedFile))) {
    exit 0
  }
  try {
    $drive = Find-UsbKeyDrive -Config $config
    if ($drive) {
      Remove-UsbKeyState 'require-password'
      [void](Restore-UsbKeyAutologon)
      Remove-UsbKeyState 'gated'
      Write-UsbKeySystemLog 'User password confirmed on gated boot with USB key; subsequent boots may autologin again'
      exit 0
    }
  } catch {
    Write-UsbKeySystemLog ('usbkey-first-login error: ' + $_.Exception.Message) 'Warning'
  }
  Start-Sleep -Milliseconds 1000
}
