import Darwin
import Foundation
import TidemarkCore

struct WatchItem: Codable {
    let symbol: String
    let name: String
}

struct CommandError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@main
struct TidemarkCLI {
    static func main() async {
        do {
            exit(try await run(Array(CommandLine.arguments.dropFirst())))
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    private static func run(_ arguments: [String]) async throws -> Int32 {
        if arguments == ["watchlist"] {
            emit(try JSONEncoder().encode(watchlist()))
            return 0
        }
        if arguments.first == "alert" {
            return try await alert(Array(arguments.dropFirst()))
        }
        guard arguments.first == "structure" else { throw usage() }

        var symbols: [String] = []
        var all = false
        var full = false
        var cached = false
        for argument in arguments.dropFirst() {
            switch argument {
            case "--watchlist": all = true
            case "--full": full = true
            case "--cached": cached = true
            case let invalid where invalid.hasPrefix("-"): throw usage()
            default: symbols.append(argument.lowercased())
            }
        }
        guard all ? symbols.isEmpty : !symbols.isEmpty else { throw usage() }

        let list = all ? try watchlist() : (try? watchlist()) ?? []
        let names = Dictionary(list.map { ($0.symbol.lowercased(), $0.name) }, uniquingKeysWith: { first, _ in first })
        // 批量处理自选时跳过没有 K 线来源的代码，点名查询时报告原因。
        let instruments = all
            ? list.filter { StructureService.supportsStructure(symbol: $0.symbol) }
            : symbols.map { WatchItem(symbol: $0, name: names[$0] ?? "") }
        guard !instruments.isEmpty else { throw CommandError(all ? "自选里没有支持结构的票" : "自选列表为空") }
        let directory = ProcessInfo.processInfo.environment["TIDEMARK_DATA_DIRECTORY"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true)
        }
        let service = StructureService(directory: directory)
        var output: [Data] = []
        var successes = 0
        var partial = false

        for item in instruments {
            do {
                guard StructureService.supportsStructure(symbol: item.symbol) else {
                    throw CommandError("代码 \(item.symbol) 没有 K 线来源")
                }
                let view: Data
                if cached {
                    guard let data = service.lastView(symbol: item.symbol) else {
                        throw CommandError("没有已保存的结构数据")
                    }
                    view = data
                } else {
                    view = try await service.compute(symbol: item.symbol, name: item.name)
                }
                guard let document = try JSONSerialization.jsonObject(with: view) as? [String: Any],
                      let levels = document["levels"] as? [String: [String: Any]],
                      !levels.isEmpty else { throw CommandError("结构数据格式无效") }
                let failures = levels.values.filter { $0["error"] != nil }.count
                if failures < levels.count { successes += 1 }
                partial = partial || failures > 0
                output.append(full ? view : try JSONSerialization.data(withJSONObject: summary(document, levels: levels),
                                                                       options: [.sortedKeys]))
            } catch {
                output.append(try JSONSerialization.data(withJSONObject: [
                    "symbol": item.symbol, "name": item.name.isEmpty ? item.symbol : item.name,
                    "error": error.localizedDescription,
                ], options: [.sortedKeys]))
            }
        }

        var envelope = Data("[".utf8)
        for (index, view) in output.enumerated() {
            if index > 0 { envelope.append(44) }
            envelope.append(view)
        }
        envelope.append(93)
        emit(envelope)
        if successes == 0 { return 1 }
        return successes == instruments.count && !partial ? 0 : 2
    }

    /// 潮痕存自选的偏好设置域。试命令时用 TIDEMARK_DEFAULTS_DOMAIN 换一个域，不碰真实的自选和提醒。
    private static var defaultsDomain: String {
        let value = ProcessInfo.processInfo.environment["TIDEMARK_DEFAULTS_DOMAIN"] ?? ""
        return value.isEmpty ? WatchlistSync.domain : value
    }

    private static func watchlist() throws -> [WatchItem] {
        try decodeWatchlist([WatchItem].self)
    }

    private static func decodeWatchlist<T: Decodable>(_ type: [T].Type) throws -> [T] {
        guard let data = UserDefaults.standard.persistentDomain(forName: defaultsDomain)?[WatchlistSync.key] as? Data
        else { return [] }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw CommandError("无法读取 Tidemark 自选列表")
        }
    }

    /// 只写自选这一项，然后通知正在运行的潮痕重新读一遍。
    private static func saveWatchlist(_ list: [Security]) throws {
        let domain = defaultsDomain as CFString
        CFPreferencesSetAppValue(WatchlistSync.key as CFString, try JSONEncoder().encode(list) as CFData, domain)
        guard CFPreferencesAppSynchronize(domain) else { throw CommandError("写入 Tidemark 自选列表失败") }
        DistributedNotificationCenter.default().postNotificationName(
            WatchlistSync.changedNotification(domain: defaultsDomain), object: nil, userInfo: nil, deliverImmediately: true)
    }

    // MARK: 到价提醒

    /// 不带代码时列出设了到价提醒的自选；带代码时整条替换这只票的到价提醒，--clear 清除。
    private static func alert(_ arguments: [String]) async throws -> Int32 {
        var list = try decodeWatchlist([Security].self)
        guard let symbol = arguments.first?.lowercased() else {
            emit(try JSONSerialization.data(withJSONObject: list.filter(\.hasPriceAlert).map(alertObject),
                                            options: [.sortedKeys]))
            return 0
        }
        guard !symbol.hasPrefix("-") else { throw usage() }

        var values: [String: String] = [:]
        var clear = false
        var rest = arguments.dropFirst()[...]
        while let option = rest.popFirst() {
            switch option {
            case "--clear": clear = true
            case "--rise", "--fall", "--floor", "--note":
                guard values[option] == nil, let value = rest.popFirst() else { throw usage() }
                values[option] = value
            default: throw usage()
            }
        }
        guard clear ? values.isEmpty : !values.isEmpty else { throw usage() }
        guard list.contains(where: { $0.symbol == symbol }) else { throw CommandError("代码 \(symbol) 不在自选里") }

        func price(_ option: String) throws -> Double? {
            guard let text = values[option] else { return nil }
            guard let value = TickerFormat.parsePrice(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw CommandError("\(option) 请填大于 0 的数字")
            }
            return value
        }
        let rise = try price("--rise"), fall = try price("--fall"), floor = try price("--floor")
        let note = values["--note"]
        if !clear {
            let current = await currentPrice(symbol)
            if current == nil {
                FileHandle.standardError.write(Data("没取到 \(symbol) 的现价，只检查了几个价之间的高低\n".utf8))
            }
            if let problem = PriceAlertCheck.problem(rise: rise, fall: fall, floor: floor, note: note, current: current) {
                throw CommandError(problem)
            }
        }
        list = list.settingPriceAlert(symbol, rise: rise, fall: fall, floor: floor, note: note)
        try saveWatchlist(list)
        guard let item = list.first(where: { $0.symbol == symbol }) else { return 1 }
        emit(try JSONSerialization.data(withJSONObject: alertObject(item), options: [.sortedKeys]))
        return 0
    }

    private static func alertObject(_ item: Security) -> [String: Any] {
        // 价格按界面上的写法转成十进制数，输出 17.3 而不是 17.300000000000001。
        func number(_ value: Double?) -> Any {
            value.map { NSDecimalNumber(string: TickerFormat.price($0)) } ?? NSNull()
        }
        return [
            "symbol": item.symbol, "name": item.name,
            "rise": number(item.alertRise), "fall": number(item.alertFall),
            "floor": number(item.alertFloor), "note": item.alertNote as Any? ?? NSNull(),
        ]
    }

    /// 从腾讯取现价，用来检查提醒价是否在现价的正确一侧。通达信自编指数和取不到的返回 nil。
    private static func currentPrice(_ symbol: String) async -> Double? {
        guard !symbol.hasPrefix("tdx"), !TdxIndexes.contains(symbol),
              let url = TencentQuotes.urls(for: [symbol]).first,
              let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 5)),
              let text = TencentQuotes.decode(data),
              let quote = TencentQuotes.parse(text)[symbol], quote.hasPrice
        else { return nil }
        return Double(quote.price)
    }

    private static func summary(_ document: [String: Any], levels: [String: [String: Any]]) -> [String: Any] {
        var result = document
        result.removeValue(forKey: "schema")
        result.removeValue(forKey: "version")
        result["levels"] = levels.mapValues { level -> [String: Any] in
            let bars = level["bars"] as? [[Any]] ?? []
            let missing = NSNull()
            var short: [String: Any] = [
                "label": level["label"] ?? missing, "adjustment": level["adjustment"] ?? missing,
                "bar_count": bars.count, "first_time": bars.first?.first ?? missing,
                "last_time": bars.last?.first ?? missing, "last_bar": bars.last as Any? ?? missing,
            ]
            for (key, count) in [("pens", 6), ("segments", 2), ("zones", 3), ("walks", 5), ("fractals", 4), ("points", 8)] {
                short[key] = Array((level[key] as? [Any] ?? []).suffix(count))
            }
            for key in ["ma", "macd"] {
                let series = level[key] as? [String: [Any]] ?? [:]
                short[key] = series.mapValues { $0.last ?? missing }
            }
            short["error"] = level["error"]
            return short
        }
        return result
    }

    private static func emit(_ data: Data) {
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([10]))
    }

    private static func usage() -> CommandError {
        CommandError("""
        用法
          tidemark-cli watchlist
          tidemark-cli structure <代码>... [--full] [--cached]
          tidemark-cli structure --watchlist [--full] [--cached]
          tidemark-cli alert
          tidemark-cli alert <代码> [--rise 价] [--fall 价] [--floor 价] [--note 备注]
          tidemark-cli alert <代码> --clear
        """)
    }
}
