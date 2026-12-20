import SwiftUI
import WebKit

/// 全屏游戏播放器：WKWebView 直接加载游戏目录里的 index.html。
/// 用 NW.js 垫片让面向桌面打包（NW.js）的 RPG Maker MV/MZ 游戏在 WebKit 下也能正常进入。
struct PlayerView: View {
    let game: Game

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            WebView(url: game.entryURL, readAccess: game.readAccessURL)
                .ignoresSafeArea()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 28))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white, .black.opacity(0.55))
                    .padding(10)
            }
        }
        .statusBar(hidden: true)
    }
}

/// WKWebView 包装。
struct WebView: UIViewRepresentable {
    let url: URL
    let readAccess: URL

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let controller = WKUserContentController()
        // 页面加载前注入 NW.js 垫片（documentStart），让 isNwjs 判断与 require('fs') 等调用不炸
        let script = WKUserScript(source: NWShims.source,
                                  injectionTime: .atDocumentStart,
                                  forMainFrameOnly: false)
        controller.addUserScript(script)
        config.userContentController = controller

        let web = WKWebView(frame: .zero, configuration: config)
        web.scrollView.bounces = false
        web.loadFileURL(url, allowingReadAccessTo: readAccess)
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// 面向 NW.js 打包的桌面版游戏在 WebKit 下需要的兜底。
enum NWShims {
    static let source = """
    (function () {
      'use strict';
      function warn(m) {
        try { console.warn('[GameBox shim] ' + m); } catch (e) {}
      }

      function fsShim() {
        return {
          readFileSync: function () { warn('fs.readFileSync 未实现，返回 null'); return null; },
          readdirSync: function () { warn('fs.readdirSync 未实现，返回 []'); return []; },
          writeFileSync: function () { warn('fs.writeFileSync 未实现'); },
          existsSync: function () { return false; },
          mkdirSync: function () {},
          statSync: function () { return null; },
          renameSync: function () {},
          unlinkSync: function () {}
        };
      }

      function pathShim() {
        return {
          join: function () {
            var parts = [];
            for (var i = 0; i < arguments.length; i++) {
              var p = String(arguments[i]);
              parts.push(p.replace(/^\\/+|\\/+$/g, ''));
            }
            return parts.join('/');
          },
          dirname: function (p) {
            var s = String(p).split('/');
            s.pop();
            return s.join('/') || '.';
          }
        };
      }

      if (typeof window.nw === 'undefined') {
        window.nw = {
          require: function (mod) {
            if (mod === 'fs') { return fsShim(); }
            if (mod === 'path') { return pathShim(); }
            warn('nw.require(' + mod + ') 未实现');
            return null;
          }
        };
      }

      if (typeof window.require === 'undefined' && typeof window.nw !== 'undefined') {
        window.require = window.nw.require;
      }

      if (typeof window.process === 'undefined') {
        window.process = {
          platform: 'nwjs',
          argv: [],
          env: {},
          cwd: function () { return ''; },
          chdir: function () {}
        };
      }

      // RPG Maker MV/MZ 的 StorageManager 在 WebKit 里需要 navigator 标准属性
      try {
        if (typeof navigator !== 'undefined') {
          if (typeof navigator.userAgent === 'undefined') {
            Object.defineProperty(navigator, 'userAgent', { get: function () { return ''; } });
          }
          if (typeof navigator.platform === 'undefined') {
            Object.defineProperty(navigator, 'platform', { get: function () { return ''; } });
          }
        }
      } catch (e) {}

      window.addEventListener('error', function (e) {
        warn(e.message);
      });
    })();
    """
}
