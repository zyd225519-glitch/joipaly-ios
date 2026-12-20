import Foundation
import Combine
import WebKit

/// JS helpers injected into every HTML5 game page for the GameBox assist overlay.
/// They dispatch synthetic keydown/keyup events with the legacy keyCode/which
/// properties expected by RPG Maker and most browser games.
enum AssistInput {
    static let source = #"""
(function () {
  if (window.__GAMEBOX_ASSIST__) return;
  window.__GAMEBOX_ASSIST__ = true;

  var KEYMAP = {
    8: { key: 'Backspace', code: 'Backspace' },
    9: { key: 'Tab', code: 'Tab' },
    13: { key: 'Enter', code: 'Enter' },
    16: { key: 'Shift', code: 'ShiftLeft' },
    17: { key: 'Control', code: 'ControlLeft' },
    18: { key: 'Alt', code: 'AltLeft' },
    27: { key: 'Escape', code: 'Escape' },
    32: { key: ' ', code: 'Space' },
    33: { key: 'PageUp', code: 'PageUp' },
    34: { key: 'PageDown', code: 'PageDown' },
    35: { key: 'End', code: 'End' },
    36: { key: 'Home', code: 'Home' },
    37: { key: 'ArrowLeft', code: 'ArrowLeft' },
    38: { key: 'ArrowUp', code: 'ArrowUp' },
    39: { key: 'ArrowRight', code: 'ArrowRight' },
    40: { key: 'ArrowDown', code: 'ArrowDown' },
    81: { key: 'q', code: 'KeyQ' },
    87: { key: 'w', code: 'KeyW' },
    88: { key: 'x', code: 'KeyX' },
    90: { key: 'z', code: 'KeyZ' }
  };
  for (var f = 1; f <= 12; f++) {
    KEYMAP[111 + f] = { key: 'F' + f, code: 'F' + f };
  }

  var down = Object.create(null);

  function eventTarget() {
    var el = document.activeElement;
    if (!el || el === document.body || el === document.documentElement) {
      el = document.body || document.documentElement || document;
    }
    return el;
  }

  function dispatch(type, code) {
    var info = KEYMAP[code] || { key: String.fromCharCode(code), code: 'Key' + String.fromCharCode(code) };
    var shift = !!down[16] || code === 16;
    var ctrl = !!down[17] || code === 17;
    var alt = !!down[18] || code === 18;
    var ev = null;
    try {
      ev = new KeyboardEvent(type, {
        key: info.key,
        code: info.code,
        bubbles: true,
        cancelable: true,
        composed: true,
        repeat: false,
        shiftKey: shift,
        ctrlKey: ctrl,
        altKey: alt,
        metaKey: false
      });
      try { Object.defineProperty(ev, 'keyCode', { get: function () { return code; } }); } catch (e) {}
      try { Object.defineProperty(ev, 'which', { get: function () { return code; } }); } catch (e) {}
    } catch (e) {
      ev = null;
    }
    if (!ev || ev.keyCode !== code) {
      // Fallback for WebKit builds where keyCode is read-only: a plain Event with
      // writable key-like properties still reaches keydown/keyup listeners.
      try {
        var plain = document.createEvent('Event');
        plain.initEvent(type, true, true);
        plain.key = info.key;
        plain.code = info.code;
        plain.keyCode = code;
        plain.which = code;
        plain.shiftKey = shift;
        plain.ctrlKey = ctrl;
        plain.altKey = alt;
        plain.metaKey = false;
        ev = plain;
      } catch (e) {}
    }
    if (!ev) return;
    try {
      eventTarget().dispatchEvent(ev);
    } catch (e) {
      try { window.dispatchEvent(ev); } catch (e2) {}
    }
  }

  window.__gbKeyDown = function (code) {
    code = Number(code);
    if (!code || down[code]) return;
    down[code] = true;
    dispatch('keydown', code);
  };

  window.__gbKeyUp = function (code) {
    code = Number(code);
    if (!down[code]) return;
    down[code] = false;
    dispatch('keyup', code);
  };

  window.__gbTap = function (code) {
    code = Number(code);
    window.__gbKeyDown(code);
    setTimeout(function () { window.__gbKeyUp(code); }, 80);
  };

  window.__gbReleaseAll = function () {
    var keys = Object.keys(down);
    for (var i = 0; i < keys.length; i++) {
      var code = Number(keys[i]);
      if (down[code]) {
        down[code] = false;
        dispatch('keyup', code);
      }
    }
  };

  window.__gbPressed = function () {
    return Object.keys(down).filter(function (code) { return down[code]; }).map(Number);
  };

  // Avoid stuck movement/confirm keys when the page loses focus.
  window.addEventListener('blur', function () { window.__gbReleaseAll(); });
  document.addEventListener('visibilitychange', function () {
    if (document.hidden) window.__gbReleaseAll();
  });
})();
"""#
}

/// Bridges SwiftUI assist controls to the WKWebView.
final class WebController: ObservableObject {
    weak var webView: WKWebView?

    func keyDown(_ code: Int) {
        run("window.__gbKeyDown && window.__gbKeyDown(\(code));")
    }

    func keyUp(_ code: Int) {
        run("window.__gbKeyUp && window.__gbKeyUp(\(code));")
    }

    func tap(_ code: Int) {
        run("window.__gbTap && window.__gbTap(\(code));")
    }

    func releaseAll() {
        run("window.__gbReleaseAll && window.__gbReleaseAll();")
    }

    private func run(_ js: String) {
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}
