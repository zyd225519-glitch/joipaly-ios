import Foundation

/// 一个已导入的游戏。
struct Game: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    /// 识别出的引擎：rpgmv / rpgmz / tyrano / html5
    var engine: String
    /// 游戏根目录（Documents/Games/<id>）
    var directory: URL
    /// 相对 game 目录的入口文件路径，如 "www/index.html"
    var entry: String
    var addedAt: Date
    /// 本地 HTTP 服务端口（固定以隔离/保留该游戏的浏览器存档）
    var serverPort: UInt16? = nil

    var engineLabel: String {
        switch engine {
        case "rpgmv": return "RPG Maker MV"
        case "rpgmz": return "RPG Maker MZ"
        case "tyrano": return "TyranoBuilder"
        case "renpy": return "Ren'Py"
        default: return "HTML5"
        }
    }

    /// 入口文件的绝对路径。
    var entryURL: URL {
        directory.appendingPathComponent(entry)
    }

    /// 加载入口时应允许读取的根目录（必须是 entry 所在的目录）。
    var readAccessURL: URL {
        entryURL.deletingLastPathComponent()
    }

    /// 固定端口（21000-38999），同一游戏的 localStorage/IndexedDB 才能跨启动保留。
    var tcpPort: UInt16 {
        if let p = serverPort, p != 0 { return p }
        var h: UInt32 = 2166136261
        for b in id.uuidString.utf8 {
            h = (h ^ UInt32(b)) &* 16777619
        }
        return UInt16(21000 + Int(h % 18000))
    }
}
