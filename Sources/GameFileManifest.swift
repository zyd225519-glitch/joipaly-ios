import Foundation

/// Keep relative names from the directory walk. On iOS the same container can
/// have both /var and /private/var URLs. Textual prefix stripping loses files.
enum GameFileManifest {
    static func collect(root: URL) throws -> [String] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var dirs = [(root, "")]
        var files = [String]()
        while let (dir, prefix) = dirs.popLast() {
            try autoreleasepool {
                let children = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))
                for child in children {
                    let values = try child.resourceValues(forKeys: keys)
                    if values.isSymbolicLink == true { continue }
                    let rel = prefix + child.lastPathComponent
                    if values.isDirectory == true {
                        dirs.append((child, rel + "/"))
                    } else if values.isRegularFile == true {
                        files.append(rel)
                    }
                }
            }
        }
        return files
    }
}
