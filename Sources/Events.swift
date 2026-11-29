import Foundation
import Combine

// MARK: - 事件类型

/// 服务的状态变化。只在「前后两次扫描不一样」时产生，不记录静态状态。
enum EventKind: String, Codable {
    case start      // 从没运行变成运行中
    case stop       // 正常停止（退出码 0 / 没有退出码）
    case exit       // 异常退出（退出码非 0）
    case restart    // 一直在运行，但 PID 换了（KeepAlive 重新拉起）
    case error      // 进入 error 状态（launchd 记着上次非 0 退出）

    var title: String {
        switch self {
        case .start: return "启动"
        case .stop: return "停止"
        case .exit: return "异常退出"
        case .restart: return "重启"
        case .error: return "异常状态"
        }
    }
}

// MARK: - 单条事件

struct ServiceEvent: Codable, Hashable, Identifiable {
    var id: String = UUID().uuidString
    var date: Date
    var serviceID: String
    var serviceName: String
    var kind: EventKind
    var exitCode: Int? = nil
    /// 补充说明：PID 变化、由本应用操作等
    var note: String = ""
    /// 本应用发起的启停，不算「异常」
    var causedByApp: Bool = false

    /// 计入「最近 24 小时异常次数」的事件。
    /// 本应用主动操作引起的变化（哪怕退出码是上一轮的）不计数，否则手动重启会污染统计。
    var isAbnormal: Bool {
        if causedByApp { return false }
        switch kind {
        case .error: return true
        case .exit, .restart: return (exitCode ?? 0) != 0
        case .start, .stop: return false
        }
    }

    /// 详情里那一行右侧的说明文字
    var detail: String {
        var parts: [String] = []
        if let code = exitCode, code != 0 {
            parts.append("退出码 \(code)")
        }
        if !note.isEmpty { parts.append(note) }
        return parts.isEmpty ? kind.title : parts.joined(separator: " · ")
    }
}

// MARK: - 从两轮扫描的差异生成事件

enum EventBuilder {

    /// 上一轮扫描的指纹。只有 state / pid / lastExit 决定是否产生事件。
    struct Snapshot: Equatable {
        var state: ServiceState
        var pid: Int?
        var lastExit: Int?

        init(state: ServiceState, pid: Int? = nil, lastExit: Int? = nil) {
            self.state = state
            self.pid = pid
            self.lastExit = lastExit
        }

        init(_ item: ServiceItem) {
            state = item.state
            pid = item.pid
            lastExit = item.lastExit
        }
    }

    /// 把「上一轮 → 这一轮」的变化翻译成事件。
    /// - controlledAt：本应用最近操作过的时间，45 秒内算本应用操作。
    static func events(previous: [String: Snapshot], current: [ServiceItem],
                       controlledAt: [String: Date], now: Date = Date()) -> [ServiceEvent] {
        var out: [ServiceEvent] = []

        for item in current {
            // 第一次见到这个服务时只建立基线，不凭空造一条「启动」
            guard let prev = previous[item.id] else { continue }

            let byApp = controlledAt[item.id].map { now.timeIntervalSince($0) < 45 } ?? false

            func event(_ kind: EventKind, note: String = "", code: Int? = nil) -> ServiceEvent {
                ServiceEvent(date: now, serviceID: item.id, serviceName: item.title,
                             kind: kind, exitCode: code, note: note, causedByApp: byApp)
            }

            let wasRunning = prev.state == .running

            if wasRunning, !item.isRunning {
                let code = item.lastExit
                if item.state == .error || (code ?? 0) != 0 {
                    let note = code == nil ? "进程结束" : ""
                    out.append(event(.exit, note: note, code: code))
                } else {
                    out.append(event(.stop))
                }
            } else if wasRunning, item.isRunning, prev.pid != item.pid {
                // KeepAlive 抖动：状态一直是 running，但进程换了。
                // 这条路是「服务反复重启」最主要的痕迹，不能漏。
                let from = prev.pid.map(String.init) ?? "?"
                let to = item.pid.map(String.init) ?? "?"
                out.append(event(.restart, note: "PID \(from) → \(to)", code: item.lastExit))
            } else if prev.state != item.state {
                switch item.state {
                case .running:
                    out.append(event(.start))
                case .error:
                    out.append(event(.error, code: item.lastExit))
                case .stopped, .notLoaded, .disabled:
                    out.append(event(.stop))
                case .unknown:
                    break
                }
            }
        }

        return out
    }
}

// MARK: - 事件存储

/// 事件历史：`~/Library/Application Support/ServiceDeck/events.jsonl`，一行一条。
///
/// 追加写、只在超过 1.5MB 时压成最近 4000 条。用 JSONL 而不是单个 JSON 数组，
/// 是因为追加一条不需要重写整个文件，进程被杀也不会把历史写成半个 JSON。
final class EventStore: ObservableObject {
    static let shared = EventStore()

    /// 详情卡片默认展示的条数
    static let detailLimit = 6
    /// 内存里保留的最大条数（也是压缩后的条数）
    private static let maxEvents = 4000
    private static let compactThreshold: Int64 = 1_500_000

    let url: URL

    private let queue = DispatchQueue(label: "io.github.hseons.servicedeck.events")
    private var all: [ServiceEvent] = []
    private var recentCache: [String: [ServiceEvent]] = [:]
    private var countCache: [String: Int] = [:]
    /// 该服务在内存里保留的总条数（recentCache 只留最近 20 条，不能拿它当总数）
    private var totalCache: [String: Int] = [:]

    /// 写入后自增，界面靠它触发重绘（数据读取走 recent/abnormalCount）
    @Published private(set) var revision = 0
    @Published private(set) var lastError: String?

    static func defaultDirectory() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("ServiceDeck", isDirectory: true)
    }

    /// directory 只给自检用：测试写临时目录，不碰用户的真实历史。
    init(directory: URL? = nil) {
        let dir = directory ?? Self.defaultDirectory()
        url = dir.appendingPathComponent("events.jsonl")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        queue.sync { loadLocked() }
    }

    // MARK: 写

    func record(_ events: [ServiceEvent]) {
        guard !events.isEmpty else { return }
        queue.async {
            self.appendLocked(events)
            self.recomputeLocked(now: Date())
            if FileUtil.size(self.url.path) > Self.compactThreshold {
                self.compactLocked()
            }
            DispatchQueue.main.async { self.revision &+= 1 }
        }
    }

    /// 演示模式：只进内存，不落盘，避免把虚构事件写进真实历史
    func seedDemo(_ events: [ServiceEvent]) {
        queue.sync {
            all = events.sorted { $0.date < $1.date }
            recomputeLocked(now: Date())
        }
        DispatchQueue.main.async { self.revision &+= 1 }
    }

    // MARK: 读

    /// 某个服务最近的 N 条（时间正序，最新在最后）
    func recent(for serviceID: String, limit: Int = EventStore.detailLimit) -> [ServiceEvent] {
        queue.sync { Array((recentCache[serviceID] ?? []).suffix(limit)) }
    }

    /// 最近 24 小时的异常次数
    func abnormalCount24h(_ serviceID: String) -> Int {
        queue.sync { countCache[serviceID] ?? 0 }
    }

    func totalCount(for serviceID: String) -> Int {
        queue.sync { totalCache[serviceID] ?? 0 }
    }

    /// 自检用：等异步写入落地
    func flush() { queue.sync {} }

    // MARK: 落盘

    private func loadLocked() {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            all = []
            recomputeLocked(now: Date())
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var list: [ServiceEvent] = []
        for line in data.split(separator: 0x0A) where !line.isEmpty {
            // 单行损坏（写到一半被杀）只丢这一条，不能让整个历史打不开
            if let e = try? decoder.decode(ServiceEvent.self, from: Data(line)) {
                list.append(e)
            }
        }
        all = Array(list.sorted { $0.date < $1.date }.suffix(Self.maxEvents))
        recomputeLocked(now: Date())
    }

    private func appendLocked(_ events: [ServiceEvent]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]

        var payload = Data()
        for e in events {
            guard let d = try? encoder.encode(e) else { continue }
            payload.append(d)
            payload.append(0x0A)
        }
        guard !payload.isEmpty else { return }

        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: url.path) {
                let fh = try FileHandle(forWritingTo: url)
                defer { try? fh.close() }
                try fh.seekToEnd()
                try fh.write(contentsOf: payload)
            } else {
                try payload.write(to: url, options: .atomic)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        } catch {
            DispatchQueue.main.async { self.lastError = error.localizedDescription }
        }

        all.append(contentsOf: events)
        if all.count > Self.maxEvents {
            all.removeFirst(all.count - Self.maxEvents)
        }
    }

    /// 超阈值时重写成最近 maxEvents 条。先写临时文件再替换，避免中途失败留下半个文件。
    private func compactLocked() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var data = Data()
        for e in all {
            guard let d = try? encoder.encode(e) else { continue }
            data.append(d)
            data.append(0x0A)
        }
        let tmp = url.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            DispatchQueue.main.async { self.lastError = error.localizedDescription }
        }
    }

    private func recomputeLocked(now: Date) {
        let cutoff = now.addingTimeInterval(-86_400)
        var counts: [String: Int] = [:]
        var totals: [String: Int] = [:]
        var recents: [String: [ServiceEvent]] = [:]

        for e in all {
            if e.date > cutoff, e.isAbnormal {
                counts[e.serviceID, default: 0] += 1
            }
            totals[e.serviceID, default: 0] += 1
            recents[e.serviceID, default: []].append(e)
        }
        // 详情卡片最多用 20 条（默认展示 6 条），不必把所有历史都留在内存视图里
        for (k, v) in recents {
            recents[k] = Array(v.suffix(20))
        }
        countCache = counts
        totalCache = totals
        recentCache = recents
    }
}
