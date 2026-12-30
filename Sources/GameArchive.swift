import Foundation
import ZIPFoundation
import ZipArchive
import PLzmaSDK
import Cunrar

enum GameArchive {
    static let extensions: Set<String> = ["zip", "apk", "7z", "rar"]

    static func requiresAlternateExtraction(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "7z" || ext == "rar" || SSZipArchive.isFilePasswordProtected(atPath: url.path)
    }

    private static func safePath(_ raw: String, in directory: URL) throws -> URL {
        var normalized = raw.replacingOccurrences(of: "\\", with: "/")
        while normalized.hasPrefix("./") { normalized.removeFirst(2) }
        let parts = normalized.split(separator: "/").map(String.init)
        guard !normalized.hasPrefix("/"), !parts.isEmpty,
              !parts.contains(".."), !parts.contains("."),
              !normalized.contains("\0"), !parts[0].contains(":") else {
            throw ImportError.unzipFailed("压缩包内包含不安全的文件路径")
        }
        return directory.appendingPathComponent(parts.joined(separator: "/"))
    }

    private static func checkSpace(_ size: UInt64, in directory: URL) throws {
        let attrs = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        let free = (attrs[.systemFreeSize] as? NSNumber)?.uint64Value ?? 0
        let reserve: UInt64 = 200 * 1024 * 1024
        guard free >= reserve, size <= free - reserve else {
            throw ImportError.notEnoughSpace(need: Int64(clamping: size), free: Int64(clamping: free))
        }
    }

    private static func addSize(_ size: UInt64, to total: inout UInt64) throws {
        let result = total.addingReportingOverflow(size)
        guard !result.overflow else { throw ImportError.unzipFailed("压缩包大小超出限制") }
        total = result.partialValue
    }

    static func extract(_ source: URL, to destination: URL, password: String?) throws {
        switch source.pathExtension.lowercased() {
        case "7z": try extract7z(source, to: destination, password: password)
        case "rar": try extractRAR(source, to: destination, password: password)
        default: try extractZIP(source, to: destination, password: password)
        }
    }

    private static func extractZIP(_ source: URL, to destination: URL, password: String?) throws {
        guard let password, !password.isEmpty else { throw ImportError.passwordRequired }
        let archive = try ZIPFoundation.Archive(url: source, accessMode: .read)
        var size: UInt64 = 0
        for entry in archive {
            guard entry.type != .symlink else {
                throw ImportError.unzipFailed("压缩包内包含符号链接")
            }
            _ = try safePath(entry.path, in: destination)
            try addSize(UInt64(entry.uncompressedSize), to: &size)
        }
        try checkSpace(size, in: destination)
        let result = SSZipArchive.unzipFile(atPath: source.path, toDestination: destination.path,
                                            overwrite: false, password: password,
                                            progressHandler: nil, completionHandler: nil)
        guard result else { throw ImportError.wrongPassword }
    }

    private static func extract7z(_ source: URL, to destination: URL, password: String?) throws {
        let decoder = try PLzmaSDK.Decoder(stream: InStream(path: Path(source.path)), fileType: .sevenZ)
        try decoder.setPassword(password)
        do {
            guard try decoder.open() else { throw ImportError.unzipFailed("无法打开 7Z 压缩包") }
        } catch {
            // Encrypted 7z headers cannot be enumerated before supplying the password.
            throw password == nil ? ImportError.passwordRequired : ImportError.wrongPassword
        }
        let items = try decoder.items()
        var total: UInt64 = 0
        for i in 0..<items.count {
            let item = try items.item(at: i)
            if item.encrypted && password == nil { throw ImportError.passwordRequired }
            _ = try safePath(try item.path().description, in: destination)
            if !item.isDir { try addSize(item.size, to: &total) }
        }
        try checkSpace(total, in: destination)
        let streams = try ItemOutStreamArray()
        let fm = FileManager.default
        for i in 0..<items.count {
            let item = try items.item(at: i)
            let target = try safePath(try item.path().description, in: destination)
            if item.isDir {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try streams.add(item: item, stream: OutStream(path: Path(target.path)))
            }
        }
        do {
            guard try decoder.extract(itemsToStreams: streams) else {
                throw ImportError.unzipFailed("7Z 数据校验失败")
            }
        } catch {
            if password != nil { throw ImportError.wrongPassword }
            throw error
        }
    }

    // UnRAR's test operation streams the decoded bytes to a callback. Write each
    // file ourselves, so archive links and paths cannot change the destination.
    private final class RARWriter {
        let file: FileHandle
        var error: Error?
        var count: UInt64 = 0
        init(_ file: FileHandle) { self.file = file }
    }

    private static func extractRAR(_ source: URL, to destination: URL, password: String?) throws {
        var flags = RAROpenArchiveDataEx()
        flags.OpenMode = UInt32(RAR_OM_EXTRACT)
        let handle = source.path.utf8CString.withUnsafeBufferPointer { buffer in
            flags.ArcName = UnsafeMutablePointer(mutating: buffer.baseAddress)
            return RAROpenArchiveEx(&flags)
        }
        guard let handle else {
            if flags.OpenResult == UInt32(ERAR_MISSING_PASSWORD) { throw ImportError.passwordRequired }
            if flags.OpenResult == UInt32(ERAR_BAD_PASSWORD) { throw ImportError.wrongPassword }
            throw ImportError.notAZip(source.lastPathComponent)
        }
        defer { RARCloseArchive(handle) }
        if flags.Flags & UInt32(ROADF_VOLUME) != 0 {
            throw ImportError.unzipFailed("暂不支持分卷 RAR")
        }
        if flags.Flags & UInt32(ROADF_ENCHEADERS) != 0 && password == nil {
            throw ImportError.passwordRequired
        }
        if let password {
            password.utf8CString.withUnsafeBufferPointer {
                RARSetPassword(handle, UnsafeMutablePointer(mutating: $0.baseAddress))
            }
        }
        func check(_ result: Int32) throws {
            if result == ERAR_SUCCESS { return }
            if result == ERAR_MISSING_PASSWORD { throw ImportError.passwordRequired }
            if result == ERAR_BAD_PASSWORD { throw ImportError.wrongPassword }
            throw ImportError.unzipFailed("RAR 解压错误（\(result)）")
        }
        try check(Int32(flags.OpenResult))
        let fm = FileManager.default
        while true {
            var header = RARHeaderDataEx()
            let status = RARReadHeaderEx(handle, &header)
            if status == ERAR_END_ARCHIVE { break }
            try check(status)
            if header.Flags & UInt32(RHDF_ENCRYPTED) != 0 && password == nil {
                throw ImportError.passwordRequired
            }
            guard header.RedirType == 0 else {
                throw ImportError.unzipFailed("RAR 内包含文件链接")
            }
            let name = withUnsafePointer(to: &header.FileName.0) { String(cString: $0) }
            let target = try safePath(name, in: destination)
            if header.Flags & UInt32(RHDF_DIRECTORY) != 0 {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                try check(RARProcessFile(handle, RAR_SKIP, nil, nil))
                continue
            }
            let size = UInt64(header.UnpSizeHigh) << 32 | UInt64(header.UnpSize)
            try checkSpace(size, in: destination)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !fm.fileExists(atPath: target.path), fm.createFile(atPath: target.path, contents: nil) else {
                throw ImportError.unzipFailed("RAR 文件名称重复或无法创建")
            }
            let writer = RARWriter(try FileHandle(forWritingTo: target))
            let pointer = Unmanaged.passUnretained(writer).toOpaque()
            let callback: UNRARCALLBACK = { message, user, address, length in
                guard message == UCM_PROCESSDATA.rawValue else { return -1 }
                guard let context = UnsafeRawPointer(bitPattern: user),
                      let bytes = UnsafeRawPointer(bitPattern: address), length >= 0 else { return -1 }
                let writer = Unmanaged<RARWriter>.fromOpaque(context).takeUnretainedValue()
                do {
                    try writer.file.write(contentsOf: Data(bytes: bytes, count: length))
                    writer.count += UInt64(length)
                    return 1
                } catch {
                    writer.error = error
                    return -1
                }
            }
            RARSetCallback(handle, callback, Int(bitPattern: pointer))
            let result = RARProcessFile(handle, RAR_TEST, nil, nil)
            RARSetCallback(handle, nil, 0)
            try writer.file.close()
            if let error = writer.error { throw error }
            if result == ERAR_BAD_DATA && header.Flags & UInt32(RHDF_ENCRYPTED) != 0 {
                throw ImportError.wrongPassword
            }
            try check(result)
            guard writer.count == size else { throw ImportError.unzipFailed("RAR 文件长度校验失败") }
        }
    }

    static func filePaths(in root: URL) throws -> [String] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let prefix = canonicalRoot.path + "/"
        var failure: Error?
        guard let entries = FileManager.default.enumerator(at: canonicalRoot, includingPropertiesForKeys: Array(keys),
                                                           options: [], errorHandler: { _, error in
            failure = error
            return false
        }) else { throw ImportError.unzipFailed("无法读取游戏目录") }
        var paths: [String] = []
        for case let url as URL in entries {
            let values = try url.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true else { throw ImportError.unzipFailed("游戏目录包含符号链接") }
            if values.isRegularFile == true {
                let path = url.standardizedFileURL.path
                guard path.hasPrefix(prefix) else { throw ImportError.unzipFailed("游戏目录路径无效") }
                paths.append(String(path.dropFirst(prefix.count)))
            }
        }
        if let failure { throw failure }
        return paths
    }

    static func copyFolder(_ source: URL, to destination: URL) throws {
        let paths = try filePaths(in: source)
        var total: UInt64 = 0
        for path in paths {
            let input = source.appendingPathComponent(path)
            let size = try input.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            try addSize(UInt64(max(0, size)), to: &total)
        }
        try checkSpace(total, in: destination)
        let fm = FileManager.default
        for path in paths {
            let target = try safePath(path, in: destination)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source.appendingPathComponent(path), to: target)
        }
    }
}
