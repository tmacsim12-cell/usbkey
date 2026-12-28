#requires -Version 5.1
# usbkey for Windows: turn a USB flash drive into a physical key for this PC.
#
#   usbkey.ps1 enroll [-DiskNumber N] [-UseBitLocker] [-Force]
#       Erase the selected USB disk, write /usbkey.key and /usbkey.log, and
#       configure the Windows profile. -UseBitLocker also adds a BitLocker
#       StartupKey protector so the OS disk can unlock with the USB drive.
#   usbkey.ps1 status
#   usbkey.ps1 repair
#   usbkey.ps1 disable [-Force]
#
# Run in an elevated PowerShell. This profile is separate from the Arch Linux
# profile and uses its own key/config under ProgramData\usbkey.
param(
  [Parameter(Position = 0)][string]$Command = 'help',
  [int]$DiskNumber = -1,
  [switch]$UseBitLocker,
  [switch]$Force
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\usbkey-common.ps1')

function Assert-Admin {
  $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
  $principal = New-Object Security.Principal.WindowsPrincipal($identity)
  if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this command in an elevated PowerShell (Run as Administrator).'
  }
}

function Show-Usage {
  @'
Usage (elevated PowerShell):
  .\usbkey.ps1 enroll [-DiskNumber N] [-UseBitLocker] [-Force]
      Erase USB disk N, create the USB key and enable the Windows profile.
      Without -DiskNumber, exactly one non-system USB disk must be attached.
  .\usbkey.ps1 status
  .\usbkey.ps1 repair
  .\usbkey.ps1 disable [-Force]
'@ | Write-Host
}

function Invoke-Enroll {
  if (Read-UsbKeyConfig) {
    throw "usbkey is already enrolled on Windows; run '.\usbkey.ps1 disable' first to replace the USB key."
  }
  if (-not (Get-ScheduledTask -TaskName 'usbkey-watch' -ErrorAction SilentlyContinue)) {
    throw 'usbkey scheduled tasks are not installed; run windows\install.ps1 from an elevated PowerShell first.'
  }

  $disk = $null
  if ($DiskNumber -ge 0) {
    $disk = Get-Disk -Number $DiskNumber -ErrorAction Stop
  } else {
    $candidates = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and -not $_.IsSystem -and -not $_.IsBoot })
    if ($candidates.Count -eq 0) {
      throw 'No non-system USB disk found. Plug in the flash drive (all data will be erased), or pass -DiskNumber.'
    }
    if ($candidates.Count -gt 1) {
      $candidates | Format-Table Number, FriendlyName, SerialNumber, Size, BusType -AutoSize | Out-String | Write-Host
      throw 'Several USB disks found; choose one explicitly with -DiskNumber N.'
    }
    $disk = $candidates[0]
  }
  if ($disk.BusType -ne 'USB') {
    throw ("Disk " + $disk.Number + " is not a USB disk (BusType=" + $disk.BusType + "); refusing to erase it.")
  }
  if ($disk.IsSystem -or $disk.IsBoot) {
    throw ("Disk " + $disk.Number + " is the system/boot disk; refusing to erase it.")
  }

  Write-Host 'Selected USB disk (EVERYTHING on it will be erased):'
  $disk | Format-List Number, FriendlyName, SerialNumber, Size, BusType, PartitionStyle | Out-String | Write-Host
  if (-not $Force) {
    $confirm = Read-Host 'Type ERASE to continue'
    if ($confirm -ne 'ERASE') {
      Write-Host 'Cancelled.'
      return
    }
  }

  Write-Host 'Partitioning and formatting the USB disk as FAT32 (label USBKEY)...'
  Clear-Disk -Number $disk.Number -RemoveData -RemoveOEM -Confirm:$false
  Initialize-Disk -Number $disk.Number -PartitionStyle GPT -Confirm:$false
  $part = New-Partition -DiskNumber $disk.Number -UseMaximumSize -AssignDriveLetter
  $letter = $part.DriveLetter
  if (-not $letter) {
    throw 'Windows did not assign a drive letter to the new USB partition; open Disk Management, assign one and run enroll again.'
  }
  try {
    Format-Volume -DriveLetter $letter -FileSystem FAT32 -NewFileSystemLabel 'USBKEY' -Confirm:$false -Force | Out-Null
  } catch {
    throw ('Could not format the partition as FAT32 (Windows formats FAT32 only up to 32 GB; use a smaller flash drive or format it as FAT32 manually): ' + $_.Exception.Message)
  }
  Start-Sleep -Seconds 2

  $root = ([string]$letter) + ':\'
  $logical = Get-CimInstance -ClassName Win32_LogicalDisk -Filter ("DeviceID='" + $letter + ":'") -ErrorAction Stop
  if (-not $logical -or -not $logical.VolumeSerialNumber) {
    throw ('Could not read the new filesystem on ' + $root)
  }

  Write-Host 'Writing the random keyfile to the USB drive...'
  $keyBytes = New-Object byte[] 64
  $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
  try { $rng.GetBytes($keyBytes) } finally { $rng.Dispose() }
  $keyPath = Join-Path $root 'usbkey.key'
  [System.IO.File]::WriteAllBytes($keyPath, $keyBytes)
  $sha = (Get-FileHash -LiteralPath $keyPath -Algorithm SHA256).Hash
  [System.IO.File]::WriteAllText((Join-Path $root 'usbkey.log'), '')
  if ((Get-FileHash -LiteralPath $keyPath -Algorithm SHA256).Hash -ne $sha) {
    throw 'The keyfile read back from the USB drive differs; aborting.'
  }

  $bitlockerId = $null
  if ($UseBitLocker) {
    Write-Host 'Adding a BitLocker StartupKey protector stored on the USB drive...'
    try {
      $bitlockerId = Add-UsbKeyBitLockerProtector -UsbRoot $root
    } catch {
      throw ('USB was formatted and key written, but BitLocker setup failed: ' + $_.Exception.Message)
    }
  } else {
    $status = Get-UsbKeyBitLockerStatus
    if ($status -and ($status -match 'Protection On')) {
      Write-Host 'Note: BitLocker is enabled on the system drive. Re-run with -UseBitLocker to add the USB StartupKey protector (disk unlock).' -ForegroundColor Yellow
    }
  }

  Protect-UsbKeyDataDir
  $config = [pscustomobject]@{
    Version                 = 1
    Platform                = 'windows'
    VolumeSerial            = [string]$logical.VolumeSerialNumber
    VolumeLabel             = 'USBKEY'
    KeyFile                 = '/usbkey.key'
    LogFile                 = '/usbkey.log'
    KeySha256               = [string]$sha
    DiskNumber              = [int]$disk.Number
    DiskSerial              = [string]$disk.SerialNumber
    BitLockerVolume         = [string]$env:SystemDrive
    BitLockerStartupKeyId   = $bitlockerId
    Created                 = (Get-Date -Format o)
  }
  Save-UsbKeyConfig -Config $config
  Protect-UsbKeyDataDir

  Start-ScheduledTask -TaskName 'usbkey-watch' -ErrorAction SilentlyContinue
  # Give the watcher a moment to log the initial INSERTED line.
  Start-Sleep -Seconds 2

  Write-Host ''
  Write-Host 'USB KEY ENABLED (WINDOWS PROFILE).'
  Write-Host '  - Drive root :' $root
  Write-Host '  - Key file   :' (Join-Path $root 'usbkey.key')
  Write-Host '  - Log file   :' (Join-Path $root 'usbkey.log')
  if ($bitlockerId) {
    Write-Host '  - BitLocker  : StartupKey protector added (ID' $bitlockerId ').'
    Write-Host '    If a TPM protector is also present, the PC can still boot without the USB; remove the TPM protector manually only if you have the recovery key saved.'
  } else {
    Write-Host '  - BitLocker  : no USB StartupKey protector was added (pass -UseBitLocker to enable disk unlock).'
  }
  Write-Host '  - Removal locks the desktop continuously until the USB key is inserted again.'
  Write-Host '  - After a removal, the next boot asks for your Windows password once (autologin disabled for that boot); after a password login with the key inserted, autologin is restored.'
  Write-Host '  - Insertions/removals are logged in <USB>:\usbkey.log and in the Application event log (source usbkey).'
  Write-Host '  - Keep your BitLocker recovery key and a way to log in as administrator; do not lose the USB drive.'
}

function Invoke-Status {
  $config = Read-UsbKeyConfig
  if (-not $config) {
    Write-Host 'usbkey (Windows profile): not configured (run .\usbkey.ps1 enroll).'
    return
  }
  $drive = Find-UsbKeyDrive -Config $config
  Write-Host 'Profile      : Windows (separate from Arch Linux)'
  Write-Host 'USB key UUID :' $config.VolumeSerial
  Write-Host 'Key file     :' $config.KeyFile
  Write-Host 'Key SHA-256  :' $config.KeySha256
  if ($drive) {
    Write-Host 'USB key now  : INSERTED and verified (drive' $drive.DeviceID ')'
  } else {
    Write-Host 'USB key now  : not present / not verified'
  }
  $keyState = Get-UsbKeyState 'key-state'
  if (-not $keyState) { $keyState = 'unknown' }
  Write-Host 'Key state    :' $keyState
  if (Test-UsbKeyPasswordPending) {
    Write-Host 'Next boot    : user password required (USB key was removed)'
  } else {
    Write-Host 'Next boot    : autologin allowed (when the USB key is inserted)'
  }
  $backup = 'no'
  if (Test-Path -LiteralPath (Get-UsbKeyPaths).AutologonBackupFile) { $backup = 'yes (temporarily disabled)' }
  Write-Host 'Autologon bak: ' $backup
  if ($config.BitLockerStartupKeyId) {
    Write-Host 'BitLocker    : StartupKey protector ID' $config.BitLockerStartupKeyId
    $blv = Get-UsbKeyBitLockerVolume -Volume $config.BitLockerVolume
    if ($blv) {
      Write-Host '               ProtectionStatus=' ([string]$blv.ProtectionStatus) 'VolumeStatus=' ([string]$blv.VolumeStatus)
      $hasTpm = @($blv.KeyProtector | Where-Object { [string]$_.KeyProtectorType -eq 'Tpm' }).Count -gt 0
      if ($hasTpm) {
        Write-Host '               Warning: a TPM protector is also present; BitLocker may boot without the USB key.'
      }
    }
  } else {
    Write-Host 'BitLocker    : no USB StartupKey protector recorded'
  }
  Write-Host 'Data dir     :' (Get-UsbKeyPaths).Root
  Write-Host 'System log   :' (Get-UsbKeyPaths).SystemLogFile
  foreach ($task in @('usbkey-pre', 'usbkey-watch', 'usbkey-first-login', 'usbkey-user-agent')) {
    $t = Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
    if ($t) {
      Write-Host ('Task ' + $task + ' : ' + [string]$t.State)
    } else {
      Write-Host ('Task ' + $task + ' : MISSING (run windows\install.ps1)')
    }
  }
}

function Invoke-Repair {
  Protect-UsbKeyDataDir
  foreach ($name in @('usbkey-pre', 'usbkey-watch', 'usbkey-first-login', 'usbkey-user-agent')) {
    $t = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if (-not $t) {
      throw ('Scheduled task ' + $name + ' is missing; run windows\install.ps1 to reinstall tasks.')
    }
  }
  if (Test-Path -LiteralPath (Get-UsbKeyPaths).ConfigPath) {
    Start-ScheduledTask -TaskName 'usbkey-watch' -ErrorAction SilentlyContinue
  }
  Write-Host 'usbkey (Windows profile) repaired.'
}

function Invoke-Disable {
  $config = Read-UsbKeyConfig
  if (-not $config) {
    Write-Host 'usbkey (Windows profile) is not configured.'
    return
  }
  if (-not $Force) {
    $confirm = Read-Host 'Disable usbkey on Windows and remove its configuration? Type YES to continue'
    if ($confirm -ne 'YES') {
      Write-Host 'Cancelled.'
      return
    }
  }
  $paths = Get-UsbKeyPaths
  if ($config.BitLockerStartupKeyId) {
    Remove-UsbKeyBitLockerProtector -Id ([string]$config.BitLockerStartupKeyId)
  }
  if (Test-Path -LiteralPath $paths.AutologonBackupFile) {
    [void](Restore-UsbKeyAutologon)
  }
  foreach ($name in @('usbkey-pre', 'usbkey-watch', 'usbkey-first-login', 'usbkey-user-agent')) {
    try { Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue } catch { }
    try { Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue } catch { }
  }
  if (Test-Path -LiteralPath $paths.Root) {
    Remove-Item -LiteralPath $paths.Root -Recurse -Force
  }
  Write-Host 'usbkey (Windows profile) disabled. The USB drive itself was not erased.'
}

try {
  switch ($Command.ToLowerInvariant()) {
    'enroll'  { Assert-Admin; Invoke-Enroll }
    'status'  { Invoke-Status }
    'repair'  { Assert-Admin; Invoke-Repair }
    'disable' { Assert-Admin; Invoke-Disable }
    'help'    { Show-Usage }
    '-h'      { Show-Usage }
    '--help'  { Show-Usage }
    default   { Show-Usage; exit 2 }
  }
} catch {
  Write-Host ('usbkey: ' + $_.Exception.Message) -ForegroundColor Red
  exit 1
}
