import CTidemarkStructure
import Foundation

enum RustStructure {
    struct Level: Encodable {
        var bars: [Bar] = []
        let gaps: [BarGap]
        var error: String?
    }

    struct Input: Encodable {
        let symbol: String
        let name: String
        let precision: Int
        let computedAt: String
        let marketTime: String
        let levels: [String: Level]
        let rights: Rights?
        let rightsError: String?
    }

    private struct Preparation: Encodable {
        let period: Period
        let archiveSymbol: String?
        let bars: [Bar]
        let marketTime: String
    }

    struct Live: Encodable {
        let period: Period
        let bars: [Bar]
        let calcFrom: String?
        let tail: [Bar]
        let rights: Rights?
    }

    struct DailyLink: Encodable {
        let day: String
        let previousClose: Double
        let precision: Int
        var bars: [Bar]
        let rights: Rights?
        let minuteDays: Set<String>
    }

    struct ThreeDayLow: Encodable {
        let day: String
        let low: Double
        let precision: Int
        let bars: [Bar]
        let rights: Rights?
    }

    private struct Prepared: Decodable { let bars: [Bar] }
    private struct NewLow: Decodable { let newLow: Bool }
    private struct Failure: Decodable { let error: String }

    static func prepare(_ bars: [Bar], period: Period, marketTime: String,
                        archiveSymbol: String? = nil) throws -> [Bar] {
        guard !bars.isEmpty else { return [] }
        let input = Preparation(period: period, archiveSymbol: archiveSymbol, bars: bars, marketTime: marketTime)
        let data = try call(tidemark_bars_prepare, input: input)
        return try JSONDecoder().decode(Prepared.self, from: data).bars
    }

    static func compute(_ input: Input) throws -> Data { try call(tidemark_structure_compute, input: input) }

    static func live(_ input: Live) throws -> Data { try call(tidemark_structure_live, input: input) }

    struct MinuteTail: Decodable {
        let bars: [Bar]
        let boundary: String?
        let changed: Bool
        let refetch: Bool
    }

    static func minuteTail(_ bars: [Bar], period: Period, quote: Quote, requested: String?,
                           fetched: Bool = false) throws -> MinuteTail {
        struct Input: Encodable {
            let period: Period
            let bars: [Bar]
            let time: String?
            let price: Double?
            let volume: Double?
            let requested: String?
            let fetched: Bool
        }
        let time = quote.time.map { MarketTime.format($0, as: "yyyy-MM-dd'T'HH:mm:ss", in: MarketTime.shanghai) }
        let price = Double(quote.price).flatMap { $0.isFinite ? $0 : nil }
        let input = Input(period: period, bars: bars, time: time, price: price,
                          volume: quote.volume, requested: requested, fetched: fetched)
        return try JSONDecoder().decode(MinuteTail.self, from: call(tidemark_bars_minute_tail, input: input))
    }

    static func dailyConnects(_ input: DailyLink) throws -> Bool {
        struct Result: Decodable { let connected: Bool }
        return try JSONDecoder().decode(Result.self, from: call(tidemark_bars_daily_connects, input: input)).connected
    }

    static func threeDayLow(_ input: ThreeDayLow) throws -> Bool {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(NewLow.self, from: call(tidemark_bars_three_day_low, input: input)).newLow
    }

    private static func call<T: Encodable>(
        _ function: (UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?,
        input: T
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let text = String(decoding: try encoder.encode(input), as: UTF8.self)
        guard let output = text.withCString(function) else { throw StructureError("Rust 没有返回结构数据") }
        defer { tidemark_structure_free(output) }
        let data = Data(bytes: output, count: strlen(output))
        if let failure = try? JSONDecoder().decode(Failure.self, from: data) {
            throw StructureError(failure.error)
        }
        return data
    }
}
