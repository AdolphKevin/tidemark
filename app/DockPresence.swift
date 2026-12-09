import AppKit

/// Tidemark 平时是菜单栏 App（不在程序坞、不在 ⌘Tab 里）。打开结构窗口或自选管理窗口时临时成为普通 App，
/// 窗口才能用 ⌘Tab 切回来；最后一个窗口关掉后回到只有菜单栏图标。
@MainActor
enum DockPresence {
    private static var observer: NSObjectProtocol?

    /// 显示窗口前调用：成为普通 App 并切到前台。
    static func show() {
        watchClosing()
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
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
