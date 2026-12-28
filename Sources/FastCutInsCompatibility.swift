import Foundation

/// Serve a compatible FastCutIns script without rewriting the imported game.
/// Enable eviction only when every expected integration point is present.
enum FastCutInsCompatibility {
    static func patch(_ source: String) -> String? {
        let changes: [(String, String)] = [
            ("function startLoadingSpriteSheet(spriteSheetPath) {",
             "function startLoadingSpriteSheet(spriteSheetPath) {\n    window.__gbFastAtlas?.touch(spriteSheetPath);"),
            ("function getTexture(resource, name) {",
             "function getTexture(resource, name) {\n    window.__gbFastAtlas?.touch(resource);"),
            ("const actorsTexturesCache = new Map();",
             "const actorsTexturesCache = new Map();\n    window.__gbFastAtlas?.registerCache(actorsTexturesCache);"),
            ("pixi_js__WEBPACK_IMPORTED_MODULE_4__.Assets.load({ src: spriteSheetPath })",
             "(window.__gbFastAtlas ? window.__gbFastAtlas.load(pixi_js__WEBPACK_IMPORTED_MODULE_4__.Assets, spriteSheetPath) : pixi_js__WEBPACK_IMPORTED_MODULE_4__.Assets.load({ src: spriteSheetPath }))")
        ]
        guard changes.allSatisfy({ source.components(separatedBy: $0.0).count == 2 }) else { return nil }
        return changes.reduce(source) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
