import Foundation

public enum NameStyle: String, CaseIterable, Sendable {
    case full, short, hidden
}

public enum ColorStyle: String, CaseIterable, Sendable {
    /// 低调：暗灰文字，涨跌只带一点暗红、暗绿（红涨绿跌）。
    case subtle
    /// 低调：暗灰文字，不分涨跌。
    case subtleMono
    case redUp, greenUp, none

    public var isSubtle: Bool { self == .subtle || self == .subtleMono }
}

public enum TickerFormat {
    /// 菜单栏里显示的名称。简称取前两个字，ST 股保留 ST 标记。
    public static func displayName(_ name: String, style: NameStyle) -> String {
        switch style {
        case .full:
            return name
        case .hidden:
            return ""
        case .short:
            if name.hasPrefix("*ST") { return String(name.prefix(4)) }
            if name.hasPrefix("ST") { return String(name.prefix(3)) }
            return String(name.prefix(2))
        }
    }

    public static func percent(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        if rounded == 0 { return "0.00%" }
        return String(format: "%+.2f%%", rounded)
    }

    /// 用户设的目标价：至少两位小数，ETF 这类三位小数的保留第三位。
    public static func price(_ value: Double) -> String {
        var text = String(format: "%.3f", value)
        if text.hasSuffix("0") { text.removeLast() }
        return text
    }

    /// 解析用户输入的目标价；空白、非数字、不大于 0 的都返回 nil。
    public static func parsePrice(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value.isFinite, value > 0 else { return nil }
        return value
    }

    public static func signedChange(_ change: String) -> String {
        guard let value = Double(change), value > 0 else { return change }
        return "+" + change
    }

    /// 菜单栏里一只证券的数字部分：现价和涨跌幅。没有现价（停牌、未开盘、未取到）时显示 --。
    public static func priceAndPercent(_ quote: Quote?) -> String {
        guard let quote, quote.hasPrice else { return "--" }
        return "\(quote.price) \(percent(quote.changePercent))"
    }

    /// 成交额（元）：一万亿及以上写「1.18万亿」，以下写「5661亿」。
    public static func turnover(_ yuan: Double) -> String {
        let yi = yuan / 1e8
        if yi.rounded() >= 10_000 { return String(format: "%.2f万亿", yi / 10_000) }
        return String(format: "%.0f亿", yi)
    }

    /// 当前成交额比昨天多了还是少了，如「放量 320亿」「缩量 1195亿」；差不到一亿算持平。
    public static func turnoverChange(now: Double, previous: Double) -> String {
        switch turnoverTrend(now: now, previous: previous) {
        case .flat: return "持平"
        case .up: return "放量 " + turnover(now - previous)
        case .down: return "缩量 " + turnover(previous - now)
        }
    }

    /// 放量算涨、缩量算跌，下拉菜单按配色给「放量 / 缩量 + 金额」的色块着色；差不到一亿算持平，用灰色块。
    public static func turnoverTrend(now: Double, previous: Double) -> Direction {
        let difference = now - previous
        if abs(difference) < 1e8 { return .flat }
        return difference > 0 ? .up : .down
    }

    /// 某个涨跌方向在给定配色下用红还是绿；nil 表示不着色。
    public static func tint(_ direction: Direction, style: ColorStyle) -> Tint? {
        switch (direction, style) {
        case (.flat, _), (_, .none), (_, .subtleMono): return nil
        case (.up, .redUp), (.up, .subtle), (.down, .greenUp): return .red
        case (.down, .redUp), (.down, .subtle), (.up, .greenUp): return .green
        }
    }

    public enum Tint: Sendable { case red, green }
}

/// A 股交易时段：北京时间工作日 9:25–11:30、13:00–15:00（含两端）。
/// 不认节假日：节假日里只是照常刷新，报价不会变。
public enum MarketClock {
    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }()

    /// 每个时段的起止，以当天零点起的秒数表示。
    private static let sessions: [(start: Int, end: Int)] = [
        (9 * 3600 + 25 * 60, 11 * 3600 + 30 * 60),
        (13 * 3600, 15 * 3600),
    ]

    /// 时段结束后再补取两次，拿到收盘那一刻的价格（行情源可能晚几秒才给出收盘价）。
    public static let closingFetchDelays: [TimeInterval] = [10, 60]

    public static func isTradingTime(_ date: Date = Date()) -> Bool {
        guard isWeekday(date) else { return false }
        let day = calendar.startOfDay(for: date)
        return sessions.contains { at($0.start, on: day) <= date && date <= at($0.end, on: day) }
    }

    /// 下一次刷新的时间：时段内每 interval 秒一次；时段结束后补取收盘价；
    /// 其余时间不刷新，等到下一个时段开始。
    public static func nextRefresh(after now: Date, interval: TimeInterval) -> Date {
        if isWeekday(now) {
            let day = calendar.startOfDay(for: now)
            for session in sessions {
                let start = at(session.start, on: day)
                let end = at(session.end, on: day)
                if start <= now && now <= end {
                    let next = now.addingTimeInterval(interval)
                    return next <= end ? next : end.addingTimeInterval(closingFetchDelays[0])
                }
                if now > end, let closing = closingFetchDelays.map({ end.addingTimeInterval($0) }).first(where: { $0 > now }) {
                    return closing
                }
            }
        }
        return nextSessionStart(after: now)
    }

    /// 收盘后隔这么久补一次自选的分钟线（用户 2026-12-13：收盘后多取 2 分钟）。
    public static let barsUpdateDelay: TimeInterval = 120

    /// 下一次补分钟线的时刻：工作日下午收盘后 barsUpdateDelay。不识别节假日，节假日取回来的还是原来那些 K 线。
    public static func nextBarsUpdate(after now: Date) -> Date {
        let today = calendar.startOfDay(for: now)
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today), isWeekday(day) else { continue }
            let time = at(sessions[sessions.count - 1].end, on: day).addingTimeInterval(barsUpdateDelay)
            if time > now { return time }
        }
        return now.addingTimeInterval(3600)
    }

    public static func nextSessionStart(after now: Date) -> Date {
        let today = calendar.startOfDay(for: now)
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today), isWeekday(day) else { continue }
            for session in sessions where at(session.start, on: day) > now {
                return at(session.start, on: day)
            }
        }
        return now.addingTimeInterval(3600)
    }

    private static func isWeekday(_ date: Date) -> Bool {
        (2...6).contains(calendar.component(.weekday, from: date))
    }

    /// 中国不实行夏令时，当天零点加秒数就是对应的北京时间。
    private static func at(_ seconds: Int, on day: Date) -> Date {
        day.addingTimeInterval(TimeInterval(seconds))
    }
}
