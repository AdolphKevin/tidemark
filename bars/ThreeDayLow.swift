import Foundation

/// 3 日新低：当天的最低价低于前两个交易日的最低价（用户 2026-12-16）。下拉菜单和自选管理窗口在名称后面标出。
/// 只保留最近几根原价日线和当天的除权资料，比较和前复权在 Rust 里做。
public struct ThreeDayLowReference: Sendable {
    /// 开盘前的报价可能还在昨天。行情换日、昨收变化、收盘后收到新报价都要重新读缓存。
    public struct Key: Equatable {
        private let day: String
        private let tradingDay: String?
        private let previousClose: String?
        private let closing: Quote?

        public init(_ quote: Quote, at now: Date = Date()) {
            day = MarketTime.day(now)
            let security = Instrument(quote.symbol) != nil
            tradingDay = security ? quote.tradingDay : nil
            previousClose = security ? quote.previousClose : nil
            closing = security && quote.isClosingQuote ? quote : nil
        }

        /// 收盘报价更新时仍能用同一份前两天的日线。
        public func sharesHistory(with other: Self) -> Bool {
            day == other.day && tradingDay == other.tradingDay && previousClose == other.previousClose
        }
    }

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
