import Foundation

/// 异动提醒的规则：minutes 分钟内涨跌幅超过 percent（百分数，如 2 表示 2%）。
public struct RapidMoveRule: Equatable, Sendable {
    public let minutes: Int
    public let percent: Double

    public init(minutes: Int, percent: Double) {
        self.minutes = minutes
        self.percent = percent
    }

    public static let defaultRule = RapidMoveRule(minutes: 5, percent: 2)
    public static let minutesRange = 1...30
    public static let percentRange = 0.1...20.0

    /// 用户填的值收进允许范围：分钟 1–30，幅度 0.1%–20%，幅度保留两位小数。
    public static func clamped(minutes: Int, percent: Double) -> RapidMoveRule {
        let m = min(max(minutes, minutesRange.lowerBound), minutesRange.upperBound)
        let p = percent.isFinite ? min(max(percent, percentRange.lowerBound), percentRange.upperBound) : defaultRule.percent
        return RapidMoveRule(minutes: m, percent: (p * 100).rounded() / 100)
    }

    /// 输入框里填的分钟数：正整数，全角数字也认。填得不对返回 nil，设置不变。
    public static func parseMinutes(_ text: String) -> Int? {
        guard let value = Int(halfWidth(text)), value > 0 else { return nil }
        return value
    }

    /// 输入框里填的幅度：大于 0 的数，可以带 %，全角也认。填得不对返回 nil，设置不变。
    public static func parsePercent(_ text: String) -> Double? {
        var cleaned = halfWidth(text)
        if cleaned.hasSuffix("%") { cleaned.removeLast() }
        guard let value = Double(cleaned.trimmingCharacters(in: .whitespaces)), value.isFinite, value > 0 else { return nil }
        return value
    }

    /// 幅度在输入框里的写法：2、1.5、0.25。
    public var percentText: String { String(format: "%g", percent) }

    private static func halfWidth(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? trimmed
    }

    /// 如「5 分钟内涨跌超过 2%」「3 分钟内涨跌超过 1.5%」。
    public var summary: String {
        "\(minutes) 分钟内涨跌超过 \(percentText)%"
    }
}

public struct AlertEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case reachedRise(target: Double)
        case reachedFall(target: Double)
        /// change 是窗口内的涨跌幅（百分数）。
        case rapidRise(change: Double, minutes: Int)
        case rapidFall(change: Double, minutes: Int)
    }

    public let symbol: String
    public let name: String
    public let kind: Kind
    public let quote: Quote

    public var title: String {
        switch kind {
        case .reachedRise(let target): return "\(name) 涨到 \(TickerFormat.price(target))"
        case .reachedFall(let target): return "\(name) 跌到 \(TickerFormat.price(target))"
        case .rapidRise: return "\(name) 快速上涨"
        case .rapidFall: return "\(name) 快速下跌"
        }
    }

    public var body: String {
        let today = "现价 \(quote.price)，今日 \(TickerFormat.percent(quote.changePercent))"
        switch kind {
        case .reachedRise, .reachedFall:
            return today + "。这条到价提醒已自动关闭。"
        case .rapidRise(let change, let minutes), .rapidFall(let change, let minutes):
            return "\(minutes) 分钟内 \(TickerFormat.percent(change))，" + today
        }
    }
}

public enum PriceAlertCheck {
    /// 检查用户要设的到价提醒：涨到的价要高于现价，跌到的价要低于现价，两个都设时涨到要高于跌到。
    /// 没问题返回 nil，否则返回给用户看的说明。不知道现价时只做后一项检查。
    public static func problem(rise: Double?, fall: Double?, current: Double?) -> String? {
        if let rise, let fall, rise <= fall {
            return "「涨到」的价格要高于「跌到」的价格"
        }
        if let current, current > 0 {
            if let rise, rise <= current {
                return "「涨到」的价格要高于现价 \(TickerFormat.price(current))"
            }
            if let fall, fall >= current {
                return "「跌到」的价格要低于现价 \(TickerFormat.price(current))"
            }
        }
        return nil
    }
}

/// 根据每一轮新报价判断要不要提醒。
///
/// 到价提醒：现价达到目标价就提醒，并把这条提醒从自选里清除（只提醒一次）。
/// 异动提醒：按行情时间记下每只票最近几分钟的价格，现价比窗口内最低价涨了、或比最高价跌了
/// 超过阈值就提醒；同一只票同一方向 10 分钟内只提醒一次。
/// 开盘第一笔、午休后第一笔、睡眠唤醒后第一笔前面没有窗口内的价格，不会因为跳空误报。
public struct AlertMonitor: Sendable {
    public static let rapidCooldown: TimeInterval = 600

    private struct Sample: Sendable {
        let time: Date
        let price: Double
    }

    private var samples: [String: [Sample]] = [:]
    private var lastRapid: [String: Date] = [:]

    public init() {}

    /// 处理一轮新报价。返回要发的提醒，以及清除了已触发到价提醒的自选列表。
    public mutating func process(_ quotes: [String: Quote], watchlist: [Security],
                                 rapid: RapidMoveRule?, now: Date = Date()) -> (events: [AlertEvent], watchlist: [Security]) {
        var events: [AlertEvent] = []
        var list = watchlist
        for index in list.indices {
            let security = list[index]
            guard let quote = quotes[security.symbol], quote.hasPrice, let price = Double(quote.price) else { continue }

            if let target = security.alertRise, price >= target {
                events.append(AlertEvent(symbol: security.symbol, name: quote.name, kind: .reachedRise(target: target), quote: quote))
                list[index].alertRise = nil
            }
            if let target = security.alertFall, price <= target {
                events.append(AlertEvent(symbol: security.symbol, name: quote.name, kind: .reachedFall(target: target), quote: quote))
                list[index].alertFall = nil
            }
            if let rapid, let event = rapidMove(quote, price: price, rule: rapid, fallbackTime: now) {
                events.append(event)
            }
        }
        let kept = Set(list.map(\.symbol))
        samples = samples.filter { kept.contains($0.key) }
        return (events, list)
    }

    private mutating func rapidMove(_ quote: Quote, price: Double, rule: RapidMoveRule, fallbackTime: Date) -> AlertEvent? {
        let time = quote.time ?? fallbackTime
        var history = samples[quote.symbol] ?? []
        if let last = history.last, time <= last.time { return nil }  // 行情时间没变，不是新数据
        history.append(Sample(time: time, price: price))
        let windowStart = time.addingTimeInterval(-TimeInterval(rule.minutes * 60))
        history.removeAll { $0.time < windowStart }
        samples[quote.symbol] = history

        // 一遍找出窗口内的最低价和最高价；价格相同的取最近的那一笔。
        guard history.count >= 2, var low = history.first else { return nil }
        var high = low
        for sample in history.dropFirst() {
            if sample.price <= low.price { low = sample }
            if sample.price >= high.price { high = sample }
        }
        guard low.price > 0 else { return nil }

        // 从窗口内最低价算涨幅、从最高价算跌幅；两边都超过（窗口内先涨后跌或先跌后涨）时，
        // 按离现在更近的那个极值判断最新一段走势。
        let epsilon = 1e-9
        let rise = (price - low.price) / low.price * 100
        let fall = (price - high.price) / high.price * 100
        let rising = rise >= rule.percent - epsilon
        let falling = fall <= -rule.percent + epsilon
        let upward: Bool
        switch (rising, falling) {
        case (false, false): return nil
        case (true, false): upward = true
        case (false, true): upward = false
        case (true, true): upward = low.time > high.time
        }

        let key = quote.symbol + (upward ? "+" : "-")
        if let last = lastRapid[key], time.timeIntervalSince(last) < Self.rapidCooldown { return nil }
        lastRapid[key] = time
        let kind: AlertEvent.Kind = upward
            ? .rapidRise(change: rise, minutes: rule.minutes)
            : .rapidFall(change: fall, minutes: rule.minutes)
        return AlertEvent(symbol: quote.symbol, name: quote.name, kind: kind, quote: quote)
    }
}
