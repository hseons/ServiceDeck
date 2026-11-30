import SwiftUI
import AppKit

// MARK: - 应用入口

@main
struct ServiceDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = ServiceStore()

    var body: some Scene {
        Window("ServiceDeck", id: "main") {
            MainView()
                .environmentObject(store)
                .frame(minWidth: 900, minHeight: 560)
                #if DEMO
                // 截图脚本用：SD_APPEARANCE=light 时强制浅色。NSApp/window 的
                // appearance 都盖不住 SwiftUI 场景，只能在 scene 层指定。
                .preferredColorScheme(ProcessInfo.processInfo.environment["SD_APPEARANCE"] == "light" ? .light : nil)
                #endif
        }
        .defaultSize(width: 1020, height: 680)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .toolbar) {
                Button("刷新") { store.refresh() }
                    .keyboardShortcut("r", modifiers: .command)
                Button("显示系统内置服务") { store.showSystemItems.toggle() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
            }
        }

        MenuBarExtra {
            MenuBarView()
                .environmentObject(store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - 菜单栏图标

struct MenuBarLabel: View {
    @ObservedObject var store: ServiceStore

    var body: some View {
        HStack(spacing: 3) {
            // 有异常时把图标换成警告三角，一眼能看到，不用点开面板
            Image(systemName: store.attentionCount > 0 ? "exclamationmark.triangle.fill" : "server.rack")
                .font(.system(size: 12, weight: .medium))
            Text("\(store.runningCount)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
            if store.attentionCount > 0 {
                Text("!\(store.attentionCount)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(Palette.danger)
            }
        }
    }
}

// MARK: - AppDelegate

final class AppDelegate: NSObject, NSApplicationDelegate {

    func applicationWillFinishLaunching(_ notification: Notification) {
        // app 位置变了（build/ → /Applications）时把自启配置里的路径同步过来
        LoginItem.syncPathIfNeeded()
        #if DEMO
        // 截图脚本用：SD_APPEARANCE=light 时切浅色外观。正式构建不含这段。
        // 必须在 willFinishLaunching 设置，didFinishLaunching 时 SwiftUI 的窗口已经建好了。
        if ProcessInfo.processInfo.environment["SD_APPEARANCE"] == "light" {
            NSApp.appearance = NSAppearance(named: .aqua)
        }
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 冷启动直接展示主窗口；关窗后由 MainView.onDisappear 退回菜单栏常驻
        // 开机自启拉起时不弹主窗口，只驻留菜单栏
        if AppRuntime.silentLaunch {
            NSApp.setActivationPolicy(.accessory)
            // SwiftUI 的 Window scene 自己会把窗口建出来并显示，
            // 只设 accessory 藏不住，得在窗口建好之后显式收起来
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                for w in NSApp.windows where w.canBecomeMain { w.orderOut(nil) }
            }
            return
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            #if DEMO
            // 只设 NSApp.appearance 对 SwiftUI 场景无效，必须落到每个窗口上
            if ProcessInfo.processInfo.environment["SD_APPEARANCE"] == "light" {
                for w in NSApp.windows { w.appearance = NSAppearance(named: .aqua) }
            }
            #endif
            for w in NSApp.windows where w.canBecomeMain {
                // 系统会记住上次窗口大小；首次或过小时给一个合适的初始尺寸
                if w.frame.width < 900 || w.frame.height < 560 {
                    w.setFrame(NSRect(x: 0, y: 0, width: 1180, height: 740), display: true)
                    w.center()
                }
                w.makeKeyAndOrderFront(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 事件是异步追加的，退出前等队列排空，避免最后一条变化丢掉
    func applicationWillTerminate(_ notification: Notification) {
        EventStore.shared.flush()
    }

    /// 关窗后点 Dock 图标 / 重新激活时，把主窗口找回来
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for w in sender.windows where w.canBecomeMain {
                w.makeKeyAndOrderFront(nil)
            }
            sender.activate(ignoringOtherApps: true)
        }
        return true
    }
}

// MARK: - 主视图

struct MainView: View {
    @EnvironmentObject var store: ServiceStore
    @State private var showInspector = true

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 190, ideal: 205, max: 280)
        } detail: {
            switch store.section {
            case .events: EventsPane()
            case .services, .tag: ServiceListPane()
            }
        }
        .inspector(isPresented: $showInspector) {
            DetailPane()
                .inspectorColumnWidth(min: 290, ideal: 350, max: 520)
        }
        .overlay(alignment: .bottom) {
            if let toast = store.toast {
                ToastView(result: toast)
                    .id(toast.target + toast.action.rawValue + toast.message)
                    .animation(.spring(response: 0.3, dampingFraction: 0.8), value: store.toast?.message)
            }
        }
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            store.refresh()
        }
        .onDisappear {
            // 关窗后保持 Dock 图标：菜单栏图标可能被系统折叠，Dock 是最后的入口
            NSApp.setActivationPolicy(.regular)
        }
    }
}
