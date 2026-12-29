import SwiftUI
import AppKit

/// 方案 A · 夜巡 Night Watch —— 品牌彩色应用图标矢量组件
struct TarsierAppLogoMark: View {
    var size: CGFloat = 32
    var simplified: Bool? = nil

    private var useSimplified: Bool {
        simplified ?? (size < 26)
    }

    var body: some View {
        let cornerRadius = size * (185.0 / 824.0)
        Canvas { ctx, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let s = min(w, h) / 824.0
            let ox = (w - 824.0 * s) * 0.5
            let oy = (h - 824.0 * s) * 0.5

            // 将原 1024×1024 中 (100..924) 的有效图标区域映射到满幅画布
            func pt(_ x1024: CGFloat, _ y1024: CGFloat) -> CGPoint {
                CGPoint(x: ox + (x1024 - 100.0) * s, y: oy + (y1024 - 100.0) * s)
            }

            let bgRect = CGRect(x: ox, y: oy, width: 824.0 * s, height: 824.0 * s)
            let bgPath = Path(roundedRect: bgRect, cornerRadius: 185.0 * s, style: .continuous)

            // 1. 午夜蓝纵向渐变底 (#1B2340 -> #0C1122)
            let nightGradient = Gradient(colors: [
                Color(red: 27.0 / 255.0, green: 35.0 / 255.0, blue: 64.0 / 255.0),
                Color(red: 12.0 / 255.0, green: 17.0 / 255.0, blue: 34.0 / 255.0)
            ])
            ctx.fill(
                bgPath,
                with: .linearGradient(nightGradient, startPoint: CGPoint(x: bgRect.midX, y: bgRect.minY), endPoint: CGPoint(x: bgRect.midX, y: bgRect.maxY))
            )

            // 2. 双圆耳 (#232E52，小尺寸自动隐藏)
            if !useSimplified {
                let earColor = Color(red: 35.0 / 255.0, green: 46.0 / 255.0, blue: 82.0 / 255.0)
                let earR = 54.0 * s
                for ex in [CGFloat(296), CGFloat(728)] {
                    let c = pt(ex, 330)
                    let rect = CGRect(x: c.x - earR, y: c.y - earR, width: earR * 2, height: earR * 2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(earColor))
                }
            }

            // 3. 琥珀色大眼径向渐变 (#FFD98F -> #F2A93B @ 55% -> #C9761B)
            let irisGradient = Gradient(stops: [
                .init(color: Color(red: 255.0 / 255.0, green: 217.0 / 255.0, blue: 143.0 / 255.0), location: 0.0),
                .init(color: Color(red: 242.0 / 255.0, green: 169.0 / 255.0, blue: 59.0 / 255.0), location: 0.55),
                .init(color: Color(red: 201.0 / 255.0, green: 118.0 / 255.0, blue: 27.0 / 255.0), location: 1.0)
            ])
            let pupilColor = Color(red: 12.0 / 255.0, green: 17.0 / 255.0, blue: 34.0 / 255.0)
            let catchlightColor = Color(red: 255.0 / 255.0, green: 246.0 / 255.0, blue: 227.0 / 255.0)

            let eyeR = (useSimplified ? 158.0 : 148.0) * s
            let pupilR = (useSimplified ? 66.0 : 60.0) * s
            let catchR = (useSimplified ? 24.0 : 20.0) * s

            for ex in [CGFloat(372), CGFloat(652)] {
                let c = pt(ex, 512)
                let eyeRect = CGRect(x: c.x - eyeR, y: c.y - eyeR, width: eyeR * 2, height: eyeR * 2)
                let gradCenter = CGPoint(x: c.x, y: c.y - eyeR * 0.16)
                ctx.fill(
                    Path(ellipseIn: eyeRect),
                    with: .radialGradient(irisGradient, center: gradCenter, startRadius: 0, endRadius: eyeR * 1.44)
                )

                let pupilRect = CGRect(x: c.x - pupilR, y: c.y - pupilR, width: pupilR * 2, height: pupilR * 2)
                ctx.fill(Path(ellipseIn: pupilRect), with: .color(pupilColor))

                let hl = pt(ex - 32.0, 470)
                let hlRect = CGRect(x: hl.x - catchR, y: hl.y - catchR, width: catchR * 2, height: catchR * 2)
                ctx.fill(Path(ellipseIn: hlRect), with: .color(catchlightColor))
            }

            // 4. 鼻子/嘴部弧线 (#3A4670，小尺寸自动隐藏)
            if !useSimplified {
                var nose = Path()
                nose.move(to: pt(492, 640))
                nose.addQuadCurve(to: pt(532, 640), control: pt(512, 664))
                ctx.stroke(
                    nose,
                    with: .color(Color(red: 58.0 / 255.0, green: 70.0 / 255.0, blue: 112.0 / 255.0)),
                    style: StrokeStyle(lineWidth: max(1.0, 18.0 * s), lineCap: .round)
                )
            }
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6)
        )
        .shadow(color: Color(red: 0.05, green: 0.07, blue: 0.16).opacity(0.24), radius: size * 0.12, y: size * 0.05)
    }
}

/// 菜单栏与设置预览共用。只在图标实际变化时发布一帧。
@MainActor
final class TarsierEyeAnimator: ObservableObject {
    struct Pose: Equatable {
        var blinkProgress: CGFloat = 0
        var gazeX: CGFloat = 0
        var gazeY: CGFloat = 0
        var pupilRadius: CGFloat = 2.1
        var catchlightStrength: CGFloat = 0
    }

    @Published private(set) var pose = Pose()

    private let isInteractivePreview: Bool

    private var isVisible: Bool = true
    private var isAnimationEnabled: Bool = true
    private var isHovering: Bool = false
    private var hoverGaze: CGPoint = .zero
    private var isPopoverOpen: Bool = false
    private var idleGlanceGaze: CGPoint = .zero
    private var cpuUsage: Double = 0
    private var isAlert: Bool = false
    private var alertPulseBoost: CGFloat = 0

    private var target = Pose()

    private var blinkStartTime: CFTimeInterval?
    private var queuedBlinks: Int = 0
    private var nextQueuedBlinkTime: CFTimeInterval?
    private var lastFrameTime: CFTimeInterval = 0

    private var frameTimer: Timer?
    private var idleTimer: Timer?
    private var glanceTimers: [Timer] = []

    private static let blinkCloseDuration: CFTimeInterval = 0.065
    private static let blinkHoldDuration: CFTimeInterval = 0.025
    private static let blinkOpenDuration: CFTimeInterval = 0.115
    private static let blinkTotalDuration: CFTimeInterval = blinkCloseDuration + blinkHoldDuration + blinkOpenDuration
    private static let doubleBlinkGap: CFTimeInterval = 0.085

    init(isInteractivePreview: Bool = false) {
        self.isInteractivePreview = isInteractivePreview
    }

    private var shouldReduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var canAnimate: Bool {
        isVisible && isAnimationEnabled
    }

    private var isIdleMenuBar: Bool {
        !isInteractivePreview && !isHovering && !isPopoverOpen && !isAlert
    }

    func setActive(visible: Bool, animationsEnabled: Bool) {
        let changed = (isVisible != visible) || (isAnimationEnabled != animationsEnabled)
        isVisible = visible
        isAnimationEnabled = animationsEnabled

        if !canAnimate {
            guard changed else { return }
            stopAllTimers()
            isHovering = false
            idleGlanceGaze = .zero
            snapToStaticPose()
            return
        }

        if changed || idleTimer == nil {
            recomputeTargets()
            startFrameTimerIfNeeded()
            scheduleNextIdleEvent(initial: changed)
        }
    }

    func updateMetrics(cpuUsage: Double, isAlert: Bool) {
        let enteredAlert = isAlert && !self.isAlert
        let alertChanged = isAlert != self.isAlert
        let changed = self.cpuUsage != cpuUsage || alertChanged
        self.cpuUsage = cpuUsage
        self.isAlert = isAlert

        guard isVisible, changed else { return }

        if !isAnimationEnabled {
            snapToStaticPose()
            return
        }

        if enteredAlert && !shouldReduceMotion {
            alertPulseBoost = 0.24
            triggerBlink(double: false)
        }
        recomputeTargets()
        // 普通负载只改变不足半点的瞳孔半径，和本次读数一起显示。
        // 已在进行的眨眼、扫视和告警仍由帧循环推进。
        if isIdleMenuBar && !alertChanged && frameTimer == nil {
            if pose != target { pose = target }
            return
        }
        startFrameTimerIfNeeded()
    }

    func updateHover(normalizedX: CGFloat, normalizedY: CGFloat) {
        guard canAnimate else { return }
        // 限制在单位圆内，避免瞳孔贴到眼眶外缘
        let clampedX = max(-1.0, min(1.0, normalizedX))
        let clampedY = max(-0.85, min(0.85, normalizedY))
        let dist = hypot(clampedX, clampedY)
        let gx = dist > 1.0 ? clampedX / dist : clampedX
        let gy = dist > 1.0 ? clampedY / dist : clampedY

        isHovering = true
        hoverGaze = CGPoint(x: gx, y: gy)
        cancelPendingGlanceReset()
        idleGlanceGaze = .zero

        recomputeTargets()
        startFrameTimerIfNeeded()
    }

    func endHover() {
        guard isHovering else { return }
        isHovering = false
        hoverGaze = .zero
        guard canAnimate else {
            snapToStaticPose()
            return
        }
        recomputeTargets()
        startFrameTimerIfNeeded()
    }

    func setPopoverOpen(_ open: Bool) {
        guard isPopoverOpen != open else { return }
        isPopoverOpen = open
        guard canAnimate else { return }
        cancelPendingGlanceReset()
        idleGlanceGaze = .zero
        if open && !shouldReduceMotion {
            triggerBlink(double: false)
        }
        recomputeTargets()
        startFrameTimerIfNeeded()
    }

    func triggerBlink(double: Bool = false) {
        guard canAnimate, !shouldReduceMotion else { return }
        let now = CACurrentMediaTime()
        if blinkStartTime == nil {
            blinkStartTime = now
            queuedBlinks = double ? 1 : 0
            nextQueuedBlinkTime = nil
        } else if double && queuedBlinks == 0 {
            queuedBlinks = 1
        }
        startFrameTimerIfNeeded()
    }

    func stop() {
        stopAllTimers()
    }

    // MARK: - Internal Scheduling & Stepping

    private func snapToStaticPose() {
        target = Pose(pupilRadius: isAlert ? 3.05 : 2.1)
        if pose != target { pose = target }
        alertPulseBoost = 0
        blinkStartTime = nil
        queuedBlinks = 0
        nextQueuedBlinkTime = nil
    }

    private func recomputeTargets() {
        // 1. 视线优先级：鼠标悬停追踪 > 浮窗展开向下注视 > 静止偶尔左右巡视
        if isHovering {
            target.gazeX = hoverGaze.x
            target.gazeY = hoverGaze.y
        } else if isPopoverOpen {
            target.gazeX = 0
            target.gazeY = 0.66
        } else {
            target.gazeX = idleGlanceGaze.x
            target.gazeY = idleGlanceGaze.y
        }

        // 2. 瞳孔大小：低负载平静 -> 高负载渐进专注 -> 告警大瞳孔 + 悬停微放大
        let basePupil: CGFloat
        if isAlert {
            basePupil = 3.05
        } else if cpuUsage > 45.0 {
            let loadRatio = CGFloat(min(1.0, max(0.0, (cpuUsage - 45.0) / 40.0)))
            basePupil = 2.1 + loadRatio * 0.45
        } else {
            basePupil = 2.1
        }
        let hoverBoost: CGFloat = isHovering ? 0.16 : 0
        target.pupilRadius = min(3.30, max(2.0, basePupil + hoverBoost + alertPulseBoost))

        // 3. 高光点：开启动画时常驻保留灵动眼神光，悬停 / 展开 / 告警时更明亮
        if isAlert {
            target.catchlightStrength = 1.0
        } else if isHovering {
            target.catchlightStrength = 0.96
        } else if isPopoverOpen {
            target.catchlightStrength = 0.88
        } else {
            target.catchlightStrength = 0.78
        }
    }

    private func startFrameTimerIfNeeded() {
        guard canAnimate else { return }
        // 空闲扫视位移只有约 1–2 pt。16 FPS 仍能采到眨眼的闭合阶段。
        // 交互或告警打断扫视时立即恢复 24 FPS。
        let interval = 1.0 / (isIdleMenuBar ? 16.0 : 24.0)
        if let frameTimer {
            guard frameTimer.timeInterval > interval else { return }
            stopFrameTimer()
        }
        // CPU 的小幅波动常常对应同一个瞳孔大小，避免为静止图标唤醒菜单栏。
        guard isBlinking || pose != target else { return }
        if shouldReduceMotion {
            // 减弱动态效果模式下直接切换目标态，不启动高频帧循环
            blinkStartTime = nil
            queuedBlinks = 0
            nextQueuedBlinkTime = nil
            alertPulseBoost = 0
            recomputeTargets()
            if pose != target { pose = target }
            return
        }
        if !isBlinking && isNearTarget(pose) {
            pose = target
            return
        }
        lastFrameTime = CACurrentMediaTime()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stepFrame()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
    }

    private var isBlinking: Bool {
        blinkStartTime != nil || nextQueuedBlinkTime != nil || queuedBlinks > 0
    }

    // 空闲扫视剩余位移不足约 0.16 pt 时直接绘制终帧，避免整条菜单反复重绘。
    private func isNearTarget(_ frame: Pose) -> Bool {
        let gazeTolerance: CGFloat = isIdleMenuBar ? 0.10 : 0.025
        return abs(frame.gazeX - target.gazeX) < gazeTolerance
            && abs(frame.gazeY - target.gazeY) < gazeTolerance
            && abs(frame.pupilRadius - target.pupilRadius) < 0.04
            && abs(frame.catchlightStrength - target.catchlightStrength) < 0.04
    }

    private func stepFrame() {
        guard canAnimate else {
            stopFrameTimer()
            return
        }

        let now = CACurrentMediaTime()
        let dt = min(0.075, max(0.004, now - lastFrameTime))
        lastFrameTime = now

        // 1. 衰减告警微脉冲并同步目标值
        if alertPulseBoost > 0 {
            alertPulseBoost *= CGFloat(exp(-9.0 * dt))
            if alertPulseBoost < 0.005 { alertPulseBoost = 0 }
            recomputeTargets()
        }

        // 2. 指数阻尼插值（帧率无关、平滑不抖动）
        let gazeFactor = CGFloat(1.0 - exp(-15.0 * dt))
        let pupilFactor = CGFloat(1.0 - exp(-10.5 * dt))
        let catchFactor = CGFloat(1.0 - exp(-11.0 * dt))

        var next = pose
        next.gazeX += (target.gazeX - next.gazeX) * gazeFactor
        next.gazeY += (target.gazeY - next.gazeY) * gazeFactor
        next.pupilRadius += (target.pupilRadius - next.pupilRadius) * pupilFactor
        next.catchlightStrength += (target.catchlightStrength - next.catchlightStrength) * catchFactor

        // 3. 推进眨眼曲线（快闭 -> 短停 -> 柔睁）
        if let start = blinkStartTime {
            let elapsed = now - start
            if elapsed < Self.blinkCloseDuration {
                let t = CGFloat(elapsed / Self.blinkCloseDuration)
                next.blinkProgress = t * t // easeInQuad
            } else if elapsed < Self.blinkCloseDuration + Self.blinkHoldDuration {
                next.blinkProgress = 1.0
            } else if elapsed < Self.blinkTotalDuration {
                let t = CGFloat((elapsed - Self.blinkCloseDuration - Self.blinkHoldDuration) / Self.blinkOpenDuration)
                let inv = 1.0 - t
                next.blinkProgress = inv * inv * inv // easeOutCubic
            } else {
                next.blinkProgress = 0
                blinkStartTime = nil
                if queuedBlinks > 0 {
                    queuedBlinks -= 1
                    nextQueuedBlinkTime = now + Self.doubleBlinkGap
                }
            }
        } else if let nextBlink = nextQueuedBlinkTime, now >= nextBlink {
            nextQueuedBlinkTime = nil
            blinkStartTime = now
        }

        // 4. 全部收敛后停止定时器。双眨眼之间的相同帧无需重绘。
        if !isBlinking && alertPulseBoost == 0 && isNearTarget(next) {
            next = target
            stopFrameTimer()
        }
        if pose != next { pose = next }
    }

    private func scheduleNextIdleEvent(initial: Bool = false) {
        idleTimer?.invalidate()
        idleTimer = nil

        guard canAnimate, !shouldReduceMotion else { return }

        let interval: Double
        if initial {
            interval = isInteractivePreview
                ? Double.random(in: 1.0 ... 1.8)
                : Double.random(in: 2.5 ... 4.0)
        } else {
            interval = isInteractivePreview
                ? Double.random(in: 3.5 ... 6.0)
                : Double.random(in: 6.5 ... 11.5)
        }

        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.performIdleEvent()
            }
        }
        timer.tolerance = isInteractivePreview ? 0.3 : 0.8
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    private func performIdleEvent() {
        idleTimer = nil
        guard canAnimate, !shouldReduceMotion else { return }

        var extraCooldown: Double = 0

        if isHovering || isPopoverOpen {
            triggerBlink(double: Double.random(in: 0 ..< 1) < 0.25)
        } else {
            let roll = Double.random(in: 0 ..< 1)
            if roll < 0.24 {
                // 1. 偷看右侧状态栏实时指标（或随机向左看一眼）
                let lookRight = Double.random(in: 0 ..< 1) < 0.68
                let gx: CGFloat = lookRight ? CGFloat.random(in: 0.72 ... 0.90) : CGFloat.random(in: -0.86 ... -0.68)
                let gy: CGFloat = CGFloat.random(in: -0.10 ... 0.14)
                let hold = Double.random(in: 1.0 ... 1.65)
                runIdleGlanceSequence(steps: [
                    (delay: 0.0, gaze: CGPoint(x: gx, y: gy), blink: false),
                    (delay: hold, gaze: .zero, blink: Double.random(in: 0 ..< 1) < 0.35)
                ])
                extraCooldown = hold
            } else if roll < 0.46 {
                // 2. 经典“左看 → 右看 → 回正”夜巡双段扫视
                let firstDir: CGFloat = Bool.random() ? -1.0 : 1.0
                let firstHold = Double.random(in: 0.68 ... 0.92)
                let secondHold = Double.random(in: 0.78 ... 1.05)
                runIdleGlanceSequence(steps: [
                    (delay: 0.0, gaze: CGPoint(x: firstDir * 0.80, y: -0.06), blink: false),
                    (delay: firstHold, gaze: CGPoint(x: -firstDir * 0.80, y: 0.04), blink: false),
                    (delay: firstHold + secondHold, gaze: .zero, blink: true)
                ])
                extraCooldown = firstHold + secondHold
            } else if roll < 0.64 {
                // 3. 向下偷瞄屏幕（像在好奇地看你正在用的窗口）
                let gx = CGFloat.random(in: -0.45 ... 0.45)
                let hold = Double.random(in: 0.95 ... 1.45)
                runIdleGlanceSequence(steps: [
                    (delay: 0.0, gaze: CGPoint(x: gx, y: 0.62), blink: false),
                    (delay: hold, gaze: .zero, blink: false)
                ])
                extraCooldown = hold
            } else if roll < 0.86 {
                // 4. 自然单次眨眼
                triggerBlink(double: false)
            } else {
                // 5. 俏皮双眨眼
                triggerBlink(double: true)
            }
        }

        if extraCooldown > 0 {
            let nextWait = extraCooldown + (isInteractivePreview ? Double.random(in: 3.0 ... 5.0) : Double.random(in: 5.5 ... 9.5))
            let timer = Timer(timeInterval: nextWait, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.performIdleEvent()
                }
            }
            timer.tolerance = isInteractivePreview ? 0.3 : 0.8
            RunLoop.main.add(timer, forMode: .common)
            idleTimer = timer
        } else {
            scheduleNextIdleEvent()
        }
    }

    private func runIdleGlanceSequence(steps: [(delay: Double, gaze: CGPoint, blink: Bool)]) {
        cancelPendingGlanceReset()
        for step in steps {
            if step.delay <= 0.001 {
                idleGlanceGaze = step.gaze
                if step.blink { triggerBlink(double: false) }
                recomputeTargets()
                startFrameTimerIfNeeded()
            } else {
                let timer = Timer(timeInterval: step.delay, repeats: false) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.canAnimate, !self.isHovering, !self.isPopoverOpen else { return }
                        self.idleGlanceGaze = step.gaze
                        if step.blink { self.triggerBlink(double: false) }
                        self.recomputeTargets()
                        self.startFrameTimerIfNeeded()
                    }
                }
                timer.tolerance = 0.06
                RunLoop.main.add(timer, forMode: .common)
                glanceTimers.append(timer)
            }
        }
    }

    private func cancelPendingGlanceReset() {
        for timer in glanceTimers {
            timer.invalidate()
        }
        glanceTimers.removeAll()
    }

    private func stopFrameTimer() {
        frameTimer?.invalidate()
        frameTimer = nil
    }

    private func stopAllTimers() {
        stopFrameTimer()
        idleTimer?.invalidate()
        idleTimer = nil
        cancelPendingGlanceReset()
    }
}

extension TarsierMenuBarIcon {
    init(pose: TarsierEyeAnimator.Pose, color: Color = .primary) {
        self.init(
            color: color,
            blinkProgress: pose.blinkProgress,
            gazeX: pose.gazeX,
            gazeY: pose.gazeY,
            pupilRadiusOverride: pose.pupilRadius,
            catchlightStrength: pose.catchlightStrength
        )
    }

    /// 在已翻转的 CoreGraphics 上下文中直接绘制双环大眼图标，避免菜单栏动画走 SwiftUI ImageRenderer。
    nonisolated static func draw(in cg: CGContext, rect: CGRect, pose: TarsierEyeAnimator.Pose, color: CGColor) {
        let w = rect.width
        let h = rect.height
        let sx = w / 22.0
        let sy = h / 18.0
        let s = min(sx, sy)
        let ox = rect.minX + (w - 22.0 * s) * 0.5
        let oy = rect.minY + (h - 18.0 * s) * 0.5

        let ringR = 5.1 * s
        let strokeW = 1.65 * s
        let pupilR = pose.pupilRadius * s
        let openness = max(0.0, min(1.0, 1.0 - pose.blinkProgress))

        let innerRadius = ringR - strokeW * 0.5
        let maxTravel = max(0.0, innerRadius - 0.42 * s - pupilR)
        let clampedGazeDist = hypot(pose.gazeX, pose.gazeY)
        let normGX = clampedGazeDist > 1.0 ? pose.gazeX / clampedGazeDist : pose.gazeX
        let normGY = clampedGazeDist > 1.0 ? pose.gazeY / clampedGazeDist : pose.gazeY
        let pupilDX = normGX * maxTravel
        let pupilDY = normGY * maxTravel

        cg.setFillColor(color)
        cg.setStrokeColor(color)

        for cxRaw in [CGFloat(6.2), CGFloat(15.8)] {
            let cx = ox + cxRaw * s
            let cy = oy + 9.0 * s
            let lidCY = cy + (1.0 - openness) * ringR * 0.22

            if openness <= 0.14 {
                let closeRatio = 1.0 - openness / 0.14
                cg.saveGState()
                cg.setLineWidth(strokeW)
                cg.setLineCap(.round)
                cg.beginPath()
                cg.move(to: CGPoint(x: cx - ringR, y: lidCY))
                cg.addQuadCurve(
                    to: CGPoint(x: cx + ringR, y: lidCY),
                    control: CGPoint(x: cx, y: lidCY + 1.45 * s * closeRatio)
                )
                cg.strokePath()
                cg.restoreGState()
            } else {
                let ry = ringR * openness
                let eyeRect = CGRect(x: cx - ringR, y: lidCY - ry, width: ringR * 2, height: ry * 2)

                let clipInset = strokeW * 0.25
                let clipRect = eyeRect.insetBy(dx: clipInset, dy: min(ry * 0.6, clipInset))
                if clipRect.width > 0.5 && clipRect.height > 0.5 {
                    cg.saveGState()
                    cg.addEllipse(in: clipRect)
                    cg.clip()

                    let px = cx + pupilDX
                    let py = cy + pupilDY
                    let pupilRect = CGRect(x: px - pupilR, y: py - pupilR, width: pupilR * 2, height: pupilR * 2)

                    if pose.catchlightStrength > 0.08 && pupilR >= 1.6 * s {
                        cg.beginPath()
                        cg.addEllipse(in: pupilRect)
                        let glintR = pupilR * 0.28 * min(1.0, pose.catchlightStrength)
                        if glintR > 0.28 * s {
                            let gx = px - pupilR * 0.34
                            let gy = py - pupilR * 0.34
                            cg.addEllipse(in: CGRect(x: gx - glintR, y: gy - glintR, width: glintR * 2, height: glintR * 2))
                        }
                        cg.fillPath(using: .evenOdd)
                    } else {
                        cg.fillEllipse(in: pupilRect)
                    }
                    cg.restoreGState()
                }

                cg.setLineWidth(strokeW)
                cg.strokeEllipse(in: eyeRect)
            }
        }
    }
}

/// 方案 A 菜单栏单色极简模板图标（双环大眼 + 实心瞳孔，支持平滑眨眼、视线追踪与告警态瞳孔放大）
struct TarsierMenuBarIcon: View {
    var isAlert: Bool = false
    var color: Color = .primary
    var size: CGSize = MenuBarLayout.iconSize
    var blinkProgress: CGFloat = 0
    var gazeX: CGFloat = 0
    var gazeY: CGFloat = 0
    var pupilRadiusOverride: CGFloat? = nil
    var catchlightStrength: CGFloat = 0

    var body: some View {
        Canvas { ctx, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let sx = w / 22.0
            let sy = h / 18.0
            let s = min(sx, sy)
            let ox = (w - 22.0 * s) * 0.5
            let oy = (h - 18.0 * s) * 0.5

            let ringR = 5.1 * s
            let strokeW = 1.65 * s
            let rawPupilR = pupilRadiusOverride ?? (isAlert ? 3.05 : 2.1)
            let pupilR = rawPupilR * s

            let openness = max(0.0, min(1.0, 1.0 - blinkProgress))

            // 限制瞳孔最大位移，确保与眼眶内壁始终保留清晰留白
            let innerRadius = ringR - strokeW * 0.5
            let maxTravel = max(0.0, innerRadius - 0.42 * s - pupilR)
            let clampedGazeDist = hypot(gazeX, gazeY)
            let normGX = clampedGazeDist > 1.0 ? gazeX / clampedGazeDist : gazeX
            let normGY = clampedGazeDist > 1.0 ? gazeY / clampedGazeDist : gazeY
            let pupilDX = normGX * maxTravel
            let pupilDY = normGY * maxTravel

            for cxRaw in [CGFloat(6.2), CGFloat(15.8)] {
                let cx = ox + cxRaw * s
                let cy = oy + 9.0 * s
                // 上眼睑下落幅度大于下眼睑上提，更贴近真实眨眼形态
                let lidCY = cy + (1.0 - openness) * ringR * 0.22

                if openness <= 0.14 {
                    // 闭合态：轻柔微笑弧线眼睑
                    let closeRatio = 1.0 - openness / 0.14
                    var lidPath = Path()
                    lidPath.move(to: CGPoint(x: cx - ringR, y: lidCY))
                    lidPath.addQuadCurve(
                        to: CGPoint(x: cx + ringR, y: lidCY),
                        control: CGPoint(x: cx, y: lidCY + 1.45 * s * closeRatio)
                    )
                    ctx.stroke(
                        lidPath,
                        with: .color(color),
                        style: StrokeStyle(lineWidth: strokeW, lineCap: .round)
                    )
                } else {
                    let ry = ringR * openness
                    let eyeRect = CGRect(x: cx - ringR, y: lidCY - ry, width: ringR * 2, height: ry * 2)
                    let eyePath = Path(ellipseIn: eyeRect)

                    // 裁剪瞳孔在眼睑开口内，眨眼时自然被眼睑遮盖（使用轻量上下文拷贝，避免离屏位图分配）
                    let clipInset = strokeW * 0.25
                    let clipRect = eyeRect.insetBy(dx: clipInset, dy: min(ry * 0.6, clipInset))
                    if clipRect.width > 0.5 && clipRect.height > 0.5 {
                        var clippedCtx = ctx
                        clippedCtx.clip(to: Path(ellipseIn: clipRect))

                        let px = cx + pupilDX
                        let py = cy + pupilDY
                        let pupilRect = CGRect(x: px - pupilR, y: py - pupilR, width: pupilR * 2, height: pupilR * 2)

                        if catchlightStrength > 0.08 && pupilR >= 1.6 * s {
                            // 奇偶填充镂空高光点，浅色/深色/毛玻璃菜单栏均无混合伪影
                            var pupilPath = Path()
                            pupilPath.addEllipse(in: pupilRect)
                            let glintR = pupilR * 0.28 * min(1.0, catchlightStrength)
                            if glintR > 0.28 * s {
                                let gx = px - pupilR * 0.34
                                let gy = py - pupilR * 0.34
                                pupilPath.addEllipse(in: CGRect(x: gx - glintR, y: gy - glintR, width: glintR * 2, height: glintR * 2))
                            }
                            clippedCtx.fill(pupilPath, with: .color(color), style: FillStyle(eoFill: true))
                        } else {
                            clippedCtx.fill(Path(ellipseIn: pupilRect), with: .color(color))
                        }
                    }

                    ctx.stroke(eyePath, with: .color(color), style: StrokeStyle(lineWidth: strokeW))
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

/// 标准 GitHub Invertocat 矢量轮廓图标（16×16 归一化坐标系）
struct GitHubMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 16.0
        let ox = rect.minX + (rect.width - 16.0 * s) * 0.5
        let oy = rect.minY + (rect.height - 16.0 * s) * 0.5
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }

        var path = Path()
        path.move(to: pt(8.0, 0.0))
        path.addCurve(to: pt(0.0, 8.0), control1: pt(3.58, 0.0), control2: pt(0.0, 3.58))
        path.addCurve(to: pt(5.47, 15.59), control1: pt(0.0, 11.54), control2: pt(2.29, 14.53))
        path.addCurve(to: pt(6.02, 15.21), control1: pt(5.87, 15.66), control2: pt(6.02, 15.42))
        path.addCurve(to: pt(6.01, 13.72), control1: pt(6.02, 15.02), control2: pt(6.01, 14.39))
        path.addCurve(to: pt(3.32, 12.78), control1: pt(4.00, 14.09), control2: pt(3.48, 13.23))
        path.addCurve(to: pt(2.50, 11.65), control1: pt(3.23, 12.55), control2: pt(2.84, 11.84))
        path.addCurve(to: pt(2.49, 11.12), control1: pt(2.22, 11.50), control2: pt(1.82, 11.13))
        path.addCurve(to: pt(3.72, 11.94), control1: pt(3.12, 11.11), control2: pt(3.57, 11.70))
        path.addCurve(to: pt(6.05, 12.60), control1: pt(4.44, 13.15), control2: pt(5.59, 12.81))
        path.addCurve(to: pt(6.56, 11.53), control1: pt(6.12, 12.08), control2: pt(6.33, 11.73))
        path.addCurve(to: pt(2.92, 7.58), control1: pt(4.78, 11.33), control2: pt(2.92, 10.64))
        path.addCurve(to: pt(3.74, 5.43), control1: pt(2.92, 6.71), control2: pt(3.23, 5.99))
        path.addCurve(to: pt(3.82, 3.31), control1: pt(3.66, 5.23), control2: pt(3.38, 4.41))
        path.addCurve(to: pt(6.02, 4.13), control1: pt(3.82, 3.31), control2: pt(4.49, 3.10))
        path.addCurve(to: pt(8.02, 3.86), control1: pt(6.66, 3.95), control2: pt(7.34, 3.86))
        path.addCurve(to: pt(10.02, 4.13), control1: pt(8.70, 3.86), control2: pt(9.38, 3.95))
        path.addCurve(to: pt(12.22, 3.31), control1: pt(11.55, 3.09), control2: pt(12.22, 3.31))
        path.addCurve(to: pt(12.30, 5.43), control1: pt(12.66, 4.41), control2: pt(12.38, 5.23))
        path.addCurve(to: pt(13.12, 7.58), control1: pt(12.81, 5.99), control2: pt(13.12, 6.70))
        path.addCurve(to: pt(9.47, 11.53), control1: pt(13.12, 10.65), control2: pt(11.25, 11.33))
        path.addCurve(to: pt(10.01, 13.01), control1: pt(9.76, 11.78), control2: pt(10.01, 12.26))
        path.addCurve(to: pt(10.00, 15.21), control1: pt(10.01, 14.08), control2: pt(10.00, 14.94))
        path.addCurve(to: pt(10.55, 15.59), control1: pt(10.00, 15.42), control2: pt(10.15, 15.67))
        path.addCurve(to: pt(16.0, 8.0), control1: pt(13.71, 14.53), control2: pt(16.0, 11.54))
        path.addCurve(to: pt(8.0, 0.0), control1: pt(16.0, 3.58), control2: pt(12.42, 0.0))
        path.closeSubpath()
        return path
    }
}

struct GitHubMarkIcon: View {
    var size: CGFloat = 13

    var body: some View {
        GitHubMarkShape()
            .frame(width: size, height: size)
    }
}
