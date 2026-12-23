<#
.SYNOPSIS
  Adds Windows Defender exclusions for developer paths on this machine.

.DESCRIPTION
  Managed by chezmoi (Documents/scripts/setup-defender-exclusions.ps1).
  chezmoi apply does NOT run this automatically because it requires an elevated
  session; run it manually from an administrator PowerShell, or let the agent
  launch it with a UAC prompt.

  Rationale: real-time scanning of large dependency trees (mise installs, pnpm
  store, agent worktrees) is the dominant cost of file-heavy operations such as
  package installs and builds on Windows.

  Writes a log next to the user's TEMP so a non-elevated session can read the
  result.
#>
[CmdletBinding()]
param(
    [string[]]$ExtraPath
)

$ErrorActionPreference = 'Stop'

$paths = @(
    (Join-Path $env:USERPROFILE 'ghq')
    (Join-Path $env:USERPROFILE '.local\share\mise\installs')
    # shims are 240 KB copies of the mise binary that are re-scanned on every
    # invocation, so excluding them removes part of the ~115 ms shim overhead.
    (Join-Path $env:USERPROFILE '.local\share\mise\shims')
    (Join-Path $env:USERPROFILE '.local\share\pnpm')
    (Join-Path $env:USERPROFILE 'AppData\Local\pnpm')
    (Join-Path $env:USERPROFILE '.bb')
    (Join-Path $env:USERPROFILE '.dsh')
    (Join-Path $env:USERPROFILE 'AppData\Local\hermes')
    (Join-Path $env:USERPROFILE 'AppData\Local\uv')
) + $ExtraPath

# mise itself lives in the winget package directory and is executed on every
# shim call, so exclude that too when present.
$winGetMise = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages') -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like 'jdx.mise*' } |
    Select-Object -ExpandProperty FullName
if ($winGetMise) { $paths += $winGetMise }

$log = Join-Path $env:TEMP 'defender-exclusions.log'
$lines = @()

$existing = (Get-MpPreference).ExclusionPath
$lines += "existing count: $($existing.Count)"

foreach ($p in $paths) {
    if (-not $p) { continue }
    if (-not (Test-Path $p)) {
        $lines += "skip (missing): $p"
        continue
    }
    if ($existing -contains $p) {
        $lines += "already: $p"
        continue
    }
    try {
        Add-MpPreference -ExclusionPath $p
        $lines += "added: $p"
    }
    catch {
        $lines += "FAILED: $p -> $($_.Exception.Message)"
    }
}

$lines += '--- final ExclusionPath ---'
$lines += (Get-MpPreference).ExclusionPath
$lines | Set-Content -Path $log -Encoding utf8
$lines | ForEach-Object { Write-Output $_ }
