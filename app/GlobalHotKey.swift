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
}

/// 展开、收起下拉菜单的全局快捷键可选项（用户 2026-12-09 要求，默认 ⌃⌥H）。
/// 用 ⌃⌥ 组合，和隐藏行情的 ⌃⌥⌘ 组合分开，同一个字母也不冲突。
enum MenuHotKeyChoice: String, CaseIterable {
    case controlOptionH, controlOptionJ, controlOptionK, off

    var letter: String? {
        switch self {
        case .controlOptionH: return "h"
        case .controlOptionJ: return "j"
        case .controlOptionK: return "k"
        case .off: return nil
        }
    }

    var keyCode: UInt32? {
        switch self {
        case .controlOptionH: return UInt32(kVK_ANSI_H)
        case .controlOptionJ: return UInt32(kVK_ANSI_J)
        case .controlOptionK: return UInt32(kVK_ANSI_K)
        case .off: return nil
        }
    }

    var title: String {
        guard let letter else { return "关闭" }
        return "⌃⌥" + letter.uppercased()
    }

    static let carbonModifiers = UInt32(controlKey | optionKey)
}

/// 用 Carbon 的 RegisterEventHotKey 注册系统级快捷键，不需要辅助功能权限。
/// 对象释放时注销。每个对象一个编号，处理器只认自己编号的按键：几个快捷键同时注册时，
/// 每个处理器都会收到所有快捷键的事件，不认编号的话按一个会触发全部。
@MainActor
final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: @MainActor () -> Void
    private nonisolated let id: UInt32
    private static var nextID: UInt32 = 1

    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping @MainActor () -> Void) {
        self.action = action
        id = Self.nextID
        Self.nextID += 1
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var pressed = EventHotKeyID()
            let read = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                         nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            // 不是自己的快捷键，交给下一个处理器。
            guard read == noErr, pressed.signature == GlobalHotKey.signature, pressed.id == hotKey.id else {
                return OSStatus(eventNotHandledErr)
            }
            MainActor.assumeIsolated { hotKey.action() }
            return noErr
        }, 1, &eventType, context, &handlerRef)
        guard installed == noErr else { return nil }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let registered = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard registered == noErr else {
            if let handlerRef { RemoveEventHandler(handlerRef) }
            handlerRef = nil
            return nil
        }
    }

    nonisolated static let signature = OSType(0x4B4E_504E)  // 'KNPN'

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
