import Foundation

/// 自选列表里的一项。symbol 带市场前缀，如 sh600519、sz399006、bj920819；
/// 通达信自编指数用 tdx 前缀，如 tdx880003，行情从通达信服务器取。
public struct Security: Codable, Hashable, Sendable {
    public var symbol: String
    public var name: String
    public var showInMenuBar: Bool
    /// 到价提醒：现价涨到（不低于）这个价时提醒一次，然后自动清除。
    public var alertRise: Double?
    /// 到价提醒：现价跌到（不高于）这个价时提醒一次，然后自动清除。
    public var alertFall: Double?

    public init(symbol: String, name: String, showInMenuBar: Bool = true,
                alertRise: Double? = nil, alertFall: Double? = nil) {
        self.symbol = symbol
        self.name = name
        self.showInMenuBar = showInMenuBar
        self.alertRise = alertRise
        self.alertFall = alertFall
    }

    public var hasPriceAlert: Bool { alertRise != nil || alertFall != nil }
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

    /// 在整个自选列表里上移（-1）或下移（+1）一位。
    public func shifted(_ symbol: String, by offset: Int) -> [Security] {
        guard let index = firstIndex(where: { $0.symbol == symbol }), indices.contains(index + offset) else { return self }
        var list = self
        list.swapAt(index, index + offset)
        return list
    }

    /// 把搜索结果加到自选末尾。新加的默认不显示在菜单栏，要显示时再勾选。已在自选里的不重复添加。
    public func adding(_ result: SearchResult) -> [Security] {
        guard !contains(where: { $0.symbol == result.symbol }) else { return self }
        return self + [Security(symbol: result.symbol, name: result.name, showInMenuBar: false)]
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

    public init(symbol: String, name: String, price: String, previousClose: String,
                change: String, changePercent: Double, time: Date?) {
        self.symbol = symbol
        self.name = name
        self.price = price
        self.previousClose = previousClose
        self.change = change
        self.changePercent = changePercent
        self.time = time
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
