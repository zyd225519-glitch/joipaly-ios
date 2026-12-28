const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const path = require('node:path');

const source = (name) => fs.readFileSync(path.join(__dirname, '..', 'Sources', name), 'utf8')
  .match(/#"""\s*([\s\S]*?)"""#/)[1];

function testEngine(engine, mode, limit, ttl, edge) {
  let now = 0;
  const intervals = new Map();
  let nextTimer = 0;
  let started = 0;
  let cleared = 0;
  let evicted = 0;
  let collected = 0;
  const logs = [];
  const context = {
    Utils: { RPGMAKER_NAME: engine }, __GAMEBOX_PROFILE__: mode,
    Date: { now: () => now },
    PIXI: {}, document: { createElement() {
      return { getContext() { return { drawImage() {} }; } };
    } },
    webkit: { messageHandlers: { gblog: { postMessage: message => logs.push(message) } } },
    setInterval(fn, delay) { const id = ++nextTimer; intervals.set(id, { fn, delay }); return id; },
    clearInterval(id) { intervals.delete(id); }, setTimeout() {},
    ImageManager: { clear() { cleared++; } },
    ImageCache: { limit: 10000000 },
    Graphics: { _app: { renderer: { textureGC: { run() { collected++; } } } } }
  };
  if (engine === 'MV') context.ImageManager._imageCache = { _truncateCache() { evicted++; } };
  context.window = context;
  const Bitmap = function () { this._loadingState = 'none'; this.listeners = []; };
  Bitmap.prototype.isReady = function () { return this._loadingState === 'loaded'; };
  Bitmap.prototype.isError = function () { return this._loadingState === 'error'; };
  Bitmap.prototype.addLoadListener = function (callback) { this.listeners.push(callback); };
  Bitmap.prototype.decode = function () {
    assert.ok(this._image, 'native decode must wait for request');
  };
  Bitmap.prototype.finish = function () { this._loadingState = 'loaded'; for (const cb of this.listeners) cb(this); };
  const method = engine === 'MV' ? '_requestImage' : '_startLoading';
  Bitmap.prototype[method] = function (url) {
    this._image = {};
    if (engine === 'MV') this._url = url;
    this._loadingState = engine === 'MV' ? 'requesting' : 'loading';
    started++;
  };
  Bitmap.load = function (url) {
    const bitmap = new Bitmap();
    bitmap.nativeConstructed = true;
    bitmap._url = url;
    bitmap[method](url);
    return bitmap;
  };
  Bitmap.prototype._createBaseTexture = function (src) {
    this._baseTexture = { source: src, resolution: 1, update() {
      this.width = src.width / this.resolution;
      this.height = src.height / this.resolution;
    }};
    if (engine === 'MZ') this._baseTexture.setResolution = function (r) { this.resolution = r; this.update(); };
    this._baseTexture.update();
  };
  context.ImageManager.cache = { _defaultTtlSeconds: 200 };
  context.Bitmap = Bitmap;
  vm.createContext(context);
  vm.runInContext(source('PageMemoryTuning.swift'), context);
  const tick = (delay) => {
    for (const timer of [...intervals.values()]) if (timer.delay === delay) timer.fn();
  };
  tick(250);
  tick(300);
  assert.equal(context.ImageManager.cache._defaultTtlSeconds, ttl);
  const pic = new Bitmap();
  pic._image = { width: 4096, height: 2048, naturalWidth: 4096, naturalHeight: 2048 };
  pic._url = 'img/pictures/portrait.png';
  pic._createBaseTexture(pic._image);
  assert.equal(pic._baseTexture.width, 4096);
  assert.equal(pic._baseTexture.height, 2048);
  assert.equal(pic._baseTexture.source.width, edge);
  if (mode === 'original') assert.equal(pic._baseTexture.source, pic._image);
  pic._url = 'img/tilesets/atlas.png';
  pic._createBaseTexture(pic._image);
  assert.equal(pic._baseTexture.source, pic._image);
  const bitmaps = Array.from({ length: 8 }, (_, i) => Bitmap.load('image-' + i));
  assert.equal(started, limit);
  assert.ok(bitmaps.every(bitmap => bitmap.nativeConstructed && !bitmap.isReady()));
  let called = false;
  bitmaps[limit].addLoadListener(() => { called = true; });
  if (engine === 'MV') bitmaps[limit].decode();
  context.__gbTrimMemory(true);
  assert.equal(evicted, 0);
  assert.equal(cleared, 0);
  assert.equal(collected, 1);
  for (let i = 0; i < limit; i++) {
    if (i === 0) bitmaps[i]._loadingState = 'error';
    else bitmaps[i].finish();
    tick(50);
    assert.equal(started, i + 1 === limit ? limit + 1 : limit);
  }
  for (let i = limit; i < 8; i++) {
    bitmaps[i].finish();
    tick(50);
    assert.equal(started, Math.min(8, i + 2));
  }
  assert.equal(called, true);
  assert.equal(cleared, 0);
  assert.equal(evicted, engine === 'MV' ? 1 : 0);
  assert.equal(context.ImageCache.limit, 10000000);
  now = 16000;
  context.__gbTrimMemory(false);
  for (let i = 0; i < 4; i++) Bitmap.load('new-' + i);
  assert.equal(started, 8 + limit);
  assert.ok(logs.some(message => message.includes('engine=' + engine)));
  console.log(engine + ' mode=' + mode + ' passed');
}

for (const engine of ['MV', 'MZ']) {
  testEngine(engine, 'original', 3, 45, 4096);
  testEngine(engine, 'balanced', 2, 30, 2048);
  testEngine(engine, 'minimum', 1, 15, 1024);
}

function testSnapshotRequest() {
  const pending = '__gamebox_pending_snapshot_v1';
  const entries = new Map([[pending, '123']]);
  const context = {
    localStorage: {
      getItem(key) { return entries.get(key) || null; },
      removeItem(key) { entries.delete(key); },
      setItem(key, value) { entries.set(key, value); }
    },
    location: { reload() {} },
    setInterval() { return 1; }, clearInterval() {}
  };
  context.window = context;
  vm.createContext(context);
  vm.runInContext(source('PageSnapshotHistory.swift'), context);
  assert.equal(entries.has(pending), false, 'previous request is consumed on startup');
  context.__gbScheduleSnapshotLoad('456');
  assert.equal(entries.get(pending), '456', 'manual action schedules a new request');
  console.log('snapshot request passed');
}
testSnapshotRequest();

// Parse the injected scripts, including the snapshot and ModManager bridge.
for (const name of ['PageSnapshotHistory.swift', 'ModManagerBridge.swift', 'AssistInput.swift']) {
  new vm.Script(source(name));
  console.log(name + ' syntax passed');
}
