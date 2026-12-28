import Foundation

@main
struct ManifestTest {
    static func main() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = tmp.appendingPathComponent("Game #1/www")
        let folder = "mods/ImagePacks/Test Pack/img/测试/"
        try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let paths = ["index.html", folder + "layer%20.png", "mods/.config"]
        for path in paths { try Data().write(to: root.appendingPathComponent(path)) }
        try fm.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: tmp)
        try fm.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: root.appendingPathComponent("index.html"))
        let alias = tmp.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: root)
        for dir in [root, alias.resolvingSymlinksInPath()] {
            let found = try GameFileManifest.collect(root: dir)
            precondition(found.sorted() == paths.sorted(), "Unexpected paths: \(found)")
        }
        print("Game file manifest passed")
        let fixture = """
        function startLoadingSpriteSheet(spriteSheetPath) {
        pixi_js__WEBPACK_IMPORTED_MODULE_4__.Assets.load({ src: spriteSheetPath })
        function getTexture(resource, name) {
        const actorsTexturesCache = new Map();
        """
        let patched = FastCutInsCompatibility.patch(fixture)
        precondition(patched?.contains("__gbFastAtlas.load") == true)
        precondition(patched?.contains("registerCache(actorsTexturesCache)") == true)
        precondition(FastCutInsCompatibility.patch("unknown version") == nil)
        print("FastCutIns compatibility markers passed")
    }
}
