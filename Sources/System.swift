import Foundation
import Darwin

// MARK: - 进程执行

/// GUI 应用由 launchd 拉起时 PATH 极短，所有可执行文件一律用绝对路径。
enum Bin {
    static let launchctl = "/bin/launchctl"
    static let lsof      = "/usr/sbin/lsof"
    static let ps        = "/bin/ps"
    static let kill      = "/bin/kill"
    static let brew      = "/opt/homebrew/bin/brew"
    static let osascript = "/usr/bin/osascript"
    static let open      = "/usr/bin/open"
    static let plutil    = "/usr/bin/plutil"
    static let tail      = "/usr/bin/tail"
}

struct ShellResult {
    var code: Int32
    var out: String
    var err: String
    var ok: Bool { code == 0 }
    var combined: String {
        let e = err.trimmingCharacters(in: .whitespacesAndNewlines)
        let o = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if !e.isEmpty && !o.isEmpty { return o + "\n" + e }
        return e.isEmpty ? o : e
    }
}

enum Shell {
    /// 真实进程 PATH：GUI app 拿不到用户 shell 的 PATH，补全常用目录
    static var env: [String: String] {
        var e = ProcessInfo.processInfo.environment
        let extra = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:\(NSHomeDirectory())/.local/bin"
        let cur = e["PATH"] ?? ""
        e["PATH"] = cur.isEmpty ? extra : extra + ":" + cur
        e["HOME"] = NSHomeDirectory()
        e["LANG"] = "en_US.UTF-8"
        return e
    }

    @discardableResult
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 20) -> ShellResult {
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return ShellResult(code: 127, out: "", err: "找不到可执行文件: \(path)")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.environment = env

        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice

        do {
            try p.run()
        } catch {
            return ShellResult(code: 126, out: "", err: "无法执行 \(path): \(error.localizedDescription)")
        }

        // 关键：必须并发读 pipe。若先 waitUntilExit 再读，
        // 输出超过管道缓冲区（64KB）时子进程会阻塞在写，双方互锁。
        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let deadline = Date().addingTimeInterval(timeout)
        var timedOut = false
        while p.isRunning {
            if Date() > deadline {
                p.terminate()
                timedOut = true
                // 给 1 秒优雅退出，仍未结束则强杀
                let grace = Date().addingTimeInterval(1)
                while p.isRunning && Date() < grace { usleep(20_000) }
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
                break
            }
            usleep(15_000)
        }
        // 等 pipe 收尾（进程已退出，EOF 会立即到达）
        _ = group.wait(timeout: .now() + 3)

        let out = String(data: outData, encoding: .utf8) ?? ""
        let err = String(data: errData, encoding: .utf8) ?? ""
        if timedOut {
            return ShellResult(code: 124, out: out,
                               err: err + "\n(命令超时 \(Int(timeout))s: \(path) \(args.joined(separator: " ")))")
        }
        return ShellResult(code: p.terminationStatus, out: out, err: err)
    }

    /// 需要 shell 语义时用（管道、变量展开），调用方负责引号安全
    static func shell(_ script: String, timeout: TimeInterval = 20) -> ShellResult {
        run("/bin/zsh", ["-lc", script], timeout: timeout)
    }

    /// 需要管理员权限时弹系统授权框
    static func sudo(_ command: String) -> ShellResult {
        // 用 osascript 的 do shell script ... with administrator privileges
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        return run(Bin.osascript, ["-e", script], timeout: 120)
    }
}

// MARK: - 进程树

struct ProcInfo {
    var pid: Int
    var ppid: Int
    var command: String     // comm（可执行名）
    var args: String        // 完整命令行
}

enum ProcessTable {
    /// ps 一次拿全量，避免 N 次调用
    static func snapshot() -> [Int: ProcInfo] {
        let r = Shell.run(Bin.ps, ["-axo", "pid=,ppid=,comm=,args="])
        guard r.ok else { return [:] }
        var table: [Int: ProcInfo] = [:]
        for line in r.out.split(separator: "\n", omittingEmptySubsequences: true) {
            let s = line.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty else { continue }
            // pid ppid comm args...
            var rest = Substring(s)
            func nextToken() -> Substring? {
                rest = rest.drop(while: { $0 == " " })
                guard !rest.isEmpty else { return nil }
                let idx = rest.firstIndex(where: { $0 == " " }) ?? rest.endIndex
                let tok = rest[rest.startIndex..<idx]
                rest = rest[idx...]
                return tok
            }
            guard let pidTok = nextToken(), let pid = Int(pidTok),
                  let ppidTok = nextToken(), let ppid = Int(ppidTok) else { continue }
            let comm = String(nextToken() ?? "")
            let args = String(rest).trimmingCharacters(in: .whitespaces)
            table[pid] = ProcInfo(pid: pid, ppid: ppid, command: comm, args: args)
        }
        return table
    }

    /// 构建 ppid -> [pid]，用于查后代进程
    static func childrenMap(_ table: [Int: ProcInfo]) -> [Int: [Int]] {
        var m: [Int: [Int]] = [:]
        for (pid, info) in table {
            m[info.ppid, default: []].append(pid)
        }
        return m
    }

    /// 内核里的 comm 只有 16 字节，会被截断；proc_pidpath 能拿到完整可执行路径
    static func executablePath(pid: Int) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let r = proc_pidpath(Int32(pid), &buf, UInt32(buf.count))
        guard r > 0 else { return nil }
        let p = String(cString: buf)
        return p.isEmpty ? nil : p
    }

    /// 含自身的全部后代 PID
    static func descendants(of root: Int, table: [Int: ProcInfo], children: [Int: [Int]]) -> Set<Int> {
        var seen: Set<Int> = [root]
        var stack = [root]
        while let cur = stack.popLast() {
            for c in children[cur] ?? [] where !seen.contains(c) {
                seen.insert(c)
                stack.append(c)
            }
        }
        return seen
    }
}

// MARK: - 端口表

enum PortTable {

    /// 一次扫描拿到的两种协议绑定
    struct Bindings {
        var tcp: [Int: Set<Int>] = [:]
        var udp: [Int: Set<Int>] = [:]
    }

    /// TCP LISTEN 与 UDP 绑定并行查询。两条 lsof 各约 0.1–0.3 秒，
    /// 串行会把扫描时间直接翻倍。
    static func bindings() -> Bindings {
        var out = Bindings()
        let lock = NSLock()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let m = parse(endpoints(["-nP", "-iTCP", "-sTCP:LISTEN"]))
            lock.lock(); out.tcp = m; lock.unlock()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let m = parse(endpoints(["-nP", "-iUDP"]), udp: true)
            lock.lock(); out.udp = m; lock.unlock()
            group.leave()
        }

        group.wait()
        return out
    }

    static func endpoints(_ args: [String]) -> String {
        Shell.run(Bin.lsof, args + ["-F", "pcn"]).out
    }

    /// 解析 `lsof -F pcn` 输出：p=pid，n=地址。
    ///
    /// UDP 额外过滤：只保留绑在通配地址（`*`、`0.0.0.0`、`[::]`）或回环地址上的
    /// socket。客户端 socket 连出去之后会绑在具体出口 IP 上，不过滤的话
    /// 每个浏览器标签页都会往端口池里丢几个高位随机端口。
    static func parse(_ text: String, udp: Bool = false) -> [Int: Set<Int>] {
        var map: [Int: Set<Int>] = [:]
        var curPid: Int? = nil
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let s = String(line)
            guard let flag = s.first else { continue }
            let val = String(s.dropFirst())
            switch flag {
            case "p":
                curPid = Int(val)
            case "n":
                guard let pid = curPid, let port = portOf(val) else { continue }
                if udp && !isBoundAddress(val) { continue }
                map[pid, default: []].insert(port)
            default:
                break
            }
        }
        return map
    }

    /// 从 `*:7000` / `127.0.0.1:53` / `[::1]:56350` / `a:1->b:2` 里取本端端口
    static func portOf(_ name: String) -> Int? {
        let local = name.components(separatedBy: "->").first ?? name
        guard let colon = local.lastIndex(of: ":") else { return nil }
        guard let port = Int(local[local.index(after: colon)...]), port > 0 else { return nil }
        return port
    }

    /// UDP 的「绑定」判断：通配或回环地址算服务端绑定，具体出口地址算客户端连接
    static func isBoundAddress(_ name: String) -> Bool {
        let local = name.components(separatedBy: "->").first ?? name
        guard let colon = local.lastIndex(of: ":") else { return false }
        let host = String(local[local.startIndex..<colon])
        if host.isEmpty || host == "*" || host == "0.0.0.0" || host == "[::]" || host == "::" {
            return true
        }
        return host.hasPrefix("127.") || host == "[::1]" || host == "::1"
    }
}

// MARK: - 文件工具

enum FileUtil {
    /// 读文件尾部 N 字节（日志可能很大）
    static func tail(path: String, maxBytes: Int = 200_000) -> String {
        guard let fh = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? fh.seek(toOffset: start)
        let data = fh.readDataToEndOfFile()
        guard let s = String(data: data, encoding: .utf8) else {
            return String(data: data, encoding: .isoLatin1) ?? ""
        }
        return start > 0 ? "…(仅显示最后 \(maxBytes / 1024)KB)\n" + s : s
    }

    static func exists(_ p: String?) -> Bool {
        guard let p, !p.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: p)
    }

    static func size(_ p: String) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: p)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
