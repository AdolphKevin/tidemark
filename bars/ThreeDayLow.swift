import Foundation

/// 3 日新低：当天的最低价低于前两个交易日的最低价（用户 2026-12-16）。下拉菜单和自选管理窗口在名称后面标出。
/// 前两天的日线和除权资料每只票每天取一次（见 StructureService.threeDayLowReference），比较和前复权在 Rust 里做。
public struct ThreeDayLowReference: Sendable {
    /// 取数那天（北京时间 yyyy-MM-dd）。过了这一天，前两天就不是这几根了，要重取。
    public let day: String
    let bars: [Bar]
    let rights: Rights?
    let precision: Int

    public func isCurrent(at now: Date = Date()) -> Bool { day == MarketTime.day(now) }

    /// 用这一轮报价判断。报价没有最低价（停牌、开盘前）或认不出行情日期时是 nil，不标。
    public func isNewLow(_ quote: Quote) throws -> Bool? {
        guard let low = quote.low, let time = quote.time else { return nil }
        return try RustStructure.threeDayLow(.init(day: MarketTime.day(time), low: low, precision: precision,
                                                   bars: bars, rights: rights))
    }
}
