import AppKit
import SwiftUI

/// 原生风格的「更新已就绪」确认窗口控制器（替代生硬的 NSAlert，支持 Markdown 渲染、滚动与深浅色实时同步）
@MainActor
final class UpdateConfirmationWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var onDismiss: (() -> Void)?
    private var hasNotifiedDismiss = false

    var isVisible: Bool {
        window?.isVisible == true
    }

    func show(
        staged: StagedAppUpdate,
        currentVersion: String,
        onOpenReleasePage: @escaping () -> Void,
        onConfirmRestart: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        if let existing = window {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        self.onDismiss = onDismiss
        self.hasNotifiedDismiss = false

        let hasNotes = !ReleaseNotesFormatter.cleanedMarkdown(from: staged.release.notes).isEmpty

        let rootView = UpdateConfirmationView(
            staged: staged,
            currentVersion: currentVersion,
            hasNotes: hasNotes,
            onOpenReleasePage: onOpenReleasePage,
            onLater: { [weak self] in
                self?.close()
            },
            onRestartNow: { [weak self] in
                self?.close()
                onConfirmRestart()
            }
        )

        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = []

        var styleMask: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
        if hasNotes {
            styleMask.insert(.resizable)
        }

        let win = NSWindow(contentViewController: hosting)
        win.styleMask = styleMask
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.backgroundColor = TarsierPalette.canvasNSColor
        win.standardWindowButton(.miniaturizeButton)?.isHidden = true
        win.standardWindowButton(.zoomButton)?.isHidden = true

        if hasNotes {
            let initialSize = NSSize(width: 560, height: 520)
            win.setContentSize(initialSize)
            win.minSize = NSSize(width: 460, height: 380)
            win.maxSize = NSSize(width: 820, height: 780)
        } else {
            let compactHeight: CGFloat = staged.replacesCurrentBundle ? 204 : 254
            let initialSize = NSSize(width: 468, height: compactHeight)
            win.setContentSize(initialSize)
            win.minSize = initialSize
            win.maxSize = initialSize
        }

        win.delegate = self

        positionWindow(win)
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
        let callback = onDismiss
        onDismiss = nil
        callback?()
    }

    private func positionWindow(_ win: NSWindow) {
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

private struct UpdateConfirmationView: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var isReleaseLinkHovered = false

    let staged: StagedAppUpdate
    let currentVersion: String
    let hasNotes: Bool
    let onOpenReleasePage: () -> Void
    let onLater: () -> Void
    let onRestartNow: () -> Void

    private var release: AppReleaseInfo {
        staged.release
    }

    private var distinctReleaseTitle: String? {
        let title = release.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let normalizedTitle = title.lowercased()
        let redundant = [
            release.version.lowercased(),
            "v\(release.version)".lowercased(),
            "tarsier \(release.version)".lowercased(),
            "tarsier v\(release.version)".lowercased(),
            release.tagName.lowercased()
        ]
        return redundant.contains(normalizedTitle) ? nil : title
    }

    var body: some View {
        VStack(spacing: 0) {
            // MARK: - 顶部版本头部
            HStack(alignment: .center, spacing: 15) {
                TarsierAppLogoMark(size: 52)

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t(
                        "新版本 v\(release.version) 已下载完成",
                        "Tarsier v\(release.version) Is Ready"
                    ))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.primary)

                    HStack(spacing: 6) {
                        Text(verbatim: "v\(currentVersion)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(TarsierPalette.subtleSurface, in: Capsule())

                        Image(systemName: "arrow.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)

                        Text(verbatim: "v\(release.version)")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(TarsierPalette.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(TarsierPalette.accentPillFill, in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(TarsierPalette.accentPillBorder, lineWidth: 0.75)
                            )

                        if let publishedAt = release.publishedAt {
                            Text("· \(publishedAt.formatted(.dateTime.year().month().day().locale(settings.locale)))")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Text(L10n.t(
                        "确认后将自动替换应用并重新启动 Tarsier。",
                        "Tarsier will replace the app and relaunch automatically."
                    ))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .padding(.horizontal, 22)
            .padding(.bottom, 16)

            // MARK: - 只读位置提示（如从 DMG 或只读卷运行）
            if !staged.replacesCurrentBundle {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(TarsierPalette.warning)
                        .padding(.top, 1)
                    Text(L10n.t(
                        "当前运行位置不可直接覆盖，将自动安装到 \(staged.targetInstallURL.path) 并启动新版本。",
                        "The current location is read-only. The update will be installed to \(staged.targetInstallURL.path) and relaunched."
                    ))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    TarsierPalette.warningPillFill,
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(TarsierPalette.warningPillBorder, lineWidth: 0.75)
                )
                .padding(.horizontal, 22)
                .padding(.bottom, 14)
            }

            // MARK: - 更新说明卡片（完整 Markdown 渲染 + 独立滚动）
            if hasNotes {
                VStack(spacing: 0) {
                    HStack(spacing: 7) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(TarsierPalette.updateText)

                        Text(L10n.t("更新内容", "What's New"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)

                        if let subtitle = distinctReleaseTitle {
                            Text("· \(subtitle)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Spacer(minLength: 8)

                        releasePageButton
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    Rectangle()
                        .fill(TarsierPalette.hairline)
                        .frame(height: 1)

                    ScrollView(.vertical, showsIndicators: true) {
                        ReleaseNotesMarkdownView(markdown: release.notes)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .tarsierGlassCard(cornerRadius: 12)
                .padding(.horizontal, 22)
                .padding(.bottom, 16)
            } else {
                Spacer(minLength: 0)
            }

            // MARK: - 底部操作栏
            Rectangle()
                .fill(TarsierPalette.hairline)
                .frame(height: 1)

            HStack(spacing: 10) {
                if release.checksumURL != nil {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(TarsierPalette.success)
                        Text(L10n.t("SHA256 校验通过", "SHA256 Verified"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                } else if !hasNotes {
                    releasePageButton
                }

                Spacer(minLength: 8)

                TarsierActionButton(
                    L10n.t("稍后重启", "Later"),
                    variant: .secondary
                ) {
                    onLater()
                }
                .keyboardShortcut(.cancelAction)

                TarsierActionButton(
                    L10n.t("立即重启并更新", "Restart & Update"),
                    systemImage: "arrow.triangle.2.circlepath",
                    variant: .primary()
                ) {
                    onRestartNow()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(TarsierPalette.sidebarBackground.opacity(0.55))
        }
        .background(TarsierPalette.canvasBackground)
    }

    private var releasePageButton: some View {
        Button(action: onOpenReleasePage) {
            HStack(spacing: 3) {
                Text(L10n.t("GitHub 发布页", "View on GitHub"))
                    .font(.system(size: 11, weight: .medium))
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .foregroundStyle(TarsierPalette.accent)
            .underline(isReleaseLinkHovered)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isReleaseLinkHovered = hovering
        }
    }
}
