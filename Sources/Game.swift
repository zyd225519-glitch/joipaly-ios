import Foundation
import CoreGraphics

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
    /// nil = 自动识别；true/false = 用户手动开关。用于 Karryn's Prison 这类带 ModManager 的 MV 游戏。
    var modCompat: Bool? = nil
    /// 每个游戏独立的辅助浮层开关；nil 表示默认开启。
    var assistKeyboard: Bool? = nil
    var assistWheel: Bool? = nil
    var assistGamepad: Bool? = nil
    var assistDPad: Bool? = nil
    var assistKeysEnabled: Bool? = nil
    var assistOpacity: Double? = nil
    var assistScale: Double? = nil
    var assistKeyCodes: [Int]? = nil

    var engineLabel: String {
        switch engine {
        case "rpgmv": return "RPG Maker MV"
        case "rpgmz": return "RPG Maker MZ"
        case "tyrano": return "TyranoBuilder"
        case "renpy": return "Ren'Py"
        case "rpgxp": return "RPG Maker XP"
        case "rpgvx": return "RPG Maker VX"
        case "rpgvxace": return "RPG Maker VX Ace"
        case "unitywin64": return "Unity（Windows x64）"
        default: return "HTML5"
        }
    }

    var rgssVersion: Int? {
        switch engine {
        case "rpgxp": return 1
        case "rpgvx": return 2
        case "rpgvxace": return 3
        default: return nil
        }
    }

    var isNative: Bool { engine == "renpy" || engine == "unitywin64" || rgssVersion != nil }

    /// 入口文件的绝对路径。
    var entryURL: URL {
        directory.appendingPathComponent(entry)
    }

    /// 加载入口时应允许读取的根目录（必须是 entry 所在的目录）。
    var readAccessURL: URL {
        entryURL.deletingLastPathComponent()
    }

    /// NW.js ModManager + www/mods 目录同时存在。
    var supportsModManager: Bool {
        let base = readAccessURL
        var isDir: ObjCBool = false
        let manager = base.appendingPathComponent("js/modManager.js")
        let mods = base.appendingPathComponent("mods")
        return FileManager.default.fileExists(atPath: manager.path) &&
            FileManager.default.fileExists(atPath: mods.path, isDirectory: &isDir) &&
            isDir.boolValue
    }

    /// 是否使用 GameBox 的浏览器版 ModManager 桥（自动识别或用户覆盖）。
    var usesModCompat: Bool {
        if isNative { return false }
        if let override = modCompat { return override }
        return supportsModManager
    }

    var showsAssistKeyboard: Bool {
        return assistKeyboard ?? true
    }

    var showsAssistWheel: Bool {
        return assistWheel ?? true
    }

    /// 虚拟手柄总开关；兼容 0.2.6 的两个旧开关。
    var showsAssistGamepad: Bool {
        if let value = assistGamepad { return value }
        if assistKeyboard == false && assistWheel == false { return false }
        return true
    }

    var wantsAssistDPad: Bool { assistDPad ?? true }
    var wantsAssistExtraKeys: Bool { assistKeysEnabled ?? true }

    var assistOpacityValue: Double {
        min(0.95, max(0.25, assistOpacity ?? 0.55))
    }

    var assistKeyScale: CGFloat {
        CGFloat(min(1.25, max(0.75, assistScale ?? 1.0)))
    }

    var assistKeyCodeValues: [Int] {
        if let keys = assistKeyCodes, keys.count == 10 {
            return keys
        }
        return AssistKeyCatalog.defaultKeys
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
