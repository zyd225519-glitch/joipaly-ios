import SwiftUI
import UIKit
import WebKit

/// 全屏游戏播放器：本地 HTTP 服务 + WKWebView。
/// 本地服务让页面处于 http 源：XHR/fetch、wasm、localStorage/IndexedDB 都正常工作。
struct PlayerView: View {
    let game: Game

    @Environment(\.dismiss) private var dismiss
    @State private var server: LocalHTTPServer?
    @State private var url: URL?
    @State private var errorText: String?
    @State private var forcedLandscape = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let url {
                WebView(url: url)
                    .ignoresSafeArea()
            } else if let errorText {
                VStack(spacing: 12) {
                    Text("无法启动游戏").font(.headline)
                    Text(errorText)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在启动…").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
            }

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
        .background(Color.black)
        .statusBar(hidden: true)
        .onAppear {
            startServer()
            if game.engine != "html5" {
                forceLandscape()
            }
        }
        .onDisappear {
            server?.stop()
            server = nil
            if forcedLandscape {
                restorePortrait()
            }
        }
    }

    private func forceLandscape() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        forcedLandscape = true
        if #available(iOS 16.0, *) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { _ in }
        } else {
            UIDevice.current.setValue(UIInterfaceOrientation.landscapeRight.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    private func restorePortrait() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        if #available(iOS 16.0, *) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
        } else {
            UIDevice.current.setValue(UIInterfaceOrientation.portrait.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    private func startServer() {
        guard server == nil else { return }
        let s = LocalHTTPServer(root: game.readAccessURL, port: game.tcpPort)
        s.start { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let u):
                    self.server = s
                    self.url = u
                case .failure(let e):
                    self.errorText = e.localizedDescription
                }
            }
        }
    }
}

/// WKWebView 包装。
struct WebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let controller = WKUserContentController()
        let script = WKUserScript(source: NWShims.source,
                                  injectionTime: .atDocumentStart,
                                  forMainFrameOnly: false)
        controller.addUserScript(script)
        config.userContentController = controller

        let web = WKWebView(frame: .zero, configuration: config)
        web.scrollView.bounces = false
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.backgroundColor = .black
        web.backgroundColor = .black
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// 浏览器模式垫片：不再伪造 NW.js（伪造 process/nw 会让 NW.js 游戏误判环境后崩溃）。
/// 普通浏览器模式下 RPG Maker MV/MZ 会用 localStorage/IndexedDB，ModLoader 会走 XHR 回退。
enum NWShims {
    static let source = """
    (function () {
      'use strict';
      window.__GAMEBOX__ = true;

      function applyViewport() {
        var head = document.head;
        if (!head) return false;
        var metas = head.querySelectorAll('meta[name="viewport"]');
        for (var i = 0; i < metas.length; i++) { metas[i].parentNode.removeChild(metas[i]); }
        var meta = document.createElement('meta');
        meta.name = 'viewport';
        meta.content = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no, viewport-fit=cover';
        head.appendChild(meta);
        if (!document.getElementById('gameboxFitStyle')) {
          var style = document.createElement('style');
          style.id = 'gameboxFitStyle';
          style.textContent = 'html,body{margin:0!important;padding:0!important;width:100%!important;height:100%!important;overflow:hidden;background:#000;-webkit-user-select:none;user-select:none;-webkit-touch-callout:none;-webkit-tap-highlight-color:transparent;}';
          head.appendChild(style);
        }
        return true;
      }
      if (!applyViewport()) {
        var vpTimer = setInterval(function () {
          if (applyViewport()) clearInterval(vpTimer);
        }, 20);
      }
      document.addEventListener('DOMContentLoaded', function () {
        applyViewport();
      }, { once: true });

      // RPG Maker MZ 在移动浏览器模式下只用 90% 屏幕高度；这里改成占满整个屏幕。
      var fitTimer = setInterval(function () {
        if (typeof Graphics === 'undefined' || !Graphics || Graphics.__gameboxFullscreen) return;
        if (typeof Graphics._stretchWidth !== 'function' || typeof Graphics._stretchHeight !== 'function') return;
        Graphics.__gameboxFullscreen = true;
        Graphics._stretchWidth = function () { return document.documentElement.clientWidth; };
        Graphics._stretchHeight = function () { return document.documentElement.clientHeight; };
        clearInterval(fitTimer);
      }, 20);
      setTimeout(function () { clearInterval(fitTimer); }, 30000);

      window.addEventListener('error', function (e) {
        try { console.warn('[GameBox] ' + (e.message || e)); } catch (err) {}
      });
    })();
    """
}
