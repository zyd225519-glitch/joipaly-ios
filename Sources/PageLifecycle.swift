import Foundation

/// Tracks WebAudio/HTML media so GameBox can pause a game when the app leaves the
/// foreground and resume it on return.
enum PageLifecycle {
    static let source = #"""
(function () {
  if (window.__GAMEBOX_LIFECYCLE__) return;
  window.__GAMEBOX_LIFECYCLE__ = true;

  var contexts = [];
  var supportsWeakRef = typeof WeakRef === 'function';
  var isPaused = false;

  function liveContexts() {
    var live = [];
    contexts = contexts.filter(function (ref) {
      var ctx = supportsWeakRef ? ref.deref() : ref;
      if (!ctx || ctx.state === 'closed') return false;
      live.push(ctx);
      return true;
    });
    return live;
  }
  window.__gbAudioContextCount = function () { return liveContexts().length; };
  var suspendedByUs = [];
  var pausedMedia = [];

  var NativeAudioContext = window.AudioContext || window.webkitAudioContext;
  if (NativeAudioContext) {
    var TrackedAudioContext = function () {
      var ctx = new NativeAudioContext(...arguments);
      liveContexts();
      contexts.push(supportsWeakRef ? new WeakRef(ctx) : ctx);
      return ctx;
    };
    TrackedAudioContext.prototype = NativeAudioContext.prototype;
    try { window.AudioContext = TrackedAudioContext; } catch (e) {}
    try {
      if (window.webkitAudioContext) window.webkitAudioContext = TrackedAudioContext;
    } catch (e) {}
  }

  window.__gbSetPaused = function (paused) {
    var live = liveContexts();
    if (isPaused === !!paused) return;
    isPaused = !!paused;
    if (paused) {
      pausedMedia = [];
      try {
        var media = document.querySelectorAll('audio,video');
        for (var i = 0; i < media.length; i++) {
          var item = media[i];
          if (!item.paused) {
            try {
              item.pause();
              pausedMedia.push(item);
            } catch (e) {}
          }
        }
      } catch (e) {}

      for (var j = 0; j < live.length; j++) {
        try {
          if (live[j].state === 'running') {
            live[j].suspend();
            suspendedByUs.push(live[j]);
          }
        } catch (e) {}
      }
    } else {
      var toResume = suspendedByUs;
      suspendedByUs = [];
      for (var k = 0; k < toResume.length; k++) {
        try {
          if (toResume[k].state === 'suspended') toResume[k].resume();
        } catch (e) {}
      }
      var mediaToResume = pausedMedia;
      pausedMedia = [];
      for (var m = 0; m < mediaToResume.length; m++) {
        try {
          var p = mediaToResume[m].play();
          if (p && p.catch) p.catch(function () {});
        } catch (e) {}
      }
    }
  };
})();
"""#
}
