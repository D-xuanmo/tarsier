<div align="center">
  <img src="Resources/Brand/app-icon-a.svg" alt="Tarsier Logo" width="108" height="108" />
  <h1>Tarsier</h1>
  <p><strong>A native system manager for macOS</strong></p>

  <p>
    <a href="https://github.com/D-xuanmo/tarsier/releases"><img src="https://img.shields.io/github/v/release/D-xuanmo/tarsier?include_prereleases&label=Release" alt="Release" /></a>
    <img src="https://img.shields.io/badge/macOS-13.0%2B-000000?logo=apple&logoColor=white" alt="macOS 13.0+" />
    <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-blue" alt="Apple Silicon &amp; Intel" />
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white" alt="Swift 6.0" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0-green" alt="AGPL-3.0" /></a>
  </p>

  <p>
    <strong>English</strong> · <a href="README_ZH.md">简体中文</a>
  </p>
  <p>
    <a href="https://github.com/D-xuanmo/tarsier/releases">Download Tarsier</a> · <a href="#installation">Installation</a> · <a href="#permissions-and-privacy">Permissions and privacy</a>
  </p>
</div>

Tarsier lives in your menu bar. Check load and temperature at a glance, then open the main window to investigate a slowdown, find large folders, uninstall apps or run maintenance tools. Monitoring and history analysis run locally, with no third-party dependencies.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en/storage-dark.webp" />
  <img src="docs/screenshots/en/storage-light.webp" alt="Storage lists the disk space used by built-in Mac apps alongside a bubble chart sized by allocated space" width="100%" />
</picture>
<p align="center"><sub>Storage · A scan of the built-in macOS applications folder · <a href="docs/screenshots/en/storage-light.webp">Light</a> · <a href="docs/screenshots/en/storage-dark.webp">Dark</a></sub></p>

> These screenshots show the development build. Check the [release notes](https://github.com/D-xuanmo/tarsier/releases) for features available in each download.

## Where did the disk space go?

Drop a folder into **Storage** or select a volume to scan. Bubbles, a sunburst and a treemap show the space allocated on disk. Click a folder to drill down, or open **Large Files** to see the 100 largest files that occupy at least 1 MiB each.

Click the skipped folder count to see why folders were skipped and copy their paths. Approve **Scan as Admin** to retry those folders in read-only mode and merge the results into the original scan. Some system-protected folders may remain inaccessible.

Disk sizes use decimal units. Available space includes purgeable APFS space. Hover over the Disk card for a breakdown. The menu bar panel highlights low space in color.

- **Review cleanup candidates.** Compare Xcode build products, package and browser caches, logs and old installers in **Cleanup**. Each entry shows its size and what happens if you remove it. Rebuildable caches and release archives have different review labels.
- **Uninstall an app.** In **Uninstaller**, review the app bundle, preferences, containers, caches and startup items together. Check shared containers and items with uncertain ownership individually. If you already removed the app, use **Orphan Leftovers** to look for remaining files.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en/cleanup-dark.webp" />
  <img src="docs/screenshots/en/cleanup-light.webp" alt="Cleanup lists the sizes of caches and archives with Xcode Archives marked for review and left unchecked" width="100%" />
</picture>
<p align="center"><sub>Cleanup · Compare the recommendations for Xcode build caches and release archives · <a href="docs/screenshots/en/cleanup-light.webp">Light</a> · <a href="docs/screenshots/en/cleanup-dark.webp">Dark</a></sub></p>

**Moving to Trash and emptying Trash are separate actions.** Cleanup and Uninstaller move selected items to Trash. Click the Trash icon on the menu bar panel’s Disk card to review the item count and size of your home folder’s Trash. Emptying Trash permanently deletes files, requires its own confirmation and cannot be combined with other cleanup actions. If the contents have changed since the scan, rescan and review them again.

## What slowed down my Mac?

Open **History Analysis**, choose a time range and click **Peak CPU** to see the snapshot at that moment. In this example, `swift-frontend` tops the process list when CPU usage hits 100%. That gives you a process to sample the next time it happens. Drag across the chart to zoom in. Gaps indicate missing samples.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en/history-dark.webp" />
  <img src="docs/screenshots/en/history-light.webp" alt="History Analysis shows a selected CPU peak, the memory trend, a system snapshot and the busiest processes at that moment" width="100%" />
</picture>
<p align="center"><sub>History Analysis · Match a spike in system load to the processes running at the time · <a href="docs/screenshots/en/history-light.webp">Light</a> · <a href="docs/screenshots/en/history-dark.webp">Dark</a></sub></p>

| Symptom | Where to look |
| --- | --- |
| An app is slow right now | In **Processes**, switch between grouped apps, a process tree and a flat list. Select a process, click **Deep Diagnosis** and reproduce the problem during the five-second sample. |
| Fans are loud or the battery drains quickly | Compare CPU, memory, disk, network, GPU, battery and thermal charts in **Performance**. Supported Macs also show a chassis heat map, fan speeds and NVMe SMART data. |
| A development server reports a busy port | Enter `:3000` in **Ports** for an exact match. Once you verify the owner, **Release** asks that process to quit. |
| A file won’t move or a disk won’t eject | Drop a file, folder or external drive into **File Locks** to see which processes are using it. Save your work before releasing locks. |
| An app keeps starting in the background | **Processes** flags a restart and shows the new PID. In **Startup Items**, check the associated services or press ⌘V in the search field to paste a service name or executable path. Stopping all services for an app can affect its other background tasks. |

## Put everyday tools in the menu bar

Click the menu bar icon to open a panel you can pin, or right-click for shortcuts. In **Settings → Floating Panel**, choose a preset, drag cards to rearrange or resize them, and fit frequent actions into a row of icons. Search the panel by process name, PID or `:port`.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en/panel-dark.webp" />
  <img src="docs/screenshots/en/panel-light.webp" alt="Floating Panel editor with live hardware and process previews on the left and a list of available shortcuts on the right" width="100%" />
</picture>
<p align="center"><sub>Floating Panel · Combine live metrics, port lookup and shortcuts in one layout · <a href="docs/screenshots/en/panel-light.webp">Light</a> · <a href="docs/screenshots/en/panel-dark.webp">Dark</a></sub></p>

Use **Toolbox** to keep your Mac awake, lock the keyboard for cleaning, hide desktop icons or show hidden files. Set a charge limit on supported Macs. **System Proxy Inspector** shows HTTP, HTTPS, SOCKS and PAC settings for each network service. You can disable proxies for one service or all of them. You can also flush DNS, restart Wi-Fi, Finder, Dock, audio or Bluetooth services, or rebuild the Open With menu.

## Installation

Requires **macOS 13 Ventura or later** on Apple Silicon or Intel.

1. Download `Tarsier-<version>-universal.dmg` or `.zip` from [GitHub Releases](https://github.com/D-xuanmo/tarsier/releases). Verify its SHA256 digest against `SHA256SUMS.txt` from the same release.
2. Open the disk image or extract the archive, drag **Tarsier.app** into **Applications** and launch it. Click the eyes in the menu bar to open the panel.

By default, Tarsier checks GitHub Releases every 12 hours. At launch or wake, it checks once if there has never been a successful check or the last one was at least 12 hours ago. You can disable automatic checks in Settings and check manually at any time from the menu bar panel or Settings.

Click **Download Update** to download a release and confirm the restart to install it. Tarsier keeps the update reminder and the downloaded package. If you choose **Later** and quit, Tarsier checks the local cache at the next launch. Click **Continue Update** to retrieve the checksum list from GitHub, verify the saved package and confirm the restart. You can retry when back online. If the cache is missing or damaged, download the update again.

If you're running an ad hoc build of v0.1.0 or v0.1.1, follow the steps above for one manual upgrade first.

Public releases currently use ad hoc signatures, which cannot verify the publisher's identity. Check the download source and stop if macOS displays a security warning. In-app updates verify the package SHA256, app identifier, version and signature integrity. Ad hoc builds require the package to match both the GitHub release asset digest and `SHA256SUMS.txt`. Builds signed with a developer identity also verify that the publisher matches. If verification fails, Tarsier stops the update and shows the error in the app.

<details>
<summary>Build from source and run tests</summary>

Install Xcode or Command Line Tools with Swift 6.0 or later.

```bash
git clone https://github.com/D-xuanmo/tarsier.git
cd tarsier
swift test
./scripts/build-app.sh release
open build/Tarsier.app
```

The [build script](scripts/build-app.sh) defaults to `release` for the current architecture and also accepts `debug`. To include both arm64 and x86_64, run `BUILD_UNIVERSAL=1 ./scripts/build-app.sh release`. Set `APP_VERSION` and `APP_BUILD` to override the version and build numbers. `CODESIGN_IDENTITY` defaults to `-` for ad hoc signing.

</details>

## Permissions and privacy

- **Local data.** Metrics and history stay on your Mac. Tarsier uploads no telemetry. Deep Diagnosis runs on demand, keeps reports local and leaves its details out of the history database. You can disable automatic GitHub Releases update checks in Settings.
- **Full Disk Access.** Scanning some protected folders requires this permission. If Tarsier is already enabled in System Settings, relaunch it without dragging it in again. If access is still unavailable, remove the old entry with **−**, use **Show in Finder** in the guide to locate the running copy, then add it with **+**, enable it and relaunch.
- **Keyboard Lock.** When you first use Keyboard Lock after upgrading, grant Accessibility to **Tarsier KeyLock** and, if prompted, Input Monitoring. App updates reuse the installed helper while its version stays the same, so you generally only need to grant access once.
- **Startup Items.** You can start or stop user agents and third-party services in `/Library/LaunchAgents` and `/Library/LaunchDaemons`. System daemons require administrator approval. Stopping a service also requests that macOS disable automatic restarts. Use **Start** to re-enable it.
- **Privileged helper.** After administrator approval, `launchd` starts the helper on demand. Version 7 verifies both the macOS account and the authorized build’s code signature hash. It supports fan control, SMC charge limits, flushing DNS, restarting audio and Bluetooth services, and disabling system proxies.
- **Updating or removing the helper.** After changing builds or accounts, go to **Settings → Privileged Helper** and choose **Update** to reauthorize or **Revoke & Remove**. Updating the app alone leaves previous helper permissions in place. **Remove the helper before deleting Tarsier.**

## Monitoring and control details

<details>
<summary>Menu bar indicators and performance charts</summary>

- Arrange a CPU sparkline (last 18 readings), usage, temperature, memory, network speed, battery level, system power and fan speeds in Settings. CPU temperature gets an orange underline at 68°C and a red one at 82°C. An orange underline also marks each manually controlled fan. The menu bar icon alerts at 85% CPU usage or 82°C.
- **Performance** offers 2, 5, 10 and 30 minutes or 1, 6 and 24 hours. The range defaults to 5 minutes and persists across launches. Ranges up to 10 minutes use live readings from the current session. Longer ranges and earlier sessions use history snapshots. Hover for times and readings.
- Available metrics include performance and efficiency core loads, memory pressure and paging, disk IOPS and latency, per-interface network traffic, GPU engine load, battery health and cycle count. Availability depends on hardware, system version and permissions.
- **Performance → Network** shows the system chart on the left and live app traffic on the right, sorted by download speed by default. The list fits five full rows. Scroll for more apps, click a speed column to sort by download or upload, or expand an app to see its active processes and PIDs. Interface details stay expanded below. The time range applies only to charts. Live app rates use `nettop` while the Network page is open and update at most once per second. System rates combine `en` interfaces. Process counters also include local and proxy traffic, so the totals can differ.
- Choose a refresh interval of 0.5, 1, 2 or 5 seconds. When the main window and panel are hidden, expensive work such as port scanning pauses. On battery, the menu bar then refreshes at most once every 2 seconds. Opening either window or connecting power restores the chosen interval.

</details>

<details>
<summary>History snapshots and events</summary>

- While running, Tarsier saves a snapshot about every 10 seconds to the local SQLite database at `~/Library/Application Support/Tarsier/history.sqlite`. History defaults to 7 days. Choose 3, 7, 14 or 30 days in Settings or clear the database.
- Choose the last hour, 24 hours, 7 days, 30 days or a custom interval. CPU, memory, GPU and combined disk throughput cards show peaks and averages across available readings. Trends also cover network traffic, temperatures, fastest fan speed and power. Click to select a snapshot and drag to zoom.
- Consecutive readings form an event when CPU, memory or GPU usage reaches 90%, CPU or GPU temperature reaches 90°C, or combined disk throughput reaches 100 MB/s. A missing reading or a gap over 30 seconds ends the event for that metric.
- Snapshots include the five busiest processes by CPU and any other observed process using at least 80% CPU or 20% of physical memory. Search by name or PID and sort by peak CPU, high-load sample count or cumulative time. Time counts only adjacent high readings up to 30 seconds apart. Older records contain the top five grouped by name and PID. Newer records also distinguish process start times.

</details>

<details>
<summary>Process diagnosis, ports and file locks</summary>

- Filter processes by architecture or load. The inspector shows executable paths, command lines, ports and scheduling attributes. Deep Diagnosis covers CPU, memory, disk rates, wakeups, threads, hot functions, memory regions, file activity and network transfers. Compare the top five processes in the same app bundle under the same user by CPU, memory or disk I/O, then sample one of them. You can cancel a sample.
- Permissions and available symbols limit what `sample`, `vmmap` and `nettop` can show. Stack counts do not measure CPU share. File offsets also change when seeking, so they cannot tell you how many bytes a process read or wrote per file. Short samples can miss brief activity.
- **Ports** lets you search TCP listeners, bound UDP ports and active connections by address, PID or process name. Refresh rescans running processes. When access is limited, supplemental `nettop` entries are read-only and show QUIC as UDP.
- Request a quit, force quit or terminate a process tree. For a process tree or batch file lock release, a single administrator prompt covers only the restricted processes. macOS may still deny the request.

</details>

<details>
<summary>Efficiency suggestions and automation</summary>

- On Macs with both performance and efficiency cores, suggestions appear in the menu bar and panel by default. A process owned by the current user must stay in the background for at least 60 seconds, average at least 80% of one core over 30 seconds, spend at least half its CPU time on performance cores and still be using them. Suggestions require battery power, system CPU usage of at least 60% or thermal pressure. Foreground apps, apps with power assertions and their subprocesses are excluded.
- Use **Automation** to disable suggestions, unmute apps or opt in to silent notifications. Tarsier groups suggestions into at most one notification every 30 minutes, skips notifications while the panel is open and withdraws stale ones.
- Accepting a suggestion changes scheduling for the selected process only. Tarsier restores that change when the app returns to the foreground, the load and power conditions clear for 60 seconds, suggestions are disabled, the Mac sleeps or Tarsier quits normally. macOS decides which cores to use.
- Match a process name or path keyword to automatically enable Efficiency Mode or adjust priority (`Nice +15` or `Nice -5`). Each rule shows its hit count and most recent trigger time.

</details>

<details>
<summary>Fan control and charge limits</summary>

- **Auto** means macOS controls the fans, which can stop under light load. **Unknown** means Tarsier cannot confirm the control mode. Switching to manual speeds can take a few seconds. If the adjustment fails, Tarsier attempts to return the fans it switched to automatic control and reports the error.
- With manual fan speeds, choose **Restore Auto & Quit** before quitting or installing an update. If you cancel authorization or Tarsier cannot restore and verify automatic control, the app stays open and installation does not start. **Quit Without Restoring** keeps the manual settings.
- Tarsier prefers native macOS charge limits and can also use SMC on supported models. On quit, it only restores native charge settings changed during this session and left unchanged by other software.

</details>

<details>
<summary>Source layout</summary>

| Directory | Responsibilities |
| --- | --- |
| [App](Sources/Tarsier/App) | Menu bar, windows, panel layout, preferences, localization and updates |
| [UI](Sources/Tarsier/UI) | SwiftUI and AppKit views, floating panel and charts |
| [CoreMetrics](Sources/Tarsier/CoreMetrics) | Mach, libproc and IOKit collectors, storage scans, uninstall plans, startup items and SQLite history |
| [SystemTools](Sources/Tarsier/CoreMetrics/SystemTools) | Power, networking, system services and Finder tools |
| [TarsierKeyLock](Sources/TarsierKeyLock) | Standalone keyboard lock, permission checks and unlock controls |
| [CNVMeSMART](Sources/CNVMeSMART) | C and IOKit access to NVMe SMART data |
| [TarsierFanCore](Sources/TarsierFanCore) and [TarsierFanHelper](Sources/TarsierFanHelper) | Local authorization and communication, SMC control and on-demand privileged maintenance |
| [Tests](Tests/TarsierTests) and [release workflow](.github/workflows/release.yml) | Regression tests, universal DMG and ZIP builds, and checksums |

</details>

## License

[GNU Affero General Public License v3.0](LICENSE)
