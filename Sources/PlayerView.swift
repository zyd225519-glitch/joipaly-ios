import SwiftUI
import UIKit
import WebKit
import Combine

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
    @ObservedObject private var appSettings = AppSettings.shared

    private var supportsSnapshotHistory: Bool {
        game.engine == "rpgmv" || game.engine == "rpgmz"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            gameContent
        }
        .statusBar(hidden: true)
        .overlay {
            AssistOverlayHost(store: store,
                              game: game,
                              controller: webController,
                              snapshotController: webController,
                              isLoaded: url != nil,
                              onExit: { exitGame() },
                              onRotate: { rotateToLandscape() })
        }
        .onChange(of: scenePhase) { phase in
            handleScenePhase(phase)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            DebugLog.write("memory warning: trimming image cache")
            webController.trimMemory(underPressure: true)
            let pressureCode = gb_webkit_memory_pressure(1)
            if let webView = webController.webView {
                gb_webkit_trim_caches(webView, webView.configuration.processPool, 1)
            }
            gb_host_release_memory()
            DebugLog.write("memory warning: webkit pressure posted code=\(pressureCode)")
        }
        .onAppear {
            DebugLog.write("player start \(game.name) engine=\(game.engine) GameBox=\(AppInfo.versionLine)")
            if scenePhase == .active {
                webController.startPeriodicMemoryPressure()
            }
            startServer()
        }
        .onDisappear {
            webController.releaseAll()
            webController.setPaused(true)
            webController.stopPeriodicMemoryPressure()
            server?.stop()
            server = nil
            url = nil
            if rotated {
                restorePortrait()
            }
        }
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            webController.setPaused(false)
            webController.startPeriodicMemoryPressure()
        case .inactive:
            webController.releaseAll()
            webController.setPaused(true)
            webController.stopPeriodicMemoryPressure()
        case .background:
            webController.releaseAll()
            webController.setPaused(true)
            webController.stopPeriodicMemoryPressure()
            // Drop unreferenced decoded images before iOS has to reclaim the
            // WebContent process. No game-state snapshot is taken or restored.
            webController.trimMemory()
            let pressureCode = gb_webkit_memory_pressure(0)
            if let webView = webController.webView {
                gb_webkit_trim_caches(webView, webView.configuration.processPool, 1)
            }
            gb_host_release_memory()
            DebugLog.write("background: webkit pressure posted code=\(pressureCode)")
        @unknown default:
            break
        }
    }

    private func exitGame() {
        webController.releaseAll()
        dismiss()
    }

    @ViewBuilder
    private var gameContent: some View {
        if let url {
            WebView(url: url, controller: webController,
                    profile: appSettings.profile, skipHeavyMods: appSettings.skipHeavyMods,
                    enableSnapshotHistory: supportsSnapshotHistory)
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
        server = s
        errorText = nil
        s.start { result in
            DispatchQueue.main.async {
                guard self.server === s else { return }
                switch result {
                case .success(let u):
                    DebugLog.write("server ready \(u.absoluteString)")
                    self.url = u
                case .failure(let e):
                    s.stop()
                    self.server = nil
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

    /// Queue a final flush and read the whole log. Used by the in-app
    /// diagnostics exporter.
    static func fullText() -> String {
        queue.sync {
            flush()
            guard let data = try? Data(contentsOf: fileURL) else { return "" }
            return String(data: data, encoding: .utf8) ?? ""
        }
    }

    /// Read only the most recent lines for the diagnostics preview.
    static func recentText(maxLines: Int = 200) -> String {
        guard maxLines > 0 else { return fullText() }
        return queue.sync {
            flush()
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return "" }
            defer { try? handle.close() }
            do {
                let end = try handle.seekToEnd()
                let start = end > 512 * 1024 ? end - 512 * 1024 : 0
                try handle.seek(toOffset: start)
                let data = try handle.readToEnd() ?? Data()
                var lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
                if start > 0 && !lines.isEmpty { lines.removeFirst() }
                return lines.suffix(maxLines).joined(separator: "\n")
            } catch {
                return ""
            }
        }
    }

    static func sizeBytes() -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? NSNumber else {
            return 0
        }
        return size.int64Value
    }

    static func clear() {
        queue.sync {
            buffer = ""
            flushScheduled = false
            try? Data().write(to: fileURL, options: .atomic)
        }
    }
}

/// WKWebView 包装。
struct WebView: UIViewRepresentable {
    let url: URL
    let controller: WebController
    let profile: MemoryProfile
    let skipHeavyMods: Bool
    let enableSnapshotHistory: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let contentController = WKUserContentController()
        let flags = WKUserScript(source: "window.__GAMEBOX_PROFILE__ = '\(profile.rawValue)'; window.__GAMEBOX_SKIP_MODS__ = \(skipHeavyMods ? "true" : "false");",
                                 injectionTime: .atDocumentStart,
                                 forMainFrameOnly: true)
        contentController.addUserScript(flags)
        // Automatic snapshot restore is intentionally retired: reload to the title
        // screen and let the game load its real save slot instead. Remove any old
        // snapshot left behind by earlier GameBox versions.
        let staleSnapshotCleanup = WKUserScript(
            source: "try{localStorage.removeItem('__gamebox_bg_snapshot_v1');}catch(e){}try{indexedDB.deleteDatabase('__gamebox_bg_resume_v1');}catch(e){}",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true)
        contentController.addUserScript(staleSnapshotCleanup)
        let memoryTuning = WKUserScript(source: PageMemoryTuning.source,
                                        injectionTime: .atDocumentStart,
                                        forMainFrameOnly: true)
        contentController.addUserScript(memoryTuning)
        contentController.addUserScript(WKUserScript(source: PageResourceMaintenance.source,
                                                      injectionTime: .atDocumentStart,
                                                      forMainFrameOnly: true))
        if enableSnapshotHistory {
            let history = WKUserScript(source: PageSnapshotHistory.source,
                                       injectionTime: .atDocumentStart,
                                       forMainFrameOnly: true)
            contentController.addUserScript(history)
        }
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
        config.userContentController = contentController

        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.scrollView.bounces = false
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.backgroundColor = .black
        web.backgroundColor = .black
        controller.webView = web
        controller.startPeriodicMemoryPressure()
        DebugLog.write("makeUIView url=\(url.absoluteString)")
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        if coordinator.controller?.webView === uiView {
            coordinator.controller?.stopPeriodicMemoryPressure()
            coordinator.controller?.webView = nil
        }
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "gblog")
        uiView.configuration.userContentController.removeAllUserScripts()
        gb_webkit_trim_caches(uiView, uiView.configuration.processPool, 1)
        gb_host_release_memory()
        DebugLog.write("web session closed; view and transient caches released")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var controller: WebController?
        private var terminationTimes: [Date] = []

        init(controller: WebController) {
            self.controller = controller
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
            DebugLog.write("nav commit")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            controller?.startPeriodicMemoryPressure()
            DebugLog.write("nav finish url=\(webView.url?.absoluteString ?? "nil")")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak webView] in
                guard let webView = webView, webView.navigationDelegate != nil else { return }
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
            let now = Date()
            terminationTimes.removeAll { now.timeIntervalSince($0) > 120 }
            guard terminationTimes.count < 3 else {
                DebugLog.write("webContentProcessDidTerminate giving up")
                return
            }
            terminationTimes.append(now)
            DebugLog.write("termination hostFootprintMiB=\(gb_host_memory_footprint() / 1048576) hostHeadroomMiB=\(gb_host_available_memory() / 1048576)")
            DebugLog.write("webContentProcessDidTerminate reloads=\(terminationTimes.count); reloading to title without snapshot restore")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak webView] in
                guard let webView = webView, webView.navigationDelegate != nil else { return }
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
