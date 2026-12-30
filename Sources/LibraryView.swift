import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Foundation

struct LibraryView: View {
    @EnvironmentObject var store: GameStore

    @State private var importing = false
    @State private var importError: String?
    @State private var playing: Game?
    @State private var renaming: Game?
    @State private var newName = ""
    @State private var activeSheet: LibrarySheet?
    @State private var showingNativeRestart = false
    @State private var nativeGameToRestart: Game?
    @State private var nativeBusy = false

    var body: some View {
        NavigationView {
            Group {
                if store.games.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "gamecontroller")
                            .font(.system(size: 44))
                            .foregroundColor(.secondary)
                        Text("还没有游戏")
                            .font(.headline)
                        Text("导入 RPG Maker XP/VX/VX Ace/MV/MZ、Tyrano、HTML5 或 Ren'Py 游戏的 zip/apk")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        Button("导入游戏") { importing = true }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        ForEach(store.games) { game in
                            Button {
                                openGame(game)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(game.name).font(.body)
                                        Text(game.engineLabel + (game.usesModCompat ? " · Mod 兼容" : ""))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "play.circle.fill")
                                        .font(.title2)
                                }
                            }
                            .contextMenu {
                                if !game.isNative {
                                    Button {
                                        store.setModCompat(game, enabled: !game.usesModCompat)
                                    } label: {
                                        Label(game.usesModCompat ? "关闭 Mod 兼容模式" : "开启 Mod 兼容模式",
                                              systemImage: "puzzlepiece.extension")
                                    }
                                }
                                Button {
                                    store.update(game) { $0.assistGamepad = !game.showsAssistGamepad }
                                } label: {
                                    Label(game.showsAssistGamepad ? "隐藏虚拟手柄" : "显示虚拟手柄",
                                          systemImage: "gamecontroller")
                                }
                                Button {
                                    renaming = game
                                    newName = game.name
                                } label: {
                                    Label("重命名", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    store.delete(game)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("GameBox")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        activeSheet = .localFiles
                    } label: {
                        Image(systemName: "folder")
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        activeSheet = .settings
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    Button {
                        importing = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .localFiles:
                LocalFilesView()
                    .environmentObject(store)
            case .settings:
                SettingsView(store: store)
            }
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [.item],
                      allowsMultipleSelection: false) { result in
            handleImport(result)
        }
        .overlay {
            if store.isImporting || nativeBusy {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 10) {
                        ProgressView()
                        Text(nativeBusy ? "正在启动原生引擎…" : "正在导入并解压，大包可能需要几分钟…")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    .padding(18)
                    .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
                }
            }
        }
        .alert("导入失败", isPresented: .init(get: { importError != nil },
                                             set: { if !$0 { importError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
        .fullScreenCover(item: $playing) { game in
            PlayerView(game: game, store: store)
        }
        .alert("重命名", isPresented: .init(get: { renaming != nil },
                                            set: { if !$0 { renaming = nil } })) {
            TextField("名称", text: $newName)
            Button("保存") {
                if let g = renaming { store.rename(g, to: newName) }
                renaming = nil
            }
            Button("取消", role: .cancel) { renaming = nil }
        } message: {
            Text("给这个游戏起个名字")
        }
        .alert("重新启动原生运行时", isPresented: $showingNativeRestart) {
            Button("取消", role: .cancel) { nativeGameToRestart = nil }
            Button("退出并重启") {
                if let game = nativeGameToRestart { prepareAndLaunch(game, restart: true) }
                nativeGameToRestart = nil
            }
        } message: {
            Text("本次 GameBox 进程已经结束过这一原生运行时的游戏。为避免 Ruby 或 Python 状态残留，请重新打开 GameBox。")
        }
        .onAppear {
            let pending = gb_native_take_pending()
            if pending != 0 { runNative(mode: pending) }
        }
    }

    private func openGame(_ game: Game) {
        guard !nativeBusy, !store.isImporting else { return }
        if !game.isNative {
            playing = game
            return
        }
        let mode: Int32 = game.rgssVersion != nil ? 1 : 2
        if mode == 1 {
            guard #available(iOS 17.0, *) else {
                importError = "原生 RPG Maker XP/VX/VX Ace 引擎需要 iOS 17 或更新系统"
                return
            }
        }
        if gb_native_can_start(mode) == 0 {
            nativeGameToRestart = game
            showingNativeRestart = true
            return
        }
        prepareAndLaunch(game, restart: false)
    }

    private func prepareAndLaunch(_ game: Game, restart: Bool) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let prefix = docs.path + "/"
        let target = game.rgssVersion != nil ? game.entryURL.deletingLastPathComponent() : game.directory
        let path = target.standardizedFileURL.path
        guard path.hasPrefix(prefix) else { importError = "游戏目录无效"; return }
        let relative = String(path.dropFirst(prefix.count))
        let mode: Int32 = game.rgssVersion != nil ? 1 : 2
        do {
            if let version = game.rgssVersion {
                let info: [String: Any] = ["directory": relative, "version": version,
                                           "gameID": game.id.uuidString, "ini": game.entryURL.lastPathComponent]
                try JSONSerialization.data(withJSONObject: info)
                    .write(to: docs.appendingPathComponent("rgss_target.json"), options: .atomic)
            } else {
                try Data(relative.utf8).write(to: docs.appendingPathComponent("renpy_target"), options: .atomic)
            }
            if restart {
                let marker = mode == 1 ? "rgss_mode" : "renpy_mode"
                try Data("1".utf8).write(to: docs.appendingPathComponent(marker), options: .atomic)
                fflush(stdout)
                exit(0)
            }
            runNative(mode: mode)
        } catch { importError = error.localizedDescription }
    }

    private func runNative(mode: Int32) {
        guard !nativeBusy else { return }
        nativeBusy = true
        // SDL must own the main thread, but not a main-dispatch block. It
        // pumps UIKit events during play; the run-loop timer is its entry.
        Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { _ in
            DebugLog.write("native play begin mode=\(mode) GameBox=\(AppInfo.versionLine)")
            let status = gb_native_play(mode)
            store.refreshFromDisk()
            nativeBusy = false
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                if #available(iOS 16.0, *) {
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
                }
            }
            GBAppDelegate.restoreLibraryAudio()
            DebugLog.write("native play end mode=\(mode) result=\(status)")
            if status != 0 { importError = "原生引擎已结束（返回码 \(status)）。可在诊断日志查看原因。" }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            Task {
                do {
                    _ = try await store.importArchiveAsync(from: url, displayName: url.lastPathComponent)
                } catch {
                    importError = error.localizedDescription
                }
                if accessing { url.stopAccessingSecurityScopedResource() }
            }
        } catch {
            importError = error.localizedDescription
        }
    }
}

private enum LibrarySheet: String, Identifiable {
    case localFiles
    case settings

    var id: String { rawValue }
}
