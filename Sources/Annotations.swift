import Foundation

// MARK: - 标签名规范化

/// 标签是「短标签」，不是自由文本。所有入口（详情面板、批量打标签、重命名、
/// 直接手改 annotations.json）都先过一遍这里，避免出现「后端」和「后端 」两个标签。
enum TagName {
    /// 去掉首尾空白、把中间连续空白（含换行/制表）压成一个空格；空串返回 nil。
    static func normalize(_ raw: String) -> String? {
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    /// 大小写不同算同一个标签（`API` == `api`），保留先出现的写法，顺序不变。
    static func normalizeAll(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for name in raw {
            guard let n = normalize(name) else { continue }
            if seen.insert(key(n)).inserted { out.append(n) }
        }
        return out
    }

    /// 比较用的规范形式
    static func key(_ name: String) -> String { name.lowercased() }
}

// MARK: - 用户标注

/// 用户给某个服务起的别名、备注和标签。
/// `com.example.agent` 这种 label 猜不出是干嘛的，别名解决可读性；备注记录"为什么它在跑"；
/// 标签解决「跨来源分组」——来源只有四类，而「后端」「数据库」「某个项目」是横着切的。
struct Annotation: Codable, Hashable {
    var alias: String = ""
    var note: String = ""
    /// 1.4.x 及更早的文件里没有这个字段，缺字段按空数组处理（见 init(from:)）
    var tags: [String] = []

    init(alias: String = "", note: String = "", tags: [String] = []) {
        self.alias = alias
        self.note = note
        self.tags = TagName.normalizeAll(tags)
    }

    private enum CodingKeys: String, CodingKey {
        case alias, note, tags
    }

    /// 手写解码而不是靠合成：合成的 Decodable 不会用属性默认值兜底，
    /// 缺少 `tags` 键会直接抛 keyNotFound，升级后旧 annotations.json 整份读不出来
    /// ——用户写的别名和备注会静默消失。缺字段必须当空数组。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        alias = try c.decodeIfPresent(String.self, forKey: .alias) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        tags = TagName.normalizeAll(try c.decodeIfPresent([String].self, forKey: .tags) ?? [])
    }

    /// 只有别名、备注、标签全空才算删除，不会留下空对象
    var isEmpty: Bool {
        alias.trimmingCharacters(in: .whitespaces).isEmpty
            && note.trimmingCharacters(in: .whitespaces).isEmpty
            && tags.isEmpty
    }

    func hasTag(_ name: String) -> Bool {
        let k = TagName.key(name)
        return tags.contains { TagName.key($0) == k }
    }
}

// MARK: - 标签的批量改动（纯函数，不碰磁盘）

/// 标签的重命名/删除必须落到「所有条目」，否则会留下指向不存在标签的孤儿引用。
/// 这里只做纯数据变换，磁盘写入由 `AnnotationStore` 负责，selfcheck 可以直接测。
enum TagOps {
    struct Result {
        var map: [String: Annotation]
        var changedEntries: Int
        var removedEntries: Int
    }

    /// 给一批服务加标签（已存在的跳过）
    static func add(_ name: String, to keys: [String], in map: [String: Annotation]) -> Result {
        guard let tag = TagName.normalize(name) else {
            return Result(map: map, changedEntries: 0, removedEntries: 0)
        }
        var out = map
        var changed = 0
        for key in keys {
            var a = out[key] ?? Annotation()
            guard !a.hasTag(tag) else { continue }
            a.tags.append(tag)
            a.tags = TagName.normalizeAll(a.tags)
            out[key] = a
            changed += 1
        }
        return Result(map: out, changedEntries: changed, removedEntries: 0)
    }

    /// 从一批服务上摘掉标签；条目因为这次操作变空就整条删掉
    static func remove(_ name: String, from keys: [String], in map: [String: Annotation]) -> Result {
        let k = TagName.key(name)
        var out = map
        var changed = 0
        var removed = 0
        for key in keys {
            guard var a = out[key], a.tags.contains(where: { TagName.key($0) == k }) else { continue }
            a.tags.removeAll { TagName.key($0) == k }
            changed += 1
            if a.isEmpty {
                out.removeValue(forKey: key)
                removed += 1
            } else {
                out[key] = a
            }
        }
        return Result(map: out, changedEntries: changed, removedEntries: removed)
    }

    /// 重命名：命中所有条目。目标名在该条目上已存在时合并，不会出现重名标签。
    static func rename(_ old: String, to newName: String, in map: [String: Annotation]) -> Result {
        let k = TagName.key(old)
        guard let target = TagName.normalize(newName) else {
            return Result(map: map, changedEntries: 0, removedEntries: 0)
        }
        // 规范形式没变、只是写法变了（「api」→「API」）也要改：手改过 annotations.json
        // 之后这是唯一能把写法统一回来的入口。写法本来就一致的条目不会被计入改动。
        let sameKey = TagName.key(target) == k
        var out = map
        var changed = 0
        for (key, var a) in out where a.tags.contains(where: { TagName.key($0) == k }) {
            let rewritten = TagName.normalizeAll(a.tags.map { TagName.key($0) == k ? target : $0 })
            guard !sameKey || rewritten != a.tags else { continue }
            a.tags = rewritten
            out[key] = a
            changed += 1
        }
        return Result(map: out, changedEntries: changed, removedEntries: 0)
    }

    /// 彻底删除一个标签：从每个条目上摘掉，条目变空就删条目，不留孤儿
    static func delete(_ name: String, in map: [String: Annotation]) -> Result {
        remove(name, from: Array(map.keys), in: map)
    }

    /// 把一张标注表整车贴回扫描结果。
    ///
    /// 只按「表里剩下的 key」逐条 apply 是不够的：删除标签时，只挂着这一个标签的
    /// 条目会整条从表里消失，遍历表就漏掉它，内存里那条还留着已经不存在的标签。
    /// 所以这里按 items 全量覆盖，表里没有的就是「没有标注」。
    static func applied(_ map: [String: Annotation], to items: [ServiceItem]) -> [ServiceItem] {
        items.map { item in
            var out = item
            let a = map[item.key] ?? Annotation()
            out.alias = a.alias.trimmingCharacters(in: .whitespacesAndNewlines)
            out.note = a.note
            out.tags = a.tags
            return out
        }
    }

    // MARK: 侧栏用的标签统计

    struct Stat: Identifiable, Hashable {
        var name: String
        /// 当前扫描里带这个标签的条目数
        var count: Int
        /// 标注里还留着、但服务已经不在扫描结果里的条目数：
        /// 这类标签不会在列表里出现任何行，只有侧栏能看见并删掉，否则就是孤儿
        var orphanCount: Int

        var id: String { name }
    }

    /// 标签清单从「标注文件」而不是扫描结果推导，理由同上：
    /// 只从扫描结果推的话，服务被卸载后它留下的标签就再也删不掉了。
    static func stats(items: [ServiceItem], annotations: [String: Annotation]) -> [Stat] {
        let liveKeys = Set(items.map(\.key))
        // 按 key（小写）归并，而不是按原始写法：手改过 annotations.json 之后
        // 可能出现「API」和「api」两种写法，它们其实是同一个标签——分开统计会
        // 变成侧栏两行、每行数字都不对，点进去却两边都列出来。
        var spellings: [String: [String: Int]] = [:]
        var counts: [String: Int] = [:]
        var orphans: [String: Int] = [:]
        for (key, a) in annotations {
            for tag in a.tags {
                let k = TagName.key(tag)
                spellings[k, default: [:]][tag, default: 0] += 1
                if liveKeys.contains(key) {
                    counts[k, default: 0] += 1
                } else {
                    orphans[k, default: 0] += 1
                }
            }
        }
        let names = Set(counts.keys).union(orphans.keys)
        return names.map { k in
            Stat(name: displayName(for: k, spellings: spellings[k] ?? [:]),
                 count: counts[k] ?? 0,
                 orphanCount: orphans[k] ?? 0)
        }
        // 常用的排前面；没有对应服务的标签沉到底部，顺手就能清掉
        .sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// 同一个标签有多种写法时挑一个显示：用得最多的那个，平手取码位靠前的，
    /// 保证侧栏顺序稳定（不能按 Dictionary 的遍历顺序挑，那个每次刷新都可能变）。
    private static func displayName(for key: String, spellings: [String: Int]) -> String {
        var best: (name: String, count: Int)?
        for (name, count) in spellings {
            guard let b = best else { best = (name, count); continue }
            if count > b.count || (count == b.count && name < b.name) {
                best = (name, count)
            }
        }
        return best?.name ?? key
    }
}

// MARK: - 标注持久化

/// 标注持久化：`~/Library/Application Support/ServiceDeck/annotations.json`。
/// 只存用户自己写的东西，服务列表本身不落盘（每次实时扫描）。
final class AnnotationStore {
    /// 换个存储位置（演示模式、自检用）。必须在 `shared` 首次使用之前调用。
    ///
    /// 演示构建里条目名和用户真机上的 label 可能撞车（都是 `dev.studio.api` 这种），
    /// 只要在演示窗口里点一次「打标签」，`shared` 就会把这些虚构标签写进用户真实的
    /// annotations.json —— 演示数据不许落到用户文件上，所以先指到临时目录。
    private static var pendingDirectory: URL?
    static func prepareIsolatedStorage(at directory: URL) {
        pendingDirectory = directory
    }

    static let shared = AnnotationStore(directory: pendingDirectory)

    private let url: URL
    private let queue = DispatchQueue(label: "io.github.hseons.servicedeck.annotations")
    private var cache: [String: Annotation] = [:]

    init(directory: URL?) {
        let fm = FileManager.default
        let dir: URL
        if let directory {
            dir = directory
        } else {
            let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            dir = base.appendingPathComponent("ServiceDeck", isDirectory: true)
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("annotations.json")

        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: Annotation].self, from: data) {
            cache = decoded
        }
    }

    var fileURL: URL { url }

    func all() -> [String: Annotation] {
        queue.sync { cache }
    }

    func set(_ annotation: Annotation, for key: String) {
        queue.sync {
            if annotation.isEmpty {
                cache.removeValue(forKey: key)
            } else {
                cache[key] = annotation
            }
            persistLocked()
        }
    }

    /// 整表替换。标签的重命名/删除会一次改很多条目，逐条写盘等于反复重写同一个文件。
    func replaceAll(_ annotations: [String: Annotation]) {
        queue.sync {
            cache = annotations
            persistLocked()
        }
    }

    private func persistLocked() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(cache) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - 标注与冲突注入

enum Annotator {
    /// 把用户标注和端口冲突写回扫描结果。
    ///
    /// 冲突判定把「实际绑定端口」和「配置声明的端口」放进同一个池子统计：
    /// 超过一个服务碰过同一端口就算冲突——包括「A 配置了 8795 而 B 正占着 8795」
    /// 这种更常见的情况，因为用户点 A 的启动键会直接失败。
    ///
    /// TCP 和 UDP 分池：同一个端口号在两种协议下是两个独立 socket，
    /// 一个服务监听 8080/TCP、另一个绑定 8080/UDP 并不冲突。
    /// 配置里声明的端口看不出协议，同时进两个池子，这样它和任一侧的实际绑定
    /// 撞上都能被发现。
    static func decorate(_ items: [ServiceItem]) -> [ServiceItem] {
        let annotations = AnnotationStore.shared.all()

        var tcpOwners: [Int: Set<String>] = [:]
        var udpOwners: [Int: Set<String>] = [:]
        for item in items {
            for port in Set(item.ports + item.configPorts) {
                tcpOwners[port, default: []].insert(item.key)
            }
            for port in Set(item.udpPorts + item.configPorts) {
                udpOwners[port, default: []].insert(item.key)
            }
        }

        return items.map { original in
            var item = original
            if let a = annotations[item.key] {
                item.alias = a.alias
                item.note = a.note
                item.tags = a.tags
            }
            item.conflictPorts = Set(item.ports + item.configPorts)
                .filter { (tcpOwners[$0]?.count ?? 0) > 1 }.sorted()
            item.conflictUDPPorts = Set(item.udpPorts + item.configPorts)
                .filter { (udpOwners[$0]?.count ?? 0) > 1 }.sorted()
            return item
        }
    }
}
