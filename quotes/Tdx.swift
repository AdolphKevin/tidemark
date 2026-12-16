import Foundation

/// 腾讯没有、只有通达信行情服务器给的通达信自编指数。自选里用 `tdx` 前缀加代码表示，如 tdx880003。
public struct TdxIndex: Hashable, Sendable {
    public let symbol: String
    /// 通达信的市场编号：0 深圳，1 上海。通达信把自编指数放在上海市场下。
    public let market: UInt8
    public let code: String
    public let name: String
    /// 搜索时能匹配的名称（包含即可）和拼音首字母（从头匹配）。
    let names: [String]
    let pinyin: [String]
}

public enum TdxIndexes {
    public static let all = [
        TdxIndex(symbol: "tdx880003", market: 1, code: "880003", name: "平均股价",
                 names: ["平均股价", "A股平均股价"], pinyin: ["pjgj", "agpjgj"]),
    ]

    public static let kind = "通达信指数"

    public static func index(for symbol: String) -> TdxIndex? {
        all.first { $0.symbol == symbol }
    }

    public static func contains(_ symbol: String) -> Bool {
        index(for: symbol) != nil
    }

    /// 按名称、代码、拼音首字母搜本地的通达信指数，腾讯搜索搜不到它们。
    public static func search(_ query: String) -> [SearchResult] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return all.filter { index in
            index.names.contains { $0.lowercased().contains(q) }
                || index.code.hasPrefix(q)
                || index.symbol.hasPrefix(q)
                || index.pinyin.contains { $0.hasPrefix(q) }
        }
        .map { SearchResult(symbol: $0.symbol, name: $0.name, kind: kind) }
    }
}

/// 通达信行情服务器（TCP 7709）协议的握手、回包和实时报价。
///
/// 每条连接先发两个握手包，再发行情请求；每个回包是 16 字节包头加包体，
/// 包头第 12、14 字节起分别是压缩后和压缩前的包体长度（小端 UInt16），两者不等时包体是 zlib 压缩的。
/// 握手只发两个包：再多发 pytdx 的第三个握手包，服务器会收回行情权限，行情和 K 线都返回空。
public enum TdxProtocol {
    public static let handshake: [Data] = [
        Data([0x0c, 0x02, 0x18, 0x93, 0x00, 0x01, 0x03, 0x00, 0x03, 0x00, 0x0d, 0x00, 0x01]),
        Data([0x0c, 0x02, 0x18, 0x94, 0x00, 0x01, 0x03, 0x00, 0x03, 0x00, 0x0d, 0x00, 0x02]),
    ]

    public static let headerLength = 16

    public struct ResponseHeader: Equatable, Sendable {
        public let bodyLength: Int
        public let unzippedLength: Int

        public init?(_ data: Data) {
            guard data.count >= TdxProtocol.headerLength else { return nil }
            let bytes = [UInt8](data.prefix(TdxProtocol.headerLength))
            bodyLength = Int(bytes[12]) | Int(bytes[13]) << 8
            unzippedLength = Int(bytes[14]) | Int(bytes[15]) << 8
        }
    }

    /// 行情请求：命令 0x053e，后面是只数和每只的市场（1 字节）加 6 位代码。
    public static func quoteRequest(_ indexes: [TdxIndex]) -> Data {
        quoteRequest(indexes.map { ($0.market, $0.code) })
    }

    public static func quoteRequest(_ codes: [(market: UInt8, code: String)]) -> Data {
        let length = UInt16(codes.count * 7 + 12)
        var data = Data([0x0c, 0x01, 0x20, 0x63, 0x00, 0x02])
        data.append(littleEndian: length)
        data.append(littleEndian: length)
        data.append(contentsOf: [0x3e, 0x05, 0x05, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        data.append(littleEndian: UInt16(codes.count))
        for (market, code) in codes {
            data.append(market)
            data.append(contentsOf: Array(code.utf8.prefix(6)))
        }
        return data
    }

    /// 还原包体。压缩的包体是 zlib 格式：去掉 2 字节头和 4 字节校验，中间是系统能解的 DEFLATE。
    public static func unzip(_ body: Data, header: ResponseHeader) -> Data? {
        guard body.count == header.bodyLength else { return nil }
        guard header.bodyLength != header.unzippedLength else { return body }
        guard body.count > 6,
              let inflated = try? (Data(body.dropFirst(2).dropLast(4)) as NSData).decompressed(using: .zlib) as Data,
              inflated.count == header.unzippedLength
        else { return nil }
        return inflated
    }

    /// 解析行情回包，按请求的指数换成 Quote。价格以分为单位，回包里没有名称，名称用目录里的。
    public static func quotes(from body: Data, indexes: [TdxIndex], now: Date = Date()) -> [String: Quote] {
        var reader = Reader(bytes: [UInt8](body), position: 2)
        guard let count = reader.uint16() else { return [:] }
        var quotes: [String: Quote] = [:]
        for _ in 0..<count {
            guard let record = reader.record() else { break }
            guard let index = indexes.first(where: { $0.market == record.market && $0.code == record.code }) else { continue }
            let previous = record.price + record.closeDiff
            let percent = previous > 0 ? (Double(record.price - previous) / Double(previous) * 10000).rounded() / 100 : 0
            quotes[index.symbol] = Quote(
                symbol: index.symbol,
                name: index.name,
                price: cents(record.price),
                previousClose: cents(previous),
                change: cents(record.price - previous),
                changePercent: percent,
                time: time(record.serverTime, now: now),
                low: Double(record.price + record.lowDiff) / 100
            )
        }
        return quotes
    }

    /// 沪深两市全部 A 股的涨跌家数：通达信在上证指数（市场 1）、深证成指（市场 0）的行情里，
    /// 把沪市、深市的上涨家数放在买一量、下跌家数放在卖一量的位置。回包里没有平盘家数。
    public static let breadthIndexes: [(market: UInt8, code: String)] = [(1, "000001"), (0, "399001")]

    public static func breadthRequest() -> Data {
        quoteRequest(breadthIndexes)
    }

    /// 解析涨跌家数回包，两市相加；任何一个市场缺了就是 nil，不拿半边的数充数。
    public static func breadth(from body: Data) -> MarketBreadth? {
        var reader = Reader(bytes: [UInt8](body), position: 2)
        guard let count = reader.uint16() else { return nil }
        var found: [String: Record] = [:]
        for _ in 0..<count {
            guard let record = reader.record() else { break }
            found["\(record.market)\(record.code)"] = record
        }
        let records = breadthIndexes.compactMap { found["\($0.market)\($0.code)"] }
        guard records.count == breadthIndexes.count, records.allSatisfy({ $0.bidVolume >= 0 && $0.askVolume >= 0 }) else { return nil }
        return MarketBreadth(up: records.map(\.bidVolume).reduce(0, +), down: records.map(\.askVolume).reduce(0, +))
    }

    private static func cents(_ value: Int) -> String {
        String(format: "%.2f", Double(value) / 100)
    }

    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }()

    /// 回包里的行情时间是北京时间「时分秒百分秒」（如 14230233 是 14:23:02.33），不带日期。
    /// 日期按今天算；周末、开盘前（拿到的是上个交易日的时间，会晚于现在）和看不懂的值给 nil。
    static func time(_ raw: Int, now: Date) -> Date? {
        let hour = raw / 1_000_000, minute = raw / 10_000 % 100, second = raw / 100 % 100
        guard raw >= 0, hour < 24, minute < 60, second < 60,
              (2...6).contains(calendar.component(.weekday, from: now))
        else { return nil }
        let date = calendar.startOfDay(for: now).addingTimeInterval(TimeInterval(hour * 3600 + minute * 60 + second))
        return date <= now.addingTimeInterval(60) ? date : nil
    }

    fileprivate struct Record {
        let market: UInt8
        let code: String
        let price: Int
        let closeDiff: Int
        let lowDiff: Int
        let serverTime: Int
        /// 买一量、卖一量。指数的这两个位置是上涨、下跌家数。
        let bidVolume: Int
        let askVolume: Int
    }

    struct Reader {
        let bytes: [UInt8]
        var position: Int

        mutating func skip(_ count: Int) -> Bool {
            guard position + count <= bytes.count else { return false }
            position += count
            return true
        }

        mutating func uint16() -> Int? {
            guard position + 2 <= bytes.count else { return nil }
            defer { position += 2 }
            return Int(bytes[position]) | Int(bytes[position + 1]) << 8
        }

        mutating func uint32() -> UInt32? {
            guard let low = uint16(), let high = uint16() else { return nil }
            return UInt32(low) | UInt32(high) << 16
        }

        /// 变长有符号整数：首字节低 6 位是数值、0x40 是负号；最高位为 1 表示后面还有字节，每字节再给 7 位。
        mutating func varint() -> Int? {
            guard position < bytes.count else { return nil }
            var byte = bytes[position]
            let negative = byte & 0x40 != 0
            var value = Int(byte & 0x3f)
            var shift = 6
            while byte & 0x80 != 0 {
                position += 1
                guard position < bytes.count, shift < 60 else { return nil }
                byte = bytes[position]
                value += Int(byte & 0x7f) << shift
                shift += 7
            }
            position += 1
            return negative ? -value : value
        }

        mutating func varints(_ count: Int) -> [Int]? {
            var values: [Int] = []
            for _ in 0..<count {
                guard let value = varint() else { return nil }
                values.append(value)
            }
            return values
        }

        /// 一只的记录：市场、代码、2 字节未用，现价、昨收/开/高/低与现价的差、行情时间等 9 个变长数，
        /// 4 字节成交额，4 个变长数，五档买卖 20 个变长数，2 字节，4 个变长数，最后 4 字节。只取用得到的几项。
        fileprivate mutating func record() -> Record? {
            guard position + 9 <= bytes.count else { return nil }
            let market = bytes[position]
            let code = String(decoding: bytes[(position + 1)..<(position + 7)], as: UTF8.self)
            position += 9
            // 五档按档排：每档依次是买价、卖价、买量、卖量。
            guard let head = varints(9), skip(4),
                  varints(4) != nil, let levels = varints(20), skip(2),
                  varints(4) != nil, skip(4)
            else { return nil }
            return Record(market: market, code: code, price: head[0], closeDiff: head[1], lowDiff: head[4], serverTime: head[5],
                          bidVolume: levels[2], askVolume: levels[3])
        }
    }
}

extension Data {
    mutating func append(littleEndian value: UInt16) {
        append(UInt8(value & 0xff))
        append(UInt8(value >> 8))
    }
}
