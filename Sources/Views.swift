import SwiftUI
import AppKit

// MARK: - 流式布局（标签芯片换行用）

/// 标签芯片宽度不定，用 Layout 自己折行，比 HStack 硬挤更稳
struct FlowLayout: Layout {
    var spacing: CGFloat = 5
    var lineSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize,
                      subviews: Subviews,
                      cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxWidth == .infinity ? max(x - spacing, 0) : maxWidth,
                      height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect,
                       proposal: ProposedViewSize,
                       subviews: Subviews,
                       cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

// MARK: - 状态点

struct StateDot: View {
    let state: ServiceState
    var size: CGFloat = 9

    var body: some View {
        Circle()
            .fill(state.tint)
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
            .shadow(color: state == .running ? Palette.running.opacity(0.6) : .clear, radius: 3.5)
    }
}

// MARK: - 侧栏

struct Sidebar: View {
    @EnvironmentObject var store: ServiceStore

    /// 重命名 / 删除标签共用一个 alert，避免同层挂两个 alert 互相顶掉
    private enum TagDialog: Identifiable {
        case rename(String)
        case delete(String)

        var id: String {
            switch self {
            case .rename(let n): return "rename:" + n
            case .delete(let n): return "delete:" + n
            }
        }
    }

    @State private var dialog: TagDialog?
    @State private var renameDraft = ""
    @State private var newTagDraft = ""
    @State private var creatingTag = false

    var body: some View {
        List(selection: Binding(
            get: { store.section },
            set: { store.open($0) }
        )) {
            Section("视图") {
                ForEach(ServiceStore.KindFilter.allCases) { f in
                    let count = store.count(for: f)
                    HStack(spacing: 8) {
                        Image(systemName: f.symbol)
                            .font(.system(size: 11))
                            .frame(width: 16)
                            .foregroundStyle(iconColor(for: f))
                        Text(f.title)
                        Spacer()
                        if count > 0 {
                            Text("\(count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(f == .attention ? Palette.danger : Color.secondary.opacity(0.6))
                        }
                    }
                    .tag(ServiceStore.SideSection.services(f))
                }
            }
            Section("历史") {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11))
                        .frame(width: 16)
                        .foregroundStyle(Color.secondary.opacity(0.65))
                    Text("事件")
                    Spacer()
                    let total = store.events.totalEvents()
                    if total > 0 {
                        Text("\(total)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.secondary.opacity(0.6))
                    }
                }
                .tag(ServiceStore.SideSection.events)
            }
            tagSection
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 5) {
                Divider()
                HStack(spacing: 6) {
                    StateDot(state: .running, size: 7)
                    Text("\(store.runningCount) 个运行中")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if store.attentionCount > 0 {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(Palette.danger)
                        Text("\(store.attentionCount) 项需要关注")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if store.abnormal24hTotal > 0 {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 8))
                            .foregroundStyle(Palette.warning)
                        Text("24 小时内 \(store.abnormal24hTotal) 次异常")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let d = store.lastRefresh {
                    Text("刷新于 " + d.formatted(date: .omitted, time: .standard))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
        }
        .alert(dialogTitle, isPresented: Binding(
            get: { dialog != nil },
            set: { if !$0 { dialog = nil } }
        ), presenting: dialog) { d in
            switch d {
            case .rename:
                TextField("标签名", text: $renameDraft)
                Button("重命名") {
                    if case .rename(let old) = d { store.renameTag(old, to: renameDraft) }
                    dialog = nil
                }
                Button("取消", role: .cancel) { dialog = nil }
            case .delete:
                Button("删除", role: .destructive) {
                    if case .delete(let name) = d { store.deleteTag(name) }
                    dialog = nil
                }
                Button("取消", role: .cancel) { dialog = nil }
            }
        } message: { d in
            switch d {
            case .rename: Text("所有带这个标签的服务会一起改名，不会产生两个标签。")
            case .delete: Text("会从这个标签下的每个服务上摘掉，标签本身不再保留。")
            }
        }
        .alert("新建标签", isPresented: $creatingTag) {
            TextField("比如：后端 / 数据库 / 项目 A", text: $newTagDraft)
            Button("创建") {
                if let tag = TagName.normalize(newTagDraft) {
                    store.createTag(tag)
                    newTagDraft = ""
                }
            }
            Button("取消", role: .cancel) { newTagDraft = "" }
        } message: {
            Text("创建后先切到这个空标签，再在列表里多选服务、点底部的「打标签」加进来。")
        }
    }

    private var dialogTitle: String {
        switch dialog {
        case .rename(let n): return "重命名标签「\(n)」"
        case .delete(let n): return "删除标签「\(n)」？"
        case nil: return ""
        }
    }

    /// 标签分组：跨来源的分组维度，服务卸载后留下的孤儿标签也在这里
    @ViewBuilder
    private var tagSection: some View {
        Section("标签") {
            if store.tagStats.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("还没有标签")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("多选服务后点底部「打标签」，或在详情面板的标注里加")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
                .selectionDisabled()
            } else {
                ForEach(store.tagStats) { stat in
                    HStack(spacing: 8) {
                        Image(systemName: "tag.fill")
                            .font(.system(size: 10))
                            .frame(width: 16)
                            .foregroundStyle(Color.secondary.opacity(0.55))
                        Text(stat.name)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if stat.orphanCount > 0 && stat.count == 0 {
                            Image(systemName: "questionmark.circle")
                                .font(.system(size: 9))
                                .foregroundStyle(Palette.warning)
                                .help("没有服务在用这个标签（服务可能已卸载），可以从右键菜单删掉")
                        }
                        Spacer()
                        if stat.count > 0 {
                            Text("\(stat.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Color.secondary.opacity(0.6))
                        }
                    }
                    .tag(ServiceStore.SideSection.tag(stat.name))
                    .contextMenu {
                        Button("重命名…") {
                            renameDraft = stat.name
                            dialog = .rename(stat.name)
                        }
                        Button("删除标签", role: .destructive) {
                            dialog = .delete(stat.name)
                        }
                    }
                }
            }
            Button {
                newTagDraft = ""
                creatingTag = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 16)
                        .foregroundStyle(Color.secondary.opacity(0.65))
                    Text("新建标签")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            .selectionDisabled()
        }
    }

    private func iconColor(for f: ServiceStore.KindFilter) -> Color {
        switch f {
        case .all: return Color.secondary.opacity(0.8)
        case .running: return Palette.running
        case .attention: return Palette.danger
        default: return Color.secondary.opacity(0.65)
        }
    }
}

// MARK: - 主列表

struct ServiceListPane: View {
    @EnvironmentObject var store: ServiceStore

    @State private var creatingTag = false
    @State private var newTagDraft = ""

    /// 跨来源的视图（全部 / 运行中 / 需要关注）平铺，来源视图按 kind 分组
    private var groups: [(kind: ServiceKind, items: [ServiceItem])] {
        // 标签视图是跨来源的：同一个标签下的服务按来源分组，才看得出
        // 「后端」这个标签里有 LaunchAgent 也有 Homebrew。
        if store.activeTag != nil {
            return ServiceKind.allCases.compactMap { k in
                let list = store.visibleItems.filter { $0.kind == k }
                return list.isEmpty ? nil : (k, list)
            }
        }
        switch store.filter {
        case .launchAgent, .launchDaemon, .brew, .process:
            let kind: ServiceKind = store.filter == .launchAgent ? .launchAgent
                : store.filter == .launchDaemon ? .launchDaemon
                : store.filter == .brew ? .brew : .process
            let list = store.visibleItems
            return list.isEmpty ? [] : [(kind, list)]
        default:
            return ServiceKind.allCases.compactMap { k in
                let list = store.visibleItems.filter { $0.kind == k }
                return list.isEmpty ? nil : (k, list)
            }
        }
    }


    @ViewBuilder
    private func rowMenu(_ item: ServiceItem) -> some View {
        if item.isRunning {
            Button("停止") { store.perform(.stop, on: item) }
            Button("重启") { store.perform(.restart, on: item) }
        } else {
            Button("启动") { store.perform(.start, on: item) }
        }
        Divider()
        if item.state == .disabled {
            Button("启用") { store.perform(.enable, on: item) }
        } else if item.kind != .process {
            Button("禁用") { store.perform(.disable, on: item) }
        }
        if item.kind == .process {
            Button("结束进程") { store.perform(.kill, on: item) }
        }
        Divider()
        Button("复制 launchctl 命令") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(store.shellCommand(for: item), forType: .string)
        }
        if let path = item.logPath {
            Button("在访达中显示日志") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
        }
    }

    var body: some View {
        // 用 ScrollView + LazyVStack 自绘列表，而不是 List(selection:)。
        // 原因：行里放了启停按钮之后，macOS 的 NSTableView 不再把点击转成行选择
        //（表现为点行没反应、只有方向键能换选中），而 selection 是详情面板的唯一入口。
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                if store.visibleItems.isEmpty {
                    EmptyStateView()
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    ForEach(groups, id: \.kind) { group in
                        Section {
                            ForEach(group.items) { item in
                                ServiceRow(item: item)
                                    .padding(.horizontal, 8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(store.selectedID == item.id ? Color.accentColor.opacity(0.15) : Color.clear)
                                            .padding(.horizontal, 4)
                                    )
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        if store.selecting { store.toggleChecked(item.id) }
                                        else { store.selectedID = item.id }
                                    }
                                    .contextMenu { rowMenu(item) }
                            }
                            Divider().opacity(0.35).padding(.top, 2)
                        } header: {
                            HStack(spacing: 6) {
                                Image(systemName: group.kind.symbol)
                                    .font(.system(size: 9))
                                    .foregroundStyle(.tertiary)
                                Text(group.kind.title)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text("\(group.items.count)")
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                            .background(.bar)
                        }
                    }
                }
            }
            .padding(.bottom, 8)
        }
        .searchable(text: $store.search, placement: .toolbar, prompt: "搜索名称、别名、备注、标签、命令或端口")
        .navigationTitle(store.activeTag ?? store.filter.title)
        .navigationSubtitle("\(store.visibleItems.count) 项 · \(store.runningCount) 运行中")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Toggle(isOn: $store.onlyRunning) {
                    Image(systemName: store.onlyRunning ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .toggleStyle(.button)
                .help("仅显示运行中")

                Toggle(isOn: $store.selecting) {
                    Image(systemName: store.selecting ? "checklist.checked" : "checklist")
                }
                .toggleStyle(.button)
                .help("多选批量操作")

                Menu {
                    Picker("排序", selection: $store.sort) {
                        ForEach(ServiceSort.allCases, id: \.self) { s in
                            Text(s.title).tag(s)
                        }
                    }
                    Divider()
                    Toggle("显示系统内置服务", isOn: $store.showSystemItems)
                    Toggle("自动刷新（5 秒）", isOn: $store.autoRefresh)
                    Toggle("开机自启", isOn: Binding(
                        get: { store.launchAtLogin },
                        set: { store.setLaunchAtLogin($0) }
                    ))
                    Toggle("服务退出时提醒", isOn: $store.notifyOnExit)
                        .onAppear { store.refreshNotifyStatus() }
                    if store.notifyOnExit && !store.notifyStatus.isEmpty {
                        Text("通知授权：\(store.notifyStatus)")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                        if store.notifyStatus.contains("拒绝") {
                            Button("打开系统设置") { Notifier.openSettings() }
                        }
                    }
                    Divider()
                    Button("复制当前列表为 Markdown") {
                        let md = store.markdownExport()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(md, forType: .string)
                        store.showToast(ActionResult(ok: true, message: "已复制 \(store.visibleItems.count) 行 Markdown", action: .start, target: "导出"))
                    }
                    Button("打开标注文件") {
                        NSWorkspace.shared.activateFileViewerSelecting([AnnotationStore.shared.fileURL])
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("排序与显示选项")

                Button {
                    store.refresh()
                } label: {
                    if store.isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(store.isRefreshing)
                .help("立即刷新")
            }
        }
        .overlay(alignment: .bottom) {
            if store.selecting {
                batchBar
            }
        }
        .alert("新建标签", isPresented: $creatingTag) {
            TextField("比如：后端 / 数据库 / 项目 A", text: $newTagDraft)
            Button("创建") {
                if let tag = TagName.normalize(newTagDraft) {
                    if store.checkedIDs.isEmpty {
                        store.createTag(tag)
                    } else {
                        store.tagSelection(tag)
                    }
                }
                newTagDraft = ""
            }
            Button("取消", role: .cancel) { newTagDraft = "" }
        } message: {
            Text(store.checkedIDs.isEmpty
                 ? "创建后先切到这个空标签，再在列表里多选服务、点底部的「打标签」加进来。"
                 : "会直接贴到当前选中的 \(store.checkedIDs.count) 个服务上。")
        }
    }

    /// 多选模式下的浮动操作条
    private var batchBar: some View {
        HStack(spacing: 8) {
            Text("已选 \(store.checkedIDs.count) 项")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Button(store.checkedIDs.count == store.visibleItems.count ? "清空" : "全选") {
                store.selectAllVisible()
            }
            .buttonStyle(SoftCapsuleStyle(tint: Palette.accent))
            Divider().frame(height: 15)
            Button("启动") { store.performBatch(.start) }
                .buttonStyle(SoftCapsuleStyle(tint: Palette.running))
                .disabled(store.checkedIDs.isEmpty)
            Button("停止") { store.performBatch(.stop) }
                .buttonStyle(SoftCapsuleStyle(tint: Palette.danger))
                .disabled(store.checkedIDs.isEmpty)
            Button("重启") { store.performBatch(.restart) }
                .buttonStyle(SoftCapsuleStyle(tint: Palette.accent))
                .disabled(store.checkedIDs.isEmpty)
            Divider().frame(height: 15)
            tagMenu
            Divider().frame(height: 15)
            Button("完成") { store.selecting = false }
                .buttonStyle(SoftCapsuleStyle(tint: Color.secondary))
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.16), radius: 10, y: 3)
        .padding(.bottom, 14)
    }

    /// 批量打标签：选中的服务一次贴同一个标签，或从当前标签里摘掉
    private var tagMenu: some View {
        Menu {
            if !store.tagStats.isEmpty {
                ForEach(store.tagStats) { stat in
                    Button(stat.name) { store.tagSelection(stat.name) }
                }
                Divider()
            }
            if let tag = store.activeTag {
                Button("从「\(tag)」移除") { store.untagSelection(tag) }
                    .disabled(store.checkedIDs.isEmpty)
                Divider()
            }
            Button("新建标签…") {
                newTagDraft = ""
                creatingTag = true
            }
        } label: {
            Label("打标签", systemImage: "tag")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(store.checkedIDs.isEmpty)
        .help("给选中的服务打标签")
    }
}

// MARK: - 行

struct ServiceRow: View {
    @EnvironmentObject var store: ServiceStore
    let item: ServiceItem
    @State private var hover = false

    private var busy: Bool { store.busyIDs.contains(item.id) }

    var body: some View {
        HStack(spacing: 9) {
            if store.selecting {
                Image(systemName: store.checkedIDs.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(store.checkedIDs.contains(item.id) ? Palette.accent : Color.secondary.opacity(0.4))
            }

            // 左侧状态条：比小圆点更容易一眼扫到
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(item.state.tint.opacity(item.isRunning ? 0.9 : 0.35))
                .frame(width: 2.5, height: 26)

            StateDot(state: item.state)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if item.kind == .brew {
                        Text("brew")
                            .font(.system(size: 8, weight: .bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Palette.warning.opacity(0.18)))
                            .foregroundStyle(Palette.warning)
                    }
                    if item.hasPortConflict {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(Palette.danger)
                            .help("端口冲突：" + item.conflictLabels.joined(separator: ", "))
                    }
                }
                HStack(spacing: 5) {
                    Text(item.kind.title)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    if let sub = item.subLabel {
                        Text(sub)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.quaternary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else if !item.subtitle.isEmpty {
                        Text("·").font(.system(size: 9)).foregroundStyle(.quaternary)
                        Text(item.subtitle)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 6)

            // 状态文字和 hover 按钮占同一块位置，宽度固定：
            // 两者并排时会被 Spacer 挤压，窄窗口下按钮被压成几个像素的色块。
            ZStack(alignment: .trailing) {
                Text(item.state.title)
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(item.state == .running ? Palette.running
                                     : item.state == .error ? Palette.danger
                                     : Color.secondary.opacity(0.5))
                    .opacity(hover || busy ? 0 : 1)

                if hover || busy {
                    HStack(spacing: 4) {
                        Button {
                            store.perform(item.isRunning ? .stop : .start, on: item)
                        } label: {
                            Image(systemName: busy ? "hourglass" : (item.isRunning ? "stop.fill" : "play.fill"))
                        }
                        .buttonStyle(RowIconStyle(tint: item.isRunning ? Palette.danger : Palette.running))
                        .disabled(busy || !item.controllable)
                        .help(item.isRunning ? "停止" : "启动")

                        Menu {
                            rowMenu
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 22, height: 20)
                                .foregroundStyle(Color.secondary)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(width: 22)
                        .help("更多操作")
                    }
                    .fixedSize()
                    .transition(.opacity)
                }
            }
            .frame(width: 62, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        // 注意：行点击由外层的 onTapGesture 统一处理。
        // 这里不能再挂一个「选中/toggle」的手势 —— 两个手势都会触发，
        // 多选模式下等于 toggle 两次，表现为「点了没反应」。
        
    }

    @ViewBuilder
    private var rowMenu: some View {
        Button("启动") { store.perform(.start, on: item) }
            .disabled(item.isRunning || !item.controllable)
        Button("停止") { store.perform(.stop, on: item) }
            .disabled(!item.isRunning || !item.controllable)
        Button("重启") { store.perform(.restart, on: item) }
            .disabled(!item.controllable)

        Divider()

        Button("启用（开机自启）") { store.perform(.enable, on: item) }
            .disabled(item.kind == .process)
        Button("禁用") { store.perform(.disable, on: item) }
            .disabled(item.kind == .process)

        Divider()

        Button("查看日志") {
            store.select(item)
            store.reloadLog()
        }
        Button("在访达中显示日志") {
            if let p = item.logPath, FileUtil.exists(p) { Controller.revealLog(p) }
        }
        .disabled(item.logPath == nil)
        if let p = item.plistPath {
            Button("打开 plist") { Controller.openPlist(p) }
        }

        Divider()

        // 右键直接给这一条打标签：不开多选、不进详情，改单条最快的一条路
        Menu("标签") {
            if store.tagStats.isEmpty {
                Text("还没有标签，先在侧栏新建一个")
            } else {
                ForEach(store.tagStats) { stat in
                    Button(item.hasTag(stat.name) ? "✓ \(stat.name)" : "　\(stat.name)") {
                        if item.hasTag(stat.name) {
                            store.removeTag(stat.name, from: item)
                        } else {
                            store.addTag(stat.name, to: item)
                        }
                    }
                }
            }
        }

        Divider()

        Button("复制标识") {
            copy(item.key, message: "已复制标识 \(item.key)")
        }
        Button("复制等效命令") {
            copy(store.shellCommand(for: item), message: "已复制命令")
        }
    }

    private func copy(_ text: String, message: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        store.showToast(ActionResult(ok: true, message: message, action: .start, target: item.title))
    }
}

// MARK: - 空态

struct EmptyStateView: View {
    @EnvironmentObject var store: ServiceStore

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(iconTint)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            if store.activeTag != nil && store.search.isEmpty {
                Text("多选服务后点底部的「打标签」，或在右侧详情里给它加这个标签")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            if !store.search.isEmpty {
                Text("没有匹配「\(store.search)」的服务")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            if store.onlyRunning {
                Text("已开启「仅显示运行中」")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            if store.showSystemItems == false {
                Text("系统内置服务默认隐藏，可在右上角菜单打开")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private var icon: String {
        if store.filter == .attention && store.activeTag == nil { return "checkmark.seal" }
        if store.activeTag != nil && store.search.isEmpty { return "tag" }
        return "magnifyingglass"
    }

    private var iconTint: Color {
        if store.filter == .attention && store.activeTag == nil { return Palette.running }
        return Color.secondary.opacity(0.4)
    }

    private var title: String {
        if store.filter == .attention && store.search.isEmpty && store.activeTag == nil {
            return "没有异常服务"
        }
        if !store.search.isEmpty { return "没有结果" }
        if let tag = store.activeTag { return "「\(tag)」下还没有服务" }
        return "这个视图是空的"
    }
}

// MARK: - 详情

struct DetailPane: View {
    @EnvironmentObject var store: ServiceStore
    @State private var aliasDraft = ""
    @State private var noteDraft = ""
    @State private var editing = false
    @State private var tagDraft = ""

    var body: some View {
        Group {
            if let item = store.selectedItem {
                content(item)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(.quaternary)
                    Text("选中一个服务查看详情")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(.background)
    }

    @ViewBuilder
    private func content(_ item: ServiceItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                header(item)
                controls(item)

                if item.hasPortConflict {
                    conflictBanner(item)
                }

                if !item.ports.isEmpty || !item.udpPorts.isEmpty || !item.configPorts.isEmpty {
                    ports(item)
                }

                identity(item)
                eventsCard(item)
                if item.pid != nil { processes(item) }
                definition(item)
                annotationEditor(item)
                logSection(item)
            }
            .padding(14)
        }
        .task(id: item.key) {
            aliasDraft = item.alias
            noteDraft = item.note
            tagDraft = ""
            editing = false
        }
    }

    // MARK: 头部

    private func header(_ item: ServiceItem) -> some View {
        HStack(alignment: .top, spacing: 9) {
            StateDot(state: item.state, size: 10)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 15, weight: .semibold))
                    .textSelection(.enabled)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(item.state.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(item.isRunning ? Palette.running : item.state.tint)
                    Text("·").foregroundStyle(.quaternary)
                    Text(item.kind.title)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                if let sub = item.subLabel {
                    Text(sub)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func controls(_ item: ServiceItem) -> some View {
        HStack(spacing: 7) {
            Button(item.isRunning ? "停止" : "启动") {
                store.perform(item.isRunning ? .stop : .start, on: item)
            }
            .buttonStyle(SoftCapsuleStyle(tint: item.isRunning ? Palette.danger : Palette.running))
            .disabled(!item.controllable || store.busyIDs.contains(item.id))

            Button("重启") { store.perform(.restart, on: item) }
                .buttonStyle(SoftCapsuleStyle(tint: Palette.accent))
                .disabled(!item.controllable || store.busyIDs.contains(item.id))

            if item.kind != .process {
                Button(item.state == .disabled ? "设开机自启" : "取消自启") {
                    store.perform(item.state == .disabled ? .enable : .disable, on: item)
                }
                .buttonStyle(SoftCapsuleStyle(tint: Palette.warning))
                .disabled(!item.controllable || store.busyIDs.contains(item.id))
            }

            if store.busyIDs.contains(item.id) {
                ProgressView().controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }

    private func conflictBanner(_ item: ServiceItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Palette.danger)
            VStack(alignment: .leading, spacing: 2) {
                Text("端口冲突")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.danger)
                Text(conflictDetail(item))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(9)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.danger.opacity(0.10))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Palette.danger.opacity(0.30), lineWidth: 0.8)
        }
    }

    private func conflictDetail(_ item: ServiceItem) -> String {
        var parts: [String] = []
        var reported = Set<Int>()
        for port in item.conflictPorts {
            parts.append(conflictLine(item, port: port, udp: false))
            reported.insert(port)
        }
        for port in item.conflictUDPPorts {
            // 配置里声明的同号端口在 TCP 侧已经报过，同一句话不说两遍；
            // 只有本服务确实绑了 UDP 时才单独再提一次。
            if reported.contains(port) && !item.udpPorts.contains(port) { continue }
            parts.append(conflictLine(item, port: port, udp: true))
        }
        return parts.joined(separator: "；")
    }

    private func conflictLine(_ item: ServiceItem, port: Int, udp: Bool) -> String {
        let peers = store.items.filter { other in
            guard other.key != item.key else { return false }
            return udp ? (other.udpPorts + other.configPorts).contains(port)
                       : (other.ports + other.configPorts).contains(port)
        }
        let names = peers.map { $0.title }.joined(separator: "、")
        let own = udp ? item.udpPorts : item.ports
        let mineBound = own.contains(port) || item.configPorts.contains(port)
        let theirBound = peers.contains { (udp ? $0.udpPorts : $0.ports).contains(port) }
        let label = udp ? "\(port)/udp" : ":\(port)"

        if mineBound && theirBound {
            return "\(label) 同时被多个进程绑定（\(names)）"
        }
        if theirBound {
            return "\(label) 已被 \(names) 占用，本服务启动会失败"
        }
        return "\(label) 与 \(names) 的配置重复"
    }

    // MARK: 卡片

    private func ports(_ item: ServiceItem) -> some View {
        CardBox("端口") {
            VStack(alignment: .leading, spacing: 5) {
                if !item.ports.isEmpty {
                    HStack(spacing: 5) {
                        Text("TCP")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Palette.accent.opacity(0.85))
                        ForEach(item.ports, id: \.self) { p in
                            PortChip(port: p, conflict: item.conflictPorts.contains(p))
                        }
                        Spacer(minLength: 0)
                    }
                }
                if !item.udpPorts.isEmpty {
                    HStack(spacing: 5) {
                        Text("UDP")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Palette.udp.opacity(0.85))
                        ForEach(item.udpPorts, id: \.self) { p in
                            PortChip(port: p, conflict: item.conflictUDPPorts.contains(p), udp: true)
                        }
                        Spacer(minLength: 0)
                    }
                }
                if !item.configPorts.isEmpty {
                    HStack(spacing: 5) {
                        Text("配置")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                        ForEach(item.configPorts, id: \.self) { p in
                            PortChip(port: p,
                                     conflict: item.conflictPorts.contains(p) || item.conflictUDPPorts.contains(p),
                                     dimmed: !item.ports.contains(p) && !item.udpPorts.contains(p))
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private func identity(_ item: ServiceItem) -> some View {
        CardBox("标识") {
            VStack(alignment: .leading, spacing: 3) {
                keyValue("Label", item.key)
                if let pid = item.pid { keyValue("PID", "\(pid)") }
                if let c = item.lastExit, c != 0 {
                    HStack(alignment: .top, spacing: 6) {
                        Text("上次退出码")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .frame(width: 62, alignment: .leading)
                        Text("\(c)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Palette.danger)
                    }
                }
            }
        }
    }

    // MARK: 事件历史

    private static let relativeTime: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    /// 最近 N 条状态变化。系统通知授权被拒的人，答案在这里。
    private func eventsCard(_ item: ServiceItem) -> some View {
        // 事件是异步写入的，读一下版本号让 SwiftUI 建立依赖
        _ = store.eventTick
        let list = store.recentEvents(for: item)
        let total = store.events.totalCount(for: item.id)
        let abnormal = store.abnormalCount24h(item)
        return CardBox("最近事件", accessory: total > 0 ? AnyView(
            Text(abnormal > 0 ? "24h 异常 \(abnormal) · 共 \(total) 条" : "共 \(total) 条")
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(abnormal > 0 ? Palette.warning : Color.secondary.opacity(0.7))
        ) : nil) {
            if list.isEmpty {
                Text("还没有状态变化记录。启停、异常退出、KeepAlive 重新拉起都会记在这里。")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(list) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Circle()
                                .fill(e.kind.tint)
                                .frame(width: 5, height: 5)
                            Text(Self.relativeTime.localizedString(for: e.date, relativeTo: Date()))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 66, alignment: .leading)
                            Text(e.kind.title)
                                .font(.system(size: 10, weight: e.isAbnormal ? .semibold : .regular))
                                .foregroundStyle(e.kind.tint)
                            if !e.detail.isEmpty {
                                Text(e.detail)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .help(e.date.formatted(date: .abbreviated, time: .standard)
                              + (e.causedByApp ? " · 由本应用操作" : ""))
                    }
                }
            }
        }
    }

    /// 进程树：launchd 服务经常只是一个壳，真正干活的是它拉起的 node/python 子进程
    private func processes(_ item: ServiceItem) -> some View {
        CardBox("进程", accessory: item.childProcesses.isEmpty ? nil
                : AnyView(Text("\(item.childProcesses.count) 个子进程")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary))) {
            VStack(alignment: .leading, spacing: 4) {
                if let pid = item.pid {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 4))
                            .foregroundStyle(item.isRunning ? Palette.running : Color.secondary.opacity(0.5))
                            .padding(.top, 5)
                        Text("\(pid)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 46, alignment: .leading)
                        Text(item.commandLine ?? item.detailProgram)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.85))
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
                ForEach(item.childProcesses) { child in
                    HStack(alignment: .top, spacing: 6) {
                        Text(String(repeating: "    ", count: max(0, child.depth - 1)) + "└")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.quaternary)
                        Text("\(child.pid)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .frame(width: 46, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(child.name)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if child.command != child.name {
                                Text(child.command)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 2)
                }
                if item.childProcesses.isEmpty && item.isRunning {
                    Text("没有子进程")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 14)
                }
            }
        }
    }

    private func definition(_ item: ServiceItem) -> some View {
        CardBox("定义") {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.detailProgram)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 9) {
                    flag("KeepAlive", item.keepAlive)
                    flag("RunAtLoad", item.runAtLoad)
                }
                if let wd = item.workingDirectory { keyValue("工作目录", wd) }
                if let p = item.plistPath {
                    Button {
                        Controller.openPlist(p)
                    } label: {
                        Text(p)
                            .font(.system(size: 10, design: .monospaced))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.link)
                    .help("打开 plist")
                }
            }
        }
    }

    private func annotationEditor(_ item: ServiceItem) -> some View {
        CardBox("标注",
                accessory: AnyView(
                    Button(editing ? "完成" : "编辑") {
                        if editing { commit(item) } else { editing = true }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 10))
                )) {
            if editing {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("别名，比如「工作助手守护进程」", text: $aliasDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                        .onSubmit { commit(item) }
                    TextField("备注：它为什么在跑、依赖什么", text: $noteDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                        .onSubmit { commit(item) }
                    HStack(spacing: 7) {
                        Button("保存") { commit(item) }
                            .buttonStyle(SoftCapsuleStyle(tint: Palette.accent, solid: true))
                        Button("清空") {
                            aliasDraft = ""; noteDraft = ""; tagDraft = ""
                            store.saveAnnotation(Annotation(), for: item)
                            editing = false
                        }
                        .buttonStyle(SoftCapsuleStyle(tint: Color.secondary))
                        Spacer(minLength: 0)
                    }
                }
            } else if item.alias.isEmpty && !item.hasNote && item.tags.isEmpty {
                Text("给这个服务起个别名，下次就不用猜 label 是什么意思了")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    if !item.alias.isEmpty { keyValue("别名", item.alias) }
                    if item.hasNote {
                        Text(item.note)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            tagRow(item)
        }
    }

    /// 标签区：常驻在标注卡片里，不跟着「编辑」态来回切，
    /// 加一个标签不该先进入编辑、再保存、再退出。
    private func tagRow(_ item: ServiceItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Divider().opacity(0.5)
            if !item.tags.isEmpty {
                FlowLayout(spacing: 5, lineSpacing: 5) {
                    ForEach(item.tags, id: \.self) { tag in
                        HStack(spacing: 4) {
                            Text(tag)
                                .font(.system(size: 10, weight: .medium))
                            Button {
                                store.removeTag(tag, from: item)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 7, weight: .bold))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("从这个服务上摘掉「\(tag)」")
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Palette.accent.opacity(0.14), in: Capsule())
                        .overlay(Capsule().strokeBorder(Palette.accent.opacity(0.35), lineWidth: 0.7))
                        .contentShape(Capsule())
                        .onTapGesture { store.open(.tag(tag)) }
                        .help("查看「\(tag)」下的所有服务")
                    }
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "tag")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                TextField(item.tags.isEmpty ? "加标签，回车确认" : "再加一个标签", text: $tagDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10))
                    .onSubmit {
                        store.addTag(tagDraft, to: item)
                        tagDraft = ""
                    }
                if !store.tagStats.isEmpty {
                    Menu {
                        ForEach(store.tagStats.filter { !item.hasTag($0.name) }) { stat in
                            Button(stat.name) { store.addTag(stat.name, to: item) }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("从已有标签里选")
                }
            }
        }
    }

    private func commit(_ item: ServiceItem) {
        let a = Annotation(alias: aliasDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                           note: noteDraft,
                           tags: item.tags)
        store.saveAnnotation(a, for: item)
        editing = false
    }

    private func logSection(_ item: ServiceItem) -> some View {
        CardBox("日志",
                accessory: AnyView(
                    HStack(spacing: 8) {
                        Toggle(isOn: $store.logFollow) {
                            Text("跟随")
                                .font(.system(size: 10))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .help("每 2 秒重新读取")
                        Button {
                            store.reloadLog()
                        } label: {
                            Image(systemName: "arrow.clockwise").font(.system(size: 10))
                        }
                        .buttonStyle(.borderless)
                        .help("刷新")
                        if let p = item.logPath {
                            Button {
                                Controller.revealLog(p)
                            } label: {
                                Image(systemName: "folder").font(.system(size: 10))
                            }
                            .buttonStyle(.borderless)
                            .help("在访达中显示")
                        }
                        if store.isLoadingLog { ProgressView().controlSize(.mini) }
                    }
                )) {
            if item.logPath == nil {
                Text("该服务未配置 StandardOutPath / StandardErrorPath")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            } else if store.logText.isEmpty {
                Text("（空）")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            } else {
                Text(store.logText)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.045))
                    }
                    .lineLimit(200)
            }
        }
    }

    // MARK: 小组件

    private func keyValue(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(k)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .frame(width: 62, alignment: .leading)
            Text(v)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func flag(_ name: String, _ on: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 9))
                .foregroundStyle(on ? Palette.running : Color.secondary.opacity(0.35))
            Text(name)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Toast

struct ToastView: View {
    let result: ActionResult

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(result.ok ? Palette.running : Palette.danger)
            VStack(alignment: .leading, spacing: 1) {
                Text(result.title ?? "\(result.action.title) · \(result.target)")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Text(result.message)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.regularMaterial)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .padding(14)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
