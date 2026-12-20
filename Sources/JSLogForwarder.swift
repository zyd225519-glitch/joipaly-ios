import Foundation

/// Forwards JS errors / warnings and GameBox bridge logs to the native
/// Documents/gamebox-debug.log via the "gblog" WKScriptMessageHandler.
/// This makes WKWebView-only failures visible over USB without Safari Web Inspector.
enum JSLogForwarder {
    static let source = #"""
(function () {
  if (window.__GAMEBOX_NATIVE_LOG__) return;
  window.__GAMEBOX_NATIVE_LOG__ = true;

  function fmt(a) {
    try {
      if (typeof a === 'string') return a;
      if (a && a.stack) return a.stack;
      return JSON.stringify(a);
    } catch (e) {
      return String(a);
    }
  }

  function post(kind, args) {
    try {
      var msg = kind + ': ' + Array.prototype.map.call(args, fmt).join(' ');
      window.webkit.messageHandlers.gblog.postMessage(msg.slice(0, 8000));
    } catch (e) {}
  }

  try {
    var origError = console.error;
    console.error = function () {
      post('console.error', arguments);
      try { return origError.apply(console, arguments); } catch (e) {}
    };
  } catch (e) {}

  try {
    var origWarn = console.warn;
    console.warn = function () {
      post('console.warn', arguments);
      try { return origWarn.apply(console, arguments); } catch (e) {}
    };
  } catch (e) {}

  try {
    var origInfo = console.info;
    console.info = function () {
      try {
        var first = arguments && arguments[0];
        if (typeof first === 'string' && first.indexOf('[GameBox') !== -1) {
          post('console.info', arguments);
        }
      } catch (e) {}
      try { return origInfo.apply(console, arguments); } catch (e) {}
    };
  } catch (e) {}

  window.addEventListener('error', function (e) {
    post('window.error', [String(e.message) + ' @ ' + String(e.filename) + ':' +
      String(e.lineno) + ':' + String(e.colno)]);
  });

  window.addEventListener('unhandledrejection', function (e) {
    var r = e.reason;
    post('unhandledrejection', [r && (r.stack || r.message) || String(r)]);
  });
})();
"""#
}
