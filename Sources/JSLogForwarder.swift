import Foundation

/// Forwards a small, rate-limited stream of JS errors and GameBox bridge logs to
/// the native debug log. Full console spam (especially per-file warnings from
/// heavy mods) is deliberately dropped so message handling cannot stall the UI.
enum JSLogForwarder {
    static let source = #"""
(function () {
  if (window.__GAMEBOX_NATIVE_LOG__) return;
  window.__GAMEBOX_NATIVE_LOG__ = true;

  var budget = 0;
  var budgetReset = Date.now();

  function allow() {
    var now = Date.now();
    if (now - budgetReset > 1000) {
      budget = 0;
      budgetReset = now;
    }
    if (budget >= 30) return false;
    budget++;
    return true;
  }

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
    if (!allow()) return;
    try {
      var msg = kind + ': ' + Array.prototype.map.call(args, fmt).join(' ');
      window.webkit.messageHandlers.gblog.postMessage(msg.slice(0, 2000));
    } catch (e) {}
  }

  try {
    var origError = console.error;
    console.error = function () {
      post('console.error', arguments);
      try { return origError.apply(console, arguments); } catch (e) {}
    };
  } catch (e) {}

  // Info is forwarded only for GameBox's own loader progress, not general logs.
  try {
    var origInfo = console.info;
    console.info = function () {
      try {
        var first = arguments && arguments[0];
        if (typeof first === 'string' && first.indexOf('[GameBox ModLoader') !== -1) {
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
