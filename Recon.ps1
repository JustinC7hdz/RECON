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

  v4 network: live ping / jitter / loss to your router + the internet, a tiny terminal-style overlay,
  lag-spike detection (your side vs internet side), bandwidth-hog alerts, and Ethernet / Wi-Fi
  adapter profiles ("net tune") with backup + "net restore".

  Console commands: status, scan, engage, disengage, keep <name>, telemetry, net, ping, overlay,
                    hogs, kill <name>, freeze <name>, log, find, restore, tray, install,
                    uninstall, clear, exit   (type help)

  Command-line switches still work too:  Recon.bat -DryRun | -FindGame | -Restore | -Install | -Uninstall
                                         | -NetTune ethernet|wifi | -NetRestore

  Don't run it as admin. As a normal user it physically can't touch system processes.
#>
param(
    [switch]$DryRun,
    [switch]$FindGame,
    [switch]$Restore,
    [switch]$Install,
    [switch]$Uninstall,
    [string]$NetTune,
    [string]$NetAdapter,
    [switch]$NetRestore,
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

# ----- network (v4) -----
# Internet ping target. MW4 doesn't show which server you're on to other apps, so this measures your
# connection itself. 1.1.1.1 (Cloudflare) has a server in almost every city.
$PingTarget = '1.1.1.1'

# Small terminal-style ping overlay while engaged. Shows over the game only in Borderless/Windowed mode.
$NetOverlay = $true
$OverlayCorner = 'TopRight'     # TopRight, TopLeft, BottomRight, BottomLeft

# A ping this many ms above your average counts as a lag spike.
$SpikeMs = 40

# Warn when downloads go above this many MB/s during a match.
$HogMBps = 1.5

# Wi-Fi only: stop Windows' background network scans during games (they cause ping spikes every
# ~60 s on many adapters). Needs install. If the PC shuts down mid-game, it's switched back on at login.
$WifiScanPause = $true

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
$NetFile       = Join-Path $StateDir 'net.json'
$OverlayStop   = Join-Path $StateDir 'overlay.stop'
$OverlayScript = Join-Path $PSScriptRoot 'ReconOverlay.ps1'

# Network profiles for "net tune". Matched by the standard registry keyword, so they work in any
# Windows language; keywords your adapter doesn't have are skipped. Originals are backed up and
# "net restore" puts them back.
# Left alone on purpose: offloads and RSS stay ON (Microsoft and NIC vendors recommend them - turning
# them off moves work onto your CPU), speed/duplex stays on auto, buffers and jumbo frames stay default.
$EthTweaks = @(
    @{ K = '*EEE';                 V = '0';   Why = 'Energy Efficient Ethernet - link naps between packets' },
    @{ K = 'AdvancedEEE';          V = '0';   Why = 'vendor EEE' },
    @{ K = 'EEELinkAdvertisement'; V = '0';   Why = 'vendor EEE' },
    @{ K = 'EnableGreenEthernet';  V = '0';   Why = 'Green Ethernet power saving' },
    @{ K = 'GigaLite';             V = '0';   Why = 'Gigabit Lite - drops the link to 500 Mbps to save power' },
    @{ K = 'PowerSavingMode';      V = '0';   Why = 'adapter power saving' },
    @{ K = 'ULPMode';              V = '0';   Why = 'ultra low power mode' },
    @{ K = '*SelectiveSuspend';    V = '0';   Why = 'USB adapter sleep' },
    @{ K = '*InterruptModeration'; V = '0';   Why = 'hand packets to Windows right away (microseconds)' },
    @{ K = '*RSS';                 V = '1';   Why = 'keep network work spread over CPU cores' }
)
$WifiTweaks = @(
    @{ K = '*PacketCoalescing';    V = '0';   Why = 'stop the adapter batching incoming packets' },
    @{ K = 'RoamAggressiveness';   V = 'MIN'; Why = 'stop hunting for another access point mid-game' },
    @{ K = '*InterruptModeration'; V = '0';   Why = 'hand packets to Windows right away' }
)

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
# RECON helper v4
param([string]$FlagFile, [string]$Services, [switch]$PauseWifiScan, [switch]$RestoreWifi)
$ErrorActionPreference = 'SilentlyContinue'
try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'BelowNormal' } catch {}
$log = Join-Path (Split-Path -Parent $FlagFile) 'services.log'
function Write-HelperLog([string]$m) { Add-Content -LiteralPath $log -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) }
function Get-WifiNames([switch]$UpOnly) {
    @(Get-NetAdapter -Physical | Where-Object {
        ($_.NdisPhysicalMedium -eq 9 -or [string]$_.PhysicalMediaType -match '802\.11') -and (-not $UpOnly -or [string]$_.Status -eq 'Up')
    } | ForEach-Object { $_.Name })
}
if ($RestoreWifi) {
    # runs at logon: make sure background scanning isn't left off after a crash mid-game
    foreach ($w in (Get-WifiNames)) { netsh wlan set autoconfig enabled=yes interface="$w" | Out-Null }
    exit
}
if (-not (Test-Path -LiteralPath $FlagFile)) { exit }
$wifi = @()
if ($PauseWifiScan) {
    $wifi = Get-WifiNames -UpOnly
    foreach ($w in $wifi) { netsh wlan set autoconfig enabled=no interface="$w" | Out-Null }
    if ($wifi.Count -gt 0) { Write-HelperLog ('wifi background scan off: ' + ($wifi -join ', ')) }
}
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
    foreach ($w in $wifi) { netsh wlan set autoconfig enabled=yes interface="$w" | Out-Null }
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
            $n = $script:Net
            $pingText = 'n/a'; $jitText = ''; $lossText = ''; $gwText = ''; $downText = ''
            if ($n) {
                if ([int]$n.ms -ge 0) { $pingText = [string]$n.ms }
                $jitText = ([double]$n.jit).ToString($inv)
                $lossText = ([double]$n.loss).ToString($inv)
                $gwText = [string]$n.gwMs
                $downText = ([double]$n.down).ToString($inv)
                if ([double]$n.avg -ge 0) { $s.PingSum = $s.PingSum + [double]$n.avg; $s.PingN = $s.PingN + 1 }
            }
            if ($script:ShowTelemetry) {
                $netPart = ''
                if ($n) { $netPart = '  ping {0} ms jit {1} loss {2}%' -f $pingText, $jitText, $lossText }
                Write-Log ('telemetry  RAM free {0:N0} MB  CPU {1}%  MW4 {2}%  other {3}%{4}  ({5})' -f $avail, $totalText, $gameText, $bgPct.ToString($inv), $netPart, $top) 'DarkGray'
            } elseif ($script:LogFile) {
                Add-Content -LiteralPath $script:LogFile -Value ('[{0}] telemetry RAM {1} MB, CPU {2}%, MW4 {3}%, other {4}%' -f (Get-Date -Format 'HH:mm:ss'), $avail, $totalText, $gameText, $bgPct.ToString($inv)) -ErrorAction SilentlyContinue
            }
            $line = [string]::Format($inv, '{0},{1},{2},{3},{4},{5},{6},{7},{8},{9},"{10}"', (Get-Date -Format 'HH:mm:ss'), $avail, $totalText, $gameText, $bgPct, $pingText, $jitText, $lossText, $gwText, $downText, $top)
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
        Spikes         = 0
        PingSum        = 0.0
        PingN          = 0
    }
    $script:LogFile = Join-Path $LogDir "session_$stamp.log"
    Set-Content -LiteralPath $script:Session.CsvFile -Value 'time,ram_free_mb,cpu_total_pct,mw4_cpu_pct,other_apps_cpu_pct,ping_ms,jitter_ms,loss_pct,router_ms,down_mbs,top_other_apps' -Encoding UTF8

    if ($Game.Count -gt 0) {
        Write-Log ('TARGET ACQUIRED: {0}' -f (($Game | ForEach-Object { '{0} (pid {1})' -f $_.Name, $_.Pid }) -join ', ')) 'Green'
    } else {
        Write-Log 'ENGAGED manually - no game running. Type disengage to stop.' 'Green'
    }
    Write-Log ('RAM free before: {0:N0} MB of {1:N0} MB' -f ([GMNative]::AvailableMB()), ([GMNative]::TotalMB()))
    Set-GamePower
    Start-ServicePause
    Start-NetMonitor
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
    Stop-NetMonitor
    Invoke-Relaunch (Get-RelaunchList @($s.KilledPaths))

    $mins = [math]::Round(((Get-Date) - $s.Start).TotalMinutes)
    $summary = "session over: $mins min, killed $($s.KillCounts.Count) apps, froze $($s.Frozen.Count) processes"
    if ($s.Samples -gt 0) {
        $summary += (', your other apps averaged {0:N1}% CPU, lowest free RAM {1:N0} MB' -f ($s.BgSum / $s.Samples), $s.MinAvail)
    }
    if ($s.PingN -gt 0) {
        $summary += (', ping averaged {0:N0} ms with {1} lag spikes' -f ($s.PingSum / $s.PingN), $s.Spikes)
    }
    Write-Log $summary 'Cyan'
    Write-Log "log: $script:LogFile" 'DarkGray'
    Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
    $script:LogFile = $null
}

# ------------------------------- network (v4) -------------------------------

$script:NetProc = $null
$script:Net = $null
$script:NetNext = [DateTime]::MinValue
$script:LastSpikeId = 0
$script:HogStreak = 0
$script:HogNext = [DateTime]::MinValue
$script:OverlayOn = $NetOverlay

# The adapter your internet actually goes through (the one with a default gateway).
function Get-PrimaryNic {
    $best = $null
    foreach ($n in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ([string]$n.OperationalStatus -ne 'Up') { continue }
        $type = [string]$n.NetworkInterfaceType
        if ($type -eq 'Loopback' -or $type -eq 'Tunnel') { continue }
        $gw = $null
        foreach ($g in $n.GetIPProperties().GatewayAddresses) {
            if ([string]$g.Address.AddressFamily -eq 'InterNetwork' -and $g.Address.ToString() -ne '0.0.0.0') { $gw = $g.Address.ToString(); break }
        }
        if (-not $gw) { continue }
        $kind = 'NET'
        if ($type -eq 'Wireless80211') { $kind = 'WIFI' }
        elseif ($type -like '*Ethernet*') { $kind = 'ETH' }
        $o = [pscustomobject]@{ Nic = $n; Gateway = $gw; Kind = $kind; Name = $n.Name; Speed = $n.Speed }
        if (-not $best -or ($best.Kind -eq 'NET' -and $kind -ne 'NET')) { $best = $o }
    }
    return $best
}

function Get-LinkText($Nic) {
    if (-not $Nic) { return 'offline' }
    $sp = [double]$Nic.Speed
    $txt = '{0:N0} Mbps' -f ($sp / 1e6)
    if ($sp -ge 1e9) { $txt = '{0:0.#} Gbps' -f ($sp / 1e9) }
    $kind = 'Ethernet'
    if ($Nic.Kind -eq 'WIFI') { $kind = 'Wi-Fi' } elseif ($Nic.Kind -eq 'NET') { $kind = 'network' }
    return ('{0} {1}' -f $kind, $txt)
}

function Get-WifiInfo {
    $info = @{ Signal = '?'; Band = '?'; Radio = '' }
    try {
        foreach ($l in (& netsh.exe wlan show interfaces 2>$null)) {
            if ($l -notmatch '^\s*[^:]+?\s*:\s*(.+?)\s*$') { continue }
            $v = $Matches[1]
            if ($info.Signal -eq '?' -and $v -match '^\d+\s*%$') { $info.Signal = $v }
            elseif ($info.Band -eq '?' -and $v -match '^\d+(\.\d+)?\s*GHz$') { $info.Band = $v }
            elseif (-not $info.Radio -and $v -match '^802\.11\w+$') { $info.Radio = $v }
        }
    } catch {}
    return $info
}

function Get-NetBackupFile([string]$Adapter) {
    return Join-Path $StateDir ('net-backup-{0}.json' -f ($Adapter -replace '[^\w\-]', '_'))
}

function Test-NetMonitorRunning {
    return ($null -ne $script:NetProc -and -not $script:NetProc.HasExited)
}

# Ping monitor + overlay run as their own little process (ReconOverlay.ps1) so they never slow this console.
function Start-NetMonitor {
    if (Test-NetMonitorRunning) { return }
    if (-not (Test-Path -LiteralPath $OverlayScript)) { Write-Log 'network: ReconOverlay.ps1 is missing - no ping monitor' 'DarkYellow'; return }
    if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }
    Remove-Item -LiteralPath $OverlayStop, $NetFile -Force -ErrorAction SilentlyContinue
    $a = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "{0}" -StateDir "{1}" -Owner {2} -Target "{3}" -SpikeMs {4} -Corner {5}' -f $OverlayScript, $StateDir, $PID, $PingTarget, $SpikeMs, $OverlayCorner
    if (-not $script:OverlayOn) { $a += ' -Hidden' }
    try {
        $script:NetProc = Start-Process -FilePath (Join-Path $env:windir 'System32\conhost.exe') -ArgumentList $a -WorkingDirectory $PSScriptRoot -PassThru
        $script:LastSpikeId = 0
        $script:HogStreak = 0
        $mode = 'overlay on'
        if (-not $script:OverlayOn) { $mode = 'overlay hidden' }
        Write-Log ('network: watching ping to {0} and your router ({1})' -f $PingTarget, $mode)
    } catch {
        Write-Log "network: couldn't start the monitor: $($_.Exception.Message)" 'DarkYellow'
    }
}

function Stop-NetMonitor {
    $p = $script:NetProc
    if (Test-Path -LiteralPath $StateDir) { Set-Content -LiteralPath $OverlayStop -Value 'stop' -ErrorAction SilentlyContinue }
    if ($p -and -not $p.HasExited) { try { [void]$p.WaitForExit(2500) } catch {} }
    $script:NetProc = $null
    $script:Net = $null
}

# Most established connections per app. Windows only gives exact per-app bandwidth to admin tools,
# so this is a strong hint, not a measurement.
function Get-NetHogs {
    $snap = Get-Snapshot
    $counts = @{}
    try { $conns = @(Get-NetTCPConnection -State Established -ErrorAction Stop) } catch { return 'unknown' }
    foreach ($c in $conns) {
        $ra = [string]$c.RemoteAddress
        if ($ra -like '127.*' -or $ra -eq '::1') { continue }
        $p = $snap.ByPid[[int]$c.OwningProcess]
        $name = 'pid ' + $c.OwningProcess
        if ($p) { $name = $p.Name }
        if ($GameNamesSet.Contains($name)) { continue }
        if ($counts.ContainsKey($name)) { $counts[$name]++ } else { $counts[$name] = 1 }
    }
    if ($counts.Count -eq 0) { return 'nothing obvious (another device on your network?)' }
    return (($counts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 4 | ForEach-Object { '{0} ({1})' -f $_.Key, $_.Value }) -join ', ')
}

# Read the monitor's numbers every 2 s: log lag spikes and big downloads.
function Update-NetStats {
    $now = [DateTime]::UtcNow
    if ($now -lt $script:NetNext) { return }
    $script:NetNext = $now.AddSeconds(2)
    if (-not (Test-NetMonitorRunning)) { $script:Net = $null; return }
    if (-not (Test-Path -LiteralPath $NetFile)) { return }
    $n = $null
    try { $n = Get-Content -LiteralPath $NetFile -Raw -ErrorAction Stop | ConvertFrom-Json } catch { return }
    if (-not $n) { return }
    $script:Net = $n

    foreach ($sp in @($n.spikes)) {
        if (-not $sp) { continue }
        if ([int]$sp.id -le $script:LastSpikeId) { continue }
        $script:LastSpikeId = [int]$sp.id
        if ($script:Session) { $script:Session.Spikes = $script:Session.Spikes + 1 }
        $where = 'internet side: ISP / route, or another device using your connection (router answered fine)'
        if ($sp.kind -eq 'local') { $where = 'YOUR side: PC / Wi-Fi / cable (your router was slow too)' }
        $what = 'lag spike {0} ms (normal {1})' -f $sp.ms, $sp.base
        if ($sp.type -eq 'loss') { $what = 'packet loss burst' }
        $extra = ''
        if ([double]$n.down -ge $HogMBps) { $extra = ' | downloading {0:N1} MB/s' -f [double]$n.down }
        if ($script:LastTopText) { $extra += ' | busiest apps: ' + $script:LastTopText }
        Write-Log ('{0} - {1}{2}' -f $what, $where, $extra) 'Yellow'
    }

    if ($script:Session -and [double]$n.down -ge $HogMBps) { $script:HogStreak++ } else { $script:HogStreak = 0 }
    if ($script:HogStreak -ge 2 -and $now -ge $script:HogNext) {
        $script:HogNext = $now.AddSeconds(60)
        Write-Log ('bandwidth: {0:N1} MB/s coming in while you play. Most connections: {1}. Type hogs, or kill <name>' -f [double]$n.down, (Get-NetHogs)) 'DarkYellow'
    }
}

function Invoke-PingTest {
    $nic = Get-PrimaryNic
    if (-not $nic) { Write-Host '  no active connection found.' -ForegroundColor Yellow; return }
    Write-Host ('  10 pings each to your router ({0}) and the internet ({1})...' -f $nic.Gateway, $PingTarget) -ForegroundColor DarkGray
    $pinger = New-Object System.Net.NetworkInformation.Ping
    $result = @{}
    foreach ($t in @(@('router', $nic.Gateway), @('internet', $PingTarget))) {
        $ms = New-Object System.Collections.ArrayList
        for ($i = 0; $i -lt 10; $i++) {
            try {
                $r = $pinger.Send($t[1], 1000)
                if ([string]$r.Status -eq 'Success') { [void]$ms.Add([int]$r.RoundtripTime) } else { [void]$ms.Add(-1) }
            } catch { [void]$ms.Add(-1) }
            Start-Sleep -Milliseconds 150
        }
        $ok = @($ms | Where-Object { $_ -ge 0 })
        $loss = 100.0 * ($ms.Count - $ok.Count) / $ms.Count
        $avg = -1; $min = -1; $max = -1; $jit = 0.0
        if ($ok.Count -gt 0) {
            $m = $ok | Measure-Object -Average -Minimum -Maximum
            $avg = $m.Average; $min = $m.Minimum; $max = $m.Maximum
        }
        if ($ok.Count -gt 1) {
            $sum = 0.0
            for ($i = 1; $i -lt $ok.Count; $i++) { $sum += [Math]::Abs($ok[$i] - $ok[$i - 1]) }
            $jit = $sum / ($ok.Count - 1)
        }
        $result[$t[0]] = @{ Avg = $avg; Max = $max; Loss = $loss; Jit = $jit }
        $color = 'Green'
        if ($loss -gt 0 -or $max -gt 100) { $color = 'Yellow' }
        if ($ok.Count -eq 0) { $color = 'Red' }
        Write-Host ('    {0,-9} min {1,4}  avg {2,6:N1}  max {3,4}  jitter {4,5:N1}  loss {5:N0}%' -f $t[0], $min, $avg, $max, $jit, $loss) -ForegroundColor $color
    }
    $r1 = $result['router']; $r2 = $result['internet']
    if ($r1.Loss -gt 0 -or $r1.Max -gt 50 -or $r1.Avg -gt 10) {
        Write-Host '  verdict: lag starts on YOUR side (Wi-Fi / cable / PC). Fix that before blaming the ISP.' -ForegroundColor Yellow
    } elseif ($r2.Loss -gt 0 -or $r2.Jit -gt 10) {
        Write-Host '  verdict: your side is clean - the internet side is unstable (ISP, route, or someone else on your connection).' -ForegroundColor Yellow
    } else {
        Write-Host '  verdict: clean. If MW4 still lags, it is the game server or matchmaking region.' -ForegroundColor Green
    }
}

function Show-NetInfo {
    $nic = Get-PrimaryNic
    if (-not $nic) { Write-Host '  no active connection with a router found.' -ForegroundColor Yellow; return }
    $mode = 'ethernet'
    $badge = 'ETHERNET'
    if ($nic.Kind -eq 'WIFI') { $mode = 'wifi'; $badge = 'WI-FI' } elseif ($nic.Kind -eq 'NET') { $badge = 'OTHER' }
    $rows = New-Object System.Collections.ArrayList
    [void]$rows.Add(@('adapter', ('{0} - {1}' -f $nic.Name, $nic.Nic.Description), 'White'))
    [void]$rows.Add(@('link', (Get-LinkText $nic), 'Cyan'))
    [void]$rows.Add(@('router', $nic.Gateway, 'White'))
    if ($nic.Kind -eq 'WIFI') {
        $wi = Get-WifiInfo
        [void]$rows.Add(@('wi-fi', ('signal {0}   band {1}   {2}' -f $wi.Signal, $wi.Band, $wi.Radio), 'Cyan'))
    }
    if ($script:Net) {
        [void]$rows.Add(@('live', ('ping {0} ms  avg {1}  jitter {2}  loss {3}%' -f $script:Net.ms, $script:Net.avg, $script:Net.jit, $script:Net.loss), 'Green'))
    }
    $tweaks = $EthTweaks
    if ($mode -eq 'wifi') { $tweaks = $WifiTweaks }
    $tuneText = 'could not read the adapter settings'
    try {
        $props = @(Get-NetAdapterAdvancedProperty -Name $nic.Name -AllProperties -ErrorAction Stop)
        $done = 0; $todo = 0
        foreach ($t in $tweaks) {
            $p = $props | Where-Object { $_.RegistryKeyword -eq $t.K } | Select-Object -First 1
            if (-not $p) { continue }
            $target = [string]$t.V
            if ($target -eq 'MIN') {
                $vals = @($p.ValidRegistryValues | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ })
                if ($vals.Count -eq 0) { continue }
                $target = [string](($vals | Measure-Object -Minimum).Minimum)
            }
            if ((@($p.RegistryValue) -join ',') -eq $target) { $done++ } else { $todo++ }
        }
        $tuneText = '{0} of {1} {2} tweaks applied' -f $done, ($done + $todo), $mode
        if (Test-Path -LiteralPath (Get-NetBackupFile $nic.Name)) { $tuneText += ' (originals backed up)' }
    } catch {}
    [void]$rows.Add(@('tuning', $tuneText, 'White'))
    Write-Box 'NETWORK' $badge 'Cyan' $rows
    Write-Host ('    net tune        apply the {0} profile (admin, connection drops ~5 s)' -f $mode) -ForegroundColor Gray
    Write-Host '    net restore     put the original adapter settings back' -ForegroundColor Gray
    Write-Host '    ping            quick test: your router vs the internet' -ForegroundColor Gray
    if ($mode -eq 'wifi') {
        Write-Host '  tip: a cable beats every Wi-Fi tweak. After install, Windows background scans are paused during games.' -ForegroundColor Yellow
    }
    Write-Host '  bufferbloat check: run waveform.com/tools/bufferbloat - grade C or worse means turn on SQM / Smart QoS in your router.' -ForegroundColor DarkGray
    Write-Host ''
}

# Runs elevated (the console asks for admin). Only touches settings this adapter actually has.
function Invoke-NetTune([string]$Mode, [string]$Adapter) {
    if (-not $Adapter) { $nic = Get-PrimaryNic; if ($nic) { $Adapter = $nic.Name } }
    if (-not $Adapter) { Write-Host 'No active network adapter found.' -ForegroundColor Red; return }
    $tweaks = $EthTweaks
    if ($Mode -ieq 'wifi') { $tweaks = $WifiTweaks }
    Write-Host ('Tuning "{0}" with the {1} profile...' -f $Adapter, $Mode.ToLowerInvariant()) -ForegroundColor Cyan
    $props = $null
    try { $props = @(Get-NetAdapterAdvancedProperty -Name $Adapter -AllProperties -ErrorAction Stop) }
    catch { Write-Host "  can't read the adapter: $($_.Exception.Message)" -ForegroundColor Red; return }
    if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }

    # keep the FIRST backup, so restore always goes back to how the adapter originally was
    $file = Get-NetBackupFile $Adapter
    $saved = New-Object System.Collections.ArrayList
    $savedPm = $null
    if (Test-Path -LiteralPath $file) {
        try {
            $old = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
            foreach ($x in @($old.Props)) { if ($x) { [void]$saved.Add([ordered]@{ K = [string]$x.K; Old = [string]$x.Old }) } }
            $savedPm = $old.PowerMgmt
        } catch {}
    }

    $changed = 0
    foreach ($t in $tweaks) {
        $p = $props | Where-Object { $_.RegistryKeyword -eq $t.K } | Select-Object -First 1
        if (-not $p) { continue }
        $valid = @($p.ValidRegistryValues | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
        $target = [string]$t.V
        if ($target -eq 'MIN') {
            if ($valid.Count -eq 0) { continue }
            $target = [string](($valid | ForEach-Object { [int]$_ } | Measure-Object -Minimum).Minimum)
        }
        if ($valid.Count -gt 0 -and $valid -notcontains $target) {
            Write-Host ('  skip  {0}: no matching option on this adapter' -f $p.DisplayName) -ForegroundColor DarkGray
            continue
        }
        $current = @($p.RegistryValue) -join ','
        if ($current -eq $target) {
            Write-Host ('  ok    {0} (already {1})' -f $p.DisplayName, $p.DisplayValue) -ForegroundColor DarkGray
            continue
        }
        $have = $false
        foreach ($x in $saved) { if ($x.K -eq $t.K) { $have = $true } }
        if (-not $have) { [void]$saved.Add([ordered]@{ K = $t.K; Old = $current }) }
        try {
            Set-NetAdapterAdvancedProperty -Name $Adapter -RegistryKeyword $t.K -RegistryValue $target -NoRestart -ErrorAction Stop
            Write-Host ('  set   {0}: {1} -> {2}   ({3})' -f $p.DisplayName, $p.DisplayValue, $target, $t.Why) -ForegroundColor Green
            $changed++
        } catch {
            Write-Host ('  fail  {0}: {1}' -f $p.DisplayName, $_.Exception.Message) -ForegroundColor Yellow
        }
    }

    # "Allow the computer to turn off this device to save power"
    try {
        $pm = Get-NetAdapterPowerManagement -Name $Adapter -ErrorAction Stop
        if ([string]$pm.AllowComputerToTurnOffDevice -eq 'Enabled') {
            if (-not $savedPm) { $savedPm = 'Enabled' }
            Set-NetAdapterPowerManagement -Name $Adapter -AllowComputerToTurnOffDevice Disabled -NoRestart -ErrorAction Stop
            Write-Host '  set   power management: Windows can no longer switch the adapter off to save power' -ForegroundColor Green
            $changed++
        }
    } catch {}

    $backup = [ordered]@{ Adapter = $Adapter; Mode = $Mode; Saved = (Get-Date).ToString('s'); Props = @($saved); PowerMgmt = $savedPm }
    ConvertTo-Json -InputObject $backup -Depth 4 | Set-Content -LiteralPath $file -Encoding UTF8

    if ($changed -gt 0) {
        Write-Host 'Restarting the adapter - your connection drops for a few seconds...' -ForegroundColor Cyan
        try { Restart-NetAdapter -Name $Adapter -Confirm:$false -ErrorAction Stop } catch { Write-Host '  adapter restart failed - reboot to apply.' -ForegroundColor Yellow }
        Write-Host ('Done: {0} change(s). Undo any time with: net restore' -f $changed) -ForegroundColor Green
    } else {
        Write-Host 'Nothing to change - this adapter is already tuned.' -ForegroundColor Green
    }
}

function Invoke-NetRestore {
    $files = @(Get-ChildItem -LiteralPath $StateDir -Filter 'net-backup-*.json' -ErrorAction SilentlyContinue)
    if ($files.Count -eq 0) { Write-Host 'No saved adapter settings to restore.' -ForegroundColor DarkGray; return }
    foreach ($f in $files) {
        $b = $null
        try { $b = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { continue }
        $a = [string]$b.Adapter
        Write-Host ('Restoring "{0}"...' -f $a) -ForegroundColor Cyan
        foreach ($x in @($b.Props)) {
            if (-not $x) { continue }
            try {
                if ([string]$x.Old) {
                    Set-NetAdapterAdvancedProperty -Name $a -RegistryKeyword ([string]$x.K) -RegistryValue (([string]$x.Old) -split ',') -NoRestart -ErrorAction Stop
                } else {
                    Reset-NetAdapterAdvancedProperty -Name $a -RegistryKeyword ([string]$x.K) -NoRestart -ErrorAction Stop
                }
                Write-Host ('  restored {0}' -f $x.K) -ForegroundColor Green
            } catch {
                Write-Host ('  could not restore {0}: {1}' -f $x.K, $_.Exception.Message) -ForegroundColor Yellow
            }
        }
        if ([string]$b.PowerMgmt -eq 'Enabled') {
            try { Set-NetAdapterPowerManagement -Name $a -AllowComputerToTurnOffDevice Enabled -NoRestart -ErrorAction Stop } catch {}
        }
        try { Restart-NetAdapter -Name $a -Confirm:$false -ErrorAction Stop } catch {}
        Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
    }
    Write-Host 'Original adapter settings are back.' -ForegroundColor Green
}

# kill <name> / freeze <name> typed in the console
function Invoke-ManualAction([string]$Action, [string]$Name) {
    $Name = $Name -replace '\.exe$', ''
    if (-not $Name) { Write-Host ('  usage: {0} <process name>' -f $Action.ToLowerInvariant()) -ForegroundColor Yellow; return }
    if ($KeepSystemSet.Contains($Name) -or $GameNamesSet.Contains($Name)) {
        Write-Host "  '$Name' is protected (Windows / the game) - not touching it." -ForegroundColor Yellow
        return
    }
    if ($Action -eq 'Freeze' -and -not $script:Session) {
        Write-Host '  freeze only works while engaged (so it gets unfrozen after). Use kill instead.' -ForegroundColor Yellow
        return
    }
    $snap = Get-Snapshot
    $anc = Get-MyAncestors $snap
    $hits = @($snap.Procs | Where-Object { $_.Name -ieq $Name -and $_.SessionId -eq $MySession -and $_.CanTouch -and $_.Pid -ne $PID -and -not $anc.Contains($_.Pid) })
    if ($hits.Count -eq 0) { Write-Host "  no '$Name' running that you can touch." -ForegroundColor DarkGray; return }
    $n = 0
    foreach ($h in $hits) {
        if ($Action -eq 'Kill') {
            if ([GMNative]::Kill($h.Pid)) {
                $n++
                if ($script:Session -and $h.Path) { [void]$script:Session.KilledPaths.Add($h.Path) }
            }
        } elseif ([GMNative]::Freeze($h.Pid)) {
            $n++
            $script:Session.Frozen[$h.Pid] = $h.Name
        }
    }
    if ($Action -eq 'Kill') { Write-Log ('killed {0} x{1} (your call)' -f $Name, $n) 'Red' }
    else { Write-Log ('froze {0} x{1} (your call) - unfrozen when you disengage' -f $Name, $n) 'Magenta' }
    if ($script:Session) { Save-State }
}

# ------------------------------- export (logs for tuning) -------------------------------

# Bundle the last few sessions + system info into one zip you can send to whoever helps you tune RECON.
# Your Windows user name and PC name are replaced with <user> / <pc> in every file.
function Invoke-Export([int]$Sessions = 5) {
    $exportDir = Join-Path $PSScriptRoot 'exports'
    $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm'
    $work = Join-Path $env:TEMP ('recon-export-' + $stamp)
    $zip = Join-Path $exportDir ('recon-report_{0}.zip' -f $stamp)
    if (-not (Test-Path -LiteralPath $exportDir)) { New-Item -ItemType Directory -Path $exportDir -Force | Out-Null }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Path (Join-Path $work 'sessions') -Force | Out-Null

    $user = $env:USERNAME
    $pc = $env:COMPUTERNAME
    $clean = {
        param([string]$Text)
        if ($user) { $Text = $Text -replace [regex]::Escape($user), '<user>' }
        if ($pc) { $Text = $Text -replace [regex]::Escape($pc), '<pc>' }
        return $Text
    }

    $r = New-Object System.Text.StringBuilder
    function Add-Line([string]$s) { [void]$r.AppendLine($s) }

    Add-Line ('R.E.C.O.N. report  {0}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm'))
    Add-Line ''
    Add-Line '== system =='
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        Add-Line ('windows      {0} (build {1})' -f $os.Caption, $os.BuildNumber)
    } catch {}
    try { Add-Line ('cpu          ' + ((Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1).Name).Trim()) } catch {}
    Add-Line ('ram          {0:N1} GB total, {1:N1} GB free now' -f ([GMNative]::TotalMB() / 1024.0), ([GMNative]::AvailableMB() / 1024.0))
    try {
        foreach ($g in (Get-CimInstance Win32_VideoController -ErrorAction Stop)) { Add-Line ('gpu          {0}  driver {1}' -f $g.Name, $g.DriverVersion) }
    } catch {}
    Add-Line ('power plan   ' + (Get-PlanName ([GMNative]::GetActiveScheme())))
    try {
        $hags = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' -Name HwSchMode -ErrorAction Stop).HwSchMode
        $hagsText = 'off'
        if ($hags -eq 2) { $hagsText = 'on' }
        Add-Line ('gpu sched    HAGS ' + $hagsText)
    } catch { Add-Line 'gpu sched    HAGS default' }
    try {
        $gm = (Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\GameBar' -Name AutoGameModeEnabled -ErrorAction Stop).AutoGameModeEnabled
        $gmText = 'on'
        if ($gm -eq 0) { $gmText = 'off' }
        Add-Line ('game mode    ' + $gmText)
    } catch { Add-Line 'game mode    on (default)' }

    Add-Line ''
    Add-Line '== network =='
    $nic = Get-PrimaryNic
    if ($nic) {
        Add-Line ('link         {0} via {1}' -f (Get-LinkText $nic), $nic.Name)
        try {
            $na = Get-NetAdapter -Name $nic.Name -ErrorAction Stop
            Add-Line ('adapter      {0}  driver {1} ({2})' -f $na.InterfaceDescription, $na.DriverVersion, $na.DriverDate)
        } catch {}
        if ($nic.Kind -eq 'WIFI') { $wi = Get-WifiInfo; Add-Line ('wi-fi        signal {0} band {1} {2}' -f $wi.Signal, $wi.Band, $wi.Radio) }
        try {
            Add-Line 'adapter settings:'
            foreach ($p in (Get-NetAdapterAdvancedProperty -Name $nic.Name -ErrorAction Stop)) {
                Add-Line ('  {0,-34} {1,-22} ({2})' -f $p.DisplayName, $p.DisplayValue, $p.RegistryKeyword)
            }
        } catch {}
        Add-Line ('tuned        ' + [string](Test-Path -LiteralPath (Get-NetBackupFile $nic.Name)))
    } else { Add-Line 'no active connection' }

    Add-Line ''
    Add-Line '== recon setup =='
    Add-Line ('game names   ' + ($GameNames -join ', '))
    Add-Line ('other apps   ' + $OtherApps + '   interval ' + $Interval + ' s   respawn limit ' + $RespawnLimit)
    Add-Line ('priority     ' + $GamePriority + '   ifeo set: ' + [string](@($GameNames | Where-Object { Test-Path -LiteralPath (Join-Path (Get-IfeoKey $_) 'PerfOptions') }).Count -gt 0))
    $helperState = 'not installed'
    if (Test-Path -LiteralPath $HelperFile) {
        $helperState = 'installed (old version)'
        try { if ((Get-Content -LiteralPath $HelperFile -Raw) -match 'RECON helper v4') { $helperState = 'installed (v4)' } } catch {}
    }
    Add-Line ('helper       ' + $helperState)
    Add-Line ('network      ping {0}  spike {1} ms  hog {2} MB/s  overlay {3}  wifi scan pause {4}' -f $PingTarget, $SpikeMs, $HogMBps, $script:OverlayOn, $WifiScanPause)
    Add-Line ('keep apps    ' + ($KeepApps -join ', '))
    Add-Line ('freeze apps  ' + ($FreezeApps -join ', '))
    Add-Line ('keep system  ' + (@($KeepSystemSet) -join ', '))

    Add-Line ''
    Add-Line '== what engage would do right now =='
    try {
        $snap = Get-Snapshot
        $plan = Get-Plan $snap (Find-Game $snap) $null 0
        foreach ($grp in ($plan | Group-Object Action | Sort-Object Name)) {
            $names = ($grp.Group | Group-Object Name | Sort-Object Name | ForEach-Object { '{0} x{1}' -f $_.Name, $_.Count }) -join ', '
            Add-Line ('{0,-7} {1}' -f $grp.Name.ToUpperInvariant(), $names)
        }
    } catch { Add-Line ('(scan failed: {0})' -f $_.Exception.Message) }

    Add-Line ''
    Add-Line '== console events (this run) =='
    foreach ($e in $script:Events) { Add-Line $e }

    Set-Content -LiteralPath (Join-Path $work 'report.txt') -Value (& $clean $r.ToString()) -Encoding UTF8

    # last N sessions (log + csv)
    $copied = 0
    if (Test-Path -LiteralPath $LogDir) {
        $logs = @(Get-ChildItem -LiteralPath $LogDir -Filter 'session_*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First $Sessions)
        foreach ($l in $logs) {
            foreach ($f in @($l.FullName, [System.IO.Path]::ChangeExtension($l.FullName, '.csv'))) {
                if (Test-Path -LiteralPath $f) {
                    $txt = Get-Content -LiteralPath $f -Raw -ErrorAction SilentlyContinue
                    if ($null -ne $txt) {
                        Set-Content -LiteralPath (Join-Path (Join-Path $work 'sessions') ([System.IO.Path]::GetFileName($f))) -Value (& $clean $txt) -Encoding UTF8
                    }
                }
            }
            $copied++
        }
    }
    $svcLog = Join-Path $FlagDir 'services.log'
    if (Test-Path -LiteralPath $svcLog) {
        $txt = Get-Content -LiteralPath $svcLog -Tail 200 -ErrorAction SilentlyContinue
        Set-Content -LiteralPath (Join-Path $work 'services.log') -Value (& $clean (($txt) -join "`r`n")) -Encoding UTF8
    }

    try {
        Compress-Archive -Path (Join-Path $work '*') -DestinationPath $zip -Force -ErrorAction Stop
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        Write-Log ('exported {0} session(s) + system report -> {1}' -f $copied, $zip) 'Green'
        Write-Host '  your user name and PC name were replaced with <user> / <pc>.' -ForegroundColor DarkGray
        try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"{0}"' -f $zip) } catch {}
    } catch {
        Write-Log ("export failed: {0}  (files left in {1})" -f $_.Exception.Message, $work) 'DarkYellow'
    }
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
    Update-NetStats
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

    $netColor = 'White'
    if ($script:Net) {
        $netText = 'ping {0} ms  jit {1}  loss {2}%  DL {3:N1} MB/s' -f $script:Net.ms, $script:Net.jit, $script:Net.loss, [double]$script:Net.down
        $netColor = 'Green'
        if ([int]$script:Net.ms -lt 0 -or [int]$script:Net.ms -ge 100 -or [double]$script:Net.loss -ge 3) { $netColor = 'Red' }
        elseif ([int]$script:Net.ms -ge 60 -or [double]$script:Net.loss -gt 0) { $netColor = 'Yellow' }
    } else {
        $netText = (Get-LinkText (Get-PrimaryNic)) + ' - live ping on engage'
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
        @('network',  $netText, $netColor),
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
        @('telemetry',       'toggle the RAM/CPU/ping lines every 20 s'),
        @('net',             'network panel: adapter, link, Wi-Fi signal, tuning'),
        @('net tune',        'apply the Ethernet or Wi-Fi profile (admin)'),
        @('net restore',     'put the original adapter settings back (admin)'),
        @('ping',            'quick test: your router vs the internet'),
        @('overlay [on|off]','in-game ping overlay (no word = toggle)'),
        @('hogs',            'what is using your connection right now'),
        @('kill <name>',     'kill an app now (freeze <name> while engaged)'),
        @('log',             'last 25 events'),
        @('export [n]',      'zip the last n sessions (default 5) + system info to send for tuning'),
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
        Write-Host ('    {0,-18}' -f $c[0]) -NoNewline -ForegroundColor Cyan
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
        'net' {
            $words = @($arg -split '\s+' | Where-Object { $_ })
            $sub = ''
            if ($words.Count -gt 0) { $sub = $words[0].ToLowerInvariant() }
            if (-not $sub) { Show-NetInfo }
            elseif ($sub -eq 'tune') {
                $nic = Get-PrimaryNic
                if (-not $nic) { Write-Host '  no active connection found.' -ForegroundColor Yellow }
                else {
                    $prof = 'ethernet'
                    if ($nic.Kind -eq 'WIFI') { $prof = 'wifi' }
                    if ($words.Count -gt 1) { $prof = $words[1].ToLowerInvariant() }
                    if ($prof -ne 'ethernet' -and $prof -ne 'wifi') { Write-Host '  usage: net tune [ethernet|wifi]' -ForegroundColor Yellow }
                    else {
                        Write-Host ('  applying the {0} profile to "{1}" in an admin window...' -f $prof, $nic.Name) -ForegroundColor DarkGray
                        Start-Elevated ('-NetTune {0} -NetAdapter "{1}"' -f $prof, $nic.Name)
                    }
                }
            }
            elseif ($sub -eq 'restore') { Start-Elevated '-NetRestore' }
            else { Write-Host '  usage: net | net tune [ethernet|wifi] | net restore' -ForegroundColor Yellow }
        }
        'ping'    { Invoke-PingTest }
        'overlay' {
            $want = -not $script:OverlayOn
            if ($arg -ieq 'on') { $want = $true } elseif ($arg -ieq 'off') { $want = $false }
            $script:OverlayOn = $want
            if (Test-NetMonitorRunning) { Stop-NetMonitor }
            # during a game the monitor keeps running (hidden if the overlay is off); in standby "on" shows it now
            if ($script:Session -or $want) { Start-NetMonitor }
            if ($want) { Write-Host '  overlay ON (top-right; shows over the game in Borderless/Windowed mode)' -ForegroundColor Green }
            else { Write-Host '  overlay OFF (ping is still logged during games)' -ForegroundColor DarkGray }
        }
        'hogs' {
            if ($script:Net) { Write-Host ('  traffic now: {0:N2} MB/s down, {1:N2} MB/s up' -f [double]$script:Net.down, [double]$script:Net.up) -ForegroundColor Cyan }
            Write-Host ('  most connections: ' + (Get-NetHogs)) -ForegroundColor Gray
            Write-Host '  (connection count, not exact bandwidth - Windows only gives per-app bandwidth to admin tools)' -ForegroundColor DarkGray
        }
        'export' {
            $n = 5
            if ($arg -match '^\d+$') { $n = [int]$arg }
            Invoke-Export $n
        }
        'kill'      { Invoke-ManualAction 'Kill' $arg }
        'freeze'    { Invoke-ManualAction 'Freeze' $arg }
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
    Write-Typed '   resource elimination & core optimization node  //  MW4  //  v4'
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

    $nic = Get-PrimaryNic
    if ($nic) { Write-BootLine 'network link' 'OK' ('{0} via {1}' -f (Get-LinkText $nic), $nic.Name) }
    else { Write-BootLine 'network link' 'WARN' 'no connection found' }
    if (Test-Path -LiteralPath $OverlayScript) {
        $ov = 'on'
        if (-not $script:OverlayOn) { $ov = 'off' }
        Write-BootLine 'net monitor' 'OK' ('ping {0} + router on engage, overlay {1}' -f $PingTarget, $ov)
    } else { Write-BootLine 'net monitor' 'WARN' 'ReconOverlay.ps1 missing' }

    if (Test-Path -LiteralPath $HelperFile) {
        $helperText = ''
        try { $helperText = Get-Content -LiteralPath $HelperFile -Raw } catch {}
        if ($helperText -match 'RECON helper v4') { Write-BootLine 'service control' 'OK' ('{0} services on standby' -f $PauseServices.Count) }
        else { Write-BootLine 'service control' 'WARN' 'from an older version - type install again' }
    }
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
        if (Test-NetMonitorRunning) { Stop-NetMonitor }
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
    if ($WifiScanPause) { $taskArgs += ' -PauseWifiScan' }
    $action = New-ScheduledTaskAction -Execute (Join-Path $env:windir 'System32\conhost.exe') -Argument $taskArgs
    $principal = New-ScheduledTaskPrincipal -UserId $me.Name -LogonType Interactive -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskPath ($TaskFolder + '\') -TaskName $TaskName -Action $action -Principal $principal -Settings $settings -Force | Out-Null
    Write-Host ('  service pausing ready: {0}' -f ($PauseServices -join ', ')) -ForegroundColor Green

    if ($WifiScanPause) {
        # safety net: if the PC dies mid-game, Wi-Fi background scanning is switched back on at login
        $restoreArgs = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{0}" -FlagFile "{1}" -RestoreWifi' -f $HelperFile, $FlagFile
        $restoreAction = New-ScheduledTaskAction -Execute (Join-Path $env:windir 'System32\conhost.exe') -Argument $restoreArgs
        $trigger = New-ScheduledTaskTrigger -AtLogOn -User $me.Name
        Register-ScheduledTask -TaskPath ($TaskFolder + '\') -TaskName 'WifiScanRestore' -Action $restoreAction -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
        Write-Host '  Wi-Fi background-scan pause ready (only does anything on Wi-Fi)' -ForegroundColor Green
    }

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
    Get-ScheduledTask -TaskPath ($TaskFolder + '\') -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false -ErrorAction SilentlyContinue
    try {
        $sched = New-Object -ComObject 'Schedule.Service'
        $sched.Connect()
        $sched.GetFolder('\').DeleteFolder($TaskFolder.TrimStart('\'), 0)
    } catch {}
    Remove-Item -LiteralPath $HelperDir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $FlagDir -Recurse -Force -ErrorAction SilentlyContinue
    foreach ($w in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.NdisPhysicalMedium -eq 9 -or [string]$_.PhysicalMediaType -match '802\.11' })) {
        netsh wlan set autoconfig enabled=yes interface="$($w.Name)" | Out-Null
    }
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

if ($NetTune -or $NetRestore) {
    if (-not (Test-Admin)) {
        $a = '-NetRestore'
        if ($NetTune) { $a = '-NetTune {0} -NetAdapter "{1}"' -f $NetTune, $NetAdapter }
        Start-Elevated $a
        return
    }
    if ($NetTune) { Invoke-NetTune $NetTune $NetAdapter } else { Invoke-NetRestore }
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
