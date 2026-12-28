import Foundation
import Combine
import WebKit

/// JS helpers injected into every HTML5 game page for the JoiPlay-style overlay.
/// They dispatch synthetic keydown/keyup events with the legacy keyCode/which
/// properties expected by RPG Maker and most browser games, and can insert text
/// into a focused input/textarea for the full on-screen keyboard.
enum AssistInput {
    static let source = #"""
(function () {
  if (window.__GAMEBOX_ASSIST__) return;
  window.__GAMEBOX_ASSIST__ = true;

  var KEYMAP = {};
  var i, ch;
  for (i = 65; i <= 90; i++) {
    ch = String.fromCharCode(i);
    KEYMAP[i] = { key: ch.toLowerCase(), code: 'Key' + ch };
  }
  for (i = 48; i <= 57; i++) {
    ch = String.fromCharCode(i);
    KEYMAP[i] = { key: ch, code: 'Digit' + ch };
  }
  var specials = {
    8: { key: 'Backspace', code: 'Backspace' },
    9: { key: 'Tab', code: 'Tab' },
    13: { key: 'Enter', code: 'Enter' },
    16: { key: 'Shift', code: 'ShiftLeft' },
    17: { key: 'Control', code: 'ControlLeft' },
    18: { key: 'Alt', code: 'AltLeft' },
    20: { key: 'CapsLock', code: 'CapsLock' },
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
    45: { key: 'Insert', code: 'Insert' },
    46: { key: 'Delete', code: 'Delete' },
    59: { key: ';', code: 'Semicolon' },
    187: { key: '=', code: 'Equal' },
    188: { key: ',', code: 'Comma' },
    189: { key: '-', code: 'Minus' },
    190: { key: '.', code: 'Period' },
    191: { key: '/', code: 'Slash' },
    192: { key: '`', code: 'Backquote' },
    219: { key: '[', code: 'BracketLeft' },
    220: { key: '\\', code: 'Backslash' },
    221: { key: ']', code: 'BracketRight' },
    222: { key: "'", code: 'Quote' }
  };
  for (var sk in specials) KEYMAP[sk] = specials[sk];
  for (var f = 1; f <= 12; f++) {
    KEYMAP[111 + f] = { key: 'F' + f, code: 'F' + f };
  }

  var SHIFT_MAP = {
    '1': '!', '2': '@', '3': '#', '4': '$', '5': '%', '6': '^', '7': '&', '8': '*',
    '9': '(', '0': ')', '-': '_', '=': '+', '[': '{', ']': '}', '\\': '|', ';': ':',
    "'": '"', ',': '<', '.': '>', '/': '?', '`': '~'
  };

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

  function editableTarget() {
    var el = document.activeElement;
    if (!el) return null;
    var tag = (el.tagName || '').toLowerCase();
    if (el.isContentEditable) return el;
    if (tag === 'textarea') return el;
    if (tag === 'input') {
      var type = String(el.getAttribute('type') || 'text').toLowerCase();
      if (['text', 'search', 'email', 'url', 'password', 'tel'].indexOf(type) >= 0) return el;
    }
    return null;
  }

  function fireInput(el) {
    try { el.dispatchEvent(new Event('input', { bubbles: true })); } catch (e) {}
  }

  function replaceSelection(el, text) {
    var start = typeof el.selectionStart === 'number' ? el.selectionStart : null;
    var end = typeof el.selectionEnd === 'number' ? el.selectionEnd : null;
    if (start === null || end === null) {
      el.value = String(el.value || '') + text;
    } else {
      el.value = String(el.value || '').slice(0, start) + text + String(el.value || '').slice(end);
      var pos = start + text.length;
      try { el.selectionStart = el.selectionEnd = pos; } catch (e) {}
    }
    fireInput(el);
  }

  window.__gbInputAction = function (action, text) {
    var el = editableTarget();
    if (!el) return;
    if (el.isContentEditable) {
      try {
        if (action === 'backspace') document.execCommand('delete', false);
        else if (action === 'enter') document.execCommand('insertLineBreak', false);
        else document.execCommand('insertText', false, text || '');
      } catch (e) {}
      return;
    }
    if (action === 'backspace') {
      var start = typeof el.selectionStart === 'number' ? el.selectionStart : 0;
      var end = typeof el.selectionEnd === 'number' ? el.selectionEnd : 0;
      if (start === end && start > 0) start -= 1;
      el.value = String(el.value || '').slice(0, start) + String(el.value || '').slice(end);
      try { el.selectionStart = el.selectionEnd = start; } catch (e) {}
      fireInput(el);
      return;
    }
    if (action === 'enter') {
      if ((el.tagName || '').toLowerCase() === 'textarea') replaceSelection(el, '\n');
      return;
    }
    if (action === 'text') {
      var value = text || '';
      if (!value) return;
      if (down[16]) {
        if (value.length === 1 && /[a-z]/.test(value)) value = value.toUpperCase();
        else if (SHIFT_MAP[value]) value = SHIFT_MAP[value];
      }
      replaceSelection(el, value);
    }
  };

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

  window.addEventListener('blur', function () { window.__gbReleaseAll(); });
  document.addEventListener('visibilitychange', function () {
    if (document.hidden) window.__gbReleaseAll();
  });
})();
"""#
}

/// Bridges SwiftUI assist controls to the WKWebView.
final class WebController: ObservableObject, AssistInputSink {
    weak var webView: WKWebView?
    private var periodicMemoryTimer: Timer?
    private var periodicMemoryTicks = 0

    deinit {
        periodicMemoryTimer?.invalidate()
    }

    func startPeriodicMemoryPressure() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.periodicMemoryTimer == nil else { return }
            let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
                guard let self = self, self.webView != nil else { return }
                let code = gb_webkit_memory_pressure(1)
                self.periodicMemoryTicks += 1
                DebugLog.write("periodic memory pressure posted code=\(code)")
                // First three ticks cover the title/load phase, where WebContent
                // has been killed without an app memory warning; afterwards trim
                // once a minute.
                if self.periodicMemoryTicks <= 3 || self.periodicMemoryTicks % 3 == 0 {
                    DebugLog.write("periodic deep trim tick=\(self.periodicMemoryTicks)")
                    self.trimMemory()
                }
            }
            self.periodicMemoryTimer = timer
            self.periodicMemoryTicks = 0
            RunLoop.main.add(timer, forMode: .common)
            DebugLog.write("periodic memory timer started")
        }
    }

    func stopPeriodicMemoryPressure() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.periodicMemoryTimer != nil {
                DebugLog.write("periodic memory timer stopped")
            }
            self.periodicMemoryTimer?.invalidate()
            self.periodicMemoryTimer = nil
            self.periodicMemoryTicks = 0
        }
    }

    func keyDown(_ code: Int) {
        run("window.__gbKeyDown && window.__gbKeyDown(\(code));")
    }

    func keyUp(_ code: Int) {
        run("window.__gbKeyUp && window.__gbKeyUp(\(code));")
    }

    func tap(_ code: Int) {
        run("window.__gbTap && window.__gbTap(\(code));")
    }

    func inputAction(_ action: String, text: String = "") {
        run("window.__gbInputAction && window.__gbInputAction(\(jsonString(action)), \(jsonString(text)));")
    }

    func releaseAll() {
        run("window.__gbReleaseAll && window.__gbReleaseAll();")
    }

    func setPaused(_ paused: Bool) {
        run("window.__gbSetPaused && window.__gbSetPaused(\(paused ? "true" : "false"));")
    }

    func trimMemory(underPressure: Bool = false) {
        run("window.__gbTrimMemory && window.__gbTrimMemory(\(underPressure ? "true" : "false"));")
    }

    func listSnapshots(completion: @escaping ([AssistSnapshotInfo]) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let webView = self?.webView else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            webView.evaluateJavaScript("JSON.stringify(window.__gbSnapshotList ? window.__gbSnapshotList() : [])") { result, _ in
                var list: [AssistSnapshotInfo] = []
                if let json = result as? String,
                   let data = json.data(using: .utf8),
                   let decoded = try? JSONDecoder().decode([AssistSnapshotInfo].self, from: data) {
                    list = decoded
                }
                DispatchQueue.main.async { completion(list) }
            }
        }
    }

    func loadSnapshot(id: String) {
        run("window.__gbScheduleSnapshotLoad && window.__gbScheduleSnapshotLoad(\(jsonString(id)));")
    }

    private func jsonString(_ value: String) -> String {
        if let data = try? JSONEncoder().encode(value), let json = String(data: data, encoding: .utf8) {
            return json
        }
        return "\"\""
    }

    private func run(_ js: String) {
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}
