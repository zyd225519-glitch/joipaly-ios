import Foundation
import Network

/// 本地静态文件服务器（只绑定 127.0.0.1），给 WKWebView 提供 http:// 源，
/// 解决 file:// 下 XHR/fetch 被拦、localStorage/IndexedDB 不可持久化的问题。
/// 每个游戏分配固定端口，让浏览器存储按 origin 隔离并跨启动保留。
final class LocalHTTPServer {
    private let root: URL
    private let port: UInt16
    private let modCompat: Bool
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "gamebox.http")
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var stopped = false
    private var fsManifestCache: Data?

    init(root: URL, port: UInt16, modCompat: Bool = false) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        self.port = port
        self.modCompat = modCompat
    }

    func start(completion: @escaping (Result<URL, Error>) -> Void) {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let nwPort = NWEndpoint.Port(rawValue: port)!
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: nwPort)

            let l = try NWListener(using: params)
            self.listener = l

            l.stateUpdateHandler = { [weak self, weak l] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    l?.stateUpdateHandler = nil
                    let url = URL(string: "http://127.0.0.1:\(self.port)/index.html")!
                    completion(.success(url))
                case .failed(let error):
                    l?.stateUpdateHandler = nil
                    completion(.failure(error))
                case .cancelled:
                    l?.stateUpdateHandler = nil
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handle(conn)
            }
            l.start(queue: queue)
        } catch {
            completion(.failure(error))
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [self] in
            stopped = true
            connections.values.forEach { $0.cancel() }
            connections.removeAll()
            fsManifestCache = nil
        }
    }

    // MARK: - 连接处理

    private func handle(_ conn: NWConnection) {
        guard !stopped else {
            conn.cancel()
            return
        }
        let id = ObjectIdentifier(conn)
        connections[id] = conn
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            switch state {
            case .failed, .cancelled:
                conn?.cancel()
                self?.connections.removeValue(forKey: id)
            default:
                break
            }
        }
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self = self, !self.stopped else {
                conn.cancel()
                return
            }
            var buf = buffer
            if let data = data { buf.append(data) }

            if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
                let headData = buf[..<range.lowerBound]
                let head = String(decoding: headData, as: UTF8.self)
                self.respond(conn, headerText: head)
            } else if error == nil, !isComplete, buf.count < 256 * 1024 {
                self.receive(conn, buffer: buf)
            } else {
                conn.cancel()
            }
        }
    }

    private func respond(_ conn: NWConnection, headerText: String) {
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            conn.cancel()
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            conn.cancel()
            return
        }
        let method = String(parts[0])
        let rawPath = String(parts[1])
        guard method == "GET" || method == "HEAD" else {
            send(conn, status: "405 Method Not Allowed", headers: ["Content-Type": "text/plain"],
                 body: Data("Method Not Allowed".utf8), headOnly: false)
            return
        }

        let pathOnly = rawPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "/"
        let decoded = pathOnly.removingPercentEncoding ?? pathOnly
        var rel = decoded.hasPrefix("/") ? String(decoded.dropFirst()) : decoded
        if rel.isEmpty || rel.hasSuffix("/") { rel += "index.html" }

        guard let target = confinedURL(relPath: rel) else {
            send(conn, status: "403 Forbidden", headers: ["Content-Type": "text/plain"],
                 body: Data("Forbidden".utf8), headOnly: method == "HEAD")
            return
        }

        // Mod compatibility mode: serve a browser ModManager and its top-level
        // mod file list, so NW.js mod packs can load in WKWebView without Node.
        if modCompat {
            if rel == "mods/FastCutIns.js", !lines.contains(where: { $0.lowercased().hasPrefix("range:") }),
               let source = try? String(contentsOf: target, encoding: .utf8),
               let patched = FastCutInsCompatibility.patch(source) {
                DebugLog.write("FastCutIns atlas compatibility active")
                send(conn, status: "200 OK",
                     headers: ["Content-Type": "application/javascript; charset=utf-8"],
                     body: Data(patched.utf8), headOnly: method == "HEAD")
                return
            }
            if rel.lowercased().hasSuffix("js/libs/logger.js") {
                send(conn, status: "200 OK",
                     headers: ["Content-Type": "application/javascript; charset=utf-8"],
                     body: Data(LoggerBridge.source.utf8), headOnly: method == "HEAD")
                return
            }
            if (rel.lowercased().hasSuffix("__gamebox/modfiles")) {
                send(conn, status: "200 OK",
                     headers: ["Content-Type": "application/json; charset=utf-8"],
                     body: modFilesJSON(), headOnly: method == "HEAD")
                return
            }
            if rel == "__gamebox/fsmanifest" {
                send(conn, status: "200 OK",
                     headers: ["Content-Type": "application/json; charset=utf-8"],
                     body: fsManifestJSON(), headOnly: method == "HEAD")
                return
            }
            if rel == "__gamebox/fslist" || rel == "__gamebox/fsinfo" {
                let pathParam = URLComponents(string: "http://127.0.0.1" + rawPath)?
                    .queryItems?.first(where: { $0.name == "path" })?.value ?? ""
                let body: Data?
                if rel == "__gamebox/fslist" {
                    body = fsListJSON(relPath: pathParam)
                } else {
                    body = fsInfoJSON(relPath: pathParam)
                }
                if let body = body {
                    send(conn, status: "200 OK",
                         headers: ["Content-Type": "application/json; charset=utf-8"],
                         body: body, headOnly: method == "HEAD")
                } else {
                    send(conn, status: "404 Not Found",
                         headers: ["Content-Type": "application/json; charset=utf-8"],
                         body: Data("null".utf8), headOnly: method == "HEAD")
                }
                return
            }
            if (rel as NSString).lastPathComponent.lowercased() == "modmanager.js" {
                send(conn, status: "200 OK",
                     headers: ["Content-Type": "application/javascript; charset=utf-8"],
                     body: Data(ModManagerBridge.source.utf8), headOnly: method == "HEAD")
                return
            }
        }

        var fileURL = target
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue {
            fileURL = target.appendingPathComponent("index.html")
        }

        // PC-built RPG Maker games often ship only encrypted Ogg (.rpgmvo), while
        // the mobile code path asks for .m4a/.rpgmvm. Serve the existing variant so
        // audio still loads via WebAudio (and Safari 18.4+ can decode Ogg Vorbis).
        if !FileManager.default.fileExists(atPath: fileURL.path),
           let fallback = audioFallbackURL(for: fileURL) {
            fileURL = fallback
        }

        fileURL = fileURL.resolvingSymlinksInPath()
        guard isConfined(fileURL) else {
            send(conn, status: "403 Forbidden", headers: ["Content-Type": "text/plain"],
                 body: Data("Forbidden".utf8), headOnly: method == "HEAD")
            return
        }
        let fileAttrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        guard (fileAttrs?[.type] as? FileAttributeType) == .typeRegular,
              let fileSize = (fileAttrs?[.size] as? NSNumber)?.intValue else {
            if rel.hasPrefix("img/") { DebugLog.write("HTTP 404 image \(rel.prefix(180))") }
            send(conn, status: "404 Not Found", headers: ["Content-Type": "text/plain"],
                 body: Data("Not Found".utf8), headOnly: method == "HEAD")
            return
        }
        let total = max(0, fileSize)
        let mime = contentType(for: fileURL.pathExtension.lowercased())

        // Range 支持（音频/视频拖动、wasm 流式读取会用到）。
        // Large files are streamed in chunks instead of being loaded fully into RAM.
        var streamRange: Range<Int>? = nil
        var status = "200 OK"
        if let rangeLine = lines.first(where: { $0.lowercased().hasPrefix("range:") }) {
            let value = String(rangeLine.dropFirst("range:".count)).trimmingCharacters(in: .whitespaces)
            if value.lowercased().hasPrefix("bytes="), !value.contains(",") {
                guard let parsed = parseRange(value, total: total) else {
                    send(conn, status: "416 Range Not Satisfiable",
                         headers: ["Content-Range": "bytes */\(total)"],
                         body: Data(), headOnly: method == "HEAD")
                    return
                }
                streamRange = parsed
                status = "206 Partial Content"
            }
        }
        // Small assets fit in one bounded response, including after a retry.
        if streamRange == nil, method == "GET", total <= 256 * 1024,
           let data = try? Data(contentsOf: fileURL), data.count == total {
            send(conn, status: status, headers: ["Content-Type": mime], body: data, headOnly: false)
            return
        }
        let range = streamRange ?? 0..<total
        sendFile(conn,
                 fileURL: fileURL,
                 status: status,
                 mime: mime,
                 range: range,
                 total: total,
                 headOnly: method == "HEAD")
    }

    /// Fallback between equivalent audio encodings/extensions when the exact file
    /// requested by the game's mobile code path does not exist.
    private func audioFallbackURL(for url: URL) -> URL? {
        let ext = url.pathExtension.lowercased()
        let candidates: [String]
        switch ext {
        case "m4a":
            candidates = ["ogg", "mp3"]
        case "ogg":
            candidates = ["m4a"]
        case "rpgmvm":
            candidates = ["rpgmvo"]
        case "rpgmvo":
            candidates = ["rpgmvm"]
        default:
            return nil
        }
        let base = url.deletingPathExtension()
        for candidate in candidates {
            let alternative = base.appendingPathExtension(candidate)
            if FileManager.default.fileExists(atPath: alternative.path) {
                return alternative
            }
        }
        return nil
    }

    private func parseRange(_ value: String, total: Int) -> Range<Int>? {
        guard total > 0, value.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = value.dropFirst("bytes=".count)
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            guard let suffix = Int(parts[1]), suffix > 0 else { return nil }
            return (total - min(suffix, total))..<total
        }
        guard let start = Int(parts[0]), start >= 0, start < total else { return nil }
        let end: Int
        if parts[1].isEmpty {
            end = total - 1
        } else {
            guard let requestedEnd = Int(parts[1]) else { return nil }
            end = min(requestedEnd, total - 1)
        }
        guard start <= end else { return nil }
        return start..<(end + 1)
    }

    /// Top-level mods/*.js files, matching the original ModManager detector.
    private func modFilesJSON() -> Data {
        let modsDir = root.appendingPathComponent("mods", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: modsDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return Data("[]".utf8)
        }
        let names = items.compactMap { url -> String? in
            guard url.pathExtension.lowercased() == "js" else { return nil }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { return nil }
            return url.lastPathComponent
        }.sorted()
        return (try? JSONSerialization.data(withJSONObject: names)) ?? Data("[]".utf8)
    }

    /// Flat list of every file under the web root, used by the browser Node fs shim
    /// for existsSync/readdirSync without one synchronous request per path.
    private func fsManifestJSON() -> Data {
        if let cached = fsManifestCache { return cached }
        do {
            let files = try GameFileManifest.collect(root: root)
            guard !files.isEmpty else {
                DebugLog.write("manifest empty; using directory fallback")
                return Data("[]".utf8)
            }
            let data = try JSONSerialization.data(withJSONObject: files)
            DebugLog.write("manifest indexed \(files.count) files")
            fsManifestCache = data
            return data
        } catch {
            DebugLog.write("manifest scan failed: \(error.localizedDescription)")
            return Data("[]".utf8)
        }
    }

    private func confinedURL(relPath: String) -> URL? {
        var rel = relPath
        while rel.hasPrefix("/") { rel.removeFirst() }
        let target = root.appendingPathComponent(rel).standardizedFileURL.resolvingSymlinksInPath()
        return isConfined(target) ? target : nil
    }

    private func isConfined(_ target: URL) -> Bool {
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return target.path == root.path || target.path.hasPrefix(rootPath)
    }

    /// Directory listing fallback for the browser fs shim. This keeps readdir/exists
    /// working even before (or without) the flat file manifest being loaded.
    private func fsListJSON(relPath: String) -> Data? {
        guard let dir = confinedURL(relPath: relPath) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        var files: [String] = []
        var dirs: [String] = []
        for name in names {
            var childIsDir: ObjCBool = false
            let full = dir.appendingPathComponent(name).path
            if FileManager.default.fileExists(atPath: full, isDirectory: &childIsDir) {
                if childIsDir.boolValue { dirs.append(name) } else { files.append(name) }
            }
        }
        return try? JSONSerialization.data(withJSONObject: ["files": files, "dirs": dirs])
    }

    private func fsInfoJSON(relPath: String) -> Data? {
        guard let target = confinedURL(relPath: relPath) else { return nil }
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir)
        return try? JSONSerialization.data(withJSONObject: ["exists": exists, "isDir": exists && isDir.boolValue])
    }

    /// Stream a static file in bounded chunks so a large audio/image/video never
    /// lives fully in GameBox's own RAM. Range requests serve only the requested
    /// bytes (used heavily by WKWebView media playback).
    private func sendFile(_ conn: NWConnection,
                          fileURL: URL,
                          status: String,
                          mime: String,
                          range: Range<Int>,
                          total: Int,
                          headOnly: Bool) {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            send(conn, status: "500 Internal Server Error",
                 headers: ["Content-Type": "text/plain"],
                 body: Data("Internal Server Error".utf8), headOnly: headOnly)
            return
        }

        let bodyLength = max(0, range.upperBound - range.lowerBound)
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Length: \(bodyLength)\r\n"
        head += "Accept-Ranges: bytes\r\n"
        head += "Cache-Control: no-cache\r\n"
        head += "Connection: close\r\n"
        head += "Content-Type: \(mime)\r\n"
        if status == "206 Partial Content" {
            let end = max(range.lowerBound, range.upperBound - 1)
            head += "Content-Range: bytes \(range.lowerBound)-\(end)/\(total)\r\n"
        }
        head += "\r\n"
        let headData = Data(head.utf8)

        if headOnly {
            try? handle.close()
            conn.send(content: headData, completion: .contentProcessed { _ in conn.cancel() })
            return
        }

        var remaining = bodyLength
        let chunkSize = 256 * 1024
        do {
            try handle.seek(toOffset: UInt64(range.lowerBound))
        } catch {
            try? handle.close()
            conn.cancel()
            return
        }

        func sendNextChunk() {
            if remaining <= 0 {
                try? handle.close()
                conn.cancel()
                return
            }
            let data: Data
            do {
                data = try handle.read(upToCount: min(chunkSize, remaining)) ?? Data()
            } catch {
                try? handle.close()
                conn.cancel()
                return
            }
            if data.isEmpty {
                try? handle.close()
                conn.cancel()
                return
            }
            remaining -= data.count
            conn.send(content: data, completion: .contentProcessed { error in
                if error != nil {
                    try? handle.close()
                    conn.cancel()
                } else {
                    sendNextChunk()
                }
            })
        }

        conn.send(content: headData, completion: .contentProcessed { error in
            if error != nil {
                try? handle.close()
                conn.cancel()
            } else {
                sendNextChunk()
            }
        })
    }

    private func send(_ conn: NWConnection, status: String, headers: [String: String], body: Data, headOnly: Bool) {
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Accept-Ranges: bytes\r\n"
        head += "Cache-Control: no-cache\r\n"
        head += "Connection: close\r\n"
        for (k, v) in headers {
            head += "\(k): \(v)\r\n"
        }
        head += "\r\n"

        if body.count <= 256 * 1024 || headOnly {
            var response = Data(head.utf8)
            if !headOnly { response.append(body) }
            conn.send(content: response, contentContext: .finalMessage, isComplete: true,
                      completion: .contentProcessed { error in
                if let error = error { DebugLog.write("HTTP send failed: \(error)") }
                conn.cancel()
            })
            return
        }
        conn.send(content: Data(head.utf8), completion: .contentProcessed { error in
            guard error == nil, !headOnly, !body.isEmpty else {
                conn.cancel()
                return
            }
            conn.send(content: body, completion: .contentProcessed { _ in conn.cancel() })
        })
    }

    private func contentType(for ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "xml": return "application/xml; charset=utf-8"
        case "txt", "md": return "text/plain; charset=utf-8"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "ico": return "image/x-icon"
        case "wasm": return "application/wasm"
        case "ogg", "oga": return "audio/ogg"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "wav": return "audio/wav"
        case "mp4": return "video/mp4"
        case "webm": return "video/webm"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "rpgmvp", "rpgmvo", "rpgmvm", "m4a_", "ogg_": return "application/octet-stream"
        default: return "application/octet-stream"
        }
    }
}
