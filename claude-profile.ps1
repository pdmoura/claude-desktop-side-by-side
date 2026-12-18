<#
.SYNOPSIS
  Run several Claude Desktop accounts side by side on Windows, each in its own
  window with its own colored icon (desktop, Start menu and taskbar).

.DESCRIPTION
  Unofficial community workaround - not affiliated with or supported by Anthropic.
  Each profile is a separate Claude Desktop instance with its own data folder
  (login, settings, history), started with Electron's --user-data-dir switch.
  Your normal Claude Desktop keeps working as before.

  Installing also sets up /handoff (claude-handoff.ps1 and skills\handoff, next to this script), which
  continues a Claude Code conversation in another account, in the desktop app or the CLI.

.EXAMPLE
  # One-time setup of a profile called "Work" with a blue icon
  powershell -ExecutionPolicy Bypass -File .\claude-profile.ps1 -Install -Name Work -Color blue

.EXAMPLE
  # Same, plus a "claude-work" command for Claude Code in the terminal (its own login and conversations)
  powershell -ExecutionPolicy Bypass -File .\claude-profile.ps1 -Install -Name Work -Color blue -Cli

.EXAMPLE
  # Launch it (the shortcuts do this for you)
  powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\ClaudeProfiles\claude-profile.ps1" -Name Work

.EXAMPLE
  # Hand a claude:// sign-in link to the "Work" window instead of the main app
  powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\ClaudeProfiles\claude-profile.ps1" -Name Work -OpenUrl "claude://..."

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\ClaudeProfiles\claude-profile.ps1" -List
  powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\ClaudeProfiles\claude-profile.ps1" -Uninstall -Name Work -RemoveData
#>
[CmdletBinding(DefaultParameterSetName = 'Launch')]
param(
  [Parameter(Mandatory = $true, ParameterSetName = 'Launch')]
  [Parameter(Mandatory = $true, ParameterSetName = 'Install')]
  [Parameter(Mandatory = $true, ParameterSetName = 'Uninstall')]
  [ValidatePattern('^[A-Za-z0-9_-]+$')]
  [string]$Name,

  [Parameter(Mandatory = $true, ParameterSetName = 'Install')][switch]$Install,
  [Parameter(ParameterSetName = 'Install')][string]$Color = 'blue',
  [Parameter(ParameterSetName = 'Install')][switch]$Cli,

  [Parameter(ParameterSetName = 'Launch')][string]$OpenUrl,

  [Parameter(Mandatory = $true, ParameterSetName = 'Uninstall')][switch]$Uninstall,
  [Parameter(ParameterSetName = 'Uninstall')][switch]$RemoveData,

  [Parameter(Mandatory = $true, ParameterSetName = 'List')][switch]$List
)

$ErrorActionPreference = 'Stop'

$Root       = Join-Path $env:LOCALAPPDATA 'ClaudeProfiles'
$ScriptCopy = Join-Path $Root 'claude-profile.ps1'
$Launcher   = Join-Path $Root 'claude-profile.exe'           # windowless starter for the shortcuts, see Install-Launcher
$Colors     = [ordered]@{ red = 0; orange = 25; yellow = 50; green = 140; teal = 180; blue = 210; indigo = 240; purple = 270; pink = 330 }

if ($Name) {
  $ProfileId  = "Claude-$Name"                               # data folder name
  $ProfileDir = Join-Path $Root $Name                        # icon lives here
  $IconPath   = Join-Path $ProfileDir 'icon.ico'
  $DataDir    = Join-Path $env:APPDATA $ProfileId
  $AppId      = "ClaudeProfiles.$Name.Profile"               # taskbar identity of its windows and shortcuts, see BrandWindows
  $LinkName   = "Claude ($Name).lnk"
  $Links      = @(
    (Join-Path ([Environment]::GetFolderPath('Desktop')) $LinkName),
    (Join-Path ([Environment]::GetFolderPath('Programs')) $LinkName)
  )
  $LaunchArgs = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ScriptCopy`" -Name `"$Name`""
  $CliName    = "claude-$($Name.ToLower())"                  # Claude Code (CLI) command for this account
  $CliConfig  = Join-Path $env:USERPROFILE ".claude-$($Name.ToLower())"
}
$Marker = 'Created by claude-profile.ps1 (github.com/pdmoura/claude-desktop-side-by-side)'

# Folder of the "claude" command (Claude Code CLI). Launchers go next to it, so they are on PATH already.
function Get-ClaudeCliDir {
  $cmd = Get-Command claude -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($cmd) { Split-Path $cmd.Source }
}

function Install-CliCommand {
  $dir = Get-ClaudeCliDir
  if (-not $dir) { Write-Warning "Claude Code (the 'claude' command) isn't installed, so '$CliName' wasn't created. Install it, then run this again with -Cli."; return }
  $launcher = Join-Path $dir "$CliName.cmd"
  if ((Test-Path -LiteralPath $launcher) -and -not (Select-String -LiteralPath $launcher -SimpleMatch $Marker -Quiet)) {
    Write-Warning "$launcher already exists and wasn't created by this script, so it was left alone."; return
  }
  @(
    '@echo off'
    "rem Claude Code with the $Name account. Its login and conversations live in %USERPROFILE%\.claude-$($Name.ToLower())"
    "rem $Marker"
    'setlocal'
    "set `"CLAUDE_CONFIG_DIR=%USERPROFILE%\.claude-$($Name.ToLower())`""
    "title Claude - $Name"
    'call claude %*'
    'endlocal'
  ) | Set-Content -LiteralPath $launcher -Encoding ASCII
  New-Item -ItemType Directory -Force -Path $CliConfig | Out-Null
  Write-Host "  CLI       : $CliName  (works in PowerShell and CMD; first run asks you to log in)"
}

# The shortcuts start this script through claude-profile.exe, a small program built here with the C# compiler that
# comes with Windows (.NET Framework). powershell.exe is a console program: started from a shortcut, it opens a
# console window before it can hide it, and with Windows Terminal as the default terminal that window stays open
# for as long as this script runs (all the time the profile is open), and Claude Desktop writes its logs into it.
# claude-profile.exe is a windowed program that starts PowerShell with a console that has no window (CREATE_NO_WINDOW),
# so nothing opens or flashes. It only runs claude-profile.ps1 from its own folder, with the arguments it was given.
$LauncherSource = @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

static class ClaudeProfileLauncher {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct StartupInfo {
    public int cb; public string reserved, desktop, title;
    public int x, y, width, height, xChars, yChars, fill, flags; public short show, reserved2;
    public IntPtr reserved3, stdIn, stdOut, stdErr;
  }
  struct ProcessInfo { public IntPtr process, thread; public int processId, threadId; }

  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool CreateProcess(string app, StringBuilder cmd, IntPtr pa, IntPtr ta, bool inherit, uint flags,
                                   IntPtr env, string dir, ref StartupInfo si, out ProcessInfo pi);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int MessageBox(IntPtr w, string text, string title, uint type);

  [STAThread]
  static int Main() {
    // The arguments exactly as they were written (quotes included): everything after this program's own path.
    string line = Environment.CommandLine.TrimStart();
    int end = line.StartsWith("\"") ? line.IndexOf('"', 1) + 1 : line.IndexOf(' ');
    string args = (end <= 0 || end >= line.Length) ? "" : line.Substring(end).Trim();
    if (args == "/check") return 0;                              // the installer checks that Windows lets it run
    if (args == "") {
      MessageBox(IntPtr.Zero, "Open a Claude profile from its shortcut, or run: claude-profile.exe -Name <profile>", "Claude profile", 0x40);
      return 1;
    }
    string ps = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
    string folder = AppDomain.CurrentDomain.BaseDirectory;
    string script = Path.Combine(folder, "claude-profile.ps1");
    var cmd = new StringBuilder("\"" + ps + "\" -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File \"" + script + "\" " + args);
    var si = new StartupInfo(); si.cb = Marshal.SizeOf(si);
    ProcessInfo pi;
    // CREATE_NO_WINDOW: a console with no window, so nothing opens or flashes. No handles are passed on, so a
    // terminal (or WSL) that ran this program doesn't wait for the profile to close. It starts in its own folder,
    // not in the caller's (from WSL that would be a \\wsl.localhost share, kept by Claude Desktop while it runs).
    if (!CreateProcess(ps, cmd, IntPtr.Zero, IntPtr.Zero, false, 0x08000000, IntPtr.Zero, folder, ref si, out pi)) {
      int error = Marshal.GetLastWin32Error();
      MessageBox(IntPtr.Zero, "Couldn't start PowerShell to open this Claude profile: " + new System.ComponentModel.Win32Exception(error).Message,
                 "Claude profile", 0x10);
      return error;
    }
    CloseHandle(pi.thread); CloseHandle(pi.process);
    return 0;
  }
}
'@

# Builds claude-profile.exe and checks that it runs (security software or Smart App Control can block a new program).
# Returns $false if it can't be used; the shortcuts then start powershell.exe as before.
function Install-Launcher {
  $tmp = Join-Path $Root 'claude-profile.new.exe'                # built beside it, swapped in once it has run
  # Smart App Control blocks unsigned programs it doesn't know. In evaluation mode it lets them run but can switch
  # itself on later, and the shortcuts would then stop working, so with it on or evaluating, don't use the program.
  $sac = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction SilentlyContinue).VerifiedAndReputablePolicyState
  if ($sac -eq 1 -or $sac -eq 2) {
    Write-Warning "Smart App Control is on, so the shortcuts start PowerShell directly, which can leave a terminal window open."
    return $false
  }
  try {
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    Add-Type -TypeDefinition $LauncherSource -OutputAssembly $tmp -OutputType WindowsApplication
    $p = Start-Process -FilePath $tmp -ArgumentList '/check' -PassThru -Wait
    if ($p.ExitCode -ne 0) { throw "it exited with code $($p.ExitCode)" }
    Move-Item -LiteralPath $tmp -Destination $Launcher -Force
    $true
  } catch {
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    Write-Warning "Couldn't set up claude-profile.exe ($($_.Exception.Message)). The shortcuts will start PowerShell directly, which can leave a terminal window open."
    $false
  }
}

# /handoff: claude-handoff.ps1 plus the Claude Code skill, for the desktop app (.claude) and every CLI account
function Install-Handoff {
  $srcScript = Join-Path $PSScriptRoot 'claude-handoff.ps1'
  $srcSkill  = Join-Path $PSScriptRoot 'skills\handoff\SKILL.md'
  $dstScript = Join-Path $Root 'claude-handoff.ps1'
  $dstSkill  = Join-Path $Root 'skills\handoff\SKILL.md'
  if (-not (Test-Path -LiteralPath $srcScript) -or -not (Test-Path -LiteralPath $srcSkill)) {
    Write-Host "  (claude-handoff.ps1 and skills\handoff weren't found next to this script, so /handoff wasn't set up. Download the whole repository to get it.)"
    return
  }
  if ($srcScript -ne $dstScript) { Copy-Item -LiteralPath $srcScript -Destination $dstScript -Force }
  if ($srcSkill -ne $dstSkill) {                                # kept here so re-running the installed copy works too
    New-Item -ItemType Directory -Force -Path (Split-Path $dstSkill) | Out-Null
    Copy-Item -LiteralPath $srcSkill -Destination $dstSkill -Force
  }
  $desktopSkill = Join-Path $env:USERPROFILE '.claude\skills\handoff'
  New-Item -ItemType Directory -Force -Path $desktopSkill | Out-Null
  Copy-Item -LiteralPath $srcSkill -Destination (Join-Path $desktopSkill 'SKILL.md') -Force
  & powershell -NoProfile -ExecutionPolicy Bypass -File $dstScript -Install | Out-Null   # every .claude-<name>, and the claude-handoff command
  if ($LASTEXITCODE -ne 0) { Write-Warning "Setting up /handoff for the CLI accounts failed. Run: powershell -ExecutionPolicy Bypass -File `"$dstScript`" -Install" }
  Write-Host "  Handoff   : /handoff <account> inside Claude Code (desktop or CLI), or claude-handoff -To <account>"
}

# claude-sync was an earlier, experimental way to move conversations. /handoff replaces it.
function Remove-LegacySync {
  $old = Join-Path $Root 'claude-sync.ps1'
  $removed = $false
  if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force; $removed = $true }
  $dir = Get-ClaudeCliDir
  if ($dir) {
    $launcher = Join-Path $dir 'claude-sync.cmd'
    if ((Test-Path -LiteralPath $launcher) -and (Select-String -LiteralPath $launcher -SimpleMatch $Marker -Quiet)) { Remove-Item -LiteralPath $launcher -Force; $removed = $true }
  }
  if ($removed) { Write-Host '  Removed the old claude-sync command (replaced by /handoff).' }
}

# A PowerShell started from inside a Microsoft Store app (for example a terminal or Claude Code in Claude Desktop)
# can have its AppData writes redirected into that app's private %LOCALAPPDATA%\Packages\<app>\LocalCache folder,
# even though it has no package identity. The installed launcher and icon would then exist only for that app, and
# the shortcuts (opened by Explorer) would show a blank icon and do nothing. Detect it by writing a marker folder.
function Assert-RealAppData {
  $name   = "ClaudeProfiles-probe-$PID"
  $probe  = Join-Path $env:LOCALAPPDATA $name
  New-Item -ItemType Directory -Force -Path $probe | Out-Null
  try {
    $app = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Packages') -Directory -ErrorAction SilentlyContinue |
           Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName "LocalCache\Local\$name") } |
           Select-Object -First 1 -ExpandProperty Name
  } finally { Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue }
  if ($app) {
    throw ("This PowerShell is running inside a Microsoft Store app ($app), for example a terminal in Claude Desktop. " +
           "Windows would put the profile's files in that app's private folder, where the shortcuts can't find them. " +
           "Open PowerShell from the Start menu and run this command there.")
  }
}

function Get-Claude {
  $pkg = Get-AppxPackage -Name 'Claude' -ErrorAction SilentlyContinue |
         Where-Object { $_.Publisher -like '*Anthropic*' } | Select-Object -First 1
  $exe = (Get-Command 'claude-desktop.exe' -ErrorAction SilentlyContinue).Source   # Store/MSIX alias
  $iconSource = $null
  if ($pkg) {
    $png = Join-Path $pkg.InstallLocation 'assets\Square44x44Logo.targetsize-256.png'
    $iconSource = if (Test-Path $png) { $png } else { Join-Path $pkg.InstallLocation 'app\Claude.exe' }
  }
  if (-not $exe) {                                                                 # classic installer
    $exe = Get-ChildItem "$env:LOCALAPPDATA\AnthropicClaude" -Filter 'claude.exe' -Recurse -ErrorAction SilentlyContinue |
           Where-Object { $_.DirectoryName -match '\\app-[\d.]+$' } |
           Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
    if ($exe) { $iconSource = $exe }
  }
  if (-not $exe) { throw 'Claude Desktop was not found. Install it from https://claude.ai/download first.' }
  [pscustomobject]@{ Exe = $exe; Package = $pkg; IconSource = $iconSource }
}

# Which Claude Desktop build is installed: the Store package version, or the classic installer's app-<version> exe.
function Get-ClaudeBuild {
  try {
    $c = Get-Claude
    if ($c.Package) { [string]$c.Package.Version } else { $c.Exe }
  } catch { $null }                                            # e.g. while Windows is swapping the package
}

# Claude Desktop updates itself in the background (after some idle time). Windows then closes every Claude window,
# this profile's too, but only the main app reopens itself. Wait while the profile runs; once it has closed, report
# whether Claude's build changed within the next ~2 minutes: then an update closed it, not the user.
# Meanwhile, give the profile's identity to windows Claude opens later (a second window, or a main window that
# shows up after the first ones): without it Windows puts them under the main Claude button, in orange.
function Test-ClosedByUpdate {
  $build = Get-ClaudeBuild
  $pids = Get-ProfileProcessIds $DataDir
  for ($tick = 1; $pids.Count; $tick++) {
    Start-Sleep -Seconds 3
    [void][ClaudeProfilesNative]::BrandWindows($pids, $AppId, $IconPath)
    if ($tick % 5) { continue }                                # every 15 s: still open? Claude updated?
    $pids = Get-ProfileProcessIds $DataDir
    $now = Get-ClaudeBuild
    if ($now) { $build = $now }                                # an update staged while running doesn't count
  }
  for ($i = 0; $i -lt 24; $i++) {
    $now = Get-ClaudeBuild
    if ($now -and $build -and $now -ne $build) { return $true }
    Start-Sleep -Seconds 5
  }
  $false
}

function Get-ProfileProcessIds([string]$dir) {
  $pattern = 'user-data-dir="?' + [regex]::Escape($dir) + '("|\s|$)'
  @(Get-CimInstance Win32_Process -Filter "Name='Claude.exe'" |
    Where-Object { $_.CommandLine -match $pattern } | ForEach-Object { [uint32]$_.ProcessId })
}

function Import-Native {
  if ('ClaudeProfilesNative' -as [type]) { return }
  Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;

public static class ClaudeProfilesNative {
  // ---------- recolored .ico ----------
  public static void MakeIcon(Bitmap src, double hue, string icoPath) {
    var img = new Bitmap(256, 256, PixelFormat.Format32bppArgb);
    using (var g = Graphics.FromImage(img)) { g.InterpolationMode = InterpolationMode.HighQualityBicubic; g.DrawImage(src, 0, 0, 256, 256); }
    for (int y = 0; y < 256; y++) for (int x = 0; x < 256; x++) {
      Color c = img.GetPixel(x, y);
      if (c.A == 0 || c.GetSaturation() < 0.15f) continue;              // keep white/grey/transparent
      img.SetPixel(x, y, FromHsl(c.A, hue % 360, c.GetSaturation(), c.GetBrightness()));
    }
    int[] sizes = { 256, 64, 48, 32, 16 };
    var pngs = new List<byte[]>();
    foreach (int sz in sizes) {
      using (var b = new Bitmap(sz, sz, PixelFormat.Format32bppArgb)) {
        using (var g = Graphics.FromImage(b)) { g.InterpolationMode = InterpolationMode.HighQualityBicubic; g.DrawImage(img, 0, 0, sz, sz); }
        using (var ms = new MemoryStream()) { b.Save(ms, ImageFormat.Png); pngs.Add(ms.ToArray()); }
      }
    }
    img.Dispose();
    using (var w = new BinaryWriter(File.Create(icoPath))) {
      w.Write((ushort)0); w.Write((ushort)1); w.Write((ushort)sizes.Length);
      int off = 6 + 16 * sizes.Length;
      for (int i = 0; i < sizes.Length; i++) {
        byte d = (byte)(sizes[i] >= 256 ? 0 : sizes[i]);
        w.Write(d); w.Write(d); w.Write((byte)0); w.Write((byte)0);
        w.Write((ushort)1); w.Write((ushort)32); w.Write((uint)pngs[i].Length); w.Write((uint)off);
        off += pngs[i].Length;
      }
      foreach (var p in pngs) w.Write(p);
    }
  }
  static Color FromHsl(int a, double h, double s, double l) {
    double c = (1 - Math.Abs(2 * l - 1)) * s, hp = h / 60.0, x = c * (1 - Math.Abs(hp % 2 - 1)), m = l - c / 2, r = 0, g = 0, b = 0;
    switch (((int)Math.Floor(hp)) % 6) {
      case 0: r = c; g = x; break; case 1: r = x; g = c; break; case 2: g = c; b = x; break;
      case 3: g = x; b = c; break; case 4: r = x; b = c; break; default: r = c; b = x; break;
    }
    return Color.FromArgb(a, Clamp(r + m), Clamp(g + m), Clamp(b + m));
  }
  static int Clamp(double v) { return Math.Max(0, Math.Min(255, (int)Math.Round(v * 255))); }

  // ---------- per-window taskbar identity + icon ----------
  [StructLayout(LayoutKind.Sequential)] public struct PROPERTYKEY { public Guid fmtid; public uint pid; }
  [StructLayout(LayoutKind.Explicit, Size = 24)] public struct PROPVARIANT { [FieldOffset(0)] public ushort vt; [FieldOffset(8)] public IntPtr p; }
  [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IPropertyStore {
    [PreserveSig] int GetCount(out uint c);
    [PreserveSig] int GetAt(uint i, out PROPERTYKEY k);
    [PreserveSig] int GetValue(ref PROPERTYKEY k, out PROPVARIANT v);
    [PreserveSig] int SetValue(ref PROPERTYKEY k, ref PROPVARIANT v);
    [PreserveSig] int Commit();
  }
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("shell32.dll")] static extern int SHGetPropertyStoreForWindow(IntPtr h, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IPropertyStore ps);
  [DllImport("ole32.dll")] static extern int PropVariantClear(ref PROPVARIANT pv);
  [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
  static extern int SHGetPropertyStoreFromParsingName(string path, IntPtr bc, int flags, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IPropertyStore ps);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
  [DllImport("user32.dll")] static extern int GetSystemMetrics(int i);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr LoadImage(IntPtr hi, string name, uint type, int cx, int cy, uint flags);
  [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  static readonly Guid AUM = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");

  static void SetStr(IPropertyStore ps, uint pid, string val) {
    var k = new PROPERTYKEY { fmtid = AUM, pid = pid };
    var v = new PROPVARIANT { vt = 31, p = Marshal.StringToCoTaskMemUni(val) };   // VT_LPWSTR
    ps.SetValue(ref k, ref v);
    PropVariantClear(ref v);
  }

  static string GetStr(IPropertyStore ps, uint pid) {
    var k = new PROPERTYKEY { fmtid = AUM, pid = pid };
    PROPVARIANT v;
    if (ps.GetValue(ref k, out v) != 0) return null;
    string s = v.vt == 31 ? Marshal.PtrToStringUni(v.p) : null;
    PropVariantClear(ref v);
    return s;
  }

  // The same AppUserModel.ID on a shortcut ties the profile's windows to it: pinning a window pins this shortcut
  // (its icon, and it opens the profile), and the windows show under that pin.
  public static int SetShortcutId(string lnk, string appId) {
    Guid iid = typeof(IPropertyStore).GUID;
    IPropertyStore ps;
    int hr = SHGetPropertyStoreFromParsingName(lnk, IntPtr.Zero, 2, ref iid, out ps);   // GPS_READWRITE
    if (hr != 0) return hr;
    SetStr(ps, 5, appId);
    hr = ps.Commit();
    Marshal.ReleaseComObject(ps);
    return hr;
  }

  static string iconPath; static IntPtr bigIcon, smallIcon;

  public static int BrandWindows(uint[] pids, string appId, string icon) {
    var set = new HashSet<uint>(pids);
    var wins = new List<IntPtr>();
    EnumWindows((h, l) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (set.Contains(pid) && IsWindowVisible(h) && GetWindowTextLength(h) > 0 && GetWindow(h, 4) == IntPtr.Zero) wins.Add(h);
      return true;
    }, IntPtr.Zero);
    if (iconPath != icon) {                                       // loaded once: this runs every few seconds
      iconPath = icon;
      bigIcon   = LoadImage(IntPtr.Zero, icon, 1, GetSystemMetrics(11), GetSystemMetrics(12), 0x10);
      smallIcon = LoadImage(IntPtr.Zero, icon, 1, GetSystemMetrics(49), GetSystemMetrics(50), 0x10);
    }
    IntPtr big = bigIcon, small = smallIcon;
    foreach (var h in wins) {
      Guid iid = typeof(IPropertyStore).GUID;
      IPropertyStore ps;
      if (SHGetPropertyStoreForWindow(h, ref iid, out ps) == 0) {
        bool done = GetStr(ps, 5) == appId;                       // already branded
        // Only the AppUserModel.ID is set; the profile's shortcuts carry the same ID (SetShortcutId), so the
        // taskbar takes the button icon and the pin from them. Relaunch properties on the window are not set:
        // they made Windows 11 resolve the icon through the Store (MSIX) Claude package and show a blank page.
        // The taskbar picks the icon when the button appears: a window branded after that stays orange.
        if (!done) { SetStr(ps, 5, appId); ps.Commit(); }           // AppUserModel.ID -> own taskbar button
        Marshal.ReleaseComObject(ps);
        if (done) continue;
      }
      SendMessage(h, 0x80, (IntPtr)1, big);     // WM_SETICON big
      SendMessage(h, 0x80, IntPtr.Zero, small); // WM_SETICON small
    }
    return wins.Count;
  }
}
'@
}

function New-Shortcut([string]$path, [bool]$windowless) {
  $s = (New-Object -ComObject WScript.Shell).CreateShortcut($path)
  if ($windowless) { $s.TargetPath = $Launcher; $s.Arguments = "-Name `"$Name`"" }
  else { $s.TargetPath = 'powershell.exe'; $s.Arguments = $LaunchArgs }
  $s.IconLocation = $IconPath
  $s.Description  = "Claude Desktop - $Name profile"
  $s.Save()
  $hr = [ClaudeProfilesNative]::SetShortcutId($path, $AppId)
  if ($hr -ne 0) { Write-Warning "Couldn't tie $path to the profile's windows (0x$($hr.ToString('X8'))): pinning a running window may pin the main Claude app." }
}

switch ($PSCmdlet.ParameterSetName) {

  'Install' {
    Assert-RealAppData
    $hue = 0.0
    if ($Colors.Contains($Color.ToLower())) { $hue = $Colors[$Color.ToLower()] }
    elseif (-not [double]::TryParse($Color, [ref]$hue)) {
      throw "Unknown color '$Color'. Use one of: $($Colors.Keys -join ', '), or a hue number from 0 to 360."
    }
    $claude = Get-Claude
    New-Item -ItemType Directory -Force -Path $ProfileDir | Out-Null
    if ($PSCommandPath -ne $ScriptCopy) { Copy-Item -LiteralPath $PSCommandPath -Destination $ScriptCopy -Force }

    Import-Native
    Add-Type -AssemblyName System.Drawing
    $src = if ($claude.IconSource -like '*.png') { New-Object System.Drawing.Bitmap $claude.IconSource }
           else { [System.Drawing.Icon]::ExtractAssociatedIcon($claude.IconSource).ToBitmap() }
    [ClaudeProfilesNative]::MakeIcon($src, $hue, $IconPath)
    $src.Dispose()

    $windowless = Install-Launcher
    foreach ($l in $Links) { New-Shortcut $l $windowless }
    Write-Host "Profile '$Name' installed."
    Write-Host "  Shortcuts : $($Links -join "`n              ")"
    Write-Host "  Data      : $DataDir$(if ($claude.Package) { "  (Store app: redirected to %LOCALAPPDATA%\Packages\$($claude.Package.PackageFamilyName)\LocalCache\Roaming\$ProfileId)" })"
    if ($Cli) { Install-CliCommand }
    Install-Handoff
    Remove-LegacySync
    Write-Host "Open it from the shortcut and sign in: click 'Continue with email', enter your email, then type"
    Write-Host "the code you receive by email into the app. Don't click the link in the email or use Google (see README)."
  }

  'Launch' {
    $claude = Get-Claude
    $argList = @("--user-data-dir=`"$DataDir`"")
    if ($OpenUrl) { $argList += "`"$OpenUrl`"" }
    Start-Process -FilePath $claude.Exe -ArgumentList $argList

    if (-not (Test-Path $IconPath)) { return }                 # not installed: plain launch, no branding
    Import-Native
    $pids = @()
    for ($i = 0; $i -lt 45; $i++) {                             # wait up to ~90 s for the window
      Start-Sleep -Seconds 2
      $pids = Get-ProfileProcessIds $DataDir
      if ($pids.Count -and [ClaudeProfilesNative]::BrandWindows($pids, $AppId, $IconPath) -gt 0) { break }
    }
    Start-Sleep -Seconds 6                                      # second pass in case the main window replaced a splash
    if ($pids.Count) { [void][ClaudeProfilesNative]::BrandWindows($pids, $AppId, $IconPath) }

    # Stay in the background and reopen the profile if a Claude update closes it (one watcher per profile).
    $watch = New-Object System.Threading.Mutex($false, "Local\ClaudeProfiles.$Name.Watch")
    if (-not $watch.WaitOne(0)) { return }                      # another launcher already watches this profile
    $reopen = Test-ClosedByUpdate
    $watch.ReleaseMutex(); $watch.Dispose()                     # free it before the new launcher takes over
    if ($reopen) {
      $started = $false
      if (Test-Path -LiteralPath $Launcher) {
        try { Start-Process -FilePath $Launcher -ArgumentList "-Name `"$Name`""; $started = $true } catch { }   # e.g. blocked since install
      }
      if (-not $started) { Start-Process -FilePath 'powershell.exe' -ArgumentList $LaunchArgs -WindowStyle Hidden }
    }
  }

  'Uninstall' {
    Assert-RealAppData
    if ((Get-ProfileProcessIds $DataDir).Count) { throw "Close the Claude ($Name) window first (also quit it from the system tray)." }
    foreach ($l in $Links) { Remove-Item -LiteralPath $l -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $ProfileDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "Removed shortcuts and icon for '$Name'."
    $cliDir = Get-ClaudeCliDir
    if ($cliDir) {
      $launcher = Join-Path $cliDir "$CliName.cmd"
      if ((Test-Path -LiteralPath $launcher) -and (Select-String -LiteralPath $launcher -SimpleMatch $Marker -Quiet)) {
        Remove-Item -LiteralPath $launcher -Force
        Write-Host "Removed the '$CliName' command. Its Claude Code login and conversations are kept in $CliConfig (delete that folder yourself if you want)."
      }
    }
    if ($RemoveData) {
      $targets = @($DataDir)
      $pkg = (Get-Claude).Package
      if ($pkg) {
        $cache = Join-Path $env:LOCALAPPDATA "Packages\$($pkg.PackageFamilyName)\LocalCache"
        $targets += (Join-Path $cache "Roaming\$ProfileId"), (Join-Path $cache "Local\$ProfileId")
      }
      foreach ($t in $targets) { if (Test-Path -LiteralPath $t) { Remove-Item -LiteralPath $t -Recurse -Force; Write-Host "Deleted $t" } }
    } else {
      Write-Host "Login data kept (re-install with the same name to reuse it, or add -RemoveData to delete it)."
    }
  }

  'List' {
    if (-not (Test-Path $Root)) { Write-Host 'No profiles installed.'; return }
    $cliDir = Get-ClaudeCliDir
    Get-ChildItem -LiteralPath $Root -Directory | Where-Object { $_.Name -ne 'skills' } | ForEach-Object {
      $dir = Join-Path $env:APPDATA "Claude-$($_.Name)"
      $cmd = "claude-$($_.Name.ToLower())"
      [pscustomobject]@{
        Profile = $_.Name
        Running = [bool](Get-ProfileProcessIds $dir).Count
        CLI     = if ($cliDir -and (Test-Path -LiteralPath (Join-Path $cliDir "$cmd.cmd"))) { $cmd } else { '-' }
      }
    } | Format-Table -AutoSize
  }
}
