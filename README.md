<p align="center">
  <img src="docs/recon.png" width="160" alt="RECON logo">
</p>

<h1 align="center">R.E.C.O.N.</h1>
<p align="center"><b>Resource Elimination &amp; Core Optimization Node</b><br>
A Jarvis-style game mode console for Windows. When your game starts, it clears out background bloat, and when the game closes, it puts everything back.</p>

---

Built for **Call of Duty: Modern Warfare 4**, but it works with any game: you just change one line.

When the game launches, RECON:

- **Freezes** apps that might have unsaved work (browsers, VS Code, Python, Office...). They use 0% CPU and come back exactly as they were when you quit.
- **Kills** everything else you're running except Steam, Battle.net, Discord and core Windows. Startup apps (OneDrive, G Hub...) are relaunched after the game.
- Leaves alone **anything you open yourself during the game**.
- Switches to the **High performance** power plan.
- Runs the game at **High CPU priority**.
- **Pauses** Windows Update, Search indexing, SysMain, Delivery Optimization and telemetry *(optional admin setup)*.
- Logs **RAM, CPU and ping telemetry** every 20 s to `logs\` (`.log` + `.csv`).
- **v4 network:** live ping / jitter / packet loss to your router *and* the internet, a tiny **terminal-style overlay** in the corner of the screen, **lag-spike detection** that tells you if the spike came from *your side* (PC / Wi-Fi / cable) or the *internet side*, **bandwidth-hog alerts**, and **Ethernet / Wi-Fi adapter profiles** with a backup and one-command restore.

When the game closes (after a 15-second grace period, because CoD likes to restart itself), RECON unfreezes everything, restores your power plan, restarts the paused services and relaunches the startup apps it killed.

It also has a **tray icon**. Left-click it to open the console. The icon turns from black to white while a game session is running.

<p align="center">
  <img src="docs/recon.png" width="64" alt="standby"> &nbsp;&nbsp;
  <img src="docs/recon-engaged.png" width="64" alt="engaged"><br>
  <sub>standby &nbsp;&nbsp;/&nbsp;&nbsp; engaged</sub>
</p>

## Why bother?

On a reasonably modern PC with 16 GB+ of RAM, freeing RAM barely matters, because Windows already hands cached memory to the game when it needs it. What matters is **frame-time consistency (1% lows)**. Background apps waking up, updaters, indexers and RGB software are what cause stutter, especially when your **CPU is the bottleneck**, like at 1080p with a fast GPU. RECON goes after those.

Don't expect a big jump in average FPS. What you'll notice is fewer hitches and nothing popping up mid-match.

## Requirements

- Windows 10 or 11
- Windows PowerShell 5.1 (built in, so nothing to install)
- A normal user account. **Don't run RECON as admin**: running as a normal user is what makes it physically unable to touch system processes.

## Install

1. **Download** this repo (green **Code** button > *Download ZIP*) and extract it anywhere, for example `D:\Tools\recon`.
2. If Windows blocks the files, right-click each `.ps1` / `.bat` > *Properties* > tick **Unblock**, or run this once in PowerShell inside the folder:
   ```powershell
   Get-ChildItem -Recurse | Unblock-File
   ```
3. Double-click **`Recon.bat`**. You'll see the boot sequence and the `recon ►` prompt.
4. Type **`tray`** to add the tray icon and a Start menu shortcut, and to start RECON with Windows *(recommended)*.
5. Type **`install`** and approve the admin prompt *(optional)*. This sets up service pausing and makes the game always start at High priority. You only need to do it once.
6. Type **`scan`** to see exactly what RECON would freeze or kill right now, without touching anything. **Do this before your first real game.**

That's it. Leave RECON running (or let the tray start it at login) and launch your game.

## Console commands

| Command | What it does |
|---|---|
| `status` | System panel: memory, CPU, power plan, services, priority |
| `scan` | Shows what it would freeze or kill right now, without touching anything |
| `engage` | Game mode now, without waiting for the game |
| `disengage` | Stops and puts everything back |
| `keep <name>` | Never touch `<name>` this run (unfreezes it if it's frozen), e.g. `keep spotify` |
| `telemetry` | Toggles the RAM/CPU/ping lines shown every 20 s |
| `net` | Network panel: adapter, link speed, Wi-Fi signal/band, tuning status |
| `net tune [ethernet\|wifi]` | Applies the adapter profile (admin, connection drops ~5 s). Picks the right one automatically if you leave it out |
| `net restore` | Puts the original adapter settings back |
| `ping` | Quick test: your router vs the internet, with a verdict |
| `overlay [on\|off]` | Shows or hides the in-game ping overlay (no word = toggle) |
| `hogs` | What's using your connection right now |
| `kill <name>` / `freeze <name>` | Kills an app now / freezes it until you disengage |
| `log` | Last 25 events |
| `export [n]` | Zips the last *n* sessions (default 5) plus a system/network report into `exports\`, ready to send to someone helping you tune it. Your user name and PC name are replaced with `<user>` / `<pc>` |
| `find` | Lists windowed apps, to find your game's process name |
| `restore` | Recovers after a crash or a killed window |
| `tray` | Tray icon + start with Windows |
| `install` / `uninstall` | One-time admin setup (services + priority) |
| `clear` | Cleans the screen |
| `exit` | Puts everything back and quits (Ctrl+C works too) |

Use ↑ / ↓ to scroll through earlier commands.

The same features also work as command-line switches: `Recon.bat -DryRun`, `-FindGame`, `-Restore`, `-Install`, `-Uninstall`.

## Configuration

Everything is set at the top of **`Recon.ps1`**:

| Setting | Default | Notes |
|---|---|---|
| `$GameNames` | `cod`, `mw4` | Your game's process name(s). Use `find` while the game runs to get it. |
| `$GamePathPattern` | `\Call of Duty` | Any big windowed app running from a matching folder also counts as the game |
| `$KeepApps` | Steam, Battle.net, Discord | Never touched, and neither is anything they launch |
| `$FreezeApps` | browsers, editors, Python, Office... | Frozen during the game, unfrozen after |
| `$KeepSystem` | Windows shell, AMD driver tools, audio, PowerToys, AutoHotkey, OBS | Add your own must-keep apps here |
| `$OtherApps` | `Kill` | What happens to everything else: `Kill` or `Freeze` |
| `$GamePowerPlan` | High performance GUID | Put your Ultimate Performance GUID here if you made one (`powercfg /list`) |
| `$GamePriority` | `High` | `High`, `AboveNormal`, or `''` to leave it alone |
| `$PauseServices` | 7 services | Run `install` again after editing |
| `$PingTarget` | `1.1.1.1` | Internet ping target |
| `$NetOverlay` / `$OverlayCorner` | on / `TopRight` | The in-game overlay |
| `$SpikeMs` | `40` | Ping this far above your average = lag spike |
| `$HogMBps` | `1.5` | Download rate that triggers a bandwidth warning mid-match |
| `$WifiScanPause` | on | Wi-Fi only: pause Windows background scans during games (needs `install`) |

**Using it for another game:** change `$GameNames` (and `$GamePathPattern`), then run `install` again if you used it.

## Network (v4)

### The overlay

```
RECON::NET  Ethernet 1 Gbps
PING 23ms   avg 24 jit 1.2
LOSS 0.0%   router 1ms
DL 0.21  UL 0.05 MB/s
```

It's a tiny always-on-top, **click-through** window that never takes focus from the game, and it turns into a red `SPIKE` line when one happens. It's a normal window (no injection into the game), so it only shows over MW4 in **Borderless** or **Windowed** mode, not exclusive Fullscreen. Type `overlay off` to hide it; ping is still logged.

**About "server ping":** MW4 doesn't show other apps which game server you're on, and its game traffic is UDP, which Windows won't link to a server address without admin packet capture. So RECON measures **your connection** (router plus the internet) instead. For the server number itself, turn on MW4's own *Latency* telemetry in the game settings. If your connection is clean and MW4's latency is still high, the problem is the server or matchmaking region, not your PC.

### Your side or the internet side?

Every spike is checked against your router at the same moment:

- **Router slow too** → it's **your side**: Wi-Fi, a bad cable, the PC, the adapter.
- **Router fine, internet slow** → it's **the internet side**: ISP, routing, or another device on your network using the connection.

### Adapter profiles (`net tune`)

Pick **Ethernet** or **Wi-Fi**. RECON only changes settings your adapter actually has, matches them by their standard registry keyword (so it works in any Windows language), and backs up the originals first. `net restore` puts everything back.

| Ethernet | Wi-Fi |
|---|---|
| Energy Efficient Ethernet / Green Ethernet / Gigabit Lite / power saving **off** | Packet Coalescing **off** |
| Interrupt Moderation **off** | Roaming Aggressiveness **lowest** |
| Receive Side Scaling kept **on** | Interrupt Moderation **off** (if present) |
| "Allow the computer to turn off this device" **off** | Same, plus Windows **background scans paused during games** |

### What actually lowers ping (research-backed)

1. **Bufferbloat is the #1 home-network cause of lag.** When anyone on your connection uploads or downloads, the router's queue fills and *everyone's* ping jumps. Test it at waveform.com/tools/bufferbloat. If you get a C or worse, turn on **SQM / Smart QoS** in your router. That fixes lag under load better than any PC setting.
2. **Use a cable instead of Wi-Fi.** If you have to use Wi-Fi, Windows' background network scans cause ping spikes every ~60 s on many adapters. RECON pauses them during games.
3. **Stop background downloads during matches.** RECON pauses Windows Update and Delivery Optimization and warns you about anything else downloading.
4. **Adapter tweaks are the smallest win.** Interrupt moderation and power saving are measured in microseconds. Your ping is in milliseconds. They're worth doing, but they won't turn 60 ms into 30 ms.

### Settings from "best Ethernet settings" videos that RECON does *not* copy

- **Turning off checksum offloads, Large Send Offload and RSS.** Microsoft's own tuning guide says offloads are usually beneficial, and turning them off moves that work onto your CPU, which is already the bottleneck in CPU-limited games.
- **Forcing speed/duplex.** If it doesn't match your router, you get a slower or broken link. Auto-negotiation is right on almost every modern network.
- **Maxing receive/transmit buffers.** Bigger buffers mean more queueing, which is the opposite of low latency.
- **Jumbo frames.** They don't matter for game traffic (tiny UDP packets) and they break things if the rest of your network doesn't support them.

## Things to know

- **LM Studio / local AI apps are killed on purpose.** A loaded model sits in video memory, and the game wants that memory. Move them to `$FreezeApps` if you'd rather keep them, but frozen apps keep their RAM and VRAM.
- **Logitech G Hub and other RGB software are killed during games** because they're known to cause microstutter. Your keyboard falls back to the lighting saved in its onboard memory. **If your mouse uses G Hub or other software, save your DPI to the mouse's onboard profile first**, or add the app to `$KeepSystem`.
- **Python is frozen.** If you run a bot or script you need while playing, type `keep python` or add it to `$KeepSystem`.
- **Apps that respawn** (Windows restarts some automatically) are left alone after 3 kills, so RECON doesn't waste CPU fighting them.
- **The anticheat may block changing the game's priority while it's running.** `install` sets it the reliable way through Windows' per-app setting (Image File Execution Options → `CpuPriorityClass`).
- Startup apps are relaunched only if they start from the registry `Run` keys or the Startup folder. Apps that start through a scheduled task or as Store apps won't come back until you open them yourself.

## Safety

- **Non-admin by design.** RECON only touches processes in your own session that a normal user is allowed to end. Services, system processes and elevated apps can't be touched.
- **Crash-safe.** Frozen apps, the power plan and paused services are written to `state\session.json`. If the window is closed mid-game, RECON restores what it can immediately, and the next launch (or `restore`) finishes the job.
- **Services are only stopped, never disabled.** They also come back on their own at the next reboot.
- **Uninstall:** type `uninstall` (removes the scheduled task, the helper in `Program Files\MW4GameMode` and the priority setting). Then run `powershell -ExecutionPolicy Bypass -File ReconTray.ps1 -Remove` to drop the shortcuts, and delete the folder.

### What `install` changes on your PC

- Copies a small helper script to `C:\Program Files\MW4GameMode\` (an admin-only folder, so nothing else can tamper with it)
- Creates a scheduled task `\MW4GameMode\PauseServices` that runs that helper elevated when RECON asks. It stops the listed services while the game runs and restarts them after.
- Sets `HKLM\...\Image File Execution Options\<game>.exe\PerfOptions\CpuPriorityClass` so the game starts at High priority
- If `$WifiScanPause` is on: the helper also turns Windows' Wi-Fi background scanning off during games and back on after. A second task, `\MW4GameMode\WifiScanRestore`, switches it back on at every login in case the PC shut down mid-game
- `net tune` (separate, only when you run it) changes adapter settings and saves the originals in `state\net-backup-<adapter>.json`

## How it works (short version)

- **`Recon.ps1`**: the console. A small embedded C# helper takes a cheap snapshot of all processes (name, parent, path, CPU time) every few seconds. Freezing uses `NtSuspendProcess` / `NtResumeProcess`. Process trees are followed, so anything launched by Steam, Battle.net, Discord or the game is protected.
- **`ReconTray.ps1`**: the tray icon (Windows Forms). It shows the session state and opens the console.
- **`ReconOverlay.ps1`**: the network monitor and overlay. It runs as its own small process while you play, pings every second, measures throughput on the active adapter and writes `state\net.json` for the console.
- **`icons/`**: tray / shortcut icons.

## Disclaimer

RECON is a fan-made utility. It is **not affiliated with or endorsed by Activision, Blizzard, Valve or Microsoft**. "Call of Duty" and "Modern Warfare" are trademarks of their respective owners. It doesn't modify, inject into or read the memory of any game. It only manages *your other* apps and Windows settings. Use at your own risk.

## License

[MIT](LICENSE)
