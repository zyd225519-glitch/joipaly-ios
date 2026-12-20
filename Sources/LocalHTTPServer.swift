import Foundation
import Network

/// 本地静态文件服务器（只绑定 127.0.0.1），给 WKWebView 提供 http:// 源，
/// 解决 file:// 下 XHR/fetch 被拦、localStorage/IndexedDB 不可持久化的问题。
/// 每个游戏分配固定端口，让浏览器存储按 origin 隔离并跨启动保留。
final class LocalHTTPServer {
    private let root: URL
    private let port: UInt16
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "gamebox.http")
    private var reported = false

    init(root: URL, port: UInt16) {
        self.root = root.standardizedFileURL
        self.port = port
    }

    func start(completion: @escaping (Result<URL, Error>) -> Void) {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let nwPort = NWEndpoint.Port(rawValue: port)!
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: nwPort)

            let l = try NWListener(using: params)
            self.listener = l

            l.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    if !self.reported {
                        self.reported = true
                        let url = URL(string: "http://127.0.0.1:\(self.port)/index.html")!
                        completion(.success(url))
                    }
                case .failed(let error):
                    if !self.reported {
                        self.reported = true
                        completion(.failure(error))
                    }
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
    }

    // MARK: - 连接处理

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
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

        let target = root.appendingPathComponent(rel).standardizedFileURL
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard target.path == root.path || target.path.hasPrefix(rootPath) else {
            send(conn, status: "403 Forbidden", headers: ["Content-Type": "text/plain"],
                 body: Data("Forbidden".utf8), headOnly: method == "HEAD")
            return
        }

        var fileURL = target
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue {
            fileURL = target.appendingPathComponent("index.html")
        }

        guard let data = try? Data(contentsOf: fileURL) else {
            send(conn, status: "404 Not Found", headers: ["Content-Type": "text/plain"],
                 body: Data("Not Found".utf8), headOnly: method == "HEAD")
            return
        }

        let mime = contentType(for: fileURL.pathExtension.lowercased())
        var status = "200 OK"
        var extra: [String: String] = [:]
        var body = data

        // Range 支持（音频/视频拖动、wasm 流式读取会用到）
        if let rangeLine = lines.first(where: { $0.lowercased().hasPrefix("range:") }) {
            let value = String(rangeLine.dropFirst("range:".count)).trimmingCharacters(in: .whitespaces)
            if let parsed = parseRange(value, total: data.count) {
                body = data.subdata(in: parsed.lowerBound..<parsed.upperBound)
                status = "206 Partial Content"
                extra["Content-Range"] = "bytes \(parsed.lowerBound)-\(parsed.upperBound - 1)/\(data.count)"
            }
        }

        var headers = extra
        headers["Content-Type"] = mime
        send(conn, status: status, headers: headers, body: body, headOnly: method == "HEAD")
    }

    private func parseRange(_ value: String, total: Int) -> Range<Int>? {
        guard value.hasPrefix("bytes=") else { return nil }
        let spec = value.dropFirst("bytes=".count)
        let parts = spec.split(separator: "-")
        guard let first = parts.first.map(String.init), let firstNum = Int(first) else { return nil }
        let start = max(0, min(firstNum, total - 1))
        var end = total - 1
        if parts.count > 1, let e = Int(parts[1]) {
            end = min(e, total - 1)
        }
        guard start <= end else { return nil }
        return start..<(end + 1)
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

        var payload = Data(head.utf8)
        if !headOnly { payload.append(body) }

        conn.send(content: payload, completion: .contentProcessed { _ in
            conn.cancel()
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
