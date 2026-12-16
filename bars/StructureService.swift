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
    /// 分钟线只能取到最近 800 根，隔久了不取就接不上；日线由报价续上。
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

    /// 上次结构之后的 K 线（含未收盘的一根）。沪深京日线只读本地缓存和批量报价。
    public func live(symbol: String, level key: String, view: Data, quote: Quote? = nil,
                     minutes: LiveMinutes? = nil) async throws -> Data {
        guard let source = Source(symbol) else {
            throw StructureError("代码 \(symbol) 没有 K 线来源")
        }
        guard let period = Period(rawValue: key) else {
            throw StructureError("未知的 K 线级别 \(key)")
        }
        guard let frozen = try JSONDecoder().decode(ComputedView.self, from: view).levels[key],
              let last = frozen.bars.last?.time else { throw StructureError("这个级别没有算好的 K 线") }
        let tail: [Bar]
        let rights: Rights?
        switch source {
        case .securities(let instrument):
            let snapshot: SinaRights.Snapshot? = instrument.kind == .index ? nil : cache.read("\(instrument.symbol)-rights.json")
            rights = snapshot?.rights
            if period == .daily {
                let history = try DailyHistory(instrument, cache: cache)
                if instrument.kind != .index {
                    guard snapshot?.day == MarketTime.day(Date()) else { throw StructureError("尚未取到今天的除权资料") }
                    if let error = snapshot?.error { throw StructureError(error) }
                }
                tail = try history.liveTail(after: last, quote: quote?.symbol == symbol ? quote : nil, rights: rights)
            } else if let minutes, minutes.instrument.symbol == instrument.symbol, minutes.period == period {
                tail = minutes.bars
            } else {
                throw StructureError("没有取到这个级别的分钟线")
            }
        case .tdxIndex(let index):
            tail = try await TdxBars.fetch(index, period: period, client: Self.tdxClient)
            rights = nil
        }
        return try RustStructure.live(.init(period: period, bars: frozen.bars, calcFrom: frozen.calcFrom,
                                            tail: tail, rights: rights))
    }

    /// 仅供打开结构窗口时调用一次。手动操作不受自动补的次数和暂停限制。
    public func fillDailyGap(for quote: Quote) async throws -> Date? {
        guard let instrument = Instrument(quote.symbol) else { return nil }
        return try await serialized { try await dailyForQuote(instrument, quote: quote, automatic: false).history.fetchedAt }
    }

    /// 自选报价同时驱动收盘落盘和新低判断。没有日线包副本时等加入自选或重算，不打开日线包。
    public func threeDayLowReference(for quote: Quote) async throws -> ThreeDayLowReference {
        guard let source = Source(quote.symbol) else {
            throw StructureError("代码 \(quote.symbol) 没有 K 线来源")
        }
        return try await serialized {
            switch source {
            case .securities(let instrument):
                var daily = try await dailyForQuote(instrument, quote: quote, automatic: true)
                if quote.isClosingQuote { try daily.history.storeClose(quote) }
                return ThreeDayLowReference(day: daily.day, bars: Array(daily.history.bars.suffix(3)),
                                            rights: daily.rights, precision: instrument.precision)
            case .tdxIndex(let index):
                let bars = try await TdxBars.fetch(index, period: .daily, client: Self.tdxClient)
                return ThreeDayLowReference(day: MarketTime.day(Date()), bars: Array(bars.suffix(30)), rights: nil, precision: 2)
            }
        }
    }

    private func dailyForQuote(_ instrument: Instrument, quote: Quote, automatic: Bool) async throws
        -> (history: DailyHistory, day: String, rights: Rights?) {
        guard let time = quote.time else { throw StructureError("缺少行情时间") }
        var history = try DailyHistory(instrument, cache: cache)
        let day = MarketTime.day(Date())
        let http = MarketHTTP()
        defer { http.session.finishTasksAndInvalidate() }
        var rights: Rights?
        if instrument.kind != .index {
            let snapshot = try await SinaRights(http: http, cache: cache).snapshot(instrument, day: day)
            if let error = snapshot.error { throw StructureError(error) }
            rights = snapshot.rights
        }
        let link = try history.link(to: quote, rights: rights)
        let connected = try RustStructure.dailyConnects(link)
        if !connected {
            try await history.fill(using: TencentBars(http: http), through: MarketTime.latestClose(.daily, at: time),
                                   marketTime: MarketTime.isoMinute(time), link: link, automatic: automatic)
        }
        return (history, day, rights)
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
        struct Level: Decodable {
            let bars: [Bar]
            let calcFrom: String?

            enum CodingKeys: String, CodingKey {
                case bars
                case calcFrom = "calc_from"
            }
        }
        let levels: [String: Level]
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
                let window: BarWindow
                switch source {
                case .securities(let instrument):
                    window = try await (period == .daily
                        ? daily(instrument, tdx: tdx, tencent: tencent, through: observed, marketTime: marketTime)
                        : minutes(instrument, period: period, tencent: tencent, through: observed, marketTime: marketTime))
                case .tdxIndex(let index):
                    window = try await indexBars(index, period: period, through: observed)
                }
                levels[period.rawValue] = .init(bars: window.bars, gaps: window.gaps)
                providerName = window.name ?? providerName
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A previously verified daily close can still resolve an announcement for minute data.
                let reference: DailyArchive?
                if case .securities(let instrument) = source, period == .daily {
                    // 日线已经报错，读不出的副本也不能充当其他级别的复权参考。
                    reference = try? cache.readIfPresent(DailyHistory.archiveKey(instrument))
                } else {
                    reference = nil
                }
                levels[period.rawValue] = .init(bars: reference?.bars ?? [], gaps: [], error: error.localizedDescription)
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
                       through: String, marketTime: String) async throws -> BarWindow {
        let key = DailyHistory.archiveKey(instrument)
        var offline = try cache.readIfPresent(key, as: DailyArchive.self) ?? DailyArchive(version: nil, bars: [])
        // 增量已经补齐时，也要让离线包有机会替换它。
        let last = offline.bars.last?.time ?? ""
        if last < through {
            let archive = try await tdx.open()
            if archive.version != offline.version {
                let raw = try await tdx.bars(instrument, in: archive)
                let prepared = try RustStructure.prepare(raw, period: .daily, marketTime: marketTime,
                                                         archiveSymbol: instrument.symbol)
                let newer = prepared.drop { $0.time <= last }
                let bars = offline.bars + newer
                guard !bars.isEmpty else { throw StructureError("通达信日线包没有已收盘的 K 线") }
                // 收盘截止滤掉了新日子时，下次重算仍要检查同一版本。
                let complete = raw.drop { $0.time <= last }.count == newer.count
                offline = DailyArchive(version: complete ? archive.version : offline.version, bars: bars)
                try cache.write(offline, as: key)
            }
        }
        var history = try DailyHistory(instrument, cache: cache, refreshed: offline)
        try await history.fill(using: tencent, through: through, marketTime: marketTime)
        return BarWindow(bars: history.bars, name: history.name)
    }

    private func minutes(_ instrument: Instrument, period: Period, tencent: TencentBars,
                         through: String, marketTime: String) async throws -> BarWindow {
        let key = "\(instrument.symbol)-\(period.rawValue).json"
        let previous: BarWindow = try cache.readIfPresent(key) ?? BarWindow(bars: [])
        if let last = previous.bars.last, last.time >= through { return previous }
        let window = try await tencent.minutes(instrument, period: period)
        let incoming = try RustStructure.prepare(window.bars, period: period, marketTime: marketTime)
        guard !incoming.isEmpty else { throw StructureError("腾讯没有返回已收盘的分钟线") }

        let merged = try Self.merging(previous: previous, incoming: incoming, name: window.name)
        try cache.write(merged, as: key)
        return merged
    }

    private func indexBars(_ index: TdxIndex, period: Period, through: String) async throws -> BarWindow {
        let key = "\(index.symbol)-\(period.rawValue).json"
        let previous: BarWindow? = try cache.readIfPresent(key)
        let raw = try await TdxBars.fetch(index, period: period, client: Self.tdxClient,
                                          allHistory: period == .daily && previous == nil)
        let marketTime = period == .daily ? through + " 15:00" : through
        let incoming = try RustStructure.prepare(raw, period: period, marketTime: marketTime)
        guard !incoming.isEmpty else { throw StructureError("通达信行情服务器没有返回已收盘的 K 线") }
        let merged = try Self.merging(previous: previous ?? BarWindow(bars: []), incoming: incoming, name: index.name)
        try cache.write(merged, as: key)
        return merged
    }

    /// 新窗口的末根不早于本地末根，所以从第一个有交集的连续段起，后续各段都会连通。
    static func merging(previous: BarWindow, incoming: [Bar], name: String?) throws -> BarWindow {
        guard let first = incoming.first, let last = incoming.last else { return previous }
        let history = previous.bars
        if let end = history.last, last.time < end.time {
            throw StructureError("上游返回的 K 线比本地的旧")
        }

        var gaps: [BarGap] = []
        var start = 0
        for gap in previous.gaps {
            guard let end = history[start...].firstIndex(where: { $0.time == gap.before }),
                  end + 1 < history.count, history[end + 1].time == gap.after, gap.before < gap.after else {
                throw StructureError("断档记录和 K 线对不上")
            }
            // 这个段在新窗口之前。新窗口若从断档中间开始，右端点随之提前。
            if gap.before < first.time {
                gaps.append(BarGap(before: gap.before, after: min(gap.after, first.time)))
            }
            start = end + 1
        }
        if let end = history.last, end.time < first.time {
            gaps.append(BarGap(before: end.time, after: first.time))
        }

        // 只合并重叠范围，同一时刻用新值，上游漏掉的本地记录照留。
        let prefix = history.prefix { $0.time < first.time }
        var tail: [String: Bar] = [:]
        for bar in history.dropFirst(prefix.count) { tail[bar.time] = bar }
        for bar in incoming { tail[bar.time] = bar }
        let bars = Array(prefix) + tail.values.sorted { $0.time < $1.time }
        return BarWindow(bars: bars, name: name ?? previous.name, gaps: gaps)
    }

    private func viewKey(_ source: Source) -> String { "\(source.symbol)-view.json" }
}
