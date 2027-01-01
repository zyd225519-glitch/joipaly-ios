import SwiftUI
import UniformTypeIdentifiers
import Foundation

struct LibraryView: View {
    @EnvironmentObject var store: GameStore

    @State private var importing = false
    @State private var showingWindowsProbes = false
    @StateObject private var importFlow = GameImportFlow()
    @State private var importError: String?
    @State private var playing: Game?
    @State private var renaming: Game?
    @State private var newName = ""
    @State private var activeSheet: LibrarySheet?
    @State private var showingRenpyAlert = false
    @State private var renpyGameToLaunch: Game?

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
                        Text("导入 RPG Maker XP/VX/VX Ace/MV/MZ、Tyrano、HTML5、Ren'Py 或 Windows x64 Unity 游戏文件夹或 ZIP/APK/7Z/RAR 压缩包")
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
                                if game.isNative {
                                    renpyGameToLaunch = game
                                    showingRenpyAlert = true
                                } else {
                                    playing = game
                                }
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
                    if #available(iOS 18.0, *) {
                        Button { showingWindowsProbes = true } label: {
                            Image(systemName: "stethoscope")
                        }
                        .accessibilityLabel("Windows 引擎诊断")
                    }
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
        .confirmationDialog("Windows 引擎诊断（选择后退出，重新打开 GameBox）", isPresented: $showingWindowsProbes, titleVisibility: .visible) {
            ForEach(WindowsProbe.allCases) { probe in
                Button(probe.title) {
                    do { try probe.stageAndLaunch() }
                    catch { importError = error.localizedDescription }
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
                      allowedContentTypes: [.item, .folder],
                      allowsMultipleSelection: false) { result in
            handleImport(result)
        }
        .overlay {
            if store.isImporting {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在导入并解压，大包可能需要几分钟…")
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
        .sheet(item: $importFlow.request) { request in
            GameImportPasswordView(flow: importFlow, store: store, request: request, onSuccess: {})
        }
        .onReceive(importFlow.$error) { error in
            if let error { importError = error; importFlow.error = nil }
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
        .alert("启动原生游戏", isPresented: $showingRenpyAlert) {
            Button("取消", role: .cancel) { renpyGameToLaunch = nil }
            Button("退出并重启") {
                if let game = renpyGameToLaunch { enterNativeMode(game) }
            }
        } message: {
            Text("“\(renpyGameTitle)”需要以原生引擎模式重新打开 GameBox。点击“退出并重启”后应用会退出，请手动重新打开 GameBox。")
        }
    }

    private var renpyGameTitle: String {
        renpyGameToLaunch?.name ?? "Ren'Py 游戏"
    }

    private func enterNativeMode(_ game: Game) {
        if game.engine == "unitywin64" {
            guard #available(iOS 18.0, *) else {
                importError = "Windows Unity 引擎需要 iOS 18 或更新系统"
                return
            }
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let base = docs.path + "/"
            let path = game.directory.standardizedFileURL.path
            guard path.hasPrefix(base), game.entry.hasPrefix("drive_c/GameBoxGame/") else {
                importError = "Windows 游戏目录无效"; return
            }
            let target = ["prefix": String(path.dropFirst(base.count)), "entry": game.entry]
            do {
                let data = try JSONSerialization.data(withJSONObject: target)
                try data.write(to: docs.appendingPathComponent("windows_target.json"), options: .atomic)
                try Data("1".utf8).write(to: docs.appendingPathComponent("windows_mode"), options: .atomic)
                fflush(stdout)
                exit(0)
            } catch { importError = error.localizedDescription }
            return
        }
        if let version = game.rgssVersion {
            guard #available(iOS 17.0, *) else {
                importError = "原生 RPG Maker XP/VX/VX Ace 引擎需要 iOS 17 或更新系统"
                return
            }
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let prefix = docs.path + "/"
            let folder = game.entryURL.deletingLastPathComponent().standardizedFileURL.path
            guard folder.hasPrefix(prefix) else { importError = "游戏目录无效"; return }
            let target: [String: Any] = ["directory": String(folder.dropFirst(prefix.count)),
                                         "version": version, "gameID": game.id.uuidString,
                                         "ini": game.entryURL.lastPathComponent]
            do {
                let data = try JSONSerialization.data(withJSONObject: target)
                try data.write(to: docs.appendingPathComponent("rgss_target.json"), options: .atomic)
                try Data("1".utf8).write(to: docs.appendingPathComponent("rgss_mode"), options: .atomic)
                fflush(stdout)
                exit(0)
            } catch { importError = error.localizedDescription }
            return
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let targetPath = game.directory.path
        let docsPath = docs.path.hasSuffix("/") ? docs.path : docs.path + "/"
        let target = targetPath.hasPrefix(docsPath) ? String(targetPath.dropFirst(docsPath.count)) : targetPath
        try? Data(target.utf8).write(to: docs.appendingPathComponent("renpy_target"), options: .atomic)
        try? Data("1".utf8).write(to: docs.appendingPathComponent("renpy_mode"), options: .atomic)
        fflush(stdout)
        exit(0)
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            importFlow.begin(url, store: store, onSuccess: {})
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
