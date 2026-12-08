import Foundation

struct SinaRights {
    let http: MarketHTTP
    let cache: StructureCache

    struct Snapshot: Codable {
        let day: String
        var rights: Rights?
        var error: String?
    }

    func snapshot(_ instrument: Instrument, day: String) async throws -> Snapshot {
        let key = "\(instrument.symbol)-rights.json"
        if let cached: Snapshot = cache.read(key), cached.day == day { return cached }

        var snapshot = Snapshot(day: day, error: "今天的新浪除权资料获取未完成")
        try cache.write(snapshot, as: key)
        do {
            let factors = try await fetchFactors(instrument)
            let dividends = try await fetchDividends(instrument)
            let hasEvents = factors.count > 1 || !dividends.isEmpty
            snapshot.rights = instrument.kind == .fund && !hasEvents ? nil : Rights(factors: factors, dividends: dividends)
            snapshot.error = nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            snapshot.error = error.localizedDescription
        }
        try cache.write(snapshot, as: key)
        return snapshot
    }

    private func fetchFactors(_ instrument: Instrument) async throws -> [Rights.Factor] {
        let url = URL(string: "https://finance.sina.com.cn/realstock/company/\(instrument.symbol)/qfq.js")!
        let (data, response) = try await document(url, source: "新浪复权因子")
        if response.statusCode != 200 {
            if instrument.kind == .fund { return [] }
            throw StructureError("新浪没有提供 \(instrument.symbol) 的除权资料（HTTP \(response.statusCode)）")
        }

        guard let script = String(data: data, encoding: .utf8) else {
            throw StructureError("新浪复权因子文本格式无效")
        }
        let text = script.components(separatedBy: "/*")[0]
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start <= end,
              text[..<start].replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
                  == "var\(instrument.symbol)qfq=",
              let body = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any],
              let rows = body["data"] as? [[String: Any]] else {
            throw StructureError("新浪复权因子格式或代码不符")
        }
        if rows.isEmpty, instrument.kind != .fund { throw StructureError("新浪没有提供复权因子") }
        return try rows.map { row in
            guard let day = row["d"] as? String, Self.isDay(day),
                  let text = row["f"] as? String, let factor = Double(text), factor.isFinite, factor > 0 else {
                throw StructureError("新浪复权因子含无效记录")
            }
            var fund: Rights.Factor.FundBasis?
            if row["s"] != nil || row["u"] != nil {
                guard let scale = (row["s"] as? String).flatMap(Double.init), scale.isFinite, scale > 0,
                      let offset = (row["u"] as? String).flatMap(Double.init), offset.isFinite else {
                    throw StructureError("新浪基金份额折算或分红资料无效")
                }
                fund = .init(scale: scale, offset: offset)
            }
            return Rights.Factor(day: day, factor: factor, fund: fund)
        }
    }

    private func fetchDividends(_ instrument: Instrument) async throws -> [Rights.Dividend] {
        let url = URL(string: "https://vip.stock.finance.sina.com.cn/corp/go.php/vISSUE_ShareBonus/stockid/\(instrument.code).phtml")!
        let (data, response) = try await document(url, source: "新浪分红送配")
        if response.statusCode != 200 {
            if instrument.kind == .fund { return [] }
            throw StructureError("新浪没有提供 \(instrument.symbol) 的除权资料（HTTP \(response.statusCode)）")
        }

        guard let text = TencentQuotes.decode(data),
              let start = text.range(of: #"id=["']sharebonus_1["']"#, options: .regularExpression),
              let end = text.range(of: "</table>", range: start.upperBound..<text.endIndex),
              let body = text.range(of: "<tbody>", range: start.upperBound..<end.lowerBound),
              ["公告日期", "送股", "转增", "派息", "进度", "除权除息日"].allSatisfy({
                  text[start.upperBound..<body.lowerBound].contains($0)
              }) else {
            throw StructureError("新浪分红送配页没有可识别的分红表")
        }
        let rows = Self.matches(#"<tr[^>]*>(.*?)</tr>"#, in: String(text[body.upperBound..<end.lowerBound]))
        let title = Self.matches(#"<title>(.*?)</title>"#, in: text).first ?? ""
        if instrument.kind == .fund, title.hasPrefix("()"), rows.count == 1,
           rows[0].contains("暂时没有数据") { return [] }
        guard title.contains("(\(instrument.code))") else {
            throw StructureError("新浪分红送配页代码不符")
        }

        var dividends: [Rights.Dividend] = []
        var seen: Set<String> = []
        for row in rows {
            let cells = Self.matches(#"<td[^>]*>(.*?)</td>"#, in: row).map {
                $0.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "&nbsp;", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard cells.count >= 6, cells[4] == "实施", Self.isDay(cells[5]) else { continue }
            let amounts = cells[1...3].compactMap { $0.isEmpty || $0 == "--" ? 0 : Double($0) }
            guard amounts.count == 3, amounts.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
                throw StructureError("新浪分红表含无效派息或送转数值")
            }
            if amounts.contains(where: { $0 > 0 }), seen.insert(cells[5]).inserted {
                dividends.append(.init(day: cells[5], cash: amounts[2] / 10, shares: (amounts[0] + amounts[1]) / 10))
            }
        }
        return dividends
    }

    private func document(_ url: URL, source: String) async throws -> (Data, HTTPURLResponse) {
        let key = "sina-last-request.json"
        let previous: Date? = cache.read(key)
        let process = Self.lastRequest
        let last = max(previous ?? .distantPast, process)
        let delay = last.addingTimeInterval(1).timeIntervalSinceNow
        if delay > 0, delay <= 1 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        let now = Date()
        Self.lastRequest = now
        try cache.write(now, as: key)

        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://finance.sina.com.cn/", forHTTPHeaderField: "Referer")
        return try await http.fetch(request, source: source, status: [200, 404, 410])
    }

    // All source calls pass through the shared refresh queue.
    private static var lastRequest = Date.distantPast

    private static func isDay(_ value: String) -> Bool {
        value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }
}
