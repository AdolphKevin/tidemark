import AppKit

/// 程序坞图标的两套图样，见 app/icon/make-icon.swift。
enum AppIconStyle: String, CaseIterable {
    case subtle, vivid
}

/// Tidemark 平时是菜单栏 App（不在程序坞、不在 ⌘Tab 里）。打开结构窗口或自选管理窗口时临时成为普通 App，
/// 窗口才能用 ⌘Tab 切回来；最后一个窗口关掉后回到只有菜单栏图标。
@MainActor
enum DockPresence {
    private static var observer: NSObjectProtocol?

    /// 程序坞和 ⌘Tab 里的图标，设置窗口里选。改了立即换上。
    static var icon = AppIconStyle.subtle {
        didSet { applyIcon() }
    }

    /// 显示窗口前调用：成为普通 App 并切到前台。
    static func show() {
        watchClosing()
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
            applyIcon()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 低调图标就是应用包的图标（访达、通知也用它），设为 nil 即恢复；醒目图标只在运行时换上。
    /// 不改应用包里的图标文件：改了会破坏签名。
    private static func applyIcon() {
        switch icon {
        case .subtle:
            NSApp.applicationIconImage = nil
        case .vivid:
            NSApp.applicationIconImage = Bundle.main.url(forResource: "AppIconVivid", withExtension: "icns")
                .flatMap(NSImage.init(contentsOf:))
        }
    }

    private static func watchClosing() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { _ in
            // willClose 时窗口还算可见，等它关完再看。
            DispatchQueue.main.async { MainActor.assumeIsolated { hideIfIdle() } }
        }
    }

    /// 还有标题栏窗口开着（含缩到程序坞的）就留在 ⌘Tab 里；都关了才回到菜单栏 App。
    private static func hideIfIdle() {
        let open = NSApp.windows.contains { $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized) }
        if !open, NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
    }
}
