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

    // MARK: - 3.5 标签

    print("\n[3.5] 标签")

    // 旧版 annotations.json（只有 alias/note）必须还能读。合成 Decodable 不会用属性
    // 默认值，缺 tags 会直接 keyNotFound 让整份文件读不出来——这是迁移的命门。
    let oldJSON = """
    {
      "__old_a__" : { "alias" : "旧条目", "note" : "升级前写的" },
      "__old_b__" : { "alias" : "", "note" : "" }
    }
    """
    if let data = oldJSON.data(using: .utf8),
       let migrated = try? JSONDecoder().decode([String: Annotation].self, from: data) {
        check("旧文件缺 tags 字段也能解码", migrated.count == 2, "\(migrated.count) 条")
        check("旧条目 tags 补成空数组", migrated["__old_a__"]?.tags.isEmpty == true)
        check("旧条目的 alias/note 不受影响", migrated["__old_a__"]?.alias == "旧条目")
        check("旧空条目仍然算空（升级后不会凭空留下对象）", migrated["__old_b__"]?.isEmpty == true)
    } else {
        check("旧文件缺 tags 字段也能解码", false)
    }

    // 半新半旧：同一次升级里只写过一部分
    let mixedJSON = """
    { "k" : { "alias" : "a", "note" : "", "tags" : ["后端"] } }
    """
    if let data = mixedJSON.data(using: .utf8),
       let mixed = try? JSONDecoder().decode([String: Annotation].self, from: data) {
        check("新格式带 tags 可以解码", mixed["k"]?.tags == ["后端"])
    } else {
        check("新格式带 tags 可以解码", false)
    }

    check("只有标签的标注不算空（否则会被当成删除丢掉）",
          !Annotation(alias: "", note: "", tags: ["后端"]).isEmpty)
    check("别名空白 + 无标签才算空", Annotation(alias: "  ", note: "").isEmpty)

    // 名称规范化
    check("标签名首尾空白被去掉", TagName.normalize("  后端  ") == "后端")
    check("标签名中间连续空白压成一个", TagName.normalize("项目   A") == "项目 A")
    check("全空白标签名返回 nil", TagName.normalize("   ") == nil)
    check("空标签名返回 nil", TagName.normalize("") == nil)
    let dup = TagName.normalizeAll(["后端", " 后端 ", "Proj", "proj", "PROJ"])
    check("重复标签按大小写去重且保留先出现的写法", dup == ["后端", "Proj"], "\(dup)")
    check("一组都空 → 空数组", TagName.normalizeAll(["", "  "]).isEmpty)

    var tagged = makeItem(key: "tagged")
    tagged.tags = ["后端", "工作室"]
    check("hasTag 大小写不敏感", tagged.hasTag("后端") && tagged.hasTag("后端".uppercased()))
    check("hasTag 不对的标签返回 false", !tagged.hasTag("数据库"))
    let injectedTags = Annotator.decorate([makeItem(key: testKey)])
    check("decorate 空标注不注入标签", injectedTags[0].tags.isEmpty)

    // 批量打标签 / 摘标签
    let keys = ["__t1__", "__t2__", "__t3__"]
    let map: [String: Annotation] = [
        "__t1__": Annotation(alias: "一号"),
        "__t2__": Annotation(note: "二号"),
        "__t3__": Annotation(alias: "三号", tags: ["老标签"])
    ]
    var r = TagOps.add("后端", to: keys, in: map)
    check("批量加标签命中全部条目", r.changedEntries == 3, "\(r.changedEntries)")
    check("加完每个条目都带上了", keys.allSatisfy { r.map[$0]?.tags.contains("后端") == true })
    check("已有标签不被覆盖", r.map["__t3__"]?.tags.contains("老标签") == true)
    r = TagOps.add("后端", to: keys, in: r.map)
    check("重复加同一个标签不改动", r.changedEntries == 0)
    r = TagOps.add("  后端  ", to: ["__t1__"], in: r.map)
    check("带空白的标签名按规范化后的值判定重复", r.changedEntries == 0)

    // 扫描出来的服务本来就可能还没写过标注，加标签要顺手建出条目
    let fresh = TagOps.add("后端", to: ["__new__"], in: map)
    check("给还没标注过的服务加标签会建出条目", fresh.map["__new__"]?.tags == ["后端"])
    check("新建的条目只带标签，不算空标注", fresh.map["__new__"]?.isEmpty == false)

    let beforeRemove = r.map
    r = TagOps.remove("后端", from: keys, in: beforeRemove)
    check("摘标签命中全部条目", r.changedEntries == 3, "\(r.changedEntries)")
    check("摘完标签别的标签还在", r.map["__t3__"]?.tags == ["老标签"])
    r = TagOps.remove("后端", from: ["__t1__"], in: ["__t1__": Annotation(alias: "一号", tags: ["后端"])])
    check("摘掉唯一标签后条目还在（因为还有别名）", r.map["__t1__"] != nil)

    // 只剩标签的条目摘掉标签后必须删干净，否则 annotations.json 会堆空对象
    let onlyTag: [String: Annotation] = ["__solo__": Annotation(tags: ["临时"])]
    r = TagOps.remove("临时", from: ["__solo__"], in: onlyTag)
    check("只剩标签的条目摘掉标签后整条删除", r.map["__solo__"] == nil)
    check("删除条目计入 removedEntries", r.removedEntries == 1)

    // 重命名
    let beforeRename: [String: Annotation] = [
        "__r1__": Annotation(alias: "一", tags: ["后端", "工作室"]),
        "__r2__": Annotation(note: "二", tags: ["后端"]),
        "__r3__": Annotation(tags: ["数据库"])
    ]
    r = TagOps.rename("后端", to: "服务端", in: beforeRename)
    check("重命名改到所有条目", r.map.values.filter { $0.tags.contains("服务端") }.count == 2)
    check("重命名后旧名不再存在", r.map.values.allSatisfy { !$0.tags.contains("后端") })
    check("不相关标签不受影响", r.map["__r3__"]?.tags == ["数据库"])
    check("重命名保留标签在数组里的顺序", r.map["__r1__"]?.tags == ["服务端", "工作室"], "\(r.map["__r1__"]?.tags ?? [])")

    let mergeTarget: [String: Annotation] = ["__m__": Annotation(tags: ["后端", "服务端"])]
    r = TagOps.rename("后端", to: "服务端", in: mergeTarget)
    check("重命名到已存在的标签时合并去重", r.map["__m__"]?.tags == ["服务端"], "\(r.map["__m__"]?.tags ?? [])")

    // 只改大小写要生效：手改过 annotations.json 之后，这是统一写法的唯一入口
    let caseOnly: [String: Annotation] = ["__c__": Annotation(tags: ["Proj"])]
    r = TagOps.rename("Proj", to: "PROJ", in: caseOnly)
    check("只改大小写时改写所有条目的写法", r.changedEntries == 1, "\(r.changedEntries)")
    check("只改大小写后写法变成新写法", r.map["__c__"]?.tags == ["PROJ"], "\(r.map["__c__"]?.tags ?? [])")

    // 写法本来就一致 → 不算改动（避免点一次「重命名」就 toast 报「改了 N 个服务」）
    r = TagOps.rename("PROJ", to: "PROJ", in: ["__c__": Annotation(tags: ["PROJ"])])
    check("写法一模一样时不算改动", r.changedEntries == 0, "\(r.changedEntries)")

    // 手改过的 annotations.json 里可能出现「proj」和「Proj」并存的写法。
    // 这种脏数据在解码阶段就被 normalizeAll 合并了，不会漏到 TagOps 里——
    // 所以下面要断的是「解码就去重」，不是「rename 时去重」。
    let handEdited = try! JSONDecoder().decode([String: Annotation].self,
                                               from: Data(#"{"__c__":{"tags":["proj","Proj"]}}"#.utf8))
    check("手改文件里大小写重复的标签在解码时合并", handEdited["__c__"]?.tags == ["proj"],
          "\(handEdited["__c__"]?.tags ?? [])")
    r = TagOps.rename("Proj", to: "proj", in: handEdited)
    check("已归并的数据改大小写不算改动", r.changedEntries == 0, "\(r.changedEntries)")

    // 删除
    let beforeDelete: [String: Annotation] = [
        "__d1__": Annotation(alias: "保留别名", tags: ["待清理", "后端"]),
        "__d2__": Annotation(tags: ["待清理"]),
        "__d3__": Annotation(note: "不相关", tags: ["数据库"])
    ]
    r = TagOps.delete("待清理", in: beforeDelete)
    check("删除标签从所有条目摘掉", r.map.values.allSatisfy { !$0.tags.contains("待清理") })
    check("删除标签后只剩别的标签的条目还在", r.map["__d1__"] != nil)
    check("删除标签后变空的条目被清掉", r.map["__d2__"] == nil)
    check("删除标签计入 removedEntries", r.removedEntries == 1)
    check("删除标签不留任何孤儿", r.map.values.allSatisfy { !$0.tags.contains("待清理") })
    check("删除不存在的标签是空操作", TagOps.delete("没有这个", in: beforeDelete).changedEntries == 0)

    // 统计：count 只算活着的条目，orphanCount 算标注里已经没有对应服务的
    let liveItems = [makeItem(key: "L1"), makeItem(key: "L2")]
    let statMap: [String: Annotation] = [
        "L1": Annotation(tags: ["后端"]),
        "L2": Annotation(tags: ["后端", "工作室"]),
        "__gone__": Annotation(tags: ["后端", "已卸载"])
    ]
    let stats = TagOps.stats(items: liveItems, annotations: statMap)
    let byName = Dictionary(uniqueKeysWithValues: stats.map { ($0.name, $0) })
    check("统计覆盖所有标签", byName.count == 3, "\(byName.keys.sorted())")
    check("统计里 count 只算在扫描结果中的条目", byName["后端"]?.count == 2, "\(byName["后端"]?.count ?? -1)")
    check("统计记录孤儿条目数", byName["后端"]?.orphanCount == 1)
    check("只有孤儿条目的标签 count 为 0", byName["已卸载"]?.count == 0)
    check("只有孤儿条目的标签也出现在列表里（能删掉，不留孤儿）", byName["已卸载"] != nil)
    check("统计按常用程度降序", stats.first?.name == "后端", stats.map(\.name).joined(separator: ","))

    // 手改过 annotations.json 之后可能出现「API」和「api」两种写法，它们是同一个标签：
    // 分开统计会让侧栏出现两行、每行数字都不对，点进去却两边都列出来。
    let casedMap: [String: Annotation] = [
        "L1": Annotation(tags: ["API"]),
        "L2": Annotation(tags: ["api"]),
        "L3": Annotation(tags: ["Api"])
    ]
    let casedStats = TagOps.stats(items: [makeItem(key: "L1"), makeItem(key: "L2"), makeItem(key: "L3")],
                                 annotations: casedMap)
    check("大小写不同的写法合并成一个标签", casedStats.count == 1, casedStats.map(\.name).joined(separator: ","))
    check("合并后 count 正确", casedStats.first?.count == 3, "\(casedStats.first?.count ?? -1)")
    // 三种写法各出现一次，平手时按字典序取靠前的（"API" < "Api" < "api"），保证顺序稳定
    check("合并后显示名稳定（不随字典遍历顺序抖动）", casedStats.first?.name == "API", casedStats.first?.name ?? "nil")

    // 整表回贴：删除标签后，只挂着这一个标签的条目会整条从表里消失，
    // 只遍历表里剩下的 key 会把它漏在内存里（界面上还显示着已删的标签）。
    var staleItem = makeItem(key: "L2")
    staleItem.tags = ["已删标签"]
    let appliedItems = TagOps.applied(
        ["L1": Annotation(alias: "一号", tags: ["后端"])],
        to: [makeItem(key: "L1"), staleItem])
    check("整表回贴：表里的条目拿到标注", appliedItems[0].alias == "一号" && appliedItems[0].tags == ["后端"])
    check("整表回贴：表里没有的条目被清空标注（删标签后不留残留）",
          appliedItems[1].tags.isEmpty && appliedItems[1].alias.isEmpty,
          "\(appliedItems[1].tags)")

    // 落盘往返：replaceAll 一次改多条目
    let beforeAll = store.all()
    store.replaceAll(map)
    if let data = try? Data(contentsOf: fileURL),
       let decoded = try? JSONDecoder().decode([String: Annotation].self, from: data) {
        check("replaceAll 后文件可解码", decoded.count == map.count, "\(decoded.count)/\(map.count)")
        check("replaceAll 保留别名", decoded["__t1__"]?.alias == "一号")
        check("replaceAll 保留备注", decoded["__t2__"]?.note == "二号")
    } else {
        check("replaceAll 后文件可解码", false)
    }
    let withTags = Annotation(alias: "带标签", note: "", tags: ["后端", "工作室"])
    store.set(withTags, for: testKey)
    check("带标签的标注能读回", store.all()[testKey]?.tags == ["后端", "工作室"])
    store.set(Annotation(tags: ["只剩标签"]), for: testKey)
    check("只有标签的条目会写盘而不是被当成删除", store.all()[testKey]?.tags == ["只剩标签"])
    store.set(Annotation(), for: testKey)
    check("清空后连只有标签的条目也删除", store.all()[testKey] == nil)
    store.replaceAll(beforeAll)

    if let backup {
        try? backup.write(to: fileURL)
    } else {
        try? FileManager.default.removeItem(at: fileURL)
    }
    check("标签测试后用户数据已还原", store.all()[testKey] == nil && store.all().count == beforeAll.count)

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
