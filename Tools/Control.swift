import Foundation

// 命令行自检工具：验证「开关控制」链路是否真的生效
// 用法: control <start|stop|restart|enable|disable|kill> <label>

@main
struct ControlCLI {
    static func main() {
        let a = CommandLine.arguments
        guard a.count >= 3 else {
            print("用法: control <start|stop|restart|enable|disable|kill> <label>")
            exit(2)
        }
        guard let action = ServiceAction(rawValue: a[1]) else {
            print("未知动作: \(a[1])")
            exit(2)
        }
        let target = a[2]
        let scan = Discovery.scan(includeSystem: true)
        guard let item = scan.items.first(where: { $0.key == target || $0.id == target }) else {
            print("找不到服务: \(target)")
            let near = scan.items.filter { $0.key.contains(target) }.map(\.key)
            if !near.isEmpty { print("相近的: \(near.joined(separator: ", "))") }
            exit(1)
        }

        print("目标  \(item.key)")
        print("      来源=\(item.kind.rawValue)  状态=\(item.state.rawValue)  PID=\(item.pid.map(String.init) ?? "-")")
        if let p = item.plistPath { print("      plist=\(p)") }

        let r = Controller.perform(action, on: item)
        print("动作  \(action.title)")
        print("结果  \(r.ok ? "成功" : "失败")  \(r.message)")

        // 操作后再扫一次，确认状态真的变了
        Thread.sleep(forTimeInterval: 1.0)
        let after = Discovery.scan(includeSystem: true)
        if let now = after.items.first(where: { $0.key == item.key }) {
            print("复检  \(now.state.rawValue)  PID=\(now.pid.map(String.init) ?? "-")")
        } else {
            print("复检  服务已不在列表中")
        }
    }
}
