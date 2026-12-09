import Foundation
import TidemarkCore

enum TdxError: LocalizedError {
    case closed
    case badResponse

    var errorDescription: String? {
        switch self {
        case .closed: return "通达信行情服务器断开了连接"
        case .badResponse: return "通达信行情数据无法解析"
        }
    }
}

/// 从通达信行情服务器取腾讯没有的通达信自编指数（如 880003 平均股价）和两市涨跌家数。
///
/// 每次取数新开一条 TCP 连接：发两个握手包、一个行情请求，读完就断开，不保持长连接，
/// 这样并发的几次刷新互不干扰。一台连不上或回包不对就换下一台，记住最后能用的那台，下次先连它。
actor TdxClient {
    /// 实测能取到 880003 的通达信公开行情服务器（上海、杭州电信和华为云）。
    private static let hosts = ["180.153.18.170", "115.238.56.198", "60.191.117.167",
                                "218.75.126.9", "124.71.187.122", "110.41.147.114"]
    private static let port = 7709
    /// 每次取数最多试几台。
    private static let attempts = 3
    /// 每次读写的超时。连不上的服务器在第一次写入时超时。
    private static let timeout: TimeInterval = 3

    private let session = URLSession(configuration: .ephemeral)
    private var preferred = 0

    /// 一次连接取完：自选里的通达信自编指数，加上沪深涨跌家数（上证指数、深证成指的行情）。
    /// 涨跌家数解析不出来时只缺这一项；指数和涨跌家数都没有，才算这台服务器回包不对、换下一台。
    func fetch(_ indexes: [TdxIndex]) async throws -> TdxSnapshot {
        let codes = indexes.map { ($0.market, $0.code) } + TdxProtocol.breadthIndexes
        return try await request(TdxProtocol.quoteRequest(codes)) { body in
            let snapshot = TdxSnapshot(quotes: TdxProtocol.quotes(from: body, indexes: indexes),
                                       breadth: TdxProtocol.breadth(from: body))
            guard !snapshot.quotes.isEmpty || snapshot.breadth != nil else { throw TdxError.badResponse }
            return snapshot
        }
    }

    /// 依次试几台服务器，直到有一台回了能解析的包。
    private func request<T>(_ packet: Data, parse: (Data) throws -> T) async throws -> T {
        var lastError: Error = TdxError.closed
        for offset in 0..<Self.attempts {
            let host = (preferred + offset) % Self.hosts.count
            do {
                let result = try parse(try await exchange(Self.hosts[host], request: packet))
                preferred = host
                return result
            } catch {
                lastError = error
                if Task.isCancelled { break }
            }
        }
        throw lastError
    }

    private nonisolated func exchange(_ host: String, request: Data) async throws -> Data {
        let stream = session.streamTask(withHostName: host, port: Self.port)
        stream.resume()
        defer { stream.cancel() }
        for packet in TdxProtocol.handshake {
            _ = try await send(packet, on: stream)
        }
        return try await send(request, on: stream)
    }

    private nonisolated func send(_ packet: Data, on stream: URLSessionStreamTask) async throws -> Data {
        try await stream.write(packet, timeout: Self.timeout)
        guard let header = TdxProtocol.ResponseHeader(try await read(TdxProtocol.headerLength, from: stream)),
              let body = TdxProtocol.unzip(try await read(header.bodyLength, from: stream), header: header)
        else { throw TdxError.badResponse }
        return body
    }

    private nonisolated func read(_ count: Int, from stream: URLSessionStreamTask) async throws -> Data {
        var data = Data()
        while data.count < count {
            let (chunk, atEOF) = try await stream.readData(ofMinLength: 1, maxLength: count - data.count, timeout: Self.timeout)
            guard let chunk, !chunk.isEmpty else { throw TdxError.closed }
            data.append(chunk)
            if atEOF && data.count < count { throw TdxError.closed }
        }
        return data
    }
}

/// 一次通达信取数的结果。
struct TdxSnapshot: Sendable {
    let quotes: [String: Quote]
    let breadth: MarketBreadth?
}
