import Foundation
import Testing
@testable import TidemarkCore

// 样本是 2026-12-07 收盘后从 qt.gtimg.cn 和 smartbox.gtimg.cn 取到的原始返回。
let quoteSample = #"""
v_sh510300="1~沪深300ETF华泰柏瑞~510300~4.063~4.080~4.063~23873435~16311267~7562168~4.062~8954~4.061~13323~4.060~8779~4.059~2351~4.058~1079~4.063~1159~4.064~5959~4.065~3646~4.066~3205~4.067~930~~20261207161439~-0.017~-0.42~4.084~4.045~4.063/23873435/9715514941~23873435~971551~4.12~~~4.084~4.045~0.96~2353.87~2353.87~0.00~4.488~3.672~1.14~19587~4.070~~~~~~971551.4941~252.4748~6214~   A~ETF~-12.25~-2.87~~~~5.095~3.952~0.99~-1.62~-11.98~57934387700~57934387700~39.66~-13.13~57934387700~-0.17~4.0699~-11.19~0.02~4.0814~CNY~0~___D__F__N~4.072~-6362~";
v_sz300017="51~网宿科技~300017~17.27~16.81~16.91~1388360~716530~671829~17.27~2046~17.26~548~17.25~434~17.24~74~17.23~86~17.28~3019~17.29~213~17.30~1143~17.31~345~17.32~756~~20261207161451~0.46~2.74~17.93~16.88~17.27/1388360/2423058165~1388360~242306~5.87~56.66~~17.93~16.88~6.25~408.69~431.00~4.19~20.17~13.45~0.81~-2288~17.45~56.00~53.91~~~2.45~242305.8165~89.4586~518~ A A~GP-A-CYB~74.09~7.74~1.91~7.40~6.23~23.77~9.33~21.62~7.74~10.35~2366469603~2495684777~-26.41~-0.86~2366469603~~~73.92~-0.17~~CNY~0~~17.33~-596~";
"""#

let searchSample = #"""
v_hint="sh~688981~中芯国际~zxgj~GP-A-KCB^hk~00981~中芯国际~zxgj~GP^hk~13132~中芯法巴七三购A~zxfbqsga~QZ"
"""#

func beijing(_ text: String) -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "Asia/Shanghai")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f.date(from: text)!
}

@Suite struct QuoteRequests {
    /// 一次请求的代码太多，接口会直接断开（实测 800 只就失败），所以每 100 只拆成一个请求。
    @Test func largeWatchlistIsSplitIntoBatches() {
        let symbols = (0..<250).map { String(format: "sh%06d", 600000 + $0) }
        let urls = TencentQuotes.urls(for: symbols)
        #expect(urls.count == 3)
        #expect(urls[0].absoluteString == "https://qt.gtimg.cn/q=" + symbols[0..<100].joined(separator: ","))
        #expect(urls[2].absoluteString == "https://qt.gtimg.cn/q=" + symbols[200..<250].joined(separator: ","))
    }

    @Test func smallWatchlistIsOneRequest() {
        #expect(TencentQuotes.urls(for: ["sh000001", "sz399001"]).map(\.absoluteString) == ["https://qt.gtimg.cn/q=sh000001,sz399001"])
        #expect(TencentQuotes.urls(for: []).isEmpty)
    }
}

@Suite struct QuoteParsing {
    @Test func parsesEveryRecordWithExchangePrecision() {
        let quotes = TencentQuotes.parse(quoteSample)
        #expect(quotes.count == 2)

        let etf = quotes["sh510300"]
        #expect(etf?.name == "沪深300ETF华泰柏瑞")
        #expect(etf?.price == "4.063")
        #expect(etf?.previousClose == "4.080")
        #expect(etf?.change == "-0.017")
        #expect(etf?.changePercent == -0.42)
        #expect(etf?.time == beijing("2026-12-07 16:14:39"))
        #expect(etf?.direction == .down)
        #expect(etf?.low == 4.045)

        let stock = quotes["sz300017"]
        #expect(stock?.name == "网宿科技")
        #expect(stock?.price == "17.27")
        #expect(stock?.change == "0.46")
        #expect(stock?.changePercent == 2.74)
        #expect(stock?.direction == .up)
        #expect(stock?.low == 16.88)
    }

    @Test func decodesGB18030Bytes() throws {
        let cf = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        let bytes = try #require(quoteSample.data(using: encoding))
        #expect(bytes != Data(quoteSample.utf8))
        #expect(TencentQuotes.decode(bytes) == quoteSample)
    }

    @Test func skipsOtherMarketsAndBrokenRecords() {
        let text = #"""
        v_hk00700="100~腾讯控股~00700~400.00";
        v_sh600000="1~浦发银行~600000~";
        v_pv_none_match="1";
        """#
        #expect(TencentQuotes.parse(text).isEmpty)
    }

    @Test func zeroPriceMeansNoPrice() {
        let suspended = Quote(symbol: "sz000001", name: "平安银行", price: "0.00", previousClose: "11.20",
                              change: "0.00", changePercent: 0, time: nil)
        #expect(!suspended.hasPrice)
        #expect(suspended.direction == .flat)
        #expect(TickerFormat.priceAndPercent(suspended) == "--")
        #expect(TickerFormat.priceAndPercent(nil) == "--")
    }
}

@Suite struct SearchParsing {
    @Test func keepsOnlyShanghaiShenzhenBeijing() {
        let results = TencentSearch.parse(searchSample)
        #expect(results == [SearchResult(symbol: "sh688981", name: "中芯国际", kind: "股票")])
    }

    @Test func noResult() {
        #expect(TencentSearch.parse(#"v_hint="N";"#).isEmpty)
        #expect(TencentSearch.parse("").isEmpty)
    }

    @Test func labelsKinds() {
        let text = #"""
        v_hint="sh~000001~上证指数~szzs~ZS^sh~510300~沪深300ETF华泰柏瑞~hs300etfhtbr~ETF^sz~300017~网宿科技~wskj~GP-A-CYB^sz~000920~沃顿科技~wdkj~GP-A^jj~000920~易方达财富快线货币C~yfdcfkxhbc~KJ-HB^bj~920819~颖泰生物~ytsw~GP-A"
        """#
        let results = TencentSearch.parse(text)
        #expect(results.map(\.symbol) == ["sh000001", "sh510300", "sz300017", "sz000920", "bj920819"])
        // 种类只分股票、指数、基金这些；创业板、科创板、北交所由代码判断，画成标记
        #expect(results.map(\.kind) == ["指数", "ETF", "股票", "股票", "股票"])
    }
}

@Suite struct ListingBoards {
    @Test func stocksByCodePrefix() {
        let cases: [(String, ListingBoard)] = [
            ("sh600519", .main), ("sh601318", .main), ("sh603259", .main), ("sh605499", .main),
            ("sz000001", .main), ("sz001979", .main), ("sz002463", .main), ("sz003816", .main),
            ("sz300017", .chiNext), ("sz301269", .chiNext), ("SZ300750", .chiNext),
            ("sh688981", .star), ("sh689009", .star),
            ("bj920819", .beijing), ("bj430047", .beijing), ("bj835185", .beijing),
        ]
        for (symbol, board) in cases {
            #expect(ListingBoard(symbol: symbol) == board, "\(symbol)")
        }
    }

    /// 指数、ETF、LOF、B 股、通达信自编指数没有板块；sh588 开头的是科创板 ETF，不是科创板股票。
    @Test func nonStocksHaveNoBoard() {
        for symbol in ["sh000001", "sz399006", "bj899050", "sh510300", "sh588000", "sz159915", "sz161725",
                       "sh900901", "sz200002", "tdx880003", "sh60051", "shabcdef"] {
            #expect(ListingBoard(symbol: symbol) == nil, "\(symbol)")
        }
    }

    @Test func onlyNonMainBoardsHaveMarks() {
        #expect(ListingBoard.main.mark == nil)
        #expect(ListingBoard.chiNext.mark == "创")
        #expect(ListingBoard.star.mark == "科")
        #expect(ListingBoard.beijing.mark == "北")
    }
}

@Suite struct Formatting {
    @Test func percentKeepsSignAndTwoDecimals() {
        #expect(TickerFormat.percent(1.31) == "+1.31%")
        #expect(TickerFormat.percent(-0.5) == "-0.50%")
        #expect(TickerFormat.percent(0) == "0.00%")
        #expect(TickerFormat.percent(-0.004) == "0.00%")
    }

    @Test func menuBarNumbers() {
        let quote = Quote(symbol: "sz300017", name: "网宿科技", price: "17.27", previousClose: "16.81",
                          change: "0.46", changePercent: 2.74, time: nil)
        #expect(TickerFormat.priceAndPercent(quote) == "17.27 +2.74%")
        #expect(TickerFormat.signedChange("0.46") == "+0.46")
        #expect(TickerFormat.signedChange("-0.017") == "-0.017")
        #expect(TickerFormat.signedChange("0.00") == "0.00")
    }

    @Test func shortNames() {
        #expect(TickerFormat.displayName("上证指数", style: .short) == "上证")
        #expect(TickerFormat.displayName("*ST金科", style: .short) == "*ST金")
        #expect(TickerFormat.displayName("ST华微", style: .short) == "ST华")
        #expect(TickerFormat.displayName("上证指数", style: .full) == "上证指数")
        #expect(TickerFormat.displayName("上证指数", style: .hidden) == "")
    }

    @Test func colorConventions() {
        #expect(TickerFormat.tint(.up, style: .redUp) == .red)
        #expect(TickerFormat.tint(.down, style: .redUp) == .green)
        #expect(TickerFormat.tint(.up, style: .greenUp) == .green)
        #expect(TickerFormat.tint(.down, style: .greenUp) == .red)
        #expect(TickerFormat.tint(.up, style: .none) == nil)
        #expect(TickerFormat.tint(.flat, style: .redUp) == nil)
        // 低调配色沿用红涨绿跌，只是颜色更暗；低调灰不分涨跌。
        #expect(TickerFormat.tint(.up, style: .subtle) == .red)
        #expect(TickerFormat.tint(.down, style: .subtle) == .green)
        #expect(TickerFormat.tint(.flat, style: .subtle) == nil)
        #expect(TickerFormat.tint(.up, style: .subtleMono) == nil)
        #expect(TickerFormat.tint(.down, style: .subtleMono) == nil)
    }
}

// 菜单栏按自选列表顺序显示勾选了「显示在菜单栏」的几只；排序操作要让菜单栏上的顺序看得见地变化。
@Suite struct WatchlistOrdering {
    // 和使用者当前的自选一致：深证、创业不在菜单栏，夹在上证和兴森之间。
    let list = [
        Security(symbol: "sh000001", name: "上证指数", showInMenuBar: true),
        Security(symbol: "sz399001", name: "深证成指", showInMenuBar: false),
        Security(symbol: "sz399006", name: "创业板指", showInMenuBar: false),
        Security(symbol: "sz002436", name: "兴森科技", showInMenuBar: true),
        Security(symbol: "sh600186", name: "莲花控股", showInMenuBar: true),
        Security(symbol: "sz300017", name: "网宿科技", showInMenuBar: true),
    ]

    func menuBar(_ list: [Security]) -> [String] {
        list.filter(\.showInMenuBar).map(\.name)
    }

    @Test func leftShiftSkipsHiddenAndChangesMenuBar() {
        let moved = list.shiftedInMenuBar("sz002436", by: -1)
        #expect(menuBar(moved) == ["兴森科技", "上证指数", "莲花控股", "网宿科技"])
        #expect(moved.map(\.name) == ["兴森科技", "深证成指", "创业板指", "上证指数", "莲花控股", "网宿科技"])
    }

    @Test func rightShift() {
        let moved = list.shiftedInMenuBar("sh000001", by: 1)
        #expect(menuBar(moved) == ["兴森科技", "上证指数", "莲花控股", "网宿科技"])
    }

    @Test func shiftAtEdgesOrHiddenDoesNothing() {
        #expect(list.shiftedInMenuBar("sh000001", by: -1) == list)
        #expect(list.shiftedInMenuBar("sz300017", by: 1) == list)
        #expect(list.shiftedInMenuBar("sz399001", by: -1) == list)
        #expect(list.shiftedInMenuBar("nope", by: 1) == list)
    }

    // 下拉菜单「未分组」一节里的上移、下移只和这一节里的票换位置。
    @Test func shiftAmongSectionMembers() {
        let members: Set<String> = ["sz399001", "sh600186", "sz300017"]
        #expect(list.shifted("sh600186", by: -1, among: members).map(\.name)
                == ["上证指数", "莲花控股", "创业板指", "兴森科技", "深证成指", "网宿科技"])
        #expect(list.shifted("sz399001", by: -1, among: members) == list)
        #expect(list.shifted("sz300017", by: 1, among: members) == list)
        #expect(list.shifted("sh000001", by: 1, among: members) == list)
    }

    // 需求（用户 2026-12-10）：添加自选后默认显示在下拉菜单。
    @Test func addedSecurityIsNotShownInMenuBar() {
        let added = list.adding(SearchResult(symbol: "sh600519", name: "贵州茅台", kind: "股票"))
        #expect(added.last == Security(symbol: "sh600519", name: "贵州茅台", showInMenuBar: false, showInMenu: true))
        #expect(menuBar(added) == menuBar(list))
        #expect(added.count == list.count + 1)
    }

    @Test func addingExistingSecurityChangesNothing() {
        #expect(list.adding(SearchResult(symbol: "sz002436", name: "兴森科技", kind: "股票")) == list)
    }

    @Test func moveToFrontIsLeftmostInMenuBar() {
        let moved = list.movedToFront("sz300017")
        #expect(menuBar(moved) == ["网宿科技", "上证指数", "兴森科技", "莲花控股"])
        #expect(list.movedToFront("sh000001") == list)
    }
}

// 交易时段按需求定为北京时间工作日 9:25–11:30、13:00–15:00，时段内每 3 秒刷新，时段外不刷新。
// 2026-12-07 是周一，12-11 是周五，12-12、12-13 是周末，12-14 是周一。
@Suite struct TradingHours {
    @Test(arguments: [
        ("2026-12-07 09:24:59", false),
        ("2026-12-07 09:25:00", true),
        ("2026-12-07 10:00:00", true),
        ("2026-12-07 11:30:00", true),
        ("2026-12-07 11:30:01", false),
        ("2026-12-07 12:59:59", false),
        ("2026-12-07 13:00:00", true),
        ("2026-12-07 15:00:00", true),
        ("2026-12-07 15:00:01", false),
        ("2026-12-12 10:00:00", false),  // 周六
        ("2026-12-13 10:00:00", false),  // 周日
    ])
    func sessions(time: String, trading: Bool) {
        #expect(MarketClock.isTradingTime(beijing(time)) == trading)
    }

    @Test(arguments: [
        // 时段内每 3 秒一次
        ("2026-12-07 09:25:00", "2026-12-07 09:25:03"),
        ("2026-12-07 10:00:00", "2026-12-07 10:00:03"),
        ("2026-12-07 14:59:57", "2026-12-07 15:00:00"),
        // 下一次会越过收盘：改成收盘后补取
        ("2026-12-07 11:29:58", "2026-12-07 11:30:10"),
        ("2026-12-07 14:59:58", "2026-12-07 15:00:10"),
        // 收盘后补取两次，然后等下一个时段
        ("2026-12-07 11:30:10", "2026-12-07 11:31:00"),
        ("2026-12-07 11:31:00", "2026-12-07 13:00:00"),
        ("2026-12-07 15:00:10", "2026-12-07 15:01:00"),
        ("2026-12-07 15:01:00", "2026-12-08 09:25:00"),
        // 时段外不刷新，直接等到下一个时段开始
        ("2026-12-07 08:00:00", "2026-12-07 09:25:00"),
        ("2026-12-07 09:20:00", "2026-12-07 09:25:00"),
        ("2026-12-07 12:00:00", "2026-12-07 13:00:00"),
        ("2026-12-07 17:00:00", "2026-12-08 09:25:00"),
        ("2026-12-11 16:00:00", "2026-12-14 09:25:00"),  // 周五收盘后到下周一
        ("2026-12-12 10:00:00", "2026-12-14 09:25:00"),  // 周六
    ])
    func nextRefresh(now: String, expected: String) {
        #expect(MarketClock.nextRefresh(after: beijing(now), interval: 3) == beijing(expected))
    }

    // 需求（用户 2026-12-13）：收盘后 2 分钟补一次自选的分钟线。
    @Test(arguments: [
        ("2026-12-07 10:00:00", "2026-12-07 15:02:00"),
        ("2026-12-07 15:01:59", "2026-12-07 15:02:00"),
        ("2026-12-07 15:02:00", "2026-12-08 15:02:00"),
        ("2026-12-11 15:02:00", "2026-12-14 15:02:00"),  // 周五补完到下周一
        ("2026-12-12 10:00:00", "2026-12-14 15:02:00"),  // 周六
        ("2026-12-13 23:00:00", "2026-12-14 15:02:00"),  // 周日
    ])
    func nextBarsUpdate(now: String, expected: String) {
        #expect(MarketClock.nextBarsUpdate(after: beijing(now)) == beijing(expected))
    }
}


// 需求（用户 2026-12-10）：自选分组。分组放在自选管理窗口顶上，一只票可以同时在几个分组里；
// 是否显示在下拉菜单按每只票勾选，像「菜单栏」一样，下拉菜单仍按分组分节。
@Suite struct WatchlistGrouping {
    let list = [
        Security(symbol: "tdx880003", name: "平均股价", showInMenuBar: true),
        Security(symbol: "sh000001", name: "上证指数", showInMenuBar: true),
        Security(symbol: "sz002436", name: "兴森科技", showInMenuBar: true),
        Security(symbol: "sh600186", name: "莲花控股", showInMenuBar: false),
        Security(symbol: "sz300017", name: "网宿科技", showInMenuBar: false),
    ]

    func names(_ groups: WatchlistGroups) -> [String] { groups.groups.map(\.name) }

    func members(_ groups: WatchlistGroups, _ id: String) -> [String] { groups.group(id)?.symbols ?? [] }

    func sections(_ groups: WatchlistGroups, _ securities: [Security]? = nil) -> [[String]] {
        groups.menuSections(securities ?? list).map { [$0.title] + $0.members.map(\.name) }
    }

    func hiding(_ symbols: Set<String>) -> [Security] {
        list.map { var security = $0; if symbols.contains(security.symbol) { security.showInMenu = false }; return security }
    }

    // 第一次有分组时按代码分出「指数」「自选」，下拉菜单和以前按代码分两节时一样。
    @Test func initialGroupsKeepTheOldMenu() {
        let groups = WatchlistGroups.initial(for: list)
        #expect(names(groups) == ["指数", "自选"])
        #expect(sections(groups) == [["指数", "平均股价", "上证指数"], ["自选", "兴森科技", "莲花控股", "网宿科技"]])
    }

    @Test func initialGroupsExistEvenWhenEmpty() {
        let groups = WatchlistGroups.initial(for: [])
        #expect(names(groups) == ["指数", "自选"])
        #expect(groups.menuSections([]).isEmpty)
    }

    // 改版前存的自选没有 showInMenu，读出来显示在下拉菜单。
    @Test func oldSavedSecurityIsShownInMenu() throws {
        let json = #"[{"symbol":"sh600186","name":"莲花控股","showInMenuBar":false,"alertFall":9.2}]"#
        let decoded = try JSONDecoder().decode([Security].self, from: Data(json.utf8))
        #expect(decoded == [Security(symbol: "sh600186", name: "莲花控股", showInMenuBar: false, showInMenu: true, alertFall: 9.2)])
        let hidden = Security(symbol: "sh600186", name: "莲花控股", showInMenuBar: false, showInMenu: false)
        #expect(try JSONDecoder().decode(Security.self, from: JSONEncoder().encode(hidden)) == hidden)
    }

    @Test func oneSecurityInSeveralGroups() {
        let groups = WatchlistGroups()
            .creating("持仓", id: "hold", symbols: ["sh600186"])
            .creating("观察", id: "watch")
            .adding(["sz300017", "sh600186", "sz300017"], to: "watch")
        #expect(members(groups, "hold") == ["sh600186"])
        #expect(members(groups, "watch") == ["sz300017", "sh600186"])
        #expect(sections(groups).prefix(2) == [["持仓", "莲花控股"], ["观察", "网宿科技", "莲花控股"]])
        // 从一个分组移出，另一个分组不受影响。
        let removed = groups.removing(["sh600186"], from: "watch")
        #expect(members(removed, "watch") == ["sz300017"])
        #expect(members(removed, "hold") == ["sh600186"])
    }

    // 下拉菜单只出勾选了「下拉菜单」的票，按分组分节；不在任何分组的放最后的「未分组」；没有票的节不出。
    @Test func menuShowsOnlyChosenSecurities() {
        let groups = WatchlistGroups()
            .creating("持仓", id: "hold", symbols: ["sh600186", "sz300017"])
            .creating("观察", id: "watch", symbols: ["sz300017"])
            .creating("空", id: "empty")
        #expect(sections(groups) == [["持仓", "莲花控股", "网宿科技"], ["观察", "网宿科技"],
                                     ["未分组", "平均股价", "上证指数", "兴森科技"]])
        #expect(groups.menuSections(list).last?.groupID == nil)
        #expect(sections(groups, hiding(["sz300017", "tdx880003", "sh000001", "sz002436"])) == [["持仓", "莲花控股"]])
        #expect(groups.menuSections(hiding(Set(list.map(\.symbol)))).isEmpty)
    }

    @Test func groupNames() {
        let groups = WatchlistGroups().creating("持仓", id: "hold")
        #expect(groups.nameProblem("  ") != nil)
        #expect(groups.nameProblem("全部") != nil)
        #expect(groups.nameProblem("未分组") != nil)
        #expect(groups.nameProblem("持仓") != nil)
        #expect(groups.nameProblem("持仓", excluding: "hold") == nil)
        #expect(groups.nameProblem("观察") == nil)
        // 名字不能用时不建、不改；能用的去掉首尾空白。
        #expect(groups.creating("持仓") == groups)
        #expect(names(groups.creating(" 观察 ")) == ["持仓", "观察"])
        #expect(names(groups.renaming("hold", to: " 重仓 ")) == ["重仓"])
        #expect(groups.creating("观察", id: "watch").renaming("hold", to: "观察") == groups.creating("观察", id: "watch"))
    }

    @Test func reorderGroupsAndDelete() {
        let groups = WatchlistGroups()
            .creating("持仓", id: "hold", symbols: ["sh600186"])
            .creating("观察", id: "watch", symbols: ["sh600186"])
        #expect(names(groups.shiftingGroup("watch", by: -1)) == ["观察", "持仓"])
        #expect(groups.shiftingGroup("hold", by: -1) == groups)
        #expect(groups.shiftingGroup("watch", by: 1) == groups)
        // 删除分组不动别的分组里的票。
        let deleted = groups.deleting("hold")
        #expect(names(deleted) == ["观察"])
        #expect(members(deleted, "watch") == ["sh600186"])
    }

    @Test func orderInsideGroupIsItsOwn() {
        let groups = WatchlistGroups().creating("观察", id: "watch", symbols: ["sz300017", "sh600186", "sz002436"])
        // 同 SwiftUI 列表 onMove：把第一只拖到最后。
        #expect(members(groups.moving(in: "watch", from: [0], to: 3), "watch") == ["sh600186", "sz002436", "sz300017"])
        #expect(members(groups.moving(in: "watch", from: [2], to: 0), "watch") == ["sz002436", "sz300017", "sh600186"])
        #expect(members(groups.shifting("sh600186", in: "watch", by: 1), "watch") == ["sz300017", "sz002436", "sh600186"])
        #expect(groups.shifting("sz300017", in: "watch", by: -1) == groups)
        #expect(members(groups.movingToFront("sz002436", in: "watch"), "watch") == ["sz002436", "sz300017", "sh600186"])
        #expect(groups.movingToFront("sz300017", in: "watch") == groups)
        // 组内顺序和自选列表（菜单栏）的顺序无关。
        #expect(sections(groups).first == ["观察", "网宿科技", "莲花控股", "兴森科技"])
    }

    // 下拉菜单里上移、下移跳过这一节不显示的票，每次移动在菜单里都看得到。
    @Test func shiftInGroupSkipsHiddenSecurities() {
        let groups = WatchlistGroups().creating("观察", id: "watch", symbols: ["sz300017", "sh600186", "sz002436"])
        let shown: Set<String> = ["sz300017", "sz002436"]
        #expect(members(groups.shifting("sz002436", in: "watch", by: -1, among: shown), "watch")
                == ["sz002436", "sh600186", "sz300017"])
        #expect(groups.shifting("sz300017", in: "watch", by: -1, among: shown) == groups)
        #expect(groups.shifting("sz002436", in: "watch", by: 1, among: shown) == groups)
    }

    // 从自选中删除的票跟着离开所有分组。
    @Test func prunedDropsDeletedAndDuplicateSymbols() {
        var groups = WatchlistGroups().creating("观察", id: "watch")
        groups.groups[0].symbols = ["sz300017", "sh600519", "sz300017", "sh600186"]
        #expect(members(groups.pruned(to: list), "watch") == ["sz300017", "sh600186"])
    }

    @Test func listMoveFollowsOnMoveConvention() {
        let symbols = ["a", "b", "c", "d"]
        #expect(symbols.moving(from: [0], to: 2) == ["b", "a", "c", "d"])
        #expect(symbols.moving(from: [3], to: 1) == ["a", "d", "b", "c"])
        #expect(symbols.moving(from: [0, 2], to: 4) == ["b", "d", "a", "c"])
        #expect(symbols.moving(from: [1], to: 1) == symbols)
    }
}
