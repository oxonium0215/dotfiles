# Creates (first run only) and maintains the ReFS Dev Drive that hosts repositories
# and agent worktrees on this machine.
#
# Why: the drive is a VHDX so it can be resized or moved without repartitioning C:.
# Windows does not re-attach a VHD at boot, so this script also registers a logon
# task that mounts it (see mount-devdrive.ps1).
#
# Idempotent: every step checks the current state first. Must run elevated.
#
# Managed by chezmoi. Invoked by run_after_27-setup-devdrive.ps1.tmpl, which
# elevates once when the drive is missing.
param(
    [string]$VhdPath  = 'C:\DevDrive\devdrive.vhdx',
    [int]   $SizeGB   = 150,
    [string]$Letter   = 'G',
    [string]$Label    = 'Dev',
    [string]$TaskName = 'DevDrive VHD mount',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$log = Join-Path $env:TEMP 'devdrive-setup.log'
function Say($m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    Add-Content -Path $log -Value $line
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Say 'ERROR: setup-devdrive.ps1 must run elevated'; exit 1 }

if ((Get-PSDrive -Name ([char]$Letter) -ErrorAction SilentlyContinue) -and -not $Force) {
    Say "${Letter}: already exists; nothing to create"
}

# 1) the VHDX
New-Item -ItemType Directory -Force -Path (Split-Path $VhdPath) | Out-Null
if (-not (Test-Path $VhdPath)) {
    New-VHD -Path $VhdPath -SizeBytes ($SizeGB * 1GB) -Dynamic | Out-Null
    Say "created dynamic VHDX $VhdPath (${SizeGB}GB max)"
}

# 2) partition + ReFS + Dev Drive designation
$mountScript = Join-Path $PSScriptRoot 'mount-devdrive.ps1'
& $mountScript -VhdPath $VhdPath -Letter $Letter
if (-not (Get-Volume -DriveLetter $Letter -ErrorAction SilentlyContinue)) { Say 'ERROR: volume did not come up'; exit 1 }

$disk = Get-Disk | Where-Object { $_.Location -like '*devdrive.vhdx*' } | Select-Object -First 1
if ($disk.PartitionStyle -eq 'RAW') {
    Initialize-Disk -Number $disk.Number -PartitionStyle GPT | Out-Null
    New-Partition -DiskNumber $disk.Number -UseMaximumSize -DriveLetter $Letter | Out-Null
    Say 'initialized GPT and created the partition'
}
$vol = Get-Volume -DriveLetter $Letter
if ($vol.FileSystem -ne 'ReFS') {
    Format-Volume -DriveLetter $Letter -FileSystem ReFS -NewFileSystemLabel $Label -DevDrive -Confirm:$false | Out-Null
    Say "formatted ${Letter}: as ReFS ($Label)"
}

# Dev Drive support is a machine-level toggle; trust marks the volume itself.
& fsutil devdrv enable /allowAv | Out-Null
& fsutil devdrv trust "${Letter}:" | Out-Null
$state = (fsutil devdrv query "${Letter}:" 2>&1) -join ' / '
Say "devdrv state: $state"

# 3) re-attach the VHD at logon (a VHD is not attached automatically after a reboot)
$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -VhdPath "{1}" -Letter {2}' -f $mountScript, $VhdPath, $Letter)
$trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$trigger.Delay = 'PT10S'
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -RunLevel Highest -LogonType Interactive
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
Say "registered scheduled task '$TaskName' (at logon, highest privileges, 10s delay)"

$vol = Get-Volume -DriveLetter $Letter
Say ("ready: {0}: {1} {2}, {3} GB free" -f $Letter, $vol.FileSystem, $vol.FileSystemLabel, [math]::Round($vol.SizeRemaining / 1GB, 1))
