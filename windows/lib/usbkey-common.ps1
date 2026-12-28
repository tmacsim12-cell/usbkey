#requires -Version 5.1
# Shared helpers for the Windows profile of usbkey.
# This is a separate profile from the Arch Linux one: its own key file, its own
# config/state under ProgramData\usbkey, its own scheduled tasks and (when
# BitLocker is used) its own .BEK startup key on the flash drive.

if (-not $env:ProgramData) {
  $script:UsbKeyDataRoot = $env:USBKEY_DATA_ROOT
} elseif ($env:USBKEY_DATA_ROOT) {
  $script:UsbKeyDataRoot = $env:USBKEY_DATA_ROOT
} else {
  $script:UsbKeyDataRoot = Join-Path $env:ProgramData 'usbkey'
}

function Get-UsbKeyPaths {
  $root = $script:UsbKeyDataRoot
  $state = Join-Path $root 'state'
  [pscustomobject]@{
    Root                  = $root
    ConfigPath            = Join-Path $root 'config.json'
    StateDir              = $state
    RequirePasswordFile   = Join-Path $state 'require-password'
    KeyStateFile          = Join-Path $state 'key-state'
    PendingRemovalFile    = Join-Path $state 'pending-removal'
    GatedFile             = Join-Path $state 'gated'
    PresentFile           = Join-Path $state 'present'
    AutologonBackupFile   = Join-Path $state 'autologon-backup.json'
    SystemLogFile         = Join-Path $root 'usbkey.log'
  }
}

function Test-UsbKeyWindows {
  return ($env:OS -eq 'Windows_NT')
}

# Restrict the data directory to SYSTEM and Administrators. The autologon
# backup contains the user's password when Windows autologon is configured, so
# normal users must not be able to read it.
function Protect-UsbKeyDataDir {
  $p = Get-UsbKeyPaths
  if (-not (Test-Path -LiteralPath $p.Root)) {
    New-Item -ItemType Directory -Path $p.Root -Force | Out-Null
  }
  if (-not (Test-Path -LiteralPath $p.StateDir)) {
    New-Item -ItemType Directory -Path $p.StateDir -Force | Out-Null
  }
  if (Test-UsbKeyWindows) {
    # The data root (scripts, config, read-only logs) is readable by Users so
    # the per-user agent can verify the USB key. The state directory (autologon
    # backup, pending removal, gated markers) stays SYSTEM + Administrators only.
    & icacls.exe $p.Root /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' 2>$null | Out-Null
    & icacls.exe $p.StateDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' 2>$null | Out-Null
  }
}

function Write-UsbKeySystemLog {
  param(
    [Parameter(Mandatory = $true)][string]$Message,
    [ValidateSet('Information', 'Warning', 'Error')][string]$Level = 'Information',
    [int]$EventId = 1000
  )
  try {
    $p = Get-UsbKeyPaths
    if (-not (Test-Path -LiteralPath $p.StateDir)) {
      New-Item -ItemType Directory -Path $p.StateDir -Force | Out-Null
    }
    $line = '{0} [{1}] {2}' -f (Get-Date -Format o), $Level, $Message
    Add-Content -LiteralPath $p.SystemLogFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
  } catch { }
  try {
    if (Get-Command Write-EventLog -ErrorAction SilentlyContinue) {
      if (-not [System.Diagnostics.EventLog]::SourceExists('usbkey')) {
        New-EventLog -LogName Application -Source 'usbkey' -ErrorAction SilentlyContinue
      }
      Write-EventLog -LogName Application -Source 'usbkey' -EntryType $Level -EventId $EventId -Message $Message -ErrorAction Stop
    }
  } catch { }
}

function Read-UsbKeyConfig {
  $p = Get-UsbKeyPaths
  if (-not (Test-Path -LiteralPath $p.ConfigPath)) { return $null }
  try {
    return (Get-Content -LiteralPath $p.ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json)
  } catch {
    return $null
  }
}

function Save-UsbKeyConfig {
  param([Parameter(Mandatory = $true)]$Config)
  Protect-UsbKeyDataDir
  $p = Get-UsbKeyPaths
  $json = $Config | ConvertTo-Json -Depth 6
  [System.IO.File]::WriteAllText($p.ConfigPath, $json + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
}

function Get-UsbKeyState {
  param([Parameter(Mandatory = $true)][string]$Name)
  $p = Get-UsbKeyPaths
  $file = Join-Path $p.StateDir $Name
  if (-not (Test-Path -LiteralPath $file)) { return $null }
  try {
    $v = Get-Content -LiteralPath $file -Raw -ErrorAction Stop
    if ($null -eq $v) { return '' }
    return $v.Trim()
  } catch {
    return $null
  }
}

function Set-UsbKeyState {
  param(
    [Parameter(Mandatory = $true)][string]$Name,
    [AllowEmptyString()][string]$Value = ''
  )
  $p = Get-UsbKeyPaths
  if (-not (Test-Path -LiteralPath $p.StateDir)) {
    New-Item -ItemType Directory -Path $p.StateDir -Force | Out-Null
  }
  $file = Join-Path $p.StateDir $Name
  [System.IO.File]::WriteAllText($file, $Value + "`n", (New-Object System.Text.UTF8Encoding($false)))
}

function Remove-UsbKeyState {
  param([Parameter(Mandatory = $true)][string]$Name)
  $p = Get-UsbKeyPaths
  $file = Join-Path $p.StateDir $Name
  Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
}

function Test-UsbKeyPasswordPending {
  $p = Get-UsbKeyPaths
  return (Test-Path -LiteralPath $p.RequirePasswordFile)
}

function Test-UsbKeyKeyFile {
  param(
    [Parameter(Mandatory = $true)][string]$Root,
    [Parameter(Mandatory = $true)]$Config
  )
  try {
    $rel = $Config.KeyFile.TrimStart('/', '\').Replace('/', '\')
    $file = Join-Path $Root $rel
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $false }
    $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256 -ErrorAction Stop).Hash
    return ($hash -ieq [string]$Config.KeySha256)
  } catch {
    return $false
  }
}

# Return the mounted USB volume holding the enrolled key, or $null.
function Find-UsbKeyDrive {
  param([Parameter(Mandatory = $true)]$Config)
  try {
    $disks = Get-CimInstance -ClassName Win32_LogicalDisk -ErrorAction Stop
  } catch {
    return $null
  }
  foreach ($d in $disks) {
    if (-not $d.DeviceID) { continue }
    if ($Config.VolumeSerial -and ($d.VolumeSerialNumber -ine [string]$Config.VolumeSerial)) { continue }
    if ($Config.VolumeLabel -and ($d.VolumeLabel -and ($d.VolumeLabel -ne [string]$Config.VolumeLabel))) { continue }
    $root = $d.DeviceID + '\'
    if (Test-UsbKeyKeyFile -Root $root -Config $Config) {
      return [pscustomobject]@{
        Root         = $root
        DeviceID     = $d.DeviceID
        VolumeSerial = $d.VolumeSerialNumber
        VolumeLabel  = $d.VolumeLabel
      }
    }
  }
  return $null
}

function Append-UsbKeyLogLines {
  param(
    [Parameter(Mandatory = $true)][string]$Root,
    [Parameter(Mandatory = $true)][string[]]$Lines
  )
  try {
    $file = Join-Path $Root 'usbkey.log'
    $text = (($Lines | Where-Object { $_ -ne $null -and $_ -ne '' }) -join "`r`n") + "`r`n"
    [System.IO.File]::AppendAllText($file, $text, (New-Object System.Text.UTF8Encoding($false)))
    return $true
  } catch {
    return $false
  }
}

# The flash drive came back (or was seen for the first time): append any queued
# removal timestamps and the new INSERTED line to <USB>:\usbkey.log.
function Invoke-UsbKeyInserted {
  param(
    [Parameter(Mandatory = $true)]$Drive,
    [Parameter(Mandatory = $true)]$Config
  )
  $pending = Get-UsbKeyState 'pending-removal'
  $prev = Get-UsbKeyState 'key-state'
  $lines = @()
  if ($pending) {
    foreach ($l in ($pending -split "`r?`n")) {
      $t = $l.Trim()
      if ($t) { $lines += ($t + ' REMOVED') }
    }
  }
  $need = (($lines.Count -gt 0) -or ($prev -ne 'present'))
  if ($need) {
    $lines += ((Get-Date -Format o) + ' INSERTED')
    $ok = Append-UsbKeyLogLines -Root $Drive.Root -Lines $lines
    if ($ok) {
      Remove-UsbKeyState 'pending-removal'
      Write-UsbKeySystemLog 'USB key inserted (logged on the flash drive)'
    } else {
      Write-UsbKeySystemLog 'USB key present but usbkey.log could not be written' 'Warning'
    }
  }
  Set-UsbKeyState 'key-state' 'present'
  Set-UsbKeyState 'present' ([string]$Drive.DeviceID)
  return $true
}

# The flash drive went away: queue the removal for the next insertion, arm the
# one-time password gate, and clear the present mark.
function Invoke-UsbKeyRemoval {
  param([string]$Timestamp = (Get-Date -Format o))
  $p = Get-UsbKeyPaths
  if (-not (Test-Path -LiteralPath $p.StateDir)) {
    New-Item -ItemType Directory -Path $p.StateDir -Force | Out-Null
  }
  [System.IO.File]::AppendAllText($p.PendingRemovalFile, $Timestamp + "`n", (New-Object System.Text.UTF8Encoding($false)))
  Set-UsbKeyState 'require-password' $Timestamp
  Set-UsbKeyState 'key-state' 'absent'
  Remove-UsbKeyState 'present'
  Write-UsbKeySystemLog 'USB key removed; user password required on next boot'
}

# ---------------------------------------------------------------------------
# Autologon backup / disable / restore (Winlogon registry values)
# ---------------------------------------------------------------------------

$script:UsbKeyWinlogonPath = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
$script:UsbKeyAutologonNames = @('AutoAdminLogon', 'DefaultUserName', 'DefaultDomainName', 'DefaultPassword', 'AutoLogonCount')

# Save the current Winlogon autologon values once. The backup is kept under
# ProgramData\usbkey\state (SYSTEM + Administrators only).
function Backup-UsbKeyAutologon {
  $p = Get-UsbKeyPaths
  if (Test-Path -LiteralPath $p.AutologonBackupFile) { return $true }
  if (-not (Test-UsbKeyWindows)) { return $false }
  Protect-UsbKeyDataDir
  $values = [ordered]@{}
  $item = Get-ItemProperty -Path $script:UsbKeyWinlogonPath -ErrorAction SilentlyContinue
  foreach ($name in $script:UsbKeyAutologonNames) {
    $present = $false
    if ($null -ne $item) {
      $present = ($item.PSObject.Properties.Name -contains $name)
    }
    if ($present) {
      $values[$name] = $item.$name
    } else {
      $values[$name] = $null
    }
  }
  $backup = [pscustomobject]@{
    CapturedAt = (Get-Date -Format o)
    Values     = [pscustomobject]$values
  }
  $json = $backup | ConvertTo-Json -Depth 5
  [System.IO.File]::WriteAllText($p.AutologonBackupFile, $json + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
  Write-UsbKeySystemLog 'Winlogon autologon configuration backed up'
  return $true
}

function Disable-UsbKeyAutologon {
  if (-not (Test-UsbKeyWindows)) { return }
  Backup-UsbKeyAutologon | Out-Null
  $item = Get-ItemProperty -Path $script:UsbKeyWinlogonPath -ErrorAction SilentlyContinue
  # Make sure the value exists, then switch autologon off.
  if ($null -eq $item -or -not ($item.PSObject.Properties.Name -contains 'AutoAdminLogon')) {
    New-ItemProperty -Path $script:UsbKeyWinlogonPath -Name 'AutoAdminLogon' -Value '0' -PropertyType String -Force | Out-Null
  } else {
    Set-ItemProperty -Path $script:UsbKeyWinlogonPath -Name 'AutoAdminLogon' -Value '0'
  }
  Remove-ItemProperty -Path $script:UsbKeyWinlogonPath -Name 'DefaultPassword' -ErrorAction SilentlyContinue
  Remove-ItemProperty -Path $script:UsbKeyWinlogonPath -Name 'AutoLogonCount' -ErrorAction SilentlyContinue
  Write-UsbKeySystemLog 'Windows autologon disabled for this boot (password required)'
}

function Restore-UsbKeyAutologon {
  $p = Get-UsbKeyPaths
  if (-not (Test-Path -LiteralPath $p.AutologonBackupFile)) { return $false }
  if (-not (Test-UsbKeyWindows)) { return $false }
  try {
    $backup = Get-Content -LiteralPath $p.AutologonBackupFile -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($prop in $backup.Values.PSObject.Properties) {
      $name = $prop.Name
      $value = $prop.Value
      if ($null -eq $value) {
        Remove-ItemProperty -Path $script:UsbKeyWinlogonPath -Name $name -ErrorAction SilentlyContinue
      } elseif ($name -eq 'AutoLogonCount') {
        Set-ItemProperty -Path $script:UsbKeyWinlogonPath -Name $name -Value ([int]$value) -Type DWord -ErrorAction SilentlyContinue
      } else {
        Set-ItemProperty -Path $script:UsbKeyWinlogonPath -Name $name -Value ([string]$value) -Type String
      }
    }
    Remove-Item -LiteralPath $p.AutologonBackupFile -Force -ErrorAction SilentlyContinue
    Write-UsbKeySystemLog 'Graphical autologin configuration restored'
    return $true
  } catch {
    Write-UsbKeySystemLog ('Could not restore Windows autologon: ' + $_.Exception.Message) 'Error'
    return $false
  }
}

# ---------------------------------------------------------------------------
# Workstation lock
# ---------------------------------------------------------------------------

function Lock-UsbKeyWorkstation {
  if (-not (Test-UsbKeyWindows)) { return $false }
  try {
    if (-not ('UsbKey.NativeMethods' -as [type])) {
      Add-Type -Namespace UsbKey -Name NativeMethods -MemberDefinition @'
[DllImport("user32.dll", SetLastError = true)]
public static extern bool LockWorkStation();
'@
    }
    [void][UsbKey.NativeMethods]::LockWorkStation()
    return $true
  } catch {
    return $false
  }
}

# ---------------------------------------------------------------------------
# Optional BitLocker startup key on the USB drive (disk-unlock analog)
# ---------------------------------------------------------------------------

function Get-UsbKeyBitLockerStatus {
  $vol = $env:SystemDrive
  if (-not $vol) { return $null }
  try {
    return (& manage-bde.exe -status $vol 2>&1 | Out-String)
  } catch {
    return $null
  }
}

# Add a BitLocker StartupKey protector on the USB drive. Requires an already
# encrypted, protection-enabled system volume. Returns the protector ID.
# Note: adding a StartupKey protector does not remove an existing TPM
# protector; use it only when the StartupKey is meant as an extra factor, or
# remove the TPM protector yourself if the USB must be strictly required.
function Get-UsbKeyBitLockerVolume {
  param([string]$Volume = $env:SystemDrive)
  if (-not $Volume) { return $null }
  if (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue) {
    try { return (Get-BitLockerVolume -MountPoint $Volume -ErrorAction Stop) } catch { return $null }
  }
  return $null
}

function Add-UsbKeyBitLockerProtector {
  param([Parameter(Mandatory = $true)][string]$UsbRoot)
  if (-not (Get-Command manage-bde.exe -ErrorAction SilentlyContinue)) {
    throw 'manage-bde.exe was not found (BitLocker is not available on this Windows edition).'
  }
  $vol = $env:SystemDrive
  $blv = Get-UsbKeyBitLockerVolume -Volume $vol
  if ($blv) {
    if ([string]$blv.ProtectionStatus -ne 'On') {
      throw "BitLocker protection is not on for $vol. Enable BitLocker first, then enroll with -UseBitLocker."
    }
  } else {
    $status = Get-UsbKeyBitLockerStatus
    if (-not $status -or ($status -notmatch 'Protection On')) {
      throw "BitLocker protection is not on for $vol (or BitLocker is unavailable on this Windows edition). Enable BitLocker first, then enroll with -UseBitLocker."
    }
  }
  $out = & manage-bde.exe -protectors -add $vol -StartupKey $UsbRoot 2>&1 | Out-String
  if ($LASTEXITCODE -ne 0) {
    throw ('manage-bde could not add the StartupKey protector: ' + $out.Trim())
  }
  $id = $null
  $m = [regex]::Match($out, '\{[0-9A-Fa-f\-]+\}')
  if ($m.Success) {
    $id = $m.Value
  } else {
    $blv = Get-UsbKeyBitLockerVolume -Volume $vol
    if ($blv) {
      $prot = @($blv.KeyProtector | Where-Object { [string]$_.KeyProtectorType -eq 'StartupKey' })
      if ($prot.Count -gt 0) { $id = [string]$prot[$prot.Count - 1].KeyProtectorId }
    }
    if (-not $id) {
      $get = & manage-bde.exe -protectors -get $vol -type StartupKey 2>&1 | Out-String
      $ids = [regex]::Matches($get, '\{[0-9A-Fa-f\-]+\}') | ForEach-Object { $_.Value } | Select-Object -Unique
      if ($ids) { $id = @($ids)[-1] }
    }
  }
  $blv = Get-UsbKeyBitLockerVolume -Volume $vol
  if ($blv) {
    $hasTpm = @($blv.KeyProtector | Where-Object { [string]$_.KeyProtectorType -eq 'Tpm' }).Count -gt 0
    if ($hasTpm) {
      Write-Warning 'BitLocker still has a TPM protector: the computer may boot without the USB key. Remove the TPM protector manually if the USB key must be strictly required.'
    }
    if ([string]$blv.VolumeStatus -ne 'FullyEncrypted' -and [string]$blv.VolumeStatus -ne 'FullyDecrypted') {
      Write-Warning 'BitLocker encryption is still in progress; finish encryption before relying on the StartupKey protector.'
    }
  }
  return $id
}

function Remove-UsbKeyBitLockerProtector {
  param([string]$Id)
  if (-not $Id) { return }
  if (-not (Get-Command manage-bde.exe -ErrorAction SilentlyContinue)) { return }
  $vol = $env:SystemDrive
  $out = & manage-bde.exe -protectors -delete $vol -type StartupKey -id $Id 2>&1 | Out-String
  if ($LASTEXITCODE -ne 0) {
    Write-Warning ('Could not remove BitLocker StartupKey protector ' + $Id + ': ' + $out.Trim())
  } else {
    Write-UsbKeySystemLog ('Removed BitLocker StartupKey protector ' + $Id)
  }
}
