import Foundation

/// 自选列表里的一项。symbol 带市场前缀，如 sh600519、sz399006、bj920819；
/// 通达信自编指数用 tdx 前缀，如 tdx880003，行情从通达信服务器取。
public struct Security: Codable, Hashable, Sendable {
    public var symbol: String
    public var name: String
    public var showInMenuBar: Bool
    /// 到价提醒：现价涨到（不低于）这个价时提醒一次，然后自动清除。
    public var alertRise: Double?
    /// 到价提醒：现价跌到（不高于）这个价时提醒一次，然后自动清除。和 alertFloor 一起设时是买入区间的上沿。
    public var alertFall: Double?
    /// 到价提醒：买入区间的下沿，也是失效价。现价跌破（低于）这个价时提醒一次，然后自动清除。
    public var alertFloor: Double?
    /// 随这只票的到价提醒一起显示的备注，写买入计划。到价提醒全部触发或清除后跟着清除。
    public var alertNote: String?

    public init(symbol: String, name: String, showInMenuBar: Bool = true,
                alertRise: Double? = nil, alertFall: Double? = nil,
                alertFloor: Double? = nil, alertNote: String? = nil) {
        self.symbol = symbol
        self.name = name
        self.showInMenuBar = showInMenuBar
        self.alertRise = alertRise
        self.alertFall = alertFall
        self.alertFloor = alertFloor
        self.alertNote = alertNote
    }

    public var hasPriceAlert: Bool { alertRise != nil || alertFall != nil || alertFloor != nil }

    /// 到价提醒的简写，如「↑18.26 ↓17.00–17.30」；进了区间、只剩跌破时是「破17.00」；没设返回 nil。
    /// 下拉菜单里这只票的二级菜单和自选管理窗口共用。
    public var alertSummary: String? {
        var parts: [String] = []
        if let rise = alertRise { parts.append("↑" + TickerFormat.price(rise)) }
        switch (alertFall, alertFloor) {
        case let (fall?, floor?): parts.append("↓" + TickerFormat.price(floor) + "–" + TickerFormat.price(fall))
        case let (fall?, nil): parts.append("↓" + TickerFormat.price(fall))
        case let (nil, floor?): parts.append("破" + TickerFormat.price(floor))
        case (nil, nil): break
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// 潮痕和 tidemark-cli 共用的自选存放位置：偏好设置域里的 watchlist 一项。
/// tidemark-cli 改了自选之后发一条分布式通知，正在运行的潮痕收到后重新读一遍。
public enum WatchlistSync {
    public static let domain = "local.tidemark"
    public static let key = "watchlist"

    public static func changedNotification(domain: String) -> Notification.Name {
        Notification.Name(domain + ".watchlistChanged")
    }
}

/// 下拉菜单里自选分成的两组，按代码判断：沪深京指数和通达信自编指数归「指数」，其余（个股、ETF、LOF）归「自选」。
public enum WatchGroup: Sendable, CaseIterable {
    case index
    case security

    public init(symbol: String) {
        let symbol = symbol.lowercased()
        if TdxIndexes.contains(symbol) || symbol.hasPrefix("tdx") {
            self = .index
            return
        }
        let code = symbol.dropFirst(2)
        let isIndex: Bool
        switch symbol.prefix(2) {
        case "sh": isIndex = code.hasPrefix("000")   // 上证系列指数；沪市股票没有 000 开头的
        case "sz": isIndex = code.hasPrefix("399")   // 深证系列指数
        case "bj": isIndex = code.hasPrefix("899")   // 北证指数
        default: isIndex = false
        }
        self = isIndex ? .index : .security
    }

    public var title: String {
        switch self {
        case .index: return "指数"
        case .security: return "自选"
        }
    }
}

/// A 股的上市板块，按代码判断。指数、ETF、LOF、B 股和其他代码没有板块。
/// 下拉菜单和自选管理窗口只给创业板、科创板、北交所画标记，主板不画。
public enum ListingBoard: String, Sendable, CaseIterable {
    case main
    case chiNext
    case star
    case beijing

    public init?(symbol: String) {
        let symbol = symbol.lowercased()
        let code = symbol.dropFirst(2)
        guard code.count == 6, code.allSatisfy(\.isASCII), code.allSatisfy(\.isNumber) else { return nil }
        let head = String(code.prefix(3))
        switch symbol.prefix(2) {
        case "sh" where ["600", "601", "603", "605"].contains(head): self = .main
        case "sh" where ["688", "689"].contains(head): self = .star          // sh588 是科创板 ETF，不在这里
        case "sz" where ["000", "001", "002", "003"].contains(head): self = .main  // 002 原中小板，已并入主板
        case "sz" where ["300", "301", "302"].contains(head): self = .chiNext
        case "bj" where head != "899": self = .beijing                      // bj899 是北证指数
        default: return nil
        }
    }

    public var title: String {
        switch self {
        case .main: return "主板"
        case .chiNext: return "创业板"
        case .star: return "科创板"
        case .beijing: return "北交所"
        }
    }

    /// 标记上的字；主板不画标记。
    public var mark: String? {
        switch self {
        case .main: return nil
        case .chiNext: return "创"
        case .star: return "科"
        case .beijing: return "北"
        }
    }
}

/// 自选列表的排序。菜单栏按自选列表的顺序显示其中勾选了「显示在菜单栏」的几只。
extension Array where Element == Security {
    /// 在菜单栏里左移（offset 为 -1）或右移（+1）一位：和菜单栏上相邻的那只交换位置，
    /// 跳过不显示在菜单栏的，保证每次移动在菜单栏上都看得到。不在菜单栏的、已经到头的，原样返回。
    public func shiftedInMenuBar(_ symbol: String, by offset: Int) -> [Security] {
        guard let index = firstIndex(where: { $0.symbol == symbol }) else { return self }
        let shown = indices.filter { self[$0].showInMenuBar }
        guard let position = shown.firstIndex(of: index), shown.indices.contains(position + offset) else { return self }
        var list = self
        list.swapAt(index, shown[position + offset])
        return list
    }

    /// 在下拉菜单的同一组里上移（-1）或下移（+1）一位：和同组相邻的那只交换位置，跳过另一组的，
    /// 保证每次移动在菜单里都看得到。已经到组的头或尾的，原样返回。
    public func shiftedInGroup(_ symbol: String, by offset: Int) -> [Security] {
        guard let index = firstIndex(where: { $0.symbol == symbol }) else { return self }
        let group = WatchGroup(symbol: symbol)
        let members = indices.filter { WatchGroup(symbol: self[$0].symbol) == group }
        guard let position = members.firstIndex(of: index), members.indices.contains(position + offset) else { return self }
        var list = self
        list.swapAt(index, members[position + offset])
        return list
    }

    /// 是不是所在组的第一只。
    public func isFirstInGroup(_ symbol: String) -> Bool {
        let group = WatchGroup(symbol: symbol)
        return first(where: { WatchGroup(symbol: $0.symbol) == group })?.symbol == symbol
    }

    /// 把搜索结果加到自选末尾。新加的默认不显示在菜单栏，要显示时再勾选。已在自选里的不重复添加。
    public func adding(_ result: SearchResult) -> [Security] {
        guard !contains(where: { $0.symbol == result.symbol }) else { return self }
        return self + [Security(symbol: result.symbol, name: result.name, showInMenuBar: false)]
    }

    /// 整条替换一只票的到价提醒。备注去掉首尾空白，空的当没有；没有任何价格时备注也不留。
    /// 不在列表里的代码原样返回。
    public func settingPriceAlert(_ symbol: String, rise: Double?, fall: Double?,
                                  floor: Double?, note: String?) -> [Security] {
        guard let index = firstIndex(where: { $0.symbol == symbol }) else { return self }
        var list = self
        list[index].alertRise = rise
        list[index].alertFall = fall
        list[index].alertFloor = floor
        list[index].alertNote = list[index].hasPriceAlert ? PriceAlertCheck.normalizedNote(note) : nil
        return list
    }

    /// 移到最前，也就是菜单栏的最左边。
    public func movedToFront(_ symbol: String) -> [Security] {
        guard let index = firstIndex(where: { $0.symbol == symbol }), index > 0 else { return self }
        var list = self
        list.insert(list.remove(at: index), at: 0)
        return list
    }
}

public enum Direction: Sendable {
    case up, down, flat
}

/// 一只证券的实时报价。价格和涨跌额保留行情源给出的原文，
/// 这样 ETF 的三位小数、股票的两位小数都能原样显示。
public struct Quote: Equatable, Sendable {
    public let symbol: String
    public let name: String
    public let price: String
    public let previousClose: String
    public let change: String
    public let changePercent: Double
    public let time: Date?
    /// 当天累计成交额（元）；行情源没给时为 nil。下拉菜单的两市成交额用上证指数、深证成指的这一项。
    public let amount: Double?

    public init(symbol: String, name: String, price: String, previousClose: String,
                change: String, changePercent: Double, time: Date?, amount: Double? = nil) {
        self.symbol = symbol
        self.name = name
        self.price = price
        self.previousClose = previousClose
        self.change = change
        self.changePercent = changePercent
        self.time = time
        self.amount = amount
    }

    /// 停牌或开盘前，行情源给出的现价是 0。
    public var hasPrice: Bool { (Double(price) ?? 0) > 0 }

    public var direction: Direction {
        guard hasPrice else { return .flat }
        if changePercent > 0 { return .up }
        if changePercent < 0 { return .down }
        return .flat
    }
}

public struct SearchResult: Hashable, Sendable {
    public let symbol: String
    public let name: String
    public let kind: String

    public init(symbol: String, name: String, kind: String) {
        self.symbol = symbol
        self.name = name
        self.kind = kind
    }
}
