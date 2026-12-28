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
      var mode = window.__GAMEBOX_PROFILE__ || 'original';
      var limit = mode === 'minimum' ? 1 : mode === 'balanced' ? 2 : 3;
      var edge = mode === 'minimum' ? 1024 : mode === 'balanced' ? 2048 : 0;
      var pressureUntil = 0;
      var pendingTrim = false;

      function concurrency() {
        return Date.now() < pressureUntil ? 1 : limit;
      }

      // Only replace the display texture of static images. Bitmap._image remains
      // available at native dimensions for pixel reads and subsequent edits.
      function installTextureScaling(engine) {
        var create = Bitmap.prototype._createBaseTexture;
        if (!edge || !window.PIXI || typeof create !== 'function' || create.__gbScaled) return;
        function scaled(image) {
          if (!image || image !== this._image || !image.naturalWidth ||
              !/\/?img\/(pictures|titles1|titles2|parallaxes)\/[^?#]+\.(png|jpe?g)([?#]|$)/i.test(this._url || '')) {
            return create.apply(this, arguments);
          }
          var w = image.naturalWidth, h = image.naturalHeight, factor = 1;
          while (Math.max(w, h) / factor > edge && w % (factor * 2) === 0 && h % (factor * 2) === 0) factor *= 2;
          if (factor === 1) return create.apply(this, arguments);
          var canvas, texture;
          try {
            canvas = document.createElement('canvas');
            canvas.width = w / factor;
            canvas.height = h / factor;
            var ctx = canvas.getContext('2d');
            ctx.drawImage(image, 0, 0, canvas.width, canvas.height);
            create.call(this, canvas);
            texture = this._baseTexture;
            if (typeof texture.setResolution === 'function') {
              texture.setResolution(1 / factor);
            } else if (engine === 'MV' && texture.source === canvas) {
              texture.resolution = 1 / factor;
              texture.update();
            }
            if (texture.width === w && texture.height === h &&
                texture.resolution === 1 / factor) return;
          } catch (error) {
            gbLog('texture fallback ' + String(error));
          }
          if (texture && typeof texture.destroy === 'function') texture.destroy();
          if (canvas) canvas.width = canvas.height = 0;
          return create.apply(this, arguments);
        }
        scaled.__gbScaled = true;
        Bitmap.prototype._createBaseTexture = scaled;
      }
      var loadQueue = [];
      var queuedBitmaps = new WeakSet();
      var loadActive = [];
      var loadWatchTimer = null;

      function installBitmapLoadThrottle() {
        if (!window.Bitmap || typeof Bitmap.load !== 'function' || !window.Utils) return false;
        if (Bitmap.load.__gbThrottled) return true;
        var engine = Utils.RPGMAKER_NAME;
        var method = engine === 'MV' ? '_requestImage' : engine === 'MZ' ? '_startLoading' : null;
        if (!method || typeof Bitmap.prototype[method] !== 'function') return false;
        installTextureScaling(engine);
        var originalLoad = Bitmap.load;
        var originalRequest = Bitmap.prototype[method];
        var loadDepth = 0;

        function isDone(bitmap) {
          try {
            return bitmap.isReady() || bitmap.isError();
          } catch (e) {
            return true;
          }
        }

        function start(entry) {
          queuedBitmaps.delete(entry.bitmap);
          entry.at = Date.now();
          loadActive.push(entry);
          try {
            originalRequest.apply(entry.bitmap, entry.args);
          } catch (e) {
            entry.bitmap._loadingState = 'error';
            gbLog('image load failed: ' + String(e));
          }
        }

        function pump() {
          var now = Date.now();
          loadActive = loadActive.filter(function (entry) {
            if (isDone(entry.bitmap)) return false;
            // Release a stalled slot so unrelated assets can still load.
            if (now - entry.at > 30000) {
              gbLog('image load slot timed out ' + String(entry.bitmap._url || '').slice(0,180));
              return false;
            }
            return true;
          });
          // A missing or stalled request must not block every later bitmap.
          // Allow at most one extra slot, only while all normal slots are stalled.
          var slots = concurrency();
          if (loadQueue.length && loadActive.length === slots &&
              loadActive.every(function (entry) { return now - entry.at >= 4000; })) {
            slots++;
          }
          while (loadActive.length < slots && loadQueue.length) {
            start(loadQueue.shift());
          }
          if (loadQueue.length || loadActive.length) {
            if (!loadWatchTimer) loadWatchTimer = setInterval(pump, 50);
          } else if (loadWatchTimer) {
            clearInterval(loadWatchTimer);
            loadWatchTimer = null;
            if (pendingTrim) {
              pendingTrim = false;
              gbLog('deferred trim image=' + trimImages());
            }
          }
        }

        Bitmap.prototype[method] = function () {
          // Preserve native preload, decode and retry behavior. A queued bitmap
          // looks in-flight to engine callers until its original request starts.
          var bitmap = this;
          if (queuedBitmaps.has(bitmap)) return;
          if (!loadDepth || loadActive.some(function (entry) { return entry.bitmap === bitmap; })) {
            return originalRequest.apply(this, arguments);
          }
          var args = Array.prototype.slice.call(arguments);
          if (engine === 'MV') {
            this._url = args[0];
            this._loadingState = 'requesting';
          } else {
            this._loadingState = 'loading';
          }
          queuedBitmaps.add(this);
          loadQueue.push({ bitmap: this, args: args });
          pump();
        };

        if (engine === 'MV' && typeof Bitmap.prototype.decode === 'function') {
          var originalDecode = Bitmap.prototype.decode;
          Bitmap.prototype.decode = function () {
            if (queuedBitmaps.has(this)) {
              this._decodeAfterRequest = true;
              return;
            }
            return originalDecode.apply(this, arguments);
          };
        }

        var wrapped = function () {
          loadDepth++;
          try {
            return originalLoad.apply(this, arguments);
          } finally {
            loadDepth--;
          }
        };
        wrapped.__gbThrottled = true;
        Bitmap.load = wrapped;
        gbLog('image load throttle limit=' + limit + ' engine=' + engine + ' mode=' + mode + ' skipMods=' + !!window.__GAMEBOX_SKIP_MODS__);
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
            var ttl = mode === 'minimum' ? 15 : mode === 'balanced' ? 30 : 45;
            ImageManager.cache._defaultTtlSeconds =
              Math.min(ImageManager.cache._defaultTtlSeconds, ttl);
            return true;
          }
        } catch (e) {}
        return false;
      }

      // Called from native when iOS reports memory pressure or the app enters the
      // background. Use the engine's own APIs so active scene objects keep their
      // bitmaps while only cached references and idle GPU textures are released.
      function trimImages() {
        var imageCleared = false;
        try {
          if (window.ImageManager && !loadQueue.length && !loadActive.length) {
            // MV's eviction routine respects reserved and in-flight images.
            // MZ's clear() destroys bitmaps still used by the current scene.
            var cache = ImageManager._imageCache;
            if (cache && typeof cache._truncateCache === 'function') {
              var previous = window.ImageCache && ImageCache.limit;
              if (typeof previous === 'number') {
                ImageCache.limit = Math.min(previous, mode === 'minimum' ? 1000000 : mode === 'balanced' ? 2000000 : 4000000);
              }
              try {
                cache._truncateCache();
              } finally {
                if (typeof previous === 'number') ImageCache.limit = previous;
              }
              imageCleared = true;
            }
          }
        } catch (e) {}
        return imageCleared;
      }

      window.__gbTrimMemory = function (underPressure) {
        if (underPressure) pressureUntil = Date.now() + 15000;
        pendingTrim = !!(loadQueue.length || loadActive.length);
        var imageCleared = !pendingTrim && trimImages();
        var textureGC = false;
        try {
          if (window.Graphics && typeof Graphics.callGC === 'function') {
            Graphics.callGC();
            textureGC = true;
          } else if (window.Graphics) {
            var renderer = Graphics._renderer || (Graphics._app && Graphics._app.renderer);
            if (renderer && renderer.textureGC && typeof renderer.textureGC.run === 'function') {
              renderer.textureGC.run();
              textureGC = true;
            }
          }
        } catch (e) {}
        gbLog('trim image=' + imageCleared + ' texture=' + textureGC + ' active=' + loadActive.length + ' queued=' + loadQueue.length + ' pending=' + pendingTrim);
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
