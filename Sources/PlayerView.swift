import SwiftUI
import UIKit
import WebKit

/// 全屏游戏播放器：本地 HTTP 服务 + WKWebView。
/// 本地服务让页面处于 http 源：XHR/fetch、wasm、localStorage/IndexedDB 都正常工作。
struct PlayerView: View {
    let game: Game
    @ObservedObject var store: GameStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var server: LocalHTTPServer?
    @State private var url: URL?
    @State private var errorText: String?
    @State private var rotated = false
    @StateObject private var webController = WebController()
    @State private var showGameMenu = false
    @State private var showAssistSettings = false
    @State private var showFullKeyboard = false

    private var currentGame: Game {
        store.games.first(where: { $0.id == game.id }) ?? game
    }

    private var usesRpgSaveResume: Bool {
        game.engine == "rpgmv" || game.engine == "rpgmz"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            gameContent
            topBar
        }
        .statusBar(hidden: true)
        .overlay { gamepadOverlay }
        .overlay(alignment: .bottom) { keyboardOverlay }
        .overlay(alignment: .top) { gameMenuOverlay }
        .overlay { settingsOverlay }
        .onChange(of: showGameMenu) { _ in webController.releaseAll() }
        .onChange(of: showFullKeyboard) { _ in webController.releaseAll() }
        .onChange(of: showAssistSettings) { _ in webController.releaseAll() }
        .onChange(of: scenePhase) { phase in
            handleScenePhase(phase)
        }
        .onAppear { startServer() }
        .onDisappear {
            webController.releaseAll()
            webController.setPaused(true)
            webController.clearBackgroundSnapshot()
            server?.stop()
            server = nil
            if rotated {
                restorePortrait()
            }
        }
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            webController.setPaused(false)
        case .inactive, .background:
            webController.releaseAll()
            webController.setPaused(true)
            webController.takeBackgroundSnapshot()
        @unknown default:
            break
        }
    }

    private func exitGame() {
        webController.releaseAll()
        webController.clearBackgroundSnapshot()
        dismiss()
    }

    @ViewBuilder
    private var gameContent: some View {
        if let url {
            WebView(url: url, controller: webController, enableResume: usesRpgSaveResume)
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
        } else {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在启动…").foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var topBar: some View {
        VStack {
            ZStack {
                HStack {
                    Button {
                        exitGame()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 28))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.white, .black.opacity(0.55))
                            .padding(10)
                    }
                    Spacer()
                    if url != nil {
                        HStack(spacing: 0) {
                            Button {
                                showFullKeyboard.toggle()
                                showGameMenu = false
                                showAssistSettings = false
                            } label: {
                                topBarIcon("keyboard", active: showFullKeyboard)
                            }
                            Button {
                                showAssistSettings = true
                                showGameMenu = false
                                showFullKeyboard = false
                            } label: {
                                topBarIcon("gearshape.fill")
                            }
                        }
                    }
                }

                if url != nil {
                    Button {
                        showGameMenu.toggle()
                    } label: {
                        Image(systemName: showGameMenu ? "chevron.up.circle.fill" : "chevron.down.circle.fill")
                            .font(.system(size: 26))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.white, .black.opacity(0.55))
                            .padding(8)
                    }
                }
            }
            Spacer()
        }
    }

    private func topBarIcon(_ name: String, active: Bool = false) -> some View {
        Image(systemName: name)
            .font(.system(size: 26))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(active ? Color.accentColor : Color.white, Color.black.opacity(0.55))
            .padding(8)
    }

    @ViewBuilder
    private var gamepadOverlay: some View {
        if url != nil,
           currentGame.showsAssistGamepad,
           !showAssistSettings,
           !showGameMenu,
           !showFullKeyboard {
            VirtualGamepadOverlay(controller: webController, game: currentGame)
        }
    }

    @ViewBuilder
    private var keyboardOverlay: some View {
        if showFullKeyboard {
            FullKeyboardPanel(controller: webController) {
                showFullKeyboard = false
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private var gameMenuOverlay: some View {
        if showGameMenu {
            AssistGameMenu(
                gamepadVisible: currentGame.showsAssistGamepad,
                onResume: { showGameMenu = false },
                onFullKeyboard: {
                    showGameMenu = false
                    showFullKeyboard.toggle()
                },
                onSettings: {
                    showGameMenu = false
                    showFullKeyboard = false
                    showAssistSettings = true
                },
                onToggleGamepad: {
                    let next = !currentGame.showsAssistGamepad
                    store.update(game) { $0.assistGamepad = next }
                    showGameMenu = false
                },
                onRotate: {
                    showGameMenu = false
                    rotateToLandscape()
                },
                onExit: { exitGame() }
            )
            .padding(.top, 58)
        }
    }

    @ViewBuilder
    private var settingsOverlay: some View {
        if showAssistSettings {
            GeometryReader { geometry in
                ZStack {
                    Color.black.opacity(0.45)
                        .ignoresSafeArea()
                        .onTapGesture { showAssistSettings = false }
                    AssistSettingsView(store: store, game: game) {
                        showAssistSettings = false
                    }
                    .frame(width: max(280, min(560, geometry.size.width - 32)),
                           height: max(240, min(390, geometry.size.height - 32)))
                }
            }
        }
    }

    /// 用户点右上角旋转按钮时才切横屏，避免在 fullScreenCover 呈现过程中旋转导致黑屏。
    private func rotateToLandscape() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        rotated = true
        if #available(iOS 16.0, *) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { error in
                DebugLog.write("rotate request error=\(error)")
            }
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
        let useModCompat = game.usesModCompat
        DebugLog.write("startServer port=\(game.tcpPort) root=\(game.readAccessURL.path) modCompat=\(useModCompat)")
        let s = LocalHTTPServer(root: game.readAccessURL, port: game.tcpPort, modCompat: useModCompat)
        s.start { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let u):
                    DebugLog.write("server ready \(u.absoluteString)")
                    self.server = s
                    self.url = u
                case .failure(let e):
                    DebugLog.write("server failed \(e)")
                    self.errorText = e.localizedDescription
                }
            }
        }
    }
}

/// 把关键调试信息写到 Documents/gamebox-debug.log，方便通过 USB 拉取。
/// 写入在后台队列缓冲合并，避免高频 JS 日志阻塞主线程。
enum DebugLog {
    static let fileURL: URL = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("gamebox-debug.log")

    private static let queue = DispatchQueue(label: "gamebox.debuglog", qos: .utility)
    private static var buffer = ""
    private static var flushScheduled = false

    static func write(_ message: String) {
        queue.async {
            buffer += "[\(Date())] \(message)\n"
            if buffer.utf8.count >= 64 * 1024 {
                flush()
            } else if !flushScheduled {
                flushScheduled = true
                queue.asyncAfter(deadline: .now() + 0.5) {
                    flushScheduled = false
                    flush()
                }
            }
        }
    }

    private static func flush() {
        guard !buffer.isEmpty else { return }
        let data = Data(buffer.utf8)
        buffer = ""
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            handle.seekToEndOfFile()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

/// WKWebView 包装。
struct WebView: UIViewRepresentable {
    let url: URL
    let controller: WebController
    let enableResume: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(enableResume: enableResume)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "gblog")
        let script = WKUserScript(source: NWShims.source,
                                  injectionTime: .atDocumentStart,
                                  forMainFrameOnly: false)
        contentController.addUserScript(script)
        let logForwarder = WKUserScript(source: JSLogForwarder.source,
                                        injectionTime: .atDocumentStart,
                                        forMainFrameOnly: true)
        contentController.addUserScript(logForwarder)
        let assist = WKUserScript(source: AssistInput.source,
                                  injectionTime: .atDocumentStart,
                                  forMainFrameOnly: true)
        contentController.addUserScript(assist)
        let lifecycle = WKUserScript(source: PageLifecycle.source,
                                     injectionTime: .atDocumentStart,
                                     forMainFrameOnly: true)
        contentController.addUserScript(lifecycle)
        if enableResume {
            let resume = WKUserScript(source: PageResume.source,
                                      injectionTime: .atDocumentStart,
                                      forMainFrameOnly: true)
            contentController.addUserScript(resume)
        }
        config.userContentController = contentController

        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.scrollView.bounces = false
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.backgroundColor = .black
        web.backgroundColor = .black
        controller.webView = web
        DebugLog.write("makeUIView url=\(url.absoluteString)")
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private let enableResume: Bool
        private var terminationReloads = 0
        private var isRecoveryReload = false

        init(enableResume: Bool) {
            self.enableResume = enableResume
            super.init()
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.name == "gblog" else { return }
            DebugLog.write("web: \(message.body)")
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DebugLog.write("nav start")
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            if enableResume && isRecoveryReload {
                webView.evaluateJavaScript("window.__gbAllowResume = true;", completionHandler: nil)
            }
            DebugLog.write("nav commit")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if enableResume {
                if isRecoveryReload {
                    webView.evaluateJavaScript("window.__gbAllowResume = true;", completionHandler: nil)
                    isRecoveryReload = false
                } else {
                    // Fresh game launch / ordinary navigation: discard any stale
                    // resume snapshot instead of surprisingly restoring an old state.
                    webView.evaluateJavaScript("window.__gbClearBackgroundSnapshot && window.__gbClearBackgroundSnapshot();", completionHandler: nil)
                }
            }
            terminationReloads = 0
            DebugLog.write("nav finish url=\(webView.url?.absoluteString ?? "nil")")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                let js = "var d=document.getElementById('gbdiag'); var c=document.getElementById('gameCanvas'); 'title=' + document.title + ' ; diag=' + (d ? d.textContent.split('\\n').join(' | ') : 'none') + ' ; canvas=' + (c ? c.width + 'x' + c.height + ' style ' + c.style.width + 'x' + c.style.height : 'none') + ' ; body=' + (document.body ? document.body.innerText.slice(0,200) : 'nobody');"
                webView.evaluateJavaScript(js) { result, error in
                    DebugLog.write("js result=\(String(describing: result)) err=\(String(describing: error))")
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            DebugLog.write("nav didFail \(error)")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            DebugLog.write("nav didFailProvisional \(error)")
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            DebugLog.write("webContentProcessDidTerminate reloads=\(terminationReloads)")
            guard terminationReloads < 3 else {
                DebugLog.write("webContentProcessDidTerminate giving up")
                return
            }
            terminationReloads += 1
            isRecoveryReload = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                webView.reload()
            }
        }
    }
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
