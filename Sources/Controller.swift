import Foundation

// MARK: - 控制层

enum Controller {

    static var uid: uid_t { getuid() }
    static var guiDomain: String { "gui/\(getuid())" }

    /// shell 安全引用：只在需要 shell 语义（管理员授权）时使用
    static func quote(_ s: String) -> String {
        if s.isEmpty { return "''" }
        if s.allSatisfy({ $0.isLetter || $0.isNumber || "-_./:=@".contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: 入口

    static func perform(_ action: ServiceAction, on item: ServiceItem) -> ActionResult {
        switch item.kind {
        case .launchAgent: return launchd(action, item, domain: guiDomain, root: false)
        case .launchDaemon: return launchd(action, item, domain: "system", root: true)
        case .brew: return brew(action, item)
        case .process: return process(action, item)
        }
    }

    // MARK: launchd

    static func launchd(_ action: ServiceAction, _ item: ServiceItem, domain: String, root: Bool) -> ActionResult {
        let label = item.key
        let target = "\(domain)/\(label)"
        let plist = item.plistPath

        func run(_ args: [String]) -> ShellResult {
            if root {
                let cmd = ([Bin.launchctl] + args).map(quote).joined(separator: " ")
                return Shell.sudo(cmd)
            }
            return Shell.run(Bin.launchctl, args)
        }

        // 判定当前是否已加载（print 退出码 0 = 已加载）
        let loaded = Shell.run(Bin.launchctl, ["print", target]).ok

        switch action {
        case .start:
            // 1) 若被禁用，先启用
            var log: [String] = []
            if item.state == .disabled {
                let r = run(["enable", target])
                log.append("enable → \(r.ok ? "ok" : r.combined)")
            }
            // 2) 未加载则 bootstrap
            if !loaded {
                guard let plist, FileUtil.exists(plist) else {
                    return ActionResult(ok: false, message: "找不到 plist 文件，无法加载", action: action, target: label)
                }
                let r = run(["bootstrap", domain, plist])
                log.append("bootstrap → \(r.ok ? "ok" : r.combined)")
                if !r.ok && !r.err.contains("already bootstrapped") {
                    return ActionResult(ok: false, message: log.joined(separator: "\n"), action: action, target: label)
                }
            }
            // 3) 拉起
            let r = run(["kickstart", "-k", target])
            log.append("kickstart → \(r.ok ? "ok" : r.combined)")
            return ActionResult(ok: r.ok, message: log.joined(separator: "\n"), action: action, target: label)

        case .stop:
            guard loaded else {
                return ActionResult(ok: true, message: "服务未加载，无需停止", action: action, target: label)
            }
            let r = run(["bootout", target])
            return ActionResult(ok: r.ok, message: r.ok ? "已停止并卸载" : r.combined, action: action, target: label)

        case .restart:
            if loaded {
                let r = run(["kickstart", "-k", target])
                return ActionResult(ok: r.ok, message: r.ok ? "已重启" : r.combined, action: action, target: label)
            }
            return launchd(.start, item, domain: domain, root: root)

        case .enable:
            let r = run(["enable", target])
            if !loaded, let plist, FileUtil.exists(plist) {
                _ = run(["bootstrap", domain, plist])
            }
            return ActionResult(ok: r.ok, message: r.ok ? "已启用" : r.combined, action: action, target: label)

        case .disable:
            var log = ""
            if loaded {
                let b = run(["bootout", target])
                log = b.ok ? "" : b.combined
            }
            let r = run(["disable", target])
            return ActionResult(ok: r.ok, message: r.ok ? "已禁用" : (log + "\n" + r.combined), action: action, target: label)

        case .kill:
            guard let pid = item.pid else {
                return ActionResult(ok: false, message: "没有运行中的进程", action: action, target: label)
            }
            let r = Shell.run(Bin.kill, ["-TERM", "\(pid)"])
            return ActionResult(ok: r.ok, message: r.ok ? "已发送 TERM 到 \(pid)" : r.combined, action: action, target: label)
        }
    }

    // MARK: brew

    static func brew(_ action: ServiceAction, _ item: ServiceItem) -> ActionResult {
        guard let name = item.brewName else {
            return ActionResult(ok: false, message: "缺少 formula 名", action: action, target: item.key)
        }
        guard FileManager.default.isExecutableFile(atPath: Bin.brew) else {
            return ActionResult(ok: false, message: "未找到 Homebrew", action: action, target: name)
        }
        let sub: String
        switch action {
        case .start, .enable: sub = "start"
        case .stop, .disable: sub = "stop"
        case .restart: sub = "restart"
        case .kill: sub = "stop"
        }
        let r = Shell.run(Bin.brew, ["services", sub, name], timeout: 90)
        if action == .disable {
            _ = Shell.run(Bin.launchctl, ["disable", "\(guiDomain)/homebrew.mxcl.\(name)"])
        }
        if action == .enable {
            _ = Shell.run(Bin.launchctl, ["enable", "\(guiDomain)/homebrew.mxcl.\(name)"])
        }
        return ActionResult(
            ok: r.ok,
            message: r.ok ? "brew services \(sub) \(name)" : r.combined,
            action: action,
            target: name
        )
    }

    // MARK: 独立进程

    static func process(_ action: ServiceAction, _ item: ServiceItem) -> ActionResult {
        guard let pid = item.pid else {
            return ActionResult(ok: false, message: "进程已不存在", action: action, target: item.key)
        }
        switch action {
        case .start, .restart, .enable:
            return ActionResult(ok: false,
                                message: "独立进程没有守护配置，无法由本应用拉起。若需常驻，请先把它做成 LaunchAgent。",
                                action: action, target: item.key)
        case .stop, .kill, .disable:
            let r = Shell.run(Bin.kill, ["-TERM", "\(pid)"])
            return ActionResult(ok: r.ok,
                                message: r.ok ? "已发送 TERM 到 PID \(pid)" : r.combined,
                                action: action, target: item.key)
        }
    }

    // MARK: 辅助

    /// 打开日志文件所在目录
    static func revealLog(_ path: String) {
        Shell.run(Bin.open, ["-R", path])
    }

    static func openPlist(_ path: String) {
        Shell.run(Bin.open, ["-t", path])
    }
}
