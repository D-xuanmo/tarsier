import AppKit
import SwiftUI

private final class ScreenTestWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// 覆盖全部显示器的屏幕坏点 / 漏光 / 50% 灰烧屏 / 渐变 / 网格检测控制器
@MainActor
final class ScreenTestOverlayController {
    @MainActor
    final class Model: ObservableObject {
        @Published var pattern: ScreenTestPattern = .pureRed
        @Published var showHUD: Bool = true

        func next() {
            pattern = pattern.next()
        }

        func previous() {
            pattern = pattern.previous()
        }

        func select(index: Int) {
            let all = ScreenTestPattern.allCases
            guard index >= 0 && index < all.count else { return }
            pattern = all[index]
        }
    }

    private var windows: [NSPanel] = []
    private var eventMonitor: Any?
    private var presentationGeneration: Int = 0
    private let model = Model()

    private(set) var isActive: Bool = false
    var onStateChange: (() -> Void)?

    func show() {
        close()

        guard !NSScreen.screens.isEmpty else { return }

        model.pattern = .pureRed
        model.showHUD = true

        presentationGeneration &+= 1
        let generation = presentationGeneration
        isActive = true
        onStateChange?()

        DispatchQueue.main.async { [weak self] in
            self?.presentWindows(for: generation)
        }
    }

    private func presentWindows(for generation: Int) {
        guard isActive, presentationGeneration == generation else { return }

        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            close()
            return
        }

        let primaryScreen = NSScreen.main ?? screens[0]
        var created: [NSPanel] = []
        var primaryWindow: ScreenTestWindow?

        for screen in screens {
            let isPrimary = (screen == primaryScreen)
            let view = ScreenTestOverlayView(
                model: model,
                isPrimary: isPrimary,
                onNext: { [weak self] in self?.model.next() },
                onPrevious: { [weak self] in self?.model.previous() },
                onClose: { [weak self] in self?.close() }
            )
            let hosting = NSHostingController(rootView: view)
            hosting.sizingOptions = []
            hosting.view.frame = NSRect(origin: .zero, size: screen.frame.size)
            hosting.view.autoresizingMask = [.width, .height]

            let window = ScreenTestWindow(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.isFloatingPanel = true
            window.becomesKeyOnlyIfNeeded = false
            window.hidesOnDeactivate = false
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.isOpaque = true
            window.hasShadow = false
            window.backgroundColor = .black
            window.ignoresMouseEvents = false
            window.animationBehavior = .none

            window.contentViewController = hosting
            window.setFrame(screen.frame, display: true)
            hosting.view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            window.orderFrontRegardless()

            created.append(window)
            if isPrimary {
                primaryWindow = window
            }
        }

        windows = created

        NSApp.activate(ignoringOtherApps: true)
        (primaryWindow ?? created.first)?.makeKeyAndOrderFront(nil)
        for win in created {
            win.orderFrontRegardless()
        }

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isActive else { return event }
            if event.type == .rightMouseDown {
                self.close()
                return nil
            }
            if self.handleKeyDown(event) {
                return nil
            }
            return event
        }
    }

    func close() {
        presentationGeneration &+= 1
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        let existing = windows
        windows.removeAll()
        for win in existing {
            win.orderOut(nil)
            win.contentViewController = nil
            win.contentView = nil
        }

        let wasActive = isActive
        isActive = false
        if wasActive {
            onStateChange?()
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53: // ESC
            close()
            return true
        case 49, 124, 125: // Space, Right, Down
            model.next()
            return true
        case 123, 126: // Left, Up
            model.previous()
            return true
        default:
            break
        }

        if let chars = event.charactersIgnoringModifiers?.lowercased() {
            if chars == "q" {
                close()
                return true
            }
            if chars == "h" {
                model.showHUD.toggle()
                return true
            }
            if let digit = Int(chars), digit >= 1, digit <= ScreenTestPattern.allCases.count {
                model.select(index: digit - 1)
                return true
            }
        }
        return false
    }

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}

private struct ScreenTestOverlayView: View {
    @ObservedObject var model: ScreenTestOverlayController.Model
    let isPrimary: Bool
    let onNext: () -> Void
    let onPrevious: () -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            patternLayer(for: model.pattern)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    onNext()
                }

            if isPrimary && model.showHUD {
                hudBar
                    .padding(.bottom, 34)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.14), value: model.showHUD)
    }

    @ViewBuilder
    private func patternLayer(for pattern: ScreenTestPattern) -> some View {
        switch pattern {
        case .pureRed:
            Color(red: 1, green: 0, blue: 0)
        case .pureGreen:
            Color(red: 0, green: 1, blue: 0)
        case .pureBlue:
            Color(red: 0, green: 0, blue: 1)
        case .pureWhite:
            Color.white
        case .pureBlack:
            Color.black
        case .midGray50:
            Color(red: 0.5, green: 0.5, blue: 0.5)
        case .grayscaleGradient:
            LinearGradient(
                colors: [.black, .white],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .rgbGradientBars:
            VStack(spacing: 0) {
                LinearGradient(colors: [.black, Color(red: 1, green: 0, blue: 0)], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.black, Color(red: 0, green: 1, blue: 0)], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.black, Color(red: 0, green: 0, blue: 1)], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.black, .white], startPoint: .leading, endPoint: .trailing)
            }
        case .pixelGrid:
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
                let cell: CGFloat = 16
                let cols = Int(ceil(size.width / cell))
                let rows = Int(ceil(size.height / cell))
                var whiteSquares = Path()
                for row in 0..<rows {
                    for col in 0..<cols where (row + col).isMultiple(of: 2) {
                        whiteSquares.addRect(CGRect(x: CGFloat(col) * cell, y: CGFloat(row) * cell, width: cell, height: cell))
                    }
                }
                context.fill(whiteSquares, with: .color(Color.white.opacity(0.92)))

                // Center alignment crosshair
                var crosshair = Path()
                let midX = size.width / 2
                let midY = size.height / 2
                crosshair.move(to: CGPoint(x: midX, y: 0))
                crosshair.addLine(to: CGPoint(x: midX, y: size.height))
                crosshair.move(to: CGPoint(x: 0, y: midY))
                crosshair.addLine(to: CGPoint(x: size.width, y: midY))
                context.stroke(crosshair, with: .color(Color.red.opacity(0.85)), lineWidth: 1.5)

                // Border frame
                let borderRect = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
                context.stroke(Path(borderRect), with: .color(Color.red.opacity(0.85)), lineWidth: 2)
            }
        }
    }

    private var hudBar: some View {
        let index = model.pattern.rawValue + 1
        let total = ScreenTestPattern.allCases.count

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.pattern.localizedTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("\(index)/\(total)")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.white.opacity(0.16), in: Capsule())
                }
                Text(model.pattern.localizedHint)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.72))
            }

            Rectangle()
                .fill(Color.white.opacity(0.22))
                .frame(width: 1, height: 26)

            HStack(spacing: 6) {
                hudButton(icon: "chevron.left", title: nil, action: onPrevious)
                hudButton(icon: "chevron.right", title: nil, action: onNext)
                hudButton(icon: "eye.slash", title: L10n.t("H 隐藏", "H Hide")) {
                    model.showHUD = false
                }
                hudButton(icon: "xmark", title: L10n.t("ESC 退出", "ESC Exit"), tint: .red.opacity(0.85), action: onClose)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.4), radius: 14, x: 0, y: 6)
    }

    private func hudButton(icon: String, title: String?, tint: Color = Color.white.opacity(0.16), action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                if let title {
                    Text(title)
                        .font(.system(size: 11, weight: .medium))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, title == nil ? 7 : 9)
            .padding(.vertical, 5)
            .background(tint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
