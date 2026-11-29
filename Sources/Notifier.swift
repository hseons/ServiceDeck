import AppKit
import Foundation
import UserNotifications

/// 系统通知封装。
///
/// 只在 app bundle 里用 UserNotifications（`UNUserNotificationCenter.current()`
/// 在无 bundle 的 CLI 进程里会直接崩）；拿不到授权或注册失败时退回 osascript，
/// 保证「服务挂了要提醒」这件事在任何签名状态下都还在。
enum Notifier {

    /// 第一次开启提醒时调用。返回是否已获得授权。
    static func requestAuthorization() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// 当前授权状态，用于界面上给一句准话，而不是让用户以为开了但收不到。
    static func authorizationStatus(_ done: @escaping (String) -> Void) {
        guard Bundle.main.bundleIdentifier != nil else {
            done("未打包运行，提醒走系统脚本")
            return
        }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let text: String
            switch settings.authorizationStatus {
            case .authorized, .provisional: text = "已授权"
            case .denied: text = "已被系统拒绝，去「系统设置 › 通知」里打开"
            case .notDetermined: text = "等待授权"
            @unknown default: text = "未知"
            }
            DispatchQueue.main.async { done(text) }
        }
    }

    static func post(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else {
            return osascript(title: title, body: body)
        }
        // 被拒绝时 add 不会报错，只是静默丢弃 —— 必须先查状态再决定走哪条通道，
        // 否则界面上「提醒已开」而实际一条都收不到。
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let ok = settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
            guard ok else {
                osascript(title: title, body: body)
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { error in
                if error != nil { osascript(title: title, body: body) }
            }
        }
    }

    /// 授权被拒后系统不会再弹框，只能把用户送到设置页。
    static func openSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        if let url { NSWorkspace.shared.open(url) }
    }

    /// 后备通道：不依赖 bundle 与签名，代价是点通知不会聚焦到本应用。
    private static func osascript(title: String, body: String) {
        let t = escape(title)
        let b = escape(body)
        _ = Shell.run(Bin.osascript, ["-e", "display notification \"\(b)\" with title \"\(t)\""])
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
