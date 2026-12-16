import Foundation

public final class StructureService: Sendable {
    private static let refreshQueue = StructureRefreshQueue()
    private static let tdxClient = TdxClient()
    private let cache: StructureCache

    /// Defaults to the shared Tidemark Application Support directory.
    public init(directory: URL? = nil) {
        cache = StructureCache(directory: directory)
    }

    public static func supportsStructure(symbol: String) -> Bool { Source(symbol) != nil }

    /// Updates raw data and stores the view if at least one level succeeds.
    public func compute(symbol: String, name: String) async throws -> Data {
        guard let source = Source(symbol) else {
            throw StructureError("代码 \(symbol) 没有 K 线来源")
        }

        return try await serialized { try await refresh(source, name: name) }
    }

    /// 把分钟线取回来并入缓存，不算结构，也不动上次算好的结构。
    /// 分钟线只能取到最近 800 根，隔久了不取就接不上；日线随时能取全，不在这里补。
    public func updateBars(symbol: String) async throws {
        guard let source = Source(symbol) else {
            throw StructureError("代码 \(symbol) 没有 K 线来源")
        }
        try await serialized { try await fetchMinutes(source) }
    }

    /// Returns the last view from disk without accessing the network.
    public func lastView(symbol: String) -> Data? {
        guard let source = Source(symbol) else { return nil }
        return cache.data(viewKey(source))
    }

    /// 上次算好的结构之后的最新 K 线（含还没收盘的一根）接到这个级别后面，返回 Rust 算好的 `{bars, ma, macd}`。
    /// 结构不重算，也不写缓存。沪深京证券用腾讯补最新 K 线，自编指数用通达信行情服务器。
    public func live(symbol: String, level key: String, view: Data) async throws -> Data {
        guard let source = Source(symbol) else {
            throw StructureError("代码 \(symbol) 没有 K 线来源")
        }
        guard let period = Period(rawValue: key) else {
            throw StructureError("未知的 K 线级别 \(key)")
        }
        let frozen = try JSONDecoder().decode(ComputedView.self, from: view).levels[key]?.bars ?? []
        guard let last = frozen.last?.time else { throw StructureError("这个级别没有算好的 K 线") }
        let tail: [Bar]
        let rights: Rights?
        switch source {
        case .securities(let instrument):
            let http = MarketHTTP()
            defer { http.session.finishTasksAndInvalidate() }
            let tencent = TencentBars(http: http)
            let window = try await (period == .daily
                ? tencent.dailyGap(instrument, from: last, through: MarketTime.day(Date()))
                : tencent.minutes(instrument, period: period))
            let snapshot: SinaRights.Snapshot? = instrument.kind == .index ? nil : cache.read("\(instrument.symbol)-rights.json")
            tail = window.bars
            rights = snapshot?.rights
        case .tdxIndex(let index):
            tail = try await TdxBars.fetch(index, period: period, client: Self.tdxClient)
            rights = nil
        }
        return try RustStructure.live(.init(period: period, bars: frozen, tail: tail, rights: rights))
    }

    /// 3 日新低要的近期日线（不复权）和除权资料，只取数，不算结构、不动结构缓存。前复权和比较在 Rust 里做。
    /// 沪深京证券的日线取腾讯最近一段（前两天都在腾讯补通达信日线包的那段里），除权资料取新浪，和算结构共用当天的缓存；
    /// 通达信自编指数取通达信行情服务器，不复权。和算结构一样排队，免得同时写除权资料的缓存。
    public func threeDayLowReference(symbol: String) async throws -> ThreeDayLowReference {
        guard let source = Source(symbol) else {
            throw StructureError("代码 \(symbol) 没有 K 线来源")
        }
        let now = Date()
        let day = MarketTime.day(now)
        return try await serialized {
            switch source {
            case .securities(let instrument):
                let http = MarketHTTP()
                defer { http.session.finishTasksAndInvalidate() }
                // 前两个交易日加上长假，二十天足够。
                let from = MarketTime.day(now.addingTimeInterval(-20 * 86_400))
                let window = try await TencentBars(http: http).dailyGap(instrument, from: from, through: day)
                var rights: Rights?
                if instrument.kind != .index {
                    let snapshot = try await SinaRights(http: http, cache: cache).snapshot(instrument, day: day)
                    if let error = snapshot.error { throw StructureError(error) }
                    rights = snapshot.rights
                }
                return ThreeDayLowReference(day: day, bars: window.bars, rights: rights, precision: instrument.precision)
            case .tdxIndex(let index):
                // 一页就是 800 根，每轮报价都要交给 Rust，只留最近一段。
                let bars = try await TdxBars.fetch(index, period: .daily, client: Self.tdxClient)
                return ThreeDayLowReference(day: day, bars: Array(bars.suffix(30)), rights: nil, precision: 2)
            }
        }
    }

    private enum Source {
        case securities(Instrument)
        case tdxIndex(TdxIndex)

        init?(_ symbol: String) {
            if let instrument = Instrument(symbol) {
                self = .securities(instrument)
            } else if let index = TdxIndexes.index(for: symbol.lowercased()) {
                self = .tdxIndex(index)
            } else {
                return nil
            }
        }

        var symbol: String {
            switch self {
            case .securities(let instrument): return instrument.symbol
            case .tdxIndex(let index): return index.symbol
            }
        }
    }

    private struct ComputedView: Decodable {
        struct Level: Decodable { let bars: [Bar] }
        let levels: [String: Level]
    }

    private struct Window: Codable {
        var bars: [Bar]
        var name: String?
    }

    private struct Offline: Codable {
        let version: TdxDaily.Version
        let bars: [Bar]
    }

    private struct ViewStatus: Decodable {
        struct Level: Decodable { let error: String? }
        let levels: [String: Level]
    }

    /// 同一时间只有一处在更新缓存：进程内排队，进程间用文件锁。
    private func serialized<T>(_ operation: () async throws -> T) async throws -> T {
        await Self.refreshQueue.acquire()
        do {
            let value = try await cache.withRefreshLock(operation)
            await Self.refreshQueue.release()
            return value
        } catch {
            await Self.refreshQueue.release()
            throw error
        }
    }

    private func fetchMinutes(_ source: Source) async throws {
        let http = MarketHTTP()
        defer { http.session.finishTasksAndInvalidate() }
        let tencent = TencentBars(http: http)
        let now = Date()
        let marketTime = MarketTime.isoMinute(now)
        var failure: Error?
        for period in Period.allCases where period != .daily {
            try Task.checkCancellation()
            do {
                let observed = MarketTime.latestClose(period, at: now)
                switch source {
                case .securities(let instrument):
                    _ = try await minutes(instrument, period: period, tencent: tencent,
                                          through: observed, marketTime: marketTime)
                case .tdxIndex(let index):
                    _ = try await indexBars(index, period: period, through: observed)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // 一个级别没取到不耽误其余级别，最后报第一个原因。
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    private func refresh(_ source: Source, name: String) async throws -> Data {
        let http = MarketHTTP()
        defer { http.session.finishTasksAndInvalidate() }
        let tencent = TencentBars(http: http)
        let tdx = TdxDaily(http: http, cache: cache)
        let now = Date()
        let marketTime = MarketTime.isoMinute(now)
        var levels: [String: RustStructure.Level] = [:]
        var providerName: String?

        for period in Period.allCases {
            try Task.checkCancellation()
            do {
                let observed = MarketTime.latestClose(period, at: now)
                let window: Window
                switch source {
                case .securities(let instrument):
                    window = try await (period == .daily
                        ? daily(instrument, tdx: tdx, tencent: tencent, through: observed, marketTime: marketTime)
                        : minutes(instrument, period: period, tencent: tencent, through: observed, marketTime: marketTime))
                case .tdxIndex(let index):
                    window = try await indexBars(index, period: period, through: observed)
                }
                levels[period.rawValue] = .init(bars: window.bars)
                providerName = window.name ?? providerName
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A previously verified daily close can still resolve an announcement for minute data.
                let reference: Offline?
                if case .securities(let instrument) = source, period == .daily {
                    reference = cache.read(offlineKey(instrument))
                } else {
                    reference = nil
                }
                levels[period.rawValue] = .init(bars: reference?.bars ?? [], error: error.localizedDescription)
            }
        }

        var rights: SinaRights.Snapshot?
        let resolvedName: String
        let precision: Int
        switch source {
        case .securities(let instrument):
            if instrument.kind != .index, levels.values.contains(where: { $0.error == nil && !$0.bars.isEmpty }) {
                rights = try await SinaRights(http: http, cache: cache).snapshot(instrument, day: MarketTime.day(now))
            }
            resolvedName = name.isEmpty ? (providerName ?? instrument.symbol) : name
            precision = instrument.precision
        case .tdxIndex(let index):
            resolvedName = index.name
            precision = 2
        }

        let data = try RustStructure.compute(.init(
            symbol: source.symbol, name: resolvedName, precision: precision,
            computedAt: MarketTime.isoMinute(Date(), in: .current), marketTime: marketTime,
            levels: levels, rights: rights?.rights, rightsError: rights?.error
        ))
        let status = try JSONDecoder().decode(ViewStatus.self, from: data)
        if status.levels.values.allSatisfy({ $0.error != nil }) {
            let reasons = Period.allCases.compactMap { status.levels[$0.rawValue]?.error }
            if Set(reasons).count == 1, let reason = reasons.first { throw StructureError(reason) }
            let messages = Period.allCases.compactMap { period in
                status.levels[period.rawValue]?.error.map { "\(period.rawValue) \($0)" }
            }
            throw StructureError("所有级别都计算失败。\(messages.joined(separator: "；"))")
        }
        try cache.writeData(data, as: viewKey(source))
        return data
    }

    private func daily(_ instrument: Instrument, tdx: TdxDaily, tencent: TencentBars,
                       through: String, marketTime: String) async throws -> Window {
        let archive = try await tdx.open()
        let key = offlineKey(instrument)
        let offline: Offline
        if let cached: Offline = cache.read(key), cached.version == archive.version {
            offline = cached
        } else {
            let raw = try await tdx.bars(instrument, in: archive)
            let bars = try RustStructure.prepare(raw, period: .daily, marketTime: marketTime, archiveSymbol: instrument.symbol)
            guard !bars.isEmpty else { throw StructureError("通达信日线包没有已收盘的 K 线") }
            offline = Offline(version: archive.version, bars: bars)
            try cache.write(offline, as: key)
        }
        guard let lastOffline = offline.bars.last?.time else { throw StructureError("通达信日线缓存为空") }

        let gapKey = "\(instrument.symbol)-daily-gap.json"
        var gap: Window = cache.read(gapKey) ?? Window(bars: [])
        let uncovered = gap.bars.filter { $0.time > lastOffline }
        let changed = uncovered.count != gap.bars.count
        gap.bars = uncovered
        let last = gap.bars.last?.time ?? lastOffline
        if last < through {
            let from = try MarketTime.dayAfter(last)
            let window = try await tencent.dailyGap(instrument, from: from, through: through)
            let bars = try RustStructure.prepare(window.bars, period: .daily, marketTime: marketTime)
            gap.bars.append(contentsOf: bars)
            gap.name = window.name ?? gap.name
            try cache.write(gap, as: gapKey)
        } else if changed {
            try cache.write(gap, as: gapKey)
        }
        return Window(bars: offline.bars + gap.bars, name: gap.name)
    }

    private func minutes(_ instrument: Instrument, period: Period, tencent: TencentBars,
                         through: String, marketTime: String) async throws -> Window {
        let key = "\(instrument.symbol)-\(period.rawValue).json"
        let previous: Window? = cache.read(key)
        if let previous, let last = previous.bars.last, last.time >= through { return previous }
        let window = try await tencent.minutes(instrument, period: period)
        let incoming = try RustStructure.prepare(window.bars, period: period, marketTime: marketTime)
        guard !incoming.isEmpty else { throw StructureError("腾讯没有返回已收盘的分钟线") }

        let merged = Window(bars: Self.merging(previous?.bars ?? [], with: incoming), name: window.name ?? previous?.name)
        try cache.write(merged, as: key)
        return merged
    }

    private func indexBars(_ index: TdxIndex, period: Period, through: String) async throws -> Window {
        let key = "\(index.symbol)-\(period.rawValue).json"
        let previous: Window? = cache.read(key)
        let raw = try await TdxBars.fetch(index, period: period, client: Self.tdxClient,
                                          allHistory: period == .daily && previous == nil)
        let marketTime = period == .daily ? through + " 15:00" : through
        let incoming = try RustStructure.prepare(raw, period: period, marketTime: marketTime)
        guard !incoming.isEmpty else { throw StructureError("通达信行情服务器没有返回已收盘的 K 线") }
        let merged = Window(bars: Self.merging(previous?.bars ?? [], with: incoming), name: index.name)
        try cache.write(merged, as: key)
        return merged
    }

    /// 新取的一段和本地历史有重叠才接上，重叠的部分用新取的。
    /// 接不上说明中间断了档：之前的历史不再用，只留新取的这一段（用户 2026-12-13）。
    static func merging(_ previous: [Bar], with incoming: [Bar]) -> [Bar] {
        guard let first = incoming.first else { return previous }
        guard let last = previous.last, last.time >= first.time else { return incoming }
        var bars: [String: Bar] = [:]
        for bar in previous { bars[bar.time] = bar }
        for bar in incoming { bars[bar.time] = bar }
        return bars.values.sorted { $0.time < $1.time }
    }

    private func offlineKey(_ instrument: Instrument) -> String { "\(instrument.symbol)-daily-tdx.json" }
    private func viewKey(_ source: Source) -> String { "\(source.symbol)-view.json" }
}
