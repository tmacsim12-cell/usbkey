#requires -Version 5.1
# Offline tests for the Windows profile. They can run on Windows PowerShell 5.1
# or PowerShell 7 on any OS (pure state/log/config logic only; registry,
# BitLocker and scheduled tasks need a real Windows machine).
$ErrorActionPreference = 'Stop'
$failed = 0
function Check {
  param([string]$Name, [bool]$Ok)
  if ($Ok) { Write-Host ('ok   - ' + $Name) }
  else { Write-Host ('FAIL - ' + $Name); $script:failed++ }
}

$root = Split-Path -Parent $PSScriptRoot
$winDir = Join-Path $root 'windows'

# 1. All Windows scripts parse.
$parseOk = $true
foreach ($f in (Get-ChildItem -Path $winDir -Recurse -Filter *.ps1)) {
  $tokens = $null
  $errors = $null
  [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
  if ($errors.Count -gt 0) {
    $parseOk = $false
    Write-Host ('  parse error in ' + $f.FullName)
    $errors | ForEach-Object { Write-Host ('    line ' + $_.Extent.StartLineNumber + ': ' + $_.Message) }
  }
}
Check 'windows: all PowerShell files parse' $parseOk

# 2. Pure config/state/logging logic against a fake data root and fake USB.
$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('usbkey-win-test-' + [Guid]::NewGuid().ToString('N'))
$fakeData = Join-Path $tmp 'programdata'
$fakeUsb = Join-Path $tmp 'usb'
New-Item -ItemType Directory -Path $fakeData -Force | Out-Null
New-Item -ItemType Directory -Path $fakeUsb -Force | Out-Null
$oldRoot = $env:USBKEY_DATA_ROOT
$env:USBKEY_DATA_ROOT = $fakeData

try {
  . (Join-Path $winDir 'lib\usbkey-common.ps1')

  $keyFile = Join-Path $fakeUsb 'usbkey.key'
  [System.IO.File]::WriteAllBytes($keyFile, [byte[]](1..64))
  $sha = (Get-FileHash -LiteralPath $keyFile -Algorithm SHA256).Hash

  $cfg = [pscustomobject]@{
    Version = 1
    Platform = 'windows'
    VolumeSerial = 'ABCD-1234'
    VolumeLabel = 'USBKEY'
    KeyFile = '/usbkey.key'
    KeySha256 = $sha
    BitLockerStartupKeyId = $null
  }
  Save-UsbKeyConfig -Config $cfg
  $loaded = Read-UsbKeyConfig
  Check 'windows: config save/load round-trip' (($null -ne $loaded) -and ($loaded.VolumeSerial -eq 'ABCD-1234'))
  Check 'windows: keyfile hash verification' (Test-UsbKeyKeyFile -Root $fakeUsb -Config $loaded)
  [System.IO.File]::WriteAllBytes($keyFile, [byte[]](2..65))
  Check 'windows: wrong keyfile is rejected' (-not (Test-UsbKeyKeyFile -Root $fakeUsb -Config $loaded))
  [System.IO.File]::WriteAllBytes($keyFile, [byte[]](1..64))

  $drive = [pscustomobject]@{ Root = $fakeUsb; DeviceID = 'E:'; VolumeSerial = 'ABCD-1234' }
  Invoke-UsbKeyInserted -Drive $drive -Config $loaded | Out-Null
  $log = @(Get-Content -LiteralPath (Join-Path $fakeUsb 'usbkey.log'))
  Check 'windows: insertion logged on USB' (($log.Count -eq 1) -and ($log[0] -match 'INSERTED$'))
  Check 'windows: key-state becomes present' ((Get-UsbKeyState 'key-state') -eq 'present')

  # Repeat insertion while still present must not duplicate the line.
  Invoke-UsbKeyInserted -Drive $drive -Config $loaded | Out-Null
  $log = @(Get-Content -LiteralPath (Join-Path $fakeUsb 'usbkey.log'))
  Check 'windows: no duplicate insertion when key stays present' ($log.Count -eq 1)

  Invoke-UsbKeyRemoval '2026-01-02T03:04:05+00:00'
  Check 'windows: removal arms password requirement' (Test-UsbKeyPasswordPending)
  Check 'windows: removal queues timestamp' ((Get-UsbKeyState 'pending-removal') -eq '2026-01-02T03:04:05+00:00')
  Check 'windows: removal clears present mark' (-not (Test-Path -LiteralPath (Get-UsbKeyPaths).PresentFile))

  Invoke-UsbKeyInserted -Drive $drive -Config $loaded | Out-Null
  $log = @(Get-Content -LiteralPath (Join-Path $fakeUsb 'usbkey.log'))
  Check 'windows: next insertion logs REMOVED with saved time' (($log.Count -eq 3) -and ($log[1] -eq '2026-01-02T03:04:05+00:00 REMOVED'))
  Check 'windows: next insertion logs INSERTED' ($log[2] -match 'INSERTED$')
  Check 'windows: pending removal cleared after logging' (-not (Get-UsbKeyState 'pending-removal'))
  Check 'windows: password requirement survives reinsertion until gated login' (Test-UsbKeyPasswordPending)

  # Separate profile: data lives under ProgramData\usbkey, key under the USB root.
  Check 'windows: profile data directory is separate from Arch paths' ((Get-UsbKeyPaths).Root -eq $fakeData)
} finally {
  if ($null -eq $oldRoot) { Remove-Item Env:USBKEY_DATA_ROOT -ErrorAction SilentlyContinue }
  else { $env:USBKEY_DATA_ROOT = $oldRoot }
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failed -gt 0) {
  Write-Host ('SOME WINDOWS TESTS FAILED (' + $failed + ')')
  exit 1
}
Write-Host 'ALL WINDOWS TESTS PASSED'
