import Foundation
import Testing
@testable import TidemarkCore

// 需求（用户 2026-12-09）：下拉菜单区分指数和个股，顶上显示市场概况：沪深两市上涨、下跌家数，
// 两市成交额和昨天同一时刻、昨天全天比。平盘家数行情源不给，不显示；北交所分时没有成交额，只算沪深。

@Suite struct WatchGroups {
    @Test func indexesByCode() {
        for symbol in ["sh000001", "sh000300", "sz399001", "sz399006", "bj899050", "tdx880003"] {
            #expect(WatchGroup(symbol: symbol) == .index, "\(symbol)")
        }
    }

    @Test func stocksAndFundsAreSecurities() {
        for symbol in ["sh600519", "sh688981", "sz000001", "sz300017", "bj920819", "sh510300", "sz159915", "sz161725"] {
            #expect(WatchGroup(symbol: symbol) == .security, "\(symbol)")
        }
    }
}

// 样本是 2026-12-09 14:12 从通达信行情服务器 180.153.18.170:7709 取到的原始回包，请求的是上证指数、深证成指。
// 预期值用按 pytdx 协议写的 Python 脚本独立解出：沪市上涨 554、下跌 1757，深市上涨 554、下跌 2338。
// 同一时刻东方财富给的沪深涨跌家数和这里只差几家（取数先后几秒）。
let tdxBreadthHex = "b1cb74001c01206300003e05b900c800789c6394656260340001432efecead3aeb184ff17672bc556b39d6cfcb35e3fcea1b4c0d8722376f67095e73e4e056c6b99daf1631ae59f9d1f4846677cb042986551c73a51b9e3c61ee3cc622c2bab47d4f01c32e91c5fc0c50c0c40007c69696401bf8f8e7ed6962dc5273826552fa9716c6e65d3b79789ad6afdec8bcf0b5e7cd6efee0be335f5f314edcbffb18e38cbfdfdc7e182e5bb7980b68c72295c96bcf313148324f7cff86936183d40621541b40240072b94569"

@Suite struct TdxBreadth {
    func body() throws -> Data {
        let raw = hexData(tdxBreadthHex)
        let header = try #require(TdxProtocol.ResponseHeader(raw.prefix(TdxProtocol.headerLength)))
        return try #require(TdxProtocol.unzip(raw.dropFirst(TdxProtocol.headerLength), header: header))
    }

    /// 和录样本时发出、服务器正常回了行情的请求逐字节一致。
    @Test func requestBytes() {
        #expect(TdxProtocol.breadthRequest() == hexData("0c01206300021a001a003e05050000000000000002000130303030303100333939303031"))
    }

    @Test func sumsBothMarkets() throws {
        #expect(TdxProtocol.breadth(from: try body()) == MarketBreadth(up: 1108, down: 4095))
    }

    /// 自编指数和涨跌家数合在一个请求里：880003（市场 1）排在前面，后面接上证指数（1）、深证成指（0）。
    /// 预期按协议手写：长度 3×7+12=0x21，只数 3，每只市场 1 字节加 6 位代码。
    @Test func combinedRequestBytes() {
        let codes = TdxIndexes.all.map { ($0.market, $0.code) } + TdxProtocol.breadthIndexes
        #expect(TdxProtocol.quoteRequest(codes)
                == hexData("0c0120630002210021003e05050000000000000003000138383030303301303030303031" + "00333939303031"))
    }

    /// 同一个回包里，自编指数的报价和涨跌家数各取各的：没有深证成指的回包解不出涨跌家数，报价照样解。
    @Test func quotesAndBreadthFromSameBody() throws {
        let raw = hexData(tdxResponseHex)  // 880003、上证指数、茅台
        let header = try #require(TdxProtocol.ResponseHeader(raw.prefix(TdxProtocol.headerLength)))
        let body = try #require(TdxProtocol.unzip(raw.dropFirst(TdxProtocol.headerLength), header: header))
        #expect(TdxProtocol.breadth(from: body) == nil)
        #expect(TdxProtocol.quotes(from: body, indexes: TdxIndexes.all, now: beijing("2026-12-08 14:24:00")).count == 1)
        // 只有上证、深证的回包，自编指数一只也没有。
        #expect(TdxProtocol.quotes(from: try self.body(), indexes: TdxIndexes.all).isEmpty)
    }

    @Test func missingMarketIsNil() throws {
        let full = try body()
        // 只剩第一只的记录：只数改成 1，深市缺了，不拿沪市半边充数。
        var one = full
        one[2] = 1
        #expect(TdxProtocol.breadth(from: one) == nil)
        #expect(TdxProtocol.breadth(from: full.prefix(30)) == nil)
        #expect(TdxProtocol.breadth(from: Data()) == nil)
    }
}

@Suite struct TencentTurnover {
    @Test func quoteCarriesAmountInYuan() {
        // 样本第 37 项是 242306（万元）。
        #expect(TencentQuotes.parse(quoteSample)["sz300017"]?.amount == 2_423_060_000)
    }

    @Test func parsesFiveDayMinutes() {
        let json = #"""
        {"code":0,"data":{"sh000001":{"data":[
          {"date":"20261209","data":["0930 3630.07 4134536 5650289833.00","0931 3633.47 19321667 27395383844.40"]},
          {"date":"20261208","data":["0930 3600.10 3423578 4590057332.40","1500 3639.59 463646977 743141960268.50"]}
        ]}}}
        """#
        let days = TencentMinutes.parseFiveDay(Data(json.utf8), symbol: "sh000001")
        #expect(days.map(\.date) == ["20261209", "20261208"])
        #expect(days[0].amount(atOrBefore: 931) == 27_395_383_844.40)
        #expect(days[1].total == 743_141_960_268.50)
        #expect(TencentMinutes.parseFiveDay(Data(json.utf8), symbol: "sz399001").isEmpty)
    }

    @Test func beijingMinutesWithoutAmountAreEmpty() {
        let json = #"{"data":{"bj899050":{"data":[{"date":"20261209","data":["0930 821.35 107156"]}]}}}"#
        let days = TencentMinutes.parseFiveDay(Data(json.utf8), symbol: "bj899050")
        #expect(days.count == 1)
        #expect(days[0].total == nil)
    }
}

@Suite struct TurnoverComparisons {
    func day(_ date: String, _ points: [(Int, Double)]) -> TurnoverDay {
        TurnoverDay(date: date, minutes: points.map { (minute: $0.0, amount: $0.1) })
    }

    // 两个市场各三天，单位亿元。
    var history: [[TurnoverDay]] {
        [
            [day("20261209", [(930, 50), (1410, 5661)]),
             day("20261208", [(930, 46), (1130, 4000), (1300, 4050), (1410, 6189), (1500, 7431)]),
             day("20261204", [(930, 40), (1410, 6000), (1500, 7000)])],
            [day("20261209", [(930, 60), (1410, 6122)]),
             day("20261208", [(930, 55), (1130, 4500), (1300, 4560), (1410, 6789), (1500, 8146)]),
             day("20261204", [(930, 50), (1410, 6500), (1500, 7600)])],
        ].map { $0.map { TurnoverDay(date: $0.date, minutes: $0.minutes.map { (minute: $0.minute, amount: $0.amount * 1e8) }) } }
    }

    @Test func sameMinuteYesterday() {
        let result = MarketTurnover.compare(at: beijing("2026-12-09 14:10:30"), history: history)
        #expect(result == TurnoverComparison(previousSameTime: (6189 + 6789) * 1e8, previousTotal: (7431 + 8146) * 1e8, wholeDay: false))
    }

    @Test func lunchBreakUsesMorningClose() {
        let result = MarketTurnover.compare(at: beijing("2026-12-09 12:15:00"), history: history)
        #expect(result?.previousSameTime == (4000 + 4500) * 1e8)
    }

    @Test func afterCloseComparesWholeDay() {
        let result = MarketTurnover.compare(at: beijing("2026-12-09 15:00:03"), history: history)
        #expect(result?.previousSameTime == (7431 + 8146) * 1e8)
        #expect(result?.wholeDay == true)
    }

    /// 周一和上周五比，不是和周日比。
    @Test func previousTradingDaySkipsWeekend() {
        let result = MarketTurnover.compare(at: beijing("2026-12-07 14:10:00"), history: history)
        #expect(result?.previousSameTime == (6000 + 6500) * 1e8)
    }

    @Test func cannotCompareBeforeOpenOrWithoutHistory() {
        #expect(MarketTurnover.compare(at: beijing("2026-12-09 09:20:00"), history: history) == nil)
        #expect(MarketTurnover.compare(at: beijing("2026-12-04 14:10:00"), history: history) == nil)
        #expect(MarketTurnover.compare(at: beijing("2026-12-09 14:10:00"), history: [history[0]]) == nil)
    }

    /// 开盘前比不出来，但缓存里有上一个交易日，不该重取；缓存里真缺那天才重取。
    @Test func previousDayPresenceDecidesRefetch() {
        #expect(MarketTurnover.hasPreviousDay(before: beijing("2026-12-09 09:26:00"), in: history))
        #expect(MarketTurnover.compare(at: beijing("2026-12-09 09:26:00"), history: history) == nil)
        #expect(!MarketTurnover.hasPreviousDay(before: beijing("2026-12-04 14:10:00"), in: history))
        // 只有当天的分时（上一个交易日没给）。
        let todayOnly = history.map { [$0[0]] }
        #expect(!MarketTurnover.hasPreviousDay(before: beijing("2026-12-09 14:10:00"), in: todayOnly))
        // 上一天在、但没有成交额（像北证分时那样）也算缺。
        let noAmount = history.map { [$0[0], TurnoverDay(date: "20261208", minutes: [])] }
        #expect(!MarketTurnover.hasPreviousDay(before: beijing("2026-12-09 14:10:00"), in: noAmount))
    }

    @Test func currentNeedsBothMarkets() {
        func quote(_ symbol: String, _ amount: Double?, _ time: String) -> Quote {
            Quote(symbol: symbol, name: symbol, price: "1", previousClose: "1", change: "0", changePercent: 0,
                  time: beijing(time), amount: amount)
        }
        let both = ["sh000001": quote("sh000001", 5661e8, "2026-12-09 14:10:30"),
                    "sz399001": quote("sz399001", 6122e8, "2026-12-09 14:10:27")]
        let current = MarketTurnover.current(both)
        #expect(current?.amount == 11783e8)
        #expect(current?.time == beijing("2026-12-09 14:10:27"))
        #expect(MarketTurnover.current(["sh000001": both["sh000001"]!]) == nil)
        #expect(MarketTurnover.current(["sh000001": both["sh000001"]!,
                                        "sz399001": quote("sz399001", nil, "2026-12-09 14:10:27")]) == nil)
    }

    @Test func mergeKeepsLastGoodParts() {
        let old = MarketOverview(breadth: MarketBreadth(up: 1, down: 2), turnover: 3, comparison: nil)
        let fresh = MarketOverview(breadth: nil, turnover: 4, comparison: nil)
        #expect(old.merging(fresh) == MarketOverview(breadth: MarketBreadth(up: 1, down: 2), turnover: 4, comparison: nil))
    }
}

@Suite struct TurnoverFormat {
    @Test func amounts() {
        #expect(TickerFormat.turnover(11783e8) == "1.18万亿")
        #expect(TickerFormat.turnover(5661e8) == "5661亿")
        #expect(TickerFormat.turnover(9999.6e8) == "1.00万亿")
    }

    @Test func changes() {
        #expect(TickerFormat.turnoverChange(now: 11783e8, previous: 12978e8) == "缩量 1195亿")
        #expect(TickerFormat.turnoverChange(now: 12100e8, previous: 11000e8) == "放量 1100亿")
        #expect(TickerFormat.turnoverChange(now: 11000.4e8, previous: 11000e8) == "持平")
    }

    // 用户 2026-12-09：缩量加金额用绿色，放量加金额用红色。放量按涨、缩量按跌交给配色，红涨绿跌下就是这两个颜色。
    @Test func trendsColorLikeUpAndDown() {
        #expect(TickerFormat.turnoverTrend(now: 12100e8, previous: 11000e8) == .up)
        #expect(TickerFormat.turnoverTrend(now: 11783e8, previous: 12978e8) == .down)
        #expect(TickerFormat.turnoverTrend(now: 11000.4e8, previous: 11000e8) == .flat)
        #expect(TickerFormat.tint(TickerFormat.turnoverTrend(now: 12100e8, previous: 11000e8), style: .redUp) == .red)
        #expect(TickerFormat.tint(TickerFormat.turnoverTrend(now: 11783e8, previous: 12978e8), style: .redUp) == .green)
    }
}
