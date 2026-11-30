import Foundation

// MARK: - 演示模式
//
// 只在带 -D DEMO 编译时生效（见 make_shots.sh）。
// 正式构建里 DemoMode.isActive 恒为 false，下面的样例数据也完全不参与编译，
// 截图和文档用的是虚构服务，不会把谁本机跑了什么带出去。

enum DemoMode {
    #if DEMO
    static let isActive = true
    #else
    static let isActive = false
    #endif
}

#if DEMO

enum DemoData {

    static let items: [ServiceItem] = [

        ServiceItem(
            id: "LaunchAgent|dev.studio.api",
            key: "dev.studio.api",
            displayName: "dev.studio.api",
            kind: .launchAgent,
            state: .running,
            pid: 4211,
            lastExit: 0,
            plistPath: "/Users/demo/Library/LaunchAgents/dev.studio.api.plist",
            program: "/opt/homebrew/bin/node",
            arguments: ["/Users/demo/apps/api/dist/index.js", "--port", "8080"],
            stdoutPath: "/Users/demo/Library/Logs/studio/api.log",
            stderrPath: "/Users/demo/Library/Logs/studio/api.error.log",
            runAtLoad: true,
            keepAlive: true,
            workingDirectory: "/Users/demo/apps/api",
            ports: [8080],
            udpPorts: [5353],
            alias: "订单 API",
            note: "对外接口，改端口前先看 nginx 转发规则",
            tags: ["后端", "工作室"],
            conflictPorts: [8080],
            childProcesses: [
                ChildProc(pid: 4218, ppid: 4211, name: "node",
                          command: "/opt/homebrew/bin/node /Users/demo/apps/api/dist/worker.js",
                          depth: 1),
                ChildProc(pid: 4225, ppid: 4218, name: "esbuild",
                          command: "/Users/demo/apps/api/node_modules/.bin/esbuild --service=0.19",
                          depth: 2)
            ]
        ),

        ServiceItem(
            id: "LaunchAgent|dev.studio.realtime",
            key: "dev.studio.realtime",
            displayName: "dev.studio.realtime",
            kind: .launchAgent,
            state: .running,
            pid: 4232,
            lastExit: 0,
            plistPath: "/Users/demo/Library/LaunchAgents/dev.studio.realtime.plist",
            program: "/opt/homebrew/bin/node",
            arguments: ["/Users/demo/apps/realtime/server.js"],
            stdoutPath: "/Users/demo/Library/Logs/studio/realtime.log",
            runAtLoad: true,
            keepAlive: true,
            ports: [9091],
            udpPorts: [9090],
            alias: "实时网关",
            tags: ["后端", "工作室"],
        ),

        ServiceItem(
            id: "LaunchAgent|dev.studio.worker",
            key: "dev.studio.worker",
            displayName: "dev.studio.worker",
            kind: .launchAgent,
            state: .running,
            pid: 4250,
            lastExit: 1,
            plistPath: "/Users/demo/Library/LaunchAgents/dev.studio.worker.plist",
            program: "/Users/demo/.local/bin/worker",
            arguments: ["--concurrency", "4"],
            stdoutPath: "/Users/demo/Library/Logs/studio/worker.log",
            runAtLoad: true,
            keepAlive: true,
            udpPorts: [5044],
            note: "上次重启退过 1，现在跑着，不用管；日志走 UDP 转发",
            tags: ["后端", "工作室"],
        ),

        ServiceItem(
            id: "LaunchAgent|dev.studio.scheduler",
            key: "dev.studio.scheduler",
            displayName: "dev.studio.scheduler",
            kind: .launchAgent,
            state: .stopped,
            lastExit: 2,
            plistPath: "/Users/demo/Library/LaunchAgents/dev.studio.scheduler.plist",
            program: "/Users/demo/.local/bin/scheduler",
            arguments: ["--every", "60s"],
            stdoutPath: "/Users/demo/Library/Logs/studio/scheduler.log",
            runAtLoad: false,
            tags: ["后端"],
        ),

        ServiceItem(
            id: "LaunchAgent|dev.studio.web",
            key: "dev.studio.web",
            displayName: "dev.studio.web",
            kind: .launchAgent,
            state: .running,
            pid: 4301,
            lastExit: 0,
            plistPath: "/Users/demo/Library/LaunchAgents/dev.studio.web.plist",
            program: "/opt/homebrew/bin/node",
            arguments: ["/Users/demo/apps/web/.output/server/index.mjs"],
            stdoutPath: "/Users/demo/Library/Logs/studio/web.log",
            runAtLoad: true,
            ports: [3000],
            alias: "控制台",
            tags: ["前端", "工作室"],
        ),

        ServiceItem(
            id: "LaunchAgent|dev.studio.legacy-api",
            key: "dev.studio.legacy-api",
            displayName: "dev.studio.legacy-api",
            kind: .launchAgent,
            state: .disabled,
            plistPath: "/Users/demo/Library/LaunchAgents/dev.studio.legacy-api.plist",
            program: "/Users/demo/.local/bin/legacy-api",
            arguments: ["--port", "8080"],
            configPorts: [8080],
            note: "已经停用，配置文件还留着 8080",
            tags: ["后端", "待清理"],
            conflictPorts: [8080]
        ),

        ServiceItem(
            id: "LaunchAgent|dev.studio.docs",
            key: "dev.studio.docs",
            displayName: "dev.studio.docs",
            kind: .launchAgent,
            state: .notLoaded,
            plistPath: "/Users/demo/Library/LaunchAgents/dev.studio.docs.plist",
            program: "/opt/homebrew/bin/node",
            arguments: ["/Users/demo/apps/docs/serve.js"],
            runAtLoad: false,
            configPorts: [5044],
            tags: ["前端", "文档"],
            conflictUDPPorts: [5044]
        ),

        ServiceItem(
            id: "LaunchDaemon|com.example.metrics",
            key: "com.example.metrics",
            displayName: "com.example.metrics",
            kind: .launchDaemon,
            state: .running,
            pid: 388,
            lastExit: 0,
            plistPath: "/Library/LaunchDaemons/com.example.metrics.plist",
            program: "/usr/local/bin/metrics-agent",
            arguments: ["--listen", ":9100"],
            stdoutPath: "/var/log/metrics.log",
            runAtLoad: true,
            keepAlive: true,
            ports: [9100],
            udpPorts: [8125],
            user: "root",
            alias: "指标采集",
            tags: ["监控"],
        ),

        ServiceItem(
            id: "LaunchDaemon|com.example.agent",
            key: "com.example.agent",
            displayName: "com.example.agent",
            kind: .launchDaemon,
            state: .stopped,
            lastExit: 0,
            plistPath: "/Library/LaunchDaemons/com.example.agent.plist",
            program: "/usr/local/bin/agent",
            runAtLoad: false,
            user: "root",
            tags: ["监控", "系统"],
        ),

        ServiceItem(
            id: "Homebrew|postgresql@16",
            key: "postgresql@16",
            displayName: "postgresql@16",
            kind: .brew,
            state: .running,
            pid: 902,
            lastExit: 0,
            program: "/opt/homebrew/opt/postgresql@16/bin/postgres",
            arguments: ["-D", "/opt/homebrew/var/postgresql@16"],
            stdoutPath: "/opt/homebrew/var/log/postgresql@16.log",
            ports: [5432],
            brewName: "postgresql@16",
            brewFile: "/Users/demo/Library/LaunchAgents/homebrew.mxcl.postgresql@16.plist",
            alias: "数据库",
            tags: ["数据库"],
        ),

        ServiceItem(
            id: "Homebrew|redis",
            key: "redis",
            displayName: "redis",
            kind: .brew,
            state: .stopped,
            lastExit: 0,
            program: "/opt/homebrew/opt/redis/bin/redis-server",
            configPorts: [6379],
            brewName: "redis",
            brewFile: "/Users/demo/Library/LaunchAgents/homebrew.mxcl.redis.plist",
            tags: ["数据库", "缓存"],
        ),

        ServiceItem(
            id: "Process|5122",
            key: "pid:5122",
            displayName: "node",
            kind: .process,
            state: .running,
            pid: 5122,
            program: "/Users/demo/.nvm/versions/node/v22.11.0/bin/node",
            arguments: ["vite", "--port", "5173"],
            workingDirectory: "/Users/demo/apps/dashboard",
            ports: [5173],
            commandLine: "node /Users/demo/apps/dashboard/node_modules/.bin/vite --port 5173",
            tags: ["前端"],
        ),

        ServiceItem(
            id: "Process|5150",
            key: "pid:5150",
            displayName: "python3",
            kind: .process,
            state: .running,
            pid: 5150,
            program: "/opt/homebrew/bin/python3.12",
            arguments: ["-m", "http.server", "8000"],
            workingDirectory: "/Users/demo/share",
            ports: [8000],
            commandLine: "python3 -m http.server 8000",
            tags: ["工具"]
        )
    ]

    static let logSample = """
    [08:32:11] studio-api 1.4.2 starting
    [08:32:11] config loaded from /Users/demo/apps/api/.env
    [08:32:11] listening on :8080
    [08:32:11] connected to postgresql://localhost:5432/studio
    [08:32:14] worker pool ready (4 threads)
    [08:33:02] GET /api/orders 200 12ms
    [08:33:02] GET  /api/orders/1024 200 4ms
    [08:33:07] POST /api/orders 201 31ms
    [08:33:19] cache warm-up complete (1284 keys)
    [08:33:41] GET  /api/orders?status=open 200 9ms
    """

    /// 演示用事件历史。时间按「相对现在」算，截图永远看起来是新鲜的；
    /// 只进内存（EventStore.seedDemo），不写进真实的 events.jsonl。
    static let events: [ServiceEvent] = {
        let now = Date()
        func e(_ sid: String, _ name: String, _ kind: EventKind, ago: TimeInterval,
               code: Int? = nil, note: String = "", byApp: Bool = false) -> ServiceEvent {
            ServiceEvent(date: now.addingTimeInterval(-ago), serviceID: sid, serviceName: name,
                         kind: kind, exitCode: code, note: note, causedByApp: byApp)
        }
        let api = "LaunchAgent|dev.studio.api"
        let worker = "LaunchAgent|dev.studio.worker"
        let scheduler = "LaunchAgent|dev.studio.scheduler"
        let legacy = "LaunchAgent|dev.studio.legacy-api"
        let metrics = "LaunchDaemon|com.example.metrics"
        let pg = "Homebrew|postgresql@16"
        let vite = "Process|5122"

        return [
            e(api, "订单 API", .start, ago: 18_400),
            e(api, "订单 API", .exit, ago: 14_200, code: 1, note: "进程结束"),
            e(api, "订单 API", .restart, ago: 14_180, note: "PID 4099 → 4211"),
            e(api, "订单 API", .exit, ago: 9_300, code: 1, note: "进程结束"),
            e(api, "订单 API", .restart, ago: 9_280, note: "PID 4150 → 4211"),

            e(worker, "worker", .exit, ago: 25_800, code: 1, note: "进程结束"),
            e(worker, "worker", .restart, ago: 25_780, note: "PID 4190 → 4250"),
            e(worker, "worker", .exit, ago: 7_500, code: 1, note: "进程结束"),
            e(worker, "worker", .restart, ago: 7_480, note: "PID 4221 → 4250"),
            e(worker, "worker", .exit, ago: 2_400, code: 1, note: "进程结束"),
            e(worker, "worker", .restart, ago: 2_380, note: "PID 4244 → 4250"),

            e(scheduler, "scheduler", .exit, ago: 32_400, code: 2, note: "进程结束"),
            e(scheduler, "scheduler", .stop, ago: 30_000),

            e(legacy, "legacy-api", .stop, ago: 1_800, byApp: true),

            // 向前铺满三天：全局时间线要有跨天的分组，来源也要四种都能筛出来
            e(metrics, "指标采集", .restart, ago: 50_400, note: "PID 3712 → 3806"),
            e(pg, "数据库", .start, ago: 51_000),
            e(vite, "node", .stop, ago: 52_200, byApp: true),
            e(vite, "node", .start, ago: 52_100, byApp: true),
            e(legacy, "legacy-api", .exit, ago: 55_800, code: 78, note: "进程结束"),
            e(scheduler, "scheduler", .start, ago: 56_400),

            e(metrics, "指标采集", .error, ago: 93_600, code: 3),
            e(metrics, "指标采集", .start, ago: 93_500),
            e(api, "订单 API", .start, ago: 94_200),
            e(worker, "worker", .start, ago: 94_000),
            e(pg, "数据库", .stop, ago: 140_400),

            e(pg, "数据库", .start, ago: 176_400),
            e(metrics, "指标采集", .exit, ago: 180_000, code: 1, note: "进程结束"),
            e(metrics, "指标采集", .start, ago: 179_900),
            e(vite, "node", .start, ago: 190_000),
            e(worker, "worker", .stop, ago: 182_600)
        ].sorted { $0.date < $1.date }
    }()
}

#endif
