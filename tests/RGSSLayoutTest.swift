import Foundation

@main
struct RGSSLayoutTest {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        for (ext, engine, archiveExt) in [("rxdata", "rpgxp", "rgssad"), ("rvdata", "rpgvx", "rgss2a"), ("rvdata2", "rpgvxace", "rgss3a")] {
            let game = root.appendingPathComponent(engine)
            let nested = game.appendingPathComponent("Example")
            let data = nested.appendingPathComponent("Data")
            try fm.createDirectory(at: data, withIntermediateDirectories: true)
            let ini = "[Game]\nLibrary=RGSS.dll\nScripts=Data\\Scripts.\(ext)\nTitle=Test"
            try ini.write(to: nested.appendingPathComponent("Game.ini"), atomically: true, encoding: .utf8)
            let scripts = data.appendingPathComponent("Scripts.\(ext)")
            try Data([0]).write(to: scripts)
            precondition(RGSSGameLayout.detect(in: game)?.entry == "Example/Game.ini")
            precondition(RGSSGameLayout.detect(in: game)?.engine == engine)
            try fm.removeItem(at: scripts)
            precondition(RGSSGameLayout.detect(in: game) == nil)
            try Data([0]).write(to: nested.appendingPathComponent("Game.\(archiveExt)"))
            precondition(RGSSGameLayout.detect(in: game)?.engine == engine)
        }
        print("RGSS1, RGSS2, RGSS3 import detection passed")
    }
}
