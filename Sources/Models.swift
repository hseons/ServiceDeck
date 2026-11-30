import Foundation

// MARK: - 来源类型

enum ServiceKind: String, CaseIterable, Codable {
    case launchAgent = "LaunchAgent"
    case launchDaemon = "LaunchDaemon"
    case brew = "Homebrew"
    case process = "Process"

    var title: String {
        switch self {
        case .launchAgent: return "用户服务"
        case .launchDaemon: return "系统守护"
        case .brew: return "Homebrew"
        case .process: return "独立进程"
        }
    }

    var symbol: String {
        switch self {
        case .launchAgent: return "person.crop.circle"
        case .launchDaemon: return "gearshape.2"
        case .brew: return "shippingbox"
        case .process: return "terminal"
        }
    }

    /// 该来源是否需要管理员权限才能控制
    var needsRoot: Bool { self == .launchDaemon }
}

// MARK: - 运行状态

enum ServiceState: String, Codable {
    case running        // 有 PID
    case stopped        // 已注册但没跑
    case disabled       // 被 launchctl disable
    case notLoaded      // plist 在，但没 bootstrap
    case error          // 上次退出码非 0
    case unknown

    var title: String {
        switch self {
        case .running: return "运行中"
        case .stopped: return "已停止"
        case .disabled: return "已禁用"
        case .notLoaded: return "未加载"
        case .error: return "异常退出"
        case .unknown: return "未知"
        }
    }

    /// 0 = 绿, 1 = 灰, 2 = 橙, 3 = 红
    var level: Int {
        switch self {
        case .running: return 0
        case .stopped, .notLoaded, .disabled: return 1
        case .error: return 3
        case .unknown: return 2
        }
    }
}

// MARK: - 单个服务条目

/// 服务拉起的子进程。depth 从 1 开始，用于详情里做缩进。
struct ChildProc: Hashable, Identifiable {
    var pid: Int
    var ppid: Int
    var name: String
    var command: String
    var depth: Int

    var id: Int { pid }
}

struct ServiceItem: Identifiable, Hashable {
    var id: String              // kind + "|" + key
    var key: String             // launchd label / brew 名 / pid:<pid>
    var displayName: String
    var kind: ServiceKind
    var state: ServiceState

    var pid: Int? = nil
    var lastExit: Int? = nil
    var plistPath: String? = nil
    var program: String? = nil
    var arguments: [String] = []
    var stdoutPath: String? = nil
    var stderrPath: String? = nil
    var runAtLoad: Bool = false
    var keepAlive: Bool = false
    var workingDirectory: String? = nil

    /// 实际监听的 TCP 端口（来自 lsof，含子进程）
    var ports: [Int] = []
    /// 实际绑定的 UDP 端口（来自 lsof，含子进程）。
    /// UDP 没有 LISTEN 状态，同一个端口号和 TCP 是两个独立的 socket，冲突要分开算。
    var udpPorts: [Int] = []
    /// 配置里声明但当前未监听的端口（如 PORT=8795）
    var configPorts: [Int] = []
    /// 独立进程条目的命令行
    var commandLine: String? = nil
    /// brew services 的 formula 名
    var brewName: String? = nil
    /// brew 服务自带的 plist 路径（homebrew.mxcl.*）
    var brewFile: String? = nil

    var user: String = NSUserName()

    // MARK: 用户标注（来自 AnnotationStore，不参与扫描）
    var alias: String = ""
    var note: String = ""
    /// 跨来源的分组维度（「后端」「数据库」「项目 A」），来源分组替代不了它
    var tags: [String] = []

    // MARK: 端口冲突（同一协议下，同一端口被多个服务声明或占用）
    var conflictPorts: [Int] = []
    var conflictUDPPorts: [Int] = []

    var hasPortConflict: Bool { !conflictPorts.isEmpty || !conflictUDPPorts.isEmpty }
    /// 冲突端口的展示形式：`:8080` / `8080/udp`
    var conflictLabels: [String] {
        conflictPorts.map { ":\($0)" } + conflictUDPPorts.map { "\($0)/udp" }
    }

    // MARK: 子进程（launchd 服务拉起的进程树，深度优先）
    var childProcesses: [ChildProc] = []

    // MARK: 派生
    var isRunning: Bool { state == .running }

    /// 列表主标题：有别名用别名，否则用 label
    var title: String { alias.isEmpty ? displayName : alias }

    /// 有别名时把原始 label 作为副标题显示，否则为空
    var subLabel: String? { alias.isEmpty ? nil : displayName }

    var hasNote: Bool { !note.trimmingCharacters(in: .whitespaces).isEmpty }

    /// 是否带某个标签（大小写不敏感，跟 TagName.key 一致）
    func hasTag(_ name: String) -> Bool {
        let k = name.lowercased()
        return tags.contains { $0.lowercased() == k }
    }

    /// 需要用户看一眼：异常退出、或端口与别的服务冲突
    var needsAttention: Bool {
        if state == .error || hasPortConflict { return true }
        // 运行中的服务不关心上次退出码：launchd 会保留上一轮的退出码，
        // 一个正在跑的守护进程上次重启退过 1 是常态，报出来就是噪声。
        if isRunning { return false }
        return (lastExit ?? 0) != 0
    }

    /// 是否能被本应用控制
    var controllable: Bool {
        switch kind {
        case .launchAgent, .launchDaemon: return plistPath != nil || pid != nil
        case .brew: return brewName != nil
        case .process: return pid != nil
        }
    }

    var subtitle: String {
        var parts: [String] = []
        if let p = pid { parts.append("PID \(p)") }
        if let prog = program, !prog.isEmpty {
            let base = URL(fileURLWithPath: prog).lastPathComponent
            if !base.isEmpty, !displayName.localizedCaseInsensitiveContains(base) { parts.append(base) }
        }
        var exposed: [String] = ports.map { ":\($0)" }
        exposed += udpPorts.map { "\($0)/udp" }
        if !exposed.isEmpty { parts.append(exposed.joined(separator: ", ")) }
        else if !configPorts.isEmpty { parts.append("配置 :" + configPorts.map(String.init).joined(separator: ", :")) }
        if state == .error, let c = lastExit { parts.append("exit \(c)") }
        if kind == .brew, let n = brewName { parts.append(n) }
        return parts.joined(separator: "  ·  ")
    }

    var detailProgram: String {
        if let cl = commandLine, !cl.isEmpty { return cl }
        if !arguments.isEmpty { return arguments.joined(separator: " ") }
        return program ?? "—"
    }

    var logPath: String? {
        if let o = stdoutPath, !o.isEmpty { return o }
        if let e = stderrPath, !e.isEmpty { return e }
        return nil
    }
}

// MARK: - 排序

enum ServiceSort: String, CaseIterable {
    case state
    case name
    case kind
    case port

    var title: String {
        switch self {
        case .state: return "状态"
        case .name: return "名称"
        case .kind: return "类型"
        case .port: return "端口"
        }
    }
}

// MARK: - 操作类型

enum ServiceAction: String {
    case start, stop, restart, enable, disable, kill

    var title: String {
        switch self {
        case .start: return "启动"
        case .stop: return "停止"
        case .restart: return "重启"
        case .enable: return "启用"
        case .disable: return "禁用"
        case .kill: return "结束进程"
        }
    }
}

struct ActionResult {
    var ok: Bool
    var message: String
    var action: ServiceAction
    var target: String
    /// 覆盖 toast 标题（默认是「动作 · 目标」）；用于不属于某个服务的操作
    var title: String? = nil
}

// MARK: - 批量操作结果聚合

enum BatchSummary {
    /// 把多次 ActionResult 合并成一条给 toast 用的结果。
    static func make(_ results: [ActionResult], action: ServiceAction) -> ActionResult {
        if results.isEmpty {
            return ActionResult(ok: false, message: "没有可执行的服务", action: action,
                                target: "批量", title: "批量操作")
        }
        let failed = results.filter { !$0.ok }
        if failed.isEmpty {
            return ActionResult(ok: true, message: "\(results.count) 个服务已处理", action: action,
                                target: "批量", title: "批量操作")
        }
        let names = failed.prefix(3).map { $0.target }.joined(separator: "、")
        let rest = failed.count > 3 ? " 等 \(failed.count) 个" : ""
        let head = results.count == failed.count ? "全部失败" : "\(results.count - failed.count) 成功"
        return ActionResult(ok: false, message: "\(head)，\(failed.count) 失败：\(names)\(rest)",
                            action: action, target: "批量", title: "批量操作")
    }
}

// MARK: - 通知节流

/// 同一个服务短时间内反复退出（KeepAlive 抖动）只提醒一次，避免刷屏。
struct NotifyThrottle {
    private var lastSent: [String: Date] = [:]

    mutating func allow(_ key: String, now: Date = Date(), interval: TimeInterval = 600) -> Bool {
        if let last = lastSent[key], now.timeIntervalSince(last) < interval { return false }
        lastSent[key] = now
        return true
    }

    mutating func reset(_ key: String) { lastSent.removeValue(forKey: key) }
    mutating func resetAll() { lastSent.removeAll() }
}
