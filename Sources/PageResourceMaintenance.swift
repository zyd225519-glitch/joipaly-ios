import Foundation

/// Observes completed resource lifetimes and trims optional engine caches.
/// No active or pending audio buffers are destroyed.
enum PageResourceMaintenance {
    static let source = #"""
(function () {
  if (window.__gbMaintainResources) return;
  var audioUse = new WeakMap(), blobs = new Map();
  var lastRun = -Infinity, lastPerf = -Infinity;
  var mode = window.__GAMEBOX_PROFILE__ || 'original';
  function log(s) {
    try { window.webkit.messageHandlers.gblog.postMessage('resources: ' + s); } catch (_) {}
  }
  function mark(buffer) {
    if (buffer && typeof buffer === 'object') audioUse.set(buffer, Date.now());
  }
  var urls = window.URL || window.webkitURL;
  if (urls && typeof urls.createObjectURL === 'function' && typeof urls.revokeObjectURL === 'function') {
    var create = urls.createObjectURL, revoke = urls.revokeObjectURL;
    urls.createObjectURL = function (blob) {
      var url = create.apply(this, arguments);
      if (blob && typeof blob.size === 'number' && blobs.size < 4096) blobs.set(url, blob.size);
      return url;
    };
    urls.revokeObjectURL = function (url) {
      var result = revoke.apply(this, arguments);
      blobs.delete(String(url));
      return result;
    };
  }

  function installAudioHooks() {
    var a = window.AudioManager;
    if (a && typeof a.createBuffer === 'function' && !a.createBuffer.__gbResourceTracked) {
      var create = a.createBuffer;
      var wrapped = function () {
        var result = create.apply(this, arguments);
        mark(result);
        return result;
      };
      wrapped.__gbResourceTracked = true;
      a.createBuffer = wrapped;
    }
    var p = window.WebAudio && WebAudio.prototype;
    if (p && typeof p.play === 'function' && !p.play.__gbResourceTracked) {
      var play = p.play;
      var wrappedPlay = function () {
        mark(this);
        return play.apply(this, arguments);
      };
      wrappedPlay.__gbResourceTracked = true;
      p.play = wrappedPlay;
    }
  }

  function audioBytes(buffer) {
    var data = buffer && buffer._buffer;
    return data && data.length > 0 && data.numberOfChannels > 0 ?
      data.length * data.numberOfChannels * 4 : 0;
  }

  function canEvict(buffer) {
    if (!buffer || typeof buffer.isReady !== 'function' ||
        typeof buffer.isPlaying !== 'function' || buffer._autoPlay ||
        buffer._sourceNode || (buffer._loadListeners && buffer._loadListeners.length)) return false;
    return buffer.isReady() && !buffer.isPlaying();
  }

  function maintainAudio(pressure) {
    var a = window.AudioManager;
    if (!a) return {count:0, bytes:0, dropped:0, droppedBytes:0};
    installAudioHooks();
    var now = Date.now(), protectedBuffers = new Set(), candidates = [], seen = new Set();
    var bytes = 0, count = 0, dropped = 0, droppedBytes = 0;
    // Direct manager references include current BGM and reserved sound effects.
    Object.keys(a).forEach(function (key) {
      if (!/buffer/i.test(key) || /^_audioCache/.test(key)) return;
      var value = a[key];
      if (Array.isArray(value)) {
        value.forEach(function (b) { if (b) protectedBuffers.add(b); });
      } else if (value && typeof value === 'object') protectedBuffers.add(value);
    });
    // Stop tracking finished SE instances after their playback has ended.
    if (Array.isArray(a._seBuffers)) {
      a._seBuffers = a._seBuffers.filter(function (b) {
        if (!canEvict(b)) return true;
        protectedBuffers.delete(b);
        return false;
      });
      // Another array or direct reference may still reserve the same buffer.
      Object.keys(a).forEach(function (key) {
        if (key === '_seBuffers' || !/buffer/i.test(key) || /^_audioCache/.test(key)) return;
        var value = a[key];
        if (Array.isArray(value)) value.forEach(function (b) { if (b) protectedBuffers.add(b); });
        else if (value && typeof value === 'object') protectedBuffers.add(value);
      });
    }

    ['Bgm','Bgs','Me','Se','Voice','Moan','Enemy'].forEach(function (type) {
      var cache = a['_audioCache'+type];
      if (!cache || typeof cache !== 'object') return;
      Object.keys(cache).forEach(function (key) {
        var b = cache[key];
        if (!b || typeof b !== 'object') return;
        if (!seen.has(b)) { seen.add(b); count++; bytes += audioBytes(b); }
        if (!audioUse.has(b)) audioUse.set(b, now);
        if (protectedBuffers.has(b) || !canEvict(b)) { mark(b); return; }
        candidates.push({cache:cache,key:key,buffer:b,at:audioUse.get(b)});
      });
    });
    var budget = (mode === 'minimum' ? 40 : mode === 'balanced' ? 64 : 96) * 1048576;
    var age = pressure ? 30000 : 90000;
    candidates.sort(function (a,b) { return a.at-b.at; });
    var droppedSet = new Set();
    candidates.forEach(function (c) {
      if (now-c.at < age || (!pressure && bytes-droppedBytes <= budget && now-c.at < 180000)) return;
      if (c.cache[c.key] !== c.buffer || !canEvict(c.buffer)) return;
      // Remove the cache owner only. Other components holding this object can
      // still use it, and createBuffer will recreate it on the next request.
      delete c.cache[c.key];
      if (!droppedSet.has(c.buffer)) {
        droppedSet.add(c.buffer); dropped++; droppedBytes += audioBytes(c.buffer);
      }
    });
    protectedBuffers.forEach(function (b) {
      if (!seen.has(b)) { seen.add(b); bytes += audioBytes(b); count++; }
    });
    return {count:count, bytes:bytes, dropped:dropped, droppedBytes:droppedBytes};
  }

  function trimPerformance(atlasBusy) {
    var perf = window.performance;
    if (!perf || !perf.getEntriesByType || !perf.clearMeasures || !perf.clearMarks || atlasBusy) return 0;
    var measures = perf.getEntriesByType('measure'), names = new Set(), marks = new Set();
    measures.forEach(function (entry) {
      var name = entry.name || '';
      if (name.indexOf('spritesheet load ') === 0) {
        var key = name.slice('spritesheet load '.length);
        names.add(name); marks.add('load-start-'+key); marks.add('load-end-'+key);
      } else if (name.indexOf('spritesheet bind ') === 0) {
        var uid = name.slice('spritesheet bind '.length);
        names.add(name); marks.add('bind-start-'+uid); marks.add('bind-end-'+uid);
      }
    });
    names.forEach(function (name) { perf.clearMeasures(name); });
    marks.forEach(function (name) { perf.clearMarks(name); });
    if (names.size) perf.clearMarks('upload-end');
    return measures.filter(function (entry) { return names.has(entry.name); }).length;
  }

  window.__gbMaintainResources = function (pressure, atlasBusy) {
    var now = Date.now();
    if (!pressure && now-lastRun < 15000) return;
    lastRun = now;
    try {
      var audio = maintainAudio(pressure);
      var pool = window.Bitmap && Bitmap._reuseImages;
      var pooled = 0;
      if (Array.isArray(pool) && pool.length > 8) {
        pooled = pool.length-8;
        pool.splice(0, pooled);
      }
      var perf = 0;
      if (now-lastPerf >= 60000 || pressure) {
        perf = trimPerformance(atlasBusy);
        if (!atlasBusy) lastPerf = now;
      }
      var blobBytes = 0;
      blobs.forEach(function (size) { blobBytes += size; });
      var contextCount = window.__gbAudioContextCount ? window.__gbAudioContextCount() : -1;
      var canvasBytes = 0, canvases = 0, pixiBytes = 0, pixiPages = 0;
      if (window.document && document.getElementsByTagName) {
        var all = document.getElementsByTagName('canvas');
        canvases = all.length;
        for (var i=0;i<all.length;i++) canvasBytes += all[i].width * all[i].height * 4;
      }
      var cache = window.PIXI && PIXI.Assets && PIXI.Assets.cache && PIXI.Assets.cache._cache;
      var bases = new Set();
      if (cache && typeof cache.forEach === 'function') cache.forEach(function (item) {
        var b = item && item.baseTexture;
        if (!b || bases.has(b) || !b.resource || /_fast\//i.test(String(b.resource.src || ''))) return;
        bases.add(b);pixiPages++;
        pixiBytes += (b.realWidth || b.width || 0) * (b.realHeight || b.height || 0) * 4;
      });
      log('otherPixiPages='+pixiPages+' otherPixiMiB~='+Math.round(pixiBytes/1048576)+
        ' domCanvases='+canvases+' domCanvasMiB~='+Math.round(canvasBytes/1048576));
      log('audioBuffers='+audio.count+' audioMiB~='+Math.round(audio.bytes/1048576)+
        ' idleBuffersRemoved='+audio.dropped+' idleAudioMiB~='+Math.round(audio.droppedBytes/1048576)+
        ' blobURLs='+blobs.size+' blobMiB~='+Math.round(blobBytes/1048576)+
        ' unusedImages='+pooled+' measuresRemoved='+perf+' audioContexts='+contextCount);
    } catch (e) { log('maintenance failed '+String(e)); }
  };
  // Mods may replace the audio functions during startup; observe their final
  // implementation before the game begins, then recheck during maintenance.
  var timer = setInterval(installAudioHooks, 1000);
  setTimeout(function () { clearInterval(timer); }, 30000);
})();
"""#
}
