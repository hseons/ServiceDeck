# ServiceDeck

macOS 上所有正在跑的服务，一个窗口看全 —— launchd 用户服务、launchd 系统守护、Homebrew services，以及没人托管、但正在占着端口的进程。看到状态，也能直接开关。

![ServiceDeck 主窗口](docs/main-window.png)

<p align="center"><img src="docs/batch-mode.png" width="720" alt="批量操作"></p>

> 截图里的服务名都是虚构样例，由 `make_shots.sh` 用 `-D DEMO` 编出的演示版生成，不读本机数据。

## 为什么又写一个

已有的工具都只覆盖一类来源：

| 项目 | Star | 覆盖范围 |
|---|---|---|
| [WailBrew](https://github.com/wickenico/WailBrew) | 2.8k | 只有 Homebrew |
| [LaunchdUI](https://github.com/azu/launchd-ui) | 172 | 只有 launchd |
| [pylaunchd](https://github.com/glowinthedark/pylaunchd) | 76 | 只有 launchd，命令行 |
| [ldmanager](https://github.com/roeehrl/ldmanager) | 31 | 只有 launchd |

真实的 Mac 上，服务是混着来的：`~/Library/LaunchAgents` 里一堆自己写的守护、`/Library/LaunchDaemons` 里 root 跑的、`brew services` 管理的，再加一堆根本不在任何配置里、只是被 shell 或某个 app 拉起来的 node / python / Electron 进程。想知道「4318 端口是谁在占」得开三个工具。

ServiceDeck 把这四类塞进一个列表，并且把**端口归到具体服务上**。

## 功能

**四类来源统一**

| 来源 | 说明 | 权限 |
|---|---|---|
| 用户服务 | `~/Library/LaunchAgents` + `launchctl list` | 免密 |
| 系统守护 | `/Library/LaunchAgents` + `/Library/LaunchDaemons` | 需要管理员 |
| Homebrew | `brew services list` | 免密 |
| 独立进程 | 正在监听端口、但不归 launchd / brew 管的进程 | 只能结束 |

**端口自动关联（TCP + UDP）**

`lsof` 同时查 TCP LISTEN 和 UDP 绑定，按进程树归到服务上。UDP 没有 LISTEN 状态，判断标准是「绑在通配或回环地址上」——客户端 socket 连出去之后会绑在具体出口 IP 上，那些不算。详情里 UDP 端口单独一行、带 `udp` 后缀、换一个色相，同一个端口号的 TCP/UDP 是两个独立 socket。

plist 里声明的端口（`PORT=8795`、`--port 8089`）单独标成灰色的「配置」——因为它可能根本没起来，也可能被别人占着。

**端口冲突检测**

两个以上服务碰同一个端口时，两边都标红三角。TCP 和 UDP 分池判断：A 监听 8080/TCP、B 绑定 8080/UDP 不算冲突。典型场景：A 服务停着但配置了 8795，B 正占着 8795，你点 A 的启动会直接失败——现在能提前看到。

**事件历史**

每次状态变化（启动 / 停止 / 异常退出 / 重启 / 进入错误状态）追加写进 `~/Library/Application Support/ServiceDeck/events.jsonl`，一行一条 JSON。详情面板的「最近事件」卡片显示该服务最近 6 条；侧栏「需要关注」按最近 24 小时的异常次数排序，反复被 KeepAlive 拉起的服务排在最前面。

这一条顺带补上了退出提醒的缺口：系统通知没被授权、或者当时人不在电脑前，事后还能查到「它几点挂的、退出码多少」。本应用自己发起的启停会标 `causedByApp`，不计入异常次数。

**全局事件视图**

侧栏「事件」把四类来源的事件排成一条时间线，按天分组、倒序排列，一行放得下时间 / 服务 / 类型 / 退出码 / 说明。排查「A 挂了之后 B 也跟着挂」这类连锁故障时，不用逐个点开详情比对时间。

![事件视图](docs/events.png)

- 按来源（用户服务 / 系统守护 / Homebrew / 独立进程）和类型（启动 / 停止 / 异常退出 / 重启 / 异常状态）过滤，可以叠加「只看异常」
- 搜索框按服务名筛（别名不影响事件，事件里存的是扫描到的显示名）
- 点任意一行跳到该服务的详情，直接接着处理
- 导出 Markdown：复制到剪贴板或存成 `.md`，带上导出时间、筛选条件和时间范围，贴进 issue 就能复现上下文

事件多的时候先渲染 200 条，「加载更多」继续往下翻；底部一直显示「已显示 x / 共 y 条」。

<p align="center"><img src="docs/events-filtered.png" width="720" alt="只看异常"></p>

**进程树**

launchd 服务常常只是个壳：真正的活是它 fork 出来的子进程在干。详情里的「进程」卡片按层展开（最多 4 层、20 个节点），每层都显示完整命令行——node 主进程下面挂着的 worker、esbuild，一行就能看清。

**批量操作**

工具栏的 checklist 进入多选，底部浮出操作条：已选 N 项 / 全选 / 启动 / 停止 / 重启 / 完成。串行执行，每步之后重扫，最后汇总成一句「3 个成功，1 个失败」，不是挨个弹窗。

**退出提醒**

服务从「运行中」变成「没在跑」时发一条系统通知。同一服务 10 分钟内只提醒一次，避免 KeepAlive 反复重启时刷屏；自己刚点过停止的服务不算（45 秒内的主动操作会被排除）。通知没被授权时，菜单里直接显示原因，并给一个跳到系统设置的入口。

**一键开关**

启动 / 停止 / 重启 / 启用 / 禁用，行内 hover 直接可点。操作后会自动重扫并在界面上复检结果，不是「发完命令就算成功」。

**别名与备注**

`com.mumu.wbjb.guard` 这种 label 光看猜不出干嘛的，起个别名「工作守护」，列表里就显示别名（副行保留原 label）。备注可以写「退出会导致自动化任务掉线」。存在 `~/Library/Application Support/ServiceDeck/annotations.json`，可以直接编辑。

**标签（跨来源分组）**

来源（LaunchAgent / LaunchDaemon / Homebrew / 独立进程）分不出「后端」「数据库」「和某个项目相关」——这些是跨来源的维度，40 个条目以后按来源找东西还是要滚很久。

给服务打上标签，侧栏就多出一组标签视图，点进去是**所有来源**里带这个标签的服务，同一视图里仍按来源分组。打标签有三条路：

- 列表右上角打开 checklist（多选批量操作）→ 勾服务 → 底部操作条「打标签」→ 选已有标签或新建
- 详情面板「标注」卡片里直接输入，回车加上；胶囊上的 × 摘掉，点胶囊跳到该标签视图
- 侧栏「新建标签」先建一个空标签，再往里挑服务

标签可以重命名和删除（侧栏标签行右键）。删除会从每个服务上摘掉，因此变空的标注一并清掉，不留孤儿。服务卸载后留下的孤儿标签也会显示在侧栏（带问号角标），点得进、删得掉。搜索同时覆盖标签。

旧版 `annotations.json` 直接升级可读：缺 `tags` 字段按空数组处理。

**需要关注**

只列出异常退出（退出码非 0）、状态错误、端口冲突的服务，默认按最近 24 小时异常次数排序。侧栏有计数角标和「24 小时内 N 次异常」，菜单栏图标会变成警告三角。

**其它**

- 日志内联查看，可开「跟随」自动刷新
- 搜索覆盖名称、别名、备注、标签、端口
- 复制当前列表为 Markdown 表格
- 菜单栏常驻，图标显示运行中数量

## 安装

需要 macOS 14+、Xcode Command Line Tools（`xcode-select --install`）或完整 Xcode。

```bash
git clone https://github.com/hseons/ServiceDeck.git
cd ServiceDeck
./build.sh          # 产物在 build/ServiceDeck.app
open build/ServiceDeck.app
```

装到「应用程序」，顺便开启开机自启：

```bash
./install.sh                  # 只安装
./install.sh --login-item     # 安装 + 开机自启
```

`build.sh` 用 `swiftc` 直接编译，不需要 Xcode 工程文件，最后 ad-hoc 签名（`codesign -s -`）。首次打开如果被 Gatekeeper 拦，右键 → 打开，或 `xattr -cr /Applications/ServiceDeck.app`。

## 使用

侧栏分三组：七个服务视图（全部 / 运行中 / 需要关注 / 用户服务 / 系统守护 / Homebrew / 独立进程）、历史分组下的「事件」、以及标签分组（打过标签后才出现，见上面的「标签」）。事件视图把全部服务的变化按时间倒序排列，支持来源 / 类型过滤、服务名搜索和导出 Markdown；点一行会跳回对应的服务。标签视图是跨来源的，同一标签下的服务仍按来源分组显示。

列表行 hover 出三个按钮：启动或停止、重启、更多（启用/禁用/结束进程/复制命令）。右侧详情面板分卡片：端口（TCP 一行、UDP 一行、配置端口一行）、标识（label、PID、上次退出码）、最近事件、进程、定义（命令行、plist 路径、RunAtLoad/KeepAlive）、标注、日志。

列表工具栏左侧的 checklist 按钮进入多选，底部浮出批量操作条（启动 / 停止 / 重启 / 打标签）；详情面板里的「进程」卡片展开子进程树。菜单栏面板底部有三个常驻开关：开机自启、仅显示运行中、退出。点菜单栏图标里的「主窗口」可以打开完整界面。

独立进程（第四类）只能「结束」——它没有守护配置，杀了不会自己回来，也没法由这个应用拉起。想要托管就给它写个 launchd plist。

## 开机自启

菜单栏面板底部，或主窗口工具栏的 ⋯ 菜单里打开「开机自启」。

打开后写入 `~/Library/LaunchAgents/io.github.hseons.servicedeck.plist`，登录时由 launchd 拉起，带 `--silent`：只驻留菜单栏，不弹主窗口；点菜单栏图标的「主窗口」才会出现界面。

没用 `SMAppService`：那套 API 要求 app 有稳定签名标识，本项目是 ad-hoc 签名，注册失败时界面上看不出来。LaunchAgent 就是一个 plist，指向哪个路径、有没有被 launchd 加载都可以直接查。

app 换位置（比如从 `build/` 挪到 `/Applications`）后，下次启动会自动把 plist 里的路径改过来。

## 工作原理

每次扫描约 0.5–1 秒（本机 39 个条目实测 0.9 秒），5 秒自动刷新一次：

1. `launchctl list` → 已注册的 label、PID、上次退出码
2. `launchctl print-disabled` → 哪些被禁用
3. `ps -axo pid,ppid,comm,args` → 全量进程树
4. `lsof -nP -iTCP -sTCP:LISTEN` 与 `lsof -nP -iUDP` 并行 → 谁在监听/绑定哪些端口
5. 扫三个 plist 目录补全定义（命令行、日志路径、RunAtLoad），再补两类条目：有注册没 plist 的残留项、有绑定没人管的进程
6. 和上一轮扫描的 state/PID/退出码比对，变化写成事件追加到 `events.jsonl`

控制走 `launchctl bootstrap / bootout / kickstart / enable / disable`（用户域免密，系统域走一次管理员授权弹窗）和 `brew services start|stop|restart`。

细节和踩过的坑写在 [docs/architecture.md](docs/architecture.md)，下一步计划在 [docs/roadmap.md](docs/roadmap.md)。

## 自检

```bash
./build/selfcheck    # 163 项断言：冲突判定（TCP/UDP 分池）、端口表解析、派生字段、标注持久化、tags 迁移与标签操作、批量汇总、提醒节流、事件生成与落盘、跨服务分页与过滤、Markdown 导出、真实扫描一致性
./build/storecheck   # 73 项断言：标签的整条交互链路（跨来源视图、批量/单条打标签、重命名合并、删除不留孤儿、空标签、孤儿标签、搜索与导出）
./build/dump         # 命令行打印扫描结果，不启动 GUI
./build/control start <label>   # 命令行执行一次操作并复检
```

`selfcheck` 退出码 0 表示全通过。它会临时写一条测试标注，跑完还原你的 `annotations.json`。

`storecheck` 驱动的是真实的 `ServiceStore`（吃演示数据，标注落在临时目录），覆盖 selfcheck 碰不到的属性联动和落盘时序——标签那几个坑都是它抓出来的。

## 已知限制

- 端口只覆盖 **TCP LISTEN** 与 **UDP 绑定**，纯 unix socket 不显示
- UDP 只保留绑在通配/回环地址上的 socket；绑在具体出口 IP 上的客户端 socket 会被过滤，避免每个标签页都往列表里塞随机端口
- 事件历史只记录本应用运行期间观察到的变化；应用没开着的那段时间，只能看到 `launchctl` 保留的最后一次退出码
- 服务第一次被扫到时只建立基线，不补造「启动」事件
- 系统守护的启停需要管理员密码（`osascript` 提权弹窗）
- 独立进程无法被拉起，只能结束
- 不解析 `ProgramArguments` 里的变量展开，配置端口靠正则匹配 `-p/--port/PORT=` 这类写法，自定义格式会漏
- 系统通知需要在「系统设置 › 通知」里允许 ServiceDeck；ad-hoc 签名的 app 有时不出现授权入口，此时靠菜单栏告警图标和「需要关注」视图兜底
- 未做代码签名公证（ad-hoc 签名），分发靠源码构建

## License

MIT
