import SwiftUI
import AppKit

// MARK: - 菜单栏面板

struct MenuBarView: View {
    @EnvironmentObject var store: ServiceStore
    @Environment(\.openWindow) private var openWindow

    private var running: [ServiceItem] {
        store.items
            .filter { $0.isRunning }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            list
            Divider()
            footer
        }
        .frame(width: 340, height: 480)
        .overlay(alignment: .bottom) {
            // 面板里也要能看到操作结果，否则开关失败时只剩勾选回弹，看不出原因
            if let toast = store.toast {
                ToastView(result: toast)
                    .id(toast.target + toast.action.rawValue + toast.message)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 46)
                    .animation(.spring(response: 0.3, dampingFraction: 0.8), value: store.toast?.message)
            }
        }
    }

    // MARK: header

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "server.rack")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("本机服务")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                HStack(spacing: 5) {
                    StateDot(state: .running, size: 7)
                    Text("\(running.count) 运行中")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Button {
                    store.refresh()
                } label: {
                    if store.isRefreshing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11))
                    }
                }
                .buttonStyle(.borderless)
                .disabled(store.isRefreshing)
                .help("刷新")
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                TextField("搜索服务或端口", text: $store.search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                if !store.search.isEmpty {
                    Button {
                        store.search = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.6)))
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    // MARK: list

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                let shown = store.visibleItems
                if shown.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 18, weight: .light))
                            .foregroundStyle(.quaternary)
                        Text("没有匹配的服务")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                }
                ForEach(shown) { item in
                    MenuRow(item: item)
                }
            }
        }
    }

    // MARK: footer

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                openMain()
            } label: {
                Label("主窗口", systemImage: "macwindow")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)

            Spacer()

            Toggle("开机自启", isOn: Binding(
                get: { store.launchAtLogin },
                set: { store.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.checkbox)
            .font(.system(size: 10))
            .fixedSize()
            .help("登录时自动启动，只驻留菜单栏")

            Toggle(isOn: $store.onlyRunning) {
                Image(systemName: store.onlyRunning ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 12))
            }
            .toggleStyle(.button)
            .buttonStyle(.borderless)
            .help("仅显示运行中")

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .help("退出 ServiceDeck")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func openMain() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

// MARK: - 菜单栏行

struct MenuRow: View {
    @EnvironmentObject var store: ServiceStore
    @Environment(\.openWindow) private var openWindow
    let item: ServiceItem
    @State private var hover = false

    private var busy: Bool { store.busyIDs.contains(item.id) }

    var body: some View {
        HStack(spacing: 8) {
            StateDot(state: item.state, size: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !item.ports.isEmpty || item.state != .running {
                    HStack(spacing: 4) {
                        if !item.ports.isEmpty {
                            Text(item.ports.map { ":\($0)" }.joined(separator: " "))
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        if item.state != .running {
                            Text(item.state.title)
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            Spacer(minLength: 4)

            if busy {
                ProgressView().controlSize(.mini)
            } else if hover {
                Button {
                    store.perform(item.isRunning ? .stop : .start, on: item)
                } label: {
                    Image(systemName: item.isRunning ? "stop.fill" : "play.fill")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(item.isRunning ? Palette.danger : Palette.running)
                .help(item.isRunning ? "停止" : "启动")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(hover ? Color.primary.opacity(0.05) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .contextMenu {
            Button("启动") { store.perform(.start, on: item) }.disabled(item.isRunning)
            Button("停止") { store.perform(.stop, on: item) }.disabled(!item.isRunning)
            Button("重启") { store.perform(.restart, on: item) }
            Divider()
            Button("在详情中查看") {
                store.select(item)
                openWindow(id: "main")
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
        }
    }
}
