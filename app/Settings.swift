import Foundation
import TidemarkCore

/// 设置和自选列表，存在 UserDefaults（偏好设置域 local.tidemark）。
@MainActor
final class Settings {
    private let defaults = UserDefaults.standard

    /// 改名前（看盘，local.kanpan）存设置的偏好设置域。
    private static let legacyDomain = "local.kanpan"
    private static let keys = ["watchlist", "nameStyle", "colorStyle", "rapidEnabled", "rapidMinutes",
                               "rapidPercent", "alertSound", "hotKey", "menuHotKey", "hideShortcut", "menuShortcut", "refreshSeconds", "hideQuotes", "appIcon"]

    init() {
        migrateLegacyDefaults()
        createInitialGroups()
    }

    /// 还没有自选分组时按代码建「指数」「自选」两组并存下来，之后新加的票不再按代码自动归组。
    private func createInitialGroups() {
        guard defaults.object(forKey: "watchlistGroups") == nil else { return }
        storeGroups(.initial(for: watchlist))
    }

    /// 第一次以新名字启动、还没有任何设置时，把旧域里的自选和设置搬过来。旧域保留不删。
    private func migrateLegacyDefaults() {
        guard let domain = Bundle.main.bundleIdentifier, domain != Self.legacyDomain,
              defaults.persistentDomain(forName: domain)?.isEmpty ?? true,
              let legacy = defaults.persistentDomain(forName: Self.legacyDomain)
        else { return }
        for key in Self.keys {
            if let value = legacy[key] { defaults.set(value, forKey: key) }
        }
    }

    static let defaultWatchlist = [
        Security(symbol: "sh000001", name: "上证指数"),
        Security(symbol: "sz399001", name: "深证成指"),
        Security(symbol: "sz399006", name: "创业板指"),
    ]

    var watchlist: [Security] {
        get {
            guard let data = defaults.data(forKey: "watchlist"),
                  let list = try? JSONDecoder().decode([Security].self, from: data)
            else { return Self.defaultWatchlist }
            return list
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "watchlist")
            // 从自选中删除的票跟着离开所有分组，免得以后重新加回来时又出现在原来的分组里。
            let stored = storedGroups
            let pruned = stored.pruned(to: newValue)
            if pruned != stored { storeGroups(pruned) }
        }
    }

    /// 自选分组。读出来时已去掉不在自选里的票（tidemark-cli 只写 watchlist，不碰这一项）。
    var watchlistGroups: WatchlistGroups {
        get { storedGroups.pruned(to: watchlist) }
        set { storeGroups(newValue.pruned(to: watchlist)) }
    }

    private var storedGroups: WatchlistGroups {
        guard let data = defaults.data(forKey: "watchlistGroups"),
              let groups = try? JSONDecoder().decode(WatchlistGroups.self, from: data)
        else { return .initial(for: watchlist) }
        return groups
    }

    private func storeGroups(_ groups: WatchlistGroups) {
        defaults.set(try? JSONEncoder().encode(groups), forKey: "watchlistGroups")
    }

    var nameStyle: NameStyle {
        get { defaults.string(forKey: "nameStyle").flatMap(NameStyle.init(rawValue:)) ?? .short }
        set { defaults.set(newValue.rawValue, forKey: "nameStyle") }
    }

    var colorStyle: ColorStyle {
        get { defaults.string(forKey: "colorStyle").flatMap(ColorStyle.init(rawValue:)) ?? .subtle }
        set { defaults.set(newValue.rawValue, forKey: "colorStyle") }
    }

    /// 异动提醒是否开启，默认开启。
    var rapidEnabled: Bool {
        get { defaults.object(forKey: "rapidEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "rapidEnabled") }
    }

    /// 异动提醒的分钟数和幅度，用户自己填，默认 5 分钟内涨跌超过 2%。
    var rapidSettings: RapidMoveRule {
        get {
            let minutes = defaults.object(forKey: "rapidMinutes") as? Int ?? RapidMoveRule.defaultRule.minutes
            let percent = defaults.object(forKey: "rapidPercent") as? Double ?? RapidMoveRule.defaultRule.percent
            return RapidMoveRule.clamped(minutes: minutes, percent: percent)
        }
        set {
            let rule = RapidMoveRule.clamped(minutes: newValue.minutes, percent: newValue.percent)
            defaults.set(rule.minutes, forKey: "rapidMinutes")
            defaults.set(rule.percent, forKey: "rapidPercent")
        }
    }

    /// 实际生效的异动规则，关闭时为 nil。
    var rapidRule: RapidMoveRule? { rapidEnabled ? rapidSettings : nil }

    /// 提醒时是否出声。默认不出声，只弹横幅。
    var alertSound: Bool {
        get { defaults.bool(forKey: "alertSound") }
        set { defaults.set(newValue, forKey: "alertSound") }
    }

    /// 隐藏行情的全局快捷键，默认 ⌃⌥⌘H；nil 是关闭。
    var hotKey: Shortcut? {
        get { shortcut(key: "hideShortcut", legacyKey: "hotKey", fallback: .defaultHide) }
        set { defaults.set(Shortcut.storageValue(newValue), forKey: "hideShortcut") }
    }

    /// 展开、收起下拉菜单的全局快捷键，默认 ⌃⌥H；nil 是关闭。
    var menuHotKey: Shortcut? {
        get { shortcut(key: "menuShortcut", legacyKey: "menuHotKey", fallback: .defaultMenu) }
        set { defaults.set(Shortcut.storageValue(newValue), forKey: "menuShortcut") }
    }

    /// 先读自定义的快捷键；没存过就换算只能选固定几项时存的选项名；都没有用默认值。
    private func shortcut(key: String, legacyKey: String, fallback: Shortcut) -> Shortcut? {
        var stored = Shortcut.stored(defaults.string(forKey: key))
        if stored == .missing { stored = Shortcut.legacy(defaults.string(forKey: legacyKey)) }
        switch stored {
        case .on(let shortcut): return shortcut
        case .off: return nil
        case .missing: return fallback
        }
    }

    static let refreshChoices = [3, 5, 10, 30]

    /// 交易时段内的刷新间隔（秒），默认 3 秒。时段外不刷新。
    var refreshSeconds: Int {
        get {
            let value = defaults.integer(forKey: "refreshSeconds")
            return Self.refreshChoices.contains(value) ? value : 3
        }
        set { defaults.set(newValue, forKey: "refreshSeconds") }
    }

    var hideQuotes: Bool {
        get { defaults.bool(forKey: "hideQuotes") }
        set { defaults.set(newValue, forKey: "hideQuotes") }
    }

    /// 程序坞和 ⌘Tab 里的图标，默认低调。
    var appIcon: AppIconStyle {
        get { defaults.string(forKey: "appIcon").flatMap(AppIconStyle.init(rawValue:)) ?? .subtle }
        set { defaults.set(newValue.rawValue, forKey: "appIcon") }
    }

    /// 设置窗口里显示的那几项的当前值。
    var preferences: Preferences {
        Preferences(nameStyle: nameStyle, colorStyle: colorStyle, refreshSeconds: refreshSeconds,
                    hideQuotes: hideQuotes, hotKey: hotKey, menuHotKey: menuHotKey, appIcon: appIcon,
                    rapidEnabled: rapidEnabled, rapid: rapidSettings, alertSound: alertSound)
    }
}
