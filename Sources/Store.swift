import Foundation
import SwiftUI
import Combine

// MARK: - 状态容器

final class ServiceStore: ObservableObject {

    @Published var items: [ServiceItem] = []
    @Published var notes: [String] = []
    @Published var lastRefresh: Date?
    @Published var isRefreshing = false
    @Published var busyIDs: Set<String> = []
    @Published var toast: ActionResult?
    @Published var loadError: String?

    // 过滤与排序
    @Published var search: String = ""
    @Published var filter: KindFilter = .all { didSet { if oldValue != filter { checkedIDs.removeAll() } } }
    @Published var onlyRunning: Bool = false
    @Published var showSystemItems: Bool = false { didSet { if oldValue != showSystemItems { refresh() } } }
    @Published var sort: ServiceSort = .state

    // 详情
    @Published var selectedID: String?
    @Published var logText: String = ""
    @Published var logPath: String?
    @Published var isLoadingLog = false

    @Published var autoRefresh: Bool = true { didSet { setupTimer() } }

    /// 开机自启（LaunchAgent 是否存在）
    @Published var launchAtLogin: Bool = LoginItem.isEnabled

    /// 日志跟随：每 2 秒重读一次当前选中服务的日志
    @Published var logFollow: Bool = false { didSet { setupLogTimer() } }

    // MARK: 多选与批量

    /// 进入多选模式后，点行是勾选而不是切换详情
    @Published var selecting: Bool = false {
        didSet { if !selecting { checkedIDs.removeAll() } }
    }
    @Published var checkedIDs: Set<String> = []

    // MARK: 意外退出提醒

    @Published var notifyOnExit: Bool = (UserDefaults.standard.object(forKey: "notifyOnExit") as? Bool) ?? true {
        didSet {
            guard oldValue != notifyOnExit else { return }
            UserDefaults.standard.set(notifyOnExit, forKey: "notifyOnExit")
            if notifyOnExit { Notifier.requestAuthorization() }
        }
    }
    @Published var notifyStatus: String = ""

    /// 上一轮扫描的状态快照，用来判断「从运行变成没运行」
    private var lastStates: [String: ServiceState] = [:]
    private var throttle = NotifyThrottle()
    /// 本应用刚操作过的服务，30 秒内不当作意外退出
    private var controlledAt: [String: Date] = [:]

    private var timer: Timer?
    private var logTimer: Timer?
    private var toastToken = UUID()

    init() {
        if DemoMode.isActive {
            loadDemo()
            return
        }
        refresh()
        setupTimer()
        if notifyOnExit { Notifier.requestAuthorization() }
        refreshNotifyStatus()
    }

    /// 演示模式的数据装载（仅 -D DEMO 构建里不空）
    private func loadDemo() {
        #if DEMO
        items = DemoData.items
        notes = ["演示模式：以下为虚构样例，不读取本机服务"]
        lastRefresh = Date()
        let first = items.first { $0.kind == .launchAgent && $0.isRunning }
        selectedID = first?.id
        logPath = first?.logPath
        logText = DemoData.logSample
        if ProcessInfo.processInfo.environment["SD_BATCH"] == "1" {
            selecting = true
            checkedIDs = Set(items.prefix(2).map(\.id))
        }
        #endif
    }

    // MARK: 定时

    private func setupTimer() {
        timer?.invalidate()
        guard autoRefresh else { timer = nil; return }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, self.busyIDs.isEmpty, !self.isRefreshing else { return }
            self.refresh()
        }
        timer?.tolerance = 1.0
    }

    private func setupLogTimer() {
        logTimer?.invalidate()
        guard logFollow else { logTimer = nil; return }
        logTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, !self.isLoadingLog, self.selectedID != nil else { return }
            self.reloadLog()
        }
        logTimer?.tolerance = 0.5
    }

    // MARK: 开机自启

    func setLaunchAtLogin(_ on: Bool) {
        if DemoMode.isActive {
            launchAtLogin = on
            return
        }
        if on == launchAtLogin { return }
        let r = on ? LoginItem.enable() : LoginItem.disable()
        launchAtLogin = LoginItem.isEnabled
        showToast(ActionResult(ok: r.ok, message: r.message, action: .start, target: "开机自启", title: "开机自启"))
    }

    // MARK: 扫描

    func refresh() {
        if DemoMode.isActive { return }
        guard !isRefreshing else { return }
        isRefreshing = true
        let includeSystem = showSystemItems
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Discovery.scan(includeSystem: includeSystem)
            let decorated = Annotator.decorate(result.items)
            DispatchQueue.main.async {
                self.items = decorated
                self.notes = result.notes
                self.lastRefresh = Date()
                self.isRefreshing = false
                self.loadError = nil
                self.detectUnexpectedExits(decorated)
                // 外部可能改动过（手动删了 plist、另一个实例改了），跟界面保持同步
                self.launchAtLogin = LoginItem.isEnabled
                if let sid = self.selectedID, !self.items.contains(where: { $0.id == sid }) {
                    self.selectedID = nil
                }
                // 首次加载自动选中一个「运行中且有端口」的服务，详情直接有内容可看
                if self.selectedID == nil {
                    let list = self.visibleItems
                    let candidate = list.first(where: { $0.isRunning && !$0.ports.isEmpty })
                        ?? list.first(where: { $0.isRunning })
                        ?? list.first
                    if let c = candidate {
                        self.selectedID = c.id
                        self.logPath = c.logPath
                        self.reloadLog()
                    }
                }
            }
        }
    }

    // MARK: 标注

    func annotation(for item: ServiceItem) -> Annotation {
        Annotation(alias: item.alias, note: item.note)
    }

    func saveAnnotation(_ annotation: Annotation, for item: ServiceItem) {
        AnnotationStore.shared.set(annotation, for: item.key)
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            items[idx].alias = annotation.alias.trimmingCharacters(in: .whitespacesAndNewlines)
            items[idx].note = annotation.note
        }
    }


    // MARK: 多选

    var checkedItems: [ServiceItem] { items.filter { checkedIDs.contains($0.id) } }

    func toggleChecked(_ id: String) {
        if checkedIDs.contains(id) { checkedIDs.remove(id) } else { checkedIDs.insert(id) }
    }

    func selectAllVisible() {
        let all = Set(visibleItems.map { $0.id })
        if checkedIDs == all { checkedIDs.removeAll() } else { checkedIDs = all }
    }

    // MARK: 意外退出提醒

    /// 上一轮还在跑、这一轮没在跑，且不是本应用刚操作过的 —— 才算意外退出。
    /// launchd 会保留上轮退出码，所以「退出码非 0」不能单独作为判据。
    private func detectUnexpectedExits(_ decorated: [ServiceItem]) {
        let previous = lastStates
        lastStates = Dictionary(decorated.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        guard notifyOnExit else { return }
        let now = Date()
        for item in decorated {
            guard previous[item.id] == .running, !item.isRunning else { continue }
            if let t = controlledAt[item.id], now.timeIntervalSince(t) < 45 { continue }
            guard throttle.allow(item.id, now: now) else { continue }
            let body: String
            if let code = item.lastExit, code != 0 {
                body = "\(item.title) 已停止，退出码 \(code)"
            } else {
                body = "\(item.title) 已停止"
            }
            Notifier.post(title: "服务已退出", body: body)
        }
    }

    func refreshNotifyStatus() {
        Notifier.authorizationStatus { [weak self] text in
            self?.notifyStatus = text
        }
    }

    // MARK: 操作

    func perform(_ action: ServiceAction, on item: ServiceItem) {
        if DemoMode.isActive {
            toast = ActionResult(ok: true, message: "演示模式：不执行真实操作",
                                  action: action, target: item.displayName)
            return
        }
        guard !busyIDs.contains(item.id) else { return }
        busyIDs.insert(item.id)
        let includeSystem = showSystemItems
        DispatchQueue.global(qos: .userInitiated).async {
            let res = Controller.perform(action, on: item)
            // 给 launchd / brew 一点时间落地，再取真实状态作为"操作后验证"。
            // launchd 的 bootstrap 是异步的：命令返回成功时进程可能还没 fork 出来，
            // 只扫一次会抓到「未加载」，所以要等状态真正收敛（最多再补 3 轮）。
            Thread.sleep(forTimeInterval: action == .stop || action == .disable ? 0.8 : 1.0)
            var scan = Discovery.scan(includeSystem: includeSystem)
            for _ in 0..<3 {
                let current = scan.items.first { $0.key == item.key && $0.kind == item.kind }
                let settled: Bool
                switch action {
                case .start, .restart: settled = current?.isRunning == true
                case .stop, .disable, .kill: settled = current?.isRunning != true
                case .enable: settled = current?.state != .disabled
                }
                if settled { break }
                Thread.sleep(forTimeInterval: 0.7)
                scan = Discovery.scan(includeSystem: includeSystem)
            }
            let decorated = Annotator.decorate(scan.items)
            DispatchQueue.main.async {
                self.items = decorated
                self.notes = scan.notes
                self.lastRefresh = Date()
                self.busyIDs.remove(item.id)
                self.controlledAt[item.id] = Date()
                self.showToast(res)
                if self.selectedID == item.id { self.reloadLog() }
            }
        }
    }

    /// 批量执行：串行跑，避免多个 launchctl/brew 同时改状态互相踩。
    func performBatch(_ action: ServiceAction) {
        let targets = checkedItems
        guard !targets.isEmpty else { return }
        if DemoMode.isActive {
            toast = ActionResult(ok: true, message: "演示模式：不执行真实操作",
                                 action: action, target: "\(targets.count) 个服务", title: "批量操作")
            return
        }
        let ids = Set(targets.map { $0.id })
        guard busyIDs.isDisjoint(with: ids) else { return }
        busyIDs.formUnion(ids)
        let includeSystem = showSystemItems
        DispatchQueue.global(qos: .userInitiated).async {
            var results: [ActionResult] = []
            for item in targets {
                results.append(Controller.perform(action, on: item))
            }
            #if DEBUG_BATCH
            let trace = results.map { "\($0.target) kind=\($0.action) ok=\($0.ok) msg=\($0.message)" }.joined(separator: "\n")
            try? trace.write(toFile: "/tmp/servicedeck-batch.log", atomically: true, encoding: .utf8)
            #endif
            Thread.sleep(forTimeInterval: action == .stop || action == .disable ? 0.9 : 1.1)
            let scan = Discovery.scan(includeSystem: includeSystem)
            let decorated = Annotator.decorate(scan.items)
            DispatchQueue.main.async {
                self.items = decorated
                self.notes = scan.notes
                self.lastRefresh = Date()
                self.busyIDs.subtract(ids)
                let now = Date()
                for id in ids { self.controlledAt[id] = now }
                self.lastStates = Dictionary(decorated.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
                var summary = BatchSummary.make(results, action: action)
                let running = decorated.filter { ids.contains($0.id) && $0.isRunning }.count
                summary.message += "，当前 \(running) 个在运行"
                self.showToast(summary)
                self.selecting = false
                if self.selectedID == nil {
                    self.selectedID = targets.first?.id
                    self.reloadLog()
                }
            }
        }
    }

    func showToast(_ r: ActionResult) {
        toast = r
        let token = UUID()
        toastToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.toastToken == token else { return }
            self.toast = nil
        }
    }

    // MARK: 日志

    func select(_ item: ServiceItem?) {
        selectedID = item?.id
        logText = ""
        logPath = item?.logPath
        if item != nil { reloadLog() }
    }

    func reloadLog() {
        if DemoMode.isActive { return }
        guard let sid = selectedID,
              let item = items.first(where: { $0.id == sid }),
              let path = item.logPath else {
            logText = ""; return
        }
        isLoadingLog = true
        DispatchQueue.global(qos: .userInitiated).async {
            let text = FileUtil.exists(path) ? FileUtil.tail(path: path) : "（日志文件不存在：\(path)）"
            DispatchQueue.main.async {
                self.logText = text
                self.logPath = path
                self.isLoadingLog = false
            }
        }
    }

    // MARK: 派生视图数据

    enum KindFilter: String, CaseIterable, Identifiable {
        case all, running, attention, launchAgent, launchDaemon, brew, process
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "全部"
            case .running: return "运行中"
            case .attention: return "需要关注"
            case .launchAgent: return "用户服务"
            case .launchDaemon: return "系统守护"
            case .brew: return "Homebrew"
            case .process: return "独立进程"
            }
        }
        var symbol: String {
            switch self {
            case .all: return "square.grid.2x2"
            case .running: return "bolt.fill"
            case .attention: return "exclamationmark.triangle"
            case .launchAgent: return "person.crop.circle"
            case .launchDaemon: return "gearshape.2"
            case .brew: return "shippingbox"
            case .process: return "terminal"
            }
        }
    }

    func count(for f: KindFilter) -> Int {
        items.filter { matches($0, f) && matchesSearch($0) }.count
    }

    private func matches(_ item: ServiceItem, _ f: KindFilter) -> Bool {
        switch f {
        case .all: return true
        case .running: return item.isRunning
        case .attention: return item.needsAttention
        case .launchAgent: return item.kind == .launchAgent
        case .launchDaemon: return item.kind == .launchDaemon
        case .brew: return item.kind == .brew
        case .process: return item.kind == .process
        }
    }

    private func matchesSearch(_ item: ServiceItem) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        if item.displayName.lowercased().contains(q) { return true }
        if item.alias.lowercased().contains(q) { return true }
        if item.note.lowercased().contains(q) { return true }
        if item.detailProgram.lowercased().contains(q) { return true }
        if item.ports.contains(where: { String($0).contains(q) }) { return true }
        if item.kind.title.contains(q) { return true }
        return false
    }

    var visibleItems: [ServiceItem] {
        var list = items.filter { matches($0, filter) && matchesSearch($0) }
        if onlyRunning { list = list.filter { $0.isRunning } }
        switch sort {
        case .state:
            list.sort { a, b in
                if a.state.level != b.state.level { return a.state.level < b.state.level }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
        case .name:
            list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .kind:
            list.sort { a, b in
                if a.kind.rawValue != b.kind.rawValue { return a.kind.rawValue < b.kind.rawValue }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
        case .port:
            list.sort { a, b in
                (a.ports.min() ?? 99999) < (b.ports.min() ?? 99999)
            }
        }
        return list
    }

    var runningCount: Int { items.filter { $0.isRunning }.count }

    var attentionCount: Int { items.filter { $0.needsAttention }.count }

    var conflictPortCount: Int { Set(items.flatMap { $0.conflictPorts }).count }

    var selectedItem: ServiceItem? {
        guard let sid = selectedID else { return nil }
        return items.first { $0.id == sid }
    }

    // MARK: 复制 / 导出

    /// 生成与该服务等效的 launchctl 命令，方便放进脚本或贴到终端
    func shellCommand(for item: ServiceItem) -> String {
        switch item.kind {
        case .launchAgent:
            let target = "gui/\(getuid())/\(item.key)"
            return "launchctl print \(target)"
        case .launchDaemon:
            return "sudo launchctl print system/\(item.key)"
        case .brew:
            return "brew services info \(item.brewName ?? item.key)"
        case .process:
            return "ps -o pid,command -p \(item.pid ?? 0)"
        }
    }

    /// 当前筛选结果导出成 Markdown 表格
    func markdownExport() -> String {
        var lines = ["| 名称 | 来源 | 状态 | PID | 端口 | 标识 |",
                     "| --- | --- | --- | --- | --- | --- |"]
        for item in visibleItems {
            let ports = item.ports.isEmpty
                ? (item.configPorts.isEmpty ? "—" : "配置 " + item.configPorts.map { ":\($0)" }.joined(separator: " "))
                : item.ports.map { ":\($0)" }.joined(separator: " ")
            let name = item.alias.isEmpty ? item.displayName : "\(item.alias)（\(item.displayName)）"
            lines.append("| \(name) | \(item.kind.title) | \(item.state.title) | \(item.pid.map(String.init) ?? "—") | \(ports) | `\(item.key)` |")
        }
        return lines.joined(separator: "\n")
    }
}
