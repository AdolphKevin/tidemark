import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI
import TidemarkCore

/// 设置窗口里存在偏好设置里的几项。开机自动启动存在系统的登录项里，见 LoginItem。
struct Preferences: Equatable {
    var nameStyle: NameStyle
    var colorStyle: ColorStyle
    var refreshSeconds: Int
    var hideQuotes: Bool
    /// nil 是关闭。
    var hotKey: Shortcut?
    var menuHotKey: Shortcut?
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
    /// 录快捷键期间暂停全局快捷键（true），录完恢复（false）。
    let suspendHotKeys: (Bool) -> Void
}

/// 设置窗口里录的是哪个快捷键。
enum ShortcutSlot {
    case hide, menu

    var keyPath: WritableKeyPath<Preferences, Shortcut?> {
        self == .hide ? \.hotKey : \.menuHotKey
    }

    var fallback: Shortcut { self == .hide ? .defaultHide : .defaultMenu }

    var other: ShortcutSlot { self == .hide ? .menu : .hide }

    var name: String { self == .hide ? "隐藏行情" : "展开菜单" }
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
    /// 正在录的快捷键；nil 是没在录。
    @Published private(set) var recording: ShortcutSlot?
    /// 录下的组合不能用的原因，录的时候显示在那一项下面。
    @Published private(set) var recordingProblem: String?
    private var keyMonitor: Any?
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

    // MARK: - 录快捷键

    func startRecording(_ slot: ShortcutSlot) {
        stopRecording()
        recording = slot
        access.suspendHotKeys(true)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.record(event) ? nil : event
        }
    }

    func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        recordingProblem = nil
        guard recording != nil else { return }
        recording = nil
        access.suspendHotKeys(false)
        hotKeyProblem = access.hotKeyProblem()
        menuHotKeyProblem = access.menuHotKeyProblem()
    }

    /// 能恢复默认：现在不是默认值，默认值也没和另一个快捷键撞上（另一个可能被改成了这个默认值）。
    func canRestoreDefault(_ slot: ShortcutSlot) -> Bool {
        prefs[keyPath: slot.keyPath] != slot.fallback
            && slot.fallback.problem(conflictingWith: prefs[keyPath: slot.other.keyPath], otherName: slot.other.name) == nil
    }

    func restoreDefault(_ slot: ShortcutSlot) {
        stopRecording()
        update { $0[keyPath: slot.keyPath] = slot.fallback }
    }

    /// 处理录制时的一次按键；吃掉了返回 true。Esc 取消，⌫ 关闭这个快捷键，其余按校验规则录下或说明为什么不行。
    private func record(_ event: NSEvent) -> Bool {
        guard let slot = recording else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: Shortcut.Modifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        let keyCode = Int(event.keyCode)
        if modifiers.isEmpty, keyCode == kVK_Escape {
            stopRecording()
            return true
        }
        if modifiers.isEmpty, keyCode == kVK_Delete || keyCode == kVK_ForwardDelete {
            update { $0[keyPath: slot.keyPath] = nil }
            stopRecording()
            return true
        }
        let shortcut = Shortcut(keyCode: keyCode, modifiers: modifiers)
        if let problem = shortcut.problem(conflictingWith: prefs[keyPath: slot.other.keyPath], otherName: slot.other.name) {
            recordingProblem = problem
            return true
        }
        update { $0[keyPath: slot.keyPath] = shortcut }
        stopRecording()
        return true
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
                ShortcutRow(model: model, slot: .hide, title: "隐藏快捷键（全局）",
                            note: "在任何程序里按下都能隐藏或重新显示", problem: model.hotKeyProblem)
            }

            Section("下拉菜单") {
                ShortcutRow(model: model, slot: .menu, title: "展开菜单快捷键（全局）",
                            note: "在任何程序里按下都能展开下拉菜单，菜单开着时再按一次收起", problem: model.menuHotKeyProblem)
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
        // 录快捷键时切到别的窗口或关掉窗口，就不录了，免得全局快捷键一直停着。
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            model.stopRecording()
        }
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

/// 一个可自定义的全局快捷键：点按钮开始录，按下组合键录好。
struct ShortcutRow: View {
    @ObservedObject var model: SettingsModel
    let slot: ShortcutSlot
    let title: String
    let note: String
    /// 注册失败（被别的程序占用）的说明。
    let problem: String?

    var body: some View {
        let recording = model.recording == slot
        let current = model.prefs[keyPath: slot.keyPath]
        LabeledContent {
            HStack(spacing: 6) {
                Button(recording ? "请按下快捷键…" : current?.displayTitle ?? "已关闭") {
                    recording ? model.stopRecording() : model.startRecording(slot)
                }
                .frame(minWidth: 110)
                if !recording, model.canRestoreDefault(slot) {
                    Button("恢复默认") { model.restoreDefault(slot) }
                }
            }
        } label: {
            Text(title)
            Text(note)
        }
        if recording {
            Text(model.recordingProblem ?? "按住 ⌃、⌥、⌘ 中的两个再按一个键（功能键带一个就行）；按 Esc 取消，按 ⌫ 关闭这个快捷键")
                .font(.callout)
                .foregroundStyle(model.recordingProblem == nil ? Color.secondary : Color.red)
        } else if let problem {
            Text(problem)
                .font(.callout)
                .foregroundStyle(.red)
        }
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
