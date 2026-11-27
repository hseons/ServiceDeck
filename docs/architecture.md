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
├─ 端口      ports（lsof 实测监听）
│            configPorts（命令行或 plist 里声明、但没在监听）
│            conflictPorts（decorate 阶段算出，>1 个服务碰过）
└─ 用户数据  alias / note（来自 annotations.json）
```

派生字段：`title`（有别名用别名）、`subLabel`（别名存在时的原 label）、`isRunning`、`controllable`、`needsAttention`、`logPath`。

## 扫描流程

`Discovery.scan(includeSystem:)`，约 0.5s：

```
1. launchctl list              → [(label, pid, lastExit)]
2. launchctl print-disabled    → Set<label>（gui 域 + system 域各一次）
3. ps -axo pid,ppid,comm,args  → 进程表 + 父子关系
4. lsof -nP -iTCP -sTCP:LISTEN → [(pid, port)]
5. brew services list          → [(name, status, file)]
6. 扫 plist 目录               → 定义信息
7. 补残留：有注册但无 plist 的 label
8. 补独立进程：有监听但不在前两类里的 pid
9. Annotator.decorate          → 注入别名 + 算端口冲突
```

第 7 步必须在第 8 步之前。否则一个「已注册但 plist 已删」的进程会同时生成残留条目和独立进程条目，列表里出现两条。

## 端口归属

进程表给出 pid → ppid 的树。对每个正在监听的 pid：

1. 沿 ppid 向上找，看有没有哪个祖先的 pid 等于某个 launchd 条目的 pid
2. 找到就归给那个服务；找不到就归给「独立进程」

`ps` 的 `comm` 字段只有 16 字节，长路径会被截断成 `.loc`、`De` 这种垃圾。所以进程名走 `proc_pidpath(pid, buf, 4096)` 拿完整路径。

## 端口冲突

把 `ports + configPorts` 放进同一个池子，统计每个端口被哪些 `key` 碰过。超过一个就是冲突，两边都标。

同一个服务同时监听和声明同一端口不算冲突（去重后只有它自己）。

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
    "note": "退出会导致自动化任务掉线"
  }
}
```

`AnnotationStore` 是单例，用独立 `DispatchQueue` 串行化读写，写入走 `Data.write(options: .atomic)`。别名的 alias 和 note 都为空时视为删除，不会留空对象。
