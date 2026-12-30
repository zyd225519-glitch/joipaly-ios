import Foundation

/// 导入结果：成功 / 失败原因。
enum ImportError: LocalizedError {
    case unsupportedUnity
    case passwordRequired
    case wrongPassword
    case notAZip(String)
    case unzipFailed(String)
    case noIndexHTML
    case noRenpyGame
    case notEnoughSpace(need: Int64, free: Int64)
    case importInProgress
    case noAvailablePort
    case indexWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedUnity: return "暂时仅支持包含 64 位 UnityPlayer.dll、对应 EXE 和 _Data 目录的 Windows Unity 游戏。"
        case .passwordRequired: return "此压缩包需要解压密码。"
        case .wrongPassword: return "密码不正确或加密数据损坏，请重新输入。"
        case .notAZip(let p): return "不是有效的压缩包：\(p)"
        case .unzipFailed(let m): return "解压失败：\(m)"
        case .noIndexHTML: return "未找到可运行的 HTML5、Ren'Py 或 RPG Maker XP/VX/VX Ace 游戏入口"
        case .noRenpyGame: return "压缩包里有 game/ 目录，但没有找到 Ren'Py 脚本（.rpyc / .rpa）"
        case .notEnoughSpace(let need, let free):
            return String(format: "手机可用空间不足：解压需要约 %.1f GB，当前只有 %.1f GB。请先清理空间再导入。",
                          Double(need) / 1_073_741_824.0, Double(free) / 1_073_741_824.0)
        case .importInProgress: return "正在导入其他游戏，请稍后再试。"
        case .noAvailablePort: return "本地游戏端口已用完。"
        case .indexWriteFailed(let message): return "无法保存游戏库：\(message)"
        }
    }
}

