<#
  R.E.C.O.N. network monitor + overlay (v4). Started by Recon.ps1 - you don't run this yourself.

  Every second it pings your router and an internet target, works out average / jitter / packet loss,
  measures download/upload on the active adapter, detects lag spikes (and whether they came from your
  side or the internet side), writes it all to state\net.json for the console, and draws a tiny
  always-on-top, click-through, terminal-style overlay in a corner of the screen.

  It exits on its own when state\overlay.stop appears or when the RECON console closes.
  The overlay is a normal window: no injection into the game. It only shows over the game in
  Borderless / Windowed mode, not exclusive Fullscreen.
#>
param(
    [string]$StateDir,
    [int]$Owner = 0,
    [string]$Target = '1.1.1.1',
    [int]$SpikeMs = 40,
    [string]$Corner = 'TopRight',
    [switch]$Hidden
)

try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'BelowNormal' } catch {}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -Namespace ReconOverlay -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
[DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
'@

if (-not $StateDir) { $StateDir = Join-Path $PSScriptRoot 'state' }
if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }
$NetFile  = Join-Path $StateDir 'net.json'
$StopFile = Join-Path $StateDir 'overlay.stop'
Remove-Item -LiteralPath $StopFile -Force -ErrorAction SilentlyContinue

# ------------------------------- measuring -------------------------------

function Get-ActiveNic {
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

function Get-LinkText($nic) {
    if (-not $nic) { return 'offline' }
    $sp = [double]$nic.Speed
    $txt = '{0:N0}M' -f ($sp / 1e6)
    if ($sp -ge 1e9) { $txt = ('{0:0.#}G' -f ($sp / 1e9)) }
    return ('{0} {1}' -f $nic.Kind, $txt)
}

function Add-Hist($List, [int]$Value) {
    [void]$List.Add($Value)
    while ($List.Count -gt 60) { $List.RemoveAt(0) }
}

function Get-Stats($List, [int]$Last) {
    $tail = @($List | Select-Object -Last $Last)
    $ok = @($tail | Where-Object { $_ -ge 0 })
    $avg = -1.0
    $jit = 0.0
    if ($ok.Count -gt 0) { $avg = ($ok | Measure-Object -Average).Average }
    if ($ok.Count -gt 1) {
        $sum = 0.0
        for ($i = 1; $i -lt $ok.Count; $i++) { $sum += [Math]::Abs($ok[$i] - $ok[$i - 1]) }
        $jit = $sum / ($ok.Count - 1)
    }
    $loss = 0.0
    if ($tail.Count -gt 0) { $loss = 100.0 * ($tail.Count - $ok.Count) / $tail.Count }
    return [pscustomobject]@{ Avg = $avg; Jit = $jit; Loss = $loss }
}

$script:netHist = New-Object System.Collections.ArrayList
$script:gwHist  = New-Object System.Collections.ArrayList
$script:spikes  = New-Object System.Collections.ArrayList
$script:spikeId = 0
$script:lastSpikeAt = [DateTime]::MinValue
$script:lastNet = -1
$script:lastGw = -1
$script:pNet = New-Object System.Net.NetworkInformation.Ping
$script:pGw  = New-Object System.Net.NetworkInformation.Ping
$script:tNet = $null
$script:tGw  = $null
$script:tNetStart = [DateTime]::MinValue
$script:tGwStart  = [DateTime]::MinValue
$script:nic = Get-ActiveNic
$script:nicCheck = Get-Date
$script:rx = -1L
$script:tx = -1L
$script:rxAt = Get-Date
$script:down = 0.0
$script:up = 0.0

function Add-NetSample([int]$Ms) {
    $before = Get-Stats $script:netHist 30
    $spike = $null
    $sinceLast = ((Get-Date) - $script:lastSpikeAt).TotalSeconds
    if ($script:netHist.Count -ge 5 -and $sinceLast -ge 5) {
        if ($Ms -ge 0 -and $before.Avg -gt 0 -and $Ms -gt $before.Avg + $SpikeMs) { $spike = 'ping' }
        elseif ($Ms -lt 0 -and $script:lastNet -lt 0) { $spike = 'loss' }
    }
    if ($spike) {
        # router fine = the internet side; router slow/dead too = your side (PC, Wi-Fi, cable, LAN)
        $gwStats = Get-Stats $script:gwHist 30
        $where = 'isp'
        if ($script:lastGw -lt 0 -or ($gwStats.Avg -ge 0 -and $script:lastGw -gt $gwStats.Avg + 15)) { $where = 'local' }
        $script:spikeId++
        [void]$script:spikes.Add([ordered]@{
            id   = $script:spikeId
            t    = (Get-Date -Format 'HH:mm:ss')
            ms   = $Ms
            base = [int][Math]::Round([Math]::Max(0, $before.Avg))
            kind = $where
            type = $spike
        })
        while ($script:spikes.Count -gt 20) { $script:spikes.RemoveAt(0) }
        $script:lastSpikeAt = Get-Date
    }
    $script:lastNet = $Ms
    Add-Hist $script:netHist $Ms
}

function Read-PingTask($Task) {
    if ($Task.IsFaulted -or $Task.IsCanceled) { return -1 }
    try {
        $r = $Task.Result
        if ([string]$r.Status -eq 'Success') { return [int]$r.RoundtripTime }
    } catch {}
    return -1
}

function Update-Net {
    $now = Get-Date

    # finished pings -> samples (stuck ones count as lost and get a fresh Ping object)
    if ($script:tNet) {
        if ($script:tNet.IsCompleted) { Add-NetSample (Read-PingTask $script:tNet); $script:tNet = $null }
        elseif (($now - $script:tNetStart).TotalSeconds -gt 3) { Add-NetSample -1; $script:tNet = $null; $script:pNet = New-Object System.Net.NetworkInformation.Ping }
    }
    if ($script:tGw) {
        if ($script:tGw.IsCompleted) { $script:lastGw = Read-PingTask $script:tGw; Add-Hist $script:gwHist $script:lastGw; $script:tGw = $null }
        elseif (($now - $script:tGwStart).TotalSeconds -gt 3) { $script:lastGw = -1; Add-Hist $script:gwHist -1; $script:tGw = $null; $script:pGw = New-Object System.Net.NetworkInformation.Ping }
    }

    if (($now - $script:nicCheck).TotalSeconds -ge 30 -or -not $script:nic) {
        $script:nic = Get-ActiveNic
        $script:nicCheck = $now
        $script:rx = -1L
    }

    if (-not $script:tNet) {
        try { $script:tNet = $script:pNet.SendPingAsync($Target, 900); $script:tNetStart = $now } catch { Add-NetSample -1; $script:tNet = $null }
    }
    if (-not $script:tGw -and $script:nic) {
        try { $script:tGw = $script:pGw.SendPingAsync($script:nic.Gateway, 900); $script:tGwStart = $now } catch { $script:tGw = $null }
    }

    # throughput on the active adapter
    if ($script:nic) {
        try {
            $st = $script:nic.Nic.GetIPStatistics()
            $rx = [long]$st.BytesReceived
            $tx = [long]$st.BytesSent
            $secs = ($now - $script:rxAt).TotalSeconds
            if ($script:rx -ge 0 -and $secs -gt 0) {
                $script:down = [Math]::Max(0, ($rx - $script:rx) / $secs / 1MB)
                $script:up = [Math]::Max(0, ($tx - $script:tx) / $secs / 1MB)
            }
            $script:rx = $rx
            $script:tx = $tx
            $script:rxAt = $now
        } catch {}
    }

    $s = Get-Stats $script:netHist 30
    $l = Get-Stats $script:netHist 60
    $g = Get-Stats $script:gwHist 60
    $obj = [ordered]@{
        t      = (Get-Date -Format 'HH:mm:ss')
        kind   = $(if ($script:nic) { $script:nic.Kind } else { 'NONE' })
        name   = $(if ($script:nic) { $script:nic.Name } else { '' })
        link   = (Get-LinkText $script:nic)
        gw     = $(if ($script:nic) { $script:nic.Gateway } else { '' })
        target = $Target
        ms     = $script:lastNet
        avg    = [Math]::Round($s.Avg, 1)
        jit    = [Math]::Round($s.Jit, 1)
        loss   = [Math]::Round($l.Loss, 1)
        gwMs   = $script:lastGw
        gwLoss = [Math]::Round($g.Loss, 1)
        down   = [Math]::Round($script:down, 2)
        up     = [Math]::Round($script:up, 2)
        spikes = @($script:spikes)
    }
    try { ConvertTo-Json -InputObject $obj -Depth 4 -Compress | Set-Content -LiteralPath $NetFile -Encoding UTF8 } catch {}
    $script:view = $obj
}

# -------------------------------- drawing --------------------------------

$cGreen  = [System.Drawing.Color]::FromArgb(120, 220, 60)
$cYellow = [System.Drawing.Color]::FromArgb(240, 200, 60)
$cRed    = [System.Drawing.Color]::FromArgb(235, 70, 50)
$cGray   = [System.Drawing.Color]::FromArgb(140, 140, 140)
$cWhite  = [System.Drawing.Color]::FromArgb(230, 230, 225)
$script:view = $null
$form = $null

function Get-PingColor([double]$Ms) {
    if ($Ms -lt 0) { return $cRed }
    if ($Ms -lt 60) { return $cGreen }
    if ($Ms -lt 100) { return $cYellow }
    return $cRed
}

function Draw-Overlay($G) {
    $G.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $v = $script:view
    $x0 = 8
    $y = 5
    $lh = $script:lineH
    $cw = $script:charW

    # each line = list of (text, color) segments
    $lines = New-Object System.Collections.ArrayList
    if (-not $v) {
        [void]$lines.Add(@(@('RECON::NET  ', $cGray), @('starting...', $cWhite)))
    } else {
        $pingTxt = '---'
        if ($v.ms -ge 0) { $pingTxt = '{0}ms' -f $v.ms }
        $gwTxt = '---'
        if ($v.gwMs -ge 0) { $gwTxt = '{0}ms' -f $v.gwMs }
        $lossColor = $cGreen
        if ($v.loss -gt 0) { $lossColor = $cYellow }
        if ($v.loss -ge 3) { $lossColor = $cRed }
        [void]$lines.Add(@(@('RECON::NET  ', $cGray), @($v.link, $cWhite)))
        [void]$lines.Add(@(@('PING ', $cGray), @($pingTxt.PadRight(6), (Get-PingColor $v.ms)), @((' avg {0:0} jit {1:0.0}' -f $v.avg, $v.jit), $cGray)))
        [void]$lines.Add(@(@('LOSS ', $cGray), @(('{0:0.0}%' -f $v.loss).PadRight(6), $lossColor), @(' router ', $cGray), @($gwTxt, (Get-PingColor $v.gwMs))))
        $last = $null
        if ($v.spikes.Count -gt 0) { $last = $v.spikes[$v.spikes.Count - 1] }
        $ago = 999
        if ($last) { $ago = ((Get-Date) - [DateTime]::ParseExact($last.t, 'HH:mm:ss', $null)).TotalSeconds }
        if ($last -and $ago -ge 0 -and $ago -lt 15) {
            $where = 'ISP'
            if ($last.kind -eq 'local') { $where = 'LOCAL' }
            $what = '{0}ms' -f $last.ms
            if ($last.type -eq 'loss') { $what = 'LOSS' }
            [void]$lines.Add(@(@('SPIKE ', $cRed), @(('{0} {1} {2:0}s ago' -f $what, $where, $ago), $cYellow)))
        } else {
            [void]$lines.Add(@(@('DL ', $cGray), @(('{0:0.00}' -f $v.down), $cWhite), @('  UL ', $cGray), @(('{0:0.00}' -f $v.up), $cWhite), @(' MB/s', $cGray)))
        }
    }

    foreach ($ln in $lines) {
        $x = $x0
        foreach ($seg in $ln) {
            $brush = New-Object System.Drawing.SolidBrush($seg[1])
            $G.DrawString([string]$seg[0], $script:font, $brush, [float]$x, [float]$y)
            $brush.Dispose()
            $x += ([string]$seg[0]).Length * $cw
        }
        $y += $lh
    }
}

if (-not $Hidden) {
    $form = New-Object System.Windows.Forms.Form
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
    $form.ShowInTaskbar = $false
    $form.TopMost = $true
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
    $form.BackColor = [System.Drawing.Color]::Black
    $form.Opacity = 0.80
    $script:font = New-Object System.Drawing.Font('Consolas', 9.5, [System.Drawing.FontStyle]::Bold)
    $probe = [System.Windows.Forms.TextRenderer]::MeasureText('0000000000', $script:font)
    $script:charW = [Math]::Max(5.0, ($probe.Width - 6) / 10.0)
    $script:lineH = $probe.Height
    $w = [int]($script:charW * 34 + 16)
    $h = [int]($script:lineH * 4 + 10)
    $form.Size = New-Object System.Drawing.Size($w, $h)
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $x = $b.Right - $w - 12
    $y = $b.Top + 12
    if ($Corner -like '*Left') { $x = $b.Left + 12 }
    if ($Corner -like 'Bottom*') { $y = $b.Bottom - $h - 12 }
    $form.Location = New-Object System.Drawing.Point($x, $y)
    $form.add_Paint({ param($sender, $e) Draw-Overlay $e.Graphics })

    # create the window without showing it the WinForms way (that would steal focus from the game)
    $hwnd = $form.Handle
    $ex = [ReconOverlay.Win]::GetWindowLong($hwnd, -20)
    # layered + click-through + no taskbar/alt-tab + never activates
    $ex = $ex -bor 0x80000 -bor 0x20 -bor 0x80 -bor 0x08000000
    [void][ReconOverlay.Win]::SetWindowLong($hwnd, -20, $ex)
    [void][ReconOverlay.Win]::ShowWindow($hwnd, 4)   # SW_SHOWNOACTIVATE
}

function Set-Topmost {
    if ($form) { [void][ReconOverlay.Win]::SetWindowPos($form.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x13) }   # NOSIZE|NOMOVE|NOACTIVATE
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 1000
$timer.add_Tick({
    try {
        $ownerGone = ($Owner -gt 0 -and -not (Get-Process -Id $Owner -ErrorAction SilentlyContinue))
        if ($ownerGone -or (Test-Path -LiteralPath $StopFile)) {
            $timer.Stop()
            [System.Windows.Forms.Application]::Exit()
            return
        }
        Update-Net
        if ($form) {
            Set-Topmost
            $form.Invalidate()
        }
    } catch {}
})
$timer.Start()

try {
    [System.Windows.Forms.Application]::Run()
} finally {
    $timer.Stop()
    if ($form) { $form.Dispose() }
    Remove-Item -LiteralPath $NetFile, $StopFile -Force -ErrorAction SilentlyContinue
}
