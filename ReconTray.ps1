<#
  R.E.C.O.N. tray icon.

  Lives in the system tray (the ^ overflow area). Green reticle = standby, red = ENGAGED.
    left-click   open the RECON console (starts it if it isn't running)
    right-click  menu: open console, open logs, exit tray

  Set up once by typing  tray  in the RECON console, or:
    powershell -ExecutionPolicy Bypass -File ReconTray.ps1 -Setup
  That makes a "RECON" Start menu shortcut and starts the tray with Windows. When the tray starts,
  it also starts the RECON console minimized, so game mode is always armed.

    -Remove   take the Start menu + startup shortcuts away again
#>
param([switch]$Setup, [switch]$Remove)

$Root        = $PSScriptRoot
$IconIdle    = Join-Path $Root 'icons\recon.ico'
$IconHot     = Join-Path $Root 'icons\recon-engaged.ico'
$StateFile   = Join-Path $Root 'state\session.json'
$ReconBat    = Join-Path $Root 'Recon.bat'
$ConsoleLnk  = Join-Path $Root 'RECON.lnk'
$StartupLnk  = Join-Path ([Environment]::GetFolderPath('Startup')) 'RECON Tray.lnk'
$MenuLnk     = Join-Path ([Environment]::GetFolderPath('Programs')) 'RECON.lnk'
$Cmd         = Join-Path $env:windir 'System32\cmd.exe'
$Conhost     = Join-Path $env:windir 'System32\conhost.exe'
$TrayArgs    = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "{0}"' -f $PSCommandPath
$ConsoleArgs = '/c ""{0}""' -f $ReconBat

function New-Shortcut([string]$Path, [string]$Target, [string]$Arguments, [string]$Icon) {
    $shell = New-Object -ComObject WScript.Shell
    $lnk = $shell.CreateShortcut($Path)
    $lnk.TargetPath = $Target
    $lnk.Arguments = $Arguments
    $lnk.WorkingDirectory = $Root
    $lnk.IconLocation = $Icon + ',0'
    $lnk.Description = 'R.E.C.O.N. - MW4 game mode'
    $lnk.Save()
}

if ($Setup) {
    if (-not (Test-Path -LiteralPath $IconIdle)) { Write-Host '  icons\recon.ico is missing - keep the icons folder next to this script.' -ForegroundColor Yellow; return }
    New-Shortcut $ConsoleLnk $Cmd $ConsoleArgs $IconIdle
    Copy-Item -LiteralPath $ConsoleLnk -Destination $MenuLnk -Force
    New-Shortcut $StartupLnk $Conhost $TrayArgs $IconIdle
    $me = [System.Diagnostics.Process]::GetCurrentProcess()
    try { $me.PriorityClass = 'Normal' } catch {}
    Start-Process -FilePath $Conhost -ArgumentList $TrayArgs -WorkingDirectory $Root
    Write-Host '  tray icon started - it starts with Windows from now on.' -ForegroundColor Green
    Write-Host '  "RECON" is in your Start menu too. New tray icons land in the ^ overflow;' -ForegroundColor Green
    Write-Host '  drag it onto the taskbar if you want it always visible.' -ForegroundColor Green
    return
}

if ($Remove) {
    Remove-Item -LiteralPath $StartupLnk, $MenuLnk, $ConsoleLnk -Force -ErrorAction SilentlyContinue
    Write-Host 'Shortcuts removed. Right-click the tray icon > Exit to close it now.' -ForegroundColor Green
    return
}

# ------------------------------- tray mode -------------------------------

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -Namespace ReconTray -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
'@

$trayMutex = New-Object System.Threading.Mutex($false, 'Local\ReconTrayIcon')
$owned = $false
try { $owned = $trayMutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
if (-not $owned) { return }   # already in the tray

try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'BelowNormal' } catch {}

function Test-ConsoleRunning {
    $m = $null
    if ([System.Threading.Mutex]::TryOpenExisting('Local\MW4GameModeWatcher', [ref]$m)) { $m.Dispose(); return $true }
    return $false
}

function Start-ReconConsole([switch]$Minimized) {
    $style = 'Normal'
    if ($Minimized) { $style = 'Minimized' }
    $me = [System.Diagnostics.Process]::GetCurrentProcess()
    try { $me.PriorityClass = 'Normal' } catch {}   # don't hand our low priority down to the console
    if ((Test-Path -LiteralPath $ConsoleLnk) -and -not $Minimized) { Start-Process -FilePath $ConsoleLnk }
    else { Start-Process -FilePath $Cmd -ArgumentList $ConsoleArgs -WorkingDirectory $Root -WindowStyle $style }
    try { $me.PriorityClass = 'BelowNormal' } catch {}
}

function Open-Console {
    if (-not (Test-ConsoleRunning)) { Start-ReconConsole; return }
    $win = Get-Process | Where-Object { $_.MainWindowTitle -like '*R.E.C.O.N.*' } | Select-Object -First 1
    if ($win) {
        $h = $win.MainWindowHandle
        if ([ReconTray.Win]::IsIconic($h)) { [void][ReconTray.Win]::ShowWindow($h, 9) }   # 9 = restore
        [void][ReconTray.Win]::SetForegroundWindow($h)
    }
}

$icoIdle = New-Object System.Drawing.Icon($IconIdle)
$icoHot  = New-Object System.Drawing.Icon($IconHot)

$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = $icoIdle
$tray.Text = 'R.E.C.O.N. - standby'
$tray.Visible = $true

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miOpen = New-Object System.Windows.Forms.ToolStripMenuItem('Open RECON console')
$miOpen.Font = New-Object System.Drawing.Font($miOpen.Font, [System.Drawing.FontStyle]::Bold)
$miOpen.add_Click({ Open-Console })
$miLogs = New-Object System.Windows.Forms.ToolStripMenuItem('Open logs folder')
$miLogs.add_Click({
    $logs = Join-Path $Root 'logs'
    if (-not (Test-Path -LiteralPath $logs)) { New-Item -ItemType Directory -Path $logs -Force | Out-Null }
    Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $logs)
})
$miExit = New-Object System.Windows.Forms.ToolStripMenuItem('Exit tray icon')
$miExit.add_Click({
    $tray.Visible = $false
    [System.Windows.Forms.Application]::Exit()
})
[void]$menu.Items.Add($miOpen)
[void]$menu.Items.Add($miLogs)
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void]$menu.Items.Add($miExit)
$tray.ContextMenuStrip = $menu

$tray.add_MouseClick({
    param($sender, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Open-Console }
})

# red reticle while a game session is active (RECON keeps state\session.json during one)
$script:Hot = $false
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 2000
$timer.add_Tick({
    $hot = Test-Path -LiteralPath $StateFile
    if ($hot -ne $script:Hot) {
        $script:Hot = $hot
        if ($hot) { $tray.Icon = $icoHot; $tray.Text = 'R.E.C.O.N. - ENGAGED' }
        else { $tray.Icon = $icoIdle; $tray.Text = 'R.E.C.O.N. - standby' }
    }
})
$timer.Start()

# keep game mode armed: start the console minimized if it isn't running yet
if (-not (Test-ConsoleRunning)) { Start-ReconConsole -Minimized }

try {
    [System.Windows.Forms.Application]::Run()
} finally {
    $timer.Stop()
    $tray.Visible = $false
    $tray.Dispose()
    try { $trayMutex.ReleaseMutex() } catch {}
}
