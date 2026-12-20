import SwiftUI
import UniformTypeIdentifiers
import Foundation

struct LibraryView: View {
    @EnvironmentObject var store: GameStore

    @State private var importing = false
    @State private var importError: String?
    @State private var playing: Game?
    @State private var renaming: Game?
    @State private var newName = ""
    @State private var showingLocalFiles = false
    @State private var showingRenpyAlert = false
    @State private var hasRenpyGame = false

    var body: some View {
        NavigationView {
            Group {
                if store.games.isEmpty && !hasRenpyGame {
                    VStack(spacing: 12) {
                        Image(systemName: "gamecontroller")
                            .font(.system(size: 44))
                            .foregroundColor(.secondary)
                        Text("还没有游戏")
                            .font(.headline)
                        Text("导入 RPG Maker MV/MZ、Tyrano 或任意 HTML5 游戏的 zip/apk")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        Button("导入游戏") { importing = true }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        if hasRenpyGame {
                            Section {
                                Button {
                                    showingRenpyAlert = true
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("Ren'Py 游戏")
                                                .font(.body)
                                            Text("Documents/renpygame")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "play.circle.fill")
                                            .font(.title2)
                                    }
                                }
                            } footer: {
                                Text("点击后 GameBox 会退出，重新打开即可进入 Ren'Py 模式。")
                            }
                        }
                        ForEach(store.games) { game in
                            Button {
                                playing = game
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(game.name).font(.body)
                                        Text(game.engineLabel)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "play.circle.fill")
                                        .font(.title2)
                                }
                            }
                            .contextMenu {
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
                        showingLocalFiles = true
                    } label: {
                        Image(systemName: "folder")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        importing = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .sheet(isPresented: $showingLocalFiles) {
            LocalFilesView()
                .environmentObject(store)
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [.item],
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
        .fullScreenCover(item: $playing) { game in
            PlayerView(game: game)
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
        .onAppear {
            refreshRenpyState()
        }
        .alert("启动 Ren'Py 游戏", isPresented: $showingRenpyAlert) {
            Button("取消", role: .cancel) {}
            Button("退出并重启") { enterRenpyMode() }
        } message: {
            Text("Ren'Py 游戏需要以 Ren'Py 模式重新打开 GameBox。点击“退出并重启”后应用会退出，请手动重新打开 GameBox。")
        }
    }

    private func refreshRenpyState() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        hasRenpyGame = FileManager.default.fileExists(
            atPath: docs.appendingPathComponent("renpygame/game/script.rpyc").path
        )
    }

    private func enterRenpyMode() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? Data("1".utf8).write(to: docs.appendingPathComponent("renpy_mode"), options: .atomic)
        fflush(stdout)
        exit(0)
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
