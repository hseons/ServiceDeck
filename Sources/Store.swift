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

    /// 侧栏当前分区。服务列表的七个视图、「事件」和每个标签共用一个 List，
    /// selection 必须带 tag，所以三者合成一个 Hashable 值。
    enum SideSection: Hashable {
        case services(KindFilter)
        case events
        case tag(String)
    }
    @Published var section: SideSection = .services(.all)
    /// 全局事件视图的筛选条件（搜索框也绑在这里，切走再回来还在）
    @Published var eventFilter = EventFilter()

    func open(_ target: SideSection) {
        section = target
        if case .services(let f) = target, filter != f { filter = f }
    }

    /// 当前正在看哪个标签（标签视图才非 nil）
    var activeTag: String? {
        if case .tag(let name) = section { return name }
        return nil
    }

    /// 从事件行跳到服务详情：先切回「全部」，避免当前筛选把目标藏起来
    func focusService(_ id: String) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        section = .services(.all)
        if filter != .all { filter = .all }
        select(item)
    }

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

    /// 上一轮扫描的指纹，用来判断状态变化。
    /// 事件历史和退出提醒共用这一份 diff——两条路各算一次必然会漂。
    private var lastSnapshots: [String: EventBuilder.Snapshot] = [:]
    private var throttle = NotifyThrottle()
    /// 本应用刚操作过的服务，45 秒内不当作意外退出
    private var controlledAt: [String: Date] = [:]

    /// 事件库。写入是异步的，revision 变了就重新读一次给界面用。
    let events = EventStore.shared
    @Published private(set) var eventTick = 0
    private var eventObserver: AnyCancellable?

    private var timer: Timer?
    private var logTimer: Timer?
    private var toastToken = UUID()

    init() {
        eventObserver = events.$revision
            .receive(on: RunLoop.main)
            .sink { [weak self] rev in self?.eventTick = rev }
        if DemoMode.isActive {
            // 演示条目名（dev.studio.api 之类）和真机上的 label 长得一样，
            // 只要在演示窗口里打一个标签就会写进用户真实的 annotations.json。
            // 演示数据不许落在用户文件上：先把它指到临时目录再装载。
            AnnotationStore.prepareIsolatedStorage(
                at: FileManager.default.temporaryDirectory
                    .appendingPathComponent("ServiceDeckDemo", isDirectory: true))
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
        // 演示事件只进内存：虚构数据不写进用户的真实历史
        events.seedDemo(DemoData.events)
        lastSnapshots = Dictionary(items.map { ($0.id, EventBuilder.Snapshot($0)) },
                                   uniquingKeysWith: { a, _ in a })
        // 演示标签进「演示专用的临时标注文件」，不碰用户的 annotations.json；
        // 但也必须真的落到某个文件里，否则第一次打标签后 reloadTags() 从空文件
        // 重算，侧栏标签会当场塌成一条。
        var seeded: [String: Annotation] = [:]
        for item in items {
            let a = Annotation(alias: item.alias, note: item.note, tags: item.tags)
            if !a.isEmpty { seeded[item.key] = a }
        }
        AnnotationStore.shared.replaceAll(seeded)
        reloadTags()
        if ProcessInfo.processInfo.environment["SD_BATCH"] == "1" {
            selecting = true
            checkedIDs = Set(items.prefix(2).map(\.id))
        }
        // 截图用：直接打开事件视图，并可预置一个筛选状态
        if ProcessInfo.processInfo.environment["SD_SECTION"] == "events" {
            section = .events
        }
        if let tag = ProcessInfo.processInfo.environment["SD_TAG"], !tag.isEmpty {
            section = .tag(tag)
        }
        switch ProcessInfo.processInfo.environment["SD_EVENT_FILTER"] ?? "" {
        case "abnormal": eventFilter.abnormalOnly = true
        case "empty": eventFilter.search = "没有这个服务"
        case let raw where raw.hasPrefix("source:"):
            eventFilter.source = ServiceKind(rawValue: String(raw.dropFirst("source:".count)))
        case let raw where raw.hasPrefix("kind:"):
            eventFilter.kind = EventKind(rawValue: String(raw.dropFirst("kind:".count)))
        default: break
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
                self.recordTransitions(decorated)
                // 外部可能改动过（手动删了 plist、另一个实例改了），跟界面保持同步
                self.launchAtLogin = LoginItem.isEnabled
                self.reloadTags()
                if let sid = self.selectedID, !self.items.contains(where: { $0.id == sid }) {
                    self.selectedID = nil
                }
                // 正在看的标签被删光了：退回「全部」，别把用户留在空视图里
                if let tag = self.activeTag,
                   !self.tagStats.contains(where: { TagName.key($0.name) == TagName.key(tag) }) {
                    self.section = .services(.all)
                    self.filter = .all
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
        Annotation(alias: item.alias, note: item.note, tags: item.tags)
    }

    func saveAnnotation(_ annotation: Annotation, for item: ServiceItem) {
        AnnotationStore.shared.set(annotation, for: item.key)
        apply(annotation, to: item.key)
    }

    /// 按标注表整车同步内存里的 items。map 里没有的条目视为「没有任何标注」。
    private func syncAnnotations(from map: [String: Annotation]) {
        items = TagOps.applied(map, to: items)
    }

    /// 把标注同步回内存里的 items，不重新扫描
    private func apply(_ annotation: Annotation, to key: String) {
        guard let idx = items.firstIndex(where: { $0.key == key }) else { return }
        items[idx].alias = annotation.alias.trimmingCharacters(in: .whitespacesAndNewlines)
        items[idx].note = annotation.note
        items[idx].tags = annotation.tags
    }

    // MARK: 标签

    /// 侧栏标签清单。从标注文件推导，所以服务卸载后留下的孤儿标签也在这里，
    /// 用户看得见、点得进、删得掉。
    @Published private(set) var tagStats: [TagOps.Stat] = []

    /// 还没挂到任何服务上的空标签。标注文件里没有「标签表」，标签由条目上的
    /// 数组推导，所以空标签只能先存在内存里；打完第一个服务就落到磁盘上了。
    @Published private(set) var draftTags: [String] = []

    func reloadTags() {
        let stats = TagOps.stats(items: items, annotations: AnnotationStore.shared.all())
        // 空标签跟着活：磁盘上还没有它，但用户刚建出来、正打算往里挑服务。
        // 一旦它有了真实条目，就交给磁盘推导，不再靠内存里的草稿顶着。
        draftTags.removeAll { draft in
            stats.contains { TagName.key($0.name) == TagName.key(draft) && $0.count > 0 }
        }
        var merged = stats
        for draft in draftTags where !merged.contains(where: { TagName.key($0.name) == TagName.key(draft) }) {
            merged.append(TagOps.Stat(name: draft, count: 0, orphanCount: 0))
        }
        tagStats = merged
    }

    /// 新建一个空标签并切过去：先有标签再往里挑服务，比「先记住名字待会儿打」顺
    func createTag(_ name: String) {
        guard let tag = TagName.normalize(name) else {
            showToast(ActionResult(ok: false, message: "标签名不能为空", action: .start, target: "新建标签"))
            return
        }
        // 已经有同名标签（大小写不同也算）：切过去就行，别再造一个空壳
        if let existing = tagStats.first(where: { TagName.key($0.name) == TagName.key(tag) }) {
            section = .tag(existing.name)
            showToast(ActionResult(ok: true,
                                   message: "「\(existing.name)」已经存在，已切过去",
                                   action: .start, target: "新建标签", title: "新建标签"))
            return
        }
        draftTags.removeAll { TagName.key($0) == TagName.key(tag) }
        draftTags.append(tag)
        reloadTags()
        section = .tag(tag)
        showToast(ActionResult(ok: true,
                               message: "已新建「\(tag)」，多选服务后点底部「打标签」",
                               action: .start, target: "新建标签", title: "新建标签"))
    }

    /// 当前选中（没选中就是正在看的那一条）要打的标签
    func tagSelection(_ name: String) {
        let targets = checkedIDs.isEmpty ? [selectedID].compactMap { $0 } : Array(checkedIDs)
        guard !targets.isEmpty else {
            showToast(ActionResult(ok: false, message: "先在列表里选中服务", action: .start, target: "标签"))
            return
        }
        let keys = items.filter { targets.contains($0.id) }.map(\.key)
        let r = TagOps.add(name, to: keys, in: AnnotationStore.shared.all())
        commitTagChange(r,
                        message: "已给 \(r.changedEntries) 个服务加上「\(TagName.normalize(name) ?? name)」",
                        unchanged: "选中的服务都已经有「\(TagName.normalize(name) ?? name)」了")
    }

    /// 从选中的服务上摘掉一个标签
    func untagSelection(_ name: String) {
        let targets = checkedIDs.isEmpty ? [selectedID].compactMap { $0 } : Array(checkedIDs)
        guard !targets.isEmpty else {
            showToast(ActionResult(ok: false, message: "先在列表里选中服务", action: .start, target: "标签"))
            return
        }
        let keys = items.filter { targets.contains($0.id) }.map(\.key)
        let r = TagOps.remove(name, from: keys, in: AnnotationStore.shared.all())
        commitTagChange(r,
                        message: "已从 \(r.changedEntries) 个服务上摘掉「\(name)」",
                        unchanged: "选中的服务上没有「\(name)」")
    }

    /// 重命名标签：命中所有条目（包括不在当前扫描结果里的孤儿）
    func renameTag(_ old: String, to newName: String) {
        guard let target = TagName.normalize(newName) else {
            showToast(ActionResult(ok: false, message: "标签名不能为空", action: .start, target: "重命名标签"))
            return
        }
        // 完全一样的写法才是「没变」。只改大小写（「api」→「API」）要放行：
        // 手改过 annotations.json 之后，这是把写法统一回来的唯一入口。
        guard target != old else {
            showToast(ActionResult(ok: true, message: "标签名没变", action: .start, target: "重命名标签"))
            return
        }
        // 空标签还没落盘（只在 draftTags 里），改名不会有任何条目可改，
        // 提示要说清楚是「空标签改名成功」，别报成「没有任何条目用」。
        let wasDraft = draftTags.contains { TagName.key($0) == TagName.key(old) }
        let r = TagOps.rename(old, to: target, in: AnnotationStore.shared.all())
        if let di = draftTags.firstIndex(where: { TagName.key($0) == TagName.key(old) }) {
            draftTags[di] = target
        }
        if activeTag.map({ TagName.key($0) == TagName.key(old) }) == true {
            section = .tag(target)
        }
        commitTagChange(r,
                        message: "「\(old)」已重命名为「\(target)」，涉及 \(r.changedEntries) 个服务",
                        unchanged: wasDraft
                            ? "「\(old)」已重命名为「\(target)」（还没有服务用它）"
                            : "没有任何条目用「\(old)」，已跳过")
    }

    /// 彻底删除标签：从所有条目上摘掉，条目因此变空就删条目
    func deleteTag(_ name: String) {
        let r = TagOps.delete(name, in: AnnotationStore.shared.all())
        draftTags.removeAll { TagName.key($0) == TagName.key(name) }
        if activeTag.map({ TagName.key($0) == TagName.key(name) }) == true {
            // 走 open() 而不是直接改 section：它会把 filter 一起拉回「全部」，
            // 否则侧栏高亮的「全部」和列表里残留的来源筛选对不上
            open(.services(.all))
        }
        commitTagChange(r,
                        message: "已删除标签「\(name)」，清理 \(r.changedEntries) 个服务",
                        unchanged: "「\(name)」已经没有服务在用了")
    }

    /// 标签的所有改动都走这里：写盘 → 同步内存 → 重算侧栏
    private func commitTagChange(_ r: TagOps.Result, message: String, unchanged: String) {
        reloadTags()
        retreatIfActiveTagGone()
        guard r.changedEntries > 0 || r.removedEntries > 0 else {
            showToast(ActionResult(ok: true, message: unchanged, action: .start, target: "标签", title: "标签"))
            return
        }
        AnnotationStore.shared.replaceAll(r.map)
        // 按「整表」同步，而不是只按 r.map 里剩下的 key：
        // 删除标签时，只挂着这一个标签的条目会整条从 map 里消失，
        // 只遍历 map 就漏掉它，内存里那条会留着已经不存在的标签。
        syncAnnotations(from: r.map)
        reloadTags()
        showToast(ActionResult(ok: true, message: message, action: .start, target: "标签", title: "标签"))
    }

    /// 正在看的标签已经不存在了（被删掉、或摘掉了最后一个服务）：当场退回「全部」。
    /// 等下一次 5 秒轮询太迟钝，用户会盯着一个侧栏里已经没有的空视图。
    private func retreatIfActiveTagGone() {
        guard let tag = activeTag,
              !tagStats.contains(where: { TagName.key($0.name) == TagName.key(tag) }) else { return }
        open(.services(.all))
    }

    /// 详情面板里给单条服务加标签
    func addTag(_ name: String, to item: ServiceItem) {
        guard let tag = TagName.normalize(name) else { return }
        guard !item.hasTag(tag) else { return }
        var next = annotation(for: item)
        next.tags.append(tag)
        next.tags = TagName.normalizeAll(next.tags)
        AnnotationStore.shared.set(next, for: item.key)
        apply(next, to: item.key)
        reloadTags()
        retreatIfActiveTagGone()
    }

    /// 详情面板里摘掉单条服务的一个标签
    func removeTag(_ name: String, from item: ServiceItem) {
        var next = annotation(for: item)
        let k = TagName.key(name)
        guard next.tags.contains(where: { TagName.key($0) == k }) else { return }
        next.tags.removeAll { TagName.key($0) == k }
        AnnotationStore.shared.set(next, for: item.key)
        apply(next, to: item.key)
        reloadTags()
        retreatIfActiveTagGone()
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

    // MARK: 状态变化 → 事件历史 + 退出提醒

    /// 两轮扫描的 diff 是唯一的事实来源：先落事件，再从事件里挑该提醒的。
    /// 这样「界面上查得到」和「通知弹过」不会各自算出一套结论。
    private func recordTransitions(_ decorated: [ServiceItem]) {
        let now = Date()
        let generated = EventBuilder.events(previous: lastSnapshots,
                                            current: decorated,
                                            controlledAt: controlledAt,
                                            now: now)
        lastSnapshots = Dictionary(decorated.map { ($0.id, EventBuilder.Snapshot($0)) },
                                   uniquingKeysWith: { a, _ in a })
        guard !generated.isEmpty else { return }
        events.record(generated)
        notifyUnexpected(generated, items: decorated, now: now)
    }

    /// 异常退出提醒：只看这一轮刚产生的 stop/exit 事件，排除本应用操作和节流窗口。
    /// launchd 会保留上轮退出码，所以「退出码非 0」不能单独作为判据。
    private func notifyUnexpected(_ generated: [ServiceEvent], items: [ServiceItem], now: Date) {
        guard notifyOnExit else { return }
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for e in generated where e.kind == .stop || e.kind == .exit {
            guard !e.causedByApp, let item = byID[e.serviceID] else { continue }
            guard throttle.allow(e.serviceID, now: now) else { continue }
            let body: String
            if let code = e.exitCode, code != 0 {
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
        // 先记下「这是我们点的」。操作是异步的，等结果回来才记的话，
        // 中途那一次 5 秒刷新会把它当成意外退出，白白弹一条通知。
        controlledAt[item.id] = Date()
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
                self.recordTransitions(decorated)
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
        let startedAt = Date()
        for id in ids { controlledAt[id] = startedAt }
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
                self.recordTransitions(decorated)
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
        if item.udpPorts.contains(where: { String($0).contains(q) }) { return true }
        if item.kind.title.contains(q) { return true }
        if item.tags.contains(where: { $0.lowercased().contains(q) }) { return true }
        return false
    }

    var visibleItems: [ServiceItem] {
        // 标签视图是跨来源的：来源筛选在这里不参与，否则「标签 + 当前来源」
        // 会变成两个条件交集，用户点了标签却只看到一行。搜索仍然生效。
        var list = activeTag == nil
            ? items.filter { matches($0, filter) && matchesSearch($0) }
            : items.filter { matchesSearch($0) }
        if let tag = activeTag {
            list = list.filter { $0.hasTag(tag) }
        }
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
        // 「需要关注」默认按最近 24 小时异常次数排序：反复重启的排在前面。
        // 用户显式选了名称 / 来源 / 端口排序时尊重他们的选择。
        if filter == .attention, sort == .state {
            list.sort { a, b in
                let ca = events.abnormalCount24h(a.id), cb = events.abnormalCount24h(b.id)
                if ca != cb { return ca > cb }
                if a.state.level != b.state.level { return a.state.level < b.state.level }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
        }
        return list
    }

    var runningCount: Int { items.filter { $0.isRunning }.count }

    var attentionCount: Int { items.filter { $0.needsAttention }.count }

    var conflictPortCount: Int {
        Set(items.flatMap { item in
            item.conflictPorts.map { "tcp:\($0)" } + item.conflictUDPPorts.map { "udp:\($0)" }
        }).count
    }

    /// 最近 24 小时的异常次数（侧栏与列表用）
    func abnormalCount24h(_ item: ServiceItem) -> Int { events.abnormalCount24h(item.id) }

    var abnormal24hTotal: Int {
        items.reduce(0) { $0 + events.abnormalCount24h($1.id) }
    }

    /// 详情卡片展示的事件（最新在前）
    func recentEvents(for item: ServiceItem,
                      limit: Int = EventStore.detailLimit) -> [ServiceEvent] {
        Array(events.recent(for: item.id, limit: limit).reversed())
    }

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
        var lines = ["| 名称 | 来源 | 状态 | PID | 端口 | 标签 | 标识 |",
                     "| --- | --- | --- | --- | --- | --- | --- |"]
        for item in visibleItems {
            var exposed: [String] = item.ports.map { ":\($0)" }
            exposed += item.udpPorts.map { "\($0)/udp" }
            let ports = exposed.isEmpty
                ? (item.configPorts.isEmpty ? "—" : "配置 " + item.configPorts.map { ":\($0)" }.joined(separator: " "))
                : exposed.joined(separator: " ")
            let name = item.alias.isEmpty ? item.displayName : "\(item.alias)（\(item.displayName)）"
            let tags = item.tags.isEmpty ? "—" : item.tags.joined(separator: "、")
            lines.append("| \(name) | \(item.kind.title) | \(item.state.title) | \(item.pid.map(String.init) ?? "—") | \(ports) | \(tags) | `\(item.key)` |")
        }
        return lines.joined(separator: "\n")
    }
}
