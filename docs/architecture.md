# Architecture

## 数据模型

```
ServiceItem
├─ 标识      id / key(launchd label、brew 名称、或 pid:<n>) / displayName
├─ 来源      kind: launchAgent | launchDaemon | brew | process
├─ 状态      state: running | stopped | disabled | notLoaded | error | unknown
│            pid / lastExit
├─ 定义      plistPath / program / arguments / workingDirectory
│            runAtLoad / keepAlive / stdoutPath / stderrPath
├─ 端口      ports（lsof 实测 TCP LISTEN）
│            udpPorts（lsof 实测 UDP 绑定，只算通配/回环地址）
│            configPorts（命令行或 plist 里声明、但没有实际绑定）
│            conflictPorts / conflictUDPPorts（decorate 阶段按协议分池算出）
└─ 用户数据  alias / note（来自 annotations.json）
```

派生字段：`title`（有别名用别名）、`subLabel`（别名存在时的原 label）、`isRunning`、`controllable`、`needsAttention`、`hasPortConflict`、`conflictLabels`（`:8080` / `5353/udp`）、`logPath`。

## 扫描流程

`Discovery.scan(includeSystem:)`，本机 39 项约 0.9s：

```
1. launchctl list              → [(label, pid, lastExit)]
2. launchctl print-disabled    → Set<label>（gui 域 + system 域各一次）
3. ps -axo pid,ppid,comm,args  → 进程表 + 父子关系
4. lsof -nP -iTCP -sTCP:LISTEN ┐
   lsof -nP -iUDP              ┘ 并行 → [(pid, port, proto)]
5. brew services list          → [(name, status, file)]
6. 扫 plist 目录               → 定义信息
7. 补残留：有注册但无 plist 的 label
8. 补独立进程：有监听但不在前两类里的 pid
9. Annotator.decorate          → 注入别名 + 算端口冲突
10. EventBuilder.events        → 和上一轮快照比对，变化写进事件历史
```

第 4 步的两条 lsof 各约 0.37s，用 `DispatchGroup` 并行发出，总耗时不会翻倍。两边的输出格式一致（`-F pcn`，行首 `p` 是 pid、`n` 是地址），差别只在 UDP 多一道 `isBoundAddress` 过滤。

第 7 步必须在第 8 步之前。否则一个「已注册但 plist 已删」的进程会同时生成残留条目和独立进程条目，列表里出现两条。

## 端口归属

进程表给出 pid → ppid 的树。对每个正在监听的 pid：

1. 沿 ppid 向上找，看有没有哪个祖先的 pid 等于某个 launchd 条目的 pid
2. 找到就归给那个服务；找不到就归给「独立进程」

`ps` 的 `comm` 字段只有 16 字节，长路径会被截断成 `.loc`、`De` 这种垃圾。所以进程名走 `proc_pidpath(pid, buf, 4096)` 拿完整路径。

## 端口冲突

TCP 和 UDP 是两个独立的命名空间：A 监听 8080/TCP、B 绑定 8080/UDP 可以共存，判断必须分池。

```
tcpOwners[port] ← ports      + configPorts
udpOwners[port] ← udpPorts   + configPorts
```

configPorts 同时进两个池子：命令行里写 `PORT=5353` 时看不出协议，只能两边都算，让冲突提示偏保守。每池内统计碰过该端口的 `key` 数量，超过一个就是冲突，两边都标；同一个服务同时监听和声明同一端口去重后只剩它自己，不算冲突。

UDP 的「绑定」判断在 `PortTable.isBoundAddress`：host 为空、`*`、`0.0.0.0`、`[::]`、`::`、`127.*`、`[::1]`、`::1` 才算。原因是不这么滤的话，每个浏览器标签页、每个 DNS 查询都会在 `lsof -iUDP` 里留一条绑在出口 IP 上的 socket，列表会被随机高端口塞满。

## 事件历史

`EventBuilder` 只做一件事：拿上一轮的 `Snapshot(state, pid, lastExit)` 和这一轮的 `ServiceItem` 比，产出 `ServiceEvent`。规则是按顺序命中的：

| 变化 | 事件 | 说明 |
|---|---|---|
| 首次见到这个服务 | 无 | 只建基线。否则第一次启动应用会给 40 个服务各补一条假事件 |
| running → 非 running，error 或 lastExit ≠ 0 | `exit` | 异常退出，带退出码 |
| running → 非 running，其余 | `stop` | 正常停止，KeepAlive 关闭时手动停也走这里 |
| running → running，pid 变了 | `restart` | note 记 `PID a → b`，KeepAlive 拉起、崩溃自启都算 |
| 其余 state 变化 | `start` / `error` / `stop` | 按新状态取 |

`controlledAt[id]` 在 45 秒内出现过，就把事件标成 `causedByApp`。同一次 diff 既喂事件历史、也喂退出提醒（`notifyUnexpected`），所以不会出现「发了通知但历史里没有」；`causedByApp` 的事件不发通知，也不计入异常次数（`ServiceEvent.isAbnormal`）。

`EventStore` 单例，落盘 `~/Library/Application Support/ServiceDeck/events.jsonl`，一行一条 JSON（ISO8601 日期、sortedKeys），新文件权限 0600。写入走独立串行队列追加，读完维护 `recentCache`（每个服务最近 20 条）和 24 小时异常计数；文件超过 1.5MB 时压成最近 4000 条，用临时文件 + `replaceItemAt` 原子替换。坏行（半行写入、外部编辑）直接跳过，不让一条脏数据把整个历史读崩。

`@Published revision` 每次写入后自增，`Store` 订阅它并转成 `eventTick`，详情页靠读这个值建立 SwiftUI 依赖——事件是副作用写进来的，不挂在 items 上。

## 全局事件视图

时间线本身不新增存储，只是在 `EventStore.all` 上换了个读取方向：`page(filter:offset:limit:)` 在串行队列里把 `all` 反过来、按 `EventFilter.matches` 过滤、再切片，同时返回 `total` 和 `hasMore`。切片前先算总数，所以「已显示 8 / 共 30 条」和 offset 越界都能给出准确值；`limit <= 0` 返回空页而不是崩掉。

`EventFilter` 是纯值类型，四个条件：来源、类型、只看异常、搜索词。搜索只匹配 `serviceName` 和 `serviceID` 的小写形式（别名不参与——事件里存的是扫描那一刻的显示名，用别名筛会漏掉改名之前的历史）。条件对象的 `activeSummary` 给副标题和空态用，`summary` 给导出头部用；空态文案用前者，否则明明只搜了一个词，页面上却写着「全部来源 · 全部类型」。

来源不单独存字段：`serviceID` 的格式是 `kind.rawValue|key`（`Discovery` 生成），`ServiceEvent.source` 就取竖线前那段去匹配 `ServiceKind(rawValue:)`。大小写敏感是刻意的——`LaunchAgent` 和 `launchAgent` 只差一个字母，模糊匹配会把来源认错，而写错来源比显示「未知来源」更难查。老数据里如果有小写前缀，会显示问号图标，这是可见的坏味道，不是静默兜底。

界面在 `EventsView.swift`：`ScrollView` + `LazyVStack(pinnedViews: [.sectionHeaders])` 按 `Calendar.startOfDay` 分组，组头吸顶显示「今天 / 昨天 / M月d日 EEEE」。行是手画的，不用 `List`——和 `ServiceListPane` 同一个原因（见「行选择不能用 List(selection:)」），而且这里要的是单行密度：时间 56pt 等宽、类型 50pt、退出码 54pt 三个固定列，说明列才能每行从同一个 x 开始。退出码只在非 0 时画成胶囊，0 和 nil 都留空。

分页只在前端做：`pageSize = 200`，`@State shown` 从 200 起步，「加载更多」时加 200；筛选条件一变就重置回 200。`EventStore` 里最多 4000 条，所以最坏情况是 20 次「加载更多」，不需要真正的游标分页。每次 body 求值都会走一次 `page()`，在串行队列上同步读数组——4000 条过滤一遍是微秒级，比把整份数据 `@Published` 到 SwiftUI 里更省事，也不会因为事件写入触发整表重绘。

导出 `EventExport.markdown` 是纯函数，输入事件数组、筛选条件和时间，输出 Markdown 表格：单元格里的 `|` 转义成 `\|`、换行压成空格，否则一条带竖线的备注就能把表格拆坏。文件名 `servicedeck-events-yyyyMMdd-HHmm.md`。「复制 Markdown」和「导出为文件…」共用同一份文本，避免两条路径慢慢长歪。

侧栏的 `List` 选择值从 `KindFilter` 换成了 `SideSection`（`.services(KindFilter)` / `.events`），`Store.open(_:)` 负责把选择同步回 `filter`，这样原来的「用户服务」等视图逻辑一行没改。点击事件行调 `focusService(_:)`：切到 `.services(.all)`、清空 `filter`、`select(item)`，落在详情面板上。

## 控制

`Controller.perform(_:on:)`：

| 操作 | launchAgent/Daemon | brew | process |
|---|---|---|---|
| start | `launchctl enable` + `bootstrap` + `kickstart` | `brew services start` | 不支持 |
| stop | `launchctl bootout` | `brew services stop` | `kill -TERM` |
| restart | `kickstart -k` | `brew services restart` | 不支持 |
| enable | `launchctl enable` | — | — |
| disable | `launchctl disable` + `bootout` | — | — |

用户域用 `gui/<uid>/<label>`，免密。系统域用 `system/<label>`，命令包进 `osascript -e 'do shell script "..." with administrator privileges'` 弹一次授权。

操作完成后 `Store.perform` 会等 0.8–1.0s 再重扫，把真实结果写回界面——不是发完命令就报成功。

## 两个构建坑

**SwiftUI 宏**。`@State`、`@Binding` 这些是宏，不是编译器内置。Command Line Tools 自带的 `host/plugins/` 里只有 `libObservationMacros`、`libSwiftMacros`、`testing`，缺 `libSwiftUIMacros`。直接用 CLT 编译会报：

```
external macro implementation type 'SwiftUIMacros.StateMacro'
could not be found for macro 'State()'
```

解法是指向 Xcode 里的那份：

```bash
swiftc -load-plugin-library \
  /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib \
  ...
```

`build.sh` 会探测三个候选路径，找不到就报错退出。

`selfcheck` 额外链接了 `Sources/Events.swift` 和 `-framework Combine`：事件存储用 `ObservableObject` 暴露 revision。其余命令行工具不需要事件层，别顺手加进 `CORE`。

`storecheck` 是唯一需要 `-D DEMO` 的命令行产物：它驱动的是真实的 `ServiceStore`，靠 `DemoData` 的 13 条演示数据跑标签链路。所以它不能只带 `CORE`，得把 `Sources/*.swift` 里除 `main.swift` 之外的都编进去（`main.swift` 里有 `@main`，带进来就撞）。

**`@main`**。`Sources/main.swift` 里有 `@main struct ServiceDeckApp`，只要模块里存在任何顶层代码（哪怕注释掉的片段残留），就会报 `'main' attribute cannot be used in a module that contains top-level code`。必须加 `-parse-as-library`。

## 行选择不能用 List(selection:)

行里放了启停按钮之后，macOS 的 NSTableView 就不再把这个 row 的点击转成选择——点行没反应，只有方向键能换选中（方向键走键盘焦点，与鼠标 hit-test 无关）。

在 row 上补 `.onTapGesture` 或 `.simultaneousGesture` 都不触发，事件已经被行内的 Button 消费掉了。最后改成 `ScrollView + LazyVStack` 自绘列表：点击用 `.onTapGesture` 显式写 selection，按钮照常工作，右键用 `.contextMenu`。

## 操作后要等状态收敛

`launchctl bootstrap` 是异步的：命令返回 0 时进程可能还没 fork，紧接着扫一次会得到「未加载」，界面上看起来就是点了启动没反应。

`Store.perform` 里加了最多 3 轮、每轮 0.7 秒的重试，直到目标状态符合预期（start/restart → running，stop/disable/kill → 非 running，enable → 非 disabled）才把结果写回界面。

## 上次退出码不是错误

`launchctl list` 的 status 列会保留上一轮的退出码。一个正在运行的守护进程，上次重启退过 1 是很常见的事，把它算成「需要关注」就是纯噪声。

所以 `needsAttention` 只对**未运行**的服务检查 `lastExit`。

## 管道死锁

第一版扫描要 20.77 秒。原因是 `Shell.run` 这样写：

```swift
process.waitUntilExit()
let data = pipe.fileHandleForReading.readDataToEndOfFile()
```

`ps -axo` 的输出超过 64KB 管道缓冲区时，子进程阻塞在 write，父进程阻塞在 waitUntilExit，互锁到超时。单独跑 `ps` 实测 20.066s。

改成两个后台线程并发 `readDataToEndOfFile()`，主线程轮询 `p.isRunning` 到 deadline，超时才 terminate：

```swift
DispatchQueue.global(qos: .userInitiated).async {
    outData = outPipe.fileHandleForReading.readDataToEndOfFile()
}
DispatchQueue.global(qos: .userInitiated).async {
    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
}
while process.isRunning && Date() < deadline {
    usleep(5_000)
}
```

修复后 `ps` 0.054s，整轮扫描 0.151s。

## 缓存

`brew services list` 要 0.5s，是扫描里最慢的一步。`Discovery` 用一个 60 秒的静态缓存，`force: true` 可以绕过（手动刷新时用）。

## 标注存储

`~/Library/Application Support/ServiceDeck/annotations.json`：

```json
{
  "com.mumu.wbjb.guard": {
    "alias": "工作助手守护",
    "note": "退出会导致自动化任务掉线",
    "tags": ["后端", "项目 A"]
  }
}
```

`AnnotationStore` 是单例，用独立 `DispatchQueue` 串行化读写，写入走 `Data.write(options: .atomic)`。alias、note 都为空**且没有标签**时视为删除，不会留空对象。

### tags 的兼容与迁移

`tags` 是 1.5.0 加的。合成的 `Decodable` 不会用属性默认值——缺字段直接 `keyNotFound`，会让整份旧文件读不出来。所以 `Annotation` 手写了 `init(from:)`，用 `decodeIfPresent` 兜底成空数组。这条有专门的迁移测试（`selfcheck` 的 `[3.5]`）。

标签名统一走 `TagName.normalize`（压空白）+ `TagName.key`（lowercased）比较，所以「后端」和「 后端 」是同一个标签，大小写不同的也不会有两份。

### 标签不是一张独立的表

标注文件里没有「标签表」，标签集合由每个条目上的 `tags` 数组推导（`TagOps.stats`）。这带来两个设计后果：

1. **删除必须穿透所有条目**。`TagOps.delete` 从每个条目上摘掉该标签，条目因此变空就整条删掉——否则会留下 `{"tags": []}` 这种空对象。
2. **孤儿标签只能从文件推导**。服务卸载后标注还留着，如果标签清单只从扫描结果生成，这个标签就永远看不见、也删不掉。所以 `stats` 从**标注文件**取标签集合，用扫描结果算 `count`，剩下的算 `orphanCount`。

反过来，新建的空标签磁盘上还没有，只能先放在 `ServiceStore.draftTags` 里活着；打完第一个服务后由文件接管，`reloadTags()` 会把它从草稿里摘掉。

改名/删除一次会动很多条目，逐条 `set` 等于反复重写同一个文件，所以 `AnnotationStore` 加了 `replaceAll(_:)` 一次落盘。

### 演示构建必须隔离标注文件

`make_shots.sh` 用 `-D DEMO` 编译的演示版截图，演示条目的 key 是 `dev.studio.api`、`Homebrew|postgresql@16` 这类——和真机上真实的 label 长得一样。1.5.0 之前，只要在演示窗口里打一个标签，`AnnotationStore.shared` 就会把虚构标签写进用户真正的 `annotations.json`。

现在 `AnnotationStore.prepareIsolatedStorage(at:)` 可以在 `shared` 首次访问前改掉存储目录，演示模式（`ServiceStore.init` 的 `DemoMode.isActive` 分支）把它指到 `FileManager.default.temporaryDirectory/ServiceDeckDemo`。`build/storecheck` 用的是同一套隔离。

注意 `loadDemo()` 还得把演示标注**真的写进**那个临时文件（`replaceAll(seeded)`），不能只在内存里造 `tagStats`：否则用户第一次打标签时 `commitTagChange` 走 `reloadTags()` 从空文件重算，侧栏标签会当场塌成一条。

### 标签视图与来源筛选的关系

侧栏的 `SideSection` 有三个成员：`.services(KindFilter)`、`.events`、`.tag(String)`。标签视图是跨来源的，因此 `visibleItems` 在 `activeTag != nil` 时**不应用** `KindFilter`——否则「标签 + 上一次点的来源」会变成交集，用户点开标签只看到一行。搜索和「仅显示运行中」仍然生效。

### 整表回贴，不是逐条 apply

标签改动后的内存同步走 `TagOps.applied(_:to:)`，按 items 全量覆盖（表里没有的 key 视为无标注），而不是 `for (key, a) in result.map { apply(a, to: key) }`。

原因是删除标签时，只挂着这一个标签的条目会整条从 map 里消失。遍历 map 就漏掉它，内存里那条会一直留着已经不存在的标签——侧栏已经没有这个标签了，行上却还带着。这个 bug 是 `build/storecheck` 抓出来的。
