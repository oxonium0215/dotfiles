<#
.SYNOPSIS
  Create a copy-on-write git worktree and register it as a bb environment.

.DESCRIPTION
  On a ReFS volume (the Dev Drive) git-twig creates a worktree by block-cloning
  every tracked file, so the worktree costs ~0 bytes on disk instead of the full
  tracked content. Measured on this host: a 1,024 MB worktree wrote 0 MB with
  `git twig new` versus 864 MB with `git worktree add`.

  Below -MinSizeMB the twig verification pass costs more wall time than the
  copy it saves, so plain `git worktree add` is used instead.

  The environment is created through `bb environment create --inputs {"path":...}`
  (project-checkout provider), which is verified to accept an arbitrary existing
  checkout such as a twig worktree.

.PARAMETER Repo
  Path inside the primary checkout of the repository.

.PARAMETER Branch
  Branch name for the new worktree.

.PARAMETER Base
  Commit-ish to start from. Default HEAD.

.PARAMETER Project
  bb project id or exact name. Auto-detected from the repository path when omitted.

.PARAMETER MinSizeMB
  Tracked content at or above this size uses copy-on-write. Default 50.

.PARAMETER Destination
  Worktree path. Defaults to a sibling directory "<repo>.<branch>".

.PARAMETER UseGit
  Always use plain `git worktree add` (full copy).

.PARAMETER Force
  Always use copy-on-write, even below -MinSizeMB.

.PARAMETER Spawn
  Spawn a bb thread in the new environment. Requires -PromptFile.

.PARAMETER DryRun
  Print the plan without creating anything.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Repo,
    [Parameter(Mandatory = $true)][string]$Branch,
    [string]$Base = 'HEAD',
    [string]$Project,
    [int]$MinSizeMB = 50,
    [string]$Destination,
    [string]$Name,
    [switch]$UseGit,
    [switch]$Force,
    [switch]$Spawn,
    [string]$PromptFile,
    [string]$Provider = 'commandcode-api',
    [string]$Model = 'deepseek/deepseek-v4.1-flash',
    [string]$ReasoningLevel = 'max',
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

# --------------------------------------------------------------------------- utils
function Quote-Arg([string]$a) {
    if ($null -eq $a) { return '""' }
    if ($a -eq '') { return '""' }
    if ($a -notmatch '[\s"]') { return $a }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $bs = 0
    foreach ($ch in $a.ToCharArray()) {
        if ($ch -eq '\') { $bs++; continue }
        if ($ch -eq '"') { [void]$sb.Append('\' * (2 * $bs + 1)); [void]$sb.Append('"'); $bs = 0; continue }
        if ($bs -gt 0) { [void]$sb.Append('\' * $bs); $bs = 0 }
        [void]$sb.Append($ch)
    }
    if ($bs -gt 0) { [void]$sb.Append('\' * (2 * $bs)) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Invoke-Bb {
    param([string[]]$Arguments, [switch]$AllowFail)
    $bbCmd = (Get-Command bb -ErrorAction Stop).Source
    $entry = Join-Path (Split-Path $bbCmd -Parent) 'bb'
    $node = (Get-Command node -ErrorAction Stop).Source
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $node
    $psi.Arguments = (($entry) + ' ' + (($Arguments | ForEach-Object { Quote-Arg $_ }) -join ' '))
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $stdout = $p.StandardOutput.ReadToEnd()
    $stderr = $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    if ($p.ExitCode -ne 0 -and -not $AllowFail) {
        throw "bb $($Arguments[0..1] -join ' ') failed (exit $($p.ExitCode)): $stderr $stdout"
    }
    return [pscustomobject]@{ exit = $p.ExitCode; out = $stdout; err = $stderr }
}

# --------------------------------------------------------------------------- resolve repo
$repoRoot = (& git -C $Repo rev-parse --show-toplevel 2>$null)
if (-not $repoRoot) { throw "not a git repository: $Repo" }
$repoRoot = (Resolve-Path $repoRoot).Path
$repoName = Split-Path $repoRoot -Leaf

if (-not $Destination) { $Destination = Join-Path (Split-Path $repoRoot -Parent) "$repoName.$Branch" }
if (Test-Path $Destination) { throw "destination already exists: $Destination" }

# --------------------------------------------------------------------------- tracked size (from the object DB, no worktree stat)
$idx = & git -C $repoRoot ls-files -s -z
if ($LASTEXITCODE -ne 0) { throw "git ls-files failed in $repoRoot" }
$entries = ($idx -join '') -split "`0" | Where-Object { $_ }
$blobs = @()
foreach ($e in $entries) {
    $tab = $e.IndexOf("`t")
    $meta = $e.Substring(0, $tab)          # "<mode> <sha> <stage>"
    $parts = $meta -split ' '
    if ($parts[1]) { $blobs += $parts[1] }
}
$sizeBytes = 0
if ($blobs.Count -gt 0) {
    $check = ($blobs -join "`n") | & git -C $repoRoot cat-file --batch-check
    foreach ($line in $check) {
        $f = $line -split ' '
        if ($f.Length -ge 3 -and $f[1] -eq 'blob') { $sizeBytes += [int64]$f[2] }
    }
}
$sizeMB = [math]::Round($sizeBytes / 1MB, 1)

# --------------------------------------------------------------------------- decide method
$method = 'git'
if ($Force) { $method = 'twig' }
elseif ($UseGit) { $method = 'git' }
elseif ($sizeMB -ge $MinSizeMB) { $method = 'twig' }

# --------------------------------------------------------------------------- project
$projectId = $null
$projJson = (Invoke-Bb -Arguments @('project', 'list', '--json')).out
$projects = $projJson | ConvertFrom-Json
if ($Project) {
    $hit = $projects | Where-Object { $_.id -eq $Project -or $_.name -eq $Project } | Select-Object -First 1
    if (-not $hit) { throw "project not found: $Project" }
    $projectId = $hit.id
}
else {
    $norm = ($repoRoot -replace '\\', '\').ToLowerInvariant()
    $hit = $projects | Where-Object {
        $_.sources | Where-Object { $_.path -and (($_.path -replace '\\', '\').ToLowerInvariant()) -eq $norm }
    } | Select-Object -First 1
    if (-not $hit) {
        $names = ($projects | ForEach-Object { "$($_.name) ($($_.id))" }) -join ', '
        throw "no bb project points at $repoRoot; pass -Project. Candidates: $names"
    }
    $projectId = $hit.id
}
if (-not $Name) { $Name = "$repoName @ $Branch" }

# --------------------------------------------------------------------------- plan
Write-Host ""
Write-Host "repo      : $repoRoot"
Write-Host "branch    : $Branch  (base $Base)"
Write-Host "tracked   : $sizeMB MB / $($blobs.Count) files"
Write-Host "method    : $(if ($method -eq 'twig') { "git twig new (copy-on-write, >= $MinSizeMB MB)" } else { 'git worktree add (full copy)' })"
Write-Host "worktree  : $Destination"
Write-Host "project   : $projectId"
Write-Host "env name  : $Name"
Write-Host ""

if ($DryRun) { Write-Host 'dry run: nothing created'; return }

# --------------------------------------------------------------------------- create worktree
$sw = [Diagnostics.Stopwatch]::StartNew()
if ($method -eq 'twig') {
    & git -C $repoRoot twig new -b $Branch $Destination $Base
    if ($LASTEXITCODE -ne 0) { throw "git twig new failed ($LASTEXITCODE)" }
} else {
    & git -C $repoRoot worktree add $Destination -b $Branch $Base
    if ($LASTEXITCODE -ne 0) { throw "git worktree add failed ($LASTEXITCODE)" }
}
$sw.Stop()
Write-Host "worktree created in $($sw.ElapsedMilliseconds) ms"

# --------------------------------------------------------------------------- create environment
$inputs = @{ path = $Destination } | ConvertTo-Json -Compress
$r = Invoke-Bb -Arguments @('environment', 'create', '--project', $projectId, '--provider', 'project-checkout', '--inputs', $inputs, '--name', $Name, '--json')
$envObj = $r.out | ConvertFrom-Json
Write-Host "environment $($envObj.id) created (status $($envObj.status))"

# --------------------------------------------------------------------------- next step
$spawnCmd = "bb thread spawn --parent-self --project $projectId --environment $($envObj.id) --provider $Provider --model $Model --reasoning-level $ReasoningLevel --title `"$Branch`""
Write-Host ""
Write-Host "start a thread in it:"
Write-Host "  $spawnCmd --prompt-file <file>"

if ($Spawn) {
    if (-not $PromptFile) { throw '-Spawn requires -PromptFile' }
    $r2 = Invoke-Bb -Arguments @('thread', 'spawn', '--parent-self', '--project', $projectId, '--environment', $envObj.id, '--provider', $Provider, '--model', $Model, '--reasoning-level', $ReasoningLevel, '--title', $Branch, '--prompt-file', $PromptFile) -AllowFail
    if ($r2.exit -ne 0) { throw "thread spawn failed: $($r2.err) $($r2.out)" }
    Write-Host $r2.out
}

[pscustomobject]@{
    worktree = $Destination
    method   = $method
    trackedMB = $sizeMB
    elapsedMs = $sw.ElapsedMilliseconds
    projectId = $projectId
    environmentId = $envObj.id
}
