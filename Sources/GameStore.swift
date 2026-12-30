import Foundation
import ZIPFoundation

final class GameStore: ObservableObject {
    @Published private(set) var games: [Game] = []
    @Published var isImporting = false

    private let docs: URL
    private let root: URL
    private let renpyRoot: URL
    private let indexURL: URL

    init() {
        docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("Games", isDirectory: true)
        renpyRoot = docs.appendingPathComponent("RenPyGames", isDirectory: true)
        indexURL = docs.appendingPathComponent("games.json")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: renpyRoot, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: docs.appendingPathComponent("Import"), withIntermediateDirectories: true)
        for name in ["XP", "VX", "VX Ace"] {
            try? FileManager.default.createDirectory(at: docs.appendingPathComponent("RTP").appendingPathComponent(name),
                                                     withIntermediateDirectories: true)
        }
        load()
        adoptLegacyRenpyGame()
    }

    // MARK: - 持久化

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              var list = try? JSONDecoder().decode([Game].self, from: data) else { return }
        // SideStore/系统更新可能更换 App 数据容器 UUID；games.json 里存的是旧绝对路径。
        // 按当前容器重新定位游戏目录。
        for i in list.indices {
            if list[i].engine == "renpy" {
                let rebased = renpyRoot.appendingPathComponent(list[i].id.uuidString, isDirectory: true)
                let legacy = docs.appendingPathComponent("renpygame", isDirectory: true)
                if FileManager.default.fileExists(atPath: rebased.path) {
                    list[i].directory = rebased
                } else if list[i].directory.lastPathComponent == "renpygame",
                          FileManager.default.fileExists(atPath: legacy.path) {
                    list[i].directory = legacy
                }
            } else {
                let rebased = root.appendingPathComponent(list[i].id.uuidString, isDirectory: true)
                if FileManager.default.fileExists(atPath: rebased.path) {
                    list[i].directory = rebased
                }
            }
        }
        games = list
    }

    private func save() {
        do {
            try persist(games)
        } catch {
            DebugLog.write("game index save failed: \(error)")
        }
    }

    private func persist(_ list: [Game]) throws {
        let data = try JSONEncoder().encode(list)
        try data.write(to: indexURL, options: .atomic)
    }

    /// 旧版把 Ren'Py 数据放在 Documents/renpygame；第一次升级后迁移进 RenPyGames/<id>，
    /// 让它和之后导入的 Ren'Py 游戏一样出现在游戏库里。
    private func adoptLegacyRenpyGame() {
        let legacy = docs.appendingPathComponent("renpygame", isDirectory: true)
        guard FileManager.default.fileExists(atPath: legacy.appendingPathComponent("game/script.rpyc").path) else {
            return
        }
        if games.contains(where: {
            $0.engine == "renpy" &&
            $0.directory.standardizedFileURL.path == legacy.standardizedFileURL.path
        }) {
            return
        }

        let id = UUID()
        let target = renpyRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        var finalDir = legacy
        do {
            try FileManager.default.createDirectory(at: renpyRoot, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: legacy, to: target)
            finalDir = target
        } catch {
            finalDir = legacy
        }

        var name = "Ren'Py 游戏"
        if let n = try? String(contentsOf: finalDir.appendingPathComponent("name.txt"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
            name = n
        }

        // 0.2.0 的 Ren'Py 存档直接落在 Documents 根目录；迁移进该游戏专属的
        // RenPySaves/<id>/ 目录，保持与新版存档隔离规则一致。
        let saveDir = docs.appendingPathComponent("RenPySaves", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
        if let items = try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil) {
            for item in items {
                let n = item.lastPathComponent
                let lower = n.lowercased()
                let isRenpyFile = lower.hasSuffix(".save") ||
                    lower == "persistent" || lower.hasPrefix("persistent.") ||
                    lower == "security_keys.txt" || lower == "upgraded.txt" || lower == "sync"
                if isRenpyFile {
                    let dst = saveDir.appendingPathComponent(n)
                    if !FileManager.default.fileExists(atPath: dst.path) {
                        try? FileManager.default.moveItem(at: item, to: dst)
                    }
                }
            }
        }

        let game = Game(id: id, name: name, engine: "renpy", directory: finalDir,
                        entry: "game/script.rpyc", addedAt: Date(), serverPort: nil)
        games.append(game)
        save()
    }

    // MARK: - 导入（解压在后台线程，避免大包卡死 UI）

    @MainActor
    func importArchiveAsync(from url: URL, displayName: String, password: String? = nil) async throws -> Game {
        guard !isImporting else { throw ImportError.importInProgress }
        isImporting = true
        defer { isImporting = false }

        let id = UUID()
        let webDest = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let renpyDest = renpyRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        var name = isFolder ? displayName : (displayName as NSString).deletingPathExtension
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { name = "Game" }

        let result: (entry: String, engine: String, directory: URL) = try await Task.detached(priority: .userInitiated) {
            if isFolder || GameArchive.requiresAlternateExtraction(url) {
                return try GameStore.importExpandedItem(url, isFolder: isFolder, password: password,
                                                       webDest: webDest, renpyDest: renpyDest)
            }
            let archive: Archive
            do {
                archive = try Archive(url: url, accessMode: .read)
            } catch {
                throw ImportError.notAZip(url.lastPathComponent)
            }

            // Ren'Py: APK (assets/game 或带 x- 前缀的 assets/x-game) 或 PC zip (game/)。
            if let layout = GameStore.detectRenpyLayout(archive) {
                var need: Int64 = 0
                for entry in archive where entry.type != .symlink {
                    if GameStore.renpyRelativePath(entry.path, layout: layout) != nil {
                        need += Int64(entry.uncompressedSize)
                    }
                }
                let attrs = try? FileManager.default.attributesOfFileSystem(forPath: renpyDest.deletingLastPathComponent().path)
                let free = (attrs?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
                if free < need + 200 * 1024 * 1024 {
                    throw ImportError.notEnoughSpace(need: need, free: free)
                }

                let gameDir = renpyDest.appendingPathComponent("game", isDirectory: true)
                do {
                    try? FileManager.default.removeItem(at: renpyDest)
                    try FileManager.default.createDirectory(at: gameDir, withIntermediateDirectories: true)
                    try GameStore.unzipRenpy(archive, layout: layout, to: gameDir)
                } catch {
                    try? FileManager.default.removeItem(at: renpyDest)
                    throw ImportError.unzipFailed(error.localizedDescription)
                }
                guard GameStore.hasRenpyScripts(gameDir) else {
                    try? FileManager.default.removeItem(at: renpyDest)
                    throw ImportError.noRenpyGame
                }
                return ("game/script.rpyc", "renpy", renpyDest)
            }

            // RGSS archives can contain auxiliary data with desktop-like extensions.
            let rgssCandidate = archive.contains { entry in
                let ext = (entry.path as NSString).pathExtension.lowercased()
                return ["rxdata", "rvdata", "rvdata2", "rgssad", "rgss2a", "rgss3a"].contains(ext)
            }
            let unityCandidate = UnityWindowsLayout.isCandidate(archive.lazy.filter { $0.type != .symlink }.map { $0.path })
            // HTML5 / RPG Maker / Tyrano
            try FileManager.default.createDirectory(at: webDest, withIntermediateDirectories: true)

            var need: Int64 = 0
            for entry in archive where entry.type != .symlink && !GameStore.shouldSkip(entry.path, preserveNative: rgssCandidate || unityCandidate) {
                need += Int64(entry.uncompressedSize)
            }
            let attrs = try? FileManager.default.attributesOfFileSystem(forPath: webDest.path)
            let free = (attrs?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
            if free < need + 200 * 1024 * 1024 {
                try? FileManager.default.removeItem(at: webDest)
                throw ImportError.notEnoughSpace(need: need, free: free)
            }

            do {
                try GameStore.unzip(archive, to: webDest, preserveNative: rgssCandidate || unityCandidate)
            } catch {
                try? FileManager.default.removeItem(at: webDest)
                throw ImportError.unzipFailed(error.localizedDescription)
            }

            if rgssCandidate, let layout = RGSSGameLayout.detect(in: webDest) {
                return (layout.entry, layout.engine, webDest)
            }
            if unityCandidate {
                if let layout = UnityWindowsLayout.detect(in: webDest) {
                    return try GameStore.prepareWindowsGame(in: webDest, to: webDest, layout: layout)
                }
                if GameStore.detectEntry(in: webDest) == nil {
                    try? FileManager.default.removeItem(at: webDest)
                    throw ImportError.unsupportedUnity
                }
            }
            guard let entry = GameStore.detectEntry(in: webDest),
                  let engine = GameStore.detectEngine(directory: webDest, entry: entry) else {
                try? FileManager.default.removeItem(at: webDest)
                throw ImportError.noIndexHTML
            }
            return (entry, engine, webDest)
        }.value

        let native = ["renpy", "rpgxp", "rpgvx", "rpgvxace", "unitywin64"].contains(result.engine)
        let port: UInt16? = native ? nil : allocatePort(seed: id)
        if !native && port == nil {
            try? FileManager.default.removeItem(at: result.directory)
            throw ImportError.noAvailablePort
        }
        let game = Game(id: id, name: name, engine: result.engine, directory: result.directory,
                        entry: result.entry, addedAt: Date(), serverPort: port)
        let updated = games + [game]
        do {
            try persist(updated)
        } catch {
            try? FileManager.default.removeItem(at: result.directory)
            throw ImportError.indexWriteFailed(error.localizedDescription)
        }
        games = updated
        return game
    }

    /// Staged extraction uses the same engine detection as ordinary ZIP import.
    private static func importExpandedItem(_ source: URL, isFolder: Bool, password: String?,
                                           webDest: URL, renpyDest: URL) throws
        -> (entry: String, engine: String, directory: URL) {
        let fm = FileManager.default
        let staging = webDest.deletingLastPathComponent().appendingPathComponent(".import-" + webDest.lastPathComponent)
        defer { try? fm.removeItem(at: staging) }
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            if isFolder {
                try GameArchive.copyFolder(source, to: staging)
            } else {
                try GameArchive.extract(source, to: staging, password: password)
            }
            let paths = try GameArchive.filePaths(in: staging)
            if let layout = detectRenpyPaths(paths) {
                let gameDir = renpyDest.appendingPathComponent("game", isDirectory: true)
                try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
                for path in paths {
                    guard let relative = renpyRelativePath(path, layout: layout) else { continue }
                    let destination = gameDir.appendingPathComponent(relative)
                    try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: staging.appendingPathComponent(path), to: destination)
                }
                guard hasRenpyScripts(gameDir) else { throw ImportError.noRenpyGame }
                return ("game/script.rpyc", "renpy", renpyDest)
            }
            if let layout = RGSSGameLayout.detect(in: staging) {
                try fm.moveItem(at: staging, to: webDest)
                return (layout.entry, layout.engine, webDest)
            }
            if let layout = UnityWindowsLayout.detect(in: staging) {
                return try prepareWindowsGame(in: staging, to: webDest, layout: layout)
            }
            if UnityWindowsLayout.isCandidate(paths), detectEntry(in: staging) == nil {
                throw ImportError.unsupportedUnity
            }
            guard let entry = detectEntry(in: staging),
                  let engine = detectEngine(directory: staging, entry: entry) else {
                throw ImportError.noIndexHTML
            }
            try fm.moveItem(at: staging, to: webDest)
            return (entry, engine, webDest)
        } catch {
            try? fm.removeItem(at: webDest)
            try? fm.removeItem(at: renpyDest)
            throw error
        }
    }

    /// Put imported Windows game files directly into their own persistent Wine
    /// prefix; no duplicate game directory is required when starting the engine.
    private static func prepareWindowsGame(in source: URL, to destination: URL,
                                           layout: UnityWindowsLayout) throws
        -> (entry: String, engine: String, directory: URL) {
        let fm = FileManager.default
        let holding = destination.deletingLastPathComponent()
            .appendingPathComponent(".win-import-" + destination.lastPathComponent)
        let gamePath = "drive_c/GameBoxGame"
        defer { try? fm.removeItem(at: holding) }
        do {
            try fm.moveItem(at: source, to: holding)
            try fm.createDirectory(at: destination.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
            try fm.moveItem(at: holding, to: destination.appendingPathComponent(gamePath))
            return (gamePath + "/" + layout.entry, "unitywin64", destination)
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }

    private func allocatePort(seed: UUID) -> UInt16? {
        var h: UInt32 = 2166136261
        for b in seed.uuidString.utf8 {
            h = (h ^ UInt32(b)) &* 16777619
        }
        let used = Set(games.filter { !$0.isNative }.map { $0.tcpPort })
        for i in 0..<18000 {
            let p = UInt16(21000 + Int((h &+ UInt32(i)) % 18000))
            if !used.contains(p) { return p }
        }
        return nil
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

    func update(_ game: Game, _ transform: (inout Game) -> Void) {
        guard let i = games.firstIndex(where: { $0.id == game.id }) else { return }
        transform(&games[i])
        save()
    }

    func setModCompat(_ game: Game, enabled: Bool) {
        guard let i = games.firstIndex(where: { $0.id == game.id }) else { return }
        games[i].modCompat = enabled
        save()
    }

    func setAssistKeyboard(_ game: Game, enabled: Bool) {
        guard let i = games.firstIndex(where: { $0.id == game.id }) else { return }
        games[i].assistKeyboard = enabled
        save()
    }

    func setAssistWheel(_ game: Game, enabled: Bool) {
        guard let i = games.firstIndex(where: { $0.id == game.id }) else { return }
        games[i].assistWheel = enabled
        save()
    }

    // MARK: - HTML5 解压

    private static func shouldSkip(_ path: String, preserveNative: Bool = false) -> Bool {
        let lower = path.lowercased()
        if lower.hasPrefix("/") || lower.contains("\\") || lower.split(separator: "/").contains("..") { return true }
        if preserveNative { return (lower as NSString).lastPathComponent == ".ds_store" }
        let last = (lower as NSString).lastPathComponent
        // NW.js 桌面运行时文件，WebView 用不到，跳过可省 ~160MB 并减少解压文件数
        if last.hasSuffix(".dll") || last.hasSuffix(".exe") { return true }
        if last.hasSuffix(".pak") { return true }
        if last == "v8_context_snapshot.bin" || last == "icudtl.dat" { return true }
        if lower.hasPrefix("swiftshader/") || lower.hasPrefix("./swiftshader/") { return true }
        if last == ".ds_store" { return true }
        return false
    }

    private static func unzip(_ archive: Archive, to dest: URL, preserveNative: Bool = false) throws {
        var createdDirectories = Set<URL>()
        for entry in archive where entry.type != .symlink {
            var path = entry.path
            while path.hasPrefix("./") { path.removeFirst(2) }
            if path.isEmpty || path == "." { continue }
            if shouldSkip(path, preserveNative: preserveNative) { continue }
            let out = dest.appendingPathComponent(path)
            if entry.type == .directory {
                if createdDirectories.insert(out).inserted {
                    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                }
                continue
            }
            let parent = out.deletingLastPathComponent()
            if createdDirectories.insert(parent).inserted {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try archive.extract(entry, to: out)
        }
    }

    // MARK: - Ren'Py 解包与识别

    private struct RenpyLayout {
        let prefix: String
        let stripX: Bool
    }

    private static func normalizeZipPath(_ raw: String) -> String {
        var path = raw
        while path.hasPrefix("./") { path.removeFirst(2) }
        return path
    }

    /// 找出 Ren'Py 的 game 目录前缀。支持：
    ///  assets/x-game/  （某些 APK 给每层路径加了 x- 前缀）
    ///  assets/game/    （标准 Ren'Py APK）
    ///  game/ 或 <任意顶级目录>/game/ （PC zip）
    /// 只接受其下至少含一个 .rpyc / .rpa / .rpymc 的候选项。
    private static func detectRenpyLayout(_ archive: Archive) -> RenpyLayout? {
        detectRenpyPaths(archive.lazy.filter { $0.type != .symlink }.map { $0.path })
    }

    private static func detectRenpyPaths<S: Sequence>(_ paths: S) -> RenpyLayout? where S.Element == String {
        var candidates: [String: (layout: RenpyLayout, score: Int)] = [:]
        var scriptPrefixes = Set<String>()

        for path in paths {
            let p = normalizeZipPath(path)
            let lower = p.lowercased()
            var found: (prefix: String, stripX: Bool, score: Int)? = nil

            if lower.hasPrefix("assets/x-game/") {
                found = ("assets/x-game/", true, 100)
            } else if lower.hasPrefix("assets/game/") {
                found = ("assets/game/", false, 80)
            } else if lower == "game" || lower.hasPrefix("game/") {
                found = ("game/", false, 60)
            } else if let r = p.range(of: "/game/", options: .caseInsensitive) {
                let prefix = String(p[..<r.lowerBound]) + "/game/"
                found = (prefix, false, 40)
            }

            guard let f = found else { continue }
            if candidates[f.prefix] == nil {
                candidates[f.prefix] = (RenpyLayout(prefix: f.prefix, stripX: f.stripX), f.score)
            }
            if lower.hasSuffix(".rpyc") || lower.hasSuffix(".rpy") ||
                lower.hasSuffix(".rpa") || lower.hasSuffix(".rpymc") || lower.hasSuffix(".rpym") {
                scriptPrefixes.insert(f.prefix)
            }
        }

        var best: (layout: RenpyLayout, score: Int)?
        for (key, c) in candidates where scriptPrefixes.contains(key) {
            if best == nil ||
                c.score > best!.score ||
                (c.score == best!.score && c.layout.prefix.count < best!.layout.prefix.count) {
                best = c
            }
        }
        return best?.layout
    }

    /// 把归档条目的路径转换成 game/ 下的相对路径；返回 nil 表示跳过。
    private static func renpyRelativePath(_ raw: String, layout: RenpyLayout) -> String? {
        let p = normalizeZipPath(raw)
        guard p.lowercased().hasPrefix(layout.prefix.lowercased()) else { return nil }
        var rest = String(p.dropFirst(layout.prefix.count))
        if rest.hasSuffix("/") { rest.removeLast() }
        var comps = rest.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if layout.stripX {
            comps = comps.map { $0.hasPrefix("x-") ? String($0.dropFirst(2)) : $0 }
        }
        if comps.contains("..") || comps.contains(".") { return nil }
        let rel = comps.joined(separator: "/")
        if rel.isEmpty { return nil }

        let lower = rel.lowercased()
        let last = (lower as NSString).lastPathComponent
        if lower == "cache" || lower == "saves" || lower.hasPrefix("cache/") || lower.hasPrefix("saves/") {
            return nil
        }
        if last.hasSuffix(".exe") || last.hasSuffix(".dll") || last.hasSuffix(".so") { return nil }
        if lower.contains("chromedriver") || last == "desktop.ini" { return nil }
        return rel
    }

    private static func unzipRenpy(_ archive: Archive, layout: RenpyLayout, to gameDir: URL) throws {
        var createdDirectories = Set<URL>()
        for entry in archive where entry.type != .symlink {
            guard let rel = renpyRelativePath(entry.path, layout: layout) else { continue }
            let out = gameDir.appendingPathComponent(rel)
            if entry.type == .directory {
                if createdDirectories.insert(out).inserted {
                    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                }
                continue
            }
            let parent = out.deletingLastPathComponent()
            if createdDirectories.insert(parent).inserted {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try archive.extract(entry, to: out)
        }
    }

    private static func hasRenpyScripts(_ gameDir: URL) -> Bool {
        if FileManager.default.fileExists(atPath: gameDir.appendingPathComponent("script.rpyc").path) {
            return true
        }
        if let en = FileManager.default.enumerator(at: gameDir, includingPropertiesForKeys: nil) {
            for case let url as URL in en {
                let ext = url.pathExtension.lowercased()
                if ext == "rpyc" || ext == "rpy" || ext == "rpa" || ext == "rpymc" || ext == "rpym" {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - HTML5 引擎识别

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
                guard let values = try? item.resourceValues(forKeys: [.isDirectoryKey]),
                      values.isDirectory == true else { continue }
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
