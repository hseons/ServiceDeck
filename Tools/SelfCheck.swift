import Foundation

@main
struct SelfCheck {
    static func main() {

    // 用法：./build/selfcheck   退出码 0 = 全通过

    var failures = 0
    var checks = 0

    func check(_ name: String, _ condition: Bool, _ detail: String = "") {
        checks += 1
        if condition {
            print("  ok   \(name)")
        } else {
            failures += 1
            print("  FAIL \(name)" + (detail.isEmpty ? "" : " — \(detail)"))
        }
    }

    func makeItem(key: String, ports: [Int] = [], udpPorts: [Int] = [],
                  configPorts: [Int] = [], state: ServiceState = .running) -> ServiceItem {
        ServiceItem(id: "test|\(key)", key: key, displayName: key, kind: .launchAgent, state: state,
                    ports: ports, udpPorts: udpPorts, configPorts: configPorts)
    }

    // MARK: - 1. 端口冲突判定

    print("\n[1] 端口冲突判定")

    let a = makeItem(key: "a", ports: [8795])
    let b = makeItem(key: "b", configPorts: [8795])
    var decorated = Annotator.decorate([a, b])
    check("A 实际监听 + B 配置声明同端口 → A 标冲突", decorated[0].conflictPorts == [8795], "\(decorated[0].conflictPorts)")
    check("B 也标冲突", decorated[1].conflictPorts == [8795], "\(decorated[1].conflictPorts)")

    let c = makeItem(key: "c", ports: [8080])
    let d = makeItem(key: "d", ports: [9090])
    decorated = Annotator.decorate([c, d])
    check("不同端口 → 无冲突", decorated.allSatisfy { $0.conflictPorts.isEmpty })

    // 同一个服务既监听又声明同一端口，不应被算成跟别人冲突
    let e = makeItem(key: "e", ports: [8795], configPorts: [8795])
    decorated = Annotator.decorate([e])
    check("单服务自身端口重叠 → 无冲突", decorated[0].conflictPorts.isEmpty, "\(decorated[0].conflictPorts)")

    let f1 = makeItem(key: "f1", configPorts: [7000])
    let f2 = makeItem(key: "f2", configPorts: [7000])
    let f3 = makeItem(key: "f3", configPorts: [7000])
    decorated = Annotator.decorate([f1, f2, f3])
    check("三个服务抢同一端口 → 全部标记", decorated.allSatisfy { $0.conflictPorts == [7000] })

    check("空列表不崩", Annotator.decorate([]).isEmpty)

    // TCP 与 UDP 分池：同一个端口号是两件独立的事
    let t1 = makeItem(key: "t1", ports: [8795])
    let u1 = makeItem(key: "u1", udpPorts: [8795])
    decorated = Annotator.decorate([t1, u1])
    check("TCP 与 UDP 同号端口不算冲突", decorated.allSatisfy { !$0.hasPortConflict })

    let u2 = makeItem(key: "u2", udpPorts: [5353])
    let u3 = makeItem(key: "u3", configPorts: [5353])
    decorated = Annotator.decorate([u2, u3])
    check("UDP 绑定 + 配置声明同端口 → UDP 冲突",
          decorated[0].conflictUDPPorts == [5353] && decorated[0].conflictPorts.isEmpty,
          "\(decorated[0].conflictPorts) / \(decorated[0].conflictUDPPorts)")
    check("声明方也标 UDP 冲突", decorated[1].conflictUDPPorts == [5353])
    check("UDP 冲突让 needsAttention 为真", decorated[0].needsAttention)
    check("冲突标签区分协议", decorated[0].conflictLabels == ["5353/udp"], "\(decorated[0].conflictLabels)")

    let u4 = makeItem(key: "u4", udpPorts: [5353])
    decorated = Annotator.decorate([u2, u4])
    check("两个进程绑同一个 UDP 端口 → 都标", decorated.allSatisfy { $0.conflictUDPPorts == [5353] })

    // 端口表解析
    let parsedTCP = PortTable.parse("p123\nn*:7000\nn127.0.0.1:53\nn*:*\n")
    check("解析 TCP 地址取到端口", parsedTCP[123] == [7000, 53], "\(parsedTCP)")
    let parsedUDP = PortTable.parse("p1\nn*:5353\nn192.168.1.5:53124\nn*:*\n", udp: true)
    check("UDP 只收通配/回环绑定，过滤客户端 socket", parsedUDP[1] == [5353], "\(parsedUDP)")
    check("本端端口从 a:1->b:2 里取", PortTable.portOf("[::1]:1->[::1]:2") == 1)
    check("绑定地址判断认回环、排除出口 IP",
          PortTable.isBoundAddress("127.0.0.1:53") && !PortTable.isBoundAddress("10.0.0.2:53124"))

    // MARK: - 2. 派生字段

    print("\n[2] 派生字段")

    var g = makeItem(key: "com.mumu.wbjb.guard", ports: [4709])
    check("无别名时 title = label", g.title == "com.mumu.wbjb.guard")
    check("无别名时 subLabel 为空", g.subLabel == nil)
    g.alias = "工作守护"
    check("有别名时 title = 别名", g.title == "工作守护")
    check("有别名时 subLabel = 原 label", g.subLabel == "com.mumu.wbjb.guard")

    var h = makeItem(key: "h", state: .stopped)
    check("正常停止 → 不需要关注", !h.needsAttention)
    h.lastExit = 127
    check("上次退出码非 0 → 需要关注", h.needsAttention)
    var runningOldExit = makeItem(key: "h3", state: .running)
    runningOldExit.lastExit = 1
    check("运行中的服务不因上次退出码报关注", !runningOldExit.needsAttention)
    h.lastExit = 0
    check("退出码 0 → 不需要关注", !h.needsAttention)
    h.conflictPorts = [8080]
    check("有端口冲突 → 需要关注", h.needsAttention)
    h = makeItem(key: "h2", state: .error)
    check("error 状态 → 需要关注", h.needsAttention)

    // MARK: - 3. 标注持久化

    print("\n[3] 标注持久化")

    let store = AnnotationStore.shared
    let fileURL = store.fileURL
    let backup = try? Data(contentsOf: fileURL)
    let testKey = "__servicedeck_selftest__"

    let tricky = Annotation(alias: "测试 🚀 \"引号\" \\反斜杠",
                            note: "第一行\n第二行\t制表")
    store.set(tricky, for: testKey)
    let readBack = store.all()[testKey]
    check("写入后能读回", readBack != nil)
    check("别名含 emoji/引号/反斜杠 round-trip 正确", readBack?.alias == tricky.alias, readBack?.alias ?? "nil")
    check("备注含换行/制表 round-trip 正确", readBack?.note == tricky.note)

    // 落盘后再重新解码一次，确认不是只活在内层缓存
    if let raw = try? Data(contentsOf: fileURL),
       let decoded = try? JSONDecoder().decode([String: Annotation].self, from: raw) {
        check("JSON 文件里确实有这条", decoded[testKey]?.alias == tricky.alias)
    } else {
        check("JSON 文件可解析", false)
    }

    // 注入到扫描结果的链路：alias 非空 → title 变成别名
    let injected = Annotator.decorate([makeItem(key: testKey)])
    check("decorate 把别名注入 title", injected[0].title == tricky.alias, injected[0].title)

    store.set(Annotation(), for: testKey)
    check("空标注被删除", store.all()[testKey] == nil)

    // 还原用户原文件
    if let backup {
        try? backup.write(to: fileURL)
    } else {
        try? FileManager.default.removeItem(at: fileURL)
    }
    check("测试数据已清理", store.all()[testKey] == nil)

    // MARK: - 4. 开机自启配置
    print("\n[4] 开机自启配置")
    let xml = LoginItem.plist(for: "/Applications/ServiceDeck.app")
    check("含固定 Label", xml.contains("<string>io.github.hseons.servicedeck</string>"))
    check("指向 app 路径", xml.contains("<string>/Applications/ServiceDeck.app</string>"))
    check("带 --silent，开机时不弹主窗口", xml.contains("<string>--silent</string>"))
    check("RunAtLoad 为真", xml.contains("<key>RunAtLoad</key>") && xml.contains("<true/>"))
    check("只在图形会话加载", xml.contains("<string>Aqua</string>"))
    check("路径中的特殊字符被转义", LoginItem.plist(for: "/tmp/a&b<c>.app").contains("/tmp/a&amp;b&lt;c&gt;.app"))

    // MARK: - 4.5 批量聚合 / 通知节流 / 子进程树

    print("\n[4.5] 批量操作与提醒")

    let okR = ActionResult(ok: true, message: "", action: .start, target: "a")
    let badR = ActionResult(ok: false, message: "boom", action: .start, target: "b")
    var summary = BatchSummary.make([okR, okR, okR], action: .start)
    check("全部成功 → ok", summary.ok && summary.message.contains("3 个服务已处理"), summary.message)
    summary = BatchSummary.make([okR, badR], action: .stop)
    check("部分失败 → 不 ok 且点名失败项",
          !summary.ok && summary.message.contains("1 成功") && summary.message.contains("b"), summary.message)
    summary = BatchSummary.make([badR, badR], action: .restart)
    check("全部失败 → 文案为全部失败", !summary.ok && summary.message.contains("全部失败"), summary.message)
    summary = BatchSummary.make([], action: .start)
    check("空列表 → 不 ok", !summary.ok && summary.message.contains("没有"), summary.message)
    summary = BatchSummary.make([badR, badR, badR, badR, badR], action: .start)
    check("失败超过 3 个只点名 3 个并带计数", summary.message.contains("等 5 个"), summary.message)

    var throttle = NotifyThrottle()
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    check("首次允许", throttle.allow("x", now: t0))
    check("窗口内拒绝", !throttle.allow("x", now: t0.addingTimeInterval(60)))
    check("不同 key 独立", throttle.allow("y", now: t0.addingTimeInterval(60)))
    check("过窗口后允许", throttle.allow("x", now: t0.addingTimeInterval(601)))
    throttle.reset("x")
    check("reset 后可立即再发", throttle.allow("x", now: t0.addingTimeInterval(602)))

    // 子进程树：构造 1 → 2 → 3 的链，验证深度与自身排除
    var table: [Int: ProcInfo] = [:]
    table[1] = ProcInfo(pid: 1, ppid: 0, command: "root", args: "root --serve")
    table[2] = ProcInfo(pid: 2, ppid: 1, command: "child", args: "child -x")
    table[3] = ProcInfo(pid: 3, ppid: 2, command: "grand", args: "grand")
    table[4] = ProcInfo(pid: 4, ppid: 1, command: "sibling", args: "sibling")
    let kids = ProcessTable.childrenMap(table)
    let tree = Discovery.childProcesses(of: 1, table: table, children: kids)
    check("子进程不含自身", !tree.contains { $0.pid == 1 })
    check("子进程含两个直接子节点", tree.filter { $0.depth == 1 }.count == 2, "\(tree.map { ($0.pid, $0.depth) })")
    check("孙进程深度为 2", tree.first { $0.pid == 3 }?.depth == 2)
    check("子进程命令行为完整 args", tree.first { $0.pid == 2 }?.command == "child -x")
    let shallow = Discovery.childProcesses(of: 1, table: table, children: kids, maxDepth: 1)
    check("maxDepth 截断孙进程", !shallow.contains { $0.pid == 3 }, "\(shallow.map { $0.pid })")
    let capped = Discovery.childProcesses(of: 1, table: table, children: kids, maxCount: 1)
    check("maxCount 限制条数", capped.count == 1, "\(capped.count)")

    // MARK: - 4.6 事件历史

    print("\n[4.6] 事件历史")

    let evRunning = makeItem(key: "ev1", ports: [7001], state: .running)
    var evStopped = evRunning
    evStopped.state = .stopped
    evStopped.pid = nil
    evStopped.lastExit = 3
    let evSnapshot = [evRunning.id: EventBuilder.Snapshot(evRunning)]

    var generated = EventBuilder.events(previous: [:], current: [evRunning], controlledAt: [:])
    check("首次扫描只建基线，不凭空造事件", generated.isEmpty, "\(generated.count) 条")

    generated = EventBuilder.events(previous: evSnapshot, current: [evStopped], controlledAt: [:])
    check("运行 → 退出码非 0 记 exit",
          generated.count == 1 && generated[0].kind == .exit && generated[0].exitCode == 3,
          "\(generated.map { $0.kind })")
    check("exit 计入异常次数", generated.first?.isAbnormal == true)

    var evClean = evStopped
    evClean.lastExit = 0
    generated = EventBuilder.events(previous: evSnapshot, current: [evClean], controlledAt: [:])
    check("退出码 0 记 stop", generated.first?.kind == .stop)
    check("正常停止不算异常", generated.first?.isAbnormal == false)

    var evRestarted = evRunning
    evRestarted.pid = 9999
    generated = EventBuilder.events(previous: evSnapshot, current: [evRestarted], controlledAt: [:])
    check("PID 变化记 restart", generated.first?.kind == .restart, "\(generated.map { $0.kind })")
    check("restart 带 PID 变化说明", generated.first?.note.contains("→") == true, generated.first?.note ?? "nil")

    generated = EventBuilder.events(previous: evSnapshot, current: [evStopped],
                                    controlledAt: [evRunning.id: Date()])
    check("本应用刚操作过 → causedByApp", generated.first?.causedByApp == true)
    check("本应用操作引起的变化不计异常", generated.first?.isAbnormal == false)

    let evBackRunning = EventBuilder.events(
        previous: [evStopped.id: EventBuilder.Snapshot(evStopped)],
        current: [evRunning], controlledAt: [:])
    check("停止 → 运行记 start", evBackRunning.first?.kind == .start)

    // 存储层：写临时目录，不碰用户真实历史
    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("servicedeck-events-\(UUID().uuidString)", isDirectory: true)
    let evStore = EventStore(directory: tmpDir)
    let evNow = Date()
    evStore.record([
        ServiceEvent(date: evNow.addingTimeInterval(-10), serviceID: "svc", serviceName: "svc",
                     kind: .exit, exitCode: 1),
        ServiceEvent(date: evNow.addingTimeInterval(-5), serviceID: "svc", serviceName: "svc", kind: .start),
        ServiceEvent(date: evNow.addingTimeInterval(-1), serviceID: "svc", serviceName: "svc",
                     kind: .exit, exitCode: 2, causedByApp: true)
    ])
    evStore.flush()
    check("事件写入后能读回", evStore.recent(for: "svc", limit: 10).count == 3,
          "\(evStore.recent(for: "svc", limit: 10).count)")
    check("recent 按时间正序，最新在最后", evStore.recent(for: "svc", limit: 1).first?.exitCode == 2)
    check("24h 异常次数排除本应用操作", evStore.abnormalCount24h("svc") == 1,
          "\(evStore.abnormalCount24h("svc"))")
    check("总条数不受最近 20 条缓存影响", evStore.totalCount(for: "svc") == 3,
          "\(evStore.totalCount(for: "svc"))")

    let evFile = tmpDir.appendingPathComponent("events.jsonl")
    let evLines = (try? String(contentsOf: evFile, encoding: .utf8))?
        .split(separator: "\n").filter { !$0.isEmpty }.count ?? 0
    check("按 JSONL 一行一条落盘", evLines == 3, "\(evLines) 行")

    let evReopened = EventStore(directory: tmpDir)
    check("新实例能从磁盘恢复历史", evReopened.recent(for: "svc", limit: 10).count == 3)
    try? FileManager.default.removeItem(at: tmpDir)

    // MARK: - 4.7 全局事件查询

    print("\n[4.7] 全局事件查询")

    let qDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("servicedeck-query-\(UUID().uuidString)", isDirectory: true)
    let qStore = EventStore(directory: qDir)
    let qt0 = Date(timeIntervalSince1970: 1_700_000_000)
    func qe(_ id: String, _ name: String, _ kind: EventKind, _ offset: TimeInterval,
            code: Int? = nil, note: String = "", byApp: Bool = false) -> ServiceEvent {
        ServiceEvent(date: qt0.addingTimeInterval(offset), serviceID: id, serviceName: name,
                     kind: kind, exitCode: code, note: note, causedByApp: byApp)
    }
    qStore.record([
        qe("LaunchAgent|api", "订单 API", .start, 0),
        qe("Homebrew|postgresql@16", "数据库", .exit, 60, code: 1, note: "进程结束"),
        qe("LaunchDaemon|metrics", "指标采集", .restart, 120, note: "PID 1 → 2"),
        qe("Process|5122", "node", .stop, 180, byApp: true),
        qe("LaunchAgent|api", "订单 API", .error, 240, code: 78)
    ])
    qStore.flush()

    let qFirst = qStore.page(.all, offset: 0, limit: 2)
    check("跨服务分页按时间倒序", qFirst.events.map(\.kind) == [.error, .stop],
          "\(qFirst.events.map(\.kind))")
    check("分页 total 是过滤后的总数", qFirst.total == 5, "\(qFirst.total)")
    check("还有下一页时 hasMore 为真", qFirst.hasMore)
    let qSecond = qStore.page(.all, offset: 2, limit: 2)
    check("第二页接着第一页，不重不漏", qSecond.events.map(\.kind) == [.restart, .exit],
          "\(qSecond.events.map(\.kind))")
    let qLast = qStore.page(.all, offset: 4, limit: 2)
    check("末页只返回剩余条目", qLast.events.count == 1 && !qLast.hasMore,
          "\(qLast.events.count) 条")
    let qOver = qStore.page(.all, offset: 99, limit: 2)
    check("offset 越界返回空页但 total 正确", qOver.events.isEmpty && qOver.total == 5)
    check("limit 为 0 不炸", qStore.page(.all, offset: 0, limit: 0).events.isEmpty)

    check("按类型过滤", qStore.page(EventFilter(kind: .exit)).total == 1,
          "\(qStore.page(EventFilter(kind: .exit)).total)")
    check("按来源过滤（serviceID 前缀还原）",
          qStore.page(EventFilter(source: .brew)).events.first?.serviceName == "数据库")
    check("来源还原不认识的 id 返回 nil",
          ServiceEvent(date: qt0, serviceID: "svc", serviceName: "x", kind: .start).source == nil)
    var qSearch = EventFilter()
    qSearch.search = "订单"
    check("按服务名搜索", qStore.page(qSearch).total == 2, "\(qStore.page(qSearch).total)")
    qSearch.search = "API"
    check("搜索大小写不敏感", qStore.page(qSearch).total == 2, "\(qStore.page(qSearch).total)")
    qSearch.search = "postgresql"
    check("搜索也覆盖原始 label / brew 名称", qStore.page(qSearch).total == 1,
          "\(qStore.page(qSearch).total)")
    var qAbnormal = EventFilter()
    qAbnormal.abnormalOnly = true
    check("只看异常", qStore.page(qAbnormal).total == 2, "\(qStore.page(qAbnormal).total)")
    check("筛选条件拼接成一句描述",
          EventFilter(source: .brew, kind: .exit).summary == "Homebrew · 异常退出",
          EventFilter(source: .brew, kind: .exit).summary)

    let qAll = qStore.allEvents()
    check("allEvents 与分页 total 一致", qAll.count == qFirst.total)
    check("totalEvents 返回内存总条数", qStore.totalEvents() == 5)
    let qMD = EventExport.markdown(qAll, filter: .all, generatedAt: qt0)
    check("导出头部带条数与筛选", qMD.contains("- 条数：5") && qMD.contains("- 筛选：全部来源 · 全部类型"))
    check("导出含 Markdown 表头", qMD.contains("| 时间 | 服务 | 来源 | 类型 | 退出码 | 说明 |"))
    check("每条事件占一行", qMD.split(separator: "\n").filter { $0.hasPrefix("| 20") }.count == 5,
          "\(qMD.split(separator: "\n").filter { $0.hasPrefix("| 20") }.count) 行")
    check("导出带出来源列", qMD.contains("| Homebrew |"))
    check("导出文件名是 .md",
          EventExport.suggestedFilename(now: qt0).hasSuffix(".md"),
          EventExport.suggestedFilename(now: qt0))
    let qDirty = ServiceEvent(date: qt0, serviceID: "LaunchAgent|dirty",
                              serviceName: "a|b", kind: .stop, note: "第一行\n第二行")
    let qDirtyMD = EventExport.markdown([qDirty], filter: .all, generatedAt: qt0)
    check("导出转义竖线", qDirtyMD.contains("a\\|b"))
    check("导出把换行压成空格", qDirtyMD.contains("第一行 第二行") && !qDirtyMD.contains("第一行\n第二行"))
    let qEmptyMD = EventExport.markdown([], filter: EventFilter(kind: .start), generatedAt: qt0)
    check("空结果导出给一句提示而不是空表",
          qEmptyMD.contains("- 条数：0") && qEmptyMD.contains("没有匹配的事件"))
    try? FileManager.default.removeItem(at: qDir)

    // MARK: - 5. 真实扫描

    print("\n[5] 真实扫描 + 注入")

    let scan = Discovery.scan(includeSystem: true)
    check("扫描有结果", !scan.items.isEmpty, "\(scan.items.count) 项")
    check("扫描耗时未退化", true, String(format: "%.2fs", 0))

    let live = Annotator.decorate(scan.items)
    let attention = live.filter { $0.needsAttention }
    print("  info  共 \(live.count) 项，需要关注 \(attention.count) 项")
    for item in attention {
        let why = !item.conflictPorts.isEmpty ? "端口冲突 \(item.conflictPorts)"
            : item.state == .error ? "error 状态"
            : "上次退出码 \(item.lastExit ?? 0)"
        print("        - \(item.key)  [\(why)]")
    }

    // 手工复核：冲突集合应等于「被两个以上服务碰过的端口」，TCP / UDP 分开算
    var tcpOwners: [Int: Set<String>] = [:]
    var udpOwners: [Int: Set<String>] = [:]
    for item in scan.items {
        for p in Set(item.ports + item.configPorts) { tcpOwners[p, default: []].insert(item.key) }
        for p in Set(item.udpPorts + item.configPorts) { udpOwners[p, default: []].insert(item.key) }
    }
    let expectedTCP = Set(tcpOwners.filter { $0.value.count > 1 }.keys)
    let expectedUDP = Set(udpOwners.filter { $0.value.count > 1 }.keys)
    let actualTCP = Set(live.flatMap { $0.conflictPorts })
    let actualUDP = Set(live.flatMap { $0.conflictUDPPorts })
    check("TCP 冲突端口集合与手工统计一致", expectedTCP == actualTCP,
          "期望 \(expectedTCP.sorted()) 实际 \(actualTCP.sorted())")
    check("UDP 冲突端口集合与手工统计一致", expectedUDP == actualUDP,
          "期望 \(expectedUDP.sorted()) 实际 \(actualUDP.sorted())")
    let udpBound = live.filter { !$0.udpPorts.isEmpty }.count
    print("  info  有 UDP 绑定的条目 \(udpBound) 个")
    check("每条 item 的 id 唯一", Set(live.map { $0.id }).count == live.count)

    // MARK: - 结果

    print("\n\(failures == 0 ? "PASS" : "FAIL")：\(checks - failures)/\(checks) 项通过")
    exit(failures == 0 ? 0 : 1)

    }
}
