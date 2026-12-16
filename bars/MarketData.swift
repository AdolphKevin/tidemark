import Foundation

enum Period: String, CaseIterable, Encodable {
    case daily = "1d"
    case thirtyMinutes = "30m"
    case fifteenMinutes = "15m"
    case fiveMinutes = "5m"

    var minutes: Int {
        switch self {
        case .daily: return 0
        case .thirtyMinutes: return 30
        case .fifteenMinutes: return 15
        case .fiveMinutes: return 5
        }
    }
}

struct Instrument {
    enum Kind { case stock, fund, index }

    let symbol: String
    let exchange: String
    let code: String
    let kind: Kind

    init?(_ input: String) {
        let symbol = input.lowercased()
        let exchange = String(symbol.prefix(2))
        let code = String(symbol.dropFirst(2))
        guard ["sh", "sz", "bj"].contains(exchange), code.utf8.count == 6,
              code.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }

        self.symbol = symbol
        self.exchange = exchange
        self.code = code
        switch exchange {
        case "sh" where code.hasPrefix("000") || code == "999999",
             "sz" where code.hasPrefix("399"),
             "bj" where code.hasPrefix("899"):
            kind = .index
        case "sh" where ["50", "51", "52", "56", "58"].contains(String(code.prefix(2))),
             "sz" where ["15", "16", "18"].contains(String(code.prefix(2))):
            kind = .fund
        default:
            kind = .stock
        }
    }

    var precision: Int { kind == .fund ? 3 : 2 }
}

struct Bar: Codable {
    let time: String
    let open: Double
    let high: Double
    let low: Double
    let close: Double
    let volume: Double

    init(time: String, open: Double, high: Double, low: Double, close: Double, volume: Double) {
        self.time = time
        self.open = open
        self.high = high
        self.low = low
        self.close = close
        self.volume = volume
    }

    init(from decoder: Decoder) throws {
        var row = try decoder.unkeyedContainer()
        time = try row.decode(String.self)
        open = try row.decode(Double.self)
        high = try row.decode(Double.self)
        low = try row.decode(Double.self)
        close = try row.decode(Double.self)
        volume = try row.decode(Double.self)
    }

    func encode(to encoder: Encoder) throws {
        var row = encoder.unkeyedContainer()
        try row.encode(time)
        try row.encode(open)
        try row.encode(high)
        try row.encode(low)
        try row.encode(close)
        try row.encode(volume)
    }
}

struct Rights: Codable {
    struct Factor: Codable {
        struct FundBasis: Codable { let scale: Double; let offset: Double }
        let day: String
        let factor: Double
        let fund: FundBasis?
    }
    struct Dividend: Codable { let day: String; let cash: Double; let shares: Double }
    let factors: [Factor]
    let dividends: [Dividend]
}

struct StructureError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum MarketTime {
    static let shanghai = TimeZone(identifier: "Asia/Shanghai")!

    static func isoMinute(_ date: Date, in zone: TimeZone = shanghai) -> String {
        format(date, as: "yyyy-MM-dd HH:mm", in: zone)
    }

    // 每一轮报价都要核对每只票的行情日期，复用固定的北京时间格式。
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = shanghai
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func day(_ date: Date) -> String { dayFormatter.string(from: date) }

    static func isAfterClose(_ date: Date) -> Bool { calendar.component(.hour, from: date) >= 15 }

    static func format(_ date: Date, as pattern: String, in zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    static func dayAfter(_ text: String) throws -> String {
        guard let date = dayFormatter.date(from: text),
              let next = calendar.date(byAdding: .day, value: 1, to: date) else {
            throw StructureError("缓存中的日线日期无效")
        }
        return day(next)
    }

    static func latestClose(_ period: Period, at now: Date) -> String {
        let components = calendar.dateComponents([.weekday, .hour, .minute], from: now)
        let minute = components.hour! * 60 + components.minute!
        let morning = 9 * 60 + 30
        let noon = 11 * 60 + 30
        let afternoon = 13 * 60
        let end = 15 * 60
        let weekday = components.weekday!
        if (2...6).contains(weekday) {
            if period == .daily, minute >= end { return day(now) }
            if period != .daily, minute >= morning + period.minutes {
                let base = minute >= afternoon ? afternoon : morning
                let last = minute >= afternoon ? end : noon
                let close = base + (min(minute, last) - base) / period.minutes * period.minutes
                if close > base {
                    return day(now) + String(format: " %02d:%02d", close / 60, close % 60)
                }
                return day(now) + " 11:30"
            }
        }
        let daysBack = weekday == 2 ? 3 : weekday == 1 ? 2 : 1
        let previous = calendar.date(byAdding: .day, value: -daysBack, to: now)!
        return day(previous) + (period == .daily ? "" : " 15:00")
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shanghai
        return calendar
    }
}
