# Verifies that pili_mux.dll is self-contained: copies it to an empty temp dir,
# clears MinGW/other toolchain paths from PATH, then calls LoadLibraryW and
# pili_mux_version() plus all 10 exported entry points.
$ErrorActionPreference = "Stop"
if (-not $env:PILI_MUX_DLL) { throw "PILI_MUX_DLL is not set" }
$dll = (Resolve-Path $env:PILI_MUX_DLL).Path
$code = @'
using System;
using System.Runtime.InteropServices;
public static class PiliMuxSmoke {
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
  private delegate IntPtr VersionFn();
  [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  private static extern IntPtr LoadLibraryW(string lpFileName);
  [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Ansi)]
  private static extern IntPtr GetProcAddress(IntPtr hModule, string procName);
  [DllImport("kernel32.dll", SetLastError = true)]
  private static extern bool FreeLibrary(IntPtr hModule);
  public static string Check(string path, string[] exports) {
    IntPtr h = LoadLibraryW(path);
    if (h == IntPtr.Zero) {
      int err = Marshal.GetLastWin32Error();
      throw new System.ComponentModel.Win32Exception(err, "LoadLibrary failed: " + err);
    }
    try {
      foreach (var name in exports) {
        if (GetProcAddress(h, name) == IntPtr.Zero)
          throw new Exception("missing export: " + name);
      }
      IntPtr p = GetProcAddress(h, "pili_mux_version");
      var fn = (VersionFn)Marshal.GetDelegateForFunctionPointer(p, typeof(VersionFn));
      return Marshal.PtrToStringAnsi(fn());
    } finally { FreeLibrary(h); }
  }
}
'@
Add-Type -TypeDefinition $code
$tempRoot = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [System.IO.Path]::GetTempPath() }
$isolated = Join-Path $tempRoot ("pili_mux_isolated_" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $isolated | Out-Null
Copy-Item $dll (Join-Path $isolated "pili_mux.dll") -Force
$oldPath = $env:PATH
$env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
try {
  $exports = @("pili_mux_version","pili_mux_create","pili_mux_start","pili_mux_poll","pili_mux_get_progress","pili_mux_get_error","pili_mux_cancel","pili_mux_destroy","pili_mux_set_cancel_flag","pili_mux_probe")
  $version = [PiliMuxSmoke]::Check((Join-Path $isolated "pili_mux.dll"), $exports)
  if ($version -ne "8.0.4") { throw "unexpected pili_mux_version: $version" }
  Write-Host "pili_mux.dll isolated load OK: version=$version exports=$($exports.Count)"
} finally { $env:PATH = $oldPath; Remove-Item -Recurse -Force $isolated -ErrorAction SilentlyContinue }
