import Foundation

/// 一个可见窗口当前分钟级别的原价数据。只留在内存里，切级别或换结构时丢弃。
public struct LiveMinutes: Sendable {
    let instrument: Instrument
    let period: Period
    private(set) var bars: [Bar] = []
    private var requested: String?

    public init?(symbol: String, level: String) {
        guard let instrument = Instrument(symbol), let period = Period(rawValue: level), period != .daily else {
            return nil
        }
        self.instrument = instrument
        self.period = period
    }

    /// 在发起请求前记下分界，失败或腾讯暂时还没给出新的一根时也不重复取。
    public mutating func fetch(at quote: Quote?) async throws -> Date {
        if requested == nil, let quote {
            requested = try RustStructure.minuteTail([], period: period, quote: quote, requested: nil).boundary
        }
        let http = MarketHTTP()
        defer { http.session.finishTasksAndInvalidate() }
        try Task.checkCancellation()
        let window = try await TencentBars(http: http).minutes(instrument, period: period)
        guard !window.bars.isEmpty else { throw StructureError("没有取到最新 K 线") }
        if let quote {
            bars = try RustStructure.minuteTail(window.bars, period: period, quote: quote,
                                                requested: requested, fetched: true).bars
        } else {
            bars = window.bars
        }
        return window.fetchedAt
    }

    public mutating func apply(_ quote: Quote) async throws -> (render: Bool, refetch: Bool) {
        let tail = try RustStructure.minuteTail(bars, period: period, quote: quote, requested: requested)
        // 首次取数失败且开窗时没有报价，第一份有效报价只用来记住当前分界。
        if tail.refetch || (bars.isEmpty && requested == nil) { requested = tail.boundary }
        bars = tail.bars
        return (tail.changed, tail.refetch)
    }
}
