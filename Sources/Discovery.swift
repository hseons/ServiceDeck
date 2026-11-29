import Foundation

// MARK: - 扫描结果

struct ScanResult {
    var items: [ServiceItem]
    var notes: [String]
}

// MARK: - 发现层

enum Discovery {

    static let home = NSHomeDirectory()

    static var userAgentDirs: [String] {
        ["\(home)/Library/LaunchAgents"]
    }
    static var globalAgentDirs: [String] {
        ["/Library/LaunchAgents"]
    }
    static var daemonDirs: [String] {
        ["/Library/LaunchDaemons"]
    }

    // MARK: 主入口（后台线程调用）

    static func scan(includeSystem: Bool) -> ScanResult {
        var notes: [String] = []

        // 1. launchctl list —— 一次拿全部 label 的 pid / last exit
        let listed = launchctlList()
        // 2. 被 disable 的 label
        let disabled = disabledLabels()
        // 3. 进程树 + 端口（TCP LISTEN 与 UDP 绑定并行查）
        let procs = ProcessTable.snapshot()
        let children = ProcessTable.childrenMap(procs)
        let bindings = PortTable.bindings()
        let tcpPortsByPid = bindings.tcp
        let udpPortsByPid = bindings.udp

        var items: [ServiceItem] = []
        var coveredPids: Set<Int> = []

        // 4. brew services
        let brewItems = brewServices()
        let brewLabels = Set(brewItems.compactMap { $0.key.isEmpty ? nil : "homebrew.mxcl." + $0.key })
        items.append(contentsOf: brewItems)

        // 5. plist 定义的服务
        struct DirSpec { let dir: String; let kind: ServiceKind }
        var specs: [DirSpec] = []
        specs.append(contentsOf: userAgentDirs.map { DirSpec(dir: $0, kind: .launchAgent) })
        specs.append(contentsOf: globalAgentDirs.map { DirSpec(dir: $0, kind: .launchAgent) })
        specs.append(contentsOf: daemonDirs.map { DirSpec(dir: $0, kind: .launchDaemon) })

        for spec in specs {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: spec.dir) else { continue }
            for name in names where name.hasSuffix(".plist") {
                let path = spec.dir + "/" + name
                guard let plist = readPlist(path) else {
                    notes.append("plist 解析失败: \(path)")
                    continue
                }
                let label = (plist["Label"] as? String) ?? (name as NSString).deletingPathExtension
                // brew 托管的 plist 已在 brew 条目里，跳过避免重复
                if brewLabels.contains(label) { continue }

                let pid = listed[label]?.pid
                let lastExit = listed[label]?.status
                var state: ServiceState
                if disabled.contains(label) {
                    state = .disabled
                } else if let pid {
                    state = .running
                    coveredPids.insert(pid)
                } else if listed[label] == nil {
                    state = .notLoaded
                } else if let lastExit, lastExit != 0 {
                    state = .error
                } else {
                    state = .stopped
                }
                // plist 里 Disabled=true 也算禁用
                if (plist["Disabled"] as? Bool) == true, state != .running { state = .disabled }

                var item = ServiceItem(
                    id: "\(spec.kind.rawValue)|\(label)",
                    key: label,
                    displayName: label,
                    kind: spec.kind,
                    state: state
                )
                item.pid = pid
                item.lastExit = lastExit
                item.plistPath = path
                item.arguments = (plist["ProgramArguments"] as? [String]) ?? []
                item.program = plist["Program"] as? String
                item.stdoutPath = plist["StandardOutPath"] as? String
                item.stderrPath = plist["StandardErrorPath"] as? String
                item.runAtLoad = (plist["RunAtLoad"] as? Bool) ?? false
                item.keepAlive = keepAliveFlag(plist["KeepAlive"])
                item.workingDirectory = plist["WorkingDirectory"] as? String

                // 端口：实际监听端口（进程及后代）与「配置里声明的端口」分开记，
                // 避免未运行的服务把别人正在用的端口显示成自己的。
                var listening = Set<Int>()
                var udpBound = Set<Int>()
                if let pid {
                    let pids = ProcessTable.descendants(of: pid, table: procs, children: children)
                    for p in pids {
                        listening.formUnion(tcpPortsByPid[p] ?? [])
                        udpBound.formUnion(udpPortsByPid[p] ?? [])
                    }
                }
                item.ports = listening.sorted()
                item.udpPorts = udpBound.sorted()
                if let pid {
                    item.childProcesses = childProcesses(of: pid, table: procs, children: children)
                }
                item.configPorts = declaredPorts(item.arguments + [item.program ?? ""])
                    .subtracting(listening.union(udpBound)).sorted()
                items.append(item)
            }
        }

        // 5.5 launchd 里有注册、但 plist 文件已不存在（残留/僵尸条目）—— 先登记 pid，避免与下面的独立进程条目重复
        let coveredLabels = Set(items.map { $0.key })
        for (label, listed) in listed where !coveredLabels.contains(label) {
            guard !label.hasPrefix("com.apple.") else { continue }
            guard !label.hasPrefix("application.") else { continue }   // 应用 XPC 入口，噪音
            guard !label.hasPrefix("com.openssh.") else { continue }
            var state: ServiceState
            if disabled.contains(label) {
                state = .disabled
            } else if let pid = listed.pid {
                state = .running
                coveredPids.insert(pid)
            } else if let st = listed.status, st != 0 {
                state = .error
            } else {
                state = .notLoaded
            }
            var item = ServiceItem(
                id: "LaunchAgent|\(label)",
                key: label,
                displayName: label,
                kind: .launchAgent,
                state: state
            )
            item.pid = listed.pid
            item.lastExit = listed.status
            item.plistPath = nil
            if let pid = listed.pid {
                let pids = ProcessTable.descendants(of: pid, table: procs, children: children)
                var ports = Set<Int>()
                var udp = Set<Int>()
                for p in pids {
                    ports.formUnion(tcpPortsByPid[p] ?? [])
                    udp.formUnion(udpPortsByPid[p] ?? [])
                }
                item.ports = ports.sorted()
                item.udpPorts = udp.sorted()
                if let ep = ProcessTable.executablePath(pid: pid) { item.program = ep }
                item.childProcesses = childProcesses(of: pid, table: procs, children: children)
            }
            item.commandLine = "（已注册但 plist 已不存在，可能是残留条目）"
            items.append(item)
        }

        // 6. 没有被任何 launchd 服务覆盖的监听进程（TCP + UDP）
        var candidatePids = Set(tcpPortsByPid.keys)
        candidatePids.formUnion(udpPortsByPid.keys)

        for pid in candidatePids {
            guard !coveredPids.contains(pid) else { continue }
            guard let info = procs[pid] else { continue }
            // 已被某个运行中服务当作子进程覆盖的，也算覆盖
            var coveredByService = false
            for item in items where item.pid != nil {
                if let ip = item.pid,
                   ProcessTable.descendants(of: ip, table: procs, children: children).contains(pid) {
                    coveredByService = true
                    break
                }
            }
            if coveredByService { continue }
            if !includeSystem && isSystemProcess(info) { continue }
            // 端口全在忽略清单里的跳过
            let tcp = (tcpPortsByPid[pid] ?? []).filter { !ignorePorts.contains($0) }
            let udp = (udpPortsByPid[pid] ?? []).filter { !ignorePorts.contains($0) }
            if tcp.isEmpty && udp.isEmpty { continue }

            let execPath = ProcessTable.executablePath(pid: pid) ?? info.command
            var name = URL(fileURLWithPath: execPath).lastPathComponent
            if name.isEmpty || name == "." { name = info.command }
            var item = ServiceItem(
                id: "Process|\(pid)",
                key: "pid:\(pid)",
                displayName: name,
                kind: .process,
                state: .running
            )
            item.pid = pid
            item.program = execPath
            item.commandLine = info.args.isEmpty ? execPath : info.args
            item.ports = tcp.sorted()
            item.udpPorts = udp.sorted()
            items.append(item)
        }

        // 7. 去噪：过滤掉苹果系统 agent/daemon（除非勾选显示系统项）
        if !includeSystem {
            items = items.filter { !isSystemLabel($0) }
        }

        return ScanResult(items: items, notes: notes)
    }

    // MARK: 子进程树

    /// 深度优先列出 root 的后代（不含自身）。限制层数与条数，避免个别服务
    /// 拉起上百个 worker 时把详情面板撑爆。
    static func childProcesses(of root: Int, table: [Int: ProcInfo], children: [Int: [Int]],
                               maxDepth: Int = 4, maxCount: Int = 20) -> [ChildProc] {
        var out: [ChildProc] = []
        var queue: [(pid: Int, depth: Int)] = (children[root] ?? []).sorted().map { ($0, 1) }
        var head = 0
        while head < queue.count && out.count < maxCount {
            let (pid, depth) = queue[head]
            head += 1
            guard let info = table[pid] else { continue }
            let path = ProcessTable.executablePath(pid: pid)
            var name = path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? info.command
            if name.isEmpty || name == "." { name = info.command }
            out.append(ChildProc(pid: pid, ppid: info.ppid, name: name,
                                 command: info.args.isEmpty ? info.command : info.args,
                                 depth: depth))
            if depth < maxDepth {
                queue.append(contentsOf: (children[pid] ?? []).sorted().map { ($0, depth + 1) })
            }
        }
        return out
    }

    // MARK: launchctl list

    struct Listed { var pid: Int?; var status: Int? }

    static func launchctlList() -> [String: Listed] {
        let r = Shell.run(Bin.launchctl, ["list"])
        var map: [String: Listed] = [:]
        for line in r.out.split(separator: "\n", omittingEmptySubsequences: true) {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 3 else { continue }
            let pidStr = String(cols[0]).trimmingCharacters(in: .whitespaces)
            let stStr = String(cols[1]).trimmingCharacters(in: .whitespaces)
            let label = String(cols[2]).trimmingCharacters(in: .whitespaces)
            // 首行表头 "PID\tStatus\tLabel"，label 不会含空白
            guard !label.isEmpty, !label.contains(" "), label != "Label" else { continue }
            guard Int(pidStr) != nil || Int(stStr) != nil else { continue }
            map[label] = Listed(pid: Int(pidStr), status: Int(stStr))
        }
        return map
    }

    // MARK: disabled

    static func disabledLabels() -> Set<String> {
        var set: Set<String> = []
        let r = Shell.run(Bin.launchctl, ["print-disabled", "gui/\(getuid())"])
        // 输出形如:  "com.foo.bar" => disabled
        func absorb(_ text: String) {
            for line in text.split(separator: "\n") {
                let s = line.trimmingCharacters(in: .whitespaces)
                guard s.hasSuffix("=> disabled") || s.hasSuffix("=> true") else { continue }
                guard s.hasPrefix("\"") else { continue }
                if let endQuote = s.dropFirst().firstIndex(of: "\"") {
                    set.insert(String(s[s.index(after: s.startIndex)..<endQuote]))
                }
            }
        }
        absorb(r.out)
        absorb(Shell.run(Bin.launchctl, ["print-disabled", "system"]).out)
        return set
    }

    // MARK: brew services

    private static var brewCache: (date: Date, items: [ServiceItem])?
    private static let brewLock = NSLock()

    /// brew 命令约 0.5s，且会顺带清理状态；60 秒内复用结果
    static func brewServices(force: Bool = false) -> [ServiceItem] {
        brewLock.lock()
        if !force, let c = brewCache, Date().timeIntervalSince(c.date) < 60 {
            brewLock.unlock()
            return c.items
        }
        brewLock.unlock()
        let items = brewServicesUncached()
        brewLock.lock()
        brewCache = (Date(), items)
        brewLock.unlock()
        return items
    }

    static func brewServicesUncached() -> [ServiceItem] {
        guard FileManager.default.isExecutableFile(atPath: Bin.brew) else { return [] }
        let r = Shell.run(Bin.brew, ["services", "list", "--json"], timeout: 25)
        guard let data = r.out.data(using: .utf8),
              let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return []
        }
        var items: [ServiceItem] = []
        for entry in arr {
            guard let name = entry["name"] as? String else { continue }
            let status = (entry["status"] as? String) ?? "none"
            var item = ServiceItem(
                id: "Homebrew|\(name)",
                key: name,
                displayName: name,
                kind: .brew,
                state: brewState(status)
            )
            item.brewName = name
            item.brewFile = entry["file"] as? String
            item.plistPath = item.brewFile
            item.pid = entry["pid"] as? Int
            item.lastExit = entry["exit_code"] as? Int
            item.user = (entry["user"] as? String) ?? NSUserName()
            items.append(item)
        }
        return items
    }

    static func brewState(_ s: String) -> ServiceState {
        switch s.lowercased() {
        case "started": return .running
        case "stopped": return .stopped
        case "error": return .error
        case "scheduled": return .running
        case "none": return .notLoaded
        default: return .unknown
        }
    }

    // MARK: plist

    static func readPlist(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            return nil
        }
        return obj as? [String: Any]
    }

    static func keepAliveFlag(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let d = v as? [String: Any] { return !d.isEmpty }
        return false
    }

    // MARK: 端口推断

    /// 从命令行参数里推断服务"声明"的端口
    static func declaredPorts(_ args: [String]) -> Set<Int> {
        var out: Set<Int> = []
        let joined = args.joined(separator: " ")
        guard !joined.isEmpty else { return out }
        let patterns = [
            #"PORT\s*=\s*(\d{2,5})"#,
            #"(?:127\.0\.0\.1|localhost|0\.0\.0\.0|\[::1\]|::1):(\d{2,5})"#,
            #"--port[= ](\d{2,5})"#
        ]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            let ns = joined as NSString
            for m in re.matches(in: joined, range: NSRange(location: 0, length: ns.length)) {
                guard m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: joined) else { continue }
                if let port = Int(joined[r]), port > 0, port <= 65535 { out.insert(port) }
            }
            if !out.isEmpty { break }
        }
        return out
    }

    // MARK: 系统项过滤

    /// 系统进程（苹果自带），端口噪音主要来自它们
    static func isSystemProcess(_ info: ProcInfo) -> Bool {
        let c = info.command
        if c.hasPrefix("/System/") || c.hasPrefix("/usr/libexec/") || c.hasPrefix("/usr/sbin/") { return true }
        let name = URL(fileURLWithPath: c).lastPathComponent
        return systemCommands.contains(name)
    }

    static let systemCommands: Set<String> = [
        "ControlCenter", "rapportd", "sharingd", "identityservicesd", "remoted",
        "AirPlayUIAgent", "universalaccessd", "cloudpaird", "mDNSResponder",
        "configd", "netbiosd", "Siri", "assistantd", "nehelper", "wifid",
        "apachectl", "cupsd", "screensharingd", "ARDAgent"
    ]

    /// 系统 label 与端口噪音
    static let systemLabelPrefixes = [
        "com.apple.", "com.openssh.ssh-agent", "application.com.apple."
    ]

    static func isSystemLabel(_ item: ServiceItem) -> Bool {
        if item.kind == .process { return false }
        let l = item.key
        for p in systemLabelPrefixes where l.hasPrefix(p) { return true }
        return false
    }

    /// 纯系统占用的端口（AirPlay/隔空投送等），独立进程列表里默认忽略
    static let ignorePorts: Set<Int> = [5000, 7000, 5353, 49152, 62078]
}
