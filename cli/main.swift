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
        // 自选里不支持结构的票（如通达信自编指数）不算失败，直接跳过；点名的代码照常报错。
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
                    throw CommandError("代码 \(item.symbol) 不支持结构")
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

    private static func watchlist() throws -> [WatchItem] {
        guard let data = UserDefaults.standard.persistentDomain(forName: "local.tidemark")?["watchlist"] as? Data else { return [] }
        do {
            return try JSONDecoder().decode([WatchItem].self, from: data)
        } catch {
            throw CommandError("无法读取 Tidemark 自选列表")
        }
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
        """)
    }
}
