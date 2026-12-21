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
                    Text("开启后对所有 RPG Maker MV/MZ 游戏缩短图片缓存时间；带 ModManager 的游戏加载时会跳过 FastCutIns、ImageReplacer、FastCutIns_ImageReplacerIntegration、CC_Mod、ImagePacks、InfiniteAnimatedCutIns 等高内存 Mod。修改在下次启动游戏时生效；Ren'Py 与后续原生引擎会在后续版本接入。")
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
