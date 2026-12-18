import SwiftUI
import Testing
@testable import Tarsier

@MainActor
struct PerformanceLayoutTests {
    private func measure(_ view: some View, width: CGFloat?) -> CGSize? {
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        var result: CGSize?
        renderer.render { size, _ in result = size }
        return result
    }

    @Test func gridHandlesMaximumWidthAndColumnBreakpoints() {
        let grid = AdaptiveCardGridLayout(minCardWidth: 330, spacing: 12) {
            Color.red.frame(height: 20)
            Color.green.frame(height: 30)
            Color.blue.frame(height: 40)
        }

        #expect(measure(grid, width: .infinity) == CGSize(width: 1014, height: 40))
        #expect(measure(grid, width: nil) == CGSize(width: 330, height: 114))
        #expect(measure(grid, width: 671) == CGSize(width: 671, height: 114))
        #expect(measure(grid, width: 672) == CGSize(width: 672, height: 82))
        #expect(measure(grid, width: 1014) == CGSize(width: 1014, height: 40))
        #expect(measure(grid, width: 1400) == CGSize(width: 1400, height: 40))
    }

    @Test func gridUsesAvailableCardCountWhenProbingMaximumWidth() {
        let grid = AdaptiveCardGridLayout { Color.red.frame(height: 20) }
        #expect(measure(grid, width: .infinity) == CGSize(width: 330, height: 20))
    }

    @Test func networkOverviewFitsFiveRowsBesideChartAtMinimumAndDefaultWidths() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let monitor = SystemMonitor(historyStore: HistoryStore(dbURL: dir.appendingPathComponent("history.sqlite")))
        let overview = NetworkOverview(monitor: monitor, charts: monitor.performanceHistory.chart(for: .fiveMinutes),
                                       interval: nil)

        // 减去侧边栏、分隔线和两侧内边距后，两张卡片仍应在同一排。
        for width: CGFloat in [835, 1115] {
            #expect(measure(overview, width: width) == CGSize(width: width, height: 38 + 28 + 5 * 36))
        }
    }

    @Test func splitRowHandlesMaximumWidthAndStacksWhenNarrow() {
        let row = EqualHeightSplitRow(trailingWidth: 310, spacing: 12) {
            Color.red.frame(height: 20)
            Color.green.frame(height: 30)
        }

        #expect(measure(row, width: .infinity) == CGSize(width: 662, height: 30))
        #expect(measure(row, width: 661) == CGSize(width: 661, height: 62))
        #expect(measure(row, width: 662) == CGSize(width: 662, height: 30))
    }
}
