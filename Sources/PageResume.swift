import Foundation

/// RPG Maker MV/MZ background-resume support.
///
/// iOS can jetsam the WKWebView WebContent process while GameBox is in the
/// background. Without help, returning reloads the page and restarts the game.
/// This script snapshots the game through the engine's own SaveContents API when
/// GameBox is backgrounded, then after a recovery reload restores the snapshot
/// and jumps straight back into Scene_Map.
///
/// Legacy implementation, not injected by PlayerView since 0.3.3.
/// Automatic snapshot restore was retired for save safety: injecting a
/// SaveContents snapshot into a running modded game can desynchronise plugin
/// state and damage real saves. Kept for reference only.
///
/// The restore is gated by `window.__gbAllowResume`, which native code only sets
/// for a WebContent-termination reload. A fresh game launch clears stale snapshots
/// instead of restoring them.
enum PageResume {
    static let source = #"""
(function () {
  if (window.__GAMEBOX_RESUME__) return;
  window.__GAMEBOX_RESUME__ = true;

  var KEY = '__gamebox_bg_snapshot_v1';
  var DB_NAME = '__gamebox_bg_resume_v1';
  var STORE = 'snapshots';

  var snapshot = null;
  var snapshotLoaded = false;
  var loadingSnapshot = false;
  var restored = false;
  var lastStoredAt = 0;
  var lastLogAt = 0;
  var started = Date.now();

  function gbLog(message) {
    try {
      if (window.webkit && window.webkit.messageHandlers &&
          window.webkit.messageHandlers.gblog) {
        window.webkit.messageHandlers.gblog.postMessage('resume: ' + message);
      }
    } catch (e) {}
  }

  function openDB(cb) {
    try {
      var req = indexedDB.open(DB_NAME, 1);
      req.onupgradeneeded = function () {
        var db = req.result;
        if (!db.objectStoreNames.contains(STORE)) db.createObjectStore(STORE);
      };
      req.onsuccess = function () { cb(req.result); };
      req.onerror = function () { cb(null); };
    } catch (e) {
      cb(null);
    }
  }

  function saveToIDB(snap) {
    openDB(function (db) {
      if (!db) return;
      try {
        var tx = db.transaction(STORE, 'readwrite');
        tx.objectStore(STORE).put(snap, 'current');
        tx.oncomplete = function () { try { db.close(); } catch (e) {} };
        tx.onerror = function () { try { db.close(); } catch (e) {} };
      } catch (e) {
        try { db.close(); } catch (e2) {}
      }
    });
  }

  function readSnapshot(cb) {
    try {
      var raw = localStorage.getItem(KEY);
      if (raw) {
        var local = JSON.parse(raw);
        if (local && local.data) {
          cb(local);
          return;
        }
      }
    } catch (e) {}

    openDB(function (db) {
      if (!db) {
        cb(null);
        return;
      }
      try {
        var tx = db.transaction(STORE, 'readonly');
        var req = tx.objectStore(STORE).get('current');
        req.onsuccess = function () {
          try { db.close(); } catch (e) {}
          cb(req.result || null);
        };
        req.onerror = function () {
          try { db.close(); } catch (e) {}
          cb(null);
        };
      } catch (e) {
        try { db.close(); } catch (e2) {}
        cb(null);
      }
    });
  }

  window.__gbTakeBackgroundSnapshot = function () {
    try {
      var now = Date.now();
      if (now - lastStoredAt < 4000) return true;
      if (!window.DataManager || !window.SceneManager) return false;
      if (!DataManager.isDatabaseLoaded || !DataManager.isDatabaseLoaded()) return false;
      if (!SceneManager._scene) return false;

      var sceneName = SceneManager._scene.constructor ? SceneManager._scene.constructor.name : '';
      if (!sceneName || sceneName === 'Scene_Boot' || sceneName === 'Scene_Title') return false;
      if (typeof $gameMap === 'undefined' || !$gameMap) return false;
      var mapId = typeof $gameMap.mapId === 'function' ? $gameMap.mapId() : 0;
      if (!mapId) return false;
      if (!window.JsonEx || typeof DataManager.makeSaveContents !== 'function') return false;

      var json = JsonEx.stringify(DataManager.makeSaveContents());
      if (!json) return false;

      var snap = { time: now, data: json };
      var stored = false;
      try {
        localStorage.setItem(KEY, JSON.stringify(snap));
        stored = true;
      } catch (e) {}
      if (!stored) saveToIDB(snap);

      lastStoredAt = now;
      if (now - lastLogAt > 60000) {
        lastLogAt = now;
        gbLog('snapshot size=' + json.length + ' store=' + (stored ? 'localStorage' : 'indexedDB'));
      }
      return true;
    } catch (e) {
      return false;
    }
  };

  window.__gbClearBackgroundSnapshot = function () {
    try { localStorage.removeItem(KEY); } catch (e) {}
    try { indexedDB.deleteDatabase(DB_NAME); } catch (e) {}
  };

  function readyToRestore() {
    if (!window.DataManager || !window.SceneManager) return false;
    if (!DataManager.isDatabaseLoaded || !DataManager.isDatabaseLoaded()) return false;
    if (!SceneManager._scene) return false;
    var name = SceneManager._scene.constructor ? SceneManager._scene.constructor.name : '';
    if (!name || name === 'Scene_Boot') return false;
    if (!window.Scene_Map) return false;
    return true;
  }

  function restoreFromSnapshot() {
    if (restored) return true;
    if (!snapshot || !snapshot.data) return false;
    restored = true;
    try {
      if (typeof DataManager.createGameObjects !== 'function' ||
          typeof DataManager.extractSaveContents !== 'function' ||
          typeof JsonEx === 'undefined' || !window.Scene_Map) {
        gbLog('restore unavailable');
        window.__gbClearBackgroundSnapshot();
        return false;
      }
      gbLog('restore start size=' + snapshot.data.length);
      DataManager.createGameObjects();
      DataManager.extractSaveContents(JsonEx.parse(snapshot.data));
      snapshot = null;
      window.__gbClearBackgroundSnapshot();
      SceneManager.goto(Scene_Map);
      gbLog('restored to map');
      return true;
    } catch (e) {
      gbLog('restore failed ' + String(e && e.message || e));
      snapshot = null;
      window.__gbClearBackgroundSnapshot();
      return false;
    }
  }

  function beginLoad() {
    if (snapshotLoaded || loadingSnapshot) return;
    loadingSnapshot = true;
    readSnapshot(function (snap) {
      snapshot = (snap && snap.data) ? snap : null;
      snapshotLoaded = true;
      loadingSnapshot = false;
    });
  }

  var timer = setInterval(function () {
    if (restored) {
      clearInterval(timer);
      return;
    }
    if (!window.__gbAllowResume) {
      // Fresh launches never set this; stop polling after the initial boot window.
      if (Date.now() - started > 20000) clearInterval(timer);
      return;
    }
    if (!snapshotLoaded) {
      beginLoad();
      return;
    }
    if (!snapshot) {
      clearInterval(timer);
      return;
    }
    if (!readyToRestore()) {
      if (Date.now() - started > 180000) clearInterval(timer);
      return;
    }
    if (restoreFromSnapshot()) clearInterval(timer);
  }, 250);

  // Foreground WebContent crashes are possible too (memory pressure from heavy
  // games). Keep a rolling recovery checkpoint while the player is in a map.
  setInterval(function () {
    try {
      if (document.visibilityState !== 'hidden' &&
          typeof window.__gbTakeBackgroundSnapshot === 'function') {
        window.__gbTakeBackgroundSnapshot();
      }
    } catch (e) {}
  }, 20000);

  // Karryn's style of CacheMap keeps loaded images for 200 seconds by default.
  // Shortening the TTL frees unused bitmaps earlier and lowers WebContent memory.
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
  var ttlTimer = setInterval(function () {
    if (tuneImageCacheTTL() || Date.now() - started > 30000) clearInterval(ttlTimer);
  }, 300);
})();
"""#
}
