import Foundation

/// 沪深两市全部 A 股的上涨、下跌家数，取自通达信。没有平盘家数：行情源不给。
public struct MarketBreadth: Equatable, Sendable {
    public let up: Int
    public let down: Int

    public init(up: Int, down: Int) {
        self.up = up
        self.down = down
    }
}

/// 两市当前成交额和昨天比。
public struct TurnoverComparison: Equatable, Sendable {
    /// 上一个交易日到同一分钟为止的成交额（元）。
    public let previousSameTime: Double
    /// 上一个交易日全天成交额（元）。
    public let previousTotal: Double
    /// 当前已收盘（行情时间在 15:00 或之后），比的是全天。
    public let wholeDay: Bool

    public init(previousSameTime: Double, previousTotal: Double, wholeDay: Bool) {
        self.previousSameTime = previousSameTime
        self.previousTotal = previousTotal
        self.wholeDay = wholeDay
    }
}

/// 下拉菜单顶上的市场概况。每一项各自取，取不到的那项是 nil。
public struct MarketOverview: Equatable, Sendable {
    public var breadth: MarketBreadth?
    /// 沪深两市当前成交额（元）：上证指数加深证成指的成交额。
    public var turnover: Double?
    public var comparison: TurnoverComparison?

    public init(breadth: MarketBreadth? = nil, turnover: Double? = nil, comparison: TurnoverComparison? = nil) {
        self.breadth = breadth
        self.turnover = turnover
        self.comparison = comparison
    }

    /// 这一轮取到的项盖掉旧的，没取到的项留着上一轮的，和自选报价的合并方式一样。
    public func merging(_ fresh: MarketOverview) -> MarketOverview {
        MarketOverview(breadth: fresh.breadth ?? breadth,
                       turnover: fresh.turnover ?? turnover,
                       comparison: fresh.comparison ?? comparison)
    }
}

/// 两市成交额：只算沪深，北证指数的分时没有成交额，没法和昨天同一时刻比。
public enum MarketTurnover {
    /// 上证指数、深证成指在腾讯的代码，它们的成交额分别是沪市、深市全部成交额。
    public static let symbols = ["sh000001", "sz399001"]

    /// 两只的成交额相加；任何一只缺了就是 nil，不拿半边的数充数。
    public static func current(_ quotes: [String: Quote]) -> (amount: Double, time: Date)? {
        var total = 0.0
        var times: [Date] = []
        for symbol in symbols {
            guard let quote = quotes[symbol], let amount = quote.amount, let time = quote.time else { return nil }
            total += amount
            times.append(time)
        }
        guard let time = times.min() else { return nil }
        return (total, time)
    }

    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }()

    /// 和行情时间所在交易日的上一个交易日比。history 是每个市场的 5 日分时，顺序同 symbols。
    /// 上一个交易日取日期早于行情日期的最近一天，周末、节假日也对；同一时刻取不晚于行情时分的最后一分钟，
    /// 午休按 11:30，收盘后按 15:00。开盘前（早于 9:30）比不了，返回 nil。
    public static func compare(at time: Date, history: [[TurnoverDay]]) -> TurnoverComparison? {
        guard history.count == symbols.count, let (date, hhmm) = dateAndMinute(time) else { return nil }
        var sameTime = 0.0
        var total = 0.0
        for days in history {
            guard let previous = days.filter({ $0.date < date }).max(by: { $0.date < $1.date }),
                  let atTime = previous.amount(atOrBefore: hhmm),
                  let whole = previous.total
            else { return nil }
            sameTime += atTime
            total += whole
        }
        return TurnoverComparison(previousSameTime: sameTime, previousTotal: total, wholeDay: hhmm >= 1500)
    }

    /// 每个市场的分时里都有行情日期之前、带成交额的一天。没有就说明分时缓存缺了上一个交易日，该重取；
    /// 有却比不出来（开盘前），是时间还没到，不用重取。
    public static func hasPreviousDay(before time: Date, in history: [[TurnoverDay]]) -> Bool {
        guard history.count == symbols.count, let (date, _) = dateAndMinute(time) else { return false }
        return history.allSatisfy { days in days.contains { $0.date < date && $0.total != nil } }
    }

    /// 北京时间的 yyyyMMdd 和时分（如 1410）。
    private static func dateAndMinute(_ time: Date) -> (date: String, minute: Int)? {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: time)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              let hour = parts.hour, let minute = parts.minute
        else { return nil }
        return (String(format: "%04d%02d%02d", year, month, day), hour * 100 + minute)
    }
}
