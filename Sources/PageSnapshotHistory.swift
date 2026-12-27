import Foundation

struct AssistSnapshotInfo: Identifiable, Decodable, Equatable {
    let id: String
    let time: Double
    let mapId: Int?
    let mapName: String?
    let playtime: String?
    let size: Int?
}

/// Rolling local snapshots for RPG Maker MV/MZ. They are manual-recovery only:
/// nothing here restores automatically after a crash or WebContent termination.
/// The top-bar history button asks the native side to schedule a restore, which
/// sets a pending id and reloads the page; the snapshot is then applied once on
/// the fresh page so plugin/module state starts clean.
enum PageSnapshotHistory {
    static let source = #"""
    (function () {
      if (window.__GAMEBOX_SNAPSHOT_HISTORY__) return;
      window.__GAMEBOX_SNAPSHOT_HISTORY__ = true;

      var INDEX_KEY = '__gamebox_snapshot_index_v1';
      var PENDING_KEY = '__gamebox_pending_snapshot_v1';
      var DB_NAME = '__gamebox_snapshot_history_v1';
      var STORE = 'snapshots';
      var MAX_SNAPSHOTS = 10;
      var INTERVAL_MS = 60000;
      var dbPromise = null;
      var restored = false;
      var restoreBusy = false;
      var snapshotBusy = false;
      var lastLogAt = 0;
      var readySince = 0;
      var restoreStartedAt = Date.now();

      function gbLog(message) {
        try {
          if (window.webkit && window.webkit.messageHandlers &&
              window.webkit.messageHandlers.gblog) {
            window.webkit.messageHandlers.gblog.postMessage('snapshots: ' + message);
          }
        } catch (e) {}
      }

      function readIndex() {
        try {
          var raw = localStorage.getItem(INDEX_KEY);
          var list = raw ? JSON.parse(raw) : [];
          if (!Array.isArray(list)) return [];
          return list.filter(function (item) {
            return item && typeof item.id === 'string' && typeof item.time === 'number';
          });
        } catch (e) {
          return [];
        }
      }

      function writeIndex(list) {
        try {
          localStorage.setItem(INDEX_KEY, JSON.stringify(list));
          return true;
        } catch (e) {
          return false;
        }
      }

      function openDB() {
        if (dbPromise) return dbPromise;
        dbPromise = new Promise(function (resolve) {
          try {
            var req = indexedDB.open(DB_NAME, 1);
            req.onupgradeneeded = function () {
              var db = req.result;
              if (!db.objectStoreNames.contains(STORE)) {
                db.createObjectStore(STORE);
              }
            };
            req.onsuccess = function () { resolve(req.result); };
            req.onerror = function () { resolve(null); };
          } catch (e) {
            resolve(null);
          }
        }).then(function (db) {
          if (!db) dbPromise = null;
          return db;
        });
        return dbPromise;
      }

      function putRecord(record, callback) {
        openDB().then(function (db) {
          if (!db) { callback(false); return; }
          try {
            var tx = db.transaction(STORE, 'readwrite');
            tx.objectStore(STORE).put(record, record.id);
            tx.oncomplete = function () { callback(true); };
            tx.onabort = function () { callback(false); };
          } catch (e) {
            callback(false);
          }
        });
      }

      function getRecord(id, callback) {
        openDB().then(function (db) {
          if (!db) { callback(null); return; }
          try {
            var tx = db.transaction(STORE, 'readonly');
            var req = tx.objectStore(STORE).get(id);
            req.onsuccess = function () { callback(req.result || null); };
            req.onerror = function () { callback(null); };
          } catch (e) {
            callback(null);
          }
        });
      }

      function pruneRecords(keepIds) {
        var keep = {};
        for (var i = 0; i < keepIds.length; i++) keep[keepIds[i]] = true;
        openDB().then(function (db) {
          if (!db) return;
          try {
            var tx = db.transaction(STORE, 'readwrite');
            var store = tx.objectStore(STORE);
            var req = store.openCursor();
            req.onsuccess = function () {
              var cursor = req.result;
              if (!cursor) return;
              if (!keep[cursor.key]) cursor.delete();
              cursor.continue();
            };
          } catch (e) {}
        });
      }

      function currentMeta(id, now) {
        var mapId = 0;
        var mapName = '';
        var playtime = '';
        try {
          if (window.$gameMap && typeof $gameMap.mapId === 'function') {
            mapId = $gameMap.mapId() || 0;
          }
          if (window.$dataMap) {
            mapName = String($dataMap.displayName || $dataMap.name || '');
          }
          if (window.$gameSystem && typeof $gameSystem.playtimeText === 'function') {
            playtime = String($gameSystem.playtimeText() || '');
          }
        } catch (e) {}
        return { id: id, time: now, mapId: mapId, mapName: mapName, playtime: playtime, size: 0 };
      }

      function takeSnapshot() {
        try {
          if (snapshotBusy) return false;
          if (!window.DataManager || !window.SceneManager) return false;
          if (!DataManager.isDatabaseLoaded || !DataManager.isDatabaseLoaded()) return false;
          if (!SceneManager._scene) return false;
          var sceneName = SceneManager._scene.constructor ? SceneManager._scene.constructor.name : '';
          if (sceneName !== 'Scene_Map') return false;
          if (window.__gbSnapshotRestoring) return false;
          if (typeof $gameMap === 'undefined' || !$gameMap) return false;
          var mapId = typeof $gameMap.mapId === 'function' ? $gameMap.mapId() : 0;
          if (!mapId) return false;
          if (!window.JsonEx || typeof DataManager.makeSaveContents !== 'function') return false;

          var json = JsonEx.stringify(DataManager.makeSaveContents());
          if (!json) return false;

          var now = Date.now();
          var id = String(now);
          var meta = currentMeta(id, now);
          meta.size = json.length;
          var record = { id: id, time: now, data: json };

          snapshotBusy = true;
          putRecord(record, function (ok) {
            snapshotBusy = false;
            if (!ok) {
              gbLog('save failed');
              return;
            }
            var index = readIndex().filter(function (item) { return item.id !== id; });
            index.unshift(meta);
            index.sort(function (a, b) { return b.time - a.time; });
            var keep = index.slice(0, MAX_SNAPSHOTS);
            if (!writeIndex(keep)) {
              gbLog('index write failed');
              return;
            }
            pruneRecords(keep.map(function (item) { return item.id; }));
            if (now - lastLogAt > 300000) {
              lastLogAt = now;
              gbLog('saved ' + id + ' map=' + meta.mapId + ' count=' + keep.length);
            }
          });
          return true;
        } catch (e) {
          return false;
        }
      }

      // Synchronous metadata for the native top-bar history panel.
      window.__gbSnapshotList = function () {
        return readIndex()
          .sort(function (a, b) { return b.time - a.time; })
          .slice(0, MAX_SNAPSHOTS)
          .map(function (m) {
            return {
              id: String(m.id),
              time: Number(m.time) || 0,
              mapId: Number(m.mapId) || 0,
              mapName: String(m.mapName || ''),
              playtime: String(m.playtime || ''),
              size: Number(m.size) || 0
            };
          });
      };

      function clearPending() {
        try { localStorage.removeItem(PENDING_KEY); } catch (e) {}
      }

      function pendingId() {
        try { return localStorage.getItem(PENDING_KEY); } catch (e) { return null; }
      }

      // Only called after the user picks a row in the native history panel and
      // confirms. Reloading first ensures restore runs on a fresh page state.
      window.__gbScheduleSnapshotLoad = function (id) {
        try {
          localStorage.setItem(PENDING_KEY, String(id));
          location.reload();
        } catch (e) {
          gbLog('schedule load failed');
        }
      };

      function readyToRestore() {
        if (!window.DataManager || !window.SceneManager) return false;
        if (!DataManager.isDatabaseLoaded || !DataManager.isDatabaseLoaded()) return false;
        if (!SceneManager._scene) return false;
        var name = SceneManager._scene.constructor ? SceneManager._scene.constructor.name : '';
        if (!name || name === 'Scene_Boot') return false;
        return name === 'Scene_Title' || name === 'Scene_Map';
      }

      // A manual request is consumed once, before the new page changes game
      // state. A later WebContent crash cannot replay the same snapshot.
      var requestedRestore = pendingId();
      if (requestedRestore) clearPending();

      var restoreTimer = setInterval(function () {
        if (restored) {
          clearInterval(restoreTimer);
          return;
        }
        var id = requestedRestore;
        if (!id) {
          if (Date.now() - restoreStartedAt > 5000) clearInterval(restoreTimer);
          return;
        }
        if (!readyToRestore()) {
          readySince = 0;
          if (Date.now() - restoreStartedAt > 120000) {
            clearPending();
            restored = true;
            clearInterval(restoreTimer);
            gbLog('restore timeout');
          }
          return;
        }
        if (!readySince) readySince = Date.now();
        // Give mods/plugin initialisation a moment after the title/map is ready.
        if (Date.now() - readySince < 1500) return;
        if (restoreBusy) return;
        restoreBusy = true;
        window.__gbSnapshotRestoring = true;
        getRecord(id, function (record) {
          if (!record || !record.data) {
            clearPending();
            restored = true;
            window.__gbSnapshotRestoring = false;
            clearInterval(restoreTimer);
            gbLog('restore missing ' + id);
            return;
          }
          try {
            if (typeof DataManager.createGameObjects !== 'function' ||
                typeof DataManager.extractSaveContents !== 'function' ||
                typeof JsonEx === 'undefined' || !window.Scene_Map) {
              throw new Error('restore unavailable');
            }
            gbLog('restore start ' + id + ' size=' + record.data.length);
            var contents = JsonEx.parse(record.data);
            DataManager.createGameObjects();
            DataManager.extractSaveContents(contents);
            clearPending();
            restored = true;
            window.__gbSnapshotRestoring = false;
            clearInterval(restoreTimer);
            SceneManager.goto(Scene_Map);
            gbLog('restored ' + id);
          } catch (e) {
            clearPending();
            restored = true;
            window.__gbSnapshotRestoring = false;
            clearInterval(restoreTimer);
            gbLog('restore failed ' + String(e && e.message || e));
          }
        });
      }, 250);

      setInterval(function () {
        try {
          if (document.visibilityState === 'hidden') return;
          if (requestedRestore && !restored) return;
          if (localStorage.getItem(PENDING_KEY)) return;
          takeSnapshot();
        } catch (e) {}
      }, INTERVAL_MS);
    })();
    """#
}
