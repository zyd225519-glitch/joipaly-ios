import SwiftUI

/// Central GameBox settings. Add future global options to this page and persist
/// them through `AppSettings`.
struct SettingsView: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Toggle(isOn: $settings.lowMemoryMode) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("低内存安全模式")
                            Text("全局开关 · 下次启动游戏时生效")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                } header: {
                    Text("性能与内存")
                } footer: {
                    Text("开启后对所有 RPG Maker MV/MZ 游戏缩短图片缓存时间；每个带 ModManager 的游戏启动时会分析各 Mod 的脚本体积以及图片、缓存、画布、文件扫描相关代码量，自动跳过评分达到阈值的高内存 Mod，不依赖固定名单。修改在下次启动游戏时生效；Ren'Py 与后续原生引擎会在后续版本接入。")
                }

                Section("存档安全") {
                    Text("WebContent 被系统回收时只重新加载到游戏标题，不会自动读取快照。RPG Maker 游戏进入地图后每 60 秒在本地保存一份快照，最多 10 份；只有你在顶部点历史快照按钮并确认后才会重新加载游戏并恢复。加载后建议使用游戏自身存档。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section("诊断") {
                    NavigationLink(destination: DiagnosticsView(store: store)) {
                        Label("诊断与日志", systemImage: "stethoscope")
                    }
                }

                Section("关于") {
                    HStack {
                        Text("GameBox")
                        Spacer()
                        Text(AppInfo.versionLine)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}
