import Foundation

// 命令行自检：不开 GUI，直接 dump 发现层的扫描结果
@main
struct Dump {
    static func main() {
        let args = CommandLine.arguments
        let includeSystem = args.contains("--system")

        let t0 = Date()
        let r = Discovery.scan(includeSystem: includeSystem)
        let dt = Date().timeIntervalSince(t0)

        print(String(format: "扫描耗时 %.2fs  共 %d 项\n", dt, r.items.count))
        print(String(format: "%-13@ %-10@ %-6@ %-8@ %-4@ %-44@ %@",
                     "KIND" as NSString, "STATE" as NSString, "PID" as NSString,
                     "PORTS" as NSString, "KIDS" as NSString, "LABEL" as NSString, "LOG" as NSString))

        let sorted = r.items.sorted {
            if $0.kind.rawValue != $1.kind.rawValue { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.displayName < $1.displayName
        }
        for i in sorted {
            let tcp = i.ports.map(String.init)
            let udp = i.udpPorts.map { "\($0)/udp" }
            let ports = (tcp + udp).isEmpty ? "-" : (tcp + udp).joined(separator: ",")
            let pid = i.pid.map(String.init) ?? "-"
            print(String(format: "%-13@ %-10@ %-6@ %-8@ %-4d %-44@ %@",
                         i.kind.rawValue as NSString,
                         i.state.rawValue as NSString,
                         pid as NSString,
                         ports as NSString,
                         i.childProcesses.count,
                         i.displayName as NSString,
                         (i.logPath != nil ? "y" : "-") as NSString))
        }

        if !r.notes.isEmpty {
            print("\nnotes:")
            for n in r.notes { print("  - \(n)") }
        }

        // 统计
        let byKind = Dictionary(grouping: r.items, by: { $0.kind })
        print("\n汇总:")
        for k in ServiceKind.allCases {
            let list = byKind[k] ?? []
            let running = list.filter { $0.isRunning }.count
            print("  \(k.title): \(list.count) 项, 运行中 \(running)")
        }
    }
}
