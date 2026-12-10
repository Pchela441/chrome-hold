# SPDX-License-Identifier: GPL-2.0-or-later
[CmdletBinding()]
param(
    [string] $WindowTitle,
    [switch] $NoPicker,
    [switch] $PrepareOnly,
    [string] $ObsRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path $PSScriptRoot -Parent
$runtimeRoot = Join-Path $projectRoot '.runtime/obs'
$configRoot = Join-Path $runtimeRoot 'config/obs-studio'
$recordingsRoot = Join-Path $projectRoot 'recordings'
$utf8 = New-Object Text.UTF8Encoding($false)

function Assert-ObsStopped {
    if (Get-Process obs64 -ErrorAction SilentlyContinue) {
        throw 'Сначала закройте OBS. Конфигурация работающего OBS не изменяется.'
    }
}

function Initialize-WindowReader {
    if ('ChromeHoldWindowReader' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

public sealed class ChromeHoldWindowInfo
{
    public IntPtr Handle { get; set; }
    public uint ProcessId { get; set; }
    public string Title { get; set; }
    public int Width { get; set; }
    public int Height { get; set; }
    public override string ToString() { return Title + "  [" + Width + "x" + Height + "]"; }
}

// Read-only enumeration: no focus, input injection, window mutation or capture.
public static class ChromeHoldWindowReader
{
    [StructLayout(LayoutKind.Sequential)]
    private struct Rect { public int Left, Top, Right, Bottom; }
    private delegate bool EnumCallback(IntPtr window, IntPtr parameter);
    [DllImport("user32", SetLastError = true)]
    private static extern bool EnumWindows(EnumCallback callback, IntPtr parameter);
    [DllImport("user32")] private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32")] private static extern bool IsIconic(IntPtr window);
    [DllImport("user32", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int GetWindowTextLengthW(IntPtr window);
    [DllImport("user32", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int GetWindowTextW(IntPtr window, StringBuilder text, int length);
    [DllImport("user32", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int GetClassNameW(IntPtr window, StringBuilder text, int length);
    [DllImport("user32")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
    [DllImport("kernel32", SetLastError = true)]
    private static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern bool QueryFullProcessImageNameW(IntPtr process, uint flags, StringBuilder text, ref uint length);
    [DllImport("kernel32")] private static extern bool CloseHandle(IntPtr handle);
    [DllImport("dwmapi", EntryPoint = "DwmGetWindowAttribute")]
    private static extern int GetBounds(IntPtr window, int attribute, out Rect bounds, int length);
    [DllImport("dwmapi", EntryPoint = "DwmGetWindowAttribute")]
    private static extern int GetCloaked(IntPtr window, int attribute, out int cloaked, int length);

    public static ChromeHoldWindowInfo[] Enumerate()
    {
        var result = new List<ChromeHoldWindowInfo>();
        EnumCallback callback = delegate(IntPtr window, IntPtr unused)
        {
            if (!IsWindowVisible(window) || IsIconic(window)) return true;
            int cloaked;
            if (GetCloaked(window, 14, out cloaked, sizeof(int)) == 0 && cloaked != 0) return true;
            var className = new StringBuilder(256);
            if (GetClassNameW(window, className, className.Capacity) == 0 ||
                className.ToString() != "Chrome_WidgetWin_1") return true;
            uint pid;
            GetWindowThreadProcessId(window, out pid);
            IntPtr process = OpenProcess(0x1000, false, pid);
            if (process == IntPtr.Zero) return true;
            try
            {
                uint length = 32768;
                var executable = new StringBuilder((int)length);
                if (!QueryFullProcessImageNameW(process, 0, executable, ref length) ||
                    !String.Equals(Path.GetFileName(executable.ToString()), "chrome.exe", StringComparison.OrdinalIgnoreCase))
                    return true;
            }
            finally { CloseHandle(process); }
            int titleLength = GetWindowTextLengthW(window);
            if (titleLength <= 0) return true;
            var title = new StringBuilder(titleLength + 1);
            if (GetWindowTextW(window, title, title.Capacity) == 0) return true;
            if (title.ToString().IndexOf("ChatGPT", StringComparison.OrdinalIgnoreCase) >= 0) return true;
            Rect bounds;
            // DWMWA_EXTENDED_FRAME_BOUNDS returns physical window coordinates.
            if (GetBounds(window, 9, out bounds, Marshal.SizeOf(typeof(Rect))) != 0) return true;
            int width = bounds.Right - bounds.Left, height = bounds.Bottom - bounds.Top;
            if (width <= 0 || height <= 0) return true;
            result.Add(new ChromeHoldWindowInfo { Handle = window, ProcessId = pid,
                Title = title.ToString(), Width = width, Height = height });
            return true;
        };
        if (!EnumWindows(callback, IntPtr.Zero))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "EnumWindows failed");
        GC.KeepAlive(callback);
        return result.ToArray();
    }
}
'@
}

function Get-UniqueChromeWindows {
    $windows = @([ChromeHoldWindowReader]::Enumerate())
    foreach ($window in $windows) {
        $matching = @($windows | Where-Object {
            [string]::Equals($_.Title, $window.Title, [StringComparison]::OrdinalIgnoreCase)
        })
        if ($matching.Count -eq 1) { $window }
    }
}

function Select-ChromeWindow {
    if ($WindowTitle) {
        if ($WindowTitle.IndexOf('ChatGPT', [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            throw 'Нельзя выбрать окно ChatGPT для записи. Выберите отдельное окно Chrome с нужной страницей.'
        }
        $matches = @([ChromeHoldWindowReader]::Enumerate() | Where-Object {
            [string]::Equals($_.Title, $WindowTitle, [StringComparison]::OrdinalIgnoreCase)
        })
        if ($matches.Count -ne 1 -or
            -not [string]::Equals($matches[0].Title, $WindowTitle, [StringComparison]::Ordinal)) {
            throw 'Точный уникальный заголовок Chrome не найден. Откройте нужное отдельное окно и проверьте его заголовок.'
        }
        return $matches[0]
    }
    if ($NoPicker) { throw 'Для -NoPicker обязательно укажите точный -WindowTitle.' }
    if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
        throw 'Запустите Start-ChromeHold.cmd: окно выбора требует PowerShell -STA.'
    }
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $form = New-Object Windows.Forms.Form
    $form.Text = 'Chrome Hold — выбор окна'
    $form.StartPosition = 'CenterScreen'
    $form.ClientSize = New-Object Drawing.Size(840, 360)
    $form.MinimumSize = New-Object Drawing.Size(680, 380)
    $label = New-Object Windows.Forms.Label
    $label.Text = "Откройте нужную страницу в отдельном обычном окне Chrome и выберите его ниже.`r`nСвёрнутые окна и окна с одинаковыми заголовками не показаны. Chrome запускается вами отдельно."
    $label.SetBounds(14, 14, 812, 64)
    $label.Anchor = 'Top,Left,Right'
    $list = New-Object Windows.Forms.ListBox
    $list.SetBounds(14, 82, 812, 216)
    $list.Anchor = 'Top,Bottom,Left,Right'
    $list.HorizontalScrollbar = $true
    $refreshButton = New-Object Windows.Forms.Button
    $refreshButton.Text = 'Обновить'
    $refreshButton.SetBounds(14, 314, 110, 30)
    $refreshButton.Anchor = 'Bottom,Left'
    $startButton = New-Object Windows.Forms.Button
    $startButton.Text = if ($PrepareOnly) { 'Подготовить' } else { 'Запустить OBS' }
    $startButton.SetBounds(556, 314, 146, 30)
    $startButton.Anchor = 'Bottom,Right'
    $cancelButton = New-Object Windows.Forms.Button
    $cancelButton.Text = 'Отмена'
    $cancelButton.SetBounds(716, 314, 110, 30)
    $cancelButton.Anchor = 'Bottom,Right'
    $cancelButton.DialogResult = [Windows.Forms.DialogResult]::Cancel
    $refresh = {
        $list.Items.Clear()
        foreach ($candidate in @(Get-UniqueChromeWindows | Sort-Object Title)) {
            [void]$list.Items.Add($candidate)
        }
        $startButton.Enabled = $list.Items.Count -gt 0
        if ($list.Items.Count -gt 0) { $list.SelectedIndex = 0 }
    }
    $refreshButton.Add_Click($refresh)
    $startButton.Add_Click({
        if ($null -ne $list.SelectedItem) {
            $form.Tag = $list.SelectedItem
            $form.DialogResult = [Windows.Forms.DialogResult]::OK
            $form.Close()
        }
    })
    $form.Controls.AddRange(@($label, $list, $refreshButton, $startButton, $cancelButton))
    $form.AcceptButton = $startButton
    $form.CancelButton = $cancelButton
    try {
        & $refresh
        if ($form.ShowDialog() -eq [Windows.Forms.DialogResult]::OK) { return $form.Tag }
        return $null
    }
    finally { $form.Dispose() }
}

function Write-Utf8IfChanged([string] $Path, [string] $Content) {
    if (-not (Test-Path -LiteralPath $Path) -or [IO.File]::ReadAllText($Path) -cne $Content) {
        [IO.File]::WriteAllText($Path, $Content, $utf8)
    }
}

function Set-IniValue([string] $Path, [string] $Section, [string] $Key, [string] $Value) {
    $lines = New-Object 'Collections.Generic.List[string]'
    if (Test-Path -LiteralPath $Path) {
        foreach ($line in [IO.File]::ReadAllLines($Path)) { $lines.Add($line) }
    }
    $begin = -1
    for ($index = 0; $index -lt $lines.Count; $index++) {
        if ($lines[$index] -match ('^\s*\[' + [regex]::Escape($Section) + '\]\s*$')) {
            $begin = $index; break
        }
    }
    if ($begin -lt 0) {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -ne '') { $lines.Add('') }
        $lines.Add("[$Section]")
        $lines.Add("$Key=$Value")
    } else {
        $end = $begin + 1
        while ($end -lt $lines.Count -and $lines[$end] -notmatch '^\s*\[') { $end++ }
        $found = $false
        for ($index = $begin + 1; $index -lt $end; $index++) {
            if ($lines[$index] -match ('^\s*' + [regex]::Escape($Key) + '\s*=')) {
                $lines[$index] = "$Key=$Value"; $found = $true
            }
        }
        if (-not $found) { $lines.Insert($end, "$Key=$Value") }
    }
    Write-Utf8IfChanged $Path (($lines -join "`r`n") + "`r`n")
}

function Find-ExistingObs {
    $candidates = @()
    if ($ObsRoot) { $candidates += $ObsRoot }
    $candidates += @(
        "$env:ProgramFiles/obs-studio"
        "${env:ProgramFiles(x86)}/obs-studio"
        "${env:ProgramFiles(x86)}/Steam/steamapps/common/OBS Studio"
        "$env:LOCALAPPDATA/Programs/obs-studio"
    )
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $candidate 'bin/64bit/obs64.exe')) {
            return (Resolve-Path -LiteralPath $candidate).ProviderPath
        }
    }
    throw 'Установленный OBS не найден. Укажите его существующую папку параметром -ObsRoot; загрузка ПО не выполняется.'
}

try {
    if (-not [Environment]::Is64BitProcess) { throw 'Требуется 64-разрядный PowerShell.' }
    Assert-ObsStopped
    foreach ($file in @('chrome_hold.lua', 'cursor_overlay.lua', 'win_guard.lua', 'clipboard.lua', 'frontend_helpers.lua')) {
        if (-not (Test-Path -LiteralPath (Join-Path $projectRoot "scripts/$file"))) {
            throw "Отсутствует файл scripts/$file. Восстановите комплект Chrome Hold."
        }
    }
    Initialize-WindowReader
    $selected = Select-ChromeWindow
    if ($null -eq $selected) { Write-Host 'Запуск отменён.'; return }
    $current = @(Get-UniqueChromeWindows | Where-Object {
        $_.Handle -eq $selected.Handle -and $_.ProcessId -eq $selected.ProcessId -and
        [string]::Equals($_.Title, $selected.Title, [StringComparison]::Ordinal)
    })
    if ($current.Count -ne 1) { throw 'Выбранное окно изменилось или закрыто. Выберите его заново.' }
    $selected = $current[0]
    $width = [int]($selected.Width + ($selected.Width % 2))
    $height = [int]($selected.Height + ($selected.Height % 2))
    if ($width -gt 8192 -or $height -gt 8192) { throw 'Прототип поддерживает размер окна не более 8192 пикселей по стороне.' }
    Assert-ObsStopped
    $exePath = Join-Path $runtimeRoot 'bin/64bit/obs64.exe'
    if (-not (Test-Path -LiteralPath $exePath) -or
        -not (Test-Path -LiteralPath (Join-Path $runtimeRoot 'data')) -or
        -not (Test-Path -LiteralPath (Join-Path $runtimeRoot 'core'))) {
        $installedObs = Find-ExistingObs
        if ([string]::Equals([IO.Path]::GetFullPath($installedObs), [IO.Path]::GetFullPath($runtimeRoot), [StringComparison]::OrdinalIgnoreCase)) {
            throw 'Локальная копия OBS неполна. Укажите другую существующую установку через -ObsRoot.'
        }
        [void](New-Item -ItemType Directory -Force -Path $runtimeRoot)
        foreach ($directory in @('bin', 'data', 'core', 'obs-plugins')) {
            $source = Join-Path $installedObs $directory
            $destination = Join-Path $runtimeRoot $directory
            if ((Test-Path -LiteralPath $source) -and -not (Test-Path -LiteralPath $destination)) {
                Copy-Item -LiteralPath $source -Destination $runtimeRoot -Recurse
            }
        }
    }
    if (-not (Test-Path -LiteralPath $exePath)) { throw 'Исполняемый файл portable OBS отсутствует.' }
    $profileRoot = Join-Path $configRoot 'basic/profiles/ChromeHold'
    $sceneRoot = Join-Path $configRoot 'basic/scenes'
    [void](New-Item -ItemType Directory -Force -Path $profileRoot, $sceneRoot, $recordingsRoot)
    $portableMarker = Join-Path $runtimeRoot 'portable_mode.txt'
    if (-not (Test-Path -LiteralPath $portableMarker)) { [IO.File]::WriteAllText($portableMarker, '', $utf8) }
    Assert-ObsStopped

    $userIni = Join-Path $configRoot 'user.ini'
    Set-IniValue $userIni 'General' 'FirstRun' 'true'
    Set-IniValue $userIni 'General' 'HotkeyFocusType' 'NeverDisableHotkeys'
    Set-IniValue $userIni 'Basic' 'ConfigOnNewProfile' 'false'
    # Existing current-profile, scene selection, layout and other preferences
    # remain intact. CLI arguments below select this launch's own profile.
    $globalIni = Join-Path $configRoot 'global.ini'
    if (-not (Test-Path -LiteralPath $globalIni)) {
        Write-Utf8IfChanged $globalIni "[General]`r`nEnableAutoUpdates=false`r`n[Video]`r`nRenderer=Direct3D 11`r`n"
    }
    $profileIni = Join-Path $profileRoot 'basic.ini'
    $outputPath = $recordingsRoot.Replace('\', '/')
    if (-not (Test-Path -LiteralPath $profileIni)) {
        $profileContent = @"
[General]
Name=ChromeHold
[Video]
FPSType=0
FPSCommon=30
ColorFormat=NV12
ColorSpace=709
ColorRange=Partial
ScaleType=bicubic
[Output]
Mode=Simple
FilenameFormatting=ChromeHold-%CCYY-%MM-%DD-%hh-%mm-%ss
[SimpleOutput]
FilePath=$outputPath
RecFormat2=mkv
RecQuality=Small
RecEncoder=x264
[Audio]
SampleRate=48000
ChannelSetup=Stereo
"@
        Write-Utf8IfChanged $profileIni ($profileContent.Replace("`r`n", "`n").Replace("`n", "`r`n") + "`r`n")
    }
    foreach ($entry in @(@('BaseCX', $width), @('BaseCY', $height), @('OutputCX', $width), @('OutputCY', $height))) {
        Set-IniValue $profileIni 'Video' $entry[0] ([string]$entry[1])
    }
    Set-IniValue $profileIni 'SimpleOutput' 'FilePath' $outputPath
    $encodedTitle = $selected.Title.Replace('#', '#22').Replace(':', '#3A')
    $capture = @{
        name = 'Chrome Hold Browser'; id = 'window_capture'; versioned_id = 'window_capture'
        uuid = [guid]::NewGuid().ToString(); enabled = $true; muted = $true; mixers = 0; flags = 0
        settings = @{window = "$($encodedTitle):Chrome_WidgetWin_1:chrome.exe"; priority = 1; method = 2
            cursor = $false; client_area = $false; force_sdr = $true; capture_audio = $false}
        filters = @(@{name = 'Chrome Hold'; id = 'chrome_hold_filter_v1'; versioned_id = 'chrome_hold_filter_v1'
            uuid = [guid]::NewGuid().ToString(); enabled = $true; settings = @{}})
    }
    $scene = @{
        name = 'Chrome Hold'; id = 'scene'; versioned_id = 'scene'; uuid = [guid]::NewGuid().ToString()
        settings = @{id_counter = 1; items = @(@{name = $capture.name; source_uuid = $capture.uuid
            visible = $true; locked = $true; id = 1; pos = @{x = 0.0; y = 0.0}; scale = @{x = 1.0; y = 1.0}
            rot = 0.0; align = 5; bounds_type = 2; bounds_align = 0; bounds_crop = $false
            bounds = @{x = [double]$width; y = [double]$height}
            crop_left = 0; crop_top = 0; crop_right = 0; crop_bottom = 0
            scale_filter = 'bicubic'; blend_method = 'default'; blend_type = 'normal'})}
    }
    $scriptSettings = @{auto_arm = $true
        freeze = @(@{control = $true; alt = $true; key = 'OBS_KEY_8'})
        resume = @(@{control = $true; alt = $true; key = 'OBS_KEY_9'})
        record = @(@{control = $true; alt = $true; key = 'OBS_KEY_0'})}
    $collection = @{
        name = 'ChromeHold'; current_scene = 'Chrome Hold'; current_program_scene = 'Chrome Hold'
        sources = @($capture, $scene); groups = @(); scene_order = @(@{name = 'Chrome Hold'})
        current_transition = 'Cut'; transitions = @(); transition_duration = 0; quick_transitions = @()
        modules = @{'scripts-tool' = @(@{path = (Join-Path $projectRoot 'scripts/chrome_hold.lua').Replace('\', '/')
            settings = $scriptSettings})}
        DesktopAudioDevice1 = $null; DesktopAudioDevice2 = $null; AuxAudioDevice1 = $null
        AuxAudioDevice2 = $null; AuxAudioDevice3 = $null; AuxAudioDevice4 = $null
        resolution = @{x = $width; y = $height}; version = 2
    }
    $scenePath = Join-Path $sceneRoot 'ChromeHold.json'
    Write-Utf8IfChanged $scenePath ($collection | ConvertTo-Json -Depth 24)
    Write-Host "Chrome Hold подготовлен: $width x $height. Записи: $recordingsRoot"
    if ($PrepareOnly) {
        Write-Host "PrepareOnly: OBS не запущен. Коллекция: $scenePath"
        return
    }
    Assert-ObsStopped
    Start-Process -FilePath $exePath -WorkingDirectory (Split-Path $exePath -Parent) -ArgumentList @(
        '--portable', '--disable-updater', '--profile', 'ChromeHold', '--collection', 'ChromeHold'
    )
    Write-Host 'Вернитесь в выбранный Chrome. Ctrl+Alt+0 — запись; Ctrl+Alt+8 — удержать и скопировать PNG; Ctrl+Alt+9 — вернуть живой кадр.'
}
catch {
    Write-Error -Message $_.Exception.Message -ErrorAction Continue
    exit 1
}
