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
      var atlasJobs = [];
      var atlasActive = 0;
      var atlasPeak = 0;

      function concurrency() {
        return Date.now() < pressureUntil ? 1 : limit;
      }

      function atlasPath(url) {
        return /(?:^|\/)[^\/]+_fast\/.+\.(?:png|webp|jpe?g)(?:[?#]|$)/i.test(String(url || ''));
      }

      // FastCutIns supplies explicit group loads and its actor texture cache.
      var atlasGroups = new Map(), actorCaches = new Set(), registeredCaches = new WeakSet();
      var spriteRefs = new WeakMap(), spriteOwners = new WeakMap();
      var atlasLoads = 0, atlasEviction = null, nativeSpriteTracking = false;

      function groupTouch(path) {
        var g = atlasGroups.get(path);
        if (g) g.touched = Date.now();
      }

      function trackSprite(sprite, texture) {
        if (typeof WeakRef !== 'function') return;
        var old = spriteOwners.get(sprite);
        if (old) { old.refs.delete(old.ref); spriteOwners.delete(sprite); }
        var base = texture && texture.baseTexture;
        if (!base || !base.resource || !atlasPath(base.resource.src)) return;
        var refs = spriteRefs.get(base);
        if (!refs) { refs = new Set(); spriteRefs.set(base, refs); }
        var ref = new WeakRef(sprite);
        refs.add(ref);
        spriteOwners.set(sprite, {refs: refs, ref: ref});
      }

      function atlasBytes(group) {
        var bytes = 0;
        group.bases.forEach(function (b) {
          bytes += (b.realWidth || b.width || 0) * (b.realHeight || b.height || 0) * 4;
        });
        return bytes;
      }

      function recordGroup(assets, path, sheet) {
        if (!sheet || !sheet.baseTexture || !sheet.textures || !sheet.data) return;
        var linked = sheet.linkedSheets || [];
        var names = sheet.data.meta && sheet.data.meta.related_multi_packs || [];
        if (names.length !== linked.length) return;
        var sheets = [sheet].concat(linked);
        var url = new URL(path, location.href);
        var urls = [url.href].concat(names.map(function (name) { return new URL(name, url).href; }));
        if (!sheets.every(function (s) {
          return s && s.baseTexture && s.baseTexture.resource && atlasPath(s.baseTexture.resource.src) &&
            typeof s.destroy === 'function';
        })) return;
        var loaderRecords = new Map();
        urls.concat(sheets.map(function (s) {
          return new URL(s.baseTexture.resource.src, location.href).href;
        })).forEach(function (u) { loaderRecords.set(u, assets.loader.promiseCache[u]); });
        atlasGroups.set(path, {path: path, assets: assets, sheets: sheets, urls: urls, loaderRecords: loaderRecords,
          bases: new Set(sheets.map(function (s) { return s.baseTexture; })), touched: Date.now()});
      }

      window.__gbFastAtlas = {
        touch: groupTouch,
        registerCache: function (cache) {
          if (!cache || registeredCaches.has(cache) || typeof WeakRef !== 'function') return;
          registeredCaches.add(cache);
          actorCaches.add(new WeakRef(cache));
        },
        load: async function (assets, path) {
          // A group pending unload must finish before any allocator reuses it.
          if (atlasEviction) await atlasEviction;
          atlasLoads++;
          try {
            var sheet = await assets.load({src: path});
            recordGroup(assets, path, sheet);
            groupTouch(path);
            return sheet;
          } finally { atlasLoads--; }
        }
      };

      function hasLiveAtlas(group, sceneBases) {
        for (var base of group.bases) {
          if (sceneBases.has(base)) return true;
          var refs = spriteRefs.get(base);
          if (!refs) continue;
          for (var ref of refs) {
            var sprite = ref.deref();
            if (!sprite || sprite.destroyed || sprite._destroyed ||
                !sprite.texture || sprite.texture.baseTexture !== base) refs.delete(ref);
            else return true;
          }
        }
        return false;
      }

      function pruneAtlasReferences() {
        var seen = new Set(), count = 0, pruned = 0;
        actorCaches.forEach(function (ref) { if (!ref.deref()) actorCaches.delete(ref); });
        atlasGroups.forEach(function (g) {
          g.bases.forEach(function (base) {
            if (seen.has(base)) return;
            seen.add(base);
            var refs = spriteRefs.get(base);
            if (!refs) return;
            refs.forEach(function (ref) {
              var sprite = ref.deref();
              if (!sprite || sprite.destroyed || sprite._destroyed ||
                  !sprite.texture || sprite.texture.baseTexture !== base) {
                refs.delete(ref);
                pruned++;
              } else count++;
            });
          });
        });
        if (pruned) gbLog('atlas sprite refs=' + count + ' staleRemoved=' + pruned);
      }

      function liveSceneBases() {
        var bases = new Set(), seen = new Set(), stack = [];
        if (window.SceneManager) stack.push(SceneManager._scene, SceneManager._nextScene);
        while (stack.length) {
          var node = stack.pop();
          if (!node || seen.has(node)) continue;
          seen.add(node);
          var texture = node._texture;
          if (texture && texture.baseTexture) bases.add(texture.baseTexture);
          if (node.children) node.children.forEach(function (child) { stack.push(child); });
          if (node.mask) stack.push(node.mask);
        }
        return bases;
      }

      // Connected groups must release shared sheets and image sources together.
      function atlasComponents() {
        var components = [];
        atlasGroups.forEach(function (g) {
          var component = {groups:[g], assets:g.assets, sheets:new Set(g.sheets),
            bases:new Set(g.bases), urls:new Set(g.urls), touched:g.touched};
          for (var i=components.length-1; i>=0; i--) {
            var other = components[i];
            if (other.assets !== g.assets) continue;
            if (!Array.from(other.bases).some(function (b) { return component.bases.has(b); }) &&
                !Array.from(other.urls).some(function (u) { return component.urls.has(u); })) continue;
            component.groups.push.apply(component.groups, other.groups);
            other.sheets.forEach(function (v) { component.sheets.add(v); });
            other.bases.forEach(function (v) { component.bases.add(v); });
            other.urls.forEach(function (v) { component.urls.add(v); });
            component.touched = Math.max(component.touched, other.touched);
            components.splice(i,1);
          }
          components.push(component);
        });
        return components;
      }

      var lastAtlasBudgetLog = -Infinity;
      function evictAtlas(group) {
        var assets = group.assets, cache = assets.cache, loader = assets.loader;
        if (!cache._cacheMap || !cache._cache || !loader.promiseCache) return 'cache-metadata';
        var frames = new Set(), owners = new Set(), externalKeys = new Set();
        var retainedBases = new Set(), deleteKeys = [];
        group.sheets.forEach(function (s) {
          Object.values(s.textures).forEach(function (t) { frames.add(t); });
        });
        // An alias may have been replaced by a later load. Remove only entries
        // whose current value belongs to this component.
        group.groups.forEach(function (g) {
          var held = cache._cacheMap.get(g.path);
          if (held && group.sheets.has(cache._cache.get(g.path))) owners.add(held);
        });
        cache._cacheMap.forEach(function (owner, key) {
          if (group.sheets.has(cache._cache.get(key))) owners.add(owner);
        });
        cache._cacheMap.forEach(function (owner) {
          if (!owners.has(owner)) (owner.cacheKeys || []).forEach(function (key) { externalKeys.add(key); });
        });
        var externalSheet = false;
        cache._cache.forEach(function (value, key) {
          if (group.sheets.has(value) || frames.has(value)) {
            if (externalKeys.has(key)) externalSheet = true;
            else deleteKeys.push(key);
          } else if (value && value.baseTexture) retainedBases.add(value.baseTexture);
        });
        if (externalSheet) return 'external-alias';
        for (var g of group.groups) {
          for (var url of g.urls) {
            if (loader.promiseCache[url] && loader.promiseCache[url] !== g.loaderRecords.get(url))
              return 'loader-replaced';
          }
        }
        var imageURLs = [], releasedBytes = 0;
        for (var base of group.bases) {
          if (retainedBases.has(base)) continue;
          var imageURL = new URL(base.resource.src, location.href).href;
          if (!loader.promiseCache[imageURL]) return 'image-loader-missing';
          if (!group.groups.some(function (g) { return g.loaderRecords.get(imageURL) === loader.promiseCache[imageURL]; }))
            return 'image-loader-replaced';
          imageURLs.push(imageURL);
          releasedBytes += (base.realWidth || base.width || 0) * (base.realHeight || base.height || 0) * 4;
        }

        actorCaches.forEach(function (ref) {
          var actorCache = ref.deref();
          if (!actorCache) { actorCaches.delete(ref); return; }
          actorCache.forEach(function (infos, id) {
            if (Array.isArray(infos) && infos.some(function (info) {
              return info && info.texture && group.bases.has(info.texture.baseTexture);
            })) actorCache.delete(id);
          });
        });
        var estimated = atlasBytes(group);
        deleteKeys.forEach(function (key) { cache._cache.delete(key); });
        cache._cacheMap.forEach(function (owner, key) {
          if (owners.has(owner)) cache._cacheMap.delete(key);
        });
        group.urls.forEach(function (url) { delete loader.promiseCache[url]; });
        group.sheets.forEach(function (sheet) { sheet.destroy(false); });
        group.groups.forEach(function (g) { atlasGroups.delete(g.path); });
        return Promise.resolve(loader.unload(Array.from(new Set(imageURLs)))).then(function () {
          gbLog('atlas unloaded pages=' + group.sheets.size + ' imageSources=' +
            imageURLs.length + ' releasedMiB~=' + mib(releasedBytes) + ' groupMiB~=' + mib(estimated) +
            ' jointGroups=' + group.groups.length);
        });
      }

      function trimIdleAtlases(aggressive) {
        if (!nativeSpriteTracking || !actorCaches.size || atlasEviction ||
            atlasActive || atlasJobs.length || atlasLoads || !atlasGroups.size) return;
        if (!window.SceneManager || !SceneManager._scene ||
            (SceneManager.isSceneChanging && SceneManager.isSceneChanging())) return;
        var bases = liveSceneBases(), now = Date.now();
        var components = atlasComponents(), unique = new Set();
        components.forEach(function (g) { g.bases.forEach(function (b) { unique.add(b); }); });
        var bytes = atlasBytes({bases:unique});
        var target = (mode === 'minimum' ? 96 : mode === 'balanced' ? 128 : 192) * 1048576;
        var high = bytes > target * 1.5;
        var pressure = aggressive || bytes > target;
        var age = high ? 8000 : mode === 'minimum' ? 10000 : pressure ? 15000 : 35000;
        var blocked = {}, oldest = components.sort(function (a,b) { return a.touched-b.touched; });
        function block(reason) { blocked[reason] = (blocked[reason] || 0) + 1; }
        for (var group of oldest) {
          if (now - group.touched < age || (!high && bytes <= target && group === oldest[oldest.length-1] && now-group.touched < 90000)) { block('recent'); continue; }
          if (!pressure && now - group.touched < 90000 && bytes <= target) { block('within-budget'); continue; }
          if (hasLiveAtlas(group, bases)) { block(group.groups.length > 1 ? 'shared-live' : 'live'); continue; }
          try {
            var task = evictAtlas(group);
            if (typeof task === 'string') { block(task); continue; }
            atlasEviction = task.catch(function (e) { gbLog('atlas unload failed '+e); })
              .finally(function () { atlasEviction = null; });
            break;
          } catch (e) { block('exception'); gbLog('atlas unload skipped '+e); break; }
        }
        if (now-lastAtlasBudgetLog >= 15000) {
          lastAtlasBudgetLog = now;
          gbLog('atlas budget trackedMiB~='+mib(bytes)+' targetMiB='+mib(target)+
            ' groups='+atlasGroups.size+' components='+components.length+
            ' blocked='+JSON.stringify(blocked));
        }
      }

      setInterval(function () {
        if (!document.hidden) trimIdleAtlases(Date.now() < pressureUntil);
      }, 3000);

      function pumpAtlases() {
        var max = mode === 'original' && Date.now() >= pressureUntil ? 2 : 1;
        while (atlasActive < max && atlasJobs.length) {
          var job = atlasJobs.shift();
          atlasActive++;
          atlasPeak = Math.max(atlasPeak, atlasActive);
          (function (task) {
            Promise.resolve().then(task.run).then(task.resolve, task.reject).finally(function () {
              atlasActive--;
              pumpAtlases();
            });
          })(job);
        }
      }

      function installAtlasHooks() {
        var pixi = window.PIXI;
        if (!pixi || !pixi.Assets || !pixi.Assets.loader) return false;
        var parsers = pixi.Assets.loader.parsers || [];
        var parser = parsers.find(function (p) { return p.name === 'loadTextures'; }) || pixi.loadTextures;
        if (!parser || typeof parser.load !== 'function') return false;
        if (!parser.load.__gbAtlasLimited) {
          var load = parser.load;
          parser.load = function (url) {
            if (!atlasPath(url)) return load.apply(this, arguments);
            var self = this, args = arguments;
            return new Promise(function (resolve, reject) {
              atlasJobs.push({run: function () { return load.apply(self, args); }, resolve: resolve, reject: reject});
              pumpAtlases();
            });
          };
          parser.load.__gbAtlasLimited = true;
          gbLog('atlas decode limit=' + (mode === 'original' ? 2 : 1) + ' mode=' + mode);
        }
        var spriteProto = pixi.Sprite && pixi.Sprite.prototype;
        var textureDesc = spriteProto && Object.getOwnPropertyDescriptor(spriteProto, 'texture');
        if (textureDesc && textureDesc.configurable && textureDesc.set && typeof WeakRef === 'function') {
          if (!textureDesc.set.__gbTrackAtlas) {
            var originalSet = textureDesc.set;
            textureDesc.set = function (texture) {
              originalSet.call(this, texture);
              trackSprite(this, this.texture);
            };
            textureDesc.set.__gbTrackAtlas = true;
            Object.defineProperty(spriteProto, 'texture', textureDesc);
          }
          nativeSpriteTracking = true;
        }
        // FastCutIns names its compositing container with the pose path.
        // Rendering its already loaded child textures directly avoids a second
        // large offscreen copy, with the original atlas dimensions intact.
        var proto = pixi.DisplayObject && pixi.DisplayObject.prototype;
        var desc = proto && Object.getOwnPropertyDescriptor(proto, 'cacheAsBitmap');
        if (desc && desc.configurable && desc.set && !desc.set.__gbAtlasGuard) {
          var set = desc.set;
          desc.set = function (value) {
            if (value && this.children && this.children.length &&
                /(?:^|\/)img\/[^/]+\/[^/]+\/?$/i.test(String(this.name || '')) &&
                this.children.some(function (child) {
                  var b = child.texture && child.texture.baseTexture;
                  return b && b.resource && atlasPath(b.resource.src);
                })) {
              if (this._cacheAsBitmap) set.call(this, false);
              return;
            }
            set.call(this, value);
          };
          desc.set.__gbAtlasGuard = true;
          Object.defineProperty(proto, 'cacheAsBitmap', desc);
        }
        return true;
      }

      function atlasStats() {
        var cache = window.PIXI && PIXI.Assets && PIXI.Assets.cache && PIXI.Assets.cache._cache;
        var bases = new Set(), bytes = 0;
        if (cache && typeof cache.forEach === 'function') cache.forEach(function (value) {
          var base = value && value.baseTexture;
          if (!base || bases.has(base) || !base.resource || !atlasPath(base.resource.src)) return;
          bases.add(base);
          bytes += (base.realWidth || base.width || 0) * (base.realHeight || base.height || 0) * 4;
        });
        return {pages: bases.size, bytes: bytes};
      }

      function trimTemporaryTextures(r, aggressive) {
        var filter = r && r.filter, pool = filter && filter.texturePool;
        // Only returned pool entries may be destroyed, between render calls.
        if (!pool || typeof pool.clear !== 'function' || !filter.defaultFilterStack ||
            filter.defaultFilterStack.length !== 1 ||
            (r.renderTexture && r.renderTexture.current)) return 0;
        var bytes = 0;
        Object.keys(pool.texturePool || {}).forEach(function (key) {
          (pool.texturePool[key] || []).forEach(function (t) {
            var b = t && t.baseTexture;
            if (b) bytes += (b.realWidth || b.width || 0) * (b.realHeight || b.height || 0) * 4;
          });
        });
        if (!bytes || (!aggressive && bytes < 16 * 1048576)) return 0;
        pool.clear(true);
        return bytes;
      }

      var atlasInstallTimer = setInterval(function () {
        if (installAtlasHooks()) clearInterval(atlasInstallTimer);
      }, 250);
      setTimeout(function () { clearInterval(atlasInstallTimer); }, 30000);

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
          var atlas = atlasStats();
          stats.atlasBytes = atlas.bytes;
          stats.atlasPages = atlas.pages;
          var budget = mode === 'minimum' ? 192 : mode === 'balanced' ? 320 : 448;
          if (stats.bytes + stats.gpu + atlas.bytes > budget * 1048576) pressureUntil = now + 15000;
        } catch (e) {}
        pendingTrim = !!(loadQueue.length || loadActive.length);
        var imageCleared = trimImages(underPressure || Date.now() < pressureUntil);
        var textureGC = false;
        try {
          var r = renderer();
          if (r && r.textureGC && typeof r.textureGC.maxIdle === 'number') {
            // PIXI releases idle GPU allocations; decoded source images stay available.
            var idle = mode === 'minimum' || underPressure ? 60 : mode === 'balanced' ? 120 : 180;
            r.textureGC.maxIdle = Math.min(r.textureGC.maxIdle, idle);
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
        try {
          var freed = trimTemporaryTextures(renderer(), mode === 'minimum' || underPressure || now < pressureUntil);
          pruneAtlasReferences();
          trimIdleAtlases(underPressure || now < pressureUntil);
          if (window.__gbMaintainResources) window.__gbMaintainResources(
            !!underPressure || now < pressureUntil, !!(atlasLoads || atlasActive || atlasJobs.length || atlasEviction));
          if (freed) gbLog('temporary pool releasedMiB~=' + mib(freed));
        } catch (e) {}
        if (stats) gbLog('atlas cache pages=' + stats.atlasPages + ' decodedMiB~=' + mib(stats.atlasBytes) +
          ' active=' + atlasActive + ' queued=' + atlasJobs.length + ' peak=' + atlasPeak);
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
        if (changed || Date.now() - lastMaintenance >= (mode === 'minimum' ? 8000 : 15000)) window.__gbTrimMemory(false);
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
