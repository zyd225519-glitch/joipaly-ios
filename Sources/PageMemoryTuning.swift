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
      var lastMaintenance = -Infinity;
      var lastSceneName = '';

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
              gbLog('deferred trim image=' + trimImages(Date.now() < pressureUntil));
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
            if (typeof ImageManager.cache.delayCheckTTL === 'number') {
              ImageManager.cache.delayCheckTTL = Math.min(ImageManager.cache.delayCheckTTL, 10);
            }
            return true;
          }
        } catch (e) {}
        return false;
      }

      function renderer() {
        return window.Graphics && (Graphics._renderer || (Graphics._app && Graphics._app.renderer));
      }

      function imageStats() {
        var count = 0, bytes = 0, pending = 0, seen = new Set();
        var im = window.ImageManager;
        var entries = im && ((im.cache && im.cache._inner) || (im._imageCache && im._imageCache._items));
        if (entries) Object.keys(entries).forEach(function (key) {
          var entry = entries[key], bitmap = entry && (entry.item || entry.bitmap);
          if (!bitmap || seen.has(bitmap)) return;
          seen.add(bitmap);
          count++;
          if (typeof bitmap.isReady === 'function' && !bitmap.isReady()) pending++;
          // Inspect existing buffers only: accessing Bitmap.canvas can allocate one.
          var canvasField = Object.getOwnPropertyDescriptor(bitmap, '_canvas');
          var buffers = [bitmap._image, bitmap.__canvas, canvasField && canvasField.value];
          var unique = new Set();
          buffers.forEach(function (buffer) {
            if (!buffer || unique.has(buffer)) return;
            unique.add(buffer);
            bytes += (buffer.naturalWidth || buffer.width || 0) * (buffer.naturalHeight || buffer.height || 0) * 4;
          });
        });
        var r = renderer(), textures = r && r.texture && r.texture.managedTextures;
        var gpu = 0, uploaded = 0;
        if (Array.isArray(textures)) textures.forEach(function (t) {
          if (!t || !t._glTextures || !t._glTextures[r.CONTEXT_UID]) return;
          uploaded++;
          gpu += (t.realWidth || t.width || 0) * (t.realHeight || t.height || 0) * 4;
        });
        return {count: count, pending: pending, bytes: bytes, gpu: gpu, uploaded: uploaded};
      }

      function mib(n) { return Math.round(n / 1048576); }

      // Called from native when iOS reports memory pressure or the app enters the
      // background. Use the engine's own APIs so active scene objects keep their
      // bitmaps while only cached references and idle GPU textures are released.
      function trimImages(underPressure) {
        var imageCleared = false;
        try {
          if (window.ImageManager) {
            // MV's eviction routine respects reserved and in-flight images.
            // MZ's clear() destroys bitmaps still used by the current scene.
            var map = ImageManager.cache;
            if (map && typeof map.checkTTL === 'function' && map._inner) {
              tuneImageCacheTTL();
              var before = Object.keys(map._inner).length;
              // Shorten the TTL only on ready, unreserved entries, then use the
              // engine eviction test. Active sprites retain their own references.
              if (underPressure) Object.keys(map._inner).forEach(function (key) {
                var entry = map._inner[key];
                if (entry && !entry.isReserved && entry.item && entry.item.isReady &&
                    entry.item.isReady() && entry.ttlSeconds > 0) {
                  entry.ttlSeconds = Math.min(entry.ttlSeconds, 15);
                }
              });
              map.checkTTL();
              imageCleared = Object.keys(map._inner).length < before;
            }
            var cache = ImageManager._imageCache;
            if (!loadQueue.length && !loadActive.length && cache && typeof cache._truncateCache === 'function') {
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
        var now = Date.now();
        if (underPressure) pressureUntil = now + 15000;
        if (!underPressure && now - lastMaintenance < 8000) return false;
        lastMaintenance = now;
        var stats;
        try {
          stats = imageStats();
          if (stats.bytes + stats.gpu > 384 * 1048576) pressureUntil = now + 15000;
        } catch (e) {}
        pendingTrim = !!(loadQueue.length || loadActive.length);
        var imageCleared = trimImages(underPressure || Date.now() < pressureUntil);
        var textureGC = false;
        try {
          var r = renderer();
          if (r && r.textureGC && typeof r.textureGC.maxIdle === 'number') {
            // PIXI releases idle GPU allocations; decoded source images stay available.
            r.textureGC.maxIdle = Math.min(r.textureGC.maxIdle, underPressure ? 60 : 180);
          }
          if (window.Graphics && typeof Graphics.callGC === 'function') {
            Graphics.callGC();
            textureGC = true;
          } else if (window.Graphics) {
            if (r && r.textureGC && typeof r.textureGC.run === 'function') {
              r.textureGC.run();
              textureGC = true;
            }
          }
        } catch (e) {}
        if (stats) gbLog('sample cache=' + stats.count + ' waiting=' + stats.pending +
          ' decodedMiB~=' + mib(stats.bytes) + ' gpuMiB~=' + mib(stats.gpu) + ' uploaded=' + stats.uploaded);
        gbLog('trim image=' + imageCleared + ' texture=' + textureGC + ' active=' + loadActive.length + ' queued=' + loadQueue.length + ' pending=' + pendingTrim);
        return imageCleared || textureGC;
      };

      // Page-side maintenance survives SwiftUI appearance/scene lifecycle edge cases.
      setInterval(function () {
        if (document.hidden || !window.Graphics || !window.ImageManager) return;
        var scene = window.SceneManager && SceneManager._scene;
        if (!scene) return;
        var name = scene.constructor && scene.constructor.name || '';
        var changed = name !== lastSceneName;
        lastSceneName = name;
        if (changed || Date.now() - lastMaintenance >= 15000) window.__gbTrimMemory(false);
      }, 5000);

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
