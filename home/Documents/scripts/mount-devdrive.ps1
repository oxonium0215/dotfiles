# Attaches the Dev Drive VHD (idempotent, retries).
# Called by the 'DevDrive VHD mount' scheduled task at logon, and by setup-devdrive.ps1.
# Managed by chezmoi. Requires elevation to actually attach the disk.
param(
    [string]$VhdPath = 'C:\DevDrive\devdrive.vhdx',
    [string]$Letter  = 'G'
)

$log = Join-Path $env:TEMP 'devdrive-mount.log'
function Say($m) { Add-Content -Path $log -Value ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m) }

if (-not (Test-Path $VhdPath)) { Say "vhd missing: $VhdPath"; exit 1 }

for ($i = 1; $i -le 15; $i++) {
    try {
        if (Get-Volume -DriveLetter $Letter -ErrorAction SilentlyContinue) { Say "already mounted as ${Letter}:"; exit 0 }

        $attached = Get-Disk -ErrorAction SilentlyContinue | Where-Object { $_.Location -like '*devdrive.vhdx*' }
        if (-not $attached) {
            Mount-VHD -Path $VhdPath -ErrorAction Stop | Out-Null
            Say "attached $VhdPath (attempt $i)"
            Start-Sleep -Milliseconds 800
            $attached = Get-Disk -ErrorAction SilentlyContinue | Where-Object { $_.Location -like '*devdrive.vhdx*' }
        }
        if ($attached -and $attached.OperationalStatus -ne 'Online') {
            $attached | Set-Disk -IsOffline $false -ErrorAction SilentlyContinue
            Say "brought disk $($attached.Number) online (attempt $i)"
        }
        if ($attached) {
            $part = Get-Partition -DiskNumber $attached.Number -ErrorAction SilentlyContinue |
                Where-Object { $_.Type -eq 'Basic' } | Select-Object -First 1
            if ($part -and $part.DriveLetter -ne $Letter) {
                Set-Partition -DiskNumber $attached.Number -PartitionNumber $part.PartitionNumber -NewDriveLetter $Letter -ErrorAction SilentlyContinue
                Say "assigned ${Letter}: (attempt $i)"
            }
        }
        if (Get-Volume -DriveLetter $Letter -ErrorAction SilentlyContinue) { Say "ready as ${Letter}: (attempt $i)"; exit 0 }
    }
    catch { Say "attempt $i failed: $($_.Exception.Message)" }
    Start-Sleep -Seconds 2
}
Say 'gave up after 15 attempts'
exit 1
