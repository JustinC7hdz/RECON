<#
  R.E.C.O.N. - Resource Elimination & Core Optimization Node
  Jarvis-style game mode console for MW4 (v3)

  Double-click Recon.bat (or the RECON tray icon). It boots, shows a status panel and gives you a prompt:
      recon > help
  It watches for MW4 in the background while you type.

  When MW4 starts (ENGAGED):
    - FREEZES apps that might hold unsaved stuff (browsers, VS Code, python, Claude...)
    - KILLS everything else you're running, except Steam, Battle.net, Discord and core Windows
      (anything you open yourself during the game is left alone)
    - switches to the High performance power plan
    - sets MW4 to High priority
    - pauses Windows Update, Search indexing, SysMain, Delivery Optimization and telemetry
      (needs "install" once)
    - telemetry: RAM + CPU every 20 s, saved to logs\  (one .log and one .csv per session)
  When MW4 closes (after a 15 s grace period - CoD likes to restart itself):
    - unfreezes everything, restores your power plan, restarts the services
    - relaunches the startup apps it killed (G Hub, OneDrive, ...)

  Console commands: status, scan, engage, disengage, keep <name>, telemetry, log, find,
                    restore, install, uninstall, clear, exit   (type help)

  Command-line switches still work too:  Recon.bat -DryRun | -FindGame | -Restore | -Install | -Uninstall

  Don't run it as admin. As a normal user it physically can't touch system processes.
#>
param(
    [switch]$DryRun,
    [switch]$FindGame,
    [switch]$Restore,
    [switch]$Install,
    [switch]$Uninstall,
    [int]$Interval = 20
)

# =============================== CONFIG ===============================

# MW4's process name(s), without .exe. Check with -FindGame and fix if needed.
# (Run install again after changing this.)
$GameNames = @('cod', 'mw4')

# Also counts as the game: anything with a window and >1 GB RAM running from a folder matching this.
$GamePathPattern = '\\Call of Duty'

# Never touched - and neither is anything they launch (the game, overlays, helpers).
$KeepApps = @(
    'steam', 'steamwebhelper', 'steamservice', 'GameOverlayUI',
    'Battle.net', 'Battle.net Helper', 'Agent', 'BlizzardError',
    'Discord', 'Update'
)

# Frozen while you play, unfrozen after: stuff that might have unsaved work in it.
# Frozen apps use 0% CPU but keep their RAM. Delete a name here and it gets killed instead.
# LM Studio is deliberately NOT here: killing it unloads your model from VRAM, which MW4 wants.
$FreezeApps = @(
    'msedge', 'chrome', 'firefox', 'brave', 'opera', 'vivaldi',
    'Code', 'devenv', 'notepad++', 'Notepad', 'Obsidian',
    'python', 'pythonw', 'node', 'java', 'javaw',
    'Claude', 'WINWORD', 'EXCEL', 'POWERPNT'
)

# Windows, drivers and tools that break things when killed. Add your own here.
$KeepSystem = @(
    # Windows shell / input
    'explorer', 'sihost', 'ctfmon', 'dwm', 'fontdrvhost', 'csrss', 'winlogon', 'svchost',
    'ShellExperienceHost', 'StartMenuExperienceHost', 'ShellHost', 'SearchHost', 'SearchApp',
    'TextInputHost', 'RuntimeBroker', 'ApplicationFrameHost', 'taskhostw', 'dllhost', 'rundll32',
    'backgroundTaskHost', 'GameBarPresenceWriter', 'SecurityHealthSystray', 'smartscreen', 'LockApp',
    'audiodg', 'Taskmgr', 'conhost', 'OpenConsole', 'WindowsTerminal', 'powershell', 'pwsh', 'cmd',
    # AMD driver suite (per-game settings, Anti-Lag, Instant Replay, mic noise suppression)
    'RadeonSoftware', 'AMDRSServ', 'AMDRSSrcExt', 'amdow', 'atieclxx', 'cncmd', 'AMDNoiseSuppression',
    # audio
    'RtkAudUService64', 'voicemeeter', 'voicemeeterpro', 'voicemeeter8', 'voicemeeter8x64',
    # key remaps / hotkeys
    'PowerToys', 'AutoHotkey', 'AutoHotkey64', 'AutoHotkeyU64',
    # OBS - so a recording isn't killed mid-game
    'obs64'
)
# Logitech G Hub is NOT kept on purpose (RGB software causes microstutter). Your keyboard falls back to
# the lighting saved in its onboard memory while you play. If your mouse is Logitech too, make sure its
# onboard profile has your DPI - or add 'lghub', 'lghub_agent', 'lghub_system_tray' above.

# Everything not listed anywhere above: 'Kill' or 'Freeze'.
$OtherApps = 'Kill'

# Power plan while playing. This GUID is Windows' built-in High performance plan.
# Made an Ultimate Performance plan? Put its GUID here (powercfg /list shows it).
$GamePowerPlan = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'

# MW4 CPU priority: 'High', 'AboveNormal', or '' to leave it alone.
$GamePriority = 'High'

# Paused while you play, restarted after (needs install; run it again after editing).
$PauseServices = @('wuauserv', 'UsoSvc', 'BITS', 'DoSvc', 'WSearch', 'SysMain', 'DiagTrack')

# Something killed this many times in one session is being respawned by Windows - stop fighting it.
$RespawnLimit = 3

# ============================== internals ==============================

# Being started by one of these doesn't make a process protected (they start your normal apps too).
$Launchers = @(
    'explorer', 'svchost', 'sihost', 'winlogon', 'userinit', 'cmd', 'powershell', 'pwsh', 'conhost',
    'OpenConsole', 'WindowsTerminal', 'Taskmgr', 'rundll32', 'dllhost', 'RuntimeBroker', 'taskhostw',
    'StartMenuExperienceHost', 'SearchHost', 'SearchApp', 'ShellHost', 'ShellExperienceHost'
)
# Something new started from one of these during the game = you opened it, so it's left alone.
$UserLaunchers = @(
    'explorer', 'cmd', 'powershell', 'pwsh', 'conhost', 'OpenConsole', 'WindowsTerminal', 'Taskmgr',
    'StartMenuExperienceHost', 'SearchHost', 'SearchApp'
)

$StateDir   = Join-Path $PSScriptRoot 'state'
$StateFile  = Join-Path $StateDir 'session.json'
$LogDir     = Join-Path $PSScriptRoot 'logs'
$FlagDir    = Join-Path $env:ProgramData 'MW4GameMode'
$FlagFile   = Join-Path $FlagDir 'game-running.flag'
$HelperDir  = Join-Path $env:ProgramFiles 'MW4GameMode'
$HelperFile = Join-Path $HelperDir 'ServiceHelper.ps1'
$TaskFolder = '\MW4GameMode'
$TaskName   = 'PauseServices'
$IfeoRoot   = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options'

$script:Session = $null
$script:LogFile = $null

# ----------------------------- native code -----------------------------
# Written for the C# 5 compiler that Windows PowerShell 5.1 uses.
$NativeCode = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public class GMProc
{
    public int Pid;
    public int ParentPid;
    public string Name;
    public string Path;
    public int SessionId;
    public bool CanTouch;
    public long CpuTicks;
    public long Created;
}

public static class GMNative
{
    const uint PROCESS_TERMINATE = 0x0001;
    const uint PROCESS_SUSPEND_RESUME = 0x0800;
    const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
    const uint TH32CS_SNAPPROCESS = 0x00000002;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct PROCESSENTRY32W
    {
        public uint dwSize;
        public uint cntUsage;
        public uint th32ProcessID;
        public IntPtr th32DefaultHeapID;
        public uint th32ModuleID;
        public uint cntThreads;
        public uint th32ParentProcessID;
        public int pcPriClassBase;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string szExeFile;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct MEMORYSTATUSEX
    {
        public uint dwLength;
        public uint dwMemoryLoad;
        public ulong ullTotalPhys;
        public ulong ullAvailPhys;
        public ulong ullTotalPageFile;
        public ulong ullAvailPageFile;
        public ulong ullTotalVirtual;
        public ulong ullAvailVirtual;
        public ulong ullAvailExtendedVirtual;
    }

    public delegate bool ConsoleHandler(uint ctrlType);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool Process32FirstW(IntPtr snapshot, ref PROCESSENTRY32W entry);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool Process32NextW(IntPtr snapshot, ref PROCESSENTRY32W entry);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool TerminateProcess(IntPtr handle, uint exitCode);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool QueryFullProcessImageNameW(IntPtr handle, uint flags, StringBuilder name, ref int size);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetProcessTimes(IntPtr handle, out long creation, out long exit, out long kernel, out long user);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool ProcessIdToSessionId(uint pid, out uint session);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GlobalMemoryStatusEx(ref MEMORYSTATUSEX status);
    [DllImport("kernel32.dll")]
    static extern bool SetConsoleCtrlHandler(ConsoleHandler handler, bool add);
    [DllImport("kernel32.dll")]
    static extern IntPtr LocalFree(IntPtr memory);
    [DllImport("ntdll.dll")]
    static extern int NtSuspendProcess(IntPtr handle);
    [DllImport("ntdll.dll")]
    static extern int NtResumeProcess(IntPtr handle);
    [DllImport("powrprof.dll")]
    static extern uint PowerGetActiveScheme(IntPtr rootKey, out IntPtr scheme);
    [DllImport("powrprof.dll")]
    static extern uint PowerSetActiveScheme(IntPtr rootKey, ref Guid scheme);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetSystemTimes(out long idle, out long kernel, out long user);

    static readonly Dictionary<int, bool> frozen = new Dictionary<int, bool>();
    static readonly object gate = new object();
    static ConsoleHandler handlerRef;
    static string restoreScheme;
    static string flagFile;

    // One cheap pass over every process: name, parent, path, session, CPU time, and whether a
    // non-admin can kill/suspend it (elevated and system processes say no).
    public static GMProc[] Snapshot()
    {
        List<GMProc> list = new List<GMProc>();
        IntPtr snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if (snap == IntPtr.Zero || snap == new IntPtr(-1)) return list.ToArray();
        try
        {
            PROCESSENTRY32W e = new PROCESSENTRY32W();
            e.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32W));
            bool ok = Process32FirstW(snap, ref e);
            while (ok)
            {
                GMProc p = new GMProc();
                p.Pid = (int)e.th32ProcessID;
                p.ParentPid = (int)e.th32ParentProcessID;
                p.Name = StripExe(e.szExeFile);
                p.CpuTicks = -1;
                uint session;
                p.SessionId = ProcessIdToSessionId(e.th32ProcessID, out session) ? (int)session : -1;

                IntPtr h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, p.Pid);
                if (h != IntPtr.Zero)
                {
                    StringBuilder sb = new StringBuilder(1024);
                    int size = sb.Capacity;
                    if (QueryFullProcessImageNameW(h, 0, sb, ref size)) p.Path = sb.ToString();
                    long created, exited, kernel, user;
                    if (GetProcessTimes(h, out created, out exited, out kernel, out user))
                    {
                        p.CpuTicks = kernel + user;
                        p.Created = created;
                    }
                    CloseHandle(h);
                }

                IntPtr t = OpenProcess(PROCESS_TERMINATE | PROCESS_SUSPEND_RESUME, false, p.Pid);
                if (t != IntPtr.Zero)
                {
                    p.CanTouch = true;
                    CloseHandle(t);
                }

                list.Add(p);
                ok = Process32NextW(snap, ref e);
            }
        }
        finally
        {
            CloseHandle(snap);
        }
        return list.ToArray();
    }

    static string StripExe(string file)
    {
        if (file == null) return "";
        if (file.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)) return file.Substring(0, file.Length - 4);
        return file;
    }

    public static bool Kill(int pid)
    {
        IntPtr h = OpenProcess(PROCESS_TERMINATE, false, pid);
        if (h == IntPtr.Zero) return false;
        try { return TerminateProcess(h, 1); }
        finally { CloseHandle(h); }
    }

    public static bool Freeze(int pid)
    {
        lock (gate)
        {
            if (frozen.ContainsKey(pid)) return true;
            IntPtr h = OpenProcess(PROCESS_SUSPEND_RESUME, false, pid);
            if (h == IntPtr.Zero) return false;
            try
            {
                if (NtSuspendProcess(h) != 0) return false;
                frozen[pid] = true;
                return true;
            }
            finally { CloseHandle(h); }
        }
    }

    public static bool Thaw(int pid)
    {
        IntPtr h = OpenProcess(PROCESS_SUSPEND_RESUME, false, pid);
        if (h == IntPtr.Zero) return false;
        try { return NtResumeProcess(h) == 0; }
        finally { CloseHandle(h); }
    }

    public static bool ThawOne(int pid)
    {
        lock (gate) { frozen.Remove(pid); }
        return Thaw(pid);
    }

    // idle, kernel (includes idle), user - for total CPU %
    public static long[] SystemTimes()
    {
        long idle, kernel, user;
        if (!GetSystemTimes(out idle, out kernel, out user)) return null;
        return new long[] { idle, kernel, user };
    }

    public static bool IsFrozen(int pid)
    {
        lock (gate) { return frozen.ContainsKey(pid); }
    }

    public static int ThawAll()
    {
        lock (gate)
        {
            int n = 0;
            foreach (int pid in frozen.Keys)
            {
                if (Thaw(pid)) n++;
            }
            frozen.Clear();
            return n;
        }
    }

    public static long AvailableMB()
    {
        MEMORYSTATUSEX m = new MEMORYSTATUSEX();
        m.dwLength = (uint)Marshal.SizeOf(typeof(MEMORYSTATUSEX));
        if (!GlobalMemoryStatusEx(ref m)) return -1;
        return (long)(m.ullAvailPhys / 1048576UL);
    }

    public static long TotalMB()
    {
        MEMORYSTATUSEX m = new MEMORYSTATUSEX();
        m.dwLength = (uint)Marshal.SizeOf(typeof(MEMORYSTATUSEX));
        if (!GlobalMemoryStatusEx(ref m)) return -1;
        return (long)(m.ullTotalPhys / 1048576UL);
    }

    public static string GetActiveScheme()
    {
        IntPtr p;
        if (PowerGetActiveScheme(IntPtr.Zero, out p) != 0 || p == IntPtr.Zero) return null;
        try { return ((Guid)Marshal.PtrToStructure(p, typeof(Guid))).ToString(); }
        finally { LocalFree(p); }
    }

    public static bool SetActiveScheme(string guid)
    {
        if (string.IsNullOrEmpty(guid)) return false;
        Guid g = new Guid(guid);
        return PowerSetActiveScheme(IntPtr.Zero, ref g) == 0;
    }

    // If the console window is closed mid-game, put things back before Windows ends the process.
    public static void ArmCloseHandler()
    {
        if (handlerRef != null) return;
        handlerRef = new ConsoleHandler(OnConsoleEvent);
        SetConsoleCtrlHandler(handlerRef, true);
    }

    public static void SetRestoreInfo(string scheme, string flag)
    {
        restoreScheme = scheme;
        flagFile = flag;
    }

    static bool OnConsoleEvent(uint ctrlType)
    {
        // 2 = window closed, 5 = logoff, 6 = shutdown. Ctrl+C is handled by PowerShell's finally block.
        if (ctrlType == 2 || ctrlType == 5 || ctrlType == 6) EmergencyRestore();
        return false;
    }

    public static void EmergencyRestore()
    {
        try { ThawAll(); } catch { }
        try { if (restoreScheme != null) SetActiveScheme(restoreScheme); } catch { }
        try { if (flagFile != null && System.IO.File.Exists(flagFile)) System.IO.File.Delete(flagFile); } catch { }
    }
}
'@

# ------------------------ admin helper (services) ------------------------
# The install command copies this into Program Files (admin-only folder) and registers a scheduled
# task that runs it elevated. RECON starts that task when MW4 starts; it keeps the services stopped
# until the flag file disappears (game over) or the RECON window that wrote it is gone.
$HelperScript = @'
param([string]$FlagFile, [string]$Services)
$ErrorActionPreference = 'SilentlyContinue'
try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'BelowNormal' } catch {}
$log = Join-Path (Split-Path -Parent $FlagFile) 'services.log'
function Write-HelperLog([string]$m) { Add-Content -LiteralPath $log -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) }
if (-not (Test-Path -LiteralPath $FlagFile)) { exit }
$owner = 0
[void][int]::TryParse(([string](Get-Content -LiteralPath $FlagFile -TotalCount 1)).Trim(), [ref]$owner)
$names = @($Services -split ',' | Where-Object { $_ })
$wasRunning = @(Get-Service -Name $names | Where-Object { $_.Status -eq 'Running' } | ForEach-Object { $_.Name })
Write-HelperLog ('pausing: ' + ($wasRunning -join ', '))
try {
    while ($true) {
        foreach ($n in $names) {
            $svc = Get-Service -Name $n
            if ($svc -and $svc.Status -eq 'Running') { Stop-Service -Name $n -Force -NoWait }
        }
        Start-Sleep -Seconds 15
        if (-not (Test-Path -LiteralPath $FlagFile)) { break }
        if ($owner -gt 0 -and -not (Get-Process -Id $owner)) {
            Remove-Item -LiteralPath $FlagFile -Force
            break
        }
    }
} finally {
    foreach ($n in $wasRunning) { Start-Service -Name $n }
    Write-HelperLog ('restarted: ' + ($wasRunning -join ', '))
}
'@

# ------------------------------- helpers -------------------------------

function New-NameSet([string[]]$Names) {
    $set = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($n in $Names) { if ($n) { [void]$set.Add(($n -replace '\.exe$', '')) } }
    return ,$set
}

$KeepAppsSet     = New-NameSet $KeepApps
$FreezeSet       = New-NameSet $FreezeApps
$KeepSystemSet   = New-NameSet $KeepSystem
$GameNamesSet    = New-NameSet $GameNames
$LauncherSet     = New-NameSet $Launchers
$UserLauncherSet = New-NameSet $UserLaunchers

# UI glyphs, built at runtime so this file stays plain ASCII (Windows PowerShell misreads UTF-8 files).
$Glyph = @{
    H     = [string][char]0x2500
    V     = [string][char]0x2502
    TL    = [string][char]0x250C
    TR    = [string][char]0x2510
    BL    = [string][char]0x2514
    BR    = [string][char]0x2518
    Full  = [string][char]0x2588
    Light = [string][char]0x2591
    Arrow = [string][char]0x25BA
    Dot   = [string][char]0x25CF
}

$script:Events = New-Object System.Collections.ArrayList
$script:PromptShown = $false
$script:Buffer = ''
$script:ShowTelemetry = $true

# Wipe the half-typed prompt line so a log line can print cleanly; the main loop redraws it after.
function Clear-PromptLine {
    if (-not $script:PromptShown) { return }
    $w = 80
    try { $w = $Host.UI.RawUI.WindowSize.Width } catch {}
    Write-Host -NoNewline ("`r" + (' ' * [Math]::Max(1, $w - 1)) + "`r")
    $script:PromptShown = $false
}

function Write-Log([string]$Message, [string]$Color = 'Gray') {
    $time = Get-Date -Format 'HH:mm:ss'
    Clear-PromptLine
    Write-Host ('  ' + $time + ' ') -NoNewline -ForegroundColor DarkGray
    Write-Host ($Glyph.V + ' ') -NoNewline -ForegroundColor DarkCyan
    Write-Host $Message -ForegroundColor $Color
    $line = '[{0}] {1}' -f $time, $Message
    [void]$script:Events.Add($line)
    if ($script:Events.Count -gt 300) { $script:Events.RemoveAt(0) }
    if ($script:LogFile) { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue }
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Import-Native {
    if (-not ('GMNative' -as [type])) { Add-Type -TypeDefinition $NativeCode -Language CSharp }
}

function Get-IfeoKey([string]$GameName) {
    return Join-Path $IfeoRoot (($GameName -replace '\.exe$', '') + '.exe')
}

function Get-Snapshot {
    $procs = [GMNative]::Snapshot()
    $byPid = @{}
    foreach ($p in $procs) { $byPid[$p.Pid] = $p }
    return @{ Procs = $procs; ByPid = $byPid }
}

# This script's own chain of parents (the console/terminal it runs in) - never touched.
function Get-MyAncestors($Snap) {
    $set = [System.Collections.Generic.HashSet[int]]::new()
    $cur = $Snap.ByPid[$PID]
    for ($i = 0; $i -lt 16 -and $cur; $i++) {
        if (-not $set.Add($cur.Pid)) { break }
        $parent = $Snap.ByPid[$cur.ParentPid]
        if (-not $parent -or $parent.Created -gt $cur.Created) { break }
        $cur = $parent
    }
    return ,$set
}

# Was this process started (directly or not) by a protected app, like Steam -> MW4 -> its helpers?
function Test-KeptTree($Snap, $Proc, $RootPids) {
    $cur = $Proc
    for ($i = 0; $i -lt 16; $i++) {
        $parent = $Snap.ByPid[$cur.ParentPid]
        if (-not $parent -or $parent.Pid -eq $cur.Pid) { return $false }
        if ($cur.Created -gt 0 -and $parent.Created -gt $cur.Created) { return $false }   # parent PID was reused
        if ($RootPids.Contains($parent.Pid)) { return $true }
        if ($LauncherSet.Contains($parent.Name)) { return $false }
        $cur = $parent
    }
    return $false
}

# Did you open this yourself during the game (from the taskbar, a terminal, Discord, Steam...)?
function Test-UserLaunched($Snap, $Proc, [long]$Since) {
    if ($Since -le 0 -or $Proc.Created -le $Since) { return $false }
    $cur = $Proc
    for ($i = 0; $i -lt 16; $i++) {
        $parent = $Snap.ByPid[$cur.ParentPid]
        if (-not $parent -or $parent.Pid -eq $cur.Pid) { return $false }
        if ($parent.Created -gt $cur.Created) { return $false }
        if ($parent.Created -le $Since) {
            return ($UserLauncherSet.Contains($parent.Name) -or $KeepAppsSet.Contains($parent.Name) -or $GameNamesSet.Contains($parent.Name))
        }
        $cur = $parent
    }
    return $false
}

function Test-HasWindow([int]$Id) {
    try { return ((Get-Process -Id $Id -ErrorAction Stop).MainWindowHandle -ne [IntPtr]::Zero) } catch { return $false }
}

function Test-UnderDir([string]$Path, $Dirs) {
    foreach ($d in $Dirs) {
        if ($d -and $Path.StartsWith($d.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Find-Game($Snap) {
    $found = New-Object System.Collections.ArrayList
    foreach ($p in $Snap.Procs) {
        if ($GameNamesSet.Contains($p.Name)) { [void]$found.Add($p); continue }
        if ($GamePathPattern -and $p.Path -and $p.Path -match $GamePathPattern) {
            try {
                $gp = Get-Process -Id $p.Pid -ErrorAction Stop
                if ($gp.MainWindowHandle -ne [IntPtr]::Zero -and $gp.WorkingSet64 -gt 1GB) { [void]$found.Add($p) }
            } catch {}
        }
    }
    return ,$found
}

# Decide what happens to every process: nothing, Freeze, or Kill.
function Get-Plan($Snap, $Game, $Ignored, [long]$Since) {
    $ancestors = Get-MyAncestors $Snap
    $gamePids = [System.Collections.Generic.HashSet[int]]::new()
    $gameDirs = New-Object System.Collections.ArrayList
    foreach ($g in $Game) {
        [void]$gamePids.Add($g.Pid)
        if ($g.Path) { [void]$gameDirs.Add([System.IO.Path]::GetDirectoryName($g.Path)) }
    }

    # protected apps whose children are protected too (Windows launchers like explorer excluded)
    $rootPids = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($p in $Snap.Procs) {
        $isRoot = $gamePids.Contains($p.Pid) -or $KeepAppsSet.Contains($p.Name) -or $GameNamesSet.Contains($p.Name)
        if (-not $isRoot -and $KeepSystemSet.Contains($p.Name) -and -not $LauncherSet.Contains($p.Name)) { $isRoot = $true }
        if ($isRoot) { [void]$rootPids.Add($p.Pid) }
    }

    $plan = New-Object System.Collections.ArrayList
    foreach ($p in $Snap.Procs) {
        if ($p.SessionId -ne $MySession -or -not $p.CanTouch -or -not $p.Path) { continue }   # system / elevated / other users
        if ($p.Pid -eq $PID -or $ancestors.Contains($p.Pid)) { continue }
        if ($rootPids.Contains($p.Pid) -or $KeepSystemSet.Contains($p.Name)) { continue }
        $isNew = ($Since -gt 0 -and $p.Created -gt $Since)
        if ($isNew -and ((Test-UserLaunched $Snap $p $Since) -or (Test-HasWindow $p.Pid))) { continue }
        if ($FreezeSet.Contains($p.Name)) {
            $action = 'Freeze'
        } else {
            if (Test-KeptTree $Snap $p $rootPids) { continue }
            if (Test-UnderDir $p.Path $gameDirs) { continue }
            if ($Ignored -and $Ignored.Contains($p.Name)) { continue }
            $action = $OtherApps
        }
        [void]$plan.Add([pscustomobject]@{ Proc = $p; Name = $p.Name; Path = $p.Path; Action = $action })
    }
    return ,$plan
}

function Invoke-Purge($Snap, $Game) {
    $s = $script:Session
    $plan = Get-Plan $Snap $Game $s.Ignored $s.Since
    if ($plan.Count -eq 0) { return }

    $killPids = @($plan | Where-Object { $_.Action -ne 'Freeze' } | ForEach-Object { $_.Proc.Pid })
    $ws = @{}
    if ($killPids.Count -gt 0) {
        foreach ($gp in (Get-Process -Id $killPids -ErrorAction SilentlyContinue)) { $ws[$gp.Id] = $gp.WorkingSet64 }
    }

    $killed = New-NameSet @()
    $froze = New-NameSet @()
    $freed = 0L
    foreach ($t in $plan) {
        $id = $t.Proc.Pid
        if ($t.Action -eq 'Freeze') {
            if ([GMNative]::IsFrozen($id)) { continue }
            if ([GMNative]::Freeze($id)) {
                $s.Frozen[$id] = $t.Name
                [void]$froze.Add($t.Name)
            }
        } elseif ([GMNative]::Kill($id)) {
            [void]$killed.Add($t.Name)
            [void]$s.KilledPaths.Add($t.Path)
            if ($ws.ContainsKey($id)) { $freed += $ws[$id] }
        }
    }

    foreach ($n in $killed) {
        $count = 1
        if ($s.KillCounts.ContainsKey($n)) { $count = $s.KillCounts[$n] + 1 }
        $s.KillCounts[$n] = $count
        if ($count -ge $RespawnLimit) {
            [void]$s.Ignored.Add($n)
            Write-Log "$n keeps coming back - leaving it alone this session (add it to `$KeepSystem if that's normal)" 'DarkYellow'
        }
    }

    if ($killed.Count -gt 0) {
        Write-Log ('killed: {0}  (~{1:N0} MB)' -f (($killed | Sort-Object) -join ', '), ($freed / 1MB)) 'Red'
    }
    if ($froze.Count -gt 0) {
        Write-Log ('froze: {0}' -f (($froze | Sort-Object) -join ', ')) 'Magenta'
    }
    if ($killed.Count -gt 0 -or $froze.Count -gt 0) { Save-State }
}

# RAM + CPU sample, to the console and the session .csv
function Write-Sample($Snap, $Game) {
    $s = $script:Session
    $now = [DateTime]::UtcNow
    $avail = [GMNative]::AvailableMB()
    $gamePids = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($g in $Game) { [void]$gamePids.Add($g.Pid) }
    $inv = [Globalization.CultureInfo]::InvariantCulture

    $sys = [GMNative]::SystemTimes()
    $totalText = 'n/a'
    if ($null -ne $sys -and $null -ne $s.PrevSys) {
        $idle = $sys[0] - $s.PrevSys[0]
        $busy = ($sys[1] - $s.PrevSys[1]) + ($sys[2] - $s.PrevSys[2])   # kernel time includes idle
        if ($busy -gt 0) { $totalText = ([math]::Round(100.0 * ($busy - $idle) / $busy, 1)).ToString($inv) }
    }
    $s.PrevSys = $sys

    if ($null -ne $s.PrevCpu) {
        $span = ($now - $s.PrevTime).Ticks * [Environment]::ProcessorCount
        $prev = $s.PrevCpu
        $gameTicks = 0L
        $bgTicks = 0L
        $gameSeen = $false
        $per = @{}
        foreach ($p in $Snap.Procs) {
            if ($p.CpuTicks -lt 0 -or -not $prev.ContainsKey($p.Pid)) { continue }
            $d = $p.CpuTicks - $prev[$p.Pid]
            if ($d -lt 0) { continue }
            if ($gamePids.Contains($p.Pid)) { $gameSeen = $true; $gameTicks += $d; continue }
            if ($p.SessionId -ne $MySession -or $d -eq 0) { continue }
            $bgTicks += $d
            if ($per.ContainsKey($p.Name)) { $per[$p.Name] += $d } else { $per[$p.Name] = $d }
        }
        if ($span -gt 0) {
            $gameText = 'n/a'
            if ($gameSeen) { $gameText = ([math]::Round(100.0 * $gameTicks / $span, 1)).ToString($inv) }
            $bgPct = [math]::Round(100.0 * $bgTicks / $span, 1)
            $top = ($per.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 3 | ForEach-Object {
                '{0} {1}%' -f $_.Key, ([math]::Round(100.0 * $_.Value / $span, 1)).ToString($inv)
            }) -join ' | '
            $script:LastCpuText = 'total {0}% | MW4 {1}% | other apps {2}%' -f $totalText, $gameText, $bgPct.ToString($inv)
            $script:LastTopText = $top
            if ($script:ShowTelemetry) {
                Write-Log ('telemetry  RAM free {0:N0} MB  CPU {1}%  MW4 {2}%  other apps {3}%  ({4})' -f $avail, $totalText, $gameText, $bgPct.ToString($inv), $top) 'DarkGray'
            } elseif ($script:LogFile) {
                Add-Content -LiteralPath $script:LogFile -Value ('[{0}] telemetry RAM {1} MB, CPU {2}%, MW4 {3}%, other {4}%' -f (Get-Date -Format 'HH:mm:ss'), $avail, $totalText, $gameText, $bgPct.ToString($inv)) -ErrorAction SilentlyContinue
            }
            $line = [string]::Format($inv, '{0},{1},{2},{3},{4},"{5}"', (Get-Date -Format 'HH:mm:ss'), $avail, $totalText, $gameText, $bgPct, $top)
            Add-Content -LiteralPath $s.CsvFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
            $s.Samples = $s.Samples + 1
            $s.BgSum = $s.BgSum + $bgPct
            if ($avail -ge 0 -and $avail -lt $s.MinAvail) { $s.MinAvail = $avail }
        }
    }

    $next = @{}
    foreach ($p in $Snap.Procs) { if ($p.CpuTicks -ge 0) { $next[$p.Pid] = $p.CpuTicks } }
    $s.PrevCpu = $next
    $s.PrevTime = $now
}

function Set-GamePower {
    $s = $script:Session
    if (-not $GamePowerPlan) { return }
    $current = [GMNative]::GetActiveScheme()
    if (-not $current) { Write-Log "power: couldn't read the current plan - skipping" 'DarkYellow'; return }
    if ($current -ieq $GamePowerPlan) { Write-Log 'power: already on the game plan'; return }
    $list = (& powercfg.exe /list 2>$null) -join ' '
    if ($list -notmatch [regex]::Escape($GamePowerPlan)) {
        Write-Log "power: plan $GamePowerPlan isn't on this PC - run 'powercfg -duplicatescheme 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' once and put the GUID it prints into `$GamePowerPlan" 'DarkYellow'
        return
    }
    if ([GMNative]::SetActiveScheme($GamePowerPlan)) {
        $s.OriginalScheme = $current
        Write-Log 'power: High performance on'
    } else {
        Write-Log 'power: switching plans failed' 'DarkYellow'
    }
}

function Set-GamePriority($Game) {
    $s = $script:Session
    if (-not $GamePriority) { return }
    foreach ($g in $Game) {
        if (-not $s.PriorityDone.Add($g.Pid)) { continue }
        if (Test-Path -LiteralPath (Join-Path (Get-IfeoKey $g.Name) 'PerfOptions')) {
            Write-Log "$($g.Name): Windows starts it at High priority (set by install)"
            continue
        }
        try {
            $gp = Get-Process -Id $g.Pid -ErrorAction Stop
            $gp.PriorityClass = $GamePriority
            Write-Log "$($g.Name): priority -> $GamePriority"
        } catch {
            Write-Log "$($g.Name): anticheat blocked the priority change (type install to set it the reliable way)" 'DarkYellow'
        }
    }
}

function Start-ServicePause {
    $s = $script:Session
    if (-not (Test-Path -LiteralPath $HelperFile)) {
        Write-Log 'services: not installed (type install once) - skipping' 'DarkGray'
        return
    }
    try {
        Set-Content -LiteralPath $FlagFile -Value $PID -Encoding ASCII -ErrorAction Stop
        $out = & schtasks.exe /run /tn "$TaskFolder\$TaskName" 2>&1
        if ($LASTEXITCODE -eq 0) {
            $s.ServicesPaused = $true
            Write-Log ('services: pausing {0}' -f ($PauseServices -join ', '))
        } else {
            Remove-Item -LiteralPath $FlagFile -Force -ErrorAction SilentlyContinue
            Write-Log "services: couldn't start the helper task: $out" 'DarkYellow'
        }
    } catch {
        Write-Log "services: $($_.Exception.Message)" 'DarkYellow'
    }
}

function Stop-ServicePause {
    if (Test-Path -LiteralPath $FlagFile) {
        Remove-Item -LiteralPath $FlagFile -Force -ErrorAction SilentlyContinue
        Write-Log 'services: restarting them (takes ~15 s)'
    }
}

# ------------------------- startup-app relaunching -------------------------

function Split-CommandLine([string]$Command) {
    if (-not $Command) { return $null }
    $cmd = [Environment]::ExpandEnvironmentVariables($Command.Trim())
    if ($cmd.StartsWith('"')) {
        $end = $cmd.IndexOf('"', 1)
        if ($end -lt 2) { return $null }
        return [pscustomobject]@{ Exe = $cmd.Substring(1, $end - 1); Args = $cmd.Substring($end + 1).Trim() }
    }
    $i = $cmd.IndexOf('.exe', [StringComparison]::OrdinalIgnoreCase)
    if ($i -lt 0) { return $null }
    return [pscustomobject]@{ Exe = $cmd.Substring(0, $i + 4); Args = $cmd.Substring($i + 4).Trim() }
}

# Apps that start with Windows (Run keys + Startup folders) - the ones worth bringing back after.
function Get-StartupEntries {
    $list = New-Object System.Collections.ArrayList
    $runKeys = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
    )
    foreach ($k in $runKeys) {
        $key = Get-Item -LiteralPath $k -ErrorAction SilentlyContinue
        if (-not $key) { continue }
        foreach ($v in $key.GetValueNames()) {
            $entry = Split-CommandLine ([string]$key.GetValue($v))
            if ($entry -and $entry.Exe) { [void]$list.Add($entry) }
        }
    }
    $shell = $null
    try { $shell = New-Object -ComObject WScript.Shell } catch {}
    if ($shell) {
        foreach ($folder in @([Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup'))) {
            if (-not $folder -or -not (Test-Path -LiteralPath $folder)) { continue }
            foreach ($lnk in (Get-ChildItem -LiteralPath $folder -Filter '*.lnk' -ErrorAction SilentlyContinue)) {
                try {
                    $sc = $shell.CreateShortcut($lnk.FullName)
                    if ($sc.TargetPath -and $sc.TargetPath.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase)) {
                        [void]$list.Add([pscustomobject]@{ Exe = $sc.TargetPath; Args = $sc.Arguments })
                    }
                } catch {}
            }
        }
    }
    return ,$list
}

function Test-EntryMatch($Entry, [string]$KilledPath) {
    if (-not $KilledPath -or -not $Entry.Exe) { return $false }
    if ($KilledPath -ieq $Entry.Exe) { return $true }
    try { $dir = [System.IO.Path]::GetDirectoryName($Entry.Exe) } catch { return $false }
    if (-not $dir) { return $false }
    $dir = $dir.TrimEnd('\')
    if ($dir.StartsWith($env:windir, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    if (($dir -split '\\').Count -lt 3) { return $false }   # too broad, like C:\Program Files
    return $KilledPath.StartsWith($dir + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Get-RelaunchList($KilledPaths) {
    $out = New-Object System.Collections.ArrayList
    $paths = @($KilledPaths | Where-Object { $_ })
    if ($paths.Count -eq 0) { return ,$out }
    $seen = @{}
    foreach ($entry in (Get-StartupEntries)) {
        $key = $entry.Exe.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        foreach ($k in $paths) {
            if (Test-EntryMatch $entry $k) { [void]$out.Add($entry); $seen[$key] = $true; break }
        }
    }
    return ,$out
}

function Invoke-Relaunch($Entries) {
    if (-not $Entries -or $Entries.Count -eq 0) { return }
    $running = @{}
    foreach ($p in [GMNative]::Snapshot()) { if ($p.Path) { $running[$p.Path.ToLowerInvariant()] = $true } }
    $me = [System.Diagnostics.Process]::GetCurrentProcess()
    $oldPriority = $me.PriorityClass
    try { $me.PriorityClass = 'Normal' } catch {}   # otherwise the apps inherit this script's low priority
    foreach ($entry in $Entries) {
        if ($running.ContainsKey($entry.Exe.ToLowerInvariant())) { continue }
        if (-not (Test-Path -LiteralPath $entry.Exe)) { continue }
        try {
            $wd = [System.IO.Path]::GetDirectoryName($entry.Exe)
            if ($entry.Args) { Start-Process -FilePath $entry.Exe -ArgumentList $entry.Args -WorkingDirectory $wd }
            else { Start-Process -FilePath $entry.Exe -WorkingDirectory $wd }
            Write-Log ('relaunched {0}' -f [System.IO.Path]::GetFileName($entry.Exe))
        } catch {
            Write-Log ("couldn't relaunch {0}: {1}" -f $entry.Exe, $_.Exception.Message) 'DarkYellow'
        }
    }
    try { $me.PriorityClass = $oldPriority } catch {}
}

# ------------------------- crash-safe session state -------------------------

function Save-State {
    $s = $script:Session
    if (-not $s) { return }
    try {
        if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }
        $frozenList = @(foreach ($k in $s.Frozen.Keys) { [ordered]@{ Pid = [int]$k; Name = [string]$s.Frozen[$k] } })
        $obj = [ordered]@{
            Started        = $s.Start.ToString('s')
            OriginalScheme = $s.OriginalScheme
            Frozen         = $frozenList
            KilledPaths    = @($s.KilledPaths)
        }
        ConvertTo-Json -InputObject $obj -Depth 5 | Set-Content -LiteralPath $StateFile -Encoding UTF8
    } catch {}
}

function Restore-FromState {
    if (-not (Test-Path -LiteralPath $StateFile)) { return $false }
    $st = $null
    try { $st = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json } catch {}
    Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
    if (-not $st) { return $false }
    Write-Log 'Found a session that never finished (window closed or PC crashed?) - putting things back.' 'Yellow'
    $snap = Get-Snapshot
    $n = 0
    foreach ($f in @($st.Frozen)) {
        if (-not $f) { continue }
        $p = $snap.ByPid[[int]$f.Pid]
        if ($p -and $p.Name -ieq [string]$f.Name -and [GMNative]::Thaw([int]$f.Pid)) { $n++ }
    }
    if ($n -gt 0) { Write-Log "unfroze $n processes" }
    if ($st.OriginalScheme) {
        if ([GMNative]::SetActiveScheme([string]$st.OriginalScheme)) { Write-Log 'power plan restored' }
    }
    Stop-ServicePause
    Invoke-Relaunch (Get-RelaunchList @($st.KilledPaths))
    return $true
}

# ------------------------------- the session -------------------------------

function Start-Session($Game) {
    if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
    $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'
    $script:Session = @{
        Start          = Get-Date
        Since          = (Get-Date).ToFileTimeUtc()
        Frozen         = @{}
        KilledPaths    = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        KillCounts     = @{}
        Ignored        = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        PriorityDone   = [System.Collections.Generic.HashSet[int]]::new()
        OriginalScheme = $null
        ServicesPaused = $false
        PrevCpu        = $null
        PrevTime       = $null
        PrevSys        = $null
        Samples        = 0
        BgSum          = 0.0
        MinAvail       = [long]::MaxValue
        CsvFile        = Join-Path $LogDir "session_$stamp.csv"
    }
    $script:LogFile = Join-Path $LogDir "session_$stamp.log"
    Set-Content -LiteralPath $script:Session.CsvFile -Value 'time,ram_free_mb,cpu_total_pct,mw4_cpu_pct,other_apps_cpu_pct,top_other_apps' -Encoding UTF8

    if ($Game.Count -gt 0) {
        Write-Log ('TARGET ACQUIRED: {0}' -f (($Game | ForEach-Object { '{0} (pid {1})' -f $_.Name, $_.Pid }) -join ', ')) 'Green'
    } else {
        Write-Log 'ENGAGED manually - no game running. Type disengage to stop.' 'Green'
    }
    Write-Log ('RAM free before: {0:N0} MB of {1:N0} MB' -f ([GMNative]::AvailableMB()), ([GMNative]::TotalMB()))
    Set-GamePower
    Start-ServicePause
    [GMNative]::SetRestoreInfo($script:Session.OriginalScheme, $FlagFile)
    Save-State
}

function Stop-Session {
    $s = $script:Session
    if (-not $s) { return }
    $script:Session = $null
    $script:Manual = $false
    Write-Log 'DISENGAGING - putting everything back.' 'Cyan'
    $n = [GMNative]::ThawAll()
    if ($n -gt 0) { Write-Log "unfroze $n processes" }
    if ($s.OriginalScheme) {
        if ([GMNative]::SetActiveScheme($s.OriginalScheme)) { Write-Log 'power plan restored' }
        else { Write-Log "couldn't restore the power plan - set it back in Settings" 'DarkYellow' }
    }
    [GMNative]::SetRestoreInfo($null, $FlagFile)
    Stop-ServicePause
    Invoke-Relaunch (Get-RelaunchList @($s.KilledPaths))

    $mins = [math]::Round(((Get-Date) - $s.Start).TotalMinutes)
    $summary = "session over: $mins min, killed $($s.KillCounts.Count) apps, froze $($s.Frozen.Count) processes"
    if ($s.Samples -gt 0) {
        $summary += (', your other apps averaged {0:N1}% CPU, lowest free RAM {1:N0} MB' -f ($s.BgSum / $s.Samples), $s.MinAvail)
    }
    Write-Log $summary 'Cyan'
    Write-Log "log: $script:LogFile" 'DarkGray'
    Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
    $script:LogFile = $null
}

# Background heartbeat, called from the console loop. Never blocks for long, so typing stays live.
#   standby: look for MW4 every 5 s
#   engaged: purge + telemetry every $Interval s; if MW4 vanishes, wait 15 s (CoD restarts itself) then disengage
$script:NextCheck = [DateTime]::MinValue
$script:MissingSince = $null
$script:Manual = $false
$script:Suppressed = $false
$script:LastCpuText = $null
$script:LastTopText = ''

function Invoke-Tick {
    $now = [DateTime]::UtcNow
    if ($now -lt $script:NextCheck) { return }

    if (-not $script:Session) {
        $script:NextCheck = $now.AddSeconds(5)
        $snap = Get-Snapshot
        $game = Find-Game $snap
        if ($game.Count -eq 0) { $script:Suppressed = $false; return }
        if ($script:Suppressed) { return }   # you typed disengage while MW4 was still open
        Start-Session $game
        $script:MissingSince = $null
        $script:NextCheck = $now.AddSeconds(10)
        Write-Log 'engaging in 10 s (letting MW4 and the anticheat finish starting)' 'DarkGray'
        return
    }

    $snap = Get-Snapshot
    $game = Find-Game $snap
    if ($game.Count -eq 0 -and -not $script:Manual) {
        if ($null -eq $script:MissingSince) {
            $script:MissingSince = $now
            Write-Log 'target lost - holding 15 s in case MW4 restarts' 'DarkGray'
        }
        $script:NextCheck = $now.AddSeconds(5)
        if (($now - $script:MissingSince).TotalSeconds -ge 15) { Stop-Session }
        return
    }
    if ($null -ne $script:MissingSince) {
        Write-Log 'target reacquired' 'Green'
        $script:MissingSince = $null
    }
    Set-GamePriority $game
    Invoke-Purge $snap $game
    Write-Sample $snap $game
    $script:NextCheck = [DateTime]::UtcNow.AddSeconds($Interval)
}

# ------------------------------- the console -------------------------------

$Banner = @(
    ' ____    _____    ____    ___    _   _',
    '|  _ \  | ____|  / ___|  / _ \  | \ | |',
    '| |_) | |  _|   | |     | | | | |  \| |',
    '|  _ <  | |___  | |___  | |_| | | |\  |',
    '|_| \_\ |_____|  \____|  \___/  |_| \_|'
)

function Write-Typed([string]$Text, [string]$Color = 'DarkCyan') {
    foreach ($ch in $Text.ToCharArray()) {
        Write-Host $ch -NoNewline -ForegroundColor $Color
        Start-Sleep -Milliseconds 6
    }
    Write-Host ''
}

function Write-BootLine([string]$Label, [string]$Status, [string]$Detail) {
    $color = 'Green'
    if ($Status -eq 'WARN') { $color = 'Yellow' }
    elseif ($Status -eq '--') { $color = 'DarkGray' }
    elseif ($Status -eq 'LIVE' -or $Status -eq 'FIX') { $color = 'Magenta' }
    Write-Host ('  ' + $Glyph.Arrow + ' ') -NoNewline -ForegroundColor DarkCyan
    Write-Host (($Label + ' ').PadRight(28, '.')) -NoNewline -ForegroundColor Gray
    Write-Host (' [{0}] ' -f $Status.PadLeft(3).PadRight(4)) -NoNewline -ForegroundColor $color
    Write-Host $Detail -ForegroundColor DarkGray
    Start-Sleep -Milliseconds 90
}

function Get-Bar([double]$Fraction, [int]$Width = 18) {
    $f = [Math]::Max(0.0, [Math]::Min(1.0, $Fraction))
    $n = [int][Math]::Round($f * $Width)
    return ($Glyph.Full * $n) + ($Glyph.Light * ($Width - $n))
}

function Get-PlanName([string]$Guid) {
    if (-not $Guid) { return 'unknown' }
    foreach ($l in (& powercfg.exe /list 2>$null)) {
        if ($l -match [regex]::Escape($Guid) -and $l -match '\(([^)]+)\)') { return $Matches[1] }
    }
    return $Guid
}

function Measure-TotalCpu {
    $a = [GMNative]::SystemTimes()
    Start-Sleep -Milliseconds 300
    $b = [GMNative]::SystemTimes()
    if ($null -eq $a -or $null -eq $b) { return 'n/a' }
    $idle = $b[0] - $a[0]
    $busy = ($b[1] - $a[1]) + ($b[2] - $a[2])
    if ($busy -le 0) { return 'n/a' }
    return ('{0:N1}%' -f (100.0 * ($busy - $idle) / $busy))
}

function Write-Box([string]$Title, [string]$Badge, [string]$BadgeColor, $Rows) {
    $inner = 62
    $head = $Glyph.H + ' ' + $Title + ' '
    $fill = $inner - $head.Length - ($Badge.Length + 3)
    Write-Host ''
    Write-Host ('  ' + $Glyph.TL + $head + ($Glyph.H * [Math]::Max(0, $fill))) -NoNewline -ForegroundColor DarkCyan
    Write-Host (' ' + $Badge + ' ') -NoNewline -ForegroundColor $BadgeColor
    Write-Host ($Glyph.H + $Glyph.TR) -ForegroundColor DarkCyan
    foreach ($r in $Rows) {
        $val = [string]$r[1]
        if ($val.Length -gt $inner - 12) { $val = $val.Substring(0, $inner - 15) + '...' }
        Write-Host ('  ' + $Glyph.V + ' ') -NoNewline -ForegroundColor DarkCyan
        Write-Host ('{0,-10}' -f $r[0]) -NoNewline -ForegroundColor DarkGray
        Write-Host (' ' + $val.PadRight($inner - 12)) -NoNewline -ForegroundColor $r[2]
        Write-Host $Glyph.V -ForegroundColor DarkCyan
    }
    Write-Host ('  ' + $Glyph.BL + ($Glyph.H * $inner) + $Glyph.BR) -ForegroundColor DarkCyan
    Write-Host ''
}

function Show-Status {
    $s = $script:Session
    $avail = [GMNative]::AvailableMB()
    $total = [GMNative]::TotalMB()
    $usedFrac = 0.0
    if ($total -gt 0) { $usedFrac = 1.0 - ($avail / [double]$total) }
    $mem = '{0}  {1:N1} / {2:N1} GB used' -f (Get-Bar $usedFrac), (($total - $avail) / 1024.0), ($total / 1024.0)

    if ($s) {
        $badge = 'ENGAGED'
        if ($script:Manual) { $badge = 'ENGAGED - MANUAL' }
        $badgeColor = 'Red'
        $snap = Get-Snapshot
        $game = Find-Game $snap
        if ($game.Count -gt 0) { $target = 'locked: ' + (($game | ForEach-Object { '{0} ({1})' -f $_.Name, $_.Pid }) -join ', '); $targetColor = 'Green' }
        else { $target = 'no game running'; $targetColor = 'Yellow' }
        $cpu = $script:LastCpuText
        if (-not $cpu) { $cpu = 'total ' + (Measure-TotalCpu) + '  (first telemetry in a few s)' }
        $mins = [math]::Round(((Get-Date) - $s.Start).TotalMinutes)
        $actions = 'frozen {0}   killed {1} apps   ignored {2}   {3} min' -f $s.Frozen.Count, $s.KillCounts.Count, $s.Ignored.Count, $mins
        if ($s.ServicesPaused) { $svc = 'paused (' + $PauseServices.Count + ' services)' } else { $svc = 'running' }
    } else {
        $badge = 'STANDBY'
        $badgeColor = 'Green'
        $target = 'watching for ' + ($GameNames -join ', ') + ' / Call of Duty folder'
        $targetColor = 'Gray'
        $cpu = 'total ' + (Measure-TotalCpu)
        $actions = 'nothing touched'
        if (Test-Path -LiteralPath $HelperFile) { $svc = 'helper ready (' + $PauseServices.Count + ' services)' } else { $svc = 'helper not installed - type install' }
    }

    $ifeo = @($GameNames | Where-Object { Test-Path -LiteralPath (Join-Path (Get-IfeoKey $_) 'PerfOptions') })
    if ($ifeo.Count -gt 0) { $prio = 'High at launch (Windows-enforced)' }
    elseif ($GamePriority) { $prio = "$GamePriority at runtime (anticheat may block)" }
    else { $prio = 'left alone' }

    $rows = @(
        @('target',   $target, $targetColor),
        @('memory',   $mem, 'Cyan'),
        @('cpu',      $cpu, 'Cyan'),
        @('actions',  $actions, 'White'),
        @('power',    (Get-PlanName ([GMNative]::GetActiveScheme())), 'White'),
        @('services', $svc, 'White'),
        @('priority', $prio, 'White')
    )
    Write-Box 'R.E.C.O.N.' $badge $badgeColor $rows
}

function Show-Help {
    $cmds = @(
        @('status',          'system panel'),
        @('scan',            'what engage would freeze / kill right now (touches nothing)'),
        @('engage',          'game mode now, without waiting for MW4'),
        @('disengage',       'stop and put everything back'),
        @('keep <name>',     'never touch <name> this run (unfreezes it if frozen)'),
        @('telemetry',       'toggle the RAM/CPU lines every 20 s'),
        @('log',             'last 25 events'),
        @('find',            'show windowed apps - to find MW4''s process name'),
        @('restore',         'recover after a crash / killed window'),
        @('tray',            'add the RECON tray icon + start with Windows'),
        @('install',         'one-time admin setup: services + High priority'),
        @('uninstall',       'remove that setup'),
        @('clear',           'clean screen'),
        @('exit',            'put everything back and shut down  (Ctrl+C too)')
    )
    Write-Host ''
    foreach ($c in $cmds) {
        Write-Host ('    {0,-16}' -f $c[0]) -NoNewline -ForegroundColor Cyan
        Write-Host $c[1] -ForegroundColor Gray
    }
    Write-Host ''
}

function Start-Elevated([string]$Mode) {
    try {
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "{0}" {1}' -f $PSCommandPath, $Mode)
        Write-Host '  continuing in the admin window...' -ForegroundColor DarkGray
    } catch {
        Write-Host '  cancelled - that part needs admin.' -ForegroundColor Yellow
    }
}

function Invoke-ReconCommand([string]$Line) {
    $text = $Line.Trim()
    if (-not $text) { return }
    $parts = $text -split '\s+', 2
    $cmd = $parts[0].ToLowerInvariant()
    $arg = ''
    if ($parts.Count -gt 1) { $arg = $parts[1].Trim() }

    switch ($cmd) {
        'help'   { Show-Help }
        '?'      { Show-Help }
        'status' { Show-Status }
        'scan'   { Show-DryRun }
        'find'   { Show-FindGame }
        'engage' {
            if ($script:Session) { Write-Host '  already engaged.' -ForegroundColor DarkGray }
            else {
                $snap = Get-Snapshot
                $game = Find-Game $snap
                $script:Manual = ($game.Count -eq 0)
                Start-Session $game
                $script:MissingSince = $null
                $script:NextCheck = [DateTime]::UtcNow
            }
        }
        'disengage' {
            if (-not $script:Session) { Write-Host '  not engaged.' -ForegroundColor DarkGray }
            else {
                $script:Suppressed = -not $script:Manual   # don't instantly re-engage while MW4 is still open
                Stop-Session
                $script:NextCheck = [DateTime]::UtcNow.AddSeconds(5)
                if ($script:Suppressed) { Write-Log 'standing down until MW4 closes' 'DarkGray' }
            }
        }
        'keep' {
            $name = $arg -replace '\.exe$', ''
            if (-not $name) { Write-Host '  usage: keep <process name>   e.g. keep spotify' -ForegroundColor Yellow }
            else {
                [void]$KeepSystemSet.Add($name)
                $thawed = 0
                if ($script:Session) {
                    foreach ($id in @($script:Session.Frozen.Keys)) {
                        if ([string]$script:Session.Frozen[$id] -ieq $name) {
                            if ([GMNative]::ThawOne([int]$id)) { $thawed++ }
                            $script:Session.Frozen.Remove($id)
                        }
                    }
                    [void]$script:Session.Ignored.Add($name)
                }
                Write-Log ("keeping {0} for this run{1} - add it to `$KeepSystem in Recon.ps1 to make it permanent" -f $name, $(if ($thawed) { " (unfroze $thawed)" } else { '' })) 'Green'
            }
        }
        'telemetry' {
            $script:ShowTelemetry = -not $script:ShowTelemetry
            $state = 'off'
            if ($script:ShowTelemetry) { $state = 'on' }
            Write-Host "  telemetry lines $state (still logged to file)" -ForegroundColor DarkGray
        }
        'log' {
            Write-Host ''
            foreach ($e in @($script:Events | Select-Object -Last 25)) { Write-Host ('  ' + $e) -ForegroundColor DarkGray }
            Write-Host ''
        }
        'restore' {
            if ($script:Session) { Write-Host '  engaged right now - use disengage.' -ForegroundColor Yellow }
            else {
                if (-not (Restore-FromState)) { Write-Host '  nothing to restore - all clean.' -ForegroundColor DarkGray }
                Stop-ServicePause
            }
        }
        'tray'      {
            $tray = Join-Path $PSScriptRoot 'ReconTray.ps1'
            if (-not (Test-Path -LiteralPath $tray)) { Write-Host '  ReconTray.ps1 is missing from this folder.' -ForegroundColor Yellow }
            else { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $tray -Setup }
        }
        'install'   { Start-Elevated '-Install' }
        'uninstall' { Start-Elevated '-Uninstall' }
        'clear'     { Clear-Host; Show-Status }
        'cls'       { Clear-Host; Show-Status }
        'exit'      { $script:Quit = $true }
        'quit'      { $script:Quit = $true }
        default     { Write-Host "  unknown command '$cmd' - type help" -ForegroundColor DarkYellow }
    }
}

function Show-Prompt {
    $dotColor = 'Green'
    if ($script:Session) { $dotColor = 'Red' }
    Write-Host ($Glyph.Dot + ' ') -NoNewline -ForegroundColor $dotColor
    Write-Host 'recon ' -NoNewline -ForegroundColor Cyan
    Write-Host ($Glyph.Arrow + ' ') -NoNewline -ForegroundColor DarkCyan
    Write-Host $script:Buffer -NoNewline
    $script:PromptShown = $true
}

function Show-Boot {
    Clear-Host
    Write-Host ''
    foreach ($l in $Banner) {
        Write-Host ('   ' + $l) -ForegroundColor Cyan
        Start-Sleep -Milliseconds 40
    }
    Write-Host ''
    Write-Typed '   resource elimination & core optimization node  //  MW4  //  v3'
    Write-Host ''

    Write-BootLine 'native core' 'OK' 'process control + telemetry loaded'
    $snap = Get-Snapshot
    $mine = @($snap.Procs | Where-Object { $_.SessionId -eq $MySession -and $_.CanTouch }).Count
    Write-BootLine 'process index' 'OK' ('{0} running, {1} yours' -f $snap.Procs.Count, $mine)
    Write-BootLine 'memory' 'OK' ('{0:N1} GB free of {1:N1} GB' -f ([GMNative]::AvailableMB() / 1024.0), ([GMNative]::TotalMB() / 1024.0))

    $game = Find-Game $snap
    if ($game.Count -gt 0) { Write-BootLine 'target' 'LIVE' ('MW4 already running: ' + (($game | ForEach-Object { $_.Name }) -join ', ')) }
    else { Write-BootLine 'target' 'OK' ('watching for ' + ($GameNames -join ', ')) }

    $current = [GMNative]::GetActiveScheme()
    $planList = (& powercfg.exe /list 2>$null) -join ' '
    if ($current -ieq $GamePowerPlan) { Write-BootLine 'power profile' 'OK' 'already on High performance' }
    elseif ($planList -match [regex]::Escape($GamePowerPlan)) { Write-BootLine 'power profile' 'OK' ((Get-PlanName $current) + ' -> High performance on engage') }
    else { Write-BootLine 'power profile' 'WARN' 'High performance plan missing (see $GamePowerPlan)' }

    if (Test-Path -LiteralPath $HelperFile) { Write-BootLine 'service control' 'OK' ('{0} services on standby' -f $PauseServices.Count) }
    else { Write-BootLine 'service control' '--' 'not installed - type install' }

    $ifeo = @($GameNames | Where-Object { Test-Path -LiteralPath (Join-Path (Get-IfeoKey $_) 'PerfOptions') })
    if ($ifeo.Count -gt 0) { Write-BootLine 'priority override' 'OK' 'MW4 starts at High' }
    else { Write-BootLine 'priority override' '--' 'runtime only - install makes it stick' }

    if (Restore-FromState) { Write-BootLine 'last session' 'FIX' 'unfinished session cleaned up' }
    else { Write-BootLine 'last session' 'OK' 'clean' }

    Write-Host ''
    Write-Typed '   All systems nominal. Type help for commands.' 'Cyan'
    Show-Status
}

function Start-Console {
    $mutex = [System.Threading.Mutex]::new($false, 'Local\MW4GameModeWatcher')
    $owned = $false
    try { $owned = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) { Write-Host 'RECON is already running in another window.' -ForegroundColor Yellow; return }

    $history = New-Object System.Collections.ArrayList
    $histIdx = 0
    $script:Quit = $false
    $oldCtrlC = [Console]::TreatControlCAsInput
    try {
        try { $Host.UI.RawUI.WindowTitle = 'R.E.C.O.N.' } catch {}
        try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'BelowNormal' } catch {}
        [GMNative]::ArmCloseHandler()
        [GMNative]::SetRestoreInfo($null, $FlagFile)
        Show-Boot
        [Console]::TreatControlCAsInput = $true

        while (-not $script:Quit) {
            Invoke-Tick
            if (-not $script:PromptShown) { Show-Prompt }

            $submitted = $null
            while ([Console]::KeyAvailable) {
                $k = [Console]::ReadKey($true)
                $ctrl = ($k.Modifiers -band [ConsoleModifiers]::Control) -ne 0
                if ($k.KeyChar -eq [char]3 -or ($ctrl -and $k.Key -eq [ConsoleKey]::C)) {
                    Write-Host ''
                    $script:PromptShown = $false
                    $script:Quit = $true
                    break
                } elseif ($k.Key -eq [ConsoleKey]::Enter) {
                    Write-Host ''
                    $script:PromptShown = $false
                    $submitted = $script:Buffer
                    $script:Buffer = ''
                    break
                } elseif ($k.Key -eq [ConsoleKey]::Backspace) {
                    if ($script:Buffer.Length -gt 0) {
                        $script:Buffer = $script:Buffer.Substring(0, $script:Buffer.Length - 1)
                        Write-Host -NoNewline "`b `b"
                    }
                } elseif ($k.Key -eq [ConsoleKey]::Escape) {
                    $script:Buffer = ''
                    Clear-PromptLine
                } elseif ($k.Key -eq [ConsoleKey]::UpArrow) {
                    if ($history.Count -gt 0) {
                        $histIdx = [Math]::Max(0, $histIdx - 1)
                        $script:Buffer = [string]$history[$histIdx]
                        Clear-PromptLine
                    }
                } elseif ($k.Key -eq [ConsoleKey]::DownArrow) {
                    if ($histIdx -lt $history.Count - 1) {
                        $histIdx++
                        $script:Buffer = [string]$history[$histIdx]
                    } else {
                        $histIdx = $history.Count
                        $script:Buffer = ''
                    }
                    Clear-PromptLine
                } elseif ($k.KeyChar -ne [char]0 -and -not [char]::IsControl($k.KeyChar) -and $script:Buffer.Length -lt 60) {
                    $script:Buffer += $k.KeyChar
                    Write-Host -NoNewline $k.KeyChar
                }
                if (-not $script:PromptShown) { Show-Prompt }
            }

            if ($null -ne $submitted) {
                if ($submitted.Trim()) {
                    [void]$history.Add($submitted.Trim())
                    $histIdx = $history.Count
                }
                try { Invoke-ReconCommand $submitted }
                catch { Write-Host ('  error: ' + $_.Exception.Message) -ForegroundColor Red }
            } else {
                Start-Sleep -Milliseconds 40
            }
        }
    } finally {
        [Console]::TreatControlCAsInput = $oldCtrlC
        Stop-Session
        Write-Host ''
        Write-Host '  R.E.C.O.N. offline.' -ForegroundColor DarkCyan
        try { $mutex.ReleaseMutex() } catch {}
    }
}

# --------------------------------- modes ---------------------------------

function Show-DryRun {
    $snap = Get-Snapshot
    $game = Find-Game $snap
    $plan = Get-Plan $snap $game $null 0
    Write-Host ''
    if ($game.Count -gt 0) {
        Write-Host ('MW4 is running: {0}' -f (($game | ForEach-Object { $_.Name }) -join ', ')) -ForegroundColor Green
    } else {
        Write-Host 'MW4 is not running - this is what would happen if it started now.' -ForegroundColor DarkGray
    }

    $freeze = @($plan | Where-Object { $_.Action -eq 'Freeze' })
    $kill = @($plan | Where-Object { $_.Action -ne 'Freeze' })
    $relaunch = Get-RelaunchList @($kill | ForEach-Object { $_.Path })

    Write-Host ''
    Write-Host ('FREEZE - {0} processes (unfrozen when you quit):' -f $freeze.Count) -ForegroundColor Magenta
    foreach ($grp in ($freeze | Group-Object Name | Sort-Object Name)) {
        Write-Host ('  {0,-36} x{1}' -f $grp.Name, $grp.Count)
    }
    Write-Host ''
    Write-Host ('KILL - {0} processes:' -f $kill.Count) -ForegroundColor Red
    foreach ($grp in ($kill | Group-Object Name | Sort-Object Name)) {
        $note = ''
        foreach ($t in $grp.Group) {
            foreach ($entry in $relaunch) { if (Test-EntryMatch $entry $t.Path) { $note = '(restarted after the game)' } }
        }
        Write-Host ('  {0,-36} x{1,-4} {2}' -f $grp.Name, $grp.Count, $note)
    }

    Write-Host ''
    $current = [GMNative]::GetActiveScheme()
    $planList = (& powercfg.exe /list 2>$null) -join ' '
    if ($current -ieq $GamePowerPlan) { $powerText = 'already on the game plan' }
    elseif ($planList -match [regex]::Escape($GamePowerPlan)) { $powerText = 'switches to High performance' }
    else { $powerText = 'High performance plan not found - see $GamePowerPlan in the config' }
    Write-Host ('Power plan:  {0}' -f $powerText)

    if (Test-Path -LiteralPath $HelperFile) { $svcText = 'pauses ' + ($PauseServices -join ', ') }
    else { $svcText = 'not installed (type install once)' }
    Write-Host ('Services:    {0}' -f $svcText)

    $ifeo = @($GameNames | Where-Object { Test-Path -LiteralPath (Join-Path (Get-IfeoKey $_) 'PerfOptions') })
    if ($ifeo.Count -gt 0) { $prioText = 'MW4 starts at High priority (set by install)' }
    elseif ($GamePriority) { $prioText = "tries to set MW4 to $GamePriority (anticheat may block it - install fixes that)" }
    else { $prioText = 'left alone' }
    Write-Host ('Priority:    {0}' -f $prioText)
    Write-Host ''
    Write-Host 'Edit the lists at the top of Recon.ps1 to change any of this.' -ForegroundColor DarkGray
}

function Show-FindGame {
    Write-Host 'Biggest apps with a window right now (start MW4 first):' -ForegroundColor Cyan
    Get-Process | Where-Object { $_.MainWindowTitle } |
        Sort-Object WorkingSet64 -Descending |
        Select-Object -First 15 ProcessName, MainWindowTitle, @{ n = 'RAM_MB'; e = { [int]($_.WorkingSet64 / 1MB) } } |
        Format-Table -AutoSize | Out-Host
    Write-Host 'Put MW4''s ProcessName into $GameNames at the top of Recon.ps1 (then run install again if you used it).'
}

function Install-Helper {
    Write-Host 'Setting up the admin helper for R.E.C.O.N....' -ForegroundColor Cyan
    New-Item -ItemType Directory -Path $HelperDir -Force | Out-Null
    New-Item -ItemType Directory -Path $FlagDir -Force | Out-Null
    Set-Content -LiteralPath $HelperFile -Value $HelperScript -Encoding ASCII

    $me = [Security.Principal.WindowsIdentity]::GetCurrent()
    $taskArgs = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{0}" -FlagFile "{1}" -Services "{2}"' -f $HelperFile, $FlagFile, ($PauseServices -join ',')
    $action = New-ScheduledTaskAction -Execute (Join-Path $env:windir 'System32\conhost.exe') -Argument $taskArgs
    $principal = New-ScheduledTaskPrincipal -UserId $me.Name -LogonType Interactive -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskPath ($TaskFolder + '\') -TaskName $TaskName -Action $action -Principal $principal -Settings $settings -Force | Out-Null
    Write-Host ('  service pausing ready: {0}' -f ($PauseServices -join ', ')) -ForegroundColor Green

    # let your normal (non-admin) account start that task without a UAC prompt
    try {
        $sched = New-Object -ComObject 'Schedule.Service'
        $sched.Connect()
        $ace = '(A;;GRGX;;;{0})' -f $me.User.Value
        $folder = $sched.GetFolder($TaskFolder)
        $task = $folder.GetTask($TaskName)
        foreach ($obj in @($folder, $task)) {
            $sd = $obj.GetSecurityDescriptor(4)
            if ($sd -and $sd -notmatch [regex]::Escape($me.User.Value)) {
                $obj.SetSecurityDescriptor(($sd -replace '^(D:[A-Z]*)', ('$1' + $ace)), 0)
            }
        }
    } catch {
        Write-Host "  (couldn't add the run permission: $($_.Exception.Message) - it may work anyway)" -ForegroundColor Yellow
    }

    if ($GamePriority -eq 'High' -or $GamePriority -eq 'AboveNormal') {
        $value = 3
        if ($GamePriority -eq 'AboveNormal') { $value = 6 }
        foreach ($g in $GameNames) {
            $perf = Join-Path (Get-IfeoKey $g) 'PerfOptions'
            if (-not (Test-Path -LiteralPath $perf)) { New-Item -Path $perf -Force | Out-Null }
            New-ItemProperty -LiteralPath $perf -Name 'CpuPriorityClass' -Value $value -PropertyType DWord -Force | Out-Null
        }
        Write-Host ('  {0} will always start at {1} priority' -f (($GameNames | ForEach-Object { "$_.exe" }) -join ', '), $GamePriority) -ForegroundColor Green
    }
    Write-Host 'Done. Now run Recon.bat normally (not as admin).' -ForegroundColor Cyan
}

function Uninstall-Helper {
    Unregister-ScheduledTask -TaskPath ($TaskFolder + '\') -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    try {
        $sched = New-Object -ComObject 'Schedule.Service'
        $sched.Connect()
        $sched.GetFolder('\').DeleteFolder($TaskFolder.TrimStart('\'), 0)
    } catch {}
    Remove-Item -LiteralPath $HelperDir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $FlagDir -Recurse -Force -ErrorAction SilentlyContinue
    foreach ($g in $GameNames) {
        $exeKey = Get-IfeoKey $g
        $perf = Join-Path $exeKey 'PerfOptions'
        if (Test-Path -LiteralPath $perf) {
            Remove-Item -LiteralPath $perf -Recurse -Force -ErrorAction SilentlyContinue
            $key = Get-Item -LiteralPath $exeKey -ErrorAction SilentlyContinue
            if ($key -and $key.SubKeyCount -eq 0 -and $key.ValueCount -eq 0) { Remove-Item -LiteralPath $exeKey -Force -ErrorAction SilentlyContinue }
        }
    }
    Write-Host 'Admin helper and MW4 priority setting removed.' -ForegroundColor Green
}

# ---------------------------------- main ----------------------------------

if ($Install -or $Uninstall) {
    if (-not (Test-Admin)) {
        $mode = '-Uninstall'
        if ($Install) { $mode = '-Install' }
        try {
            Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "{0}" {1}' -f $PSCommandPath, $mode)
            Write-Host 'Continuing in the admin window...'
        } catch {
            Write-Host 'Cancelled - this part needs admin.' -ForegroundColor Yellow
        }
        return
    }
    if ($Install) { Install-Helper } else { Uninstall-Helper }
    Read-Host 'Press Enter to close' | Out-Null
    return
}

if ($FindGame) { Show-FindGame; return }

if (Test-Admin) {
    Write-Host "Don't run R.E.C.O.N. as admin - running as a normal user is what stops it from touching system processes." -ForegroundColor Red
    Write-Host 'Close this window and double-click Recon.bat normally.' -ForegroundColor Red
    return
}

Import-Native
$MySession = [System.Diagnostics.Process]::GetCurrentProcess().SessionId

if ($Restore) {
    if (-not (Restore-FromState)) { Write-Host 'No unfinished session found.' -ForegroundColor DarkGray }
    Stop-ServicePause
    Write-Host 'Done.' -ForegroundColor Green
    return
}

if ($DryRun) { Show-DryRun; return }

Start-Console
