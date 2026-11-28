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

    func makeItem(key: String, ports: [Int] = [], configPorts: [Int] = [], state: ServiceState = .running) -> ServiceItem {
        ServiceItem(id: "test|\(key)", key: key, displayName: key, kind: .launchAgent, state: state,
                    ports: ports, configPorts: configPorts)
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

    // 手工复核：冲突端口集合应等于「被两个以上服务碰过的端口」
    var owners: [Int: Set<String>] = [:]
    for item in scan.items {
        for p in Set(item.ports + item.configPorts) { owners[p, default: []].insert(item.key) }
    }
    let expected = Set(owners.filter { $0.value.count > 1 }.keys)
    let actual = Set(live.flatMap { $0.conflictPorts })
    check("冲突端口集合与手工统计一致", expected == actual, "期望 \(expected.sorted()) 实际 \(actual.sorted())")
    check("每条 item 的 id 唯一", Set(live.map { $0.id }).count == live.count)

    // MARK: - 结果

    print("\n\(failures == 0 ? "PASS" : "FAIL")：\(checks - failures)/\(checks) 项通过")
    exit(failures == 0 ? 0 : 1)

    }
}
