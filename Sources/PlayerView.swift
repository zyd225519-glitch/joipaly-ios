import SwiftUI
import WebKit

/// 全屏游戏播放器：本地 HTTP 服务 + WKWebView。
/// 本地服务让页面处于 http 源：XHR/fetch、wasm、localStorage/IndexedDB 都正常工作。
struct PlayerView: View {
    let game: Game

    @Environment(\.dismiss) private var dismiss
    @State private var server: LocalHTTPServer?
    @State private var url: URL?
    @State private var errorText: String?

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
        .onAppear { startServer() }
        .onDisappear {
            server?.stop()
            server = nil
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
      window.addEventListener('error', function (e) {
        try { console.warn('[GameBox] ' + (e.message || e)); } catch (err) {}
      });
    })();
    """
}
