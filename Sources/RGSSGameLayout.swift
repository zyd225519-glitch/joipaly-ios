import Foundation

/// Identifies an RGSS game by its INI scripts entry and actual script data.
struct RGSSGameLayout {
    let entry: String
    let engine: String

    static func detect(in root: URL) -> RGSSGameLayout? {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let files = fm.enumerator(at: root, includingPropertiesForKeys: keys,
                                        options: [.skipsHiddenFiles]) else { return nil }
        var candidates: [URL] = []
        for case let file as URL in files {
            if file.pathExtension.lowercased() != "ini" { continue }
            guard let info = try? file.resourceValues(forKeys: Set(keys)),
                  info.isRegularFile == true, info.isSymbolicLink != true else { continue }
            candidates.append(file)
        }
        candidates.sort {
            let a = $0.pathComponents.count, b = $1.pathComponents.count
            if a != b { return a < b }
            return $0.path < $1.path
        }
        for ini in candidates {
            guard let attrs = try? fm.attributesOfItem(atPath: ini.path),
                  let size = attrs[.size] as? NSNumber, size.intValue <= 65536,
                  let data = try? Data(contentsOf: ini) else { continue }
            // The keys and extensions remain ASCII in localized Windows INI files.
            let text = String(decoding: data, as: UTF8.self)
            var inGame = false
            var scripts: String?
            for line in text.components(separatedBy: .newlines) {
                let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "\u{feff}", with: "")
                if value.hasPrefix("[") { inGame = value.lowercased() == "[game]"; continue }
                guard inGame, let equal = value.firstIndex(of: "="),
                      value[..<equal].trimmingCharacters(in: .whitespaces).lowercased() == "scripts" else { continue }
                scripts = value[value.index(after: equal)...].trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: "\\", with: "/")
            }
            guard let scripts, !scripts.hasPrefix("/"), !scripts.contains(":"),
                  !scripts.split(separator: "/").contains("..") else { continue }
            let ext = (scripts as NSString).pathExtension.lowercased()
            let engine: String
            let archiveExtension: String
            switch ext {
            case "rxdata": engine = "rpgxp"; archiveExtension = "rgssad"
            case "rvdata": engine = "rpgvx"; archiveExtension = "rgss2a"
            case "rvdata2": engine = "rpgvxace"; archiveExtension = "rgss3a"
            default: continue
            }
            let folder = ini.deletingLastPathComponent()
            let scriptURL = folder.appendingPathComponent(scripts)
            let archiveURL = folder.appendingPathComponent(ini.deletingPathExtension().lastPathComponent + "." + archiveExtension)
            guard fm.fileExists(atPath: scriptURL.path) || fm.fileExists(atPath: archiveURL.path) else { continue }
            let prefix = root.standardizedFileURL.path + "/"
            let path = ini.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { continue }
            return RGSSGameLayout(entry: String(path.dropFirst(prefix.count)), engine: engine)
        }
        return nil
    }
}
