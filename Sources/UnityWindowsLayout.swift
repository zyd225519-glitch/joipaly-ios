import Foundation

/// Recognizes a Windows standalone Unity build from the player, data directory and PE machine.
struct UnityWindowsLayout {
    let entry: String

    static func isCandidate<S: Sequence>(_ paths: S) -> Bool where S.Element == String {
        paths.contains { ($0 as NSString).lastPathComponent.lowercased() == "unityplayer.dll" }
    }

    static func isAMD64PE(_ url: URL, library: Bool) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        do {
            guard let header = try file.read(upToCount: 64), header.count == 64,
                  header[0] == 0x4d, header[1] == 0x5a else { return false }
            let offset = UInt64(header[60]) | UInt64(header[61]) << 8 |
                UInt64(header[62]) << 16 | UInt64(header[63]) << 24
            guard offset >= 64, offset <= 16 * 1024 * 1024 else { return false }
            try file.seek(toOffset: offset)
            guard let pe = try file.read(upToCount: 26), pe.count == 26,
                  Array(pe.prefix(4)) == [0x50, 0x45, 0, 0],
                  pe[4] == 0x64, pe[5] == 0x86,
                  pe[24] == 0x0b, pe[25] == 0x02 else { return false }
            let flags = UInt16(pe[22]) | UInt16(pe[23]) << 8
            return flags & 0x0002 != 0 && (flags & 0x2000 != 0) == library
        } catch { return false }
    }

    static func detect(in root: URL) -> UnityWindowsLayout? {
        let fm = FileManager.default
        let canonical = root.resolvingSymlinksInPath().standardizedFileURL
        let rootComponents = canonical.pathComponents
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let items = fm.enumerator(at: canonical, includingPropertiesForKeys: Array(keys),
                                        options: [.skipsHiddenFiles]) else { return nil }
        var players: [URL] = []
        for case let item as URL in items {
            if item.lastPathComponent.lowercased() == "unityplayer.dll",
               let values = try? item.resourceValues(forKeys: keys),
               values.isRegularFile == true, values.isSymbolicLink != true {
                players.append(item)
            }
        }
        for player in players.sorted(by: { $0.pathComponents.count == $1.pathComponents.count
                                            ? $0.path < $1.path : $0.pathComponents.count < $1.pathComponents.count }) {
            guard isAMD64PE(player, library: true) else { continue }
            let folder = player.deletingLastPathComponent()
            guard let contents = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) else { continue }
            let byName = Dictionary(contents.map { ($0.lastPathComponent.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            for exe in contents.sorted(by: { $0.path < $1.path }) where exe.pathExtension.lowercased() == "exe" {
                let stem = exe.deletingPathExtension().lastPathComponent.lowercased()
                guard let data = byName[stem + "_data"],
                      let exeValues = try? exe.resourceValues(forKeys: keys),
                      let dataValues = try? data.resourceValues(forKeys: keys),
                      exeValues.isRegularFile == true, exeValues.isSymbolicLink != true,
                      dataValues.isDirectory == true, dataValues.isSymbolicLink != true,
                      isAMD64PE(exe, library: false),
                      let resources = try? fm.contentsOfDirectory(atPath: data.path),
                      resources.contains(where: { ["globalgamemanagers", "data.unity3d", "resources.assets"].contains($0.lowercased()) }) else { continue }
                let components = exe.resolvingSymlinksInPath().standardizedFileURL.pathComponents
                guard components.starts(with: rootComponents), components.count > rootComponents.count else { continue }
                return UnityWindowsLayout(entry: components.dropFirst(rootComponents.count).joined(separator: "/"))
            }
        }
        return nil
    }
}
