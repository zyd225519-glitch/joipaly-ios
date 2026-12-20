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

    var engineLabel: String {
        switch engine {
        case "rpgmv": return "RPG Maker MV"
        case "rpgmz": return "RPG Maker MZ"
        case "tyrano": return "TyranoBuilder"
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
}
