import Foundation
import Testing
@testable import TidemarkCore

// 需求：到价提醒在现价达到目标价时提醒一次，然后自动关闭；设了「跌破」时，「跌到」到「跌破」是买入区间，
// 跌进区间提醒一次、跌破下沿再提醒一次，一下子跌穿只提醒跌破；备注随到价提醒显示，提醒都清除后跟着清除；
// 异动提醒在 N 分钟内涨跌超过阈值时提醒，同一只票同一方向 10 分钟内只提醒一次，开盘跳空不误报。

private let start = beijing("2026-12-08 10:00:00")

private func quote(_ price: String, percent: Double = 0, at seconds: Double, symbol: String = "sz002436") -> Quote {
    Quote(symbol: symbol, name: "兴森科技", price: price, previousClose: "30.00",
          change: "0.00", changePercent: percent, time: start.addingTimeInterval(seconds))
}

private let rule = RapidMoveRule(minutes: 5, percent: 2)

@Suite struct PriceAlerts {
    let list = [Security(symbol: "sz002436", name: "兴森科技", alertRise: 31, alertFall: 29)]

    @Test func risesToTargetOnceThenClears() {
        var monitor = AlertMonitor()
        let below = monitor.process(["sz002436": quote("30.99", at: 0)], watchlist: list, rapid: nil)
        #expect(below.events.isEmpty)
        #expect(below.watchlist == list)

        let reached = monitor.process(["sz002436": quote("31.00", at: 3)], watchlist: list, rapid: nil)
        #expect(reached.events.map(\.kind) == [.reachedRise(target: 31)])
        #expect(reached.watchlist[0].alertRise == nil)
        #expect(reached.watchlist[0].alertFall == 29)

        let again = monitor.process(["sz002436": quote("31.50", at: 6)], watchlist: reached.watchlist, rapid: nil)
        #expect(again.events.isEmpty)
    }

    @Test func fallsToTarget() {
        var monitor = AlertMonitor()
        let result = monitor.process(["sz002436": quote("28.80", at: 0)], watchlist: list, rapid: nil)
        #expect(result.events.map(\.kind) == [.reachedFall(target: 29)])
        #expect(result.watchlist[0].alertFall == nil)
        #expect(result.watchlist[0].alertRise == 31)
    }

    @Test func noPriceNoAlert() {
        var monitor = AlertMonitor()
        let suspended = monitor.process(["sz002436": quote("0.00", at: 0)], watchlist: list, rapid: nil)
        #expect(suspended.events.isEmpty)
        let missing = monitor.process([:], watchlist: list, rapid: nil)
        #expect(missing.events.isEmpty)
    }

    @Test func messages() {
        let event = AlertEvent(symbol: "sz002436", name: "兴森科技", kind: .reachedRise(target: 31),
                               quote: quote("31.02", percent: 3.19, at: 0))
        #expect(event.title == "兴森科技 涨到 31.00")
        #expect(event.body == "现价 31.02，今日 +3.19%。这条到价提醒已自动关闭。")
    }

    @Test func validation() {
        #expect(PriceAlertCheck.problem(rise: 31, fall: 29, current: 30.06) == nil)
        #expect(PriceAlertCheck.problem(rise: 30, fall: nil, current: 30.06) == "「涨到」的价格要高于现价 30.06")
        #expect(PriceAlertCheck.problem(rise: nil, fall: 30.5, current: 30.06) == "「跌到」的价格要低于现价 30.06")
        #expect(PriceAlertCheck.problem(rise: 29, fall: 31, current: nil) == "「涨到」的价格要高于「跌到」的价格")
        #expect(PriceAlertCheck.problem(rise: nil, fall: nil, current: 30.06) == nil)
    }

    @Test func rangeValidation() {
        #expect(PriceAlertCheck.problem(rise: 32, fall: 29.5, floor: 29, note: "计划", current: 30.06) == nil)
        #expect(PriceAlertCheck.problem(rise: nil, fall: 29, floor: 29, current: 30.06) == "「跌破」的价格要低于「跌到」的价格")
        #expect(PriceAlertCheck.problem(rise: 29, fall: nil, floor: 29.5, current: nil) == "「涨到」的价格要高于「跌破」的价格")
        #expect(PriceAlertCheck.problem(rise: nil, fall: nil, floor: 30.1, current: 30.06) == "「跌破」的价格要低于现价 30.06")
        #expect(PriceAlertCheck.problem(rise: nil, fall: nil, floor: nil, note: "  只写备注  ", current: 30.06)
                == "备注要和到价提醒一起设，请至少填一个价格")
        #expect(PriceAlertCheck.problem(rise: nil, fall: nil, floor: nil, note: "   ", current: 30.06) == nil)
    }

    /// 下拉菜单的二级菜单和自选管理窗口共用的简写：区间写成「↓下沿–上沿」，只剩跌破写「破」。
    @Test func summary() {
        func item(rise: Double? = nil, fall: Double? = nil, floor: Double? = nil) -> Security {
            Security(symbol: "sz300017", name: "网宿科技", alertRise: rise, alertFall: fall, alertFloor: floor)
        }
        #expect(item(rise: 18.26, fall: 17.30, floor: 17.00).alertSummary == "↑18.26 ↓17.00–17.30")
        #expect(item(rise: 18.26, fall: 17.30).alertSummary == "↑18.26 ↓17.30")
        #expect(item(floor: 42.48).alertSummary == "破42.48")
        #expect(item().alertSummary == nil)
    }

    @Test func priceText() {
        #expect(TickerFormat.price(31) == "31.00")
        #expect(TickerFormat.price(4.063) == "4.063")
        #expect(TickerFormat.price(4.06) == "4.06")
        #expect(TickerFormat.parsePrice(" 31.5 ") == 31.5)
        #expect(TickerFormat.parsePrice("") == nil)
        #expect(TickerFormat.parsePrice("abc") == nil)
        #expect(TickerFormat.parsePrice("-1") == nil)
    }
}

// 网宿科技 12-10 的计划：17.00–17.30 是买入区间，跌破 17.00 失效；反弹到 18.26 卖。
@Suite struct BuyRanges {
    let plan = "30分三买，区间内买；跌破17.00失效；反弹缩量过不了18.26就卖"
    var list: [Security] {
        [Security(symbol: "sz300017", name: "网宿科技", alertRise: 18.26, alertFall: 17.30, alertFloor: 17.00, alertNote: plan)]
    }

    private func wangsu(_ price: String, at seconds: Double) -> [String: Quote] {
        ["sz300017": Quote(symbol: "sz300017", name: "网宿科技", price: price, previousClose: "17.60",
                           change: "0.00", changePercent: -1.7, time: start.addingTimeInterval(seconds))]
    }

    @Test func entersRangeThenBreaksFloor() {
        var monitor = AlertMonitor()
        let above = monitor.process(wangsu("17.31", at: 0), watchlist: list, rapid: nil)
        #expect(above.events.isEmpty)

        let entered = monitor.process(wangsu("17.30", at: 3), watchlist: list, rapid: nil)
        #expect(entered.events.map(\.kind) == [.enteredRange(upper: 17.30, floor: 17.00)])
        #expect(entered.events.first?.note == plan)
        #expect(entered.watchlist[0].alertFall == nil)
        #expect(entered.watchlist[0].alertFloor == 17.00)
        #expect(entered.watchlist[0].alertNote == plan)

        let inside = monitor.process(wangsu("17.00", at: 6), watchlist: entered.watchlist, rapid: nil)
        #expect(inside.events.isEmpty)

        let broke = monitor.process(wangsu("16.99", at: 9), watchlist: inside.watchlist, rapid: nil)
        #expect(broke.events.map(\.kind) == [.brokeFloor(floor: 17.00)])
        #expect(broke.events.first?.note == plan)
        #expect(broke.watchlist[0].alertFloor == nil)
        #expect(broke.watchlist[0].alertRise == 18.26)
        #expect(broke.watchlist[0].alertNote == plan)  // 还有「涨到」，备注留着

        let sold = monitor.process(wangsu("18.30", at: 12), watchlist: broke.watchlist, rapid: nil)
        #expect(sold.events.map(\.kind) == [.reachedRise(target: 18.26)])
        #expect(sold.events.first?.note == plan)
        #expect(!sold.watchlist[0].hasPriceAlert)
        #expect(sold.watchlist[0].alertNote == nil)
    }

    @Test func gapBelowRangeOnlyBreaks() {
        var monitor = AlertMonitor()
        let result = monitor.process(wangsu("16.80", at: 0), watchlist: list, rapid: nil)
        #expect(result.events.map(\.kind) == [.brokeFloor(floor: 17.00)])
        #expect(result.watchlist[0].alertFall == nil)
        #expect(result.watchlist[0].alertFloor == nil)
        #expect(result.watchlist[0].alertRise == 18.26)
    }

    @Test func noteClearedWithLastAlert() {
        var monitor = AlertMonitor()
        let rangeOnly = [Security(symbol: "sz300017", name: "网宿科技", alertFall: 17.30, alertFloor: 17.00, alertNote: plan)]
        let result = monitor.process(wangsu("16.80", at: 0), watchlist: rangeOnly, rapid: nil)
        #expect(!result.watchlist[0].hasPriceAlert)
        #expect(result.watchlist[0].alertNote == nil)
    }

    @Test func messages() {
        let quote = wangsu("17.25", at: 0)["sz300017"]!
        let entered = AlertEvent(symbol: "sz300017", name: "网宿科技", kind: .enteredRange(upper: 17.30, floor: 17.00),
                                 quote: quote, note: plan)
        #expect(entered.title == "网宿科技 到买入区间 17.00–17.30")
        #expect(entered.body == "现价 17.25，今日 -1.70%\n" + plan)

        let broke = AlertEvent(symbol: "sz300017", name: "网宿科技", kind: .brokeFloor(floor: 17.00), quote: quote)
        #expect(broke.title == "网宿科技 跌破 17.00，计划失效")
        #expect(broke.body == "现价 17.25，今日 -1.70%。这条到价提醒已自动关闭。")
    }

    @Test func settingReplacesWholeAlert() {
        let others = [Security(symbol: "sz399001", name: "深证成指")]
        let set = (list + others).settingPriceAlert("sz300017", rise: nil, fall: 17.40, floor: 17.10, note: "  新计划\n第二行  ")
        #expect(set[0] == Security(symbol: "sz300017", name: "网宿科技", alertFall: 17.40, alertFloor: 17.10, alertNote: "新计划\n第二行"))
        #expect(set[1] == others[0])

        let blankNote = list.settingPriceAlert("sz300017", rise: nil, fall: 17.40, floor: nil, note: "   ")
        #expect(blankNote[0].alertNote == nil)

        let cleared = list.settingPriceAlert("sz300017", rise: nil, fall: nil, floor: nil, note: plan)
        #expect(!cleared[0].hasPriceAlert)
        #expect(cleared[0].alertNote == nil)

        #expect(list.settingPriceAlert("sh600000", rise: 1, fall: nil, floor: nil, note: nil) == list)
    }

    @Test func roundTrip() throws {
        let decoded = try JSONDecoder().decode([Security].self, from: JSONEncoder().encode(list))
        #expect(decoded == list)
    }
}

@Suite struct RapidMoves {
    let list = [Security(symbol: "sz002436", name: "兴森科技")]

    @Test func riseOverThresholdWithinWindow() {
        var monitor = AlertMonitor()
        #expect(monitor.process(["sz002436": quote("30.00", at: 0)], watchlist: list, rapid: rule).events.isEmpty)
        #expect(monitor.process(["sz002436": quote("30.30", at: 120)], watchlist: list, rapid: rule).events.isEmpty)  // +1%
        let events = monitor.process(["sz002436": quote("30.60", percent: 2, at: 240)], watchlist: list, rapid: rule).events  // +2%
        #expect(events.count == 1)
        guard case .rapidRise(let change, let minutes)? = events.first?.kind else {
            Issue.record("应当是快速上涨提醒")
            return
        }
        #expect(abs(change - 2) < 0.0001)
        #expect(minutes == 5)
        #expect(events[0].title == "兴森科技 快速上涨")
        #expect(events[0].body == "5 分钟内 +2.00%，现价 30.60，今日 +2.00%")
    }

    /// 窗口最低价出现两次、中间冲高：按最近一次低点算，最新一段是从低点反弹，提醒快速上涨。
    @Test func repeatedLowCountsTheLatestOne() {
        var monitor = AlertMonitor()
        // 前三笔 10.00 → 10.50 → 10.00 用 50% 的阈值走过，不触发提醒，也就没有冷却
        for (price, at) in [("10.00", 0.0), ("10.50", 60), ("10.00", 120)] {
            _ = monitor.process(["sz002436": quote(price, at: at)], watchlist: list, rapid: RapidMoveRule(minutes: 5, percent: 50))
        }
        // 10.25：比最低 10.00 涨 2.5%，比最高 10.50 跌 2.4%，两边都超过；最近的极值是 2 分钟时的低点 → 上涨
        let events = monitor.process(["sz002436": quote("10.25", at: 180)], watchlist: list, rapid: rule).events
        #expect(events.map(\.title) == ["兴森科技 快速上涨"])
    }

    @Test func fallOverThreshold() {
        var monitor = AlertMonitor()
        _ = monitor.process(["sz002436": quote("30.00", at: 0)], watchlist: list, rapid: rule)
        let events = monitor.process(["sz002436": quote("29.30", at: 60)], watchlist: list, rapid: rule).events  // -2.33%
        #expect(events.first?.title == "兴森科技 快速下跌")
    }

    @Test func slowMoveOutsideWindowDoesNotAlert() {
        var monitor = AlertMonitor()
        _ = monitor.process(["sz002436": quote("30.00", at: 0)], watchlist: list, rapid: rule)
        _ = monitor.process(["sz002436": quote("30.30", at: 240)], watchlist: list, rapid: rule)
        // 6 分钟后到 30.70：比 10:00 涨了 2.3%，但 10:00 已出窗口；比 10:04 的 30.30 只涨 1.3%
        let events = monitor.process(["sz002436": quote("30.70", at: 360)], watchlist: list, rapid: rule).events
        #expect(events.isEmpty)
    }

    @Test func gapAfterBreakDoesNotAlert() {
        var monitor = AlertMonitor()
        _ = monitor.process(["sz002436": quote("30.00", at: 0)], watchlist: list, rapid: rule)
        // 一个半小时后（如午休结束）第一笔大幅高开，前面没有窗口内的价格
        let events = monitor.process(["sz002436": quote("31.50", at: 5400)], watchlist: list, rapid: rule).events
        #expect(events.isEmpty)
    }

    @Test func cooldownTenMinutesPerDirection() {
        var monitor = AlertMonitor()
        _ = monitor.process(["sz002436": quote("30.00", at: 0)], watchlist: list, rapid: rule)
        #expect(monitor.process(["sz002436": quote("30.70", at: 60)], watchlist: list, rapid: rule).events.count == 1)
        // 继续上涨，仍在 10 分钟冷却内
        #expect(monitor.process(["sz002436": quote("31.40", at: 180)], watchlist: list, rapid: rule).events.isEmpty)
        // 冷却期内反向急跌照样提醒
        #expect(monitor.process(["sz002436": quote("30.60", at: 240)], watchlist: list, rapid: rule).events.first?.title == "兴森科技 快速下跌")
        // 第一次上涨提醒 10 分钟后又在 5 分钟内急涨，再提醒
        _ = monitor.process(["sz002436": quote("30.60", at: 600)], watchlist: list, rapid: rule)
        #expect(monitor.process(["sz002436": quote("31.30", at: 700)], watchlist: list, rapid: rule).events.first?.title == "兴森科技 快速上涨")
    }

    @Test func sameQuoteTimeIsNotNewData() {
        var monitor = AlertMonitor()
        _ = monitor.process(["sz002436": quote("30.00", at: 0)], watchlist: list, rapid: rule)
        _ = monitor.process(["sz002436": quote("30.00", at: 60)], watchlist: list, rapid: rule)
        #expect(monitor.process(["sz002436": quote("30.00", at: 60)], watchlist: list, rapid: rule).events.isEmpty)
    }

    @Test func offWhenNoRule() {
        var monitor = AlertMonitor()
        _ = monitor.process(["sz002436": quote("30.00", at: 0)], watchlist: list, rapid: nil)
        #expect(monitor.process(["sz002436": quote("31.00", at: 60)], watchlist: list, rapid: nil).events.isEmpty)
    }
}

@Suite struct StoredWatchlist {
    // 加到价提醒之前存下的自选没有 alertRise、alertFall 字段，升级后要能原样读出来。
    @Test func decodesWatchlistSavedBeforeAlerts() throws {
        let old = #"[{"symbol":"sz002436","name":"兴森科技","showInMenuBar":true},{"symbol":"sz399001","name":"深证成指","showInMenuBar":false}]"#
        let list = try JSONDecoder().decode([Security].self, from: Data(old.utf8))
        #expect(list == [
            Security(symbol: "sz002436", name: "兴森科技", showInMenuBar: true),
            Security(symbol: "sz399001", name: "深证成指", showInMenuBar: false),
        ])
        #expect(!list[0].hasPriceAlert)
    }

    @Test func alertsRoundTrip() throws {
        let list = [Security(symbol: "sz002436", name: "兴森科技", alertRise: 31, alertFall: 29)]
        let decoded = try JSONDecoder().decode([Security].self, from: JSONEncoder().encode(list))
        #expect(decoded == list)
    }
}

// 需求：异动提醒的分钟数和幅度由用户自己填，不是固定几个选项。
@Suite struct RapidRuleSettings {
    @Test func customRuleIsUsedAsIs() {
        let rule = RapidMoveRule.clamped(minutes: 3, percent: 1.5)
        #expect(rule == RapidMoveRule(minutes: 3, percent: 1.5))
        #expect(rule.summary == "3 分钟内涨跌超过 1.5%")
        #expect(RapidMoveRule.defaultRule.summary == "5 分钟内涨跌超过 2%")
    }

    @Test func outOfRangeValuesAreClamped() {
        #expect(RapidMoveRule.clamped(minutes: 0, percent: 2) == RapidMoveRule(minutes: 1, percent: 2))
        #expect(RapidMoveRule.clamped(minutes: 90, percent: 2) == RapidMoveRule(minutes: 30, percent: 2))
        #expect(RapidMoveRule.clamped(minutes: 5, percent: 0) == RapidMoveRule(minutes: 5, percent: 0.1))
        #expect(RapidMoveRule.clamped(minutes: 5, percent: 50) == RapidMoveRule(minutes: 5, percent: 20))
        #expect(RapidMoveRule.clamped(minutes: 5, percent: 1.234) == RapidMoveRule(minutes: 5, percent: 1.23))
        #expect(RapidMoveRule.clamped(minutes: 5, percent: .nan) == RapidMoveRule(minutes: 5, percent: 2))
    }

    @Test func customRuleDrivesAlerts() {
        var monitor = AlertMonitor()
        let list = [Security(symbol: "sz002436", name: "兴森科技")]
        let rule = RapidMoveRule.clamped(minutes: 1, percent: 0.5)
        _ = monitor.process(["sz002436": quote("30.00", at: 0)], watchlist: list, rapid: rule)
        let events = monitor.process(["sz002436": quote("30.15", at: 30)], watchlist: list, rapid: rule).events  // +0.5%
        #expect(events.first?.title == "兴森科技 快速上涨")
        #expect(events.first?.body.hasPrefix("1 分钟内 +0.50%") == true)
    }

    @Test func minutesTypedInTheField() {
        #expect(RapidMoveRule.parseMinutes("5") == 5)
        #expect(RapidMoveRule.parseMinutes(" 10 ") == 10)
        #expect(RapidMoveRule.parseMinutes("１５") == 15)  // 中文输入法下的全角数字
        #expect(RapidMoveRule.parseMinutes("") == nil)
        #expect(RapidMoveRule.parseMinutes("abc") == nil)
        #expect(RapidMoveRule.parseMinutes("1.5") == nil)
        #expect(RapidMoveRule.parseMinutes("-3") == nil)
    }

    @Test func percentTypedInTheField() {
        #expect(RapidMoveRule.parsePercent("2") == 2)
        #expect(RapidMoveRule.parsePercent("1.5") == 1.5)
        #expect(RapidMoveRule.parsePercent(" 1.5% ") == 1.5)
        #expect(RapidMoveRule.parsePercent("２．５％") == 2.5)  // 全角
        #expect(RapidMoveRule.parsePercent("") == nil)
        #expect(RapidMoveRule.parsePercent("abc") == nil)
        #expect(RapidMoveRule.parsePercent("-2") == nil)
        #expect(RapidMoveRule.parsePercent("0") == nil)
    }
}
