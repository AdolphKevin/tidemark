import Foundation

/// 腾讯财经行情接口 qt.gtimg.cn 的解析。
///
/// 一条记录形如 `v_sh600519="1~贵州茅台~600519~1532.88~1513.00~...";`，字段以 `~` 分隔：
/// 1 名称，3 现价，4 昨收，30 行情时间（北京时间 yyyyMMddHHmmss），31 涨跌额，32 涨跌幅。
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
            quotes[symbol] = Quote(
                symbol: symbol,
                name: name,
                price: fields[3],
                previousClose: fields[4],
                change: fields[31],
                changePercent: percent,
                time: timeFormatter.date(from: fields[30])
            )
        }
        return quotes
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
        case "GP-A-KCB": return "科创板"
        case "GP-A-CYB": return "创业板"
        case let t where t.hasPrefix("GP"): return "股票"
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
