<div align="center">
  <img src="Resources/Brand/app-icon-a.svg" alt="Tarsier Logo" width="108" height="108" />
  <h1>Tarsier</h1>
  <p><strong>原生 Mac 系统管理工具</strong></p>

  <p>
    <a href="https://github.com/D-xuanmo/tarsier/releases"><img src="https://img.shields.io/github/v/release/D-xuanmo/tarsier?include_prereleases&label=Release" alt="Release" /></a>
    <img src="https://img.shields.io/badge/macOS-13.0%2B-000000?logo=apple&logoColor=white" alt="macOS 13.0+" />
    <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-blue" alt="Apple Silicon &amp; Intel" />
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white" alt="Swift 6.0" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0-green" alt="AGPL-3.0" /></a>
  </p>

  <p>
    <a href="README.md">English</a> · <strong>简体中文</strong>
  </p>
  <p>
    <a href="https://github.com/D-xuanmo/tarsier/releases">下载 Tarsier</a> · <a href="#安装与构建">安装与构建</a> · <a href="#权限与隐私">权限与隐私</a>
  </p>
</div>

Tarsier 常驻菜单栏，随时显示 Mac 的负载和温度。打开主窗口，就能追查刚才的卡顿、找出占空间的文件、卸载应用或维护系统。监控和历史分析都在本机完成，应用不依赖第三方软件包。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/zh-Hans/storage-dark.webp" />
  <img src="docs/screenshots/zh-Hans/storage-light.webp" alt="存储空间左侧按实际占用列出系统应用，右侧用气泡大小表示各目录占比" width="100%" />
</picture>
<p align="center"><sub>存储空间 · 这次扫描的是 macOS 自带应用目录 · <a href="docs/screenshots/zh-Hans/storage-light.webp">浅色</a> · <a href="docs/screenshots/zh-Hans/storage-dark.webp">深色</a></sub></p>

> 截图来自当前开发版。已发布版本支持的功能请以 [发行说明](https://github.com/D-xuanmo/tarsier/releases) 为准。

## 磁盘空间都去哪了？

把文件夹拖到「存储空间」，或选择一个磁盘卷开始扫描。气泡图、旭日图和树图都按实际磁盘占用展示。点击目录逐层查看，或切换到「大文件」，查看占用至少 1 MiB 的文件中最大的 100 个。

点击扫描结果中的「跳过」可查看受限原因并复制目录路径。选择「以管理员补扫」并授权后，Tarsier 会以只读方式重试这些目录，将结果并入原扫描。部分系统保护目录仍可能无法读取。

磁盘容量采用十进制单位。可用空间包含 APFS 可清除空间，悬停在磁盘卡片上可查看明细。空间不足时，浮窗会用颜色提醒。

- 在 **「空间清理」** 对比 Xcode 构建产物、包管理器缓存、浏览器缓存、日志和旧安装包。每项都列出大小和清理影响。可以重建的编译缓存和需要留存的发布归档会分开标记。
- 在 **「应用卸载」** 检查应用本体、偏好设置、容器、缓存和启动项。共享容器或归属不明的数据需要逐项核对。应用已经删除时，可单独扫描「孤儿残留」。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/zh-Hans/cleanup-dark.webp" />
  <img src="docs/screenshots/zh-Hans/cleanup-light.webp" alt="空间清理预览列出缓存和归档的大小，Xcode 归档标为建议审阅且未勾选" width="100%" />
</picture>
<p align="center"><sub>清理预览 · 对比 Xcode 编译缓存和历史归档的处理建议 · <a href="docs/screenshots/zh-Hans/cleanup-light.webp">浅色</a> · <a href="docs/screenshots/zh-Hans/cleanup-dark.webp">深色</a></sub></p>

**移至废纸篓和清空废纸篓是两步操作。** 普通清理和卸载把选中项移至废纸篓。点击浮窗磁盘卡片上的废纸篓图标，可以先核对当前用户废纸篓中的项目数量和大小。清空废纸篓会永久删除文件，需要单独确认，不能与其他清理项一起执行。如果扫描后内容发生变化，请重新扫描并核对。

## 刚才为什么卡了？

打开「历史分析」，选择时间范围，点击 **CPU 峰值** 跳到当时的快照。下图中，CPU 达到 100% 时，`swift-frontend` 排在进程列表首位。这个线索可以帮你确定下一步要采样的进程。拖动框选曲线可以放大某段时间，空白代表那段时间没有采样。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/zh-Hans/history-dark.webp" />
  <img src="docs/screenshots/zh-Hans/history-light.webp" alt="历史分析选中一次 CPU 峰值，同时展示内存趋势、时刻快照和高占用进程" width="100%" />
</picture>
<p align="center"><sub>历史分析 · 在同一时间点对照系统负载和进程 · <a href="docs/screenshots/zh-Hans/history-light.webp">浅色</a> · <a href="docs/screenshots/zh-Hans/history-dark.webp">深色</a></sub></p>

| 遇到的问题 | 从哪里查 |
| --- | --- |
| 应用正在卡顿 | 在「进程」按应用、进程树或平铺列表查看占用。选中进程，点击「深度诊断」，在约 5 秒的采样期间重现问题。 |
| 风扇响或电池掉电快 | 在「性能」对照 CPU、内存、磁盘、网络、GPU、电池和散热曲线。支持的机型还可查看机身热力图、风扇转速和 NVMe SMART 信息。 |
| 开发服务提示端口被占用 | 在「端口」输入 `:3000` 精确匹配端口。核实进程后，「释放端口」会请求它退出。 |
| 文件无法移动或磁盘无法推出 | 将文件、目录或外接磁盘拖入「文件占用」，查看哪些进程正在使用它。解除占用前先保存工作。 |
| 应用反复在后台启动 | 「进程」检测到进程重启时会提示新 PID。可跳转到「启动项与服务」核对关联服务，也可在搜索框按 ⌘V 粘贴服务名称或可执行文件路径。批量停用可能影响同一应用的其他后台任务。 |

## 把常用操作放进菜单栏

左键点击菜单栏图标展开可置顶的浮窗，右键打开快捷菜单。在「设置 → 悬浮面板内容」选择预设，拖动卡片调整顺序和宽度，或把常用工具缩成一排图标。浮窗搜索支持进程名、PID 和 `:端口号`。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/zh-Hans/panel-dark.webp" />
  <img src="docs/screenshots/zh-Hans/panel-light.webp" alt="悬浮面板编辑器左侧预览硬件读数和进程，右侧列出可添加的快捷工具" width="100%" />
</picture>
<p align="center"><sub>浮窗布局 · 在同一个面板查看负载、查端口和调用工具 · <a href="docs/screenshots/zh-Hans/panel-light.webp">浅色</a> · <a href="docs/screenshots/zh-Hans/panel-dark.webp">深色</a></sub></p>

「实用工具」提供防休眠、清洁键盘锁、桌面图标和隐藏文件开关。在支持的 Mac 上还可以设置充电上限。「系统代理速查与重置」可按网络服务查看 HTTP、HTTPS、SOCKS 和 PAC 配置，支持单独或全部关闭代理。还可以刷新 DNS、重启 Wi-Fi、访达、程序坞、音频或蓝牙服务，或重建「打开方式」列表。

## 安装与构建

支持 **macOS 13 Ventura 及以上**，适用于 Apple Silicon 和 Intel Mac。

1. 从 [GitHub Releases](https://github.com/D-xuanmo/tarsier/releases) 下载 `Tarsier-<version>-universal.dmg` 或 `.zip`，对照同一版本的 `SHA256SUMS.txt` 核对摘要。
2. 打开磁盘映像或解压缩，将 **Tarsier.app** 拖入「应用程序」并启动。在菜单栏点击眼睛图标打开浮窗。

默认每 12 小时检查一次 GitHub Releases。启动或唤醒时，若从未检查成功或距上次成功检查已满 12 小时，Tarsier 会补查一次。你可以在「设置」中关闭自动检查，随时从浮窗或「设置」手动检查。

发现新版本后，点击「下载更新」开始下载，确认重启后才会安装。Tarsier 会保留更新提示和已下载的安装包。选择「稍后重启」并退出应用后，下次启动会先校验本地缓存。点击「继续更新」时，Tarsier 会从 GitHub 重新获取校验清单，验证原包并再次请你确认重启。离线时可稍后重试，缓存丢失或损坏时需手动重新下载。

使用 v0.1.0 或 v0.1.1 临时签名版的用户需先按上述步骤手动升级一次。

当前公开发布包使用临时签名，无法通过签名确认发布者身份。请核对下载来源，遇到系统安全警告时暂停安装。应用内更新会检查安装包的 SHA256、应用标识、版本和签名完整性。临时签名版要求安装包同时匹配 GitHub Release 提供的摘要和 `SHA256SUMS.txt`，正式签名版还会核对发布者身份。校验失败时会停止更新并在应用内提示。

<details>
<summary>从源码构建和运行测试</summary>

安装带 Swift 6.0 或更新版本的 Xcode 或 Command Line Tools。

```bash
git clone https://github.com/D-xuanmo/tarsier.git
cd tarsier
swift test
./scripts/build-app.sh release
open build/Tarsier.app
```

[构建脚本](scripts/build-app.sh) 默认构建当前架构的 `release`，也可传入 `debug`。要同时构建 arm64 和 x86_64，改用 `BUILD_UNIVERSAL=1 ./scripts/build-app.sh release`。用 `APP_VERSION` 和 `APP_BUILD` 覆盖版本号和构建号，`CODESIGN_IDENTITY` 指定签名身份，默认值 `-` 表示临时签名。

</details>

## 权限与隐私

- **本地数据**。监控读数和历史保存在本机，无遥测上传。深度诊断按需运行，报告不上传，诊断明细不写入历史库。自动更新检查会访问 GitHub Releases，可在设置中关闭。
- **完全磁盘访问权限**。扫描部分受保护目录需要此权限。若系统设置中已开启 Tarsier，直接重启应用即可，无需重复拖入。若重启后仍无效，用「−」移除旧条目，通过引导浮窗的「访达定位」找到当前应用，再用「+」添加、开启并重启。
- **清洁键盘锁**。升级后首次使用时，请为「Tarsier 键盘锁」开启辅助功能，并按系统提示开启输入监控。后续主程序更新时，若键盘锁组件版本不变，通常无需重复授权。
- **启动项与服务**。可启停用户级启动项，以及 `/Library/LaunchAgents` 和 `/Library/LaunchDaemons` 中的第三方服务。启停系统级守护服务需管理员授权。停止服务时，Tarsier 还会请求 macOS 禁止其自动重启。要恢复服务，请点击「启动」。
- **系统特权助手**。管理员授权后，`launchd` 按需启动助手。第 7 版校验 macOS 账户和授权时应用的代码签名哈希，授权范围包括风扇调速、SMC 限充、刷新 DNS、重启音频和蓝牙服务，以及关闭系统代理。
- **更新和移除助手**。更换应用构建或账户后，在「设置 → 系统特权免密助手」选择「更新助手」重新授权，或选择「撤销并移除」。仅更新应用不会撤销旧助手的授权。**删除 Tarsier 前请先移除助手。**

## 采样与控制细节

<details>
<summary>菜单栏提示和性能图表</summary>

- 在设置中排列 CPU 迷你波形（最近 18 次采样）、利用率、温度、内存、网速、电量、整机功耗和风扇转速。CPU 温度达到 68°C 时下划线变橙，达到 82°C 时变红。手动调速的风扇转速也有橙色下划线。CPU 占用达到 85% 或温度达到 82°C 时，菜单栏图标显示告警。
- 「性能」可选最近 2、5、10、30 分钟或 1、6、24 小时。默认 5 分钟，记住上次选择。10 分钟以内使用本次运行的实时采样，更长范围和重启前的时段使用历史快照。悬停查看时间与读数。
- 「性能 → 网络」左侧是整机网速趋势图，右侧是应用实时网速排行。默认按下载速度降序排列，列表可完整显示五行，向下滚动查看更多应用。点表头切换下载或上传排序，点应用展开有流量的进程和 PID。下方网卡明细始终展开。时间范围只影响趋势图。应用排行仅在网络页打开时通过 `nettop` 采样，最快每秒更新一次。整机速率汇总 `en` 系列网卡，进程收发还包括本机通信和代理转发，二者合计可能不同。
- 在支持的机型上可分别查看性能核与能效核负载、内存压力和分页、磁盘 IOPS 和延迟、各网卡吞吐、GPU 引擎负载、电池健康与循环次数。可用读数取决于机型、系统版本与权限。
- 可选 0.5、1、2 或 5 秒刷新。收起主窗口和浮窗后，端口扫描等高开销采集会暂停。使用电池时，收起两个窗口后的菜单栏刷新间隔至少为 2 秒。重新打开窗口或接入电源后恢复所选间隔。

</details>

<details>
<summary>历史快照和异常事件</summary>

- 运行期间约每 10 秒将快照写入本机 SQLite 数据库 `~/Library/Application Support/Tarsier/history.sqlite`。默认保留 7 天，可在设置中选择 3、7、14 或 30 天，也可清空记录。
- 可查看近 1 小时、24 小时、7 天、30 天或自定义范围。CPU、内存、GPU 和磁盘总速率卡片按有效样本统计峰值和平均值。趋势还包括网络、温度、最高风扇转速和功耗。单击锁定快照，拖动放大。
- 整机 CPU、内存或 GPU 占用达到 90%，CPU 或 GPU 温度达到 90°C，或磁盘读写合计达到 100 MB/s 时，连续达标的样本按指标合并为事件。缺失读数或间隔超过 30 秒会中断事件。
- 每次保留 CPU 前五及所有采集到的高负载进程（单进程 CPU ≥ 80% 或占整机内存 ≥ 20%）。按名称或 PID 检索，按 CPU 峰值、高负载样本数或累计时长排序。时长仅累计相邻且间隔不超过 30 秒的达标区间。旧记录仅有 CPU 前五，按名称和 PID 归组，新记录还区分启动时间。

</details>

<details>
<summary>进程诊断、端口和文件占用</summary>

- 进程列表可按架构和负载筛选。检查器显示路径、启动命令、端口和调度属性。「深度诊断」可取消，能查看 CPU、内存、磁盘速率、唤醒、线程、热点函数、内存区域、文件变化和网络收发。同一用户、同一应用包的进程可按 CPU、内存或磁盘读写查看前五名，单独采样其中一个。
- 系统工具 `sample`、`vmmap` 和 `nettop` 的结果受权限与可用符号限制。热点次数不代表 CPU 占比。文件偏移量也会因跳转改变，无法据此计算单个文件的读写量。短时采样可能漏掉瞬时活动。
- 「端口」支持按地址、PID 或进程名搜索 TCP 监听、UDP 绑定和活跃连接。手动刷新会重新枚举进程。读取受限时，来自 `nettop` 的补充记录仅供查看，QUIC 按 UDP 显示。
- 可请求退出、强制结束或结束进程树。结束进程树和批量解除文件占用时，仅对受限进程合并请求一次管理员授权。macOS 仍可能拒绝操作。

</details>

<details>
<summary>能效建议与自动化规则</summary>

- 在同时配备性能核和能效核的 Mac 上，建议默认只显示在菜单栏和浮窗。当前用户的进程需在后台持续至少 60 秒，近 30 秒平均 CPU 占用达到单核的 80%，至少一半 CPU 时间用在性能核上且近期仍在使用性能核。还需满足电池供电、整机 CPU 占用达到 60% 或系统存在散热压力之一。前台应用、持有电源断言的应用和相关子进程会被排除。
- 「自动化规则」中可关闭建议、恢复已静音的应用或开启静默通知。系统通知默认关闭，开启后每 30 分钟最多合并发送一条，打开浮窗时不发送，建议失效后撤回。
- 接受建议只调整选中的进程。应用回到前台、压力条件解除满 60 秒、关闭建议、睡眠或正常退出时，会恢复通过建议修改的调度。具体使用哪些核心由系统决定。
- 也可按进程名或路径关键字设置规则，自动开启后台能效模式或调整优先级（`Nice +15` 或 `Nice -5`），并查看命中次数和最近触发时间。

</details>

<details>
<summary>风扇调速与充电上限</summary>

- 「系统自动」表示 macOS 控制风扇，低负载时风扇可以停转。「模式未知」表示无法确认控制状态。切换手动调速可能需要几秒钟。失败时，Tarsier 会尝试把本次已切换的风扇交回系统，并提示失败原因。
- 手动调速时，退出或安装更新前可选择「恢复自动并退出」。如果取消授权、恢复失败或无法确认已恢复自动模式，应用会保持打开，更新也不会开始安装。「保持当前转速退出」会保留手动设置。
- 充电上限优先使用 macOS 原生能力，部分机型可使用 SMC。退出时只还原本次由 Tarsier 修改且未被其他软件再次改动的原生限充设置。

</details>

<details>
<summary>源码结构</summary>

| 目录 | 职责 |
| --- | --- |
| [App](Sources/Tarsier/App) | 菜单栏、窗口、浮窗布局、偏好设置、多语言和更新 |
| [UI](Sources/Tarsier/UI) | SwiftUI 与 AppKit 主窗口、浮窗和可视化组件 |
| [CoreMetrics](Sources/Tarsier/CoreMetrics) | 通过 Mach、libproc 和 IOKit 采集数据，管理存储扫描、卸载、启动项与 SQLite 历史 |
| [SystemTools](Sources/Tarsier/CoreMetrics/SystemTools) | 电源、网络、系统服务及访达工具 |
| [TarsierKeyLock](Sources/TarsierKeyLock) | 独立运行清洁键盘锁，负责权限检查、按键拦截和解锁 |
| [CNVMeSMART](Sources/CNVMeSMART) | 使用 C 和 IOKit 读取 NVMe SMART 数据 |
| [TarsierFanCore](Sources/TarsierFanCore) 和 [TarsierFanHelper](Sources/TarsierFanHelper) | 本地授权通信、SMC 控制和按需执行的特权维护操作 |
| [测试](Tests/TarsierTests) 和 [发布流程](.github/workflows/release.yml) | 回归测试及通用版 DMG、ZIP 和校验清单的构建 |

</details>

## 开源协议

本项目采用 [GNU Affero General Public License v3.0](LICENSE)。
