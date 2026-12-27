const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const path = require('node:path');

const source = (name) => fs.readFileSync(path.join(__dirname, '..', 'Sources', name), 'utf8')
  .match(/#"""\s*([\s\S]*?)"""#/)[1];

function testEngine(engine, lowMemory) {
  const intervals = new Map();
  let nextTimer = 0;
  let started = 0;
  let cleared = 0;
  let evicted = 0;
  let collected = 0;
  const logs = [];
  const context = {
    Utils: { RPGMAKER_NAME: engine }, __GAMEBOX_LOW_MEMORY__: lowMemory,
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
  context.Bitmap = Bitmap;
  vm.createContext(context);
  vm.runInContext(source('PageMemoryTuning.swift'), context);
  const tick = (delay) => {
    for (const timer of [...intervals.values()]) if (timer.delay === delay) timer.fn();
  };
  tick(250);
  const limit = lowMemory ? 2 : 4;
  const bitmaps = Array.from({ length: 8 }, (_, i) => Bitmap.load('image-' + i));
  assert.equal(started, limit);
  assert.ok(bitmaps.every(bitmap => bitmap.nativeConstructed && !bitmap.isReady()));
  let called = false;
  bitmaps[limit].addLoadListener(() => { called = true; });
  if (engine === 'MV') bitmaps[limit].decode();
  context.__gbTrimMemory();
  assert.equal(evicted, 0);
  assert.equal(cleared, 0);
  assert.equal(collected, 1);
  bitmaps[0].finish();
  tick(50);
  assert.equal(started, limit + 1);
  bitmaps[limit].finish();
  assert.equal(called, true);
  bitmaps[1]._loadingState = 'error';
  tick(50);
  assert.ok(started >= Math.min(8, limit + 2));
  for (let i = 0; i < 8; i++) { bitmaps[i].finish(); tick(50); }
  assert.equal(started, 8);
  context.__gbTrimMemory();
  assert.equal(cleared, 0);
  assert.equal(evicted, engine === 'MV' ? 1 : 0);
  assert.equal(context.ImageCache.limit, 10000000);
  assert.ok(logs.some(message => message.includes('engine=' + engine)));
  console.log(engine + ' mode=' + (lowMemory ? 'low' : 'normal') + ' passed');
}

for (const engine of ['MV', 'MZ']) {
  testEngine(engine, false);
  testEngine(engine, true);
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
