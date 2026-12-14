<div align="center">
  <img src="Resources/Brand/app-icon-a.svg" alt="Tarsier Logo" width="108" height="108" />
  <h1>Tarsier</h1>
  <p><strong>轻量、零第三方依赖的原生 macOS 系统监控与排查工具</strong></p>

  <p>
    <a href="https://github.com/D-xuanmo/tarsier/releases"><img src="https://img.shields.io/github/v/release/D-xuanmo/tarsier?include_prereleases&label=Release" alt="Release" /></a>
    <img src="https://img.shields.io/badge/macOS-13.0%2B-000000?logo=apple&logoColor=white" alt="macOS 13.0+" />
    <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-blue" alt="Universal Binary" />
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white" alt="Swift 6.0" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0-green" alt="AGPL-3.0" /></a>
  </p>

  <p>
    <a href="README.md">English</a> · <strong>简体中文</strong>
  </p>
</div>

---

**Tarsier** 是一款完全使用 Swift、SwiftUI 与 AppKit 编写的原生 macOS 系统监控应用。它将菜单栏实时读数、可置顶悬浮面板与完整的系统排查主窗口融为一体，覆盖硬件监控、进程调度、端口/文件占用排查、启动项管理、自动化规则以及本地历史分析，且**无任何第三方依赖**。

## 界面预览

### 深色模式

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/processes.png" alt="进程管理与硬件概览（深色模式）" /><br />
      <sub><strong>主窗口 · 进程列表与检查器</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-cpu.png" alt="CPU 性能监控（深色模式）" /><br />
      <sub><strong>性能监控 · CPU 与各核心实时折线</strong></sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-memory.png" alt="内存性能监控（深色模式）" /><br />
      <sub><strong>性能监控 · 内存构成与分页统计</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-disk.png" alt="磁盘与 SMART 监控（深色模式）" /><br />
      <sub><strong>性能监控 · 磁盘 I/O 与 SMART 信息</strong></sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-network.png" alt="网络与活跃网卡监控（深色模式）" /><br />
      <sub><strong>性能监控 · 网络吞吐与活跃网卡</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-gpu.png" alt="GPU 多引擎与功耗主频监控（深色模式）" /><br />
      <sub><strong>性能监控 · GPU 多引擎、功耗主频与分区温度</strong></sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-sensors.png" alt="散热与传感器监控（深色模式）" /><br />
      <sub><strong>性能监控 · 散热风扇控制、整机功耗与传感器</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/settings.png" alt="偏好设置与菜单栏实时预览（深色模式）" /><br />
      <sub><strong>偏好设置 · 菜单栏实时预览与多语言切换</strong></sub>
    </td>
  </tr>
</table>

### 浅色模式

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/processes-light.png" alt="进程管理与硬件概览（浅色模式）" /><br />
      <sub><strong>主窗口 · 进程列表与检查器</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-cpu-light.png" alt="CPU 性能监控（浅色模式）" /><br />
      <sub><strong>性能监控 · CPU 与各核心实时折线</strong></sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-memory-light.png" alt="内存性能监控（浅色模式）" /><br />
      <sub><strong>性能监控 · 内存构成与分页统计</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-disk-light.png" alt="磁盘与 SMART 监控（浅色模式）" /><br />
      <sub><strong>性能监控 · 磁盘 I/O 与 SMART 信息</strong></sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-network-light.png" alt="网络与活跃网卡监控（浅色模式）" /><br />
      <sub><strong>性能监控 · 网络吞吐与活跃网卡</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-gpu-light.png" alt="GPU 多引擎与功耗主频监控（浅色模式）" /><br />
      <sub><strong>性能监控 · GPU 多引擎、功耗主频与分区温度</strong></sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/performance-sensors-light.png" alt="散热与传感器监控（浅色模式）" /><br />
      <sub><strong>性能监控 · 散热风扇控制、整机功耗与传感器</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/settings-light.png" alt="偏好设置与菜单栏实时预览（浅色模式）" /><br />
      <sub><strong>偏好设置 · 菜单栏实时预览与多语言切换</strong></sub>
    </td>
  </tr>
</table>

### 菜单栏悬浮面板

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/popover.png" alt="菜单栏悬浮面板（深色模式）" width="340" /><br />
      <sub><strong>菜单栏悬浮面板 · 深色模式</strong></sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/popover-light.png" alt="菜单栏悬浮面板（浅色模式）" width="340" /><br />
      <sub><strong>菜单栏悬浮面板 · 浅色模式</strong></sub>
    </td>
  </tr>
</table>

## 核心特性

### 1. 菜单栏状态与悬浮面板
- **可定制状态栏读数**。可组合显示 CPU 迷你波形（最近 18 次采样）、CPU 利用率与温度、已用内存、下载速度、电池电量、整机功耗和风扇转速。电池图标随电量和充电状态变化，可在设置页预览布局。
- **异常状态提示**：菜单栏读数跟随系统文字颜色。CPU 温度达到 68°C 时，数字下方显示橙线，达到 82°C 时转为红线。手动调速的风扇转速下方也会显示橙线。当 CPU 占用 ≥ 85% 或温度 ≥ 82°C 时，菜单栏图标切换为告警样式。
- **快捷悬浮窗**：左键点击状态栏图标展开浮窗（支持一键置顶），右键打开快捷菜单；内置 2×3 硬件概览卡片、实时温控与风扇状态条，以及 **Top 进程**、**监听端口**、**文件查占用**、**散热传感**四个高频快捷面板。搜索框输入 `:端口号`（如 `:3000`）可自动切换到端口列表。

### 2. 进程管理与调度控制
- **三种视图模式**：支持「应用视图（按 App 聚合）」「进程树」「平铺列表」自由切换，支持按名称、PID、CPU、内存、磁盘读写、线程数与句柄数排序，并支持按 **Apple / Rosetta** 架构及高负载进程过滤。
- **进程详情检查器**：查看可执行路径、启动命令行、当前进程关联的 TCP/UDP 端口以及架构、Nice 值等调度属性。
- **深度诊断**。选中进程后点击「深度诊断」，在约 5 秒内重现卡顿。查看该进程的平均 CPU、首尾内存、磁盘读写速率、中断唤醒、活跃线程、热点函数、内存区域、文件变化及网络收发。对同一用户、同一应用包的进程，可按 CPU、内存或磁盘读写查看前五名，点击「诊断」单独采样其中一个。
- 诊断按需在本机运行，可取消。Tarsier 不上传报告，也不将诊断明细写入历史库。调用栈、内存分布和网络分别使用系统的 `sample`、`vmmap` 和 `nettop`，受权限和符号可用性限制。热点次数不代表 CPU 占比。文件按定期观察到的打开方式和位置变化展示，跳转也会改变位置，无法据此计算单文件读写量。短时采样可能漏掉瞬时活动，分析建议仅供排查。
- **快捷操作**。支持 Finder 定位、复制路径、切换**后台能效模式**、请求退出、强制结束以及结束整个进程树。权限不足时可通过管理员授权重试。结束进程树或批量解除文件占用时，仅对受限进程合并请求一次授权。macOS 仍可能阻止操作。

### 3. 七大硬件性能监控
在「性能」顶部切换最近 **2 / 5 / 10 / 30 分钟或 1 / 6 / 24 小时**。所有图表共用一个范围，默认 5 分钟，自动记住上次选择。短时范围（最多 10 分钟）显示本次运行的实时采样，重启前的时段和更长范围使用[本地快照](#5-本地历史分析)。悬停可查看采样时间与读数，未采集的时段留空。

- **CPU**：综合 / 分逻辑处理器视图、P 核与 E 核独立利用率曲线、核心温度、负载均值、L1/L2 缓存与系统运行时长。
- **内存**。区分可用内存与完全空闲的内存。内存明细、内存占用前五的进程和虚拟内存与分页统计会随窗口宽度自动排列。
- **磁盘**：实时读写速率、IOPS、平均延迟、卷空间容量以及 NVMe / APFS SMART 健康与温度信息。
- **网络**：多网卡实时上下行速率、包速率、累计流量以及 IPv4 / IPv6、MTU 与链路速率。
- **GPU**：综合利用率、Renderer / Tiler 负载、显存使用量、实时功耗与主频，以及多路 GPU 分区温度监测。
- **电池**：电量、充放电实时功率（W）、电池健康度、循环次数、设计/最大容量、电压电流及电源适配器功率（台式 Mac 自动识别为交流电模式）。
- **散热与传感器**。查看实时风扇转速（RPM）、CPU/GPU 核心温度曲线、整机功耗（W）和机身热力图。支持预设档位和自定义调速，首次调节时会提示安装[风扇调速助手](#权限与隐私说明)。
- **手动调速时退出**。退出应用或安装更新前，可选择「恢复自动并退出」。如果取消授权、恢复失败或无法确认风扇已切回自动模式，应用会保持打开，更新也不会开始安装。选择「保持当前转速退出」会保留手动设置。

### 4. 系统排查工具箱
- **端口与连接**。查看 TCP 监听、UDP 绑定及活跃连接，按本地或远端地址、PID 或进程名检索，输入 `:3000` 精确查找端口。手动刷新会重新枚举进程。进程信息读取受限时，用 macOS 自带的 `nettop` 补充连接，补充记录仅供查看，其中 QUIC 连接按 UDP 显示。对已核实归属的端口，点击「释放端口」会请求退出对应进程。
- **文件占用排查**：将文件、文件夹或无法推出的外接硬盘直接拖入窗口（或菜单栏浮窗），快速定位占用进程，支持单个或一键解除全部占用。
- **启动项与服务**：扫描用户 `LaunchAgents`、系统 `LaunchAgents` 与 `LaunchDaemons`，实时识别运行状态与触发方式，支持 `.plist` 配置预览（自动转换二进制 plist 为可读 XML）以及用户级启动项直接启停。
- **能效建议** 默认只在菜单栏和浮窗提示。性能核与能效核并存时，当前用户的进程在后台持续至少 60 秒、近 30 秒平均 CPU 用量达到单核的 80%、至少一半 CPU 时间用在性能核上且近期仍在使用性能核，才会进入候选。还需满足电池供电、整机 CPU 使用率达到 60% 或系统存在散热压力之一。持有电源断言的应用、前台应用及相关子进程会被排除。
- 在「自动化规则」中可关闭建议、恢复已静音应用的提醒或主动开启系统通知。系统通知默认关闭，开启后静音发送，多项合并，所有应用合计每 30 分钟最多一条。打开浮窗时不发通知，建议失效后撤回。选择「开启能效模式」后只调整选中的进程，应用返回前台、系统压力条件解除满 60 秒、关闭建议、睡眠或正常退出时，会恢复通过建议更改的调度。后台调度不保证绑定某类核心。
- **自动化规则**：按进程名或路径关键字配置规则，当匹配进程出现时自动应用**后台能效模式**或调整优先级（`Nice +15` / `Nice -5`），并记录命中次数与最近触发时间。

### 5. 本地历史分析

应用运行期间约每 10 秒保存一次快照到本机 SQLite 数据库（WAL 模式，位于 `~/Library/Application Support/Tarsier/history.sqlite`）。默认保留 7 天，可在设置中改为 3 / 7 / 14 / 30 天或清空记录。

- **定位峰值**。选择近 1 小时、24 小时、7 天、30 天或自定义起止时间。CPU、内存、GPU 和磁盘总速率按范围内全部有效样本统计峰值和平均值，点击卡片跳到峰值快照。
- **查看趋势**。切换 CPU 与内存、GPU、磁盘总速率与读写分项、网络上下行、温度、最高风扇转速和功耗。悬停查看读数，点击锁定快照，拖动框选放大，可逐级缩小。旧快照没有的明细留空。
- **筛选异常事件**。整机 CPU、内存或 GPU 占用 ≥ 90%、CPU 或 GPU 温度 ≥ 90°C、磁盘读写合计 ≥ 100 MB/s 时，按指标合并连续达标的采样。缺失读数或间隔超过 30 秒会中断事件。可按指标筛选或只看持续事件，点击一行查看峰值快照。当时 CPU 最高的进程仅供排查参考。
- **追溯进程**。每次保留 CPU 前五及所有采集到的高负载进程（单进程 CPU ≥ 80% 或占整机内存 ≥ 20%）。可按名称或 PID 搜索，按 CPU 峰值、高负载采样数或累计时长排序，点击查看该进程的 CPU 趋势。时长只累计相邻两次均达标且间隔不超过 30 秒的区间。未记录的区间留空。旧记录只含 CPU 前五，按名称和 PID 归组，新记录还区分启动时间。

### 6. 低开销与原生体验
- **可见性感知节流**：窗口或浮窗关闭时自动暂停高开销采集（如端口扫描、进程树构建等），并启用定时器合并以降低后台唤醒与电量消耗。
- **偏好定制**：支持中英文实时切换（含跟随系统）、浅色 / 深色 / 跟随系统外观、刷新频率调节（0.5s / 1.0s / 2.0s / 5.0s）、主窗口关闭后隐藏 Dock 图标、登录时启动，以及基于 GitHub Releases 的更新检查。
- **电池供电**时，收起主窗口与浮窗后，菜单栏刷新间隔至少为 2 秒。重新打开窗口或接入电源后恢复所选间隔。历史快照仍约每 10 秒记录一次。

---

## 安装使用

### 系统要求
- **系统版本**：macOS 13.0 (Ventura) 及以上
- **芯片支持**：Apple Silicon（M 系列）与 Intel Mac（Universal Binary）

### 方式一：下载安装包（推荐）
1. 前往 [GitHub Releases](https://github.com/D-xuanmo/tarsier/releases) 下载最新版本的 `Tarsier-<version>-universal.dmg`（或 `.zip`）。
2. 打开 `.dmg`，将 **Tarsier.app** 拖入 `Applications` 文件夹即可启动。

> **首次启动提示**：当前发布包使用 Ad-hoc 签名。如首次打开时 macOS 提示“无法验证开发者”或“已损坏”，请在终端执行以下命令清除隔离属性后重新打开：
> ```bash
> xattr -cr /Applications/Tarsier.app
> ```

### 方式二：从源码构建
需要安装 **Xcode**（或包含 Swift 6.0+ 的 Command Line Tools）。

```bash
git clone https://github.com/D-xuanmo/tarsier.git
cd tarsier

# 构建当前架构的 Release 版本
./scripts/build-app.sh release

# 如需构建 Universal Binary（arm64 + x86_64）
BUILD_UNIVERSAL=1 ./scripts/build-app.sh release

# 启动构建产物
open build/Tarsier.app
```

`scripts/build-app.sh` 支持以下可选参数与环境变量：
- 第一个参数为构建配置：`release`（默认）或 `debug`
- `BUILD_UNIVERSAL=1`：构建 `arm64 + x86_64` 通用二进制
- `APP_VERSION` / `APP_BUILD`：覆盖写入 `Info.plist` 的版本号与构建号
- `CODESIGN_IDENTITY`：自定义代码签名身份（默认 `-` 即 Ad-hoc 签名）

---

## 项目结构

```text
tarsier/
├── Package.swift                        # SwiftPM 配置（macOS 13+，零第三方依赖）
├── Resources/
│   ├── Info.plist                       # 应用元数据（LSUIElement 常驻菜单栏）
│   ├── AppIcon.icns                     # macOS 应用图标
│   └── Brand/                           # 品牌与菜单栏 SVG 资源
├── docs/screenshots/                    # README 界面预览截图
├── scripts/
│   └── build-app.sh                     # 编译并组装 Tarsier.app 的脚本
├── .github/workflows/
│   └── release.yml                      # 打 Tag 自动构建 Universal DMG/ZIP 并发布 Release
├── Sources/TarsierFanCore/              # 调速协议、本地通信与 AppleSMC 写入
├── Sources/TarsierFanHelper/            # 按需运行的风扇调速助手
└── Sources/Tarsier/
    ├── App/                             # 应用入口、菜单栏控制、浮窗/主窗口、设置、多语言与更新检查
    ├── CoreMetrics/                     # 原生系统指标采集、进程/端口/文件占用扫描、启动项与 SQLite 历史存储
    └── UI/
        ├── Popover/                     # 菜单栏悬浮面板
        ├── MainWindow/                  # 进程、性能、端口、文件占用、历史分析、启动项、规则与设置视图
        └── Components/                  # 波形图、热力单元格、分段控件、毛玻璃卡片与品牌图标组件
```

## 技术实现

Tarsier 直接调用 macOS 系统框架完成数据采集与控制，无需第三方依赖。

- **界面层**：`SwiftUI` + `AppKit`（`NSStatusItem`、`NSPanel`、`NSVisualEffectView`）
- **CPU / 内存**：`Darwin` / `Mach` / `sysctl`
- **进程 / 端口 / 文件占用**：`libproc`（`proc_pidinfo`、`proc_pidfdinfo`）、`setpriority`
- **温度 / GPU / 电池 / 磁盘**：`IOKit`（AppleSMC 主通道 + IOHID 传感器兜底、IOAccelerator、IOPowerSources、NVMe SMART）
- **网络接口**：BSD `getifaddrs`
- **历史存储与系统集成**：系统内置 `SQLite3`（WAL 模式）、`ServiceManagement`（`SMAppService`）、`launchctl`

## 权限与隐私说明

- **风扇调速助手**。管理员授权后，Tarsier 会安装系统级助手，由 `launchd` 按需启动，空闲时自动退出。仅发起授权的 macOS 账户可免密调速，该账户下的其他程序也能调用助手。其他账户每次调速需单独授权。为新账户启用免密调速会替换原有授权。
- **更新或移除助手**。装过旧版助手的用户，请在「设置 → 风扇调速权限」中选择「更新助手」或「撤销并移除」。仅更新应用不会收回旧助手对其他账户的授权。删除应用前请先移除助手。
- **系统保护限制**：受 macOS SIP 与普通用户权限限制，部分系统级进程仅能查看基本信息，系统级 `LaunchDaemons` 暂不支持直接启停。
- **本地优先与隐私**：所有监控指标与历史记录均仅保存在本机，不会收集或上传任何遥测数据；唯一网络请求为应用更新检查（访问 GitHub Releases API，可在设置中关闭自动检查）。

## 开源协议

本项目基于 **GNU Affero General Public License v3.0 (AGPL-3.0)** 开源，详见 [LICENSE](LICENSE)。
