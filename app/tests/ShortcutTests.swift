import Carbon.HIToolbox
import Foundation
import Testing
@testable import TidemarkCore

// 需求（用户 2026-12-09）：隐藏行情、展开菜单两个全局快捷键可以自己录；系统占用的组合按内置名单直接拒绝。
// 至少按住 ⌃⌥⌘ 中的一个（用户 2026-12-10 去掉了至少两个的限制），两个快捷键不能一样；旧版只能选固定几项的设置升级后照旧。

@Suite struct ShortcutRules {
    func key(_ code: Int, _ modifiers: Shortcut.Modifiers) -> Shortcut { Shortcut(keyCode: code, modifiers: modifiers) }

    @Test func defaultsAreAccepted() {
        #expect(Shortcut.defaultHide.problem(conflictingWith: .defaultMenu, otherName: "展开菜单") == nil)
        #expect(Shortcut.defaultMenu.problem(conflictingWith: .defaultHide, otherName: "隐藏行情") == nil)
    }

    @Test func reservedSystemShortcutsAreRejected() {
        #expect(key(kVK_ANSI_Q, [.control, .command]).problem(conflictingWith: nil, otherName: "")
                == "⌃⌘Q 是系统的「锁定屏幕」快捷键，按了不会到潮痕，请换一个")
        #expect(key(kVK_Space, [.option, .command]).problem(conflictingWith: nil, otherName: "")?.contains("访达搜索") == true)
        #expect(key(kVK_Escape, [.option, .command]).problem(conflictingWith: nil, otherName: "")?.contains("强制退出") == true)
        #expect(key(kVK_ANSI_4, [.control, .shift, .command]).problem(conflictingWith: nil, otherName: "")?.contains("截取") == true)
        // 只带一个修饰键的系统快捷键
        #expect(key(kVK_Space, [.command]).problem(conflictingWith: nil, otherName: "")
                == "⌘空格 是系统的「聚焦搜索」快捷键，按了不会到潮痕，请换一个")
        #expect(key(kVK_Tab, [.command]).problem(conflictingWith: nil, otherName: "")?.contains("切换程序") == true)
        #expect(key(kVK_UpArrow, [.control]).problem(conflictingWith: nil, otherName: "")?.contains("调度中心") == true)
        #expect(key(kVK_ANSI_4, [.shift, .command]).problem(conflictingWith: nil, otherName: "")?.contains("截取") == true)
    }

    @Test func oneOfControlOptionCommandIsEnough() {
        #expect(key(kVK_ANSI_J, [.option]).problem(conflictingWith: nil, otherName: "") == nil)
        #expect(key(kVK_ANSI_J, [.command]).problem(conflictingWith: nil, otherName: "") == nil)
        #expect(key(kVK_ANSI_J, [.control]).problem(conflictingWith: nil, otherName: "") == nil)
        #expect(key(kVK_ANSI_J, [.control, .shift]).problem(conflictingWith: nil, otherName: "") == nil)
        #expect(key(kVK_F5, [.control]).problem(conflictingWith: nil, otherName: "") == nil)
        #expect(key(kVK_ANSI_J, [.control, .option]).problem(conflictingWith: nil, otherName: "") == nil)
    }

    @Test func noneOfControlOptionCommandIsRejected() {
        let reason = "至少要按住 ⌃、⌥、⌘ 中的一个"
        #expect(key(kVK_ANSI_A, []).problem(conflictingWith: nil, otherName: "") == reason)
        #expect(key(kVK_ANSI_A, [.shift]).problem(conflictingWith: nil, otherName: "") == reason)  // ⇧ 不算
        #expect(key(kVK_F5, []).problem(conflictingWith: nil, otherName: "") == reason)
        #expect(key(kVK_F5, [.shift]).problem(conflictingWith: nil, otherName: "") == reason)
    }

    @Test func sameAsOtherShortcutIsRejected() {
        #expect(Shortcut.defaultMenu.problem(conflictingWith: .defaultMenu, otherName: "隐藏行情") == "和隐藏行情的快捷键一样，请换一个")
        #expect(Shortcut.defaultMenu.problem(conflictingWith: nil, otherName: "隐藏行情") == nil)
    }
}

@Suite struct ShortcutDisplay {
    @Test func titlesFollowAppleModifierOrder() {
        #expect(Shortcut.defaultHide.title() == "⌃⌥⌘H")
        #expect(Shortcut(keyCode: kVK_ANSI_K, modifiers: [.command, .shift, .option, .control]).title() == "⌃⌥⇧⌘K")
        #expect(Shortcut(keyCode: kVK_F12, modifiers: [.option]).title() == "⌥F12")
        #expect(Shortcut(keyCode: kVK_Space, modifiers: [.control, .option]).title() == "⌃⌥空格")
        #expect(Shortcut(keyCode: kVK_LeftArrow, modifiers: [.control, .option]).title() == "⌃⌥←")
    }

    /// 字母、数字键的字按键盘布局给；功能键、方向键这类不随布局变，不问布局。
    @Test func layoutNameOverridesOnlyLayoutKeys() {
        #expect(Shortcut(keyCode: kVK_ANSI_Q, modifiers: [.control, .option]).title(keyName: { _ in "A" }) == "⌃⌥A")
        #expect(Shortcut(keyCode: kVK_F1, modifiers: [.control]).title(keyName: { _ in "X" }) == "⌃F1")
        #expect(Shortcut(keyCode: 999, modifiers: [.control, .option]).title() == "⌃⌥键999")
    }
}

@Suite struct ShortcutStorage {
    @Test func roundTrip() {
        let shortcut = Shortcut(keyCode: kVK_ANSI_J, modifiers: [.control, .option])
        #expect(Shortcut.storageValue(shortcut) == "38:3")
        #expect(Shortcut.stored("38:3") == .on(shortcut))
        #expect(Shortcut.storageValue(nil) == "off")
        #expect(Shortcut.stored("off") == .off)
    }

    @Test func unreadableIsMissing() {
        for value in [nil, "", "abc", "38", "38:0", "38:16", "-1:3", "38:3:1"] as [String?] {
            #expect(Shortcut.stored(value) == .missing, "\(String(describing: value))")
        }
    }

    /// 只能选固定几项时存的选项名，升级后换成同样的组合。
    @Test func legacyChoicesCarryOver() {
        #expect(Shortcut.legacy("controlOptionCommandH") == .on(.defaultHide))
        #expect(Shortcut.legacy("controlOptionCommandK") == .on(Shortcut(keyCode: kVK_ANSI_K, modifiers: [.control, .option, .command])))
        #expect(Shortcut.legacy("controlOptionH") == .on(.defaultMenu))
        #expect(Shortcut.legacy("controlOptionJ") == .on(Shortcut(keyCode: kVK_ANSI_J, modifiers: [.control, .option])))
        #expect(Shortcut.legacy("off") == .off)
        #expect(Shortcut.legacy(nil) == .missing)
        #expect(Shortcut.legacy("whatever") == .missing)
    }

    @Test func carbonModifiers() {
        #expect(Shortcut.defaultHide.carbonModifiers == UInt32(controlKey | optionKey | cmdKey))
        #expect(Shortcut(keyCode: 0, modifiers: [.shift, .option]).carbonModifiers == UInt32(shiftKey | optionKey))
    }
}
