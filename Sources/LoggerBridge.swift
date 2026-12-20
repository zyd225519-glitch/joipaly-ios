import Foundation

/// Lightweight browser replacement for Karryn's Prison's pino-based
/// `js/libs/logger.js`. The original file is a Node/NW.js bundle that fails in
/// WKWebView (top-level `import.meta` and missing Node polyfills), which leaves
/// global `Logger` undefined and breaks rpg_core/rpg_managers/PluginManager.
///
/// The game/core only needs `Logger.createDefaultLogger(name, isDebug)`, with
/// pino-style level methods on the returned logger.
enum LoggerBridge {
    static let source = #"""
(function () {
  'use strict';
  if (globalThis.__GAMEBOX_LOGGER_BRIDGE__) return;
  globalThis.__GAMEBOX_LOGGER_BRIDGE__ = true;

  function formatArg(v) {
    if (typeof v === 'string') return v;
    try { return JSON.stringify(v); } catch (e) { return String(v); }
  }

  function BrowserLogger(name, isDebug, bindings) {
    this.name = name || 'logger';
    this.isDebug = !!isDebug;
    this.bindings = bindings || {};
    this.level = this.isDebug ? 'debug' : 'info';
  }

  BrowserLogger.prototype.write = function (level, output) {
    var args = Array.prototype.slice.call(arguments, 2).map(formatArg);
    var name = this.name;
    if (this.bindings && this.bindings.label) name = this.bindings.label;
    try {
      output('[GameBox Logger][' + name + ']', ...args);
    } catch (e) {}
    return this;
  };

  BrowserLogger.prototype.trace = function () {
    if (this.isDebug) return this.write('trace', console.debug, ...arguments);
    return this;
  };
  BrowserLogger.prototype.debug = function () {
    if (this.isDebug) return this.write('debug', console.debug, ...arguments);
    return this;
  };
  BrowserLogger.prototype.info = function () {
    return this.write('info', console.log, ...arguments);
  };
  BrowserLogger.prototype.warn = function () {
    return this.write('warn', console.warn, ...arguments);
  };
  BrowserLogger.prototype.error = function () {
    return this.write('error', console.error, ...arguments);
  };
  BrowserLogger.prototype.fatal = function () {
    return this.write('fatal', console.error, ...arguments);
  };
  BrowserLogger.prototype.silent = function () { return this; };
  BrowserLogger.prototype.child = function (bindings) {
    var merged = {};
    var k;
    for (k in this.bindings) merged[k] = this.bindings[k];
    if (bindings) for (k in bindings) merged[k] = bindings[k];
    return new BrowserLogger(this.name, this.isDebug, merged);
  };
  BrowserLogger.prototype.flush = function () { return this; };

  var cache = new Map();

  var Logger = {
    defaultLogPath: 'logs/gamebox.log',
    createDefaultLogger: function (name, isDebug) {
      var key = String(name || 'logger');
      var existing = cache.get(key);
      if (existing) return existing;
      var logger = new BrowserLogger(key, !!isDebug);
      cache.set(key, logger);
      logger.info('Logger created successfully.');
      return logger;
    },
    createLogger: function (name, isDebug) {
      return new BrowserLogger(name, isDebug);
    }
  };

  globalThis.Logger = Logger;
  if (typeof window !== 'undefined') window.Logger = Logger;
  if (typeof globalThis.console !== 'undefined') {
    try { console.info('[GameBox] browser Logger bridge installed'); } catch (e) {}
  }
})();
"""#
}
