import Foundation
import Testing
@testable import TidemarkCore

// 需求（用户 2026-12-16）：当天的最低价低于前两个交易日的最低价（3 日内新低），下拉菜单和自选管理窗口在名称后面标出。
@Suite struct ThreeDayLow {
    private let bars = [
        Bar(time: "2026-12-11", open: 10, high: 10.5, low: 9.5, close: 10, volume: 1000),
        Bar(time: "2026-12-14", open: 10.6, high: 11.1, low: 10.2, close: 10.6, volume: 1000),
        Bar(time: "2026-12-15", open: 10.3, high: 10.8, low: 10.0, close: 10.3, volume: 1000),
        // 当天还没收盘的一根，不算进前两天。
        Bar(time: "2026-12-16", open: 10.1, high: 10.2, low: 9.9, close: 9.95, volume: 300),
    ]

    private func quote(low: Double?, at time: String = "2026-12-16 10:30:00") -> Quote {
        Quote(symbol: "sz000001", name: "测试", price: "10.00", previousClose: "10.30", change: "-0.30",
              changePercent: -2.91, time: beijing(time), low: low)
    }

    private func reference(rights: Rights? = nil) -> ThreeDayLowReference {
        ThreeDayLowReference(day: "2026-12-16", bars: bars, rights: rights, precision: 2)
    }

    @Test func lowerThanBothPreviousDays() throws {
        #expect(try reference().isNewLow(quote(low: 9.99)) == true)
        // 只低于昨天、没低于前天，或者等于两天里低的那个，都不算。
        #expect(try reference().isNewLow(quote(low: 10.00)) == false)
        #expect(try reference().isNewLow(quote(low: 10.10)) == false)
    }

    @Test func theDayComesFromTheQuoteTime() throws {
        // 开盘前拿到的是 12-15 收盘的报价：和 12-11、12-14 比，要低于两天里低的 9.50 才算。
        #expect(try reference().isNewLow(quote(low: 10.00, at: "2026-12-15 15:00:03")) == false)
        #expect(try reference().isNewLow(quote(low: 9.40, at: "2026-12-15 15:00:03")) == true)
    }

    @Test func noLowNoMark() throws {
        #expect(try reference().isNewLow(quote(low: nil)) == nil)
        #expect(try reference().isNewLow(quote(low: 0)) == nil)
    }

    @Test func previousDaysAreAdjustedOnAnExDividendDay() throws {
        // 当天每股派 0.5 元：昨天的 10.00 按当天的基准约 9.51，跌到 9.80 不算新低。
        let rights = Rights(factors: [], dividends: [.init(day: "2026-12-16", cash: 0.5, shares: 0)])
        #expect(try reference(rights: rights).isNewLow(quote(low: 9.80)) == false)
        #expect(try reference(rights: rights).isNewLow(quote(low: 9.50)) == true)
    }
}
