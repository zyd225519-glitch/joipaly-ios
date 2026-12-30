import Foundation
import Darwin

@main
struct ArchiveImportTest {
    private static let password = "GBfixture42"

    static func main() throws {
        setbuf(stdout, nil)
        let fm = FileManager.default
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        for name in ["aes.zip", "headers.7z", "headers.rar"] {
            print("Testing encrypted archive: \(name)")
            let source = fixtures.appendingPathComponent(name)
            guard GameArchive.requiresAlternateExtraction(source) else {
                fatalError("Encrypted archive not detected: \(name)")
            }
            for value in [nil, "wrong-password"] as [String?] {
                let target = temp.appendingPathComponent(UUID().uuidString)
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                do {
                    try GameArchive.extract(source, to: target, password: value)
                    fatalError("Password rejection failed: \(name)")
                } catch ImportError.passwordRequired {
                    guard value == nil else { fatalError("Expected wrong-password error: \(name)") }
                } catch ImportError.wrongPassword {
                    guard value != nil else { fatalError("Expected password request: \(name)") }
                }
                try fm.removeItem(at: target)
            }
            let target = temp.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            try GameArchive.extract(source, to: target, password: password)
            let content = try String(contentsOf: target.appendingPathComponent("index.html"), encoding: .utf8)
            precondition(content == "<html>GameBox fixture</html>")
            print("Encrypted extraction and retry passed: \(name)")
            let copied = temp.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: copied, withIntermediateDirectories: true)
            try GameArchive.copyFolder(target, to: copied)
            let copiedContent = try String(contentsOf: copied.appendingPathComponent("index.html"), encoding: .utf8)
            precondition(copiedContent == content)
        }
    }
}
