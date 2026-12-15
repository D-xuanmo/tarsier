import AppKit
import SwiftUI

/// 清洁键盘锁置顶浮窗控制器：
/// 始终置顶并跨所有桌面空间显示，支持鼠标长按 1.2 秒解锁与直接点击兜底解锁，杜绝误锁死。
@MainActor
final class KeyboardLockOverlayWindowController {
    @MainActor
    final class OverlayModel: ObservableObject {
        @Published var blockedCount: Int = 0
        @Published var remainingSeconds: Int? = nil
    }

    private var panel: NSPanel?
    private let model = OverlayModel()
    private let onUnlock: () -> Void

    init(onUnlock: @escaping () -> Void) {
        self.onUnlock = onUnlock
    }

    func show(blockedCount: Int, remainingSeconds: Int?) {
        model.blockedCount = blockedCount
        model.remainingSeconds = remainingSeconds

        if panel == nil {
            let view = KeyboardLockOverlayContentView(model: model, onUnlock: onUnlock)
            let hosting = NSHostingController(rootView: view)
            hosting.sizingOptions = []
            hosting.view.wantsLayer = true
            hosting.view.layer?.backgroundColor = NSColor.clear.cgColor

            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 388, height: 248),
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: false
            )
            p.contentViewController = hosting
            p.isFloatingPanel = true
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isOpaque = false
            p.backgroundColor = .clear
            // 关闭 NSPanel 自带直角窗口阴影，杜绝透明矩形边界出现系统边框线；改由 SwiftUI 圆角卡片自身绘制投影
            p.hasShadow = false
            p.isMovableByWindowBackground = true
            p.appearance = AppSettings.shared.resolvedNSAppearance
            p.center()
            self.panel = p
        } else {
            panel?.appearance = AppSettings.shared.resolvedNSAppearance
        }

        panel?.orderFrontRegardless()
    }

    func update(blockedCount: Int, remainingSeconds: Int?) {
        model.blockedCount = blockedCount
        model.remainingSeconds = remainingSeconds
    }

    func close() {
        panel?.orderOut(nil)
        panel?.contentViewController = nil
        panel = nil
    }
}

private struct KeyboardLockOverlayContentView: View {
    @ObservedObject var model: KeyboardLockOverlayWindowController.OverlayModel
    let onUnlock: () -> Void

    @State private var isHoldingUnlock: Bool = false
    @State private var holdProgress: Double = 0
    @State private var holdTimer: Timer? = nil

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(TarsierPalette.disk.opacity(0.18))
                        .frame(width: 36, height: 36)
                    Image(systemName: "keyboard.badge.ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(TarsierPalette.disk)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("清洁键盘锁已开启", "Keyboard Cleaning Lock Active"))
                        .font(.system(size: 14, weight: .bold))
                    Text(L10n.t("所有按键与快捷键已屏蔽，放心擦拭键盘", "All keys & shortcuts blocked — safe to clean"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(TarsierPalette.disk)
                    Text(L10n.t("已拦截 \(model.blockedCount) 次按键", "Blocked \(model.blockedCount) keys"))
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(TarsierPalette.subtleSurface, in: Capsule())

                if let remaining = model.remainingSeconds {
                    HStack(spacing: 5) {
                        Image(systemName: "timer")
                            .font(.system(size: 10.5))
                            .foregroundStyle(TarsierPalette.accent)
                        Text(L10n.t("\(formatCountdown(remaining)) 后自动解锁", "Auto-unlock in \(formatCountdown(remaining))"))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(TarsierPalette.subtleSurface, in: Capsule())
                }
                Spacer(minLength: 0)
            }

            // 鼠标长按解锁主条（防清洁布误触，满 1.2s 立即解锁）
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(TarsierPalette.controlSurface)

                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(TarsierPalette.disk.opacity(0.85))
                        .frame(width: max(0, geo.size.width * holdProgress))
                }

                HStack(spacing: 6) {
                    Image(systemName: isHoldingUnlock ? "lock.open.fill" : "cursorarrow.click.2")
                        .font(.system(size: 12, weight: .semibold))
                    Text(
                        isHoldingUnlock
                            ? L10n.t("保持按住鼠标以解锁...", "Keep holding to unlock...")
                            : L10n.t("按住鼠标 1.2 秒解锁键盘", "Hold mouse for 1.2s to unlock")
                    )
                    .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(holdProgress > 0.45 ? Color.white : Color.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 36)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(TarsierPalette.disk.opacity(0.35), lineWidth: 0.85)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !isHoldingUnlock {
                            beginHoldToUnlock()
                        }
                    }
                    .onEnded { _ in
                        cancelHoldToUnlock()
                    }
            )

            HStack {
                Text(L10n.t("拖动卡片可移动位置", "Drag card to move"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(L10n.t("直接解锁", "Unlock Now")) {
                    cancelHoldToUnlock()
                    onUnlock()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(TarsierPalette.accent)
            }
        }
        .padding(16)
        .frame(width: 340)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(TarsierPalette.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 14, x: 0, y: 6)
        .padding(24)
        .onDisappear {
            cancelHoldToUnlock()
        }
    }

    private func beginHoldToUnlock() {
        isHoldingUnlock = true
        holdProgress = 0
        holdTimer?.invalidate()
        let start = Date()
        let duration: TimeInterval = 1.2
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
            let elapsed = Date().timeIntervalSince(start)
            let p = min(1.0, elapsed / duration)
            holdProgress = p
            if p >= 1.0 {
                cancelHoldToUnlock()
                onUnlock()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    private func cancelHoldToUnlock() {
        holdTimer?.invalidate()
        holdTimer = nil
        isHoldingUnlock = false
        holdProgress = 0
    }

    private func formatCountdown(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }
}
