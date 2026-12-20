import Foundation
import ZIPFoundation

/// 导入结果：成功 / 失败原因。
enum ImportError: LocalizedError {
    case notAZip(String)
    case unzipFailed(String)
    case noIndexHTML
    case notEnoughSpace(need: Int64, free: Int64)

    var errorDescription: String? {
        switch self {
        case .notAZip(let p): return "不是有效的压缩包：\(p)"
        case .unzipFailed(let m): return "解压失败：\(m)"
        case .noIndexHTML: return "包里没找到 index.html（RPG Maker MV/MZ、Tyrano 或普通 HTML5 游戏才有）"
        case .notEnoughSpace(let need, let free):
            return String(format: "手机可用空间不足：解压需要约 %.1f GB，当前只有 %.1f GB。请先清理空间再导入。",
                          Double(need) / 1_073_741_824.0, Double(free) / 1_073_741_824.0)
        }
    }
}

final class GameStore: ObservableObject {
    @Published private(set) var games: [Game] = []
    @Published var isImporting = false

    private let root: URL
    private let indexURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("Games", isDirectory: true)
        indexURL = docs.appendingPathComponent("games.json")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        load()
    }

    // MARK: - 持久化

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              var list = try? JSONDecoder().decode([Game].self, from: data) else { return }
        // SideStore/系统更新可能更换 App 数据容器 UUID；games.json 里存的是旧绝对路径。
        // 游戏目录始终位于“当前 Documents/Games/<id>”，这里按当前容器重新定位。
        for i in list.indices {
            let rebased = root.appendingPathComponent(list[i].id.uuidString, isDirectory: true)
            if FileManager.default.fileExists(atPath: rebased.path) {
                list[i].directory = rebased
            }
        }
        games = list
    }

    private func save() {
        if let data = try? JSONEncoder().encode(games) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    // MARK: - 导入（解压在后台线程，避免大包卡死 UI）

    func importArchiveAsync(from url: URL, displayName: String) async throws -> Game {
        isImporting = true
        defer { isImporting = false }

        let id = UUID()
        let dest = root.appendingPathComponent(id.uuidString, isDirectory: true)
        var name = displayName
            .replacingOccurrences(of: ".zip", with: "")
            .replacingOccurrences(of: ".apk", with: "")
        if name.isEmpty { name = "Game" }

        let result: (entry: String, engine: String) = try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

            let archive: Archive
            do {
                archive = try Archive(url: url, accessMode: .read)
            } catch {
                try? FileManager.default.removeItem(at: dest)
                throw ImportError.notAZip(url.lastPathComponent)
            }

            // 导入前先估算所需空间，避免解压到一半失败
            var need: Int64 = 0
            for entry in archive where !GameStore.shouldSkip(entry.path) {
                need += Int64(entry.uncompressedSize)
            }
            let attrs = try? FileManager.default.attributesOfFileSystem(forPath: dest.path)
            let free = (attrs?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
            if free < need + 200 * 1024 * 1024 {
                try? FileManager.default.removeItem(at: dest)
                throw ImportError.notEnoughSpace(need: need, free: free)
            }

            do {
                try GameStore.unzip(archive, to: dest)
            } catch {
                try? FileManager.default.removeItem(at: dest)
                throw ImportError.unzipFailed(error.localizedDescription)
            }

            guard let entry = GameStore.detectEntry(in: dest),
                  let engine = GameStore.detectEngine(directory: dest, entry: entry) else {
                try? FileManager.default.removeItem(at: dest)
                throw ImportError.noIndexHTML
            }
            return (entry, engine)
        }.value

        let port = allocatePort(seed: id)
        let game = Game(id: id, name: name, engine: result.engine, directory: dest,
                        entry: result.entry, addedAt: Date(), serverPort: port)
        games.append(game)
        save()
        return game
    }

    private func allocatePort(seed: UUID) -> UInt16 {
        var h: UInt32 = 2166136261
        for b in seed.uuidString.utf8 {
            h = (h ^ UInt32(b)) &* 16777619
        }
        let used = Set(games.compactMap { $0.serverPort })
        for i in 0..<200 {
            let p = UInt16(21000 + Int((h &+ UInt32(i)) % 18000))
            if !used.contains(p) { return p }
        }
        return 25000
    }

    func delete(_ game: Game) {
        try? FileManager.default.removeItem(at: game.directory)
        games.removeAll { $0.id == game.id }
        save()
    }

    func rename(_ game: Game, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = games.firstIndex(where: { $0.id == game.id }) else { return }
        games[i].name = trimmed
        save()
    }

    // MARK: - 解压

    private static func shouldSkip(_ path: String) -> Bool {
        let lower = path.lowercased()
        if lower.hasPrefix("/") || lower.contains("../") { return true }
        let last = (lower as NSString).lastPathComponent
        // NW.js 桌面运行时文件，WebView 用不到，跳过可省 ~160MB 并减少解压文件数
        if last.hasSuffix(".dll") || last.hasSuffix(".exe") { return true }
        if last.hasSuffix(".pak") { return true }
        if last == "v8_context_snapshot.bin" || last == "icudtl.dat" { return true }
        if lower.hasPrefix("swiftshader/") || lower.hasPrefix("./swiftshader/") { return true }
        if last == ".ds_store" { return true }
        return false
    }

    private static func unzip(_ archive: Archive, to dest: URL) throws {
        for entry in archive {
            var path = entry.path
            while path.hasPrefix("./") { path.removeFirst(2) }
            if path.isEmpty || path == "." { continue }
            if shouldSkip(path) { continue }
            let out = dest.appendingPathComponent(path)
            if entry.type == .directory {
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                continue
            }
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try archive.extract(entry, to: out)
        }
    }

    // MARK: - 引擎识别

    /// 在解压目录里找 index.html。优先 www 目录，再取最浅的；返回相对入口文件路径。
    private static func detectEntry(in root: URL) -> String? {
        var best: (entry: String, depth: Int, isWww: Bool)? = nil

        func consider(_ dir: URL, _ relDir: String) {
            guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("index.html").path) else { return }
            let depth = relDir.split(separator: "/").count
            let isWww = relDir == "www" || relDir.hasSuffix("/www")
            let entry = relDir.isEmpty ? "index.html" : relDir + "/index.html"
            guard let cur = best else { best = (entry, depth, isWww); return }
            if isWww && !cur.isWww {
                best = (entry, depth, isWww)
            } else if isWww == cur.isWww && depth < cur.depth {
                best = (entry, depth, isWww)
            }
        }

        func walk(_ dir: URL, _ rel: String, _ depth: Int) {
            guard depth <= 4 else { return }
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return }
            for item in items {
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: item.path, isDirectory: &isDir)
                guard isDir.boolValue else { continue }
                let childRel = rel.isEmpty ? item.lastPathComponent : rel + "/" + item.lastPathComponent
                consider(item, childRel)
                walk(item, childRel, depth + 1)
            }
        }

        consider(root, "")
        walk(root, "", 0)
        return best?.entry
    }

    private static func detectEngine(directory: URL, entry: String) -> String? {
        let base = directory.appendingPathComponent(entry).deletingLastPathComponent()
        // RPG Maker MZ 也有 js/plugins.js，必须先判断 rmmz_core.js，否则会误识别成 MV
        if fileExists(base, "js/rmmz_core.js") {
            return "rpgmz"
        }
        if fileExists(base, "js/rpg_core.js") || fileExists(base, "js/plugins.js") {
            return "rpgmv"
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: base.appendingPathComponent("tyrano").path, isDirectory: &isDir),
           isDir.boolValue {
            return "tyrano"
        }
        if let data = try? Data(contentsOf: base.appendingPathComponent("package.json")),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let name = obj["name"] as? String, name.localizedCaseInsensitiveContains("rpgmv") {
            return "rpgmv"
        }
        return "html5"
    }

    private static func fileExists(_ base: URL, _ rel: String) -> Bool {
        FileManager.default.fileExists(atPath: base.appendingPathComponent(rel).path)
    }
}
