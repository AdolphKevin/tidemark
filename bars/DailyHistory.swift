import Foundation

struct BarWindow: Codable {
    var bars: [Bar]
    var name: String?
}

struct DailyArchive: Codable {
    let version: TdxDaily.Version
    let bars: [Bar]
}

extension Quote {
    /// 以报价里的北京时间为准，开盘前、周末也可能收到上个交易日的收盘报价。
    var tradingDay: String? { time.map(MarketTime.day) }
    var isClosingQuote: Bool { time.map(MarketTime.isAfterClose) ?? false }

    var dailyBar: Bar? {
        guard let day = tradingDay, let open, let high, let low, let close = Double(price), let volume else {
            return nil
        }
        return Bar(time: day, open: open, high: high, low: low, close: close, volume: volume)
    }
}

/// 和日线写入一起持锁。发出请求前就记下尝试，重启后也不重复打被拦的接口。
private struct AutomaticFills: Codable {
    static let key = "daily-fills.json"
    var day: String
    var attempted: Set<String> = []
    var pausedUntil: Date?

    static func begin(_ symbol: String, cache: StructureCache) throws -> Self {
        let now = Date()
        let day = MarketTime.day(now)
        var state = cache.read(key, as: Self.self) ?? Self(day: day)
        if let until = state.pausedUntil, until > now { throw DailyFillPaused(until: until) }
        if state.day != day { state = Self(day: day) }
        guard state.attempted.insert(symbol).inserted else { throw StructureError("今天已经自动补过日线") }
        try cache.write(state, as: key)
        return state
    }

    mutating func pause(cache: StructureCache) throws {
        pausedUntil = Date().addingTimeInterval(30 * 60)
        try cache.write(self, as: Self.key)
    }
}

public struct DailyFillPaused: LocalizedError {
    public let until: Date
    public var errorDescription: String? { "自动补日线暂停中" }
}

/// 日线包的本地副本和未覆盖的那段共用一套读写。只有重算才更新日线包。
struct DailyHistory {
    private let instrument: Instrument
    private let cache: StructureCache
    private let archive: [Bar]
    private let key: String
    private var gap: BarWindow
    /// 仅记录本次补缺拿到数据的时刻，不写进缓存。
    private(set) var fetchedAt: Date?

    static func archiveKey(_ instrument: Instrument) -> String { "\(instrument.symbol)-daily-tdx.json" }

    init(_ instrument: Instrument, cache: StructureCache, refreshed: DailyArchive? = nil) throws {
        self.instrument = instrument
        self.cache = cache
        guard let offline = refreshed ?? cache.read(Self.archiveKey(instrument)),
              let last = offline.bars.last?.time else {
            throw StructureError("没有通达信日线缓存，点「重算」后接上")
        }
        key = "\(instrument.symbol)-daily-gap.json"
        var gap = cache.read(key, as: BarWindow.self) ?? BarWindow(bars: [])
        // 收盘报价可以更新包里同一天的收盘数据。重新取包时恢复离线包优先。
        let oldCount = gap.bars.count
        gap.bars.removeAll { $0.time < last || (refreshed != nil && $0.time == last) }
        if refreshed != nil, oldCount != gap.bars.count { try cache.write(gap, as: key) }
        archive = offline.bars
        self.gap = gap
    }

    var bars: [Bar] {
        if gap.bars.first?.time == archive.last?.time { return archive.dropLast() + gap.bars }
        return archive + gap.bars
    }
    var name: String? { gap.name }
    private var last: String { (gap.bars.last ?? archive.last)!.time }

    /// 从最后一天的下一天起，只查一次。先校验整段，再写回，避免半截响应把缺口盖住。
    mutating func fill(using tencent: TencentBars, through: String, marketTime: String,
                       link: RustStructure.DailyLink? = nil, automatic: Bool = false) async throws {
        guard last < through else {
            if link != nil { throw StructureError("日线缓存和报价昨收接不上") }
            return
        }
        let from = try MarketTime.dayAfter(last)
        var attempts = automatic ? try AutomaticFills.begin(instrument.symbol, cache: cache) : nil
        do {
            let window = try await tencent.dailyGap(instrument, from: from, through: through)
            let incoming = try RustStructure.prepare(window.bars, period: .daily, marketTime: marketTime)
            if !incoming.isEmpty { fetchedAt = window.fetchedAt }
            if var link {
                link.bars.append(contentsOf: incoming)
                guard try RustStructure.dailyConnects(link) else {
                    throw StructureError("腾讯补回的日线和报价接不上")
                }
            }
            gap.bars.append(contentsOf: incoming)
            gap.name = window.name ?? gap.name
            try cache.write(gap, as: key)
        } catch {
            try attempts?.pause(cache: cache)
            throw error
        }
    }

    func link(to quote: Quote, rights: Rights?) throws -> RustStructure.DailyLink {
        guard let day = quote.tradingDay, let previous = Double(quote.previousClose) else {
            throw StructureError("报价缺行情日期或昨收")
        }
        var days: Set<String> = []
        for period in Period.allCases where period != .daily {
            if let window: BarWindow = cache.read("\(instrument.symbol)-\(period.rawValue).json") {
                for bar in window.bars { days.insert(String(bar.time.prefix(10))) }
            }
        }
        let prior = gap.bars.last { $0.time < day } ?? archive.last { $0.time < day }
        return .init(day: day, previousClose: previous, precision: instrument.precision,
                     bars: prior.map { [$0] } ?? [], rights: rights, minuteDays: days)
    }

    /// 保留结构最后一天供 Rust 检查重叠。收盘缓存已有当天时用本轮报价覆盖，避免重复。
    func liveTail(after lastComputed: String, quote: Quote?, rights: Rights?) throws -> [Bar] {
        var tail = bars.filter { $0.time >= lastComputed }
        guard let quote, let day = quote.tradingDay, day > lastComputed, day >= last else { return tail }
        guard let bar = quote.dailyBar else {
            if day == last { return tail }
            throw StructureError("报价缺少当天的开高低收或成交量")
        }
        guard try RustStructure.dailyConnects(link(to: quote, rights: rights)) else {
            throw StructureError("日线缓存和报价接不上")
        }
        if tail.last?.time == bar.time { tail.removeLast() }
        tail.append(bar)
        return tail
    }

    /// 必须先确认接续。已收盘的报价可重复到达，始终以新的一根覆盖同一天。
    mutating func storeClose(_ quote: Quote) throws {
        guard let bar = quote.dailyBar, let time = quote.time, bar.time >= last,
              let closed = try RustStructure.prepare([bar], period: .daily, marketTime: MarketTime.isoMinute(time)).first
        else { return }
        if gap.bars.last?.time == closed.time { gap.bars.removeLast() }
        gap.bars.append(closed)
        try cache.write(gap, as: key)
    }
}
