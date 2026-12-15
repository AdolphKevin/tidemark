import Testing
@testable import TidemarkCore

// 需求（用户 2026-12-13）：分钟线只能取到最近 800 根。新取的一段和本地历史接得上就把历史延续下去；
// 中间断了档，之前的历史不再用。
@Suite struct BarHistory {
    private func bar(_ time: String, close: Double = 10) -> Bar {
        Bar(time: time, open: 10, high: 10.5, low: 9.5, close: close, volume: 100)
    }

    @Test func overlappingWindowExtendsTheHistory() {
        let previous = [bar("2026-12-10 14:55"), bar("2026-12-10 15:00", close: 10.1)]
        let incoming = [bar("2026-12-10 15:00", close: 10.2), bar("2026-12-11 09:35")]
        let merged = StructureService.merging(previous, with: incoming)
        #expect(merged.map(\.time) == ["2026-12-10 14:55", "2026-12-10 15:00", "2026-12-11 09:35"])
        // 重叠的那一根用新取的。
        #expect(merged[1].close == 10.2)
    }

    @Test func historyBeforeAGapIsDropped() {
        let previous = [bar("2026-11-18 14:55"), bar("2026-11-18 15:00")]
        let incoming = [bar("2026-11-20 09:35"), bar("2026-11-20 09:40")]
        let merged = StructureService.merging(previous, with: incoming)
        #expect(merged.map(\.time) == ["2026-11-20 09:35", "2026-11-20 09:40"])
    }

    @Test func firstWindowIsTheHistory() {
        let incoming = [bar("2026-12-11 14:55"), bar("2026-12-11 15:00")]
        #expect(StructureService.merging([], with: incoming).map(\.time) == incoming.map(\.time))
    }
}
