import SwiftUI
import Foundation

/// 列出 GameBox 自己 Documents 目录里的 zip/apk，点一下直接导入。
/// 不经过系统文件选择器，避开 LiveContainer 里 UIDocumentPicker 回调丢失的问题。
struct LocalFilesView: View {
    @EnvironmentObject var store: GameStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var importFlow = GameImportFlow()
    @State private var files: [URL] = []
    @State private var errorText: String?

    var body: some View {
        NavigationView {
            Group {
                if files.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "tray")
                            .font(.system(size: 42))
                            .foregroundColor(.secondary)
                        Text("没有待导入的游戏")
                            .font(.headline)
                        Text("将压缩包放进 Documents，或将游戏文件夹放进 Documents/Import，然后重新打开此页面")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                } else {
                    List(files, id: \.self) { url in
                        Button {
                            startImport(url)
                        } label: {
                            HStack {
                                Image(systemName: isFolder(url) ? "folder" : "doc.zipper")
                                Text(url.lastPathComponent)
                                    .lineLimit(1)
                                Spacer()
                                Text(sizeText(url))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .disabled(store.isImporting)
                    }
                }
            }
            .navigationTitle("App 文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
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
            .onAppear { loadFiles() }
            .sheet(item: $importFlow.request) { request in
                GameImportPasswordView(flow: importFlow, store: store, request: request, onSuccess: { dismiss() })
            }
            .onReceive(importFlow.$error) { error in
                if let error { errorText = error; importFlow.error = nil }
            }
            .alert("导入失败", isPresented: Binding(
                get: { errorText != nil },
                set: { if !$0 { errorText = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorText ?? "")
            }
        }
    }

    private func loadFiles() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let items = (try? FileManager.default.contentsOfDirectory(
            at: docs, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
        let inbox = docs.appendingPathComponent("Import", isDirectory: true)
        let incoming = (try? FileManager.default.contentsOfDirectory(
            at: inbox, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles])) ?? []
        files = (items.filter { !isFolder($0) && GameArchive.extensions.contains($0.pathExtension.lowercased()) }
                 + incoming.filter { isFolder($0) || GameArchive.extensions.contains($0.pathExtension.lowercased()) })
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private func sizeText(_ url: URL) -> String {
        if isFolder(url) { return "文件夹" }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    private func startImport(_ url: URL) {
        importFlow.begin(url, store: store, onSuccess: { dismiss() })
    }
}
