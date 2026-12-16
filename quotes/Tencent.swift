import Foundation

/// 腾讯财经行情接口 qt.gtimg.cn 的解析。
///
/// 一条记录形如 `v_sh600519="1~贵州茅台~600519~1532.88~1513.00~...";`，字段以 `~` 分隔：
/// 1 名称，3 现价，4 昨收，5 今开，6 成交量（手），30 行情时间（北京时间 yyyyMMddHHmmss），
/// 31 涨跌额，32 涨跌幅，33 最高，34 最低，37 成交额（万元）。
public enum TencentQuotes {
    /// 每个请求最多带多少只。一次带太多接口会直接断开（实测 600 只正常、800 只失败），留足余量。
    public static let batchSize = 100

    /// 按 batchSize 拆成几个请求地址，顺序和传入的一致。
    public static func urls(for symbols: [String]) -> [URL] {
        stride(from: 0, to: symbols.count, by: batchSize).compactMap { start in
            let batch = symbols[start..<min(start + batchSize, symbols.count)]
            return URL(string: "https://qt.gtimg.cn/q=" + batch.joined(separator: ","))
        }
    }

    /// 接口返回 GB18030 编码的文本。
    public static func decode(_ data: Data) -> String? {
        let cf = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        return String(data: data, encoding: encoding)
    }

    private static let record = try! NSRegularExpression(pattern: #"v_((?:sh|sz|bj)\d{6})="([^"]*)""#)

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyyMMddHHmmss"
        return f
    }()

    public static func parse(_ text: String) -> [String: Quote] {
        var quotes: [String: Quote] = [:]
        let ns = text as NSString
        for match in record.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let symbol = ns.substring(with: match.range(at: 1))
            let fields = ns.substring(with: match.range(at: 2)).components(separatedBy: "~")
            guard fields.count > 32 else { continue }
            let name = fields[1].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty,
                  Double(fields[3]) != nil,
                  let percent = Double(fields[32]), percent.isFinite
            else { continue }
            func number(_ index: Int) -> Double? {
                guard fields.indices.contains(index), let value = Double(fields[index]), value.isFinite else { return nil }
                return value
            }
            quotes[symbol] = Quote(
                symbol: symbol,
                name: name,
                price: fields[3],
                previousClose: fields[4],
                change: fields[31],
                changePercent: percent,
                time: timeFormatter.date(from: fields[30]),
                amount: number(37).map { $0 * 10_000 },
                low: number(34),
                open: number(5),
                high: number(33),
                volume: number(6)
            )
        }
        return quotes
    }
}

/// 一个交易日里每分钟的累计成交额，用来和今天同一时刻比。
public struct TurnoverDay: Equatable, Sendable {
    /// 北京时间 yyyyMMdd。
    public let date: String
    /// 按时间先后：分钟（时分，如 1410 表示 14:10）和到这一分钟为止的累计成交额（元）。
    public let minutes: [(minute: Int, amount: Double)]

    public init(date: String, minutes: [(minute: Int, amount: Double)]) {
        self.date = date
        self.minutes = minutes
    }

    public static func == (lhs: TurnoverDay, rhs: TurnoverDay) -> Bool {
        lhs.date == rhs.date && lhs.minutes.elementsEqual(rhs.minutes) { $0.minute == $1.minute && $0.amount == $1.amount }
    }

    /// 到这一分钟（含）为止的累计成交额；比第一分钟还早时为 nil。午休、收盘后按最后一分钟算。
    public func amount(atOrBefore minute: Int) -> Double? {
        minutes.last { $0.minute <= minute }?.amount
    }

    /// 全天成交额，也就是最后一分钟的累计值。
    public var total: Double? { minutes.last?.amount }
}

/// 腾讯 5 日分时接口 web.ifzq.gtimg.cn/appstock/app/day/query 的解析。
///
/// 返回 `{"data":{"sh000001":{"data":[{"date":"20261209","data":["0930 3630.07 4134536 5650289833.00", …]}, …]}}}`，
/// 最新的一天在前；每分钟一条，空格分隔：时分、价格、累计成交量、累计成交额（元）。
/// 北证指数的分时没有成交额，解析出来那天是空的。
public enum TencentMinutes {
    public static func fiveDayURL(for symbol: String) -> URL? {
        URL(string: "https://web.ifzq.gtimg.cn/appstock/app/day/query?code=" + symbol)
    }

    public static func parseFiveDay(_ data: Data, symbol: String) -> [TurnoverDay] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let all = root["data"] as? [String: Any],
              let entry = all[symbol] as? [String: Any],
              let days = entry["data"] as? [[String: Any]]
        else { return [] }
        return days.compactMap { day in
            guard let date = day["date"] as? String, let rows = day["data"] as? [String] else { return nil }
            let minutes: [(minute: Int, amount: Double)] = rows.compactMap { row in
                let parts = row.split(separator: " ")
                guard parts.count >= 4, let minute = Int(parts[0]), let amount = Double(parts[3]), amount.isFinite
                else { return nil }
                return (minute, amount)
            }
            return TurnoverDay(date: date, minutes: minutes)
        }
    }
}

/// 腾讯证券搜索接口 smartbox.gtimg.cn 的解析。
///
/// 返回形如 `v_hint="sz~300750~宁德时代~ndsd~GP-A^hk~03750~..."`，
/// 多条结果以 `^` 分隔，每条为 市场~代码~名称~拼音~类型；没有结果时为 `v_hint="N"`。
public enum TencentSearch {
    public static func url(for query: String) -> URL? {
        var components = URLComponents(string: "https://smartbox.gtimg.cn/s3/")
        components?.queryItems = [
            URLQueryItem(name: "v", value: "2"),
            URLQueryItem(name: "t", value: "all"),
            URLQueryItem(name: "q", value: query),
        ]
        return components?.url
    }

    private static let markets: Set<String> = ["sh", "sz", "bj"]

    public static func parse(_ text: String) -> [SearchResult] {
        guard let start = text.range(of: "v_hint=\""),
              let end = text.range(of: "\"", options: .backwards),
              start.upperBound <= end.lowerBound
        else { return [] }
        let raw = String(text[start.upperBound..<end.lowerBound])
        guard !raw.isEmpty, raw != "N" else { return [] }

        var results: [SearchResult] = []
        var seen: Set<String> = []
        for entry in unescape(raw).components(separatedBy: "^") {
            let parts = entry.components(separatedBy: "~")
            guard parts.count >= 5,
                  markets.contains(parts[0]),
                  parts[1].count == 6, parts[1].allSatisfy(\.isNumber)
            else { continue }
            let symbol = parts[0] + parts[1]
            guard seen.insert(symbol).inserted else { continue }
            results.append(SearchResult(symbol: symbol, name: parts[2], kind: kindLabel(parts[4])))
        }
        return results
    }

    static func kindLabel(_ type: String) -> String {
        switch type {
        case let t where t.hasPrefix("GP"): return "股票"  // 创业板、科创板由代码判断，画成标记
        case "ZS": return "指数"
        case "ETF": return "ETF"
        case "LOF": return "LOF"
        case let t where t.hasPrefix("ZQ"): return "债券"
        case let t where t.hasPrefix("KJ") || t.hasPrefix("JJ"): return "基金"
        default: return type
        }
    }

    /// 把 `\uXXXX` 转义还原成文字。
    static func unescape(_ raw: String) -> String {
        guard raw.contains("\\"),
              let data = "\"\(raw)\"".data(using: .utf8),
              let text = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? String
        else { return raw }
        return text
    }
}
