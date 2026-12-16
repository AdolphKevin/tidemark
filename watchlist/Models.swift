import Foundation

/// 自选列表里的一项。symbol 带市场前缀，如 sh600519、sz399006、bj920819；
/// 通达信自编指数用 tdx 前缀，如 tdx880003，行情从通达信服务器取。
public struct Security: Codable, Hashable, Sendable {
    public var symbol: String
    public var name: String
    public var showInMenuBar: Bool
    /// 是否显示在下拉菜单里，在它所在的每个分组那一节各出一行；不在任何分组的出在「未分组」一节。新加的默认显示。
    public var showInMenu: Bool
    /// 到价提醒：现价涨到（不低于）这个价时提醒一次，然后自动清除。
    public var alertRise: Double?
    /// 到价提醒：现价跌到（不高于）这个价时提醒一次，然后自动清除。和 alertFloor 一起设时是买入区间的上沿。
    public var alertFall: Double?
    /// 到价提醒：买入区间的下沿，也是失效价。现价跌破（低于）这个价时提醒一次，然后自动清除。
    public var alertFloor: Double?
    /// 随这只票的到价提醒一起显示的备注，写买入计划。到价提醒全部触发或清除后跟着清除。
    public var alertNote: String?

    public init(symbol: String, name: String, showInMenuBar: Bool = true, showInMenu: Bool = true,
                alertRise: Double? = nil, alertFall: Double? = nil,
                alertFloor: Double? = nil, alertNote: String? = nil) {
        self.symbol = symbol
        self.name = name
        self.showInMenuBar = showInMenuBar
        self.showInMenu = showInMenu
        self.alertRise = alertRise
        self.alertFall = alertFall
        self.alertFloor = alertFloor
        self.alertNote = alertNote
    }

    /// 改版前存的自选没有 showInMenu，当显示在下拉菜单读，和改版前一样。
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        symbol = try values.decode(String.self, forKey: .symbol)
        name = try values.decode(String.self, forKey: .name)
        showInMenuBar = try values.decode(Bool.self, forKey: .showInMenuBar)
        showInMenu = try values.decodeIfPresent(Bool.self, forKey: .showInMenu) ?? true
        alertRise = try values.decodeIfPresent(Double.self, forKey: .alertRise)
        alertFall = try values.decodeIfPresent(Double.self, forKey: .alertFall)
        alertFloor = try values.decodeIfPresent(Double.self, forKey: .alertFloor)
        alertNote = try values.decodeIfPresent(String.self, forKey: .alertNote)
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

/// 按代码给自选分的两类：沪深京指数和通达信自编指数归「指数」，其余（个股、ETF、LOF）归「自选」。
/// 第一次有自选分组时按它建出「指数」「自选」两个分组（WatchlistGroups.initial），之后分组由用户自己管。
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

    /// 下拉菜单「未分组」一节里上移（-1）或下移（+1）一位：和这一节里相邻的那只（members）交换位置，
    /// 跳过不在这一节的，保证每次移动在菜单里都看得到。已经到头的原样返回。
    public func shifted(_ symbol: String, by offset: Int, among members: Set<String>) -> [Security] {
        guard let index = firstIndex(where: { $0.symbol == symbol }) else { return self }
        let shown = indices.filter { members.contains(self[$0].symbol) }
        guard let position = shown.firstIndex(of: index), shown.indices.contains(position + offset) else { return self }
        var list = self
        list.swapAt(index, shown[position + offset])
        return list
    }

    /// 把搜索结果加到自选末尾。新加的默认显示在下拉菜单、不显示在菜单栏，要显示时再勾选。已在自选里的不重复添加。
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

/// 用户自己建的自选分组：自选列表里的一部分票，组内有自己的顺序，和菜单栏的顺序无关。
/// 一只票可以同时在几个分组里，也可以不在任何分组里（只在「全部」里）。
public struct WatchlistGroup: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var symbols: [String]

    public init(id: String = UUID().uuidString, name: String, symbols: [String] = []) {
        self.id = id
        self.name = name
        self.symbols = symbols
    }
}

/// 下拉菜单里的一节：一个分组（按组内顺序），或「未分组」（groupID 为 nil，按自选列表的顺序）。
/// 只放勾选了显示在下拉菜单的票。
public struct MenuSection: Equatable, Sendable {
    public let title: String
    public let groupID: String?
    public let members: [Security]
}

/// 自选管理窗口顶上「全部」后面的各个分组。
/// 存在偏好设置域的 watchlistGroups 一项，和 tidemark-cli 会写的 watchlist 分开：命令行改提醒不碰分组。
public struct WatchlistGroups: Codable, Hashable, Sendable {
    public static let allTitle = "全部"
    public static let ungroupedTitle = "未分组"

    public var groups: [WatchlistGroup]

    public init(groups: [WatchlistGroup] = []) {
        self.groups = groups
    }

    /// 第一次有分组时按代码建「指数」「自选」两组，下拉菜单和以前按代码分两节时一样。
    public static func initial(for list: [Security]) -> WatchlistGroups {
        WatchlistGroups(groups: WatchGroup.allCases.map { kind in
            WatchlistGroup(name: kind.title, symbols: list.filter { WatchGroup(symbol: $0.symbol) == kind }.map(\.symbol))
        })
    }

    public func group(_ id: String) -> WatchlistGroup? {
        groups.first { $0.id == id }
    }

    /// 去掉已经不在自选里的票和组内重复的票。从自选中删除一只票时，它跟着离开所有分组。
    public func pruned(to list: [Security]) -> WatchlistGroups {
        let kept = Set(list.map(\.symbol))
        var copy = self
        for index in copy.groups.indices {
            var seen = Set<String>()
            copy.groups[index].symbols = copy.groups[index].symbols.filter { kept.contains($0) && seen.insert($0).inserted }
        }
        return copy
    }

    /// 下拉菜单的各节：按分组顺序，每组只放勾选了显示在下拉菜单的票；勾选了但不在任何分组的放在最后的「未分组」。
    /// 一只票在几个分组里就出几次；一只都没有的节不出。
    public func menuSections(_ list: [Security]) -> [MenuSection] {
        let shown = list.filter(\.showInMenu)
        let bySymbol = Dictionary(shown.map { ($0.symbol, $0) }, uniquingKeysWith: { first, _ in first })
        var sections: [MenuSection] = []
        for group in groups {
            let members = group.symbols.compactMap { bySymbol[$0] }
            if !members.isEmpty { sections.append(MenuSection(title: group.name, groupID: group.id, members: members)) }
        }
        let grouped = Set(groups.flatMap(\.symbols))
        let ungrouped = shown.filter { !grouped.contains($0.symbol) }
        if !ungrouped.isEmpty {
            sections.append(MenuSection(title: Self.ungroupedTitle, groupID: nil, members: ungrouped))
        }
        return sections
    }

    /// 分组名不能用的原因：空的、叫「全部」「未分组」、和别的分组重名。改名时 excluding 传自己的 id。
    public func nameProblem(_ name: String, excluding id: String? = nil) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "请填分组名" }
        if trimmed == Self.allTitle || trimmed == Self.ungroupedTitle { return "「\(trimmed)」是保留的名字，换一个" }
        if groups.contains(where: { $0.name == trimmed && $0.id != id }) { return "已经有叫「\(trimmed)」的分组" }
        return nil
    }

    // MARK: 分组本身

    /// 新建分组放在最后，带上 symbols 里的票；名字不能用时原样返回。
    public func creating(_ name: String, id: String = UUID().uuidString, symbols: [String] = []) -> WatchlistGroups {
        guard nameProblem(name) == nil else { return self }
        var copy = self
        copy.groups.append(WatchlistGroup(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), symbols: symbols))
        return copy
    }

    public func renaming(_ id: String, to name: String) -> WatchlistGroups {
        guard nameProblem(name, excluding: id) == nil, let index = groups.firstIndex(where: { $0.id == id }) else { return self }
        var copy = self
        copy.groups[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return copy
    }

    /// 删除分组；组里的票仍在自选和别的分组里。
    public func deleting(_ id: String) -> WatchlistGroups {
        var copy = self
        copy.groups.removeAll { $0.id == id }
        return copy
    }

    /// 分组往左（-1）或往右（+1）挪一位，下拉菜单里各节的顺序跟着变。到头的原样返回。
    public func shiftingGroup(_ id: String, by offset: Int) -> WatchlistGroups {
        guard let index = groups.firstIndex(where: { $0.id == id }), groups.indices.contains(index + offset) else { return self }
        var copy = self
        copy.groups.swapAt(index, index + offset)
        return copy
    }

    // MARK: 组里的票

    /// 把票加到分组末尾，已在组里的不重复加。
    public func adding(_ symbols: [String], to id: String) -> WatchlistGroups {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return self }
        var copy = self
        for symbol in symbols where !copy.groups[index].symbols.contains(symbol) {
            copy.groups[index].symbols.append(symbol)
        }
        return copy
    }

    /// 从分组里移出，票仍在自选里。
    public func removing(_ symbols: Set<String>, from id: String) -> WatchlistGroups {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return self }
        var copy = self
        copy.groups[index].symbols.removeAll { symbols.contains($0) }
        return copy
    }

    /// 在组里拖动排序：offsets 和 destination 是组内的位置，同 SwiftUI 列表的 onMove。
    public func moving(in id: String, from offsets: IndexSet, to destination: Int) -> WatchlistGroups {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return self }
        var copy = self
        copy.groups[index].symbols = copy.groups[index].symbols.moving(from: offsets, to: destination)
        return copy
    }

    /// 在组里上移（-1）或下移（+1）一位：和 among 里相邻的那只交换位置（下拉菜单里传这一节显示的票，
    /// 跳过不显示在下拉菜单的，保证每次移动在菜单里都看得到；nil 是组里所有的票）。到头的、不在组里的原样返回。
    public func shifting(_ symbol: String, in id: String, by offset: Int, among members: Set<String>? = nil) -> WatchlistGroups {
        guard let index = groups.firstIndex(where: { $0.id == id }),
              let position = groups[index].symbols.firstIndex(of: symbol) else { return self }
        let symbols = groups[index].symbols
        let candidates = symbols.indices.filter { members?.contains(symbols[$0]) ?? true }
        guard let rank = candidates.firstIndex(of: position), candidates.indices.contains(rank + offset) else { return self }
        var copy = self
        copy.groups[index].symbols.swapAt(position, candidates[rank + offset])
        return copy
    }

    /// 移到组里最前。
    public func movingToFront(_ symbol: String, in id: String) -> WatchlistGroups {
        guard let index = groups.firstIndex(where: { $0.id == id }),
              let position = groups[index].symbols.firstIndex(of: symbol), position > 0 else { return self }
        var copy = self
        copy.groups[index].symbols.insert(copy.groups[index].symbols.remove(at: position), at: 0)
        return copy
    }
}

extension Array {
    /// 把 offsets 处的元素挪到 destination 之前，同 SwiftUI 列表 onMove 的约定（destination 按挪动前的位置算）。
    public func moving(from offsets: IndexSet, to destination: Int) -> [Element] {
        let moved = offsets.filter { indices.contains($0) }.map { self[$0] }
        var rest = enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        let target = destination - offsets.filter { $0 < destination }.count
        rest.insert(contentsOf: moved, at: Swift.min(Swift.max(target, 0), rest.count))
        return rest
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
    /// 当天到现在的最低价；还没成交（停牌、开盘前）或行情源没给时为 nil。用来判断 3 日新低。
    public let low: Double?
    /// 今开、当日最高和累计成交量（手）。通达信自编指数不使用这些字段。
    public let open: Double?
    public let high: Double?
    public let volume: Double?

    public init(symbol: String, name: String, price: String, previousClose: String,
                change: String, changePercent: Double, time: Date?, amount: Double? = nil, low: Double? = nil,
                open: Double? = nil, high: Double? = nil, volume: Double? = nil) {
        self.symbol = symbol
        self.name = name
        self.price = price
        self.previousClose = previousClose
        self.change = change
        self.changePercent = changePercent
        self.time = time
        self.amount = amount
        self.low = low.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.open = open
        self.high = high
        self.volume = volume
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
