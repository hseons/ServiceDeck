import Foundation

// MARK: - 用户标注

/// 用户给某个服务起的别名和备注。
/// `com.example.agent` 这种 label 猜不出是干嘛的，别名解决可读性，备注记录"为什么它在跑"。
struct Annotation: Codable, Hashable {
    var alias: String = ""
    var note: String = ""

    var isEmpty: Bool { alias.trimmingCharacters(in: .whitespaces).isEmpty && note.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// 标注持久化：`~/Library/Application Support/ServiceDeck/annotations.json`。
/// 只存用户自己写的东西，服务列表本身不落盘（每次实时扫描）。
final class AnnotationStore {
    static let shared = AnnotationStore()

    private let url: URL
    private let queue = DispatchQueue(label: "io.github.hseons.servicedeck.annotations")
    private var cache: [String: Annotation] = [:]

    private init() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("ServiceDeck", isDirectory: true)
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
            }
            item.conflictPorts = Set(item.ports + item.configPorts)
                .filter { (tcpOwners[$0]?.count ?? 0) > 1 }.sorted()
            item.conflictUDPPorts = Set(item.udpPorts + item.configPorts)
                .filter { (udpOwners[$0]?.count ?? 0) > 1 }.sorted()
            return item
        }
    }
}
