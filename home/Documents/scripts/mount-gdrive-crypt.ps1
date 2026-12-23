# Mounts the rclone crypt remote for Google Drive (idempotent, retries).
# Called by the Startup shortcut at logon and by run_onchange_after_29-setup-rclone-mount.ps1.
# Managed by chezmoi. Needs rclone and WinFsp, but no elevation.
param(
    [string]$Remote   = 'gdrive-crypt:',
    [string]$Letter   = 'X',
    [string]$LogFile  = (Join-Path $env:TEMP 'rclone-gdrive.log'),
    [int]$Attempts    = 6
)

$log = Join-Path $env:TEMP 'rclone-gdrive-mount.log'
function Say($m) { Add-Content -Path $log -Value ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m) }

function Find-RcloneBinary {
    $cmd = Get-Command rclone -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source
    if ($cmd) { return $cmd }

    $candidates = @(
        "$env:LOCALAPPDATA\com.rclone.ui\bin\rclone.exe",
        "$env:LOCALAPPDATA\Microsoft\WinGet\Links\rclone.exe"
    )
    foreach ($p in $candidates) {
        if (Test-Path $p) { return $p }
    }

    $pkgRoot = "$env:LOCALAPPDATA\Microsoft\WinGet\Packages"
    if (Test-Path $pkgRoot) {
        $pkgDirs = Get-ChildItem -Path $pkgRoot -Directory -Filter 'Rclone.Rclone*' -ErrorAction SilentlyContinue
        foreach ($dir in $pkgDirs) {
            $exe = Get-ChildItem -Path $dir.FullName -Filter 'rclone.exe' -Recurse -ErrorAction SilentlyContinue |
                Select-Object -First 1 -ExpandProperty FullName
            if ($exe) { return $exe }
        }
    }

    return $null
}

$conf = Join-Path $env:APPDATA 'rclone\rclone.conf'
if (-not (Test-Path $conf)) {
    Say "rclone config missing ($conf); nothing to mount yet"
    exit 0
}

if (Test-Path "${Letter}:\") {
    Say "already mounted as ${Letter}:"
    exit 0
}

$rclone = Find-RcloneBinary
if (-not $rclone) {
    Say 'rclone binary not found; install Rclone.Rclone'
    exit 1
}
Say "using rclone: $rclone"

$argList = @(
    'mount', $Remote, "${Letter}:"
    '--vfs-cache-mode', 'full'
    '--vfs-cache-max-size', '20G'
    '--vfs-cache-min-free-space', '5G'
    '--vfs-read-chunk-size', '32M'
    '--vfs-read-chunk-size-limit', 'off'
    '--vfs-read-ahead', '128M'
    '--network-mode'
    '--volname', 'gdrive-crypt'
    '--log-file', $LogFile
    '--log-level', 'NOTICE'
)

for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
    try {
        $proc = Start-Process -FilePath $rclone -ArgumentList $argList -WindowStyle Hidden -PassThru
    }
    catch {
        Say "attempt $attempt failed to start: $($_.Exception.Message)"
        Start-Sleep -Seconds 5
        continue
    }
    Say "started rclone (pid $($proc.Id), attempt $attempt)"

    $mounted = $false
    for ($i = 1; $i -le 20; $i++) {
        Start-Sleep -Seconds 1
        if (Test-Path "${Letter}:\") { $mounted = $true; break }
        if ($proc.HasExited) { break }
    }

    if ($mounted) {
        Say "ready as ${Letter}: (attempt $attempt)"
        exit 0
    }

    if (-not $proc.HasExited) {
        Say "no ${Letter}: after 20s (attempt $attempt); stopping pid $($proc.Id)"
        try { Stop-Process -Id $proc.Id -Force -ErrorAction Stop } catch { }
    }
    else {
        Say "rclone exited early with code $($proc.ExitCode) (attempt $attempt)"
    }

    if ($attempt -lt $Attempts) { Start-Sleep -Seconds 5 }
}

Say "gave up after $Attempts attempts"
exit 1
