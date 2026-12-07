import AppKit
import Carbon.HIToolbox

/// 隐藏行情的全局快捷键可选项。都用 ⌃⌥⌘ 组合，很少和别的程序冲突。
enum HotKeyChoice: String, CaseIterable {
    case controlOptionCommandH, controlOptionCommandJ, controlOptionCommandK, off

    var letter: String? {
        switch self {
        case .controlOptionCommandH: return "h"
        case .controlOptionCommandJ: return "j"
        case .controlOptionCommandK: return "k"
        case .off: return nil
        }
    }

    var keyCode: UInt32? {
        switch self {
        case .controlOptionCommandH: return UInt32(kVK_ANSI_H)
        case .controlOptionCommandJ: return UInt32(kVK_ANSI_J)
        case .controlOptionCommandK: return UInt32(kVK_ANSI_K)
        case .off: return nil
        }
    }

    var title: String {
        guard let letter else { return "关闭" }
        return "⌃⌥⌘" + letter.uppercased()
    }

    static let carbonModifiers = UInt32(controlKey | optionKey | cmdKey)
    static let menuModifiers: NSEvent.ModifierFlags = [.control, .option, .command]
}

/// 用 Carbon 的 RegisterEventHotKey 注册系统级快捷键，不需要辅助功能权限。
/// 对象释放时注销。
@MainActor
final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: @MainActor () -> Void

    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping @MainActor () -> Void) {
        self.action = action
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { hotKey.action() }
            return noErr
        }, 1, &eventType, context, &handlerRef)
        guard installed == noErr else { return nil }

        let id = EventHotKeyID(signature: OSType(0x4B4E_504E), id: 1)  // 'KNPN'
        let registered = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard registered == noErr else {
            if let handlerRef { RemoveEventHandler(handlerRef) }
            handlerRef = nil
            return nil
        }
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
