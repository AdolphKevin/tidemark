import Foundation

struct MarketHTTP {
    let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        session = URLSession(configuration: config)
    }

    func headers(_ url: URL, source: String) async throws -> HTTPURLResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        let response = try await fetch(request, source: source, status: [200], limit: 0)
        return response.response
    }

    func fetch(_ request: URLRequest, source: String, status: Set<Int> = [200], limit: Int = 4_000_000)
        async throws -> (data: Data, response: HTTPURLResponse) {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                bytes.task.cancel()
                throw StructureError("\(source)没有返回 HTTP 响应")
            }
            guard status.contains(http.statusCode) else {
                bytes.task.cancel()
                throw StructureError("\(source)返回 HTTP \(http.statusCode)")
            }
            if limit == 0 { return (Data(), http) }

            var data = Data()
            if http.expectedContentLength >= 0 {
                guard http.expectedContentLength <= limit else {
                    bytes.task.cancel()
                    throw StructureError("\(source)返回的数据过大")
                }
                data.reserveCapacity(Int(http.expectedContentLength))
            }
            for try await byte in bytes {
                guard data.count < limit else {
                    bytes.task.cancel()
                    throw StructureError("\(source)返回的数据过大")
                }
                data.append(byte)
            }
            return (data, http)
        } catch let error as URLError {
            if Task.isCancelled { throw CancellationError() }
            throw StructureError("\(source)网络请求失败（\(error.code.rawValue)）")
        }
    }
}
