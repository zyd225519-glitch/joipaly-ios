import Foundation

enum WindowsProbe: String, CaseIterable, Identifiable {
    case entry, d3d11, unity

    var id: String { rawValue }
    var title: String {
        switch self {
        case .entry: return "1. Windows x64 入口与退出码"
        case .d3d11: return "2. D3D11 连续呈现"
        case .unity: return "3. Unity 场景与触控"
        }
    }

    var executable: String {
        switch self {
        case .entry: return "entry.exe"
        case .d3d11: return "d3d11.exe"
        case .unity: return "15 Puzzle.exe"
        }
    }

    func stageAndLaunch() throws {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let resources = Bundle.main.resourceURL else {
            throw CocoaError(.fileNoSuchFile)
        }
        let source = resources.appendingPathComponent("WindowsProbes").appendingPathComponent(rawValue)
        let prefix = "WindowsDiagnostics/" + rawValue
        let entry = "drive_c/GameBoxGame/" + executable
        let folder = docs.appendingPathComponent(prefix).appendingPathComponent("drive_c/GameBoxGame")
        try fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: folder.appendingPathComponent(executable).path) {
            // Copy the complete payload into a temporary sibling before publishing it.
            let temporary = folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: temporary) }
            try fm.copyItem(at: source, to: temporary)
            guard fm.fileExists(atPath: temporary.appendingPathComponent(executable).path) else {
                throw CocoaError(.fileNoSuchFile)
            }
            try fm.moveItem(at: temporary, to: folder)
        }
        if self == .d3d11 {
            // The probe can already exist in Documents from an older build.
            // Refresh just the executable so the revised teardown is tested.
            let bundled = try Data(contentsOf: source.appendingPathComponent(executable))
            let installed = folder.appendingPathComponent(executable)
            if (try? Data(contentsOf: installed)) != bundled {
                try bundled.write(to: installed, options: .atomic)
            }
        }
        let target = ["prefix": prefix, "entry": entry, "probe": rawValue]
        let data = try JSONSerialization.data(withJSONObject: target)
        try data.write(to: docs.appendingPathComponent("windows_target.json"), options: .atomic)
        try Data("1".utf8).write(to: docs.appendingPathComponent("windows_mode"), options: .atomic)
        fflush(stdout)
        exit(0)
    }
}
