import Foundation

/// Browser-side replacement for the NW.js/Node "ModManager" used by games such as
/// Karryn's Prison. Served by LocalHTTPServer in place of `js/modManager.js` when
/// the per-game Mod compatibility mode is active.
///
/// The game's main.js only relies on two methods:
///   ModManager.getModsList() -> Promise<mod[]>
///   ModManager.loadMods(mods) -> Promise<void>
///
/// Mod declarations are embedded in each top-level `mods/*.js` file inside a
/// `// #MODS TXT LINES:` ... `// #MODS TXT LINES END` comment block. Each line is
/// a JSON object with a name, status and parameters; earlier entries in the same
/// file declare dependencies that must be loaded first. Declared names are also
/// relative paths (for example "CC_Mod/CC_Mod"), so nested mod scripts are loaded
/// through the same HTTP origin.
///
/// Many mods also `require('fs')`/`path`/`process` at load time. After all mod
/// scripts are loaded, this bridge installs a compact read-mostly Node shim
/// backed by the local HTTP server, while forcing RPG Maker's `Utils.isNwjs()`
/// to stay false so the game keeps using browser storage instead of Node fs.
enum ModManagerBridge {
    static let source = #"""
(function () {
  'use strict';
  if (window.__GAMEBOX_MOD_BRIDGE__) return;
  window.__GAMEBOX_MOD_BRIDGE__ = true;

  var stats = { loaded: [], missing: [], errors: [] };
  window.__GAMEBOX_MOD_STATS__ = stats;

  function log() {
    try {
      var args = Array.prototype.slice.call(arguments);
      args.unshift('[GameBox ModLoader]');
      console.info.apply(console, args);
    } catch (e) {}
  }

  var ROOT = '/GameBox/www';

  // ---------------------------------------------------------------------------
  // Small Node-style path module
  // ---------------------------------------------------------------------------
  var path = (function () {
    function normalize(p) {
      p = String(p === undefined || p === null ? '' : p).replace(/\\/g, '/');
      if (!p) return '.';
      var isAbs = p.charAt(0) === '/';
      var trailing = p.length > 1 && p.charAt(p.length - 1) === '/';
      var parts = p.split('/');
      var out = [];
      for (var i = 0; i < parts.length; i++) {
        var part = parts[i];
        if (!part || part === '.') continue;
        if (part === '..') {
          if (out.length && out[out.length - 1] !== '..') out.pop();
          else if (!isAbs) out.push('..');
        } else {
          out.push(part);
        }
      }
      var res = (isAbs ? '/' : '') + out.join('/');
      if (!res) res = isAbs ? '/' : '.';
      if (trailing && res !== '/') res += '/';
      return res;
    }

    function join() {
      var parts = Array.prototype.slice.call(arguments).filter(function (p) {
        return p !== undefined && p !== null && p !== '';
      });
      if (!parts.length) return '.';
      return normalize(parts.join('/'));
    }

    function resolve() {
      var parts = Array.prototype.slice.call(arguments);
      var resolved = '';
      for (var i = parts.length - 1; i >= -1; i--) {
        var part = i >= 0 ? parts[i] : ROOT;
        if (part === undefined || part === null || part === '') continue;
        part = String(part);
        resolved = part + (resolved ? '/' + resolved : '');
        if (part.charAt(0) === '/') break;
      }
      return normalize(resolved);
    }

    function dirname(p) {
      p = normalize(p);
      if (p === '/' || p === '.') return p;
      p = p.replace(/\/+$/, '');
      var i = p.lastIndexOf('/');
      if (i < 0) return '.';
      if (i === 0) return '/';
      return p.slice(0, i);
    }

    function basename(p, ext) {
      p = normalize(p).replace(/\/+$/, '');
      var i = p.lastIndexOf('/');
      var b = i < 0 ? p : p.slice(i + 1);
      if (ext && b.length >= ext.length && b.slice(-ext.length) === ext) {
        b = b.slice(0, -ext.length);
      }
      return b;
    }

    function extname(p) {
      var b = basename(p);
      var i = b.lastIndexOf('.');
      if (i <= 0) return '';
      return b.slice(i);
    }

    function relative(from, to) {
      var f = resolve(from).split('/').filter(Boolean);
      var t = resolve(to).split('/').filter(Boolean);
      var i = 0;
      while (i < f.length && i < t.length && f[i] === t[i]) i++;
      var up = [];
      for (var j = i; j < f.length; j++) up.push('..');
      return up.concat(t.slice(i)).join('/');
    }

    function isAbsolute(p) {
      return typeof p === 'string' && p.charAt(0) === '/';
    }

    function parse(p) {
      p = String(p);
      var root = p.charAt(0) === '/' ? '/' : '';
      var base = basename(p);
      var ext = extname(base);
      var name = ext ? base.slice(0, -ext.length) : base;
      var dir = dirname(p);
      if (dir === '.' && root === '') dir = '';
      return { root: root, dir: dir, base: base, ext: ext, name: name };
    }

    function format(obj) {
      if (!obj || typeof obj !== 'object') return '';
      if (obj.dir) return join(obj.dir, (obj.base || ((obj.name || '') + (obj.ext || ''))));
      return (obj.base || ((obj.name || '') + (obj.ext || '')));
    }

    var obj = {
      sep: '/',
      delimiter: ':',
      normalize: normalize,
      join: join,
      resolve: resolve,
      dirname: dirname,
      basename: basename,
      extname: extname,
      relative: relative,
      isAbsolute: isAbsolute,
      parse: parse,
      format: format
    };
    obj.posix = obj;
    obj.win32 = obj;
    return obj;
  })();

  // ---------------------------------------------------------------------------
  // File manifest + read-mostly fs shim
  // ---------------------------------------------------------------------------
  var fsState = {
    loaded: false,
    indexed: false,
    listed: Object.create(null),
    files: Object.create(null),
    dirs: Object.create(null),
    children: Object.create(null),
    written: Object.create(null)
  };
  fsState.dirs[''] = true;
  fsState.children[''] = Object.create(null);

  function childrenOf(dir) {
    if (!fsState.children[dir]) fsState.children[dir] = Object.create(null);
    return fsState.children[dir];
  }

  function ensureDirs(rel) {
    if (!rel || fsState.dirs[rel]) return;
    var parts = rel.split('/').filter(Boolean);
    var parent = '';
    for (var i = 0; i < parts.length; i++) {
      var name = parts[i];
      var full = parent ? parent + '/' + name : name;
      childrenOf(parent)[name] = 'dir';
      fsState.dirs[full] = true;
      childrenOf(full);
      parent = full;
    }
  }

  function addFile(rel) {
    rel = String(rel).replace(/^\/+|\/+$/g, '');
    if (!rel) return;
    var i = rel.lastIndexOf('/');
    var parent = i >= 0 ? rel.slice(0, i) : '';
    ensureDirs(parent);
    childrenOf(parent)[rel.slice(i + 1)] = 'file';
    fsState.files[rel] = true;
  }

  function removePath(rel) {
    var i = rel.lastIndexOf('/');
    var parent = i >= 0 ? rel.slice(0, i) : '';
    if (fsState.children[parent]) delete fsState.children[parent][rel.slice(i + 1)];
    delete fsState.files[rel];
    delete fsState.dirs[rel];
    delete fsState.written[rel];
  }

  function buildFS(list) {
    fsState.files = Object.create(null);
    fsState.dirs = Object.create(null);
    fsState.children = Object.create(null);
    fsState.dirs[''] = true;
    fsState.children[''] = Object.create(null);
    if (!Array.isArray(list)) return;
    for (var i = 0; i < list.length; i++) {
      var rel = String(list[i]).replace(/^\/+|\/+$/g, '');
      if (rel) addFile(rel);
    }
  }

  function ensureFS() {
    if (ensureFS.promise) return ensureFS.promise;
    ensureFS.promise = fetch('__gamebox/fsmanifest', { cache: 'no-store' })
      .then(function (r) {
        if (!r.ok) throw new Error('HTTP ' + r.status + ' for __gamebox/fsmanifest');
        return r.json();
      })
      .then(function (list) {
        if (!Array.isArray(list) || !list.length) throw new Error('empty file index');
        buildFS(list);
        fsState.indexed = true;
        fsState.loaded = true;
        log('file manifest loaded', list.length, 'files');
      })
      .catch(function (e) {
        stats.errors.push('fsmanifest: ' + String(e));
        fsState.loaded = true;
        log('file manifest failed; using per-path fallback', String(e));
      });
    return ensureFS.promise;
  }

  function xhrJSON(url) {
    try {
      var xhr = new XMLHttpRequest();
      xhr.open('GET', url, false);
      xhr.send(null);
      if (xhr.status !== 200) return null;
      return JSON.parse(xhr.responseText);
    } catch (e) {
      return null;
    }
  }

  function relQuery(rel) {
    return String(rel).split('/').map(function (part) {
      return encodeURIComponent(part);
    }).join('/');
  }

  function rememberInfo(rel, info) {
    if (!info || !info.exists) return false;
    if (info.isDir) {
      ensureDirs(rel);
      fsState.dirs[rel] = true;
    } else {
      addFile(rel);
    }
    return true;
  }

  function syncInfo(rel) {
    var info = xhrJSON('__gamebox/fsinfo?path=' + relQuery(rel));
    return rememberInfo(rel, info);
  }

  function syncListing(rel) {
    var data = xhrJSON('__gamebox/fslist?path=' + relQuery(rel));
    if (!data) return false;
    ensureDirs(rel);
    fsState.dirs[rel] = true;
    fsState.listed[rel] = true;
    var kids = childrenOf(rel);
    var i, name, child;
    for (i = 0; i < (data.dirs || []).length; i++) {
      name = data.dirs[i];
      kids[name] = 'dir';
      child = rel ? rel + '/' + name : name;
      fsState.dirs[child] = true;
      childrenOf(child);
    }
    for (i = 0; i < (data.files || []).length; i++) {
      name = data.files[i];
      kids[name] = 'file';
      child = rel ? rel + '/' + name : name;
      fsState.files[child] = true;
    }
    return true;
  }

  function relFromNode(p) {
    if (p === undefined || p === null) return null;
    var s = String(p).replace(/\\/g, '/');
    if (!s) return null;
    if (s.charAt(0) === '/') {
      s = path.normalize(s);
    } else {
      s = path.join(ROOT, s);
    }
    if (s === ROOT) return '';
    if (s.indexOf(ROOT + '/') === 0) return s.slice(ROOT.length + 1);
    // Some mods use web-root paths such as "/mods/W.E.T.js".
    var alt = s.replace(/^\/+/, '');
    if (fsState.files[alt] || fsState.dirs[alt]) return alt;
    return null;
  }

  function urlForRel(rel) {
    return '/' + String(rel).split('/').map(function (part) {
      return encodeURIComponent(part);
    }).join('/');
  }

  function makeError(code, p) {
    var e = new Error(code + ": no such file or directory, '" + p + "'");
    e.code = code;
    return e;
  }

  function decodeBytes(u8) {
    try {
      if (typeof TextDecoder !== 'undefined') return new TextDecoder('utf-8').decode(u8);
    } catch (e) {}
    var s = '';
    for (var i = 0; i < u8.length; i++) s += String.fromCharCode(u8[i]);
    try { return decodeURIComponent(escape(s)); } catch (e) { return s; }
  }

  function asBytes(data) {
    if (typeof data === 'string') {
      try { return new TextEncoder().encode(data); } catch (e) { return data; }
    }
    if (data instanceof Uint8Array) return data;
    if (data instanceof ArrayBuffer) return new Uint8Array(data);
    if (data && data.buffer instanceof ArrayBuffer) {
      return new Uint8Array(data.buffer, data.byteOffset || 0, data.byteLength || data.length);
    }
    return data;
  }

  function wantsEncoding(options) {
    if (typeof options === 'string') return options;
    if (options && typeof options === 'object' && options.encoding) return options.encoding;
    return null;
  }

  function binaryResult(u8) {
    try {
      Object.defineProperty(u8, 'toString', {
        value: function (enc) {
          if (enc && String(enc).toLowerCase().indexOf('base64') !== -1) {
            var s = '';
            for (var i = 0; i < u8.length; i++) s += String.fromCharCode(u8[i]);
            return btoa(s);
          }
          return decodeBytes(u8);
        },
        enumerable: false
      });
    } catch (e) {}
    return u8;
  }

  function xhrText(rel) {
    var xhr = new XMLHttpRequest();
    xhr.open('GET', urlForRel(rel), false);
    try { xhr.overrideMimeType('text/plain; charset=utf-8'); } catch (e) {}
    xhr.send(null);
    if (xhr.status !== 200) throw makeError('ENOENT', rel);
    return xhr.responseText;
  }

  function xhrBinary(rel) {
    var xhr = new XMLHttpRequest();
    xhr.open('GET', urlForRel(rel), false);
    // responseType may not be changed on a synchronous XHR; x-user-defined maps
    // raw bytes to char codes 0..255 and works in WKWebView and Chromium.
    try { xhr.overrideMimeType('text/plain; charset=x-user-defined'); } catch (e) {}
    xhr.send(null);
    if (xhr.status !== 200) throw makeError('ENOENT', rel);
    var text = xhr.responseText || '';
    var u8 = new Uint8Array(text.length);
    for (var i = 0; i < text.length; i++) u8[i] = text.charCodeAt(i) & 0xff;
    return binaryResult(u8);
  }

  function existsSync(p) {
    var rel = relFromNode(p);
    if (rel === null) return false;
    if (fsState.files[rel] || fsState.dirs[rel]) return true;
    return syncInfo(rel);
  }

  function readFileSync(p, options) {
    var rel = relFromNode(p);
    if (rel === null) throw makeError('ENOENT', p);
    var encoding = wantsEncoding(options);
    if (Object.prototype.hasOwnProperty.call(fsState.written, rel)) {
      var w = fsState.written[rel];
      if (encoding) {
        if (typeof w === 'string') return w;
        return decodeBytes(asBytes(w));
      }
      return typeof w === 'string' ? w : w;
    }
    return encoding ? xhrText(rel) : xhrBinary(rel);
  }

  function dirent(name, kind) {
    return {
      name: name,
      isFile: function () { return kind === 'file'; },
      isDirectory: function () { return kind === 'dir'; },
      isSymbolicLink: function () { return false; },
      isBlockDevice: function () { return false; },
      isCharacterDevice: function () { return false; },
      isFIFO: function () { return false; },
      isSocket: function () { return false; }
    };
  }

  function readdirSync(p, options) {
    var rel = relFromNode(p);
    if (rel === null) throw makeError('ENOENT', p);
    if ((!fsState.indexed && !fsState.listed[rel]) || !fsState.dirs[rel] || !fsState.children[rel]) {
      if (!syncListing(rel)) throw makeError('ENOENT', p);
    }
    var kids = fsState.children[rel] || {};
    var names = Object.keys(kids).sort();
    if (options && (options === 'buffer' || (options && options.withFileTypes))) {
      if (options !== 'buffer' && options.withFileTypes) {
        return names.map(function (name) { return dirent(name, kids[name]); });
      }
    }
    return names;
  }

  function statsFor(isDir, data) {
    var size = 0;
    if (data !== undefined && data !== null) size = data.byteLength || data.length || 0;
    return {
      isFile: function () { return !isDir; },
      isDirectory: function () { return isDir; },
      isSymbolicLink: function () { return false; },
      isBlockDevice: function () { return false; },
      isCharacterDevice: function () { return false; },
      isFIFO: function () { return false; },
      isSocket: function () { return false; },
      size: size,
      mode: isDir ? 16877 : 33188,
      atime: new Date(0),
      mtime: new Date(0),
      ctime: new Date(0),
      birthtime: new Date(0),
      atimeMs: 0,
      mtimeMs: 0,
      ctimeMs: 0,
      birthtimeMs: 0
    };
  }

  function statSync(p) {
    var rel = relFromNode(p);
    if (rel === null) throw makeError('ENOENT', p);
    if (!fsState.files[rel] && !fsState.dirs[rel]) syncInfo(rel);
    if (fsState.files[rel]) return statsFor(false, fsState.written[rel]);
    if (fsState.dirs[rel]) return statsFor(true, undefined);
    throw makeError('ENOENT', p);
  }

  function realpathSync(p) {
    var rel = relFromNode(p);
    if (rel === null) return path.normalize(p);
    return rel ? ROOT + '/' + rel : ROOT;
  }

  function accessSync(p) {
    if (!existsSync(p)) throw makeError('ENOENT', p);
  }

  function writeFileSync(p, data) {
    var rel = relFromNode(p);
    if (rel === null) {
      // Best-effort: accept paths under the synthetic root even if the file did
      // not exist in the manifest yet.
      var abs = path.resolve(ROOT, String(p));
      if (abs.indexOf(ROOT + '/') === 0) rel = abs.slice(ROOT.length + 1);
    }
    if (rel === null) return;
    var value = typeof data === 'string' ? data : binaryResult(asBytes(data));
    fsState.written[rel] = value;
    addFile(rel);
  }

  function appendFileSync(p, data) {
    var rel = relFromNode(p);
    if (rel === null) return;
    var prev = fsState.written[rel];
    if (prev === undefined) prev = fsState.files[rel] ? readFileSync(p) : '';
    var a = typeof prev === 'string' ? prev : decodeBytes(asBytes(prev));
    var b = typeof data === 'string' ? data : decodeBytes(asBytes(data));
    writeFileSync(p, a + b);
  }

  function mkdirSync(p) {
    var rel = relFromNode(p);
    if (rel === null) return;
    ensureDirs(rel);
  }

  function unlinkSync(p) {
    var rel = relFromNode(p);
    if (rel === null) return;
    if (!fsState.files[rel]) throw makeError('ENOENT', p);
    removePath(rel);
  }

  function rmSync(p) {
    var rel = relFromNode(p);
    if (rel === null) return;
    var prefix = rel + '/';
    var keys = Object.keys(fsState.files).concat(Object.keys(fsState.dirs));
    for (var i = 0; i < keys.length; i++) {
      if (keys[i] === rel || keys[i].indexOf(prefix) === 0) removePath(keys[i]);
    }
  }

  function renameSync(from, to) {
    var a = relFromNode(from);
    var b = relFromNode(to);
    if (a === null || b === null) return;
    if (fsState.files[a]) {
      var data = fsState.written[a] !== undefined ? fsState.written[a] : readFileSync(from);
      removePath(a);
      writeFileSync(to, data);
    }
  }

  function copyFileSync(from, to) {
    writeFileSync(to, readFileSync(from));
  }

  function asyncify(syncFn) {
    return function (p, options, callback) {
      if (typeof options === 'function') {
        callback = options;
        options = undefined;
      }
      setTimeout(function () {
        try {
          var result = syncFn(p, options);
          if (callback) callback(null, result);
        } catch (e) {
          if (callback) callback(e);
        }
      }, 0);
    };
  }

  function writeStream(p) {
    var chunks = [];
    var listeners = {};
    var finished = false;
    var stream = {};
    function flush(cb) {
      if (!finished) {
        finished = true;
        var data = chunks.map(function (c) {
          if (typeof c === 'string') return c;
          if (c && c.toString) return c.toString();
          return '';
        }).join('');
        writeFileSync(p, data);
        var finish = listeners.finish || [];
        for (var i = 0; i < finish.length; i++) finish[i]();
      }
      if (typeof cb === 'function') cb();
      return stream;
    }
    stream = {
      write: function (chunk, enc, cb) {
        chunks.push(chunk);
        if (typeof enc === 'function') enc();
        else if (typeof cb === 'function') cb();
        return true;
      },
      end: function (chunk, enc, cb) {
        if (typeof chunk === 'function') { cb = chunk; chunk = undefined; }
        else if (typeof enc === 'function') { cb = enc; }
        if (chunk !== undefined) chunks.push(chunk);
        flush(cb);
        return stream;
      },
      on: function (ev, fn) {
        (listeners[ev] = listeners[ev] || []).push(fn);
        return stream;
      },
      once: function (ev, fn) {
        return stream.on(ev, fn);
      },
      close: function (cb) {
        flush(cb);
        return stream;
      },
      destroy: function () { return stream; },
      emit: function () { return false; },
      removeListener: function () { return stream; },
      addListener: function (ev, fn) { return stream.on(ev, fn); }
    };
    return stream;
  }

  function FsDirent(name, type) {
    this.name = name;
    this._kind = type || 'file';
    this.parentPath = '';
    this.path = '';
  }
  FsDirent.prototype.isFile = function () { return this._kind === 'file'; };
  FsDirent.prototype.isDirectory = function () { return this._kind === 'dir'; };
  FsDirent.prototype.isSymbolicLink = function () { return false; };
  FsDirent.prototype.isBlockDevice = function () { return false; };
  FsDirent.prototype.isCharacterDevice = function () { return false; };
  FsDirent.prototype.isFIFO = function () { return false; };
  FsDirent.prototype.isSocket = function () { return false; };

  var fs = {
    Dirent: FsDirent,
    existsSync: existsSync,
    readFileSync: readFileSync,
    readdirSync: readdirSync,
    statSync: statSync,
    lstatSync: statSync,
    realpathSync: realpathSync,
    accessSync: accessSync,
    writeFileSync: writeFileSync,
    appendFileSync: appendFileSync,
    mkdirSync: mkdirSync,
    unlinkSync: unlinkSync,
    rmSync: rmSync,
    rmdirSync: rmSync,
    renameSync: renameSync,
    copyFileSync: copyFileSync,
    createWriteStream: writeStream,
    readFile: asyncify(readFileSync),
    readdir: asyncify(readdirSync),
    stat: asyncify(statSync),
    lstat: asyncify(statSync),
    access: asyncify(function (p) { accessSync(p); return true; }),
    realpath: asyncify(realpathSync),
    exists: function (p, cb) { setTimeout(function () { if (cb) cb(existsSync(p)); }, 0); },
    constants: { F_OK: 0, R_OK: 4, W_OK: 2, X_OK: 1, COPYFILE_EXCL: 1 }
  };
  fs.promises = {};
  ['readFile', 'readdir', 'stat', 'lstat', 'access', 'realpath'].forEach(function (name) {
    fs.promises[name] = function (p, options) {
      return Promise.resolve().then(function () {
        if (name === 'readFile') return readFileSync(p, options);
        if (name === 'readdir') return readdirSync(p, options);
        if (name === 'stat' || name === 'lstat') return statSync(p);
        if (name === 'realpath') return realpathSync(p);
        accessSync(p);
        return undefined;
      });
    };
  });
  ['writeFile', 'appendFile', 'mkdir', 'unlink', 'rm', 'rmdir', 'rename', 'copyFile'].forEach(function (name) {
    fs.promises[name] = function () { return Promise.resolve(); };
  });

  // ---------------------------------------------------------------------------
  // util / events / os / process / require shims
  // ---------------------------------------------------------------------------
  var util = (function () {
    function promisify(fn) {
      if (typeof fn !== 'function') return fn;
      return function () {
        var self = this;
        var args = Array.prototype.slice.call(arguments);
        return new Promise(function (resolve, reject) {
          args.push(function (err, value) {
            if (err) reject(err);
            else resolve(value);
          });
          fn.apply(self, args);
        });
      };
    }
    if (typeof Symbol !== 'undefined' && Symbol.for) {
      try { promisify.custom = Symbol.for('nodejs.util.promisify.custom'); } catch (e) {}
    }
    function inherits(ctor, superCtor) {
      if (!ctor || !superCtor) return;
      Object.setPrototypeOf(ctor.prototype, superCtor.prototype);
      Object.defineProperty(ctor, 'super_', { value: superCtor, writable: true, configurable: true });
      try { Object.setPrototypeOf(ctor, superCtor); } catch (e) {}
    }
    function format() {
      var args = Array.prototype.slice.call(arguments);
      if (!args.length) return '';
      var first = String(args.shift());
      var index = 0;
      first = first.replace(/%[sdij%]/g, function (m) {
        if (m === '%%') return '%';
        if (index >= args.length) return m;
        var v = args[index++];
        if (m === '%j') {
          try { return JSON.stringify(v); } catch (e) { return '[Circular]'; }
        }
        if (m === '%d') return String(Number(v));
        if (m === '%i') return String(parseInt(v, 10));
        return String(v);
      });
      var rest = args.slice(index).map(function (v) {
        try { return typeof v === 'string' ? v : JSON.stringify(v); } catch (e) { return String(v); }
      });
      return rest.length ? first + ' ' + rest.join(' ') : first;
    }
    function inspect(v) {
      try { return typeof v === 'string' ? v : JSON.stringify(v); } catch (e) { return String(v); }
    }
    function deprecate(fn) { return fn; }
    function callbackify(fn) {
      return function () {
        var args = Array.prototype.slice.call(arguments);
        var cb = args.pop();
        fn.apply(this, args).then(function (v) { cb(null, v); }, function (e) { cb(e); });
      };
    }
    return {
      promisify: promisify,
      inherits: inherits,
      format: format,
      inspect: inspect,
      deprecate: deprecate,
      callbackify: callbackify,
      types: {
        isAnyArrayBuffer: function (v) { return v instanceof ArrayBuffer; },
        isArrayBuffer: function (v) { return v instanceof ArrayBuffer; },
        isUint8Array: function (v) { return v instanceof Uint8Array; },
        isTypedArray: function (v) { return v && ArrayBuffer.isView(v); }
      },
      TextEncoder: window.TextEncoder,
      TextDecoder: window.TextDecoder
    };
  })();

  function EventEmitter() {
    this._events = Object.create(null);
  }
  EventEmitter.prototype.on = function (name, fn) {
    (this._events[name] = this._events[name] || []).push(fn);
    return this;
  };
  EventEmitter.prototype.addListener = EventEmitter.prototype.on;
  EventEmitter.prototype.once = function (name, fn) {
    var self = this;
    function wrapped() {
      self.removeListener(name, wrapped);
      return fn.apply(self, arguments);
    }
    wrapped.listener = fn;
    return this.on(name, wrapped);
  };
  EventEmitter.prototype.removeListener = function (name, fn) {
    var list = this._events[name] || [];
    var i = list.indexOf(fn);
    if (i >= 0) list.splice(i, 1);
    return this;
  };
  EventEmitter.prototype.removeAllListeners = function (name) {
    if (name === undefined) this._events = Object.create(null);
    else delete this._events[name];
    return this;
  };
  EventEmitter.prototype.emit = function (name) {
    var args = Array.prototype.slice.call(arguments, 1);
    var list = (this._events[name] || []).slice();
    for (var i = 0; i < list.length; i++) list[i].apply(this, args);
    return list.length > 0;
  };
  EventEmitter.prototype.listeners = function (name) {
    return (this._events[name] || []).slice();
  };
  EventEmitter.prototype.setMaxListeners = function () { return this; };
  EventEmitter.EventEmitter = EventEmitter;
  var events = { EventEmitter: EventEmitter, default: EventEmitter };

  var os = {
    EOL: '\n',
    platform: function () { return 'browser'; },
    type: function () { return 'Browser'; },
    homedir: function () { return '/GameBox'; },
    tmpdir: function () { return '/tmp'; },
    cpus: function () { return []; },
    totalmem: function () { return 0; },
    freemem: function () { return 0; },
    endianness: function () { return 'LE'; },
    release: function () { return '1.0'; },
    hostname: function () { return 'gamebox'; },
    networkInterfaces: function () { return {}; },
    arch: function () { return 'wasm'; }
  };

  var startTime = Date.now();
  function hrtime(prev) {
    var ns = (Date.now() - startTime) * 1000000;
    if (prev) ns -= prev[0] * 1000000000 + prev[1];
    return [Math.floor(ns / 1000000000), Math.floor(ns % 1000000000)];
  }
  hrtime.bigint = function () {
    try { return BigInt((Date.now() - startTime) * 1000000); } catch (e) { return 0; }
  };

  var processShim = {
    browser: true,
    title: 'browser',
    env: { HOME: '/GameBox', USER: 'joiplay', USERNAME: 'joiplay', TMPDIR: '/tmp', LANG: 'zh_CN.UTF-8' },
    argv: ['node', ROOT + '/index.html'],
    argv0: 'node',
    execPath: '/GameBox/gamebox',
    platform: 'android',
    arch: 'arm64',
    version: 'v18.0.0',
    versions: { node: '18.0.0', v8: '0.0.0' },
    mainModule: { filename: ROOT + '/index.html', paths: [] },
    cwd: function () { return ROOT; },
    chdir: function () {},
    nextTick: function (fn) {
      var args = Array.prototype.slice.call(arguments, 1);
      setTimeout(function () { fn.apply(null, args); }, 0);
    },
    hrtime: hrtime,
    memoryUsage: function () { return { rss: 0, heapTotal: 0, heapUsed: 0, external: 0 }; },
    on: function () { return processShim; },
    once: function () { return processShim; },
    off: function () { return processShim; },
    emit: function () { return false; },
    stdout: {
      write: function (s) {
        try { console.log(String(s)); } catch (e) {}
        return true;
      }
    },
    stderr: {
      write: function (s) {
        try { console.error(String(s)); } catch (e) {}
        return true;
      }
    },
    exit: function () {}
  };

  function assertShim(value, message) {
    if (!value) throw new Error(message || 'Assertion failed');
  }
  assertShim.ok = assertShim;
  assertShim.equal = function (a, b, m) { if (a != b) throw new Error(m || (a + ' != ' + b)); }; // eslint-disable-line eqeqeq
  assertShim.strictEqual = function (a, b, m) { if (a !== b) throw new Error(m || (a + ' !== ' + b)); };
  assertShim.deepEqual = assertShim.deepStrictEqual = function (a, b, m) {
    if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(m || 'deepEqual failed');
  };
  assertShim.throws = function (fn, expected, message) {
    try { fn(); } catch (e) { return; }
    throw new Error(message || 'Missing expected exception');
  };

  var cryptoStub = {
    createHash: function () {
      var hash = {
        update: function () { return hash; },
        digest: function () { return ''; }
      };
      return hash;
    },
    randomBytes: function (n) {
      var bytes = new Uint8Array(n);
      try { window.crypto.getRandomValues(bytes); } catch (e) {}
      return binaryResult(bytes);
    },
    randomUUID: function () {
      try { return window.crypto.randomUUID(); } catch (e) { return '00000000-0000-4000-8000-000000000000'; }
    }
  };

  var nwGui = {
    Shell: {
      openExternal: function (url) { try { window.open(url, '_blank'); } catch (e) {} }
    },
    Window: {
      get: function () {
        return {
          showDevTools: function () {},
          close: function () {},
          minimize: function () {},
          reload: function () { try { location.reload(); } catch (e) {} }
        };
      }
    },
    App: { quit: function () {} }
  };

  function requireShim(name) {
    var n = String(name).replace(/^node:/, '');
    switch (n) {
      case 'fs': case 'original-fs': return fs;
      case 'fs/promises': return fs.promises;
      case 'path': return path;
      case 'util': return util;
      case 'process': return processShim;
      case 'events': return events;
      case 'os': return os;
      case 'assert': return assertShim;
      case 'crypto': return cryptoStub;
      case 'nw.gui': return nwGui;
      case 'url':
        return {
          URL: window.URL,
          URLSearchParams: window.URLSearchParams,
          parse: function (u) { try { return new URL(u); } catch (e) { return {}; } },
          format: function (u) { return String(u); }
        };
      default:
        log('unknown require:', name);
        return {};
    }
  }
  requireShim.resolve = function (p) {
    if (typeof p !== 'string') return ROOT;
    if (p.charAt(0) === '.' || p.charAt(0) === '/') return path.resolve(ROOT, p);
    return p;
  };
  requireShim.cache = {};
  requireShim.main = { filename: ROOT + '/index.html', exports: {} };

  function installNodeShims() {
    if (window.__GAMEBOX_NODE_SHIMS__) return;
    window.__GAMEBOX_NODE_SHIMS__ = true;

    // Keep the RPG Maker core in browser mode. Otherwise StorageManager and
    // Utils.filePath would switch to Node fs (and try to write save files).
    try {
      if (window.Utils) {
        window.Utils.isNwjs = function () { return false; };
      }
    } catch (e) {}

    window.process = processShim;
    window.require = requireShim;
    window.__GAMEBOX_FS__ = fs;
    log('node compatibility shim installed');
  }

  // ---------------------------------------------------------------------------
  // ModManager JS API
  // ---------------------------------------------------------------------------
  function parseDeclarations(text) {
    if (!text) return [];
    var block = /\/\/\s*#MODS TXT LINES:([\s\S]*?)\/\/\s*#MODS TXT LINES END/.exec(text);
    if (!block) return [];
    var lines = block[1].split(/\r?\n/);
    var decls = [];
    for (var li = 0; li < lines.length; li++) {
      var line = lines[li];
      while (true) {
        line = line.replace(/^\s+/, '');
        if (line.indexOf('//') === 0) {
          line = line.slice(2);
          continue;
        }
        break;
      }
      var i = 0;
      while (i < line.length) {
        if (line.charAt(i) !== '{') {
          i++;
          continue;
        }
        var depth = 0;
        var inStr = false;
        var esc = false;
        var start = i;
        for (; i < line.length; i++) {
          var ch = line.charAt(i);
          if (inStr) {
            if (esc) {
              esc = false;
            } else if (ch === '\\') {
              esc = true;
            } else if (ch === '"') {
              inStr = false;
            }
          } else if (ch === '"') {
            inStr = true;
          } else if (ch === '{') {
            depth++;
          } else if (ch === '}') {
            depth--;
            if (depth === 0) {
              var raw = line.slice(start, i + 1);
              try {
                var obj = JSON.parse(raw);
                if (obj && typeof obj.name === 'string' && obj.name &&
                    obj.parameters && typeof obj.parameters === 'object') {
                  decls.push(obj);
                }
              } catch (e) {}
              i++;
              break;
            }
          }
        }
      }
    }
    return decls;
  }

  function mergeMods(items) {
    var mods = {};
    var order = [];
    var incoming = {};

    function ensure(name) {
      if (!mods[name]) {
        mods[name] = {
          name: name,
          location: 'mods',
          status: true,
          parameters: { optional: true, requiredVersion: [] }
        };
        incoming[name] = [];
        order.push(name);
      }
      return mods[name];
    }

    for (var fi = 0; fi < items.length; fi++) {
      var decls = items[fi].decls;
      var prev = null;
      for (var di = 0; di < decls.length; di++) {
        var decl = decls[di];
        var name = decl.name;
        if (!name) continue;
        var mod = ensure(name);
        var currentParams = decl.parameters || {};
        // Mirrors the original ModManager merge: a concrete mod declaration
        // without parameters.optional=false; optional only stays true when every
        // declaration in which the name appears marks it optional.
        var isOptional = Boolean(mod.parameters.optional && currentParams.optional);
        var requiredVersions = [];
        var previousRequired = mod.parameters.requiredVersion || [];
        if (typeof previousRequired === 'string') previousRequired = [previousRequired];
        var currentRequired = currentParams.requiredVersion;
        if (typeof currentRequired === 'string') currentRequired = [currentRequired];
        if (Array.isArray(previousRequired)) requiredVersions = requiredVersions.concat(previousRequired);
        if (Array.isArray(currentRequired)) requiredVersions = requiredVersions.concat(currentRequired);
        for (var k in currentParams) {
          if (Object.prototype.hasOwnProperty.call(currentParams, k)) {
            mod.parameters[k] = currentParams[k];
          }
        }
        mod.parameters.optional = isOptional;
        mod.parameters.requiredVersion = requiredVersions;
        if (decl.status !== undefined) mod.status = decl.status;
        if (decl.description !== undefined) mod.description = decl.description;
        if (prev && prev !== name) {
          var deps = incoming[name] || (incoming[name] = []);
          if (deps.indexOf(prev) === -1) deps.push(prev);
        }
        prev = name;
      }
    }

    // Stable depth-first topological sort. Missing dependencies are intentionally
    // tolerated: several Karryn's Prison mods declare optional integrations that
    // are not present in every installation.
    var ordered = [];
    var state = {};
    function visit(name) {
      if (!mods[name] || state[name] === 1 || state[name] === 2) return;
      state[name] = 1;
      var deps = incoming[name] || [];
      for (var i = 0; i < deps.length; i++) visit(deps[i]);
      state[name] = 2;
      ordered.push(mods[name]);
    }
    for (var oi = 0; oi < order.length; oi++) visit(order[oi]);
    return ordered;
  }

  function fetchText(url) {
    return fetch(url).then(function (r) {
      if (!r.ok) throw new Error('HTTP ' + r.status + ' for ' + url);
      return r.text();
    });
  }

  var manifestPromise = null;

  function loadManifest() {
    if (manifestPromise) return manifestPromise;
    manifestPromise = fetch('__gamebox/modfiles')
      .then(function (r) {
        if (!r.ok) throw new Error('HTTP ' + r.status + ' for __gamebox/modfiles');
        return r.json();
      })
      .then(function (files) {
        if (!Array.isArray(files)) return [];
        return Promise.all(files.map(function (file) {
          return fetchText('mods/' + encodeURIComponent(file))
            .then(function (text) {
              return { file: file, decls: parseDeclarations(text) };
            })
            .catch(function (e) {
              stats.errors.push(String(e));
              return { file: file, decls: [] };
            });
        }));
      })
      .then(mergeMods)
      .catch(function (e) {
        stats.errors.push(String(e));
        log('manifest failed', e);
        return [];
      });
    return manifestPromise;
  }

  function scriptURL(name) {
    var parts = String(name).split('/').map(function (part) {
      return encodeURIComponent(part);
    });
    return 'mods/' + parts.join('/') + '.js';
  }

  function loadScript(url) {
    return new Promise(function (resolve) {
      var script = document.createElement('script');
      script.type = 'text/javascript';
      script.async = false;
      script.src = url;
      script.onload = function () {
        stats.loaded.push(url);
        log('loaded', url);
        resolve();
      };
      script.onerror = function () {
        stats.missing.push(url);
        log('missing (optional)', url);
        resolve();
      };
      var parent = document.body || document.head || document.documentElement;
      if (!parent) {
        resolve();
        return;
      }
      parent.appendChild(script);
    });
  }

  var modMemoryAnalysisCache = {};

  function countPattern(text, pattern) {
    var matches = text.match(pattern);
    return matches ? matches.length : 0;
  }

  function analyzeModSource(text) {
    var source = text || '';
    var kb = Math.round(source.length / 1024);
    var imageOps = countPattern(source,
      /ImageManager|loadBitmap|new\s+Image\b|createImageBitmap|ImageData|drawImage|getContext|loadImage|loadPicture|reserveBitmap|requestBitmap|Bitmap/gi);
    var cacheOps = countPattern(source,
      /\bcache\b|Cache|preload|loadAll|Promise\.all|reserveBitmap|requestBitmap/gi);
    var canvasOps = countPattern(source, /WebGL|texImage2D|gl\.tex|shader|PIXI|Texture/gi);
    var fsOps = countPattern(source,
      /readdirSync|readFileSync|readdir\(|glob|walkSync|walk\(/gi);
    var heavy = kb >= 150 && imageOps >= 20 &&
      (cacheOps >= 20 || canvasOps >= 20 || fsOps >= 200);
    return {
      heavy: heavy,
      kb: kb,
      imageOps: imageOps,
      cacheOps: cacheOps,
      canvasOps: canvasOps,
      fsOps: fsOps
    };
  }

  function fetchModMemoryAnalysis(name) {
    if (modMemoryAnalysisCache[name]) return modMemoryAnalysisCache[name];
    modMemoryAnalysisCache[name] = fetchText(scriptURL(name))
      .then(analyzeModSource)
      .catch(function () {
        return { heavy: false, kb: 0, imageOps: 0, cacheOps: 0, canvasOps: 0, fsOps: 0, unreadable: true };
      });
    return modMemoryAnalysisCache[name];
  }

  function detectLowMemoryMods(mods) {
    var analysis = {};
    var chain = Promise.resolve();
    mods.forEach(function (mod) {
      if (!mod || !mod.name) return;
      chain = chain.then(function () {
        return fetchModMemoryAnalysis(mod.name).then(function (result) {
          analysis[mod.name] = result;
        });
      });
    });
    return chain.then(function () {
      var skipped = {};
      Object.keys(analysis).forEach(function (name) {
        if (analysis[name].heavy) skipped[name] = analysis[name];
      });
      Object.keys(skipped).forEach(function (heavyName) {
        mods.forEach(function (mod) {
          if (!mod || !mod.name || skipped[mod.name]) return;
          if (mod.name.indexOf(heavyName + '/') === 0) {
            skipped[mod.name] = {
              nestedUnder: heavyName,
              kb: analysis[mod.name] ? analysis[mod.name].kb : 0
            };
          }
        });
      });
      return skipped;
    });
  }

  function loadSelectedMods(selected) {
    var chain = Promise.resolve();
    selected.forEach(function (mod) {
      if (!mod || !mod.name) return;
      chain = chain.then(function () {
        return loadScript(scriptURL(mod.name));
      });
    });
    return chain.then(function () {
      log('mods loaded', stats.loaded.length, 'missing', stats.missing.length);
    });
  }

  function loadMods(mods) {
    return ensureFS().then(function () {
      installNodeShims();
      var selected = mods || [];
      if (!window.__GAMEBOX_SKIP_MODS__) {
        return loadSelectedMods(selected);
      }
      return detectLowMemoryMods(selected).then(function (skipped) {
        var names = Object.keys(skipped);
        if (!names.length) {
          log('low memory auto-skip: none');
          return loadSelectedMods(selected);
        }
        var report = names.map(function (name) {
          var analysis = skipped[name];
          if (analysis.nestedUnder) {
            return name + ' (nested, parent ' + analysis.nestedUnder + ')';
          }
          return name + ' [' + analysis.kb + 'KB img=' + analysis.imageOps +
            ' cache=' + analysis.cacheOps + ' canvas=' + analysis.canvasOps +
            ' fs=' + analysis.fsOps + ']';
        }).join('; ');
        log('low memory auto-skipped', report);
        var filtered = selected.filter(function (mod) {
          return !(mod && mod.name && skipped[mod.name]);
        });
        return loadSelectedMods(filtered);
      });
    });
  }

  window.ModManager = {
    getModsList: function () {
      return loadManifest().then(function (mods) {
        return mods.map(function (m) {
          return {
            name: m.name,
            status: m.status,
            parameters: m.parameters,
            location: m.location,
            description: m.description
          };
        });
      });
    },
    loadMods: loadMods,
    __gameboxBridge: true
  };

  // Some game plugins use a lowercase global logger while initializing; provide
  // it before PluginManager.setup runs but leave Node shims until mod loading.
  try {
    if (!window.logger && window.Logger && typeof window.Logger.createDefaultLogger === 'function') {
      window.logger = window.Logger.createDefaultLogger('default');
    }
  } catch (e) {}

  // Prefetch the game file manifest while the page is still starting up.
  ensureFS();
  log('browser ModManager bridge installed');
})();
"""#
}
