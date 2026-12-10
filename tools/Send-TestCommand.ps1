[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Command,
    [string]$SnapshotLabel
)
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path $PSScriptRoot -Parent
$commandPath = Join-Path $projectRoot '.runtime/obs-command.txt'
$resultPath = Join-Path $projectRoot '.runtime/obs-command-result.txt'
$artifactPath = Join-Path $projectRoot 'artifacts'
if ($SnapshotLabel -and ($Command -notin @('hold','screenshot') -or $SnapshotLabel -notmatch '^[A-Za-z0-9._-]+$')) {
    throw 'Snapshots require hold/screenshot and a simple filename label.'
}
$before = @(Get-ChildItem -LiteralPath $artifactPath -Filter '*.png' | ForEach-Object FullName)
$id = [DateTime]::UtcNow.Ticks.ToString()
[IO.File]::WriteAllText($commandPath, "$id $Command", (New-Object System.Text.UTF8Encoding($false)))
$deadline = [DateTime]::UtcNow.AddSeconds(12)
do {
    if (Test-Path -LiteralPath $resultPath) {
        $ack = [IO.File]::ReadAllText($resultPath)
        if ($ack.StartsWith("$id ")) {
            if ($ack -notmatch '^\d+ \w+ OK ') { throw $ack }
            Write-Output $ack
            break
        }
    }
    Start-Sleep -Milliseconds 100
} while ([DateTime]::UtcNow -lt $deadline)
if (-not $ack -or -not $ack.StartsWith("$id ")) { throw 'OBS driver ACK timeout.' }
if ($SnapshotLabel) {
    $snapshot = $null
    do {
        $candidate = Get-ChildItem -LiteralPath $artifactPath -Filter '*.png' |
            Where-Object FullName -NotIn $before | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($candidate) {
            try {
                $bytes = [IO.File]::ReadAllBytes($candidate.FullName)
                if ($bytes.Length -ge 12 -and [BitConverter]::ToString($bytes, $bytes.Length-8) -eq '49-45-4E-44-AE-42-60-82') {
                    $snapshot = $candidate.FullName; break
                }
            } catch { }
        }
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $deadline)
    if (-not $snapshot) { throw 'Source PNG timeout.' }
    $finalPath = Join-Path $artifactPath 'final'
    New-Item -ItemType Directory -Force $finalPath | Out-Null
    $destination = Join-Path $finalPath "$SnapshotLabel.png"
    Copy-Item -LiteralPath $snapshot -Destination $destination -Force
    Write-Output "PNG: $destination"
}
