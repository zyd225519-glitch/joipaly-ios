import SwiftUI
import UIKit
import Foundation

struct DiagnosticsView: View {
    @ObservedObject var store: GameStore
    @ObservedObject private var settings = AppSettings.shared

    @State private var logText = ""
    @State private var logSizeText = ""
    @State private var freeSpaceText = ""
    @State private var shareItems: [Any] = []
    @State private var showingShare = false
    @State private var showingClear = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section("概览") {
                infoRow("版本", AppInfo.versionLine)
                infoRow("设备", "\(UIDevice.current.model) · iOS \(UIDevice.current.systemVersion)")
                infoRow("游戏数量", "\(store.games.count)")
                infoRow("画质模式", settings.profile.title)
                infoRow("自动跳过高内存 Mod", settings.skipHeavyMods ? "已开启" : "已关闭")
                infoRow("日志大小", logSizeText)
                infoRow("可用空间", freeSpaceText)
            }

            Section {
                Button {
                    exportReport()
                } label: {
                    Label("导出诊断报告", systemImage: "square.and.arrow.up")
                }
                Button {
                    exportLog()
                } label: {
                    Label("导出原始日志", systemImage: "doc.text")
                }
                Button(role: .destructive) {
                    showingClear = true
                } label: {
                    Label("清空日志", systemImage: "trash")
                }
            } header: {
                Text("导出")
            } footer: {
                Text("导出内容包含设备信息、游戏摘要和 gamebox-debug.log，用于排查问题。")
            }

            Section("日志预览（最近 200 行）") {
                ScrollView {
                    Text(logText.isEmpty ? "暂无日志" : logText)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 320)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("诊断与日志")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refresh() }
        .refreshable { refresh() }
        .sheet(isPresented: $showingShare) {
            ShareSheet(items: shareItems)
        }
        .alert("清空日志", isPresented: $showingClear) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                DebugLog.clear()
                refresh()
            }
        } message: {
            Text("将清空 gamebox-debug.log，已保存的游戏数据和设置不受影响。")
        }
        .alert("导出失败", isPresented: errorBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }

    private func refresh() {
        logText = DebugLog.recentText(maxLines: 200)
        let size = DebugLog.sizeBytes()
        logSizeText = size > 0 ? ByteCountFormatter.string(fromByteCount: size, countStyle: .file) : "空"
        freeSpaceText = DiagnosticsExporter.freeSpaceText()
    }

    private func exportReport() {
        let report = DiagnosticsExporter.makeReport(store: store, settings: settings)
        writeAndShare(report, name: "GameBox-diagnostics-\(timestamp()).txt")
    }

    private func exportLog() {
        let log = DebugLog.fullText()
        writeAndShare(log.isEmpty ? "(empty)" : log, name: "gamebox-debug-\(timestamp()).log")
    }

    private func writeAndShare(_ text: String, name: String) {
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try text.write(to: url, atomically: true, encoding: .utf8)
            shareItems = [url]
            showingShare = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}

enum DiagnosticsExporter {
    static func makeReport(store: GameStore, settings: AppSettings) -> String {
        var lines: [String] = []
        lines.append("GameBox Diagnostics")
        lines.append("Generated: \(Date())")
        lines.append("App: \(AppInfo.versionLine)")
        lines.append("Device: \(UIDevice.current.model) · \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
        lines.append("Memory profile: \(settings.profile.rawValue), skip heavy mods: \(settings.skipHeavyMods ? "on" : "off")")
        lines.append("Games: \(store.games.count)")
        for game in store.games {
            lines.append("- \(game.name) | engine=\(game.engine) | modCompat=\(game.usesModCompat) | gamepad=\(game.showsAssistGamepad) | entry=\(game.entry)")
        }
        lines.append("Free space: \(freeSpaceText())")
        lines.append("Log size: \(ByteCountFormatter.string(fromByteCount: DebugLog.sizeBytes(), countStyle: .file))")
        lines.append("")
        lines.append("===== gamebox-debug.log =====")
        lines.append(DebugLog.fullText())
        return lines.joined(separator: "\n")
    }

    static func freeSpaceText() -> String {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let values = try? docs.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let available = values.volumeAvailableCapacityForImportantUsage {
            return ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
        }
        return "未知"
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.modalPresentationStyle = .pageSheet
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
