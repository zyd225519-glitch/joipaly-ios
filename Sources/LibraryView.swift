import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var store: GameStore

    @State private var importing = false
    @State private var importError: String?
    @State private var playing: Game?
    @State private var renaming: Game?
    @State private var newName = ""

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
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        importing = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [.zip, UTType(filenameExtension: "apk") ?? .data],
                      allowsMultipleSelection: false) { result in
            handleImport(result)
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
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            guard let url = urls.first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            _ = try store.importArchive(from: url, displayName: url.lastPathComponent)
        } catch {
            importError = error.localizedDescription
        }
    }
}
