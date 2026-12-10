import Carbon.HIToolbox
import Foundation

/// 用户自己录的全局快捷键：一个按键加修饰键（用户 2026-12-09 要求可自定义）。
/// 隐藏行情、展开菜单两个快捷键都用它；关闭时设置里存 nil。
public struct Shortcut: Equatable, Hashable, Sendable {
    /// 物理按键的编号（kVK_*），和键盘布局无关。
    public let keyCode: Int
    public let modifiers: Modifiers

    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)

        /// 按苹果菜单的顺序：⌃⌥⇧⌘。
        public var symbols: String {
            var text = ""
            if contains(.control) { text += "⌃" }
            if contains(.option) { text += "⌥" }
            if contains(.shift) { text += "⇧" }
            if contains(.command) { text += "⌘" }
            return text
        }

        /// ⌃、⌥、⌘ 里按了几个；⇧ 不算，它只是换大小写。
        var strongCount: Int {
            [Modifiers.control, .option, .command].filter(contains).count
        }
    }

    public init(keyCode: Int, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public static let defaultHide = Shortcut(keyCode: kVK_ANSI_H, modifiers: [.control, .option, .command])
    public static let defaultMenu = Shortcut(keyCode: kVK_ANSI_H, modifiers: [.control, .option])

    /// 给 RegisterEventHotKey 的修饰键。
    public var carbonModifiers: UInt32 {
        var flags = 0
        if modifiers.contains(.control) { flags |= controlKey }
        if modifiers.contains(.option) { flags |= optionKey }
        if modifiers.contains(.shift) { flags |= shiftKey }
        if modifiers.contains(.command) { flags |= cmdKey }
        return UInt32(flags)
    }

    /// 显示用的写法，如「⌃⌥H」。字母、数字、符号键的字随键盘布局变，由调用方按当前布局给出；
    /// 给不出时用这里的美式键盘写法。
    public func title(keyName: (Int) -> String? = { _ in nil }) -> String {
        modifiers.symbols + (Self.specialKeyNames[keyCode] ?? keyName(keyCode) ?? Self.ansiNames[keyCode] ?? "键\(keyCode)")
    }

    // MARK: - 校验

    /// 录下的组合不能用的原因；能用时为 nil。other 是另一个快捷键，两个不能一样。
    public func problem(conflictingWith other: Shortcut?, otherName: String) -> String? {
        if let reserved = Self.reserved[self] {
            return "\(title()) 是系统的「\(reserved)」快捷键，按了不会到潮痕，请换一个"
        }
        // 一个都不按（只有 ⇧ 也算）时全局快捷键会把这个键从打字里抢走；按一个就行（用户 2026-12-10 去掉了至少两个的限制）。
        if modifiers.strongCount == 0 {
            return "至少要按住 ⌃、⌥、⌘ 中的一个"
        }
        if self == other { return "和\(otherName)的快捷键一样，请换一个" }
        return nil
    }

    /// 系统占用的组合：注册时系统不一定报错，但按了到不了潮痕。只列带 ⌃⌥⌘ 的，
    /// 一个都不带的已经被上面的规则挡住。
    static let reserved: [Shortcut: String] = [
        Shortcut(keyCode: kVK_Space, modifiers: [.command]): "聚焦搜索",
        Shortcut(keyCode: kVK_Space, modifiers: [.control]): "切换输入法",
        Shortcut(keyCode: kVK_Tab, modifiers: [.command]): "切换程序",
        Shortcut(keyCode: kVK_Tab, modifiers: [.shift, .command]): "切换程序",
        Shortcut(keyCode: kVK_UpArrow, modifiers: [.control]): "调度中心",
        Shortcut(keyCode: kVK_DownArrow, modifiers: [.control]): "应用程序窗口",
        Shortcut(keyCode: kVK_LeftArrow, modifiers: [.control]): "向左移动一个空间",
        Shortcut(keyCode: kVK_RightArrow, modifiers: [.control]): "向右移动一个空间",
        Shortcut(keyCode: kVK_ANSI_3, modifiers: [.shift, .command]): "截屏",
        Shortcut(keyCode: kVK_ANSI_4, modifiers: [.shift, .command]): "截取所选部分",
        Shortcut(keyCode: kVK_ANSI_5, modifiers: [.shift, .command]): "截屏和录屏",
        Shortcut(keyCode: kVK_ANSI_Q, modifiers: [.control, .command]): "锁定屏幕",
        Shortcut(keyCode: kVK_ANSI_F, modifiers: [.control, .command]): "全屏",
        Shortcut(keyCode: kVK_Space, modifiers: [.control, .command]): "表情与符号",
        Shortcut(keyCode: kVK_Space, modifiers: [.option, .command]): "访达搜索",
        Shortcut(keyCode: kVK_Escape, modifiers: [.option, .command]): "强制退出",
        Shortcut(keyCode: kVK_ANSI_D, modifiers: [.option, .command]): "隐藏或显示程序坞",
        Shortcut(keyCode: kVK_ANSI_H, modifiers: [.option, .command]): "隐藏其他程序",
        Shortcut(keyCode: kVK_ANSI_D, modifiers: [.control, .command]): "查询词典",
        Shortcut(keyCode: kVK_ANSI_8, modifiers: [.option, .command]): "缩放",
        Shortcut(keyCode: kVK_ANSI_Equal, modifiers: [.option, .command]): "放大",
        Shortcut(keyCode: kVK_ANSI_Minus, modifiers: [.option, .command]): "缩小",
        Shortcut(keyCode: kVK_ANSI_3, modifiers: [.control, .shift, .command]): "截屏到剪贴板",
        Shortcut(keyCode: kVK_ANSI_4, modifiers: [.control, .shift, .command]): "截取所选部分到剪贴板",
        Shortcut(keyCode: kVK_ANSI_5, modifiers: [.control, .shift, .command]): "截屏",
        Shortcut(keyCode: kVK_ANSI_Q, modifiers: [.option, .shift, .command]): "立即退出登录",
    ]

    /// 不随键盘布局变的键。
    static let specialKeyNames: [Int: String] = {
        var names: [Int: String] = [
            kVK_Space: "空格", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
            kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        ]
        let fKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                     kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        for (index, key) in fKeys.enumerated() { names[key] = "F\(index + 1)" }
        return names
    }()

    /// 美式键盘上字母、数字、符号键的字，键盘布局给不出时用。
    static let ansiNames: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F",
        kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
        kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R",
        kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
        kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",",
        kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ANSI_Grave: "`",
    ]

    // MARK: - 存取

    /// 存进偏好设置的写法：「按键编号:修饰键」，如「4:11」；关闭存「off」。
    public static func storageValue(_ shortcut: Shortcut?) -> String {
        guard let shortcut else { return "off" }
        return "\(shortcut.keyCode):\(shortcut.modifiers.rawValue)"
    }

    /// 读偏好设置。没存过（nil 或看不懂）返回 .missing，调用方再看旧版的选项或用默认值。
    public enum Stored: Equatable {
        case missing
        case off
        case on(Shortcut)
    }

    public static func stored(_ value: String?) -> Stored {
        guard let value else { return .missing }
        if value == "off" { return .off }
        let parts = value.split(separator: ":")
        guard parts.count == 2, let key = Int(parts[0]), let raw = Int(parts[1]), key >= 0, raw > 0, raw < 16
        else { return .missing }
        return .on(Shortcut(keyCode: key, modifiers: Modifiers(rawValue: raw)))
    }

    /// 只能从几个固定选项里挑的旧版设置（hotKey、menuHotKey 存的选项名）换算过来。
    public static func legacy(_ raw: String?) -> Stored {
        switch raw {
        case "controlOptionCommandH": return .on(Shortcut(keyCode: kVK_ANSI_H, modifiers: [.control, .option, .command]))
        case "controlOptionCommandJ": return .on(Shortcut(keyCode: kVK_ANSI_J, modifiers: [.control, .option, .command]))
        case "controlOptionCommandK": return .on(Shortcut(keyCode: kVK_ANSI_K, modifiers: [.control, .option, .command]))
        case "controlOptionH": return .on(Shortcut(keyCode: kVK_ANSI_H, modifiers: [.control, .option]))
        case "controlOptionJ": return .on(Shortcut(keyCode: kVK_ANSI_J, modifiers: [.control, .option]))
        case "controlOptionK": return .on(Shortcut(keyCode: kVK_ANSI_K, modifiers: [.control, .option]))
        case "off": return .off
        default: return .missing
        }
    }
}
