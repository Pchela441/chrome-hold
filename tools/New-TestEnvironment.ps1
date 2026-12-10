[CmdletBinding()]
param([string] $ObsRoot = 'C:/Program Files (x86)/Steam/steamapps/common/OBS Studio')
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path $PSScriptRoot -Parent
$runtimeRoot = Join-Path $projectRoot '.runtime/obs'
if (Get-Process obs64 -ErrorAction SilentlyContinue) { throw 'Close OBS before creating the test environment.' }
if (-not (Test-Path "$ObsRoot/bin/64bit/obs64.exe")) { throw 'Pass the existing OBS installation with -ObsRoot.' }
New-Item -ItemType Directory -Force $runtimeRoot | Out-Null
foreach ($directory in @('bin', 'data', 'core', 'obs-plugins')) {
    $sourceDirectory = Join-Path $ObsRoot $directory
    if ((Test-Path $sourceDirectory) -and -not (Test-Path (Join-Path $runtimeRoot $directory))) {
        Copy-Item -LiteralPath $sourceDirectory -Destination $runtimeRoot -Recurse
    }
}
New-Item -ItemType File -Force "$runtimeRoot/portable_mode.txt" | Out-Null
$configRoot = "$runtimeRoot/config/obs-studio"
$profilePath = "$configRoot/basic/profiles/HoldTest"
$scenePath = "$configRoot/basic/scenes/HoldTest.json"
if (Test-Path $scenePath) { throw 'Test scene already exists. This tool does not overwrite an existing test configuration.' }
New-Item -ItemType Directory -Force $profilePath,"$configRoot/basic/scenes","$projectRoot/artifacts" | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)
$userIni = @'
[General]
FirstRun=true
LastVersion=553648385
[Basic]
ConfigOnNewProfile=false
Profile=HoldTest
ProfileDir=HoldTest
SceneCollection=HoldTest
SceneCollectionFile=HoldTest
'@
[IO.File]::WriteAllText("$configRoot/user.ini", $userIni, $utf8)
[IO.File]::WriteAllText("$configRoot/global.ini", "[General]`nFirstRun=true`n", $utf8)
$outputPath = "$projectRoot/artifacts".Replace('\', '/')
$profileIni = @"
[General]
Name=HoldTest
[Video]
BaseCX=1920
BaseCY=1080
OutputCX=1920
OutputCY=1080
FPSType=0
FPSCommon=30
ColorFormat=NV12
ColorSpace=709
ColorRange=Partial
[Output]
Mode=Simple
FilenameFormatting=hold-test-%CCYY-%MM-%DD-%hh-%mm-%ss
[SimpleOutput]
FilePath=$outputPath
RecFormat2=mkv
RecQuality=Small
RecEncoder=x264
[Audio]
SampleRate=48000
ChannelSetup=Stereo
"@
[IO.File]::WriteAllText("$profilePath/basic.ini", $profileIni, $utf8)
$capture = @{
    name = 'Hold Test Chrome'; id = 'window_capture'; versioned_id = 'window_capture'
    uuid = [guid]::NewGuid().ToString(); enabled = $true; flags = 0
    settings = @{window = 'Example Domain - Google Chrome:Chrome_WidgetWin_1:chrome.exe'; priority = 1; method = 2; cursor = $false; client_area = $false; force_sdr = $true; capture_audio = $false}
    filters = @(@{name = 'Chrome Hold'; id = 'chrome_hold_filter_v1'; versioned_id = 'chrome_hold_filter_v1'; enabled = $true; settings = @{}})
}
$scene = @{
    name = 'Hold Test'; id = 'scene'; versioned_id = 'scene'; uuid = [guid]::NewGuid().ToString()
    settings = @{id_counter = 1; items = @(@{name = $capture.name; source_uuid = $capture.uuid; visible = $true; locked = $true; id = 1; pos = @{x = 0.0; y = 0.0}; scale = @{x = 1.0; y = 1.0}; rot = 0.0; align = 5; bounds_type = 0; bounds_align = 0; bounds = @{x = 0.0; y = 0.0}; crop_left = 0; crop_top = 0; crop_right = 0; crop_bottom = 0; scale_filter = 'disable'; blend_method = 'default'; blend_type = 'normal'})}
}
$collection = @{
    name = 'HoldTest'; current_scene = 'Hold Test'; current_program_scene = 'Hold Test'
    sources = @($capture, $scene); groups = @(); scene_order = @(@{name = 'Hold Test'})
    current_transition = 'Cut'; transitions = @(); transition_duration = 0; quick_transitions = @()
    modules = @{'scripts-tool' = @(@{path = "$projectRoot/scripts/chrome_hold.lua".Replace('\', '/'); settings = @{}})}
    DesktopAudioDevice1 = $null; DesktopAudioDevice2 = $null; AuxAudioDevice1 = $null; AuxAudioDevice2 = $null; AuxAudioDevice3 = $null; AuxAudioDevice4 = $null
    resolution = @{x = 1920; y = 1080}; version = 2
}
[IO.File]::WriteAllText($scenePath, ($collection | ConvertTo-Json -Depth 20), $utf8)
Write-Output "Portable OBS prepared: $runtimeRoot/bin/64bit/obs64.exe"
Write-Output 'Use https://example.com/ in its own ordinary Chrome window before arming.'
