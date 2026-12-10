import AppKit
import SwiftUI

@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let hostingView: NSHostingView<MenuBarStatusLabelView>
    private var lastAppliedLength: CGFloat = 0

    var onLeftClick: ((NSStatusBarButton?) -> Void)?
    var onOpenMainWindow: (() -> Void)?

    override init() {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.hostingView = NSHostingView(
            rootView: MenuBarStatusLabelView(monitor: SystemMonitor.shared, settings: AppSettings.shared)
        )
        super.init()

        if let button = statusItem.button {
            button.title = ""
            button.target = self
            button.action = #selector(handleClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])

            hostingView.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(hostingView)
            NSLayoutConstraint.activate([
                hostingView.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 4),
                hostingView.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -4),
                hostingView.topAnchor.constraint(equalTo: button.topAnchor),
                hostingView.bottomAnchor.constraint(equalTo: button.bottomAnchor)
            ])
        }
        updateSize()
    }

    func updateSize(force: Bool = false) {
        let fitting = hostingView.fittingSize
        let desired = ceil(max(28, fitting.width + 8))
        // 避免每秒细微宽度跳动反复触发布局与 WindowServer 重排：
        // 需要变宽时立即扩展，变窄超过 8pt 或显式刷新（如切换显示项）时才收缩
        if force || lastAppliedLength == 0 || desired > lastAppliedLength || (lastAppliedLength - desired) >= 8 {
            lastAppliedLength = desired
            statusItem.length = desired
        }
    }

    var anchorButton: NSStatusBarButton? {
        statusItem.button
    }

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showContextMenu(from: sender)
        } else {
            onLeftClick?(sender)
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        menu.addItem(withTitle: L10n.t("打开 / 收起浮窗", "Toggle Popover"), action: #selector(menuTogglePopover), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.t("展开完整主窗口", "Open Main Window"), action: #selector(menuOpenMain), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.t("立即刷新数据", "Refresh Now"), action: #selector(menuRefresh), keyEquivalent: "r").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.t("退出 Tarsier", "Quit Tarsier"), action: #selector(menuQuit), keyEquivalent: "q").target = self
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuTogglePopover() { onLeftClick?(statusItem.button) }
    @objc private func menuOpenMain() { onOpenMainWindow?() }
    @objc private func menuRefresh() { SystemMonitor.shared.sampleNow(includeConnections: true, forceAll: true) }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}

private struct MenuBarStatusLabelView: View {
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var settings: AppSettings

    private var isAlertState: Bool {
        monitor.cpu.totalUsage >= 85.0 || (monitor.cpu.temperatureC ?? 0) >= 82.0
    }

    var body: some View {
        HStack(spacing: 6) {
            TarsierMenuBarIcon(isAlert: isAlertState)

            if settings.showMenuBarSparkline {
                MiniMenuBarSparkline(values: Array(monitor.cpuHistory.suffix(18)))
                    .frame(width: 24, height: 12)
            }

            if settings.showMenuBarCPU {
                Text(String(format: "%.0f%%", monitor.cpu.totalUsage))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
            }

            if settings.showMenuBarTemp, let tempC = monitor.cpu.temperatureC {
                Text(String(format: "%.0f°C", tempC))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(tempC >= 82 ? .red : (tempC >= 68 ? .orange : .secondary))
            }

            if settings.showMenuBarMemory {
                Text(ByteFormat.memoryCompact(monitor.memory.usedBytes))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if settings.showMenuBarNetwork {
                Text("↓\(ByteFormat.speedCompact(monitor.network.downBytesPerSec))")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
            }

            if settings.showMenuBarBattery && monitor.battery.isPresent {
                Text("\(monitor.battery.percentage)%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }
        }
        .fixedSize()
    }
}

private struct MiniMenuBarSparkline: View {
    let values: [Double]

    var body: some View {
        Canvas { ctx, size in
            guard values.count >= 2 else { return }
            let stepX = size.width / CGFloat(values.count - 1)
            var path = Path()
            for (i, v) in values.enumerated() {
                let x = CGFloat(i) * stepX
                let y = size.height - CGFloat(min(100, max(0, v)) / 100.0) * (size.height - 2) - 1
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.stroke(path, with: .color(.primary), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
        }
    }
}
