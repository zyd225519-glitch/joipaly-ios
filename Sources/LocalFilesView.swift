import SwiftUI

/// 列出 GameBox 自己 Documents 目录里的 zip/apk，点一下直接导入。
/// 不经过系统文件选择器，避开 LiveContainer 里 UIDocumentPicker 回调丢失的问题。
struct LocalFilesView: View {
    @EnvironmentObject var store: GameStore
    @Environment(\.dismiss) private var dismiss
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
                        Text("App 的 Documents 里没有 zip / apk")
                            .font(.headline)
                        Text("把游戏压缩包放进 GameBox 的 Documents 目录后，再点开这个页面")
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
                                Image(systemName: "doc.zipper")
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
        files = items.filter {
            let ext = $0.pathExtension.lowercased()
            return ext == "zip" || ext == "apk"
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func sizeText(_ url: URL) -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    private func startImport(_ url: URL) {
        Task {
            do {
                _ = try await store.importArchiveAsync(from: url, displayName: url.lastPathComponent)
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}
