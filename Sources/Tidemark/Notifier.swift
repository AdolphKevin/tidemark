import AppKit
import TidemarkCore
import UserNotifications

/// 发系统通知。第一次使用时向系统申请通知权限。
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private(set) var status: UNAuthorizationStatus = .notDetermined
    var onStatusChange: (() -> Void)?

    func setUp() {
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            if let error { NSLog("潮痕：申请通知权限出错：%@", error.localizedDescription) }
            NSLog("潮痕：通知权限 %@", granted ? "已允许" : "未允许")
            Task { @MainActor in self?.refreshStatus() }
        }
    }

    func refreshStatus() {
        center.getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            Task { @MainActor in
                guard let self else { return }
                self.status = status
                self.onStatusChange?()
            }
        }
    }

    var isDenied: Bool { status == .denied }

    /// heldSince 不为空表示这条提醒在隐藏行情期间触发、现在才发，正文里注明触发时间。
    func post(_ event: AlertEvent, sound: Bool, heldSince: Date? = nil) {
        var body = event.body
        if let heldSince {
            body = "\(Self.timeFormatter.string(from: heldSince)) 隐藏行情期间触发：" + body
        }
        post(id: "\(event.symbol)-\(event.title)-\(UUID().uuidString)",
             title: event.title, body: body, sound: sound)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "HH:mm"
        return f
    }()

    func postTest(sound: Bool) {
        post(id: "test-\(Date().timeIntervalSince1970)", title: "潮痕 测试提醒",
             body: "能看到这条，说明到价提醒和异动提醒都能正常弹出。", sound: sound)
    }

    private func post(id: String, title: String, body: String, sound: Bool) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        center.add(request) { error in
            if let error { NSLog("潮痕：发送通知失败：%@", error.localizedDescription) }
        }
    }

    static func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // 潮痕是菜单栏程序，通知要在它「在前台」时也照样弹出。
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
