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
  now += 4100;
  tick(50);
  tick(50);
  assert.equal(started, 9 + limit, 'one spare slot for a stalled queue');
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

async function testFileIndex(hasIndex) {
  const layer = 'mods/ImagePacks/example/img/pose/layer.png';
  const dirs = {
    '': { dirs: ['mods'], files: ['index.html'] },
    mods: { dirs: ['ImagePacks'], files: [] },
    'mods/ImagePacks': { dirs: ['example'], files: [] },
    'mods/ImagePacks/example/img/pose': { dirs: [], files: ['layer.png'] }
  };
  let lookups = 0;
  const context = {
    console, setTimeout, clearTimeout, TextEncoder, TextDecoder,
    fetch: async () => ({ok: true, json: async () => hasIndex ? ['index.html', layer] : []}),
    XMLHttpRequest: class {
      open(method,url) {this.url=url;}
      send() {
        lookups++;
        const rel = decodeURIComponent(this.url.split('path=')[1]);
        this.status=200; this.responseText=JSON.stringify(dirs[rel]);
      }
    }
  };
  context.window=context;
  vm.createContext(context);
  vm.runInContext(source('ModManagerBridge.swift'),context);
  await context.ModManager.loadMods([]);
  const api=context.__GAMEBOX_FS__;
  for (const dir of Object.keys(dirs)) {
    const expected = dirs[dir].dirs.concat(dirs[dir].files).sort();
    assert.deepEqual(Array.from(api.readdirSync(dir||'.')),expected);
    assert.deepEqual(Array.from(api.readdirSync(dir||'.')),expected);
  }
  assert.equal(api.existsSync(layer),true);
  assert.equal(lookups,hasIndex?0:4);
  console.log('manifest populated='+hasIndex+' passed');
}
Promise.all([testFileIndex(true),testFileIndex(false)]).catch(e=>{console.error(e);process.exitCode=1;});

function testMaintenance() {
  let now=0, logs=[], intervals=[], trims=0, gc=0;
  const image={naturalWidth:4096,naturalHeight:4096};
  const bitmap={_image:image,isReady:()=>true};
  Object.defineProperty(bitmap,'_canvas',{get(){throw Error('must not allocate canvas')}});
  const entries = {
    idle:{item:bitmap,ttlSeconds:45},
    reserved:{item:bitmap,ttlSeconds:45,isReserved:true},
    loading:{item:{isReady:()=>false},ttlSeconds:45}
  };
  const cache={_inner:entries,_defaultTtlSeconds:200,delayCheckTTL:100,checkTTL(){trims++;}};
  const textureGC={maxIdle:3600,run(){gc++;}};
  const renderer={textureGC,CONTEXT_UID:1,texture:{managedTextures:[{realWidth:8192,realHeight:8192,_glTextures:{1:{}}}]}};
  const c={Date:{now:()=>now},document:{hidden:false},ImageManager:{cache},Graphics:{_renderer:renderer},SceneManager:{_scene:{}},
    webkit:{messageHandlers:{gblog:{postMessage:s=>logs.push(s)}}},
    setInterval(fn,delay){intervals.push({fn,delay});return intervals.length;},clearInterval(){},setTimeout(){}};
  c.window=c;vm.createContext(c);vm.runInContext(source('PageMemoryTuning.swift'),c);
  const tick=intervals.find(x=>x.delay===5000).fn;
  tick();assert.equal(trims,1);assert.equal(gc,1);
  assert.equal(cache.delayCheckTTL,10);assert.equal(textureGC.maxIdle,180);
  assert.ok(logs.some(s=>s.includes('decodedMiB~=64 gpuMiB~=256 uploaded=1')));
  now=5000;tick();assert.equal(trims,1);
  now=15000;tick();assert.equal(trims,2);
  c.__gbTrimMemory(true);assert.equal(entries.idle.ttlSeconds,15);
  assert.equal(entries.reserved.ttlSeconds,45);assert.equal(entries.loading.ttlSeconds,45);
  assert.equal(textureGC.maxIdle,60);
  c.document.hidden=true;now=40000;tick();assert.equal(trims,3);
  console.log('page maintenance, idle GPU and protected cache entries passed');
}
testMaintenance();

async function testAtlasQueue() {
  const jobs=[], timers=[], logs=[];
  let active=0, peak=0, now=0;
  const parser={name:'loadTextures',load(url){
    if(!url.includes('_fast/'))return Promise.resolve(url);
    active++;peak=Math.max(peak,active);
    return new Promise(resolve=>jobs.push(()=>{active--;resolve(url);}));
  }};
  const base={resource:{src:'img/hero_fast/map/atlas.png'},realWidth:2048,realHeight:2048};
  function DisplayObject(){}
  Object.defineProperty(DisplayObject.prototype,'cacheAsBitmap',{
    configurable:true,get(){return !!this._cacheAsBitmap},set(value){this._cacheAsBitmap=value;}
  });
  let released=0;
  const pool={texturePool:{a:[{baseTexture:{realWidth:2048,realHeight:1024}}]},clear(destroy){assert.equal(destroy,true);this.texturePool={};released++;}};
  const filter={texturePool:pool,defaultFilterStack:[{}]};
  const r={filter,renderTexture:{current:null},textureGC:{run(){}}};
  const c={Date:{now:()=>now},document:{},PIXI:{DisplayObject,Assets:{loader:{parsers:[parser]},cache:{_cache:new Map([['a',{baseTexture:base}],['b',{baseTexture:base}]])}}},Graphics:{_renderer:r},
    ImageManager:{cache:{}},__GAMEBOX_PROFILE__:'minimum',setInterval(f,d){timers.push([f,d]);return timers.length;},clearInterval(){},setTimeout(){},
    webkit:{messageHandlers:{gblog:{postMessage:s=>logs.push(s)}}}};
  c.window=c;vm.createContext(c);vm.runInContext(source('PageMemoryTuning.swift'),c);
  timers.filter(t=>t[1]===250).forEach(t=>t[0]());
  const promises=[1,2,3].map(i=>parser.load('img/hero_fast/map/'+i+'.png'));
  const wait=()=>new Promise(resolve=>setImmediate(resolve));
  await wait();assert.equal(active,1);
  for(let i=0;i<3;i++){jobs.shift()();await wait();}
  await Promise.all(promises);assert.equal(peak,1);
  assert.equal(await parser.load('img/other/a.png'),'img/other/a.png');
  const draw=new DisplayObject();draw.name='img/hero/map';draw.children=[{texture:{baseTexture:base}}];
  draw.cacheAsBitmap=true;assert.equal(draw.cacheAsBitmap,false);
  draw.name='normal';draw.cacheAsBitmap=true;assert.equal(draw.cacheAsBitmap,true);
  filter.defaultFilterStack.push({});c.__gbTrimMemory(true);assert.equal(released,0);
  filter.defaultFilterStack.pop();now=10000;c.__gbTrimMemory(true);assert.equal(released,1);
  assert.ok(logs.some(s=>s.includes('atlas cache pages=1 decodedMiB~=16')));
  assert.ok(logs.some(s=>s.includes('temporary pool releasedMiB~=8')));
  console.log('atlas decode, compositing and idle render target tests passed');
}
testAtlasQueue().catch(e=>{console.error(e);process.exitCode=1;});

function testResourceMaintenance() {
  let now=0, logs=[], removedMeasures=[], removedMarks=[];
  function buffer(playing=false, ready=true) {
    return {_buffer:{length:262144,numberOfChannels:2},_autoPlay:!ready,
      isReady:()=>ready,isPlaying:()=>playing};
  }
  const idle=buffer(), active=buffer(true), pending=buffer(false,false), reserved=buffer();
  const audio={_audioCacheVoice:{idle,active,pending,reserved},_audioCacheSe:{alias:idle},_bgmBuffer:reserved,_seBuffers:[idle,active],
    createBuffer(name,key){return this._audioCacheVoice[key];}};
  const performance={getEntriesByType:()=>[{name:'spritesheet load map.json'},{name:'unrelated'}],
    clearMeasures:name=>removedMeasures.push(name),clearMarks:name=>removedMarks.push(name)};
  const c={Date:{now:()=>now},AudioManager:audio,Bitmap:{_reuseImages:Array(20).fill({})},
    URL:{createObjectURL:()=> 'blob:test',revokeObjectURL(){}},performance,
    setInterval(){return 1;},clearInterval(){},setTimeout(){},
    webkit:{messageHandlers:{gblog:{postMessage:s=>logs.push(s)}}}};
  c.window=c;vm.createContext(c);vm.runInContext(source('PageResourceMaintenance.swift'),c);
  const url=c.URL.createObjectURL({size:1048576});
  c.__gbMaintainResources(false,true);
  assert.equal(c.Bitmap._reuseImages.length,8);
  assert.equal(removedMeasures.length,0);
  assert.ok(logs.some(s=>s.includes('blobURLs=1 blobMiB~=1')));
  now=35000;c.__gbMaintainResources(true,false);
  assert.equal(audio._audioCacheVoice.idle,undefined);
  assert.equal(audio._audioCacheSe.alias,undefined);
  assert.equal(audio._audioCacheVoice.active,active);
  assert.equal(audio._audioCacheVoice.pending,pending);
  assert.equal(audio._audioCacheVoice.reserved,reserved);
  assert.ok(removedMeasures.includes('spritesheet load map.json')&&!removedMeasures.includes('unrelated'));
  assert.ok(removedMarks.includes('load-start-map.json'));
  c.URL.revokeObjectURL(url);now=71000;c.__gbMaintainResources(true,false);
  assert.ok(logs.some(s=>s.includes('blobURLs=0')));
  console.log('resource maintenance protects playing and reserved audio, trims idle cache and measures');
}
testResourceMaintenance();

function testPauseLifecycle() {
  let media={paused:false,pause(){this.paused=true;},play(){this.paused=false;return Promise.resolve();}};
  class Context {
    constructor(){this.state='running';}
    suspend(){this.state='suspended';}
    resume(){this.state='running';}
  }
  const c={AudioContext:Context,document:{querySelectorAll:()=>[media]}};
  c.window=c;vm.createContext(c);vm.runInContext(source('PageLifecycle.swift'),c);
  const audio=new c.AudioContext();
  c.__gbSetPaused(true);c.__gbSetPaused(true);
  assert.equal(audio.state,'suspended');assert.equal(media.paused,true);
  c.__gbSetPaused(false);assert.equal(audio.state,'running');assert.equal(media.paused,false);
  audio.state='closed';assert.equal(c.__gbAudioContextCount(),0);
  console.log('media lifecycle repeated pause/resume passed');
}
testPauseLifecycle();
