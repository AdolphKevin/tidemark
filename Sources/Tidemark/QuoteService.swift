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

final class QuoteService: Sendable {
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private let tdx = TdxClient()

    /// 腾讯有的按每 100 只拆成几个请求，通达信自编指数另发一个请求，全部同时发。
    /// 部分请求失败时返回取到的那些（缺的会在菜单里显示「N 只没有取到报价」），全部失败才报错。
    func quotes(for symbols: [String]) async throws -> [String: Quote] {
        guard !symbols.isEmpty else { return [:] }
        let tdxIndexes = symbols.compactMap(TdxIndexes.index(for:))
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
            jobs.append { [tdx] in try await tdx.quotes(for: tdxIndexes) }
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
