import Foundation

private let LoginsP = ProcessInfo.processInfo.environment["SERVICEDECK_APP_PATH"] ?? "/Applications/ServiceDeck.app"

/// 命令行自检：不打开界面也能验证开机自启的开关逻辑。
///   SERVICEDECK_APP_PATH=/path/to/ServiceDeck.app build/loginitem enable
@main
struct LoginItemCLI {
    static func main() {
        let cmd = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "status"
        switch cmd {
        case "enable":
            let r = LoginItem.enable()
            print(r.ok ? "ok  \(r.message)" : "FAIL \(r.message)")
            print("plist: \(LoginItem.plistPath)")
            exit(r.ok ? 0 : 1)
        case "disable":
            let r = LoginItem.disable()
            print(r.ok ? "ok  \(r.message)" : "FAIL \(r.message)")
            exit(r.ok ? 0 : 1)
        case "print":
            print(LoginItem.plist(for: LoginsP))
            exit(0)
        case "status":
            print(LoginItem.isEnabled ? "enabled" : "disabled")
            print("app:   \(LoginItem.configuredAppPath ?? LoginItem.appPath)")
            print("plist: \(LoginItem.plistPath)")
        default:
            print("usage: loginitem status|enable|disable")
            exit(2)
        }
    }
}
