import Testing
@testable import TidemarkCore

// 用户 2026-12-16：分钟线重叠时以新取的为准，接不上时保留历史并记下断档。
@Suite struct BarHistory {
    private func bar(_ time: String, close: Double = 10) -> Bar {
        Bar(time: time, open: 10, high: 10.5, low: 9.5, close: close, volume: 100)
    }

    @Test func overlappingWindowExtendsTheHistory() throws {
        let previous = [bar("2026-12-10 14:55"), bar("2026-12-10 15:00", close: 10.1)]
        let incoming = [bar("2026-12-10 15:00", close: 10.2), bar("2026-12-11 09:35")]
        let merged = try StructureService.merging(previous: BarWindow(bars: previous), incoming: incoming, name: nil)
        #expect(merged.bars.map(\.time) == ["2026-12-10 14:55", "2026-12-10 15:00", "2026-12-11 09:35"])
        // 重叠的那一根用新取的。
        #expect(merged.bars[1].close == 10.2)
    }

    @Test func historyBeforeAGapIsKept() throws {
        let previous = [bar("2026-11-18 14:55"), bar("2026-11-18 15:00")]
        let incoming = [bar("2026-11-20 09:35"), bar("2026-11-20 09:40")]
        let merged = try StructureService.merging(previous: BarWindow(bars: previous), incoming: incoming, name: nil)
        #expect(merged.bars.map(\.time) == ["2026-11-18 14:55", "2026-11-18 15:00", "2026-11-20 09:35", "2026-11-20 09:40"])
        #expect(merged.gaps == [BarGap(before: "2026-11-18 15:00", after: "2026-11-20 09:35")])
    }

    @Test func firstWindowIsTheHistory() throws {
        let incoming = [bar("2026-12-11 14:55"), bar("2026-12-11 15:00")]
        let merged = try StructureService.merging(previous: BarWindow(bars: []), incoming: incoming, name: nil)
        #expect(merged.bars.map(\.time) == incoming.map(\.time))
    }
}
