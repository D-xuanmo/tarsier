<div align="center">
  <img src="Resources/Brand/app-icon-a.svg" alt="Tarsier Logo" width="108" height="108" />
  <h1>Tarsier</h1>
  <p><strong>Lightweight, zero-dependency native macOS system monitor & diagnostics tool</strong></p>

  <p>
    <a href="https://github.com/D-xuanmo/tarsier/releases"><img src="https://img.shields.io/github/v/release/D-xuanmo/tarsier?include_prereleases&label=Release" alt="Release" /></a>
    <img src="https://img.shields.io/badge/macOS-13.0%2B-000000?logo=apple&logoColor=white" alt="macOS 13.0+" />
    <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-blue" alt="Universal Binary" />
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white" alt="Swift 6.0" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0-green" alt="AGPL-3.0" /></a>
  </p>

  <p>
    <strong>English</strong> · <a href="README_ZH.md">简体中文</a>
  </p>
</div>

---

**Tarsier** is a native macOS system monitoring application built entirely with Swift, SwiftUI, and AppKit. It combines live menu bar metrics, a pinnable popover panel, and a full-featured diagnostics main window — covering hardware telemetry, process scheduling, port & file lock inspection, startup item management, automation rules, and local history analysis — with **zero third-party dependencies**.

## Screenshots

### Dark Mode

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/processes.png" alt="Processes &amp; Hardware Overview (Dark)" /><br />
      <sub><strong>Main Window · Processes &amp; Inspector</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-cpu.png" alt="CPU Performance (Dark)" /><br />
      <sub><strong>Performance · CPU &amp; Per-Core Activity</strong></sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-memory.png" alt="Memory Performance (Dark)" /><br />
      <sub><strong>Performance · Memory &amp; Paging</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-disk.png" alt="Disk Performance (Dark)" /><br />
      <sub><strong>Performance · Disk I/O &amp; SMART</strong></sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-network.png" alt="Network Performance (Dark)" /><br />
      <sub><strong>Performance · Network &amp; Active Adapters</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-gpu.png" alt="GPU Performance (Dark)" /><br />
      <sub><strong>Performance · GPU, Power, Frequency &amp; Thermal Zones</strong></sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-sensors.png" alt="Thermal &amp; Sensors (Dark)" /><br />
      <sub><strong>Performance · Thermal, Fan Control &amp; Sensors</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/settings.png" alt="Settings &amp; Menu Bar Live Preview (Dark)" /><br />
      <sub><strong>Settings · Live Menu Bar Preview &amp; Language</strong></sub>
    </td>
  </tr>
</table>

### Light Mode

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/processes-light.png" alt="Processes &amp; Hardware Overview (Light)" /><br />
      <sub><strong>Main Window · Processes &amp; Inspector</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-cpu-light.png" alt="CPU Performance (Light)" /><br />
      <sub><strong>Performance · CPU &amp; Per-Core Activity</strong></sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-memory-light.png" alt="Memory Performance (Light)" /><br />
      <sub><strong>Performance · Memory &amp; Paging</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-disk-light.png" alt="Disk Performance (Light)" /><br />
      <sub><strong>Performance · Disk I/O &amp; SMART</strong></sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-network-light.png" alt="Network Performance (Light)" /><br />
      <sub><strong>Performance · Network &amp; Active Adapters</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-gpu-light.png" alt="GPU Performance (Light)" /><br />
      <sub><strong>Performance · GPU, Power, Frequency &amp; Thermal Zones</strong></sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-sensors-light.png" alt="Thermal &amp; Sensors (Light)" /><br />
      <sub><strong>Performance · Thermal, Fan Control &amp; Sensors</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/settings-light.png" alt="Settings &amp; Menu Bar Live Preview (Light)" /><br />
      <sub><strong>Settings · Live Menu Bar Preview &amp; Language</strong></sub>
    </td>
  </tr>
</table>

### Menu Bar Popover

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/popover.png" alt="Menu Bar Popover (Dark)" width="340" /><br />
      <sub><strong>Menu Bar Floating Popover · Dark Mode</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/popover-light.png" alt="Menu Bar Popover (Light)" width="340" /><br />
      <sub><strong>Menu Bar Floating Popover · Light Mode</strong></sub>
    </td>
  </tr>
</table>

## Key Features

### 1. Menu Bar Status & Floating Popover
- **Customizable Menu Bar Metrics**. Combine a CPU sparkline (last 18 readings), CPU usage and temperature, memory usage, download speed, battery percentage, system power and fan speeds. The battery icon reflects charge level and charging status. Preview the layout in Settings.
- **Status Indicators**: Menu bar readings use the system text color. An orange line appears under the CPU temperature at 68°C and turns red at 82°C. An orange underline also marks each manually controlled fan’s speed. The menu bar icon shows an alert when CPU usage reaches 85% or temperature reaches 82°C.
- **Quick Popover**: Left-click the menu bar icon to toggle the popover (with one-click pin support) or right-click for a quick menu. Includes a 2×3 hardware overview grid, a live thermal & fan strip, plus **Processes**, **Ports**, **File Locks**, and **Thermals** quick tabs. Typing `:port` (e.g. `:3000`) in the search box automatically switches to the listening ports list.

### 2. Process Management & Scheduling
- **Three View Modes**: Switch effortlessly between **Apps** (grouped by `.app`), **Tree**, and **List** views. Sort by Name, PID, CPU, Memory, Disk Read/Write, Threads, or Handles, and filter by **Apple / Rosetta** architecture or high-load processes.
- **Process Inspector**: Inspect executable paths, launch command lines, associated TCP/UDP ports, architecture, and scheduling attributes (`Nice`, Efficiency Mode).
- **Deep Diagnosis**. Select a process, click **Deep Diagnosis**, and reproduce the slowdown during the five-second sample. Review average CPU, starting and ending memory, disk rates, interrupt wakeups, active threads, hot functions, memory regions, file activity, and network transfers. For processes owned by the same user in the same app bundle, rank the top five by CPU, memory, or disk I/O. Click **Sample** to investigate a different process in the ranking.
- Sampling runs locally on demand and can be cancelled. Tarsier keeps diagnostic details out of the history database and does not upload reports. System permissions and available symbols may limit what `sample`, `vmmap`, and `nettop` can show. Stack counts do not measure CPU share. Open modes and file offset changes are clues only. Seeking also changes offsets, so per-file byte counts cannot be inferred. Brief activity may go unobserved.
- **Quick Actions**. Reveal in Finder, copy paths, toggle **Efficiency Mode**, request a quit, force quit or terminate a process tree. If permission is denied, you can retry with administrator authorization. For a process tree or batch file lock release, a single prompt covers only the restricted processes. macOS may still block the request.

### 3. Seven Hardware Performance Monitors
Use the selector at the top of Performance to view the last **2, 5, 10 or 30 minutes, or 1, 6 or 24 hours**. All charts share the selection, which defaults to 5 minutes and is remembered across launches. Ranges up to 10 minutes show live readings from the current session. Longer ranges and earlier sessions use [local snapshots](#5-local-history-analysis). Hover for sample times and values. Gaps indicate missing readings.

- **CPU**: Overall & per-logical-core line charts, independent P-Core and E-Core cluster curves, core temperatures, load averages, L1/L2 caches, and system uptime.
- **Memory**. Compare available memory with completely free memory. The memory breakdown, top five processes by memory usage and virtual memory and paging statistics adapt to the window width.
- **Disk**: Live read/write throughput, IOPS, average latency, volume capacity, and NVMe / APFS SMART health and temperature info.
- **Network**: Per-adapter live upload/download speeds, packet rates, cumulative traffic, IPv4/IPv6 addresses, MTU, and link speed.
- **GPU**: Overall device utilization, Renderer & Tiler load, VRAM footprint, real-time GPU power & frequency, and multi-zone GPU thermal sensors.
- **Battery**: Charge percentage, live power draw/charge (W), battery health, cycle count, design/full capacity, voltage/current, and power adapter wattage (automatically switches to AC mode on desktop Macs).
- **Thermal & Sensors**. View fan speeds (RPM), CPU and GPU core temperature trends, system power (W) and a chassis thermal map. Choose a preset or set custom fan speeds. The first adjustment prompts you to install the [fan control helper](#permissions--privacy).
- **Quitting with manual fan speeds**. Choose **Restore Auto & Quit** before quitting or installing an update. If you cancel authorization or Tarsier cannot restore and verify automatic control, the app stays open and installation does not start. **Quit Without Restoring** keeps the manual settings.

### 4. System Diagnostics Toolbox
- **Ports & Connections**. Browse TCP listeners, bound UDP ports and active connections. Search by local or remote address, PID or process name, or enter `:3000` for an exact port match. Refresh rescans running processes. When process access is limited, Tarsier adds read-only entries from macOS `nettop`, showing QUIC connections as UDP. For verified entries, **Release** asks the owning process to quit.
- **File Locks**: Drag and drop any file, folder, or un-ejectable external drive into the window (or menu bar popover) to locate locking processes and release them individually or all at once.
- **Startup Items & Services**: Scan user `LaunchAgents`, system `LaunchAgents`, and `LaunchDaemons`, inspect live running status and triggers, preview `.plist` files (automatically converting binary plists to readable XML), and start/stop user agents directly.
- **Efficiency suggestions** appear in the menu bar and popover by default on Macs with both performance and efficiency cores. A process owned by the current user must spend at least 60 seconds in the background, average at least 80% of one CPU core for 30 seconds, spend half or more of its CPU time on performance cores, and still be using them. Suggestions require battery power, at least 60% system CPU usage, or thermal pressure. Foreground apps, apps with power assertions and their subprocesses are excluded.
- Use Automation to turn off suggestions, unmute apps or opt in to silent system notifications. Tarsier combines suggestions into at most one notification every 30 minutes across all apps, skips notifications while the popover is open and withdraws stale suggestions. Choosing Enable Efficiency Mode applies background scheduling to the selected process only. Tarsier restores that change when the app returns to the foreground, the load and power conditions clear for 60 seconds, suggestions are disabled, the Mac sleeps or Tarsier quits normally. The system decides which cores to use.
- **Automation Rules**: Define rules by process name or path keyword to automatically apply **Efficiency Mode** or adjust priority (`Nice +15` / `Nice -5`) when matching processes launch, complete with hit counters and last-triggered timestamps.

### 5. Local History Analysis

While running, Tarsier saves a snapshot about every 10 seconds in a local SQLite database (WAL mode, `~/Library/Application Support/Tarsier/history.sqlite`). Settings lets you keep 3, 7 (default), 14 or 30 days of history or clear the database.

- **Find a peak.** Choose the last hour, 24 hours, 7 days, 30 days or a custom interval. CPU, memory, GPU and combined disk throughput cards show peaks and averages across all available readings in the range. Click a card to inspect the peak.
- **Explore trends.** Switch between CPU and memory, GPU, combined or separate disk reads and writes, network traffic, temperatures, fastest fan speed and power. Hover for readings, click to select a snapshot, drag to zoom in or step back out. Details missing from older snapshots stay blank.
- **Filter events.** Consecutive samples form an event when CPU, memory or GPU usage reaches 90%, CPU or GPU temperature reaches 90°C, or combined disk throughput reaches 100 MB/s. A missing reading or a gap over 30 seconds ends the event. Filter by metric or show only sustained events. Click a row to inspect the peak. Use the top CPU process at that instant as a starting point for investigation.
- **Trace processes.** Each snapshot includes the five busiest processes by CPU and any other observed process using at least 80% CPU or 20% of physical memory. Search by name or PID, sort by peak CPU, high-load sample count or cumulative time, and click to inspect a process’s CPU trend. Time counts only adjacent high readings up to 30 seconds apart. Missing readings stay blank. Older records contain just the top five, grouped by name and PID. New records also distinguish process start times.

### 6. Low Overhead & Native Experience
- **Visibility-Aware Throttling**: Automatically pauses heavy collectors (such as port scanning and process tree building) when windows and popovers are closed, and uses timer coalescing to minimize background wakeups and battery impact.
- **Preferences & Localization**: Instant Chinese / English language switching (with System auto-detection), Light / Dark / System appearance, configurable refresh intervals (`0.5s` / `1.0s` / `2.0s` / `5.0s`), hide Dock icon when main window closes, launch at login, and GitHub Releases update checking.
- **On battery**, the menu bar refreshes at most once every 2 seconds while both the main window and popover are closed or minimized. Opening either or connecting power restores the selected interval. History snapshots continue about every 10 seconds.

---

## Installation & Usage

### System Requirements
- **OS**: macOS 13.0 (Ventura) or later
- **Architecture**: Apple Silicon (M-series) & Intel Mac (Universal Binary)

### Option 1: Download Prebuilt App (Recommended)
1. Download the latest `Tarsier-<version>-universal.dmg` (or `.zip`) from [GitHub Releases](https://github.com/D-xuanmo/tarsier/releases).
2. Open the `.dmg` and drag **Tarsier.app** into your `Applications` folder.

> **First Launch Note**: Release builds are currently ad-hoc signed. If macOS displays an "unverified developer" or "app is damaged" warning on first launch, remove the quarantine attribute in Terminal and open it again:
> ```bash
> xattr -cr /Applications/Tarsier.app
> ```

### Option 2: Build from Source
Requires **Xcode** (or Command Line Tools with Swift 6.0+).

```bash
git clone https://github.com/D-xuanmo/tarsier.git
cd tarsier

# Build Release for the current architecture
./scripts/build-app.sh release

# Build a Universal Binary (arm64 + x86_64)
BUILD_UNIVERSAL=1 ./scripts/build-app.sh release

# Launch the built app
open build/Tarsier.app
```

`scripts/build-app.sh` supports the following optional arguments and environment variables:
- First argument: build configuration — `release` (default) or `debug`
- `BUILD_UNIVERSAL=1`: build a universal `arm64 + x86_64` binary
- `APP_VERSION` / `APP_BUILD`: override version and build numbers written into `Info.plist`
- `CODESIGN_IDENTITY`: custom code-signing identity (defaults to `-` for ad-hoc signing)

---

## Project Structure

```text
tarsier/
├── Package.swift                        # SwiftPM manifest (macOS 13+, zero third-party deps)
├── Resources/
│   ├── Info.plist                       # App metadata (LSUIElement menu bar app)
│   ├── AppIcon.icns                     # macOS app icon
│   └── Brand/                           # Brand & menu bar SVG assets
├── docs/screenshots/                    # App screenshots for README
├── scripts/
│   └── build-app.sh                     # Script to compile and assemble Tarsier.app
├── .github/workflows/
│   └── release.yml                      # Tag-triggered Universal DMG/ZIP GitHub Release workflow
├── Sources/TarsierFanCore/              # Fan protocol, local communication and AppleSMC writes
├── Sources/TarsierFanHelper/            # On-demand fan control helper
└── Sources/Tarsier/
    ├── App/                             # App entry, menu bar, popover/main window, settings, localization & updates
    ├── CoreMetrics/                     # Native telemetry, process/port/file-lock scanners, startup & SQLite history
    └── UI/
        ├── Popover/                     # Menu bar popover panel
        ├── MainWindow/                  # Processes, Performance, Ports, File Locks, History, Startup, Rules & Settings views
        └── Components/                  # Wave charts, heat cells, segmented controls, glass surfaces & brand marks
```

## Technical Implementation

Tarsier uses macOS system frameworks directly and requires no third-party packages.

- **UI Layer**: `SwiftUI` + `AppKit` (`NSStatusItem`, `NSPopover`, `NSVisualEffectView`)
- **CPU / Memory**: `Darwin` / `Mach` / `sysctl`
- **Processes / Ports / File Locks**: `libproc` (`proc_pidinfo`, `proc_pidfdinfo`) and `setpriority`
- **Thermals / GPU / Battery / Disk**: `IOKit` (AppleSMC primary + IOHID sensor fallback, IOAccelerator, IOPowerSources, NVMe SMART)
- **Network Interfaces**: BSD `getifaddrs`
- **History & System Integration**: Built-in `SQLite3` (WAL mode), `ServiceManagement` (`SMAppService`), and `launchctl`

## Permissions & Privacy

- **Fan control helper**. With administrator approval, Tarsier installs a system-wide helper. `launchd` starts it on demand and it exits when idle. Passwordless control is limited to the macOS account that requested authorization. Other programs running under that account can also use the helper. Other accounts need administrator approval for each adjustment. Authorizing a new account replaces the previous authorization.
- **Update or remove the helper**. If you installed an older helper, go to **Settings → Fan Control Privileges** and choose **Update** or **Revoke & Remove**. Updating the app alone leaves the old helper's permissions in place. Remove the helper before deleting the app.
- **System Protection**: Due to macOS SIP and standard user privileges, certain system processes only expose basic metadata, and system-level `LaunchDaemons` cannot be started or stopped directly without elevation.
- **Local-First Privacy**: All telemetry and history records stay strictly on your Mac — no ads, no analytics, and no data upload. The only outbound network request is the optional update check against the public GitHub Releases API (which can be disabled in Settings).

## License

Licensed under the **GNU Affero General Public License v3.0 (AGPL-3.0)**. See [LICENSE](LICENSE) for details.
