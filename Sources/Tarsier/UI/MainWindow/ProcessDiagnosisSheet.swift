import SwiftUI

struct ProcessDiagnosisSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var target: ProcessItem
    @State private var attempt = 0
    @State private var result: Result<ProcessDiagnosis, ProcessDiagnosis.Failure>?
    private let monitor: SystemMonitor

    init(target: ProcessItem, monitor: SystemMonitor) {
        _target = State(initialValue: target)
        self.monitor = monitor
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: monitor.icon(for: target.bundlePath, executablePath: target.executablePath))
                    .resizable().frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("深度诊断", "Deep Diagnosis")).font(.headline)
                    Text(verbatim: "\(target.name) · PID \(target.pid)")
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if result != nil {
                    TarsierActionButton(L10n.t("重新采样", "Resample"), systemImage: "arrow.clockwise") {
                        sample(target)
                    }
                }
                Button(result == nil ? L10n.t("取消", "Cancel") : L10n.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(18)
            Divider()
            switch result {
            case .none:
                VStack(spacing: 12) {
                    ProgressView().controlSize(.regular)
                    Text(L10n.t("正在本机采样，约需 5 秒…", "Sampling locally for about 5 seconds…"))
                    Text(L10n.t("可继续操作目标应用，重现高占用。", "Reproduce the high load in the target app now."))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failure(let error):
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.title2).foregroundStyle(TarsierPalette.warning)
                    Text(error == .identity
                         ? L10n.t("无法核实进程身份。进程可能已退出或受系统保护，请重新选择。",
                                  "Could not verify this process. It may have exited or be protected. Select it again.")
                         : L10n.t("无法读取可比较的资源计数，请稍后再试。",
                                  "Comparable resource counters are unavailable. Try again later."))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .success(let report):
                ScrollView {
                    DiagnosisReportView(report: report, sample: sample)
                        .padding(18)
                }
            }
        }
        .frame(width: 660, height: 540)
        .task(id: attempt) {
            do {
                let report = try await ProcessDiagnosis.collect(target: target, groups: monitor.appGroups)
                if !Task.isCancelled { result = .success(report) }
            } catch {
                if !Task.isCancelled { result = .failure(error as? ProcessDiagnosis.Failure ?? .usage) }
            }
        }
    }

    private func sample(_ item: ProcessItem) {
        target = item
        result = nil
        attempt += 1
    }
}

struct DiagnosisReportView: View {
    let report: ProcessDiagnosis
    let sample: (ProcessItem) -> Void

    private enum Sort { case cpu, memory, disk }
    @State private var order: Sort = .cpu
    private var target: ProcessDiagnosis.Usage { report.target }
    private var combinedCPU: Double { report.members.reduce(0) { $0 + $1.cpu } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            summary
            if report.members.count > 1 || report.skipped > 0 { ranking }
            cpuActivity
            memoryActivity
            diskActivity
            networkActivity
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.t("所选进程", "Selected process")).fontWeight(.semibold)
                Spacer()
                Text(L10n.format("采样 %.1f 秒 · 100%% 代表一个核心", "%.1f s sample · 100%% per core", report.elapsed))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                metric(L10n.t("平均 CPU", "Average CPU"), percent(target.cpu), TarsierPalette.cpu)
                metric(L10n.t("结束时内存", "Final memory"), memory(target.memory), TarsierPalette.memory)
                metric(L10n.t("磁盘读取", "Disk read"), ByteFormat.speed(target.read), TarsierPalette.disk)
                metric(L10n.t("磁盘写入", "Disk write"), ByteFormat.speed(target.write), TarsierPalette.disk)
            }
            HStack {
                Text(L10n.t("内存", "Memory") + "  " + memory(target.initialMemory) + " → " + memory(target.memory))
                Spacer()
                Text(L10n.format("中断唤醒 %.1f 次/秒", "%.1f interrupt wakeups/s", target.wakeups))
            }
            .foregroundStyle(.secondary)
            Label {
                Text(guidance).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "lightbulb").foregroundStyle(TarsierPalette.accent)
            }
        }
    }

    private var guidance: String {
        if let busiest = report.members.max(by: { $0.cpu < $1.cpu }),
           busiest.id != target.id, busiest.cpu > target.cpu,
           ProcessItem.isHighCPU(combinedCPU) {
            return L10n.t("同一应用中，PID \(busiest.id) 的 CPU 占用更高（\(percent(busiest.cpu))）。可在排行中单独诊断它。",
                          "PID \(busiest.id) used more CPU in this app (\(percent(busiest.cpu))). Sample it from the ranking.")
        }
        if ProcessItem.isHighMemory(target.memory, totalMemory: ProcessInfo.processInfo.physicalMemory) {
            return L10n.t("该进程占用较多内存。任务结束后重新采样，观察内存是否释放。短时增长不能确认泄漏。",
                          "High memory use. Sample again after the task finishes to check whether memory is released. A short increase cannot establish a leak.")
        }
        if case .success(let functions) = report.stacks, let activity = functions.prefix(5).compactMap(\.activity).first {
            switch activity {
            case .javaScript:
                return L10n.t("栈顶出现 JavaScript 引擎函数。暂停页面或脚本后重新采样，对比 CPU 变化。",
                              "JavaScript engine functions appeared. Pause the page or script and compare CPU use.")
            case .python:
                return L10n.t("栈顶出现 Python 解释器函数。可逐个暂停脚本或计算任务，对比 CPU 变化。",
                              "The Python interpreter appeared. Pause scripts or compute jobs one at a time and compare CPU use.")
            case .video:
                return L10n.t("栈顶出现视频解码函数。暂停播放后重新采样，对比 CPU 变化。",
                              "Video decoding appeared. Pause playback and compare CPU use.")
            case .drawing:
                return L10n.t("栈顶出现图形绘制函数。停止动画或滚动后对比 CPU 变化。",
                              "Drawing functions appeared. Stop animation or scrolling and compare CPU use.")
            case .image:
                return L10n.t("栈顶出现图像处理函数。可在图片加载结束后进行对比。",
                              "Image processing appeared. Compare after the images finish loading.")
            case .database:
                return L10n.t("栈顶出现 SQLite 操作。结合下方文件变化排查数据库活动。",
                              "SQLite operations appeared. Check file activity below for related databases.")
            case .compression:
                return L10n.t("栈顶出现压缩或解压函数。可在文件处理结束后进行对比。",
                              "Compression or decompression appeared. Compare again after file processing.")
            }
        }
        if ProcessItem.isHighCPU(target.cpu) {
            return L10n.t("采样期间 CPU 占用较高，尚无法确认具体任务。暂停当前操作后重新采样，比较活跃线程。",
                          "High CPU use during sampling. The exact task is unclear. Pause the current action and compare active threads.")
        }
        if target.read + target.write > 0 {
            return L10n.t("系统记录到磁盘读写。可结合文件位置变化排查，单个文件的读写量无法确定。",
                          "Disk activity was recorded. Check file offsets below for clues. Per-file byte counts are unknown.")
        }
        if case .success(let snapshot) = report.network, let transfer = snapshot.transfer,
           transfer.received > 0 || transfer.sent > 0 {
            return L10n.t("该进程有网络收发。可在下方查看连接地址，并在传输结束后对比资源占用。",
                          "This process transferred data. Check the endpoints below and compare resource use after the transfer.")
        }
        return L10n.t("暂时无法确定具体任务。若问题间歇出现，请在卡顿时重新采样。",
                      "The specific task is unclear. Sample again while the slowdown is happening.")
    }

    private var ranked: [ProcessDiagnosis.Usage] {
        func weight(_ usage: ProcessDiagnosis.Usage) -> Double {
            switch order {
            case .cpu: return usage.cpu
            case .memory: return Double(usage.memory)
            case .disk: return usage.read + usage.write
            }
        }
        return report.members.sorted {
            weight($0) == weight($1) ? $0.id < $1.id : weight($0) > weight($1)
        }
    }

    private func sortHeader(_ title: String, _ field: Sort, width: CGFloat) -> some View {
        Button { order = field } label: {
            HStack(spacing: 3) {
                Text(title)
                if order == field { Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)) }
            }
            .foregroundStyle(order == field ? TarsierPalette.accent : .secondary)
            .frame(width: width, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.t("按\(title)从高到低排列", "Sort by \(title), highest first"))
    }

    private var ranking: some View {
        section(L10n.t("同一应用的进程排行", "App process ranking"), "square.stack.3d.up", TarsierPalette.memory) {
            HStack {
                Text(verbatim: target.item.appName).lineLimit(1).truncationMode(.middle)
                let count = report.members.count
                Text(L10n.t("\(count) 个进程 · CPU 合计 \(percent(combinedCPU))",
                            "\(count) processes · \(percent(combinedCPU)) total CPU"))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            HStack {
                Text(L10n.t("前 5 名", "Top 5")).foregroundStyle(.secondary)
                Spacer()
                sortHeader("CPU", .cpu, width: 62)
                sortHeader(L10n.t("内存", "Memory"), .memory, width: 75)
                sortHeader(L10n.t("磁盘读写", "Disk I/O"), .disk, width: 94)
                Color.clear.frame(width: 55, height: 1)
            }
            .font(.system(size: 11, weight: .medium))
            ForEach(ranked.prefix(5)) { row in
                HStack {
                    Text(verbatim: row.item.name).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: "PID \(row.id)").foregroundStyle(.secondary)
                    Spacer()
                    Text(percent(row.cpu)).frame(width: 62, alignment: .trailing)
                    Text(memory(row.memory)).frame(width: 75, alignment: .trailing)
                    Text(ByteFormat.speed(row.read + row.write)).frame(width: 94, alignment: .trailing)
                    Group {
                        if row.id == target.id {
                            Text(L10n.t("当前", "Current")).foregroundStyle(.secondary)
                        } else {
                            Button(L10n.t("诊断", "Sample")) { sample(row.item) }
                                .buttonStyle(.plain).foregroundStyle(TarsierPalette.accent)
                        }
                    }.frame(width: 55)
                }
            }
            if report.skipped > 0 {
                note(L10n.t("\(report.skipped) 个进程已退出或读数不可用，未计入排行。",
                            "\(report.skipped) processes exited or had unavailable readings and were excluded."))
            }
        }
    }

    private var cpuActivity: some View {
        section(L10n.t("活跃线程与热点函数", "Active threads and hot functions"), "cpu", TarsierPalette.cpu) {
            ForEach(Array(report.threads.prefix(3).enumerated()), id: \.offset) { _, thread in
                line(thread.name, "CPU " + percent(thread.cpu))
            }
            if report.threadsIncomplete {
                note(L10n.t("部分或全部线程信息不可用。", "Some or all thread data is unavailable."))
            } else if report.threads.isEmpty {
                note(L10n.t("未观察到首尾均存在且 CPU 时间增加的线程。", "No sustained thread showed an increase in CPU time."))
            }
            Divider()
            switch report.stacks {
            case .failure(let error): toolError("sample", error)
            case .success(let functions):
                if functions.isEmpty {
                    note(L10n.t("未找到可识别的热点函数，可能在等待或缺少符号。", "No identifiable hot functions. Threads may be waiting or symbols may be missing."))
                } else {
                    ForEach(Array(functions.prefix(5).enumerated()), id: \.offset) { _, entry in
                        line(entry.symbol, L10n.t("\(entry.count) 次", "\(entry.count) hits"))
                    }
                    note(L10n.t("按栈顶出现次数排序，已排除常见等待函数。次数不代表 CPU 占比。",
                                "Ranked by stack-top samples, excluding common waits. Counts do not measure CPU share."))
                }
            }
        }
    }

    private var memoryActivity: some View {
        section(L10n.t("内存分布", "Memory regions"), "memorychip", TarsierPalette.memory) {
            switch report.memoryRegions {
            case .failure(let error): toolError("vmmap", error)
            case .success(let regions):
                ForEach(Array(regions.prefix(4).enumerated()), id: \.offset) { _, region in
                    line(region.name, bytesText(region.dirty))
                }
                if regions.isEmpty {
                    note(L10n.t("没有可列出的脏页。", "No dirty pages reported."))
                } else {
                    note(L10n.t("按各区域已修改的内存页（脏页）大小排序。统计范围与进程内存占用不同。",
                                "Ranked by modified (dirty) memory pages. This measure differs from the process footprint."))
                }
            }
        }
    }

    private var diskActivity: some View {
        section(L10n.t("文件活动", "File activity"), "folder", TarsierPalette.disk) {
            ForEach(report.files.prefix(5), id: \.path) { file in
                let change = file.movements == 0 ? L10n.t("仅见打开", "Open only")
                    : L10n.t("位置变化 \(file.movements) 次", "\(file.movements) offset changes")
                line(file.path, file.mode.localizedTitle + " · " + change)
            }
            if report.filesIncomplete {
                note(L10n.t("文件列表受限或已截断，可能遗漏文件。", "The file list is restricted or truncated. Some files may be missing."))
            } else if report.files.isEmpty {
                note(L10n.t("未观察到打开的普通文件。", "No open regular files observed."))
            }
            if !report.files.isEmpty {
                note(L10n.t("读写标记表示打开权限。文件位置也可能因跳转而改变，短时打开的文件可能遗漏。",
                            "Modes indicate access permissions. Seeking also changes offsets. Short-lived opens may be missed."))
            }
        }
    }

    private var networkActivity: some View {
        section(L10n.t("网络活动", "Network activity"), "network", TarsierPalette.network) {
            switch report.network {
            case .failure(let error): toolError("nettop", error)
            case .success(let table):
                let rows = PortScanResult(connections: table.connections).connections
                if let bytes = table.transfer {
                    line(L10n.t("采样期间收发", "During sample"), "↓ " + bytesText(bytes.received) + "    ↑ " + bytesText(bytes.sent))
                } else if !rows.isEmpty || table.counters.contains(where: { $0 != nil }) {
                    note(L10n.t("缺少可比较的流量计数。", "No comparable byte counters."))
                }
                ForEach(rows.sorted(by: { $0.remotePort > $1.remotePort }).prefix(5)) { row in
                    line("\(row.proto)  \(row.localEndpoint) → \(row.remoteEndpoint)", row.state)
                }
                if table.incomplete {
                    note(L10n.t("系统连接信息不完整。", "System connection data is incomplete."))
                } else if rows.isEmpty {
                    note(L10n.t("两次快照均未观察到连接。", "No connections observed in either snapshot."))
                }
            }
        }
    }

    private func toolError(_ tool: String, _ error: DiagnosisToolError) -> some View {
        let reason: String
        switch error {
        case .unavailable: reason = L10n.t("工具执行失败或权限不足", "Tool failed or access was denied")
        case .timedOut: reason = L10n.t("采样超时", "Sampling timed out")
        case .outputLimit: reason = L10n.t("报告超过大小限制", "Output exceeded the size limit")
        case .invalidOutput: reason = L10n.t("无法解析系统报告", "Unrecognized system report")
        }
        return Text(verbatim: "\(tool) · \(reason)").foregroundStyle(TarsierPalette.warning)
    }

    private func metric(_ title: String, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).foregroundStyle(.secondary)
            Text(value).font(.system(size: 16, weight: .semibold)).foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
    }

    private func section(_ title: String, _ icon: String, _ color: Color, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label { Text(title).fontWeight(.semibold) } icon: { Image(systemName: icon).foregroundStyle(color) }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 10))
    }

    private func line(_ text: String, _ value: String) -> some View {
        HStack {
            Text(verbatim: text).lineLimit(1).truncationMode(.middle).help(text).textSelection(.enabled)
            Spacer()
            Text(verbatim: value).foregroundStyle(.secondary).fixedSize()
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func percent(_ value: Double) -> String { String(format: "%.1f%%", value) }
    private func memory(_ bytes: UInt64) -> String { bytes == 0 ? "—" : ByteFormat.memory(bytes) }
    private func bytesText(_ bytes: UInt64) -> String { bytes < 1024 ? "\(bytes) B" : ByteFormat.memory(bytes) }
}
