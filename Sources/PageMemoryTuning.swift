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

      function gbLog(message) {
        try {
          if (window.webkit && window.webkit.messageHandlers &&
              window.webkit.messageHandlers.gblog) {
            window.webkit.messageHandlers.gblog.postMessage('memory: ' + message);
          }
        } catch (e) {}
      }

      // RPG Maker MV starts every Bitmap.load immediately. Heavy mod packs can
      // queue hundreds of image fetches/decodes at once, creating a large startup
      // peak. Limit concurrent Bitmap loads while keeping the same asynchronous
      // Bitmap API that scripts already listen to.
      var LOAD_LIMIT = window.__GAMEBOX_LOW_MEMORY__ ? 2 : 4;
      var loadQueue = [];
      var loadActive = [];
      var loadWatchTimer = null;

      function installBitmapLoadThrottle() {
        if (!window.Bitmap || typeof Bitmap.load !== 'function') return false;
        if (Bitmap.load.__gbThrottled) return true;
        var originalLoad = Bitmap.load;

        function isDone(bitmap) {
          try {
            return !!bitmap && typeof bitmap.isReady === 'function' &&
              (bitmap.isReady() || bitmap.isError());
          } catch (e) {
            return true;
          }
        }

        function pump() {
          while (loadActive.length < LOAD_LIMIT && loadQueue.length) {
            var bitmap = loadQueue.shift();
            loadActive.push({ bitmap: bitmap, at: Date.now() });
            try {
              bitmap._requestImage(bitmap._url);
            } catch (e) {
              loadActive.pop();
            }
          }
          if (!loadWatchTimer && (loadQueue.length || loadActive.length)) {
            loadWatchTimer = setInterval(function () {
              var now = Date.now();
              loadActive = loadActive.filter(function (entry) {
                return !(isDone(entry.bitmap) || now - entry.at > 15000);
              });
              if (loadQueue.length) {
                pump();
              } else if (!loadActive.length) {
                clearInterval(loadWatchTimer);
                loadWatchTimer = null;
              }
            }, 100);
          }
        }

        var wrapped = function (url) {
          try {
            var bitmap = Object.create(Bitmap.prototype);
            bitmap._defer = true;
            bitmap.initialize();
            bitmap._decodeAfterRequest = true;
            bitmap._url = url;
            bitmap._loadingState = 'pending';
            loadQueue.push(bitmap);
            pump();
            return bitmap;
          } catch (e) {
            return originalLoad.call(Bitmap, url);
          }
        };
        wrapped.__gbThrottled = true;
        Bitmap.load = wrapped;
        gbLog('image load throttle limit=' + LOAD_LIMIT);
        return true;
      }

      var throttleInstallTimer = setInterval(function () {
        if (installBitmapLoadThrottle()) clearInterval(throttleInstallTimer);
      }, 250);
      setTimeout(function () { clearInterval(throttleInstallTimer); }, 30000);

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
        gbLog('trim image=' + imageCleared + ' texture=' + textureGC);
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
