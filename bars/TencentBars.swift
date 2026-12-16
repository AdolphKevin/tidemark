import Foundation

struct TencentBars {
    let http: MarketHTTP

    struct Window {
        let bars: [Bar]
        let name: String?
        let fetchedAt: Date
    }

    func dailyGap(_ instrument: Instrument, from: String, through: String) async throws -> Window {
        let url = URL(string: "https://web.ifzq.gtimg.cn/appstock/app/fqkline/get?param=\(instrument.symbol),day,\(from),\(through),800,")!
        return try await window(url, instrument: instrument, period: .daily, key: "day", days: from...through)
    }

    func minutes(_ instrument: Instrument, period: Period) async throws -> Window {
        let key = "m\(period.minutes)"
        let url = URL(string: "https://ifzq.gtimg.cn/appstock/app/kline/mkline?param=\(instrument.symbol),\(key),,800")!
        return try await window(url, instrument: instrument, period: period, key: key)
    }

    private func window(_ url: URL, instrument: Instrument, period: Period, key: String,
                        days: ClosedRange<String>? = nil) async throws -> Window {
        let (data, _) = try await http.fetch(URLRequest(url: url), source: "腾讯 K 线")
        let fetchedAt = Date()
        guard let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              response["code"] as? Int == 0,
              let securities = response["data"] as? [String: Any],
              let snapshot = securities[instrument.symbol] as? [String: Any],
              let rows = snapshot[key] as? [[Any]] else {
            throw StructureError("腾讯没有返回 \(instrument.symbol) 的\(period == .daily ? "不复权日线" : "分钟线")")
        }

        let quotes = snapshot["qt"] as? [String: [String]]
        let quote = quotes?[instrument.symbol]
        let name = quote.flatMap { $0.count > 2 && $0[2] == instrument.code ? $0[1] : nil }
        let bars = try rows.compactMap { row -> Bar? in
            guard row.count >= 6, let timestamp = row[0] as? String,
                  let open = number(row[1]), let close = number(row[2]),
                  let high = number(row[3]), let low = number(row[4]), let volume = number(row[5]) else {
                throw StructureError("腾讯 K 线字段格式无效")
            }
            if let days, !days.contains(timestamp) { return nil }
            return Bar(time: period == .daily ? timestamp : try minuteTime(timestamp),
                       open: open, high: high, low: low, close: close, volume: volume)
        }
        return Window(bars: bars, name: name, fetchedAt: fetchedAt)
    }

    private func number(_ value: Any) -> Double? {
        let numeric = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
        return numeric.flatMap { $0.isFinite ? $0 : nil }
    }

    private func minuteTime(_ value: String) throws -> String {
        let chars = Array(value.utf8)
        guard chars.count == 12, chars.allSatisfy({ (48...57).contains($0) }) else {
            throw StructureError("腾讯分钟线时间格式无效")
        }
        func text(_ range: Range<Int>) -> String { String(decoding: chars[range], as: UTF8.self) }
        return "\(text(0..<4))-\(text(4..<6))-\(text(6..<8)) \(text(8..<10)):\(text(10..<12))"
    }
}
