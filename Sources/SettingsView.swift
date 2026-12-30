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
                    Picker("画质模式", selection: $settings.profile) {
                        ForEach(MemoryProfile.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    Toggle("自动跳过高内存 Mod", isOn: $settings.skipHeavyMods)
                } header: {
                    Text("性能与内存")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        switch settings.profile {
                        case .original:
                            Text("保留原图与渲染分辨率。内存紧张时减少并发加载，切换场景可能稍慢。")
                        case .balanced:
                            Text("部分大图的显示纹理按比例缩小，最长边目标为 2048 像素。")
                        case .minimum:
                            Text("逐张加载图片和图集，缩短缓存保留时间。部分大图的显示纹理最长边目标为 1024 像素；图集保留原始坐标。")
                        }
                        Text("退出当前游戏并重新进入 RPG Maker MV/MZ 游戏后生效。跳过 Mod 可能影响存档兼容性，建议先备份。")
                    }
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

                Section("RPG Maker 原生引擎") {
                    Text("支持 XP、VX、VX Ace 的 ZIP 游戏包。若游戏需要额外 RTP 素材，请将合法拥有的对应素材目录放入 GameBox 的 RTP/XP、RTP/VX 或 RTP/VX Ace。原生游戏需要 iOS 17 或更新系统，存档位于各游戏自己的目录。每次启动 GameBox 可各运行一次 RGSS 和 Ren’Py；结束后可返回游戏库。重复启动同一原生运行时需要重启，以避免脚本状态残留。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Section("关于") {
                    Text("mkxp-z-apple-mobile, Copyright (C) 2026 Mateo M.")
                        .font(.caption)
                    Link("mkxp-z 原生引擎 · GPLv3 / 源码", destination: URL(string: "https://github.com/mateo-m/mkxp-z-apple-mobile/tree/v42")!)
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
