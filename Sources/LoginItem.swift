import Foundation

// MARK: - 开机自启
//
// 用用户级 LaunchAgent 实现，没有用 SMAppService：
// SMAppService 要求 app 有稳定的签名标识，本项目是 ad-hoc 签名 + 手工组 bundle，
// 注册容易失败且失败后状态不可见；LaunchAgent 就是一个 plist，
// 开没开、指向哪个路径、卸载是否干净全都看得见。

enum LoginItem {

    static let label = "io.github.hseons.servicedeck"

    static var plistPath: String {
        NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist"
    }

    /// 判断依据是「配置文件在不在」：登录时 launchd 会自动扫描这个目录，
    /// 文件在就等于下次登录会被拉起。
    static var isEnabled: Bool { FileUtil.exists(plistPath) }

    /// 正常情况就是 app 自己所在的 bundle；SERVICEDECK_APP_PATH 是给命令行自检用的，
    /// 让 `build/loginitem enable` 也能写出指向真实 .app 的配置。
    static var appPath: String {
        if let p = ProcessInfo.processInfo.environment["SERVICEDECK_APP_PATH"], !p.isEmpty {
            return p
        }
        return Bundle.main.bundlePath
    }

    /// 配置里实际指向的 app。status 要报这个，而不是「当前进程所在的 bundle」——
    /// 用 build/loginitem 查状态时，AppKit 的 bundlePath 是 build/，会误导人。
    static var configuredAppPath: String? {
        guard let data = FileManager.default.contents(atPath: plistPath),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = plist as? [String: Any],
              let args = dict["ProgramArguments"] as? [String],
              let idx = args.firstIndex(of: "-a"), idx + 1 < args.count
        else { return nil }
        return args[idx + 1]
    }

    private static var domain: String { "gui/\(getuid())" }

    // MARK: 开关

    @discardableResult
    static func enable() -> (ok: Bool, message: String) {
        let dir = (plistPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        do {
            try contents().write(toFile: plistPath, atomically: true, encoding: .utf8)
        } catch {
            return (false, "写入 \(plistPath) 失败：\(error.localizedDescription)")
        }

        // 立刻让 launchd 认识它。已经注册过的先摘掉，避免 bootstrap 报已存在。
        _ = Shell.run(Bin.launchctl, ["bootout", "\(domain)/\(label)"], timeout: 8)
        let r = Shell.run(Bin.launchctl, ["bootstrap", domain, plistPath], timeout: 8)
        if r.code != 0 {
            let detail = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            return (false, "已写入配置，但 launchctl bootstrap 失败：\(detail)")
        }
        return (true, "已开启开机自启")
    }

    @discardableResult
    static func disable() -> (ok: Bool, message: String) {
        _ = Shell.run(Bin.launchctl, ["bootout", "\(domain)/\(label)"], timeout: 8)
        if isEnabled {
            do {
                try FileManager.default.removeItem(atPath: plistPath)
            } catch {
                return (false, "删除 \(plistPath) 失败：\(error.localizedDescription)")
            }
        }
        return (true, "已关闭开机自启")
    }

    /// app 被移动过（比如从 build/ 装到了 /Applications）时，把 plist 里的路径改过来。
    /// 开机自启开着但路径指向一个不存在的 app，是最难自己发现的故障。
    static func syncPathIfNeeded() {
        guard isEnabled else { return }
        let want = contents()
        if let cur = try? String(contentsOfFile: plistPath, encoding: .utf8), cur == want { return }
        try? want.write(toFile: plistPath, atomically: true, encoding: .utf8)
        _ = Shell.run(Bin.launchctl, ["bootout", "\(domain)/\(label)"], timeout: 8)
        _ = Shell.run(Bin.launchctl, ["bootstrap", domain, plistPath], timeout: 8)
    }

    // MARK: 配置内容

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func contents() -> String { plist(for: appPath) }

    /// 生成配置文本。单独拆出来是为了能脱离 launchd 断言内容。
    static func plist(for path: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>/usr/bin/open</string>
                <string>-g</string>
                <string>-a</string>
                <string>\(xmlEscape(path))</string>
                <string>--args</string>
                <string>--silent</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>ProcessType</key>
            <string>Interactive</string>
            <key>LimitLoadToSessionType</key>
            <string>Aqua</string>
        </dict>
        </plist>

        """
    }
}

// MARK: - 运行期标志

enum AppRuntime {
    /// 由 LaunchAgent 拉起时带 --silent：只驻留菜单栏，不弹主窗口。
    static let silentLaunch = CommandLine.arguments.contains("--silent")
}
