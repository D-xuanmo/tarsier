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

    @Test func compactFormattingPreventsOverflowAcrossRanges() {
        #expect(MenuBarMetricFormat.power(-1) == "0.0W")
        #expect(MenuBarMetricFormat.power(0) == "0.0W")
        #expect(MenuBarMetricFormat.power(12.36) == "12.4W")
        #expect(MenuBarMetricFormat.power(99.94) == "99.9W")
        #expect(MenuBarMetricFormat.power(99.96) == "100W")
        #expect(MenuBarMetricFormat.power(142.4) == "142W")

        #expect(MenuBarMetricFormat.network(0) == "↓0K")
        #expect(MenuBarMetricFormat.network(512 * 1024) == "↓512K")
        #expect(MenuBarMetricFormat.network(999.6 * 1024) == "↓1.0M")
        #expect(MenuBarMetricFormat.network(12.5 * 1_048_576) == "↓12.5M")
        #expect(MenuBarMetricFormat.network(100.0 * 1_048_576) == "↓100M")
        #expect(MenuBarMetricFormat.network(1.2 * 1_073_741_824) == "↓1.2G")

        #expect(MenuBarMetricFormat.memory(0) == "0M")
        #expect(MenuBarMetricFormat.memory(512 * 1_048_576) == "512M")
        #expect(MenuBarMetricFormat.memory(1000 * 1_048_576) == "1.0G")
        #expect(MenuBarMetricFormat.memory(UInt64(16.4 * 1_073_741_824)) == "16.4G")
        #expect(MenuBarMetricFormat.memory(128 * 1_073_741_824) == "128G")
    }

    @MainActor
    @Test func menuBarLabelWidthStaysFixedAcrossValueRanges() throws {
        let snapshots: [MenuBarReadings] = [
            MenuBarReadings(
                showIcon: true,
                sparkline: [5, 10, 15],
                cpu: MenuBarMetricFormat.cpu(2),
                temperature: MenuBarTemperatureView(celsius: 32),
                memory: MenuBarMetricFormat.memory(512 * 1_048_576),
                network: MenuBarMetricFormat.network(0),
                battery: MenuBarMetricFormat.battery(5),
                power: MenuBarMetricFormat.power(0.0),
                fans: [FanSensorMetrics(index: 0, currentRPM: 0), FanSensorMetrics(index: 1, currentRPM: 0)]
            ),
            MenuBarReadings(
                showIcon: true,
                sparkline: [20, 40, 60],
                cpu: MenuBarMetricFormat.cpu(48),
                temperature: MenuBarTemperatureView(celsius: 72),
                memory: MenuBarMetricFormat.memory(999 * 1_048_576),
                network: MenuBarMetricFormat.network(999 * 1024),
                battery: MenuBarMetricFormat.battery(84),
                power: MenuBarMetricFormat.power(24.8),
                fans: [FanSensorMetrics(index: 0, currentRPM: 1850), FanSensorMetrics(index: 1, currentRPM: 1920)]
            ),
            MenuBarReadings(
                showIcon: true,
                sparkline: [80, 95, 100],
                cpu: MenuBarMetricFormat.cpu(100),
                temperature: MenuBarTemperatureView(celsius: 100),
                memory: MenuBarMetricFormat.memory(UInt64(99.9 * 1_073_741_824)),
                network: MenuBarMetricFormat.network(99.9 * 1_048_576),
                battery: MenuBarMetricFormat.battery(100),
                power: MenuBarMetricFormat.power(99.9),
                fans: [FanSensorMetrics(index: 0, currentRPM: 5400, isManualMode: true), FanSensorMetrics(index: 1, currentRPM: 5600)]
            ),
            MenuBarReadings(
                showIcon: true,
                sparkline: [50, 75, 90],
                cpu: MenuBarMetricFormat.cpu(99),
                temperature: MenuBarTemperatureView(celsius: 85),
                memory: MenuBarMetricFormat.memory(128 * 1_073_741_824),
                network: MenuBarMetricFormat.network(150 * 1_048_576),
                battery: MenuBarMetricFormat.battery(99),
                power: MenuBarMetricFormat.power(140.2),
                fans: [FanSensorMetrics(index: 0, currentRPM: 7200), FanSensorMetrics(index: 1, currentRPM: 800)]
            )
        ]

        var baselineWidth: Int?
        for readings in snapshots {
            let renderer = ImageRenderer(content: MenuBarStatusLabelView(readings: readings).padding(.vertical, 2))
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            if let expected = baselineWidth {
                #expect(image.width == expected)
            } else {
                baselineWidth = image.width
            }
            #expect(readings.layoutSignature == snapshots[0].layoutSignature)
        }
    }
}
