import AppKit
import SwiftUI

/// 允许按 Esc 直接关闭弹窗（即便无「取消/关闭」按钮也能通过键盘关闭）
private final class TarsierDialogWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}

/// `UpdateConfirmationWindowController` 与 `TarsierModalDialogWindowController` 共用的原生弹窗外壳配置
@MainActor
enum TarsierDialogWindowChrome {
    static func makeWindow(contentViewController: NSViewController, resizable: Bool) -> NSWindow {
        var styleMask: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
        if resizable {
            styleMask.insert(.resizable)
        }

        let win = TarsierDialogWindow(contentViewController: contentViewController)
        win.styleMask = styleMask
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.backgroundColor = TarsierPalette.canvasNSColor
        win.standardWindowButton(.miniaturizeButton)?.isHidden = true
        win.standardWindowButton(.zoomButton)?.isHidden = true
        return win
    }

    static func positionWindow(_ win: NSWindow) {
        // 如主窗口当前可见，居中叠加在其上方；否则屏幕居中
        if let parent = NSApp.windows.first(where: { $0 !== win && $0.isVisible && $0.canBecomeMain && $0.frame.width >= 600 }) {
            let parentFrame = parent.frame
            let size = win.frame.size
            let x = parentFrame.midX - size.width * 0.5
            let y = parentFrame.midY - size.height * 0.5
            win.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
        } else {
            win.center()
        }
    }
}

/// 统一模态弹框语义色调（对齐 `TarsierPalette` 与 `UpdateConfirmationWindow` 设计语言）
enum TarsierDialogTone {
    case accent
    case warning
    case danger

    var foreground: Color {
        switch self {
        case .accent: return TarsierPalette.accent
        case .warning: return TarsierPalette.warning
        case .danger: return TarsierPalette.danger
        }
    }

    var pillFill: Color {
        switch self {
        case .accent: return TarsierPalette.accentPillFill
        case .warning: return TarsierPalette.warningPillFill
        case .danger: return TarsierPalette.dangerPillFill
        }
    }

    var pillBorder: Color {
        switch self {
        case .accent: return TarsierPalette.accentPillBorder
        case .warning: return TarsierPalette.warningPillBorder
        case .danger: return TarsierPalette.dangerPillBorder
        }
    }
}

struct TarsierDialogBadge {
    let text: String
    var tone: TarsierDialogTone? = nil
}

struct TarsierDialogCallout {
    let icon: String
    let text: String
    var tone: TarsierDialogTone = .warning
}

struct TarsierDialogListRow: Identifiable {
    let id: String
    let title: String
    var detail: String? = nil
    var badge: String? = nil
    var tooltip: String? = nil
}

struct TarsierDialogListSection {
    let icon: String
    let title: String
    let countText: String
    let rows: [TarsierDialogListRow]
}

struct TarsierDialogFooterNote {
    let icon: String
    let text: String
    var tone: TarsierDialogTone? = nil
}

struct TarsierDialogAction {
    let title: String
    var systemImage: String? = nil
    var variant: TarsierActionButton.Variant = .secondary
    var isDefault: Bool = false
    var isCancel: Bool = false
    let handler: () -> Void
}

struct TarsierDialogSpec {
    let icon: String
    var iconTone: TarsierDialogTone = .accent
    let title: String
    var badges: [TarsierDialogBadge] = []
    let message: String
    var callout: TarsierDialogCallout? = nil
    var listSection: TarsierDialogListSection? = nil
    var footerNote: TarsierDialogFooterNote? = nil
    let actions: [TarsierDialogAction]
    var onDismissWithoutAction: (() -> Void)? = nil
}

/// 统一的现代化弹框窗口控制器：与 `UpdateConfirmationWindowController` 复用完全相同的外壳、
/// `TarsierAppLogoMark` 品牌头部、毛玻璃列表卡片与底栏，并对无列表短弹框按内容紧贴自适应高度。
@MainActor
final class TarsierModalDialogWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var onDismissWithoutAction: (() -> Void)?
    private var didInvokeAction = false
    private var hasNotifiedDismiss = false

    var isVisible: Bool {
        window?.isVisible == true
    }

    func show(_ spec: TarsierDialogSpec) {
        if window != nil {
            close()
        }

        self.onDismissWithoutAction = spec.onDismissWithoutAction
        self.didInvokeAction = false
        self.hasNotifiedDismiss = false

        let hasList = spec.listSection != nil
        let targetWidth: CGFloat = hasList ? 500 : 468

        let win = TarsierDialogWindowChrome.makeWindow(
            contentViewController: NSViewController(),
            resizable: hasList
        )
        win.setContentSize(NSSize(width: targetWidth, height: 300))
        let titlebarHeight = max(28, ceil(win.frame.height - win.contentLayoutRect.height))

        let rootView = TarsierModalDialogView(
            spec: spec,
            fixedWidth: hasList ? nil : targetWidth,
            onTriggerAction: { [weak self] action in
                guard let self else { return }
                self.didInvokeAction = true
                self.close()
                action.handler()
            }
        )

        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = []
        win.contentViewController = hosting

        if let list = spec.listSection {
            let rowCount = CGFloat(list.rows.count)
            let initialHeight = min(460, max(320, 210 + rowCount * 34 + titlebarHeight))
            win.setContentSize(NSSize(width: targetWidth, height: initialHeight))
            win.minSize = NSSize(width: 440, height: 300)
            win.maxSize = NSSize(width: 680, height: 620)
        } else {
            // 在未挂载窗口的 NSHostingView 上测量纯内容高度（safeAreaInsets 为 0），再叠加一次 titlebarHeight，
            // 彻底避免重复计入安全区或截断底部栏。
            let measureView = NSHostingView(rootView: rootView)
            measureView.frame = NSRect(x: 0, y: 0, width: targetWidth, height: 1000)
            measureView.layoutSubtreeIfNeeded()
            let contentHeight = ceil(measureView.fittingSize.height)
            let finalSize = NSSize(width: targetWidth, height: max(164, contentHeight + titlebarHeight))
            win.setContentSize(finalSize)
            win.minSize = finalSize
            win.maxSize = finalSize
        }

        win.delegate = self
        TarsierDialogWindowChrome.positionWindow(win)
        self.window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard let win = window else {
            notifyDismissIfNeeded()
            return
        }
        window = nil
        win.delegate = nil
        win.orderOut(nil)
        win.close()
        win.contentViewController = nil
        notifyDismissIfNeeded()
    }

    func windowWillClose(_ notification: Notification) {
        if let win = window {
            win.contentViewController = nil
        }
        window = nil
        notifyDismissIfNeeded()
    }

    private func notifyDismissIfNeeded() {
        guard !hasNotifiedDismiss else { return }
        hasNotifiedDismiss = true
        let callback = didInvokeAction ? nil : onDismissWithoutAction
        onDismissWithoutAction = nil
        callback?()
    }
}

private struct TarsierModalDialogView: View {
    @ObservedObject private var settings = AppSettings.shared

    let spec: TarsierDialogSpec
    let fixedWidth: CGFloat?
    let onTriggerAction: (TarsierDialogAction) -> Void

    var body: some View {
        let _ = settings.locale

        VStack(spacing: 0) {
            // MARK: - 顶部品牌图标（右下角语义徽章）与标题说明
            HStack(alignment: .center, spacing: 15) {
                ZStack(alignment: .bottomTrailing) {
                    TarsierAppLogoMark(size: 52)

                    if !spec.icon.isEmpty {
                        ZStack {
                            Circle()
                                .fill(TarsierPalette.cardBackground)
                            Circle()
                                .fill(spec.iconTone.pillFill)
                            Circle()
                                .strokeBorder(TarsierPalette.canvasBackground, lineWidth: 1.5)
                            Image(systemName: spec.icon)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(spec.iconTone.foreground)
                        }
                        .frame(width: 20, height: 20)
                        .offset(x: 3, y: 3)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(spec.title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !spec.badges.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array(spec.badges.enumerated()), id: \.offset) { _, badge in
                                Text(badge.text)
                                    .font(.system(size: 11, weight: badge.tone == nil ? .medium : .semibold).monospacedDigit())
                                    .foregroundStyle(badge.tone?.foreground ?? .secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(
                                        badge.tone?.pillFill ?? TarsierPalette.subtleSurface,
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                badge.tone?.pillBorder ?? TarsierPalette.hairline,
                                                lineWidth: 0.75
                                            )
                                    )
                            }
                        }
                    }

                    Text(spec.message)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(.top, 6)
            .padding(.horizontal, 22)
            .padding(.bottom, 16)

            // MARK: - 语义提示条（与更新弹框只读提示条一致）
            if let callout = spec.callout {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: callout.icon)
                        .font(.system(size: 12.5))
                        .foregroundStyle(callout.tone.foreground)
                        .padding(.top, 1)
                    Text(callout.text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.primary.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    callout.tone.pillFill,
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(callout.tone.pillBorder, lineWidth: 0.75)
                )
                .padding(.horizontal, 22)
                .padding(.bottom, 14)
            }

            // MARK: - 可滚动列表卡片（与更新说明卡片一致）
            if let list = spec.listSection {
                VStack(spacing: 0) {
                    HStack(spacing: 7) {
                        Image(systemName: list.icon)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(spec.iconTone.foreground)

                        Text(list.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)

                        Spacer(minLength: 8)

                        Text(list.countText)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    Rectangle()
                        .fill(TarsierPalette.hairline)
                        .frame(height: 1)

                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(list.rows.enumerated()), id: \.element.id) { index, row in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text(row.title)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        if let detail = row.detail, !detail.isEmpty {
                                            Text(detail)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }

                                    Spacer(minLength: 8)

                                    if let badge = row.badge, !badge.isEmpty {
                                        Text(badge)
                                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(TarsierPalette.subtleSurface, in: Capsule())
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .help(row.tooltip ?? row.title)

                                if index < list.rows.count - 1 {
                                    Rectangle()
                                        .fill(TarsierPalette.hairline.opacity(0.6))
                                        .frame(height: 0.75)
                                        .padding(.leading, 14)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .tarsierGlassCard(cornerRadius: 12)
                .padding(.horizontal, 22)
                .padding(.bottom, 16)
            }

            Spacer(minLength: 0)

            // MARK: - 底部操作栏（紧贴底边，与更新弹框风格一致）
            Rectangle()
                .fill(TarsierPalette.hairline)
                .frame(height: 1)

            HStack(spacing: 10) {
                if let note = spec.footerNote {
                    HStack(spacing: 5) {
                        Image(systemName: note.icon)
                            .font(.system(size: 11.5))
                            .foregroundStyle(note.tone?.foreground ?? .secondary)
                        Text(note.text)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 8)

                ForEach(Array(spec.actions.enumerated()), id: \.offset) { _, action in
                    actionButton(for: action)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .background(TarsierPalette.sidebarBackground.opacity(0.55))
        }
        .frame(width: fixedWidth)
        .background(TarsierPalette.canvasBackground)
    }

    @ViewBuilder
    private func actionButton(for action: TarsierDialogAction) -> some View {
        let base = TarsierActionButton(
            action.title,
            systemImage: action.systemImage,
            variant: action.variant
        ) {
            onTriggerAction(action)
        }
        .fixedSize(horizontal: true, vertical: false)
        if action.isCancel {
            base.keyboardShortcut(.cancelAction)
        } else if action.isDefault {
            base.keyboardShortcut(.defaultAction)
        } else {
            base
        }
    }
}
