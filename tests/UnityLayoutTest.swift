import Foundation
import Darwin

@main
struct UnityLayoutTest {
    static func main() throws {
        setbuf(stdout, nil)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("Nested/Unity")
        let data = folder.appendingPathComponent("Sample_Data")
        try fm.createDirectory(at: data, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: data.appendingPathComponent("globalgamemanagers"))
        func pe(_ library: Bool, _ amd64: Bool) -> Data {
            var bytes = [UInt8](repeating: 0, count: 128)
            bytes[0] = 0x4d; bytes[1] = 0x5a; bytes[60] = 64
            bytes[64] = 0x50; bytes[65] = 0x45
            bytes[68] = amd64 ? 0x64 : 0x4c; bytes[69] = amd64 ? 0x86 : 0x01
            bytes[86] = 2; bytes[87] = library ? 0x20 : 0
            bytes[88] = 0x0b; bytes[89] = amd64 ? 0x02 : 0x01
            return Data(bytes)
        }
        try pe(true, true).write(to: folder.appendingPathComponent("UnityPlayer.dll"))
        try pe(false, true).write(to: folder.appendingPathComponent("Sample.exe"))
        precondition(UnityWindowsLayout.isAMD64PE(folder.appendingPathComponent("UnityPlayer.dll"), library: true), "x64 DLL header detection")
        precondition(UnityWindowsLayout.isAMD64PE(folder.appendingPathComponent("Sample.exe"), library: false), "x64 EXE header detection")
        let detected = UnityWindowsLayout.detect(in: root)?.entry
        print("Unity fixture entry:", detected ?? "(none)")
        precondition(detected == "Nested/Unity/Sample.exe")
        try pe(false, false).write(to: folder.appendingPathComponent("Sample.exe"))
        precondition(UnityWindowsLayout.detect(in: root) == nil)
        try pe(false, true).write(to: folder.appendingPathComponent("Sample.exe"))
        try Data("not PE".utf8).write(to: folder.appendingPathComponent("UnityPlayer.dll"))
        precondition(UnityWindowsLayout.detect(in: root) == nil)
        print("Unity x64 PE and data layout checks passed")
    }
}
