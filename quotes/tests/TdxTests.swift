import Foundation
import Testing
@testable import TidemarkCore

// 样本是 2026-12-08 14:23 盘中从通达信行情服务器 180.153.18.170:7709 取到的原始回包（包头加 zlib 压缩的包体），
// 请求的是 880003 平均股价、000001 上证指数、600519 贵州茅台。预期值用按 pytdx 协议写的 Python 脚本独立解出，
// 上证指数和茅台的昨收与同一时刻腾讯接口给的一致（3600.62、1532.88）。
let tdxResponseHex = "b1cb74001c01206300003e0508010f01789c6394676660b4b030303030fec43f47f924e34146d1ab8c3b379ce4656c7a3cf93adbc2b95b194574e70673af609cd03b3dd9f98ef21585c6c015ac7794ef28af60e406510c0c6be63c2b9837f12087d2fe8eaadbcace2079260610100262460310307ccdbf728bce6babfbd62b58fe8476cc9bcbcbb1e5e18def4c5b4e04143189062fef5bb89a71dee5ed671817f43cd6eecf9dba7cb31ac302c566e619ef0fb3ac6e6537649930b9b58e61adf06401062880d8c00eb2c1ccc0c0d4d0b2876ffd2ea1990a6b95d72adf676b9ab19df7fd2ea1751f9819fbaef4fbcf9fc534e11a23c3f673b9aecc9c4c6edc6c8c5e228c4cdee28c8c7e92ac8c3d604319197af800228c5b0e"

func hexData(_ hex: String) -> Data {
    var data = Data()
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        data.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return data
}

let shIndex = TdxIndex(symbol: "x000001", market: 1, code: "000001", name: "上证指数", names: [], pinyin: [])
let moutai = TdxIndex(symbol: "x600519", market: 1, code: "600519", name: "贵州茅台", names: [], pinyin: [])

@Suite struct TdxRequests {
    /// 和录样本时发出、服务器正常回了行情的请求逐字节一致。
    @Test func quoteRequestBytes() {
        let request = TdxProtocol.quoteRequest([TdxIndexes.all[0], shIndex, moutai])
        #expect(request == hexData("0c0120630002210021003e0505000000000000000300013838303030330130303030303101363030353139"))
    }

    /// 只发两个握手包；发第三个服务器会收回行情权限。
    @Test func handshakeIsTwoPackets() {
        #expect(TdxProtocol.handshake == [hexData("0c0218930001030003000d0001"), hexData("0c0218940001030003000d0002")])
    }
}

@Suite struct TdxParsing {
    let raw = hexData(tdxResponseHex)
    let now = beijing("2026-12-08 14:24:00")

    func body() throws -> Data {
        let header = try #require(TdxProtocol.ResponseHeader(raw.prefix(TdxProtocol.headerLength)))
        #expect(header.bodyLength == 264)
        #expect(header.unzippedLength == 271)
        return try #require(TdxProtocol.unzip(raw.dropFirst(TdxProtocol.headerLength), header: header))
    }

    @Test func parsesAveragePrice() throws {
        let quotes = TdxProtocol.quotes(from: try body(), indexes: TdxIndexes.all, now: now)
        #expect(quotes.count == 1)  // 没请求的不要
        let average = try #require(quotes["tdx880003"])
        #expect(average.name == "平均股价")
        #expect(average.price == "22.68")
        #expect(average.previousClose == "21.95")
        #expect(average.change == "0.73")
        #expect(average.changePercent == 3.33)
        #expect(average.direction == .up)
        #expect(average.time == beijing("2026-12-08 14:23:26"))
        #expect(average.low == 21.83)  // 和通达信日线 12-08 的最低价一致
    }

    @Test func parsesEveryRecordInOrder() throws {
        let quotes = TdxProtocol.quotes(from: try body(), indexes: [TdxIndexes.all[0], shIndex, moutai], now: now)
        #expect(quotes.count == 3)
        #expect(quotes["x000001"]?.price == "3638.17")
        #expect(quotes["x000001"]?.previousClose == "3600.62")
        #expect(quotes["x000001"]?.change == "37.55")
        #expect(quotes["x000001"]?.time == nil)  // 指数的这个字段不是时间（13870984），不认
        #expect(quotes["x600519"]?.price == "1512.15")
        #expect(quotes["x600519"]?.previousClose == "1532.88")
        #expect(quotes["x600519"]?.change == "-20.73")
        #expect(quotes["x600519"]?.changePercent == -1.35)
        #expect(quotes["x600519"]?.direction == .down)
    }

    @Test func rejectsBrokenBodies() throws {
        let header = try #require(TdxProtocol.ResponseHeader(raw.prefix(TdxProtocol.headerLength)))
        let zipped = raw.dropFirst(TdxProtocol.headerLength)
        #expect(TdxProtocol.unzip(zipped.dropLast(), header: header) == nil)
        #expect(TdxProtocol.ResponseHeader(raw.prefix(10)) == nil)
        // 截断的包体解析出能解的部分，不越界
        let full = try body()
        #expect(TdxProtocol.quotes(from: full.prefix(40), indexes: TdxIndexes.all, now: now).isEmpty)
        #expect(TdxProtocol.quotes(from: Data([0x01, 0x26, 0x00, 0x00]), indexes: TdxIndexes.all, now: now).isEmpty)
    }

    @Test func uncompressedBodyIsKept() throws {
        let header = try #require(TdxProtocol.ResponseHeader(Data(repeating: 0, count: 12) + Data([3, 0, 3, 0])))
        #expect(TdxProtocol.unzip(Data([1, 2, 3]), header: header) == Data([1, 2, 3]))
    }

    @Test func quoteTime() {
        // 盘中：今天的时分秒
        #expect(TdxProtocol.time(14232633, now: now) == beijing("2026-12-08 14:23:26"))
        // 开盘前拿到的是上个交易日收盘的时间，比现在晚，不认
        #expect(TdxProtocol.time(15000312, now: beijing("2026-12-08 09:00:00")) == nil)
        // 周末不知道是哪天的
        #expect(TdxProtocol.time(15000312, now: beijing("2026-12-12 16:00:00")) == nil)
        // 分、秒超过 59 的不是时间
        #expect(TdxProtocol.time(13870984, now: now) == nil)
        #expect(TdxProtocol.time(14236533, now: now) == nil)
    }
}

@Suite struct TdxSearch {
    @Test func findsAveragePriceByNameCodeAndPinyin() {
        for query in ["A股平均股价", "a股平均", "平均股价", "股价", " 平均 ", "880003", "8800", "pjgj", "PJ", "agpjgj", "tdx880003"] {
            #expect(TdxIndexes.search(query) == [SearchResult(symbol: "tdx880003", name: "平均股价", kind: "通达信指数")], "\(query)")
        }
    }

    @Test func otherQueriesFindNothing() {
        for query in ["", "  ", "茅台", "600519", "gzmt", "000002", "jgj"] {
            #expect(TdxIndexes.search(query).isEmpty, "\(query)")
        }
    }

    @Test func onlyTdxSymbolsAreRouted() {
        #expect(TdxIndexes.contains("tdx880003"))
        #expect(!TdxIndexes.contains("sh880003"))
        #expect(!TdxIndexes.contains("sh000001"))
    }
}
