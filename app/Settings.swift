import Foundation
import TidemarkCore

/// 设置和自选列表，存在 UserDefaults（偏好设置域 local.tidemark）。
@MainActor
final class Settings {
    private let defaults = UserDefaults.standard

    /// 改名前（看盘，local.kanpan）存设置的偏好设置域。
    private static let legacyDomain = "local.kanpan"
    private static let keys = ["watchlist", "nameStyle", "colorStyle", "rapidEnabled", "rapidMinutes",
                               "rapidPercent", "alertSound", "hotKey", "menuHotKey", "refreshSeconds", "hideQuotes", "appIcon"]

    init() {
        migrateLegacyDefaults()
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
        }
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

    var hotKey: HotKeyChoice {
        get { defaults.string(forKey: "hotKey").flatMap(HotKeyChoice.init(rawValue:)) ?? .controlOptionCommandH }
        set { defaults.set(newValue.rawValue, forKey: "hotKey") }
    }

    /// 展开、收起下拉菜单的全局快捷键，默认 ⌃⌥H。
    var menuHotKey: MenuHotKeyChoice {
        get { defaults.string(forKey: "menuHotKey").flatMap(MenuHotKeyChoice.init(rawValue:)) ?? .controlOptionH }
        set { defaults.set(newValue.rawValue, forKey: "menuHotKey") }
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
                    hideQuotes: hideQuotes, hotKey: hotKey, menuHotKey: menuHotKey, appIcon: appIcon)
    }
}
