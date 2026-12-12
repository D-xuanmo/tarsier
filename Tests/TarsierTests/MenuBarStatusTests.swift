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
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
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
}
