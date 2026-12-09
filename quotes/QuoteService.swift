import Foundation
import TidemarkCore

enum QuoteServiceError: LocalizedError {
    case badURL
    case http(Int)
    case undecodable

    var errorDescription: String? {
        switch self {
        case .badURL: return "请求地址无效"
        case .http(let code): return "行情服务返回 HTTP \(code)"
        case .undecodable: return "行情数据无法解码"
        }
    }
}

/// 一轮刷新的两个任务；下一轮开始前一起取消。
struct RefreshJobs {
    let quotes: Task<[String: Quote], Error>
    let market: Task<MarketOverview, Never>
    let tdx: Task<TdxSnapshot, Error>

    func cancel() {
        quotes.cancel()
        market.cancel()
        tdx.cancel()
    }
}

final class QuoteService: Sendable {
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private let tdx = TdxClient()

    /// 一轮刷新：自选报价和市场概况分两个任务交付，市场概况慢的时候不拖住自选报价。
    /// 通达信只连一次，自编指数和涨跌家数放在同一个请求里，两个任务都等这一个结果。
    func refresh(_ symbols: [String]) -> RefreshJobs {
        let tdxIndexes = symbols.compactMap(TdxIndexes.index(for:))
        let tdxJob = Task { [tdx] in try await tdx.fetch(tdxIndexes) }
        return RefreshJobs(
            quotes: Task { [self] in try await quotes(for: symbols, tdxIndexes: tdxIndexes, tdxJob: tdxJob) },
            market: Task { [self] in await market(tdxJob: tdxJob) },
            tdx: tdxJob)
    }

    /// 腾讯有的按每 100 只拆成几个请求，和通达信同时发。
    /// 部分请求失败时返回取到的那些（缺的会在菜单里显示「N 只没有取到报价」），全部失败才报错。
    private func quotes(for symbols: [String], tdxIndexes: [TdxIndex],
                        tdxJob: Task<TdxSnapshot, Error>) async throws -> [String: Quote] {
        guard !symbols.isEmpty else { return [:] }
        let tencentSymbols = symbols.filter { !TdxIndexes.contains($0) }
        let urls = TencentQuotes.urls(for: tencentSymbols)
        if !tencentSymbols.isEmpty && urls.isEmpty { throw QuoteServiceError.badURL }

        var jobs: [@Sendable () async throws -> [String: Quote]] = urls.map { url in
            { [self] in
                let data = try await fetch(url)
                guard let text = TencentQuotes.decode(data) else { throw QuoteServiceError.undecodable }
                return TencentQuotes.parse(text)
            }
        }
        if !tdxIndexes.isEmpty {
            jobs.append { try await tdxJob.value.quotes }
        }
        let outcomes = await withTaskGroup(of: Result<[String: Quote], Error>.self) { group in
            for job in jobs {
                group.addTask {
                    do {
                        return .success(try await job())
                    } catch {
                        return .failure(error)
                    }
                }
            }
            var all: [Result<[String: Quote], Error>] = []
            for await outcome in group { all.append(outcome) }
            return all
        }
        var merged: [String: Quote] = [:]
        var firstError: Error?
        for outcome in outcomes {
            switch outcome {
            case .success(let quotes): merged.merge(quotes) { $1 }
            case .failure(let error): firstError = firstError ?? error
            }
        }
        if merged.isEmpty, let firstError { throw firstError }
        return merged
    }

    private let turnoverHistory = TurnoverHistoryCache()

    /// 下拉菜单顶上的市场概况：通达信取涨跌家数，腾讯取两市成交额，和昨天的比较用腾讯 5 日分时。
    /// 几项同时取、各自失败，取不到的那项留空。
    private func market(tdxJob: Task<TdxSnapshot, Error>) async -> MarketOverview {
        async let indexes = tencentQuotes(MarketTurnover.symbols)
        var overview = MarketOverview()
        do {
            guard let breadth = try await tdxJob.value.breadth else { throw TdxError.badResponse }
            overview.breadth = breadth
        } catch {
            NSLog("潮痕：涨跌家数没取到：%@", error.localizedDescription)
        }
        do {
            guard let current = MarketTurnover.current(try await indexes) else { throw QuoteServiceError.undecodable }
            overview.turnover = current.amount
            overview.comparison = await comparison(at: current.time)
        } catch {
            NSLog("潮痕：两市成交额没取到：%@", error.localizedDescription)
        }
        return overview
    }

    /// 和昨天同一时刻比。缓存里缺上一个交易日（比如接口当时还没给）才丢掉、下一轮重取；
    /// 开盘前那几分钟也比不出来，但缓存没问题，不重取。
    private func comparison(at time: Date) async -> TurnoverComparison? {
        do {
            let history = try await turnoverHistory.history { [self] in
                try await withThrowingTaskGroup(of: (Int, [TurnoverDay]).self) { group in
                    for (index, symbol) in MarketTurnover.symbols.enumerated() {
                        group.addTask {
                            guard let url = TencentMinutes.fiveDayURL(for: symbol) else { throw QuoteServiceError.badURL }
                            return (index, TencentMinutes.parseFiveDay(try await self.fetch(url), symbol: symbol))
                        }
                    }
                    var days = Array(repeating: [TurnoverDay](), count: MarketTurnover.symbols.count)
                    for try await (index, parsed) in group { days[index] = parsed }
                    return days
                }
            }
            if let result = MarketTurnover.compare(at: time, history: history) { return result }
            if !MarketTurnover.hasPreviousDay(before: time, in: history) { await turnoverHistory.clear() }
        } catch {
            NSLog("潮痕：昨日分时成交额没取到：%@", error.localizedDescription)
        }
        return nil
    }

    private func tencentQuotes(_ symbols: [String]) async throws -> [String: Quote] {
        guard let url = TencentQuotes.urls(for: symbols).first else { throw QuoteServiceError.badURL }
        guard let text = TencentQuotes.decode(try await fetch(url)) else { throw QuoteServiceError.undecodable }
        return TencentQuotes.parse(text)
    }

    /// 腾讯的搜索结果后面接上本地匹配的通达信自编指数。腾讯搜索失败但本地有匹配时，只返回本地的。
    func search(_ query: String) async throws -> [SearchResult] {
        let local = TdxIndexes.search(query)
        do {
            guard let url = TencentSearch.url(for: query) else { throw QuoteServiceError.badURL }
            let data = try await fetch(url)
            guard let text = String(data: data, encoding: .utf8) ?? TencentQuotes.decode(data) else {
                throw QuoteServiceError.undecodable
            }
            return TencentSearch.parse(text) + local
        } catch {
            if local.isEmpty || Task.isCancelled { throw error }
            return local
        }
    }

    private func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw QuoteServiceError.http(http.statusCode)
        }
        return data
    }
}

/// 昨日分时每个自然日（北京时间）只取一次：只用来查昨天及更早的成交额，当天之内不会变。
actor TurnoverHistoryCache {
    private var day: String?
    private var cached: [[TurnoverDay]]?

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    func history(fetch: @Sendable () async throws -> [[TurnoverDay]]) async throws -> [[TurnoverDay]] {
        let today = Self.formatter.string(from: Date())
        if day == today, let cached { return cached }
        let fresh = try await fetch()
        day = today
        cached = fresh
        return fresh
    }

    func clear() {
        day = nil
        cached = nil
    }
}
