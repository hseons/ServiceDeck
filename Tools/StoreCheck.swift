import Foundation
import SwiftUI

// 无头验收：标签功能「跨 ServiceStore + 磁盘文件」那半边的回归测试。
//
// selfcheck 只覆盖纯数据层（Annotation / TagOps），碰不到 ServiceStore 的属性联动、
// 视图切换和落盘时序。而那些地方恰恰最容易出问题——开发过程中下面三条真 bug
// 全是这个脚本抓到的，界面点不出来：
//
//   1. 演示模式把虚构标签写进了用户真实的 annotations.json；
//   2. 删除标签后，只挂着该标签的条目在内存里残留着已经不存在的标签；
//   3. 摘掉某个标签下最后一个服务后，用户被留在侧栏里已经没有的空视图里。
//
// 用 -D DEMO 编译，直接吃 DemoData 的 13 条演示数据，不动真实扫描和用户标注
// （AnnotationStore 被指到临时目录）。运行：./build/storecheck

// 断言计数（全局，配合下面的 check 用）
var failures = 0
var checks = 0

func check(_ name: String, _ cond: Bool, _ detail: String = "") {
    checks += 1
    if cond {
        print("  ok   \(name)")
    } else {
        failures += 1
        print("  FAIL \(name)\(detail.isEmpty ? "" : " — " + detail)")
    }
}

/// 模拟「外部改动了标注文件，下一次扫描把它读回来」：decorate 的等价动作。
func sync(_ store: ServiceStore) {
    store.items = TagOps.applied(AnnotationStore.shared.all(), to: store.items)
    store.reloadTags()
}

@main
struct StoreCheck {
    static func main() {
        // stdout 默认全缓冲，断言中途 trap 的话输出会整段丢光，只剩一个 SIGTRAP。
        setvbuf(stdout, nil, _IONBF, 0)

        let demoDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ServiceDeckDemo", isDirectory: true)
        try? FileManager.default.removeItem(at: demoDir)
        AnnotationStore.prepareIsolatedStorage(at: demoDir)
        defer { try? FileManager.default.removeItem(at: demoDir) }

        let store = ServiceStore()
        let file = AnnotationStore.shared.fileURL
        func onDisk(_ needle: String) -> Bool {
            (try? String(contentsOf: file, encoding: .utf8))?.contains(needle) == true
        }

        print("[1] 初始状态")
        check("tagStats 非空", !store.tagStats.isEmpty, "\(store.tagStats.count)")
        let backend = store.tagStats.first { $0.name == "后端" }
        check("「后端」计数 5", backend?.count == 5, "\(backend?.count ?? -1)")
        check("侧栏排序按计数降序", store.tagStats.map(\.count) == store.tagStats.map(\.count).sorted(by: >),
              "\(store.tagStats.map { "\($0.name):\($0.count)" })")

        print("[2] 打开标签视图（跨来源）")
        store.open(.tag("前端"))
        check("activeTag 生效", store.activeTag == "前端")
        check("visibleItems 非空", !store.visibleItems.isEmpty)
        check("全部行都带该标签", store.visibleItems.allSatisfy { $0.hasTag("前端") })
        check("跨来源：用户服务 + 独立进程", Set(store.visibleItems.map(\.kind)) == [.launchAgent, .process],
              "\(Set(store.visibleItems.map(\.kind)))")
        store.open(.tag("后端"))
        check("后端仍能被打开", store.activeTag == "后端" && store.visibleItems.count == 5,
              "\(store.activeTag ?? "nil")/\(store.visibleItems.count)")

        print("[3] 搜索覆盖标签")
        store.open(.services(.all))
        store.search = "缓存"
        check("仅靠标签名能搜到", store.visibleItems.count == 1 && store.visibleItems[0].displayName == "redis",
              "\(store.visibleItems.map(\.displayName))")
        store.search = "数据库"
        check("标签 + 别名都能命中", store.visibleItems.contains { $0.displayName == "redis" })
        store.search = "压测标签"
        check("搜不存在的标签名 → 空", store.visibleItems.isEmpty)
        store.search = ""
        store.open(.tag("后端"))

        print("[4] 批量打标签")
        store.selecting = true
        let targets = Array(store.visibleItems.prefix(2))
        check("取到 2 个目标", targets.count == 2)
        for t in targets { store.toggleChecked(t.id) }
        check("checkedIDs 2 个", store.checkedIDs.count == 2)
        store.tagSelection("巡检")
        check("内存里加上了", targets.allSatisfy { id in store.items.first { $0.id == id.id }!.hasTag("巡检") })
        check("侧栏出现「巡检」", store.tagStats.contains { $0.name == "巡检" })
        check("落盘", onDisk("巡检"))

        print("[5] 重复打同一个标签不重复计")
        store.tagSelection("巡检")
        let patrol = store.tagStats.first { $0.name == "巡检" }
        check("计数仍是 2", patrol?.count == 2, "\(patrol?.count ?? -1)")
        check("条目上没有重名标签",
              store.items.filter { $0.hasTag("巡检") }.allSatisfy { $0.tags.filter { $0 == "巡检" }.count == 1 })

        print("[6] 从选中项摘标签")
        store.untagSelection("巡检")
        check("条目上摘掉了", !store.visibleItems.contains { store.checkedIDs.contains($0.id) && $0.hasTag("巡检") })
        check("侧栏已经没有「巡检」", !store.tagStats.contains { $0.name == "巡检" })
        check("文件里也没有「巡检」", !onDisk("巡检"))
        store.selecting = false

        print("[7] 重命名（合并到已有标签）")
        let beforeWorkshop = store.tagStats.first { $0.name == "工作室" }?.count ?? -1
        store.open(.tag("后端"))
        store.renameTag("后端", to: "工作室")
        check("旧名消失", !store.tagStats.contains { $0.name == "后端" })
        check("新名计数 = 后端5 + 工作室(去重)6", store.tagStats.first { $0.name == "工作室" }?.count == 6,
              "before 工作室=\(beforeWorkshop) now=\(store.tagStats.first { $0.name == "工作室" }?.count ?? -1)")
        check("正在看的标签跟着改名", store.activeTag == "工作室")
        check("条目上没有重名标签", store.items.allSatisfy { item in
            item.tags.filter { $0.lowercased() == "工作室" }.count <= 1
        })
        check("文件里没有旧名", !onDisk("后端"))

        print("[8] 标签名规范化")
        store.renameTag("工作室", to: "  工作室  ")
        check("只改空白等于没改，名字不变", store.tagStats.contains { $0.name == "工作室" })
        store.renameTag("工作室", to: "   ")
        check("空名被拒", store.tagStats.contains { $0.name == "工作室" })
        store.selecting = false
        store.selectedID = nil
        store.tagSelection("空目标")
        check("没选中时拒绝批量打标签", !store.tagStats.contains { $0.name == "空目标" })

        print("[8.5] 只改大小写的重命名（手改过 annotations.json 后统一写法的唯一入口）")
        if let api = store.items.first(where: { $0.kind == .launchAgent }) {
            store.addTag("APIv2", to: api)
            check("先有原始写法", store.tagStats.contains { $0.name == "APIv2" })
            store.renameTag("APIv2", to: "apiv2")
            check("改名后侧栏只剩新写法", store.tagStats.contains { $0.name == "apiv2" }
                    && !store.tagStats.contains { $0.name == "APIv2" })
            check("条目上也是新写法", store.items.contains { $0.tags.contains("apiv2") })
            check("文件里旧写法被替换", !onDisk("APIv2") && onDisk("apiv2"))
            store.renameTag("apiv2", to: "apiv2")
            check("写法完全一致时不动", store.tagStats.contains { $0.name == "apiv2" })
            store.deleteTag("apiv2")
        }

        print("[9] 新建空标签")
        store.createTag("待归档")
        check("侧栏出现空标签", store.tagStats.contains { $0.name == "待归档" && $0.count == 0 })
        check("自动切到该标签视图", store.activeTag == "待归档")
        check("视图为空", store.visibleItems.isEmpty)
        store.selectedID = store.items.first { $0.kind == .brew }?.id
        store.tagSelection("待归档")
        check("打完第一个服务后计 1", store.tagStats.first { $0.name == "待归档" }?.count == 1)
        check("落盘", onDisk("待归档"))

        print("[10] 删除标签：条目清理、不留孤儿")
        store.open(.tag("待归档"))
        check("目标条目带着这个标签", store.items.contains { $0.hasTag("待归档") })
        store.deleteTag("待归档")
        check("侧栏里没了", !store.tagStats.contains { $0.name == "待归档" })
        check("退出该视图", store.activeTag == nil)
        check("内存条目上没有残留", !store.items.contains { $0.hasTag("待归档") })
        check("文件里没有残留", !onDisk("待归档"))

        print("[11] 只挂一个标签的条目删标签后整条消失")
        let key = store.items.first { $0.kind == .brew }!.key
        AnnotationStore.shared.replaceAll(AnnotationStore.shared.all().filter { $0.key != key })
        AnnotationStore.shared.set(Annotation(tags: ["临时"]), for: key)
        sync(store)
        check("条目现在只剩一个标签", store.items.first { $0.key == key }?.tags == ["临时"])
        let r = TagOps.delete("临时", in: AnnotationStore.shared.all())
        check("removedEntries 记为 1", r.removedEntries == 1, "\(r.removedEntries)")

        print("[12] 孤儿标签")
        AnnotationStore.shared.set(Annotation(tags: ["已卸载"]), for: "LaunchAgent|com.example.gone")
        sync(store)
        let orphan = store.tagStats.first { $0.name == "已卸载" }
        check("孤儿标签出现在侧栏", orphan != nil)
        check("count 0 / orphanCount 1", orphan?.count == 0 && orphan?.orphanCount == 1,
              "count=\(orphan?.count ?? -1) orphan=\(orphan?.orphanCount ?? -1)")
        store.open(.tag("已卸载"))
        check("孤儿标签视图打开后为空", store.visibleItems.isEmpty)
        store.deleteTag("已卸载")
        check("孤儿标签删得掉", !store.tagStats.contains { $0.name == "已卸载" })
        check("文件里也没有", !onDisk("已卸载"))

        print("[13] 详情面板单条增删标签")
        let one = store.items.first { $0.kind == .process }!
        store.addTag("工具链", to: one)
        check("单条加上了", store.items.first { $0.id == one.id }!.hasTag("工具链"))
        store.addTag("工具链", to: one)
        check("重复加不重复", store.items.first { $0.id == one.id }!.tags.filter { $0 == "工具链" }.count == 1)
        store.addTag("   ", to: one)
        check("空名被忽略", store.items.first { $0.id == one.id }!.tags.contains("工具链"))
        store.removeTag("工具链", from: store.items.first { $0.id == one.id }!)
        check("单条摘掉了", !store.items.first { $0.id == one.id }!.hasTag("工具链"))
        check("文件里也没了", !onDisk("工具链"))

        print("[14] Markdown 导出带标签列")
        store.open(.tag("数据库"))
        let md = store.markdownExport()
        check("表头有标签列", md.contains("| 标签 |") || md.contains("| 标签|"), String(md.prefix(120)))
        check("行内有标签名", md.contains("数据库"))
        store.open(.services(.all))
        let md2 = store.markdownExport()
        check("无标签的条目写 —", md2.contains("| —"))

        print("[15] 清空后不留空对象")
        let emptyKey = store.items.first { $0.kind == .brew }!.key
        AnnotationStore.shared.set(Annotation(alias: "临时别名"), for: emptyKey)
        AnnotationStore.shared.set(Annotation(), for: emptyKey)
        check("空标注不落盘", AnnotationStore.shared.all()[emptyKey] == nil)

        print("[16] 新建已存在的标签不会造出重复行")
        store.open(.services(.all))
        store.selecting = false
        store.checkedIDs.removeAll()
        store.selectedID = store.items.first { $0.kind == .process }!.id
        store.createTag("API")
        store.tagSelection("API")
        let beforeCount = store.tagStats.count
        store.open(.services(.all))
        store.createTag("api")
        check("大小写不同视为已存在：侧栏没多出行", store.tagStats.count == beforeCount,
              "\(beforeCount) -> \(store.tagStats.count)")
        check("切到了已有标签（用文件里的写法）", store.activeTag == "API", store.activeTag ?? "nil")

        print("[17] 在标签视图里摘掉最后一个服务后当场退回「全部」")
        store.open(.services(.all))
        store.selecting = false
        store.checkedIDs.removeAll()
        let soloKey = store.items.first { $0.kind == .brew }!.key
        store.selectedID = store.items.first { $0.key == soloKey }!.id
        store.createTag("独苗")
        store.tagSelection("独苗")
        check("标签视图已打开", store.activeTag == "独苗", store.activeTag ?? "nil")
        check("视图里有 1 项", store.visibleItems.count == 1, "\(store.visibleItems.count)")
        store.removeTag("独苗", from: store.visibleItems[0])
        check("摘掉最后一个服务后标签消失", !store.tagStats.contains { $0.name == "独苗" })
        check("当场退回「全部」视图", store.activeTag == nil, store.activeTag ?? "nil")
        check("来源筛选也没残留", store.filter == .all, store.filter.rawValue)

        print("[18] 空标签（还没落盘）也能改名")
        store.open(.services(.all))
        store.selecting = false
        store.checkedIDs.removeAll()
        store.selectedID = nil
        store.createTag("草稿甲")
        check("空标签在侧栏里", store.tagStats.contains { $0.name == "草稿甲" && $0.count == 0 })
        store.renameTag("草稿甲", to: "草稿乙")
        check("旧名没了", !store.tagStats.contains { $0.name == "草稿甲" })
        check("新名在", store.tagStats.contains { $0.name == "草稿乙" && $0.count == 0 })
        check("仍停在改名后的标签视图", store.activeTag == "草稿乙", store.activeTag ?? "nil")
        store.deleteTag("草稿乙")
        check("空标签能删掉", !store.tagStats.contains { $0.name == "草稿乙" })
        check("删完退回「全部」", store.activeTag == nil, store.activeTag ?? "nil")

        print("")
        if failures == 0 {
            print("PASS：\(checks)/\(checks) 项通过")
            exit(0)
        } else {
            print("FAIL：\(failures)/\(checks) 项失败")
            exit(1)
        }
    }
}
