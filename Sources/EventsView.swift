import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 全局事件视图

/// 跨服务的事件时间线。详情页只能看一个服务最近 6 条，
/// 排查「A 挂了之后 B 也被重启」这类连锁故障时，需要把四个来源的事件摆在一起看。
struct EventsPane: View {
    @EnvironmentObject var store: ServiceStore

    /// 每次多加载这么多条。事件总量上限 4000，200 条一屏足够翻。
    private static let pageSize = 200
    /// 「加载更多」只加窗口，不重新查询后端——数据都在内存里，切片是免费的
    @State private var shown = EventsPane.pageSize

    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    private struct DayGroup: Identifiable {
        let day: Date
        var events: [ServiceEvent]
        var id: Date { day }
    }

    var body: some View {
        let page = store.events.page(store.eventFilter, offset: 0, limit: shown)
        let groups = grouped(page.events)

        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                if page.events.isEmpty {
                    emptyState(total: page.total)
                        .frame(maxWidth: .infinity, minHeight: 320)
                } else {
                    if store.eventFilter.hasConditions { filterBar }

                    ForEach(groups) { group in
                        Section {
                            ForEach(group.events) { event in
                                EventRow(event: event)
                                    .padding(.horizontal, 8)
                                    .contentShape(Rectangle())
                                    .onTapGesture { store.focusService(event.serviceID) }
                                    .contextMenu { rowMenu(event) }
                            }
                            Divider().opacity(0.3).padding(.top, 2)
                        } header: {
                            dayHeader(group.day)
                        }
                    }

                    footer(page)
                }
            }
            .padding(.bottom, 10)
        }
        .searchable(text: $store.eventFilter.search, placement: .toolbar, prompt: "搜索服务名")
        .navigationTitle("事件")
        .navigationSubtitle(subtitle(total: page.total))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Picker("来源", selection: $store.eventFilter.source) {
                        Text("全部来源").tag(ServiceKind?.none)
                        ForEach(ServiceKind.allCases, id: \.self) { k in
                            Text(k.title).tag(Optional(k))
                        }
                    }
                    Picker("类型", selection: $store.eventFilter.kind) {
                        Text("全部类型").tag(EventKind?.none)
                        ForEach(EventKind.allCases) { k in
                            Text(k.title).tag(Optional(k))
                        }
                    }
                    Divider()
                    Toggle("只看异常", isOn: $store.eventFilter.abnormalOnly)
                    if store.eventFilter.hasConditions {
                        Divider()
                        Button("清空筛选") { store.eventFilter = .all }
                    }
                } label: {
                    Image(systemName: store.eventFilter.hasConditions
                          ? "line.3.horizontal.decrease.circle.fill"
                          : "line.3.horizontal.decrease.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("按来源、类型筛选，只看异常")

                Menu {
                    Button("复制 Markdown") { copyMarkdown() }
                    Button("导出为文件…") { saveMarkdown() }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("导出当前筛选下的事件")
            }
        }
        .onChange(of: store.eventFilter) { _, _ in
            // 换筛选后从头看，不然「加载更多」的窗口会把新结果切掉一截
            shown = Self.pageSize
        }
    }

    // MARK: 分组

    private func grouped(_ events: [ServiceEvent]) -> [DayGroup] {
        let cal = Calendar.current
        var out: [DayGroup] = []
        for e in events {
            let day = cal.startOfDay(for: e.date)
            if out.last?.day == day {
                out[out.count - 1].events.append(e)
            } else {
                out.append(DayGroup(day: day, events: [e]))
            }
        }
        return out
    }

    private func dayTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "今天" }
        if cal.isDateInYesterday(day) { return "昨天" }
        return Self.day.string(from: day)
    }

    // MARK: 区块

    private func dayHeader(_ day: Date) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "calendar")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
            Text(dayTitle(day))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(.bar)
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .font(.system(size: 10))
                .foregroundStyle(Palette.accent)
            Text(store.eventFilter.activeSummary)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            Button("清空") { store.eventFilter = .all }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Palette.accent.opacity(0.07))
    }

    @ViewBuilder
    private func emptyState(total: Int) -> some View {
        if total == 0 && !store.eventFilter.hasConditions {
            VStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("还没有事件记录")
                    .font(.system(size: 13, weight: .medium))
                Text("ServiceDeck 每 5 秒扫一次服务，启动、停止、异常退出、重启都会记在这里。\n应用没开着的那段时间不会有事件。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("没有匹配的事件")
                    .font(.system(size: 13, weight: .medium))
                Text(store.eventFilter.activeSummary + "，共 \(total) 条。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Button("清空筛选") { store.eventFilter = .all }
                    .buttonStyle(SoftCapsuleStyle(tint: Palette.accent))
                    .padding(.top, 2)
            }
        }
    }

    private func footer(_ page: EventPage) -> some View {
        VStack(spacing: 6) {
            if page.hasMore {
                Button("加载更多（还有 \(page.total - page.events.count) 条）") {
                    shown += Self.pageSize
                }
                .buttonStyle(SoftCapsuleStyle(tint: Palette.accent))
            }
            Text("已显示 \(page.events.count) / 共 \(page.total) 条")
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 12)
    }

    private func subtitle(total: Int) -> String {
        guard store.eventFilter.hasConditions else { return "共 \(total) 条" }
        return "共 \(total) 条 · " + store.eventFilter.activeSummary
    }

    // MARK: 行操作

    @ViewBuilder
    private func rowMenu(_ event: ServiceEvent) -> some View {
        let known = store.items.contains { $0.id == event.serviceID }
        Button("在服务列表中查看") { store.focusService(event.serviceID) }
            .disabled(!known)
        Button("复制服务名") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(event.serviceName, forType: .string)
        }
        Divider()
        Button("复制这一行") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(EventExport.row(event), forType: .string)
        }
    }

    // MARK: 导出

    private func copyMarkdown() {
        let events = store.events.allEvents(matching: store.eventFilter)
        let md = EventExport.markdown(events, filter: store.eventFilter)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
        store.showToast(ActionResult(ok: true, message: "已复制 \(events.count) 条事件",
                                     action: .start, target: "事件导出", title: "事件导出"))
    }

    private func saveMarkdown() {
        let events = store.events.allEvents(matching: store.eventFilter)
        let md = EventExport.markdown(events, filter: store.eventFilter)

        let panel = NSSavePanel()
        panel.title = "导出事件"
        panel.message = "当前筛选下共 \(events.count) 条事件"
        panel.nameFieldStringValue = EventExport.suggestedFilename()
        if let type = UTType(filenameExtension: "md") {
            panel.allowedContentTypes = [type]
        }
        panel.canCreateDirectories = true

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try md.write(to: url, atomically: true, encoding: .utf8)
                store.showToast(ActionResult(ok: true, message: "已导出 \(events.count) 条事件到 \(url.lastPathComponent)",
                                             action: .start, target: "事件导出", title: "事件导出"))
            } catch {
                store.showToast(ActionResult(ok: false, message: "导出失败：\(error.localizedDescription)",
                                             action: .start, target: "事件导出", title: "事件导出"))
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }
}

// MARK: - 一行事件

struct EventRow: View {
    let event: ServiceEvent

    @State private var hover = false

    private var tint: Color { event.kind.tint }

    var body: some View {
        HStack(spacing: 8) {
            // 和 ServiceRow 一样的状态条，扫时间线时不用逐个读字
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(tint.opacity(event.isAbnormal ? 0.9 : 0.45))
                .frame(width: 2.5, height: 24)

            Text(EventsPane.clock.string(from: event.date))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)

            Text(event.serviceName)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
                .help(event.serviceID)

            // 类型和退出码各占一个固定宽度：说明列在每一行都从同一个 x 开始
            Text(event.kind.title)
                .font(.system(size: 10, weight: event.isAbnormal ? .semibold : .regular))
                .foregroundStyle(tint)
                .lineLimit(1)
                .fixedSize()
                .frame(width: 50, alignment: .leading)

            Group {
                if let code = event.exitCode, code != 0 {
                    Text("exit \(code)")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Palette.danger)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Palette.danger.opacity(0.12)))
                }
            }
            .frame(width: 54, alignment: .leading)

            if !event.note.isEmpty {
                Text(event.note)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .layoutPriority(-1)   // 窄窗口时先截说明，不要挤掉右侧的来源图标
            }

            Spacer(minLength: 6)

            if event.causedByApp {
                Text("本应用")
                    .font(.system(size: 8, weight: .semibold))
                    .fixedSize()
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.secondary.opacity(0.14)))
                    .foregroundStyle(.secondary)
                    .help("这次变化由 ServiceDeck 自己的启动 / 停止操作触发")
            }

            Image(systemName: event.source?.symbol ?? "questionmark.circle")
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary.opacity(0.55))
                .fixedSize()
                .help(event.source?.title ?? "未知来源")
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hover ? Color.primary.opacity(0.045) : Color.clear)
        )
        .onHover { hover = $0 }
        .help(event.date.formatted(date: .abbreviated, time: .standard)
              + (event.source.map { " · " + $0.title } ?? ""))
    }
}
