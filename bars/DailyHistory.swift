import Foundation

struct BarGap: Codable, Equatable {
    let before: String
    let after: String
}

struct BarWindow: Codable {
    var bars: [Bar]
    var name: String?
    var gaps: [BarGap] = []
}

extension BarWindow {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        bars = try values.decode([Bar].self, forKey: .bars)
        name = try values.decodeIfPresent(String.self, forKey: .name)
        gaps = try values.decodeIfPresent([BarGap].self, forKey: .gaps) ?? []
    }
}

struct DailyArchive: Codable {
    /// 首次下载就有未收盘的记录时，还没有完整处理过的版本。
    let version: TdxDaily.Version?
    let bars: [Bar]
}

// 未完整处理的首次下载明确写入 null。缺少版本字段的文件仍按损坏处理。
extension DailyArchive {
    private enum CodingKeys: CodingKey { case version, bars }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(TdxDaily.Version?.self, forKey: .version)
        bars = try values.decode([Bar].self, forKey: .bars)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(version, forKey: .version)
        try values.encode(bars, forKey: .bars)
    }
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
    private let archiveEnd: String
    private let key: String
    private var gap: BarWindow
    /// 仅记录本次补缺拿到数据的时刻，不写进缓存。
    private(set) var fetchedAt: Date?

    static func archiveKey(_ instrument: Instrument) -> String { "\(instrument.symbol)-daily-tdx.json" }

    init(_ instrument: Instrument, cache: StructureCache, refreshed: DailyArchive? = nil) throws {
        self.instrument = instrument
        self.cache = cache
        guard let offline = try refreshed ?? cache.readIfPresent(Self.archiveKey(instrument)),
              let last = offline.bars.last?.time else {
            throw StructureError("没有通达信日线缓存，点「重算」后接上")
        }
        key = "\(instrument.symbol)-daily-gap.json"
        var gap = try cache.readIfPresent(key, as: BarWindow.self) ?? BarWindow(bars: [])
        if refreshed != nil {
            let oldCount = gap.bars.count
            gap.bars.removeAll { $0.time <= last }
            if oldCount != gap.bars.count { try cache.write(gap, as: key) }
        }
        archive = offline.bars
        archiveEnd = last
        self.gap = gap
    }

    // 平时只读未覆盖的部分，即使随后写入收盘报价，也留到持锁重算时才清理旧增量。
    private var increments: ArraySlice<Bar> { gap.bars.drop { $0.time <= archiveEnd } }
    var bars: [Bar] { archive + increments }
    var name: String? { gap.name }
    private var last: String { increments.last?.time ?? archiveEnd }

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
            if let window: BarWindow = try cache.readIfPresent("\(instrument.symbol)-\(period.rawValue).json") {
                for bar in window.bars { days.insert(String(bar.time.prefix(10))) }
            }
        }
        let prior = increments.last { $0.time < day } ?? archive.last { $0.time < day }
        return .init(day: day, previousClose: previous, precision: instrument.precision,
                     bars: prior.map { [$0] } ?? [], rights: rights, minuteDays: days)
    }

    /// 保留结构最后一天供 Rust 检查重叠。报价只能替换同日增量。
    func liveTail(after lastComputed: String, quote: Quote?, rights: Rights?) throws -> [Bar] {
        var tail = bars.filter { $0.time >= lastComputed }
        guard let quote, let day = quote.tradingDay,
              day > lastComputed, day > archiveEnd, day >= last else { return tail }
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

    /// 必须先确认接续。只允许在离线包之后续写，同日增量以新报价为准。
    mutating func storeClose(_ quote: Quote) throws {
        guard let bar = quote.dailyBar, let time = quote.time, bar.time > archiveEnd, bar.time >= last,
              let closed = try RustStructure.prepare([bar], period: .daily, marketTime: MarketTime.isoMinute(time)).first
        else { return }
        if gap.bars.last?.time == closed.time { gap.bars.removeLast() }
        gap.bars.append(closed)
        try cache.write(gap, as: key)
    }
}
