import Foundation

/// Per-page memory helpers. This deliberately does not snapshot or restore game
/// state: injecting a serialized SaveContents back into a running modded game can
/// desynchronise plugin state and damage real saves. It only tunes the engine's
/// image cache TTL and exposes a hook used for iOS memory warnings.
enum PageMemoryTuning {
    static let source = #"""
    (function () {
      if (window.__GAMEBOX_MEMORY_TUNING__) return;
      window.__GAMEBOX_MEMORY_TUNING__ = true;

      var started = Date.now();

      function tuneImageCacheTTL() {
        try {
          if (window.ImageManager && ImageManager.cache &&
              typeof ImageManager.cache._defaultTtlSeconds === 'number') {
            var limit = window.__GAMEBOX_LOW_MEMORY__ ? 30 : 60;
            ImageManager.cache._defaultTtlSeconds =
              Math.min(ImageManager.cache._defaultTtlSeconds, limit);
            return true;
          }
        } catch (e) {}
        return false;
      }

      // Called from native when iOS reports memory pressure. Clearing ImageManager's
      // cache only drops unreferenced bitmaps; images still held by the current scene
      // stay alive and are reloaded lazily when requested again.
      window.__gbTrimMemory = function () {
        try {
          if (window.ImageManager && ImageManager.cache &&
              typeof ImageManager.cache.clear === 'function') {
            ImageManager.cache.clear();
            return true;
          }
        } catch (e) {}
        return false;
      };

      var ttlTimer = setInterval(function () {
        if (tuneImageCacheTTL()) {
          clearInterval(ttlTimer);
          return;
        }
        if (Date.now() - started > 30000) clearInterval(ttlTimer);
      }, 300);
    })();
    """#
}
