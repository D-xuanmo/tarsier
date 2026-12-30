import SwiftUI
import Testing
import Combine
@testable import Tarsier

struct MenuBarStatusTests {
    @MainActor
    @Test func roundedReadingsStillUpdateAtTemperatureThresholds() {
        #expect(MenuBarTemperatureView(celsius: 70.1) == MenuBarTemperatureView(celsius: 70.2))
        #expect(MenuBarTemperatureView(celsius: 67.9) != MenuBarTemperatureView(celsius: 68))
        #expect(MenuBarTemperatureView(celsius: 81.9) != MenuBarTemperatureView(celsius: 82))
    }

    @MainActor
    @Test func idleLoadChangesReachTheirFinalPoseInOneUpdate() {
        let animator = TarsierEyeAnimator()
        defer { animator.stop() }
        var changes = 0
        let subscription = animator.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        for (index, load) in [65.0, 81, 45].enumerated() {
            animator.updateMetrics(cpuUsage: load, isAlert: false)
            #expect(changes == index + 1)
            #expect(abs(animator.pose.pupilRadius - (2.1 + (load - 45) / 40 * 0.45)) < 0.0001)
            animator.updateMetrics(cpuUsage: load, isAlert: false)
            #expect(changes == index + 1)
        }
        animator.setActive(visible: false, animationsEnabled: true)
        animator.updateMetrics(cpuUsage: 80, isAlert: false)
        #expect(animator.pose == TarsierEyeAnimator.Pose())
    }

    @MainActor
    @Test func staticEyeOnlyPublishesVisibleAlertChanges() {
        let animator = TarsierEyeAnimator()
        animator.setActive(visible: true, animationsEnabled: false)
        var changes = 0
        let subscription = animator.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        for load in [2.0, 36, 60, 80] {
            animator.setActive(visible: true, animationsEnabled: false)
            animator.updateMetrics(cpuUsage: load, isAlert: false)
        }
        #expect(changes == 0)
        animator.updateMetrics(cpuUsage: 85, isAlert: true)
        animator.updateMetrics(cpuUsage: 89, isAlert: true)
        #expect(changes == 1)
        #expect(animator.pose.pupilRadius == 3.05)
        animator.updateMetrics(cpuUsage: 45, isAlert: false)
        #expect(changes == 2)
        #expect(animator.pose == TarsierEyeAnimator.Pose())
    }

    @Test func temperatureIndicatorAndIconUseTheSameAlertThreshold() {
        #expect(MenuBarStatus.temperatureIndicator(for: 67.9) == nil)
        #expect(MenuBarStatus.temperatureIndicator(for: 68) == TarsierPalette.warning)
        #expect(MenuBarStatus.temperatureIndicator(for: 81.9) == TarsierPalette.warning)
        #expect(MenuBarStatus.temperatureIndicator(for: 82) == TarsierPalette.danger)
        #expect(!MenuBarStatus.isAlert(CPUMetrics(totalUsage: 84.9, temperatureC: 81.9)))
        #expect(MenuBarStatus.isAlert(CPUMetrics(temperatureC: 82)))
        #expect(MenuBarStatus.isAlert(CPUMetrics(totalUsage: 85)))
        #expect(!MenuBarStatus.isAlert(CPUMetrics()))
    }

    @MainActor
    @Test func temperatureTextMatchesSystemForeground() throws {
        for scheme in [ColorScheme.light, .dark] {
            for celsius in [46.0, 68.0, 82.0, 100.0] {
                let reference = Text(String(format: "%.0f°C", celsius))
                    .font(.system(size: MenuBarLayout.metricFontSize, weight: MenuBarLayout.metricFontWeight).monospacedDigit())
                    .tracking(MenuBarLayout.textTracking)
                    .foregroundStyle(.primary)
                let reading = MenuBarTemperatureView(celsius: celsius)
                // 只比较文字区域，下方的告警标记不占用读数的布局空间。
                let expected = try #require(ImageRenderer(content: reference.environment(\.colorScheme, scheme)).cgImage)
                let actual = try #require(ImageRenderer(content: reading.environment(\.colorScheme, scheme)).cgImage)
                #expect(actual.width == expected.width)
                #expect(actual.height == expected.height)
                let expectedPixels = try #require(expected.dataProvider?.data)
                let actualPixels = try #require(actual.dataProvider?.data)
                #expect(actualPixels == expectedPixels)
            }
        }
    }

    @Test func compactFormattingPreventsOverflowAcrossRanges() {
        #expect(MenuBarMetricFormat.power(-1) == "0.0W")
        #expect(MenuBarMetricFormat.power(0) == "0.0W")
        #expect(MenuBarMetricFormat.power(12.36) == "12.4W")
        #expect(MenuBarMetricFormat.power(99.94) == "99.9W")
        #expect(MenuBarMetricFormat.power(99.96) == "100W")
        #expect(MenuBarMetricFormat.power(142.4) == "142W")

        #expect(MenuBarMetricFormat.networkRate(0) == "0K")
        #expect(MenuBarMetricFormat.networkRate(512 * 1024) == "512K")
        #expect(MenuBarMetricFormat.networkRate(999.6 * 1024) == "1.0M")
        #expect(MenuBarMetricFormat.networkRate(12.5 * 1_048_576) == "12.5M")
        #expect(MenuBarMetricFormat.networkRate(100.0 * 1_048_576) == "100M")
        #expect(MenuBarMetricFormat.networkRate(1.2 * 1_073_741_824) == "1.2G")

        let pair = MenuBarMetricFormat.network(upBytesPerSec: 256 * 1024, downBytesPerSec: 12.5 * 1_048_576)
        #expect(pair == MenuBarNetworkReading(upload: "256K", download: "12.5M"))
        #expect(pair.accessibilityLabel == "↑256K, ↓12.5M")

        #expect(MenuBarMetricFormat.memory(0) == "0M")
        #expect(MenuBarMetricFormat.memory(512 * 1_048_576) == "512M")
        #expect(MenuBarMetricFormat.memory(1000 * 1_048_576) == "1.0G")
        #expect(MenuBarMetricFormat.memory(UInt64(16.4 * 1_073_741_824)) == "16.4G")
        #expect(MenuBarMetricFormat.memory(128 * 1_073_741_824) == "128G")
    }

    @MainActor
    @Test func compactReadingsStayTightAndKeepSameDigitWidthsStable() throws {
        let typicalA = MenuBarReadings(
            showIcon: true,
            sparkline: [5, 10, 15],
            cpu: MenuBarMetricFormat.cpu(16),
            temperature: MenuBarTemperatureView(celsius: 61),
            memory: MenuBarMetricFormat.memory(UInt64(24.0 * 1_073_741_824)),
            network: MenuBarMetricFormat.network(upBytesPerSec: 12 * 1024, downBytesPerSec: 20 * 1024),
            battery: MenuBarMetricFormat.battery(80),
            power: MenuBarMetricFormat.power(19.5),
            fans: [FanSensorMetrics(index: 0, currentRPM: 2304), FanSensorMetrics(index: 1, currentRPM: 2496)]
        )
        let typicalB = MenuBarReadings(
            showIcon: true,
            sparkline: [20, 40, 60],
            cpu: MenuBarMetricFormat.cpu(48),
            temperature: MenuBarTemperatureView(celsius: 72),
            memory: MenuBarMetricFormat.memory(UInt64(18.6 * 1_073_741_824)),
            network: MenuBarMetricFormat.network(upBytesPerSec: 45 * 1024, downBytesPerSec: 85 * 1024),
            battery: MenuBarMetricFormat.battery(64),
            power: MenuBarMetricFormat.power(24.8),
            fans: [FanSensorMetrics(index: 0, currentRPM: 1850), FanSensorMetrics(index: 1, currentRPM: 1920)]
        )
        let maximum = MenuBarReadings(
            showIcon: true,
            sparkline: [80, 95, 100],
            cpu: MenuBarMetricFormat.cpu(100),
            temperature: MenuBarTemperatureView(celsius: 100),
            memory: MenuBarMetricFormat.memory(UInt64(99.9 * 1_073_741_824)),
            network: MenuBarMetricFormat.network(upBytesPerSec: 88.8 * 1_048_576, downBytesPerSec: 99.9 * 1_048_576),
            battery: MenuBarMetricFormat.battery(100),
            power: MenuBarMetricFormat.power(99.9),
            fans: [FanSensorMetrics(index: 0, currentRPM: 5400, controlMode: .manual), FanSensorMetrics(index: 1, currentRPM: 5600)]
        )

        func renderedWidth(_ readings: MenuBarReadings) throws -> Int {
            let renderer = ImageRenderer(content: MenuBarStatusLabelView(readings: readings).padding(.vertical, 2))
            renderer.scale = 2
            return try #require(renderer.cgImage).width
        }

        let widthA = try renderedWidth(typicalA)
        let widthB = try renderedWidth(typicalB)
        let widthMax = try renderedWidth(maximum)

        // 同位数读数依赖等宽数字，宽度完全一致
        #expect(widthA == widthB)
        // 日常读数不再按极限百位/小数位预留空洞，明显更紧凑
        #expect(widthA < widthMax)
        #expect(typicalA.layoutSignature == maximum.layoutSignature)
    }

    @Test func widthStabilizerExpandsImmediatelyAndDebouncesShrink() {
        var stabilizer = MenuBarWidthStabilizer()
        let sigA = MenuBarReadings(showIcon: true, cpu: "16%").layoutSignature
        let sigB = MenuBarReadings(showIcon: true, cpu: "16%", memory: "24.0G").layoutSignature

        #expect(stabilizer.resolveLength(desired: 180, layoutSignature: sigA, force: false) == 180)
        // 变宽立即生效
        #expect(stabilizer.resolveLength(desired: 192, layoutSignature: sigA, force: false) == 192)
        // 小于阈值的回缩不触发重排
        #expect(stabilizer.resolveLength(desired: 190, layoutSignature: sigA, force: false) == nil)
        // 超过阈值的回缩需连续稳定确认
        for _ in 1..<MenuBarWidthStabilizer.shrinkConfirmationCount {
            #expect(stabilizer.resolveLength(desired: 180, layoutSignature: sigA, force: false) == nil)
        }
        #expect(stabilizer.resolveLength(desired: 180, layoutSignature: sigA, force: false) == 180)
        // 切换显示项时立即重算
        #expect(stabilizer.resolveLength(desired: 160, layoutSignature: sigB, force: false) == 160)
    }

    @Test func widthStabilizerPausesShrinkWhilePopoverIsOpen() {
        var stabilizer = MenuBarWidthStabilizer()
        let sigA = MenuBarReadings(showIcon: true, cpu: "98%").layoutSignature
        let sigB = MenuBarReadings(showIcon: true, cpu: "98%", memory: "16.0G").layoutSignature

        #expect(stabilizer.resolveLength(desired: 180, layoutSignature: sigA, force: false, allowShrink: false) == 180)
        // 浮窗展开时仍允许立即变宽，避免文字被裁切
        #expect(stabilizer.resolveLength(desired: 192, layoutSignature: sigA, force: false, allowShrink: false) == 192)
        // 浮窗展开时暂缓自动收缩，即使连续多次超过收缩确认阈值也不收缩
        for _ in 0..<(MenuBarWidthStabilizer.shrinkConfirmationCount + 2) {
            #expect(stabilizer.resolveLength(desired: 180, layoutSignature: sigA, force: false, allowShrink: false) == nil)
        }
        // 显式强制更新或显示项变化仍立即生效
        #expect(stabilizer.resolveLength(desired: 180, layoutSignature: sigA, force: true, allowShrink: false) == 180)
        #expect(stabilizer.resolveLength(desired: 160, layoutSignature: sigB, force: false, allowShrink: false) == 160)
        // 浮窗关闭后恢复正常的连续确认收缩逻辑
        for _ in 1..<MenuBarWidthStabilizer.shrinkConfirmationCount {
            #expect(stabilizer.resolveLength(desired: 150, layoutSignature: sigB, force: false, allowShrink: true) == nil)
        }
        #expect(stabilizer.resolveLength(desired: 150, layoutSignature: sigB, force: false, allowShrink: true) == 150)
    }

    @Test func rightAnchoredPopoverPositioningKeepsScreenXStableAcrossLeftwardResizes() {
        let screenMaxX: CGFloat = 1200
        var positioning = RightAnchoredPopoverPositioning()

        let initialBounds = NSRect(x: 0, y: 0, width: 180, height: 22)
        let initialRect = positioning.anchorToCenter(of: initialBounds)
        let initialScreenX = (screenMaxX - initialBounds.width) + initialRect.midX

        // 状态栏向左撑开与回缩时，锚点在屏幕上的绝对 X 坐标应完全不变
        for width in [CGFloat(187), CGFloat(204), CGFloat(180)] {
            let bounds = NSRect(x: 0, y: 0, width: width, height: 22)
            let rect = positioning.resolveRect(in: bounds)
            let screenX = (screenMaxX - bounds.width) + rect.midX
            #expect(screenX == initialScreenX)
            #expect(rect.minX >= bounds.minX)
            #expect(rect.maxX <= bounds.maxX)
        }

        // 布局剧烈收缩导致原偏移超出边界时，应夹回 bounds 内并更新参考距离
        let shrunkBounds = NSRect(x: 0, y: 0, width: 30, height: 22)
        let clampedRect = positioning.resolveRect(in: shrunkBounds)
        #expect(clampedRect.minX >= shrunkBounds.minX)
        #expect(clampedRect.maxX <= shrunkBounds.maxX)
        let clampedScreenX = (screenMaxX - shrunkBounds.width) + clampedRect.midX

        let reboundBounds = NSRect(x: 0, y: 0, width: 37, height: 22)
        let reboundRect = positioning.resolveRect(in: reboundBounds)
        let reboundScreenX = (screenMaxX - reboundBounds.width) + reboundRect.midX
        #expect(reboundScreenX == clampedScreenX)
    }

    @MainActor
    @Test func monochromeMenuBarUsesTemplateImageAndColorAccentsOptOut() throws {
        let renderer = MenuBarImageRenderer()
        renderer.readings = MenuBarReadings(
            showIcon: true,
            cpu: "24%",
            temperature: MenuBarTemperatureView(celsius: 58),
            network: MenuBarMetricFormat.network(upBytesPerSec: 12 * 1024, downBytesPerSec: 48 * 1024),
            battery: "80%",
            power: "18.4W",
            fans: [FanSensorMetrics(index: 0, currentRPM: 1800, controlMode: .automatic)]
        )
        let width = ceil(max(MenuBarLayout.minimumItemLength, renderer.contentWidth + MenuBarLayout.horizontalPadding * 2))
        let templateImage = renderer.makeImage(canvasWidth: width)
        #expect(!renderer.usesColorAccents)
        #expect(templateImage.isTemplate)
        #expect(templateImage.size.width == width)
        #expect(templateImage.size.height == MenuBarLayout.canvasHeight)

        // 模板图前景应保留满不透明度，避免系统着色时整体发灰
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width * 2),
            pixelsHigh: Int(templateImage.size.height * 2),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        rep.size = templateImage.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        templateImage.draw(in: NSRect(origin: .zero, size: templateImage.size))
        NSGraphicsContext.restoreGraphicsState()

        let data = try #require(rep.bitmapData)
        var maxAlpha: UInt8 = 0
        for idx in stride(from: 3, to: rep.bytesPerRow * rep.pixelsHigh, by: 4) {
            if data[idx] > maxAlpha { maxAlpha = data[idx] }
        }
        #expect(maxAlpha == 255)

        // 高温告警下划线 -> 彩色动态图
        renderer.readings = MenuBarReadings(
            showIcon: true,
            temperature: MenuBarTemperatureView(celsius: 75)
        )
        #expect(renderer.usesColorAccents)
        #expect(!renderer.makeImage(canvasWidth: width).isTemplate)

        // 手动风扇 -> 彩色动态图
        renderer.readings = MenuBarReadings(
            showIcon: true,
            fans: [FanSensorMetrics(index: 0, currentRPM: 3200, controlMode: .manual)]
        )
        #expect(renderer.usesColorAccents)
        #expect(!renderer.makeImage(canvasWidth: width).isTemplate)

        // 能效建议绿点 -> 彩色动态图
        renderer.readings = MenuBarReadings(showIcon: true, cpu: "12%")
        renderer.hasSuggestion = true
        #expect(renderer.usesColorAccents)
        #expect(!renderer.makeImage(canvasWidth: width).isTemplate)
    }

    @MainActor
    @Test func coloredMenuBarImageAdaptsToDrawingAppearance() throws {
        let renderer = MenuBarImageRenderer()
        renderer.readings = MenuBarReadings(
            showIcon: true,
            temperature: MenuBarTemperatureView(celsius: 75),
            battery: "80%"
        )
        let width = ceil(max(MenuBarLayout.minimumItemLength, renderer.contentWidth + MenuBarLayout.horizontalPadding * 2))
        let image = renderer.makeImage(canvasWidth: width)
        #expect(!image.isTemplate)

        func averageOpaqueLuminance(appearanceName: NSAppearance.Name) throws -> Double {
            let appearance = try #require(NSAppearance(named: appearanceName))
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(width * 2),
                pixelsHigh: Int(image.size.height * 2),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            rep.size = image.size
            appearance.performAsCurrentDrawingAppearance {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                image.draw(in: NSRect(origin: .zero, size: image.size))
                NSGraphicsContext.restoreGraphicsState()
            }
            let data = try #require(rep.bitmapData)
            var sum = 0.0
            var count = 0
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    let offset = y * rep.bytesPerRow + x * 4
                    let a = data[offset + 3]
                    if a >= 128 {
                        let r = Double(data[offset])
                        let g = Double(data[offset + 1])
                        let b = Double(data[offset + 2])
                        sum += (0.299 * r + 0.587 * g + 0.114 * b)
                        count += 1
                    }
                }
            }
            #expect(count > 0)
            return sum / Double(max(1, count))
        }

        let lightLuma = try averageOpaqueLuminance(appearanceName: .aqua)
        let darkLuma = try averageOpaqueLuminance(appearanceName: .darkAqua)
        #expect(darkLuma > lightLuma + 80)
    }

    @MainActor
    @Test func stackedNetworkViewMatchesFanVerticalHeightAndTracksBothDirections() throws {
        let networkView = MenuBarNetworkSpeedView(
            network: MenuBarMetricFormat.network(upBytesPerSec: 128 * 1024, downBytesPerSec: 4.5 * 1_048_576)
        )
        let fanView = MenuBarFanSpeedView(
            fans: [
                FanSensorMetrics(index: 0, currentRPM: 1850),
                FanSensorMetrics(index: 1, currentRPM: 1920)
            ]
        )

        let netRenderer = ImageRenderer(content: networkView)
        netRenderer.scale = 2
        let fanRenderer = ImageRenderer(content: fanView)
        fanRenderer.scale = 2

        let netImage = try #require(netRenderer.cgImage)
        let fanImage = try #require(fanRenderer.cgImage)
        #expect(netImage.height == fanImage.height)
        #expect(CGFloat(netImage.height) / netRenderer.scale <= MenuBarLayout.canvasHeight)

        let base = MenuBarReadings(
            showIcon: true,
            network: MenuBarMetricFormat.network(upBytesPerSec: 10 * 1024, downBytesPerSec: 20 * 1024)
        )
        let uploadChanged = MenuBarReadings(
            showIcon: true,
            network: MenuBarMetricFormat.network(upBytesPerSec: 15 * 1024, downBytesPerSec: 20 * 1024)
        )
        let downloadChanged = MenuBarReadings(
            showIcon: true,
            network: MenuBarMetricFormat.network(upBytesPerSec: 10 * 1024, downBytesPerSec: 25 * 1024)
        )
        #expect(base != uploadChanged)
        #expect(base != downloadChanged)
        #expect(base.accessibilityLabel.contains("↑10K, ↓20K"))
    }

    @MainActor
    @Test func customItemOrderSplitsAroundIconAndShiftsEyeCenter() {
        // sanitized 去重并补齐缺失项
        let sanitized = MenuBarDisplayItem.sanitized([.network, .cpu, .network, .icon])
        #expect(sanitized.count == MenuBarDisplayItem.allCases.count)
        #expect(sanitized.prefix(3) == [.network, .cpu, .icon])

        let defaultReadings = MenuBarReadings(
            showIcon: true,
            cpu: "24%",
            memory: "16.0G",
            network: MenuBarMetricFormat.network(upBytesPerSec: 10 * 1024, downBytesPerSec: 20 * 1024),
            itemOrder: MenuBarDisplayItem.defaultOrder
        )
        let customOrder: [MenuBarDisplayItem] = [.network, .cpu, .icon, .memory, .temp, .sparkline, .battery, .power, .fan]
        let reorderedReadings = MenuBarReadings(
            showIcon: true,
            cpu: "24%",
            memory: "16.0G",
            network: MenuBarMetricFormat.network(upBytesPerSec: 10 * 1024, downBytesPerSec: 20 * 1024),
            itemOrder: customOrder
        )

        #expect(defaultReadings.leadingMetricItems.isEmpty)
        #expect(defaultReadings.trailingMetricItems == [.cpu, .memory, .network])
        #expect(reorderedReadings.leadingMetricItems == [.network, .cpu])
        #expect(reorderedReadings.trailingMetricItems == [.memory])
        #expect(defaultReadings.layoutSignature != reorderedReadings.layoutSignature)

        let renderer = MenuBarImageRenderer()
        renderer.readings = defaultReadings
        let defaultEyeX = renderer.eyeCenterX(in: 220)

        renderer.readings = reorderedReadings
        let shiftedEyeX = renderer.eyeCenterX(in: 220)
        #expect(shiftedEyeX > defaultEyeX + 20)

        let img = renderer.makeImage(canvasWidth: ceil(renderer.contentWidth + MenuBarLayout.horizontalPadding * 2))
        #expect(img.isTemplate)
        #expect(img.size.width > 0)
    }

    @MainActor
    @Test func pureCoreGraphicsMenuBarRendersAllItemsAndMatchesTemplateRules() throws {
        func renderOpaquePixelCount(_ image: NSImage, appearanceName: NSAppearance.Name) throws -> Int {
            #expect(image.size.height == MenuBarLayout.canvasHeight)
            let appearance = try #require(NSAppearance(named: appearanceName))
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: max(1, Int(image.size.width * 2)),
                pixelsHigh: max(1, Int(image.size.height * 2)),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            rep.size = image.size
            appearance.performAsCurrentDrawingAppearance {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                image.draw(in: NSRect(origin: .zero, size: image.size))
                NSGraphicsContext.restoreGraphicsState()
            }
            let data = try #require(rep.bitmapData)
            // 2× 下最外侧一行像素应留空，包括高温和第二行手动转速的下划线。
            for y in [0, rep.pixelsHigh - 1] {
                let edgeIsClear = (0..<rep.pixelsWide).allSatisfy { x in
                    data[y * rep.bytesPerRow + x * 4 + 3] == 0
                }
                #expect(edgeIsClear)
            }
            var opaque = 0
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    if data[y * rep.bytesPerRow + x * 4 + 3] >= 128 {
                        opaque += 1
                    }
                }
            }
            return opaque
        }

        let renderer = MenuBarImageRenderer()
        renderer.readings = MenuBarReadings(
            showIcon: true,
            sparkline: [10, 35, 55, 42, 78, 60],
            cpu: MenuBarMetricFormat.cpu(34),
            temperature: MenuBarTemperatureView(celsius: 58),
            memory: MenuBarMetricFormat.memory(UInt64(18.5 * 1_073_741_824)),
            network: MenuBarMetricFormat.network(upBytesPerSec: 120 * 1024, downBytesPerSec: 3.4 * 1_048_576),
            battery: MenuBarMetricFormat.battery(82),
            batterySymbol: TarsierSymbols.batterySymbol(percentage: 82, isCharging: false),
            power: MenuBarMetricFormat.power(19.2),
            fans: [FanSensorMetrics(index: 0, currentRPM: 1850), FanSensorMetrics(index: 1, currentRPM: 1920)]
        )
        let baseWidth = ceil(max(MenuBarLayout.minimumItemLength, renderer.contentWidth + MenuBarLayout.horizontalPadding * 2))
        #expect(baseWidth > 100)

        let templateImg = renderer.makeImage(canvasWidth: baseWidth)
        #expect(templateImg.isTemplate)
        #expect(try renderOpaquePixelCount(templateImg, appearanceName: .aqua) > 100)

        // 眨眼与视线偏移不改变总宽度且能正常绘制
        renderer.pose = TarsierEyeAnimator.Pose(blinkProgress: 0.95, gazeX: 0.8, gazeY: -0.2, pupilRadius: 2.8, catchlightStrength: 0.8)
        let blinkWidth = ceil(max(MenuBarLayout.minimumItemLength, renderer.contentWidth + MenuBarLayout.horizontalPadding * 2))
        #expect(blinkWidth == baseWidth)
        let blinkImg = renderer.makeImage(canvasWidth: blinkWidth)
        #expect(blinkImg.isTemplate)
        #expect(try renderOpaquePixelCount(blinkImg, appearanceName: .aqua) > 50)

        // 彩色模式（高温 + 手动风扇 + 能效建议点）
        renderer.readings = MenuBarReadings(
            showIcon: true,
            sparkline: [20, 60, 90],
            cpu: MenuBarMetricFormat.cpu(88),
            temperature: MenuBarTemperatureView(celsius: 84),
            memory: MenuBarMetricFormat.memory(UInt64(24.0 * 1_073_741_824)),
            network: MenuBarMetricFormat.network(upBytesPerSec: 25 * 1024, downBytesPerSec: 1.2 * 1_048_576),
            battery: MenuBarMetricFormat.battery(60),
            power: MenuBarMetricFormat.power(42.5),
            fans: [FanSensorMetrics(index: 0, currentRPM: 4200, controlMode: .manual), FanSensorMetrics(index: 1, currentRPM: 4300, controlMode: .manual)]
        )
        renderer.hasSuggestion = true
        let coloredWidth = ceil(max(MenuBarLayout.minimumItemLength, renderer.contentWidth + MenuBarLayout.horizontalPadding * 2))
        let coloredImg = renderer.makeImage(canvasWidth: coloredWidth)
        #expect(!coloredImg.isTemplate)
        #expect(try renderOpaquePixelCount(coloredImg, appearanceName: .darkAqua) > 100)
        #expect(try renderOpaquePixelCount(coloredImg, appearanceName: .aqua) > 100)
    }

    @MainActor
    @Test func menuBarRendererReusesCachedStripsAcrossEyePoseFrames() throws {
        func drawImage(_ image: NSImage, appearanceName: NSAppearance.Name) throws {
            let appearance = try #require(NSAppearance(named: appearanceName))
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: max(1, Int(image.size.width * 2)),
                pixelsHigh: max(1, Int(image.size.height * 2)),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            rep.size = image.size
            appearance.performAsCurrentDrawingAppearance {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                image.draw(in: NSRect(origin: .zero, size: image.size))
                NSGraphicsContext.restoreGraphicsState()
            }
        }

        let order: [MenuBarDisplayItem] = [.cpu, .icon, .battery, .power, .temp, .memory, .network, .sparkline, .fan]
        let renderer = MenuBarImageRenderer()
        renderer.readings = MenuBarReadings(
            showIcon: true,
            cpu: "24%",
            temperature: MenuBarTemperatureView(celsius: 58),
            battery: "80%",
            power: "18.4W",
            itemOrder: order
        )
        let width = ceil(max(MenuBarLayout.minimumItemLength, renderer.contentWidth + MenuBarLayout.horizontalPadding * 2))

        let poses: [TarsierEyeAnimator.Pose] = [
            TarsierEyeAnimator.Pose(blinkProgress: 0.0, gazeX: 0.0, gazeY: 0.0, pupilRadius: 2.5, catchlightStrength: 1.0),
            TarsierEyeAnimator.Pose(blinkProgress: 0.4, gazeX: 0.3, gazeY: -0.1, pupilRadius: 2.6, catchlightStrength: 0.9),
            TarsierEyeAnimator.Pose(blinkProgress: 0.95, gazeX: 0.8, gazeY: -0.2, pupilRadius: 2.8, catchlightStrength: 0.8),
            TarsierEyeAnimator.Pose(blinkProgress: 0.5, gazeX: -0.6, gazeY: 0.2, pupilRadius: 2.4, catchlightStrength: 1.0),
            TarsierEyeAnimator.Pose(blinkProgress: 0.0, gazeX: -0.2, gazeY: 0.1, pupilRadius: 2.7, catchlightStrength: 1.0)
        ]

        // 模板模式下左右两条指标位图只光栅化一次，5 帧眨眼/视线动画全程复用
        for pose in poses {
            renderer.pose = pose
            let img = renderer.makeImage(canvasWidth: width)
            #expect(img.isTemplate)
            #expect(img.size.width == width)
        }
        #expect(renderer.stripRasterizeCountForTesting == 2)

        // 指标变更后旧缓存失效，重新光栅化新条带
        renderer.readings = MenuBarReadings(
            showIcon: true,
            cpu: "35%",
            temperature: MenuBarTemperatureView(celsius: 58),
            battery: "80%",
            power: "18.4W",
            itemOrder: order
        )
        let updatedWidth = ceil(max(MenuBarLayout.minimumItemLength, renderer.contentWidth + MenuBarLayout.horizontalPadding * 2))
        let updatedImg = renderer.makeImage(canvasWidth: updatedWidth)
        #expect(updatedImg.isTemplate)
        #expect(renderer.stripRasterizeCountForTesting == 2)

        // 彩色模式按外观缓存：同一外观下多帧动画不重复光栅化，切换新外观才新增 2 条
        renderer.readings = MenuBarReadings(
            showIcon: true,
            cpu: "35%",
            temperature: MenuBarTemperatureView(celsius: 75),
            battery: "80%",
            power: "18.4W",
            itemOrder: order
        )
        let coloredWidth = ceil(max(MenuBarLayout.minimumItemLength, renderer.contentWidth + MenuBarLayout.horizontalPadding * 2))
        for pose in poses.prefix(3) {
            renderer.pose = pose
            let img = renderer.makeImage(canvasWidth: coloredWidth)
            #expect(!img.isTemplate)
            try drawImage(img, appearanceName: .darkAqua)
        }
        #expect(renderer.stripRasterizeCountForTesting == 2)

        // 首次在浅色外观下绘制同一张彩色图，新增 2 条浅色位图缓存
        let lastColoredImg = renderer.makeImage(canvasWidth: coloredWidth)
        try drawImage(lastColoredImg, appearanceName: .aqua)
        #expect(renderer.stripRasterizeCountForTesting == 4)
        // 再次绘制浅色与深色均命中缓存
        try drawImage(lastColoredImg, appearanceName: .aqua)
        try drawImage(lastColoredImg, appearanceName: .darkAqua)
        #expect(renderer.stripRasterizeCountForTesting == 4)
    }

    @MainActor
    @Test func coloredDarkMenuBarIconsRenderPureWhiteWithoutGrayCast() throws {
        let renderer = MenuBarImageRenderer()
        renderer.readings = MenuBarReadings(
            showIcon: true,
            battery: "80%",
            batterySymbol: "battery.75percent",
            power: "18.4W"
        )
        renderer.hasSuggestion = true
        let width = ceil(max(MenuBarLayout.minimumItemLength, renderer.contentWidth + MenuBarLayout.horizontalPadding * 2))
        let image = renderer.makeImage(canvasWidth: width)
        #expect(!image.isTemplate)

        let appearance = try #require(NSAppearance(named: .darkAqua))
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int(width * 2)),
            pixelsHigh: max(1, Int(image.size.height * 2)),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        rep.size = image.size
        appearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(origin: .zero, size: image.size))
            NSGraphicsContext.restoreGraphicsState()
        }

        let data = try #require(rep.bitmapData)
        let startX = Int(Double(rep.pixelsWide) * 0.45)
        var translucentIconPixels = 0
        var checkedNeutralPixels = 0
        var minUnpremulLuma = 255.0

        for y in 0..<rep.pixelsHigh {
            for x in startX..<rep.pixelsWide {
                let offset = y * rep.bytesPerRow + x * 4
                let r = Int(data[offset])
                let g = Int(data[offset + 1])
                let b = Int(data[offset + 2])
                let a = Int(data[offset + 3])
                guard a >= 128 else { continue }
                guard max(r, g, b) - min(r, g, b) <= 3 else { continue }

                let ur = Double(r) * 255.0 / Double(a)
                let ug = Double(g) * 255.0 / Double(a)
                let ub = Double(b) * 255.0 / Double(a)
                let luma = 0.299 * ur + 0.587 * ug + 0.114 * ub
                if luma < minUnpremulLuma { minUnpremulLuma = luma }
                checkedNeutralPixels += 1
                if a >= 150 && a <= 210 {
                    translucentIconPixels += 1
                }
            }
        }

        #expect(checkedNeutralPixels > 50)
        #expect(minUnpremulLuma > 245.0)
        #expect(translucentIconPixels > 5)
    }
}
