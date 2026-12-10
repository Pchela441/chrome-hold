[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string] $Script,

    [string] $LuaDll
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not [Environment]::Is64BitProcess) {
    throw 'Run this script in 64-bit PowerShell; OBS uses a 64-bit Lua DLL.'
}

$scriptPath = (Resolve-Path -LiteralPath $Script).ProviderPath
if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
    throw "Lua script is not a file: $scriptPath"
}

if (-not $LuaDll) {
    $candidateDlls = @(
        "$env:ProgramFiles/obs-studio/bin/64bit/lua51.dll"
        "${env:ProgramFiles(x86)}/obs-studio/bin/64bit/lua51.dll"
        "${env:ProgramFiles(x86)}/Steam/steamapps/common/OBS Studio/bin/64bit/lua51.dll"
        "$env:LOCALAPPDATA/Programs/obs-studio/bin/64bit/lua51.dll"
    )
    $uninstallRoots = @(
        'HKLM:/Software/Microsoft/Windows/CurrentVersion/Uninstall'
        'HKLM:/Software/WOW6432Node/Microsoft/Windows/CurrentVersion/Uninstall'
        'HKCU:/Software/Microsoft/Windows/CurrentVersion/Uninstall'
    )
    foreach ($root in $uninstallRoots) {
        foreach ($entry in @(Get-ItemProperty "$root/*" -ErrorAction SilentlyContinue)) {
            if ($entry.PSObject.Properties['DisplayName'] -and
                $entry.DisplayName -match '^OBS Studio' -and
                $entry.PSObject.Properties['InstallLocation'] -and
                $entry.InstallLocation) {
                $candidateDlls += Join-Path $entry.InstallLocation 'bin/64bit/lua51.dll'
            }
        }
    }
    $LuaDll = $candidateDlls | Where-Object {
        Test-Path -LiteralPath $_ -PathType Leaf
    } | Select-Object -First 1
    if (-not $LuaDll) {
        throw 'OBS lua51.dll was not found. Pass its full path with -LuaDll.'
    }
}
$luaDllPath = (Resolve-Path -LiteralPath $LuaDll).ProviderPath

if (-not ('ObsPluginLuaRunner' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

public static class ObsPluginLuaRunner
{
    [DllImport("kernel32", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern IntPtr LoadLibraryW(string path);
    [DllImport("kernel32", CharSet = CharSet.Ansi, ExactSpelling = true, SetLastError = true)]
    private static extern IntPtr GetProcAddress(IntPtr module, string name);
    [DllImport("kernel32", SetLastError = true)]
    private static extern bool FreeLibrary(IntPtr module);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate IntPtr NewState();
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate void StateAction(IntPtr state);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int LoadBuffer(IntPtr state, byte[] bytes, UIntPtr size,
        [MarshalAs(UnmanagedType.LPStr)] string name);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int ProtectedCall(IntPtr state, int arguments, int results, int errorFunction);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate IntPtr LuaToString(IntPtr state, int index, out UIntPtr size);

    private static Delegate Export(IntPtr module, string name, Type type)
    {
        IntPtr address = GetProcAddress(module, name);
        if (address == IntPtr.Zero)
            throw new EntryPointNotFoundException(name);
        return Marshal.GetDelegateForFunctionPointer(address, type);
    }

    private static string ErrorMessage(IntPtr state, LuaToString toString)
    {
        UIntPtr size;
        IntPtr address = toString(state, -1, out size);
        if (address == IntPtr.Zero) return "Lua returned a non-string error.";
        byte[] bytes = new byte[checked((int)size.ToUInt64())];
        Marshal.Copy(address, bytes, 0, bytes.Length);
        return Encoding.UTF8.GetString(bytes);
    }

    public static void Run(string dllPath, byte[] bytes)
    {
        IntPtr module = LoadLibraryW(dllPath);
        if (module == IntPtr.Zero)
            throw new Win32Exception(Marshal.GetLastWin32Error(), "Cannot load " + dllPath);
        IntPtr state = IntPtr.Zero;
        StateAction close = null;
        try
        {
            var newState = (NewState)Export(module, "luaL_newstate", typeof(NewState));
            close = (StateAction)Export(module, "lua_close", typeof(StateAction));
            var openLibraries = (StateAction)Export(module, "luaL_openlibs", typeof(StateAction));
            var load = (LoadBuffer)Export(module, "luaL_loadbuffer", typeof(LoadBuffer));
            var call = (ProtectedCall)Export(module, "lua_pcall", typeof(ProtectedCall));
            var toString = (LuaToString)Export(module, "lua_tolstring", typeof(LuaToString));
            state = newState();
            if (state == IntPtr.Zero) throw new OutOfMemoryException("luaL_newstate failed.");
            openLibraries(state);
            if (load(state, bytes, new UIntPtr((ulong)bytes.LongLength), "@lua-script") != 0)
                throw new InvalidOperationException("Lua load failed: " + ErrorMessage(state, toString));
            if (call(state, 0, 0, 0) != 0)
                throw new InvalidOperationException("Lua execution failed: " + ErrorMessage(state, toString));
        }
        finally
        {
            if (state != IntPtr.Zero && close != null) close(state);
            FreeLibrary(module);
        }
    }
}
'@
}

# Read bytes directly so Unicode script paths do not pass through Lua's ANSI fopen.
$scriptBytes = [IO.File]::ReadAllBytes($scriptPath)
if ($scriptBytes.Length -ge 3 -and $scriptBytes[0] -eq 0xEF -and
    $scriptBytes[1] -eq 0xBB -and $scriptBytes[2] -eq 0xBF) {
    if ($scriptBytes.Length -eq 3) {
        $scriptBytes = [byte[]]@()
    } else {
        $scriptBytes = [byte[]]$scriptBytes[3..($scriptBytes.Length - 1)]
    }
}
[ObsPluginLuaRunner]::Run($luaDllPath, $scriptBytes)
