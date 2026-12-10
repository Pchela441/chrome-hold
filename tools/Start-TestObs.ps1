$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path $PSScriptRoot -Parent
$binaryDirectory = Join-Path $projectRoot '.runtime/obs/bin/64bit'
$exePath = Join-Path $binaryDirectory 'obs64.exe'
if (-not (Test-Path -LiteralPath $exePath)) { throw 'Run tools/New-TestEnvironment.ps1 first.' }
if (Get-Process obs64 -ErrorAction SilentlyContinue) { throw 'OBS is already running.' }
Start-Process -FilePath $exePath -WorkingDirectory $binaryDirectory -ArgumentList '--portable','--profile','HoldTest','--collection','HoldTest','--disable-updater'
