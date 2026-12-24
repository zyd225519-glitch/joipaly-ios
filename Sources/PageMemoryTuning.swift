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

      // Called from native when iOS reports memory pressure or the app enters the
      // background. Use the engine's own APIs so active scene objects keep their
      // bitmaps while only cached references and idle GPU textures are released.
      window.__gbTrimMemory = function () {
        var imageCleared = false;
        var textureGC = false;
        try {
          if (window.ImageManager) {
            if (typeof ImageManager.clear === 'function') {
              ImageManager.clear();
              imageCleared = true;
            } else if (ImageManager.cache &&
                       typeof ImageManager.cache.clear === 'function') {
              ImageManager.cache.clear();
              imageCleared = true;
            }
          }
        } catch (e) {}
        try {
          if (window.Graphics && typeof Graphics.callGC === 'function') {
            Graphics.callGC();
            textureGC = true;
          } else if (window.Graphics && Graphics._renderer &&
                     Graphics._renderer.textureGC &&
                     typeof Graphics._renderer.textureGC.run === 'function') {
            Graphics._renderer.textureGC.run();
            textureGC = true;
          }
        } catch (e) {}
        try {
          if (window.webkit && window.webkit.messageHandlers &&
              window.webkit.messageHandlers.gblog) {
            window.webkit.messageHandlers.gblog.postMessage(
              'memory: trim image=' + imageCleared + ' texture=' + textureGC);
          }
        } catch (e) {}
        return imageCleared || textureGC;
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
