import AppKit
import ServiceManagement
import SwiftUI
import TidemarkCore

/// 设置窗口里存在偏好设置里的几项。开机自动启动存在系统的登录项里，见 LoginItem。
struct Preferences: Equatable {
    var nameStyle: NameStyle
    var colorStyle: ColorStyle
    var refreshSeconds: Int
    var hideQuotes: Bool
    var hotKey: HotKeyChoice
    var menuHotKey: MenuHotKeyChoice
    var appIcon: AppIconStyle
}

/// 设置窗口读写设置的入口，由 StatusController 提供：保存后菜单栏、刷新定时和全局快捷键立即跟着变。
struct PreferencesAccess {
    let load: () -> Preferences
    let save: (Preferences) -> Void
    /// 全局快捷键没注册上时的说明，注册上了或已关闭为 nil。
    let hotKeyProblem: () -> String?
    /// 展开菜单的快捷键没注册上时的说明。
    let menuHotKeyProblem: () -> String?
}

/// 开机自动启动，用系统的登录项。
enum LoginItem {
    enum State { case off, on, needsApproval }

    static var state: State {
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    /// 打开或关闭；失败时返回系统给的原因。
    static func set(_ on: Bool) -> String? {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

@MainActor
final class SettingsModel: ObservableObject {
    @Published private(set) var prefs: Preferences
    @Published private(set) var hotKeyProblem: String?
    @Published private(set) var menuHotKeyProblem: String?
    @Published private(set) var loginItem = LoginItem.state
    @Published private(set) var loginItemProblem: String?

    private let access: PreferencesAccess

    init(access: PreferencesAccess) {
        self.access = access
        prefs = access.load()
        hotKeyProblem = access.hotKeyProblem()
        menuHotKeyProblem = access.menuHotKeyProblem()
    }

    /// 设置在窗口外变了（按全局快捷键隐藏或显示行情、在系统设置里改了登录项）后，重新读一遍。
    func reload() {
        prefs = access.load()
        hotKeyProblem = access.hotKeyProblem()
        menuHotKeyProblem = access.menuHotKeyProblem()
        loginItem = LoginItem.state
    }

    func update(_ change: (inout Preferences) -> Void) {
        var next = prefs
        change(&next)
        guard next != prefs else { return }
        prefs = next
        access.save(next)
        hotKeyProblem = access.hotKeyProblem()
        menuHotKeyProblem = access.menuHotKeyProblem()
    }

    func setLaunchAtLogin(_ on: Bool) {
        let failure = LoginItem.set(on)
        loginItem = LoginItem.state
        // 等用户在系统设置里允许时系统也会报错，窗口里另有说明和按钮，不再显示这条报错。
        loginItemProblem = loginItem == .needsApproval ? nil : failure
        if on, loginItem == .needsApproval { LoginItem.openSystemSettings() }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section("菜单栏") {
                Picker("名称显示", selection: binding(\.nameStyle)) {
                    Text("全称").tag(NameStyle.full)
                    Text("简称（前两个字）").tag(NameStyle.short)
                    Text("不显示名称").tag(NameStyle.hidden)
                }
                Picker("颜色", selection: binding(\.colorStyle)) {
                    Text("低调：暗灰，涨跌微带红绿").tag(ColorStyle.subtle)
                    Text("低调：暗灰，不分涨跌").tag(ColorStyle.subtleMono)
                    Text("醒目：红涨绿跌").tag(ColorStyle.redUp)
                    Text("醒目：绿涨红跌").tag(ColorStyle.greenUp)
                    Text("醒目：白色，不分涨跌").tag(ColorStyle.none)
                }
                Picker(selection: binding(\.refreshSeconds)) {
                    ForEach(Settings.refreshChoices, id: \.self) { seconds in
                        Text("\(seconds) 秒").tag(seconds)
                    }
                } label: {
                    Text("刷新间隔")
                    Text("只在 9:25–11:30、13:00–15:00 内刷新，其他时间不刷新")
                }
            }

            Section("图标") {
                Picker(selection: binding(\.appIcon)) {
                    Text("低调：灰色浪纹").tag(AppIconStyle.subtle)
                    Text("醒目：红绿 K 线").tag(AppIconStyle.vivid)
                } label: {
                    Text("程序坞图标")
                    Text("开着窗口时程序坞和 ⌘Tab 里显示的图标；访达和通知里始终是低调图标")
                }
            }

            Section("隐藏行情") {
                Toggle(isOn: binding(\.hideQuotes)) {
                    Text("隐藏菜单栏行情")
                    Text("菜单栏只留一个图标；隐藏期间的提醒先不弹出，重新显示时一起发出")
                }
                Picker(selection: binding(\.hotKey)) {
                    ForEach(HotKeyChoice.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                } label: {
                    Text("隐藏快捷键（全局）")
                    Text("在任何程序里按下都能隐藏或重新显示")
                }
                if let problem = model.hotKeyProblem {
                    Text(problem)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }

            Section("下拉菜单") {
                Picker(selection: binding(\.menuHotKey)) {
                    ForEach(MenuHotKeyChoice.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                } label: {
                    Text("展开菜单快捷键（全局）")
                    Text("在任何程序里按下都能展开下拉菜单，菜单开着时再按一次收起")
                }
                if let problem = model.menuHotKeyProblem {
                    Text(problem)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }

            Section("启动") {
                Toggle("开机自动启动", isOn: Binding(
                    get: { model.loginItem != .off },
                    set: { model.setLaunchAtLogin($0) }))
                if model.loginItem == .needsApproval {
                    HStack {
                        Text("还要在系统设置的「登录项」里允许潮痕，开机才会启动")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("去系统设置允许") { LoginItem.openSystemSettings() }
                    }
                }
                if let problem = model.loginItemProblem {
                    Text("无法更改开机自动启动：" + problem)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        // 从系统设置切回来时，登录项可能已经在那边改过。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.reload()
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<Preferences, Value>) -> Binding<Value> {
        Binding(get: { model.prefs[keyPath: keyPath] },
                set: { value in model.update { $0[keyPath: keyPath] = value } })
    }
}

@MainActor
final class SettingsWindowController: NSWindowController {
    let model: SettingsModel

    init(model: SettingsModel) {
        self.model = model
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
        window.title = "设置"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func present() {
        model.reload()
        if window?.isVisible != true { window?.center() }
        DockPresence.show()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
