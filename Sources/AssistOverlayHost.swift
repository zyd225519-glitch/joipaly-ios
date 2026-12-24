import SwiftUI
import Foundation

/// Fixed GameBox assist chrome overlaid on any game engine surface.
///
/// The host only needs an `AssistInputSink`. HTML5 engines use `WebController`;
/// native engines can provide their own sink (for example, SDL event injection for
/// Ren'Py). Top-bar buttons, menu, full keyboard, virtual gamepad and per-game
/// settings therefore stay identical across current and future game types.
struct AssistOverlayHost: View {
    @ObservedObject var store: GameStore
    let game: Game
    let controller: any AssistInputSink
    let snapshotController: WebController?
    let isLoaded: Bool
    let onExit: (() -> Void)?
    let onRotate: (() -> Void)?

    @State private var showGameMenu = false
    @State private var showAssistSettings = false
    @State private var showFullKeyboard = false
    @State private var showSnapshotHistory = false
    @State private var snapshots: [AssistSnapshotInfo] = []
    @State private var selectedSnapshot: AssistSnapshotInfo?
    @State private var showLoadConfirmation = false

    private var current: Game {
        store.games.first(where: { $0.id == game.id }) ?? game
    }

    private var supportsSnapshotHistory: Bool {
        snapshotController != nil && (game.engine == "rpgmv" || game.engine == "rpgmz")
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                assistGamepad
                topBar
                fullKeyboardPanel
                gameMenuPanel
                settingsPanel(in: geometry.size)
                snapshotHistoryPanel(in: geometry.size)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .onChange(of: showGameMenu) { _ in controller.releaseAll() }
        .onChange(of: showFullKeyboard) { _ in controller.releaseAll() }
        .onChange(of: showAssistSettings) { _ in controller.releaseAll() }
        .onChange(of: showSnapshotHistory) { _ in controller.releaseAll() }
        .alert("加载快照", isPresented: $showLoadConfirmation) {
            Button("取消", role: .cancel) {}
            Button("加载", role: .destructive) {
                guard let snapshot = selectedSnapshot else { return }
                showSnapshotHistory = false
                snapshotController?.loadSnapshot(id: snapshot.id)
            }
        } message: {
            Text("将重新加载游戏并回到 \(selectedSnapshot.map { snapshotTimeText($0.time) } ?? "所选") 的状态。未保存的进度会丢失；加载后建议使用游戏自身存档，避免覆盖原存档。")
        }
    }

    @ViewBuilder
    private var assistGamepad: some View {
        if isLoaded,
           current.showsAssistGamepad,
           !showAssistSettings,
           !showGameMenu,
           !showFullKeyboard,
           !showSnapshotHistory {
            VirtualGamepadOverlay(controller: controller, game: current)
        }
    }

    private var topBar: some View {
        VStack {
            ZStack {
                HStack {
                    if let onExit {
                        Button(action: onExit) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 28))
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(.white, .black.opacity(0.55))
                                .padding(10)
                        }
                    }
                    Spacer()
                    if isLoaded {
                        HStack(spacing: 0) {
                            Button {
                                showFullKeyboard.toggle()
                                showGameMenu = false
                                showAssistSettings = false
                                showSnapshotHistory = false
                            } label: {
                                topBarIcon("keyboard", active: showFullKeyboard)
                            }
                            Button {
                                showAssistSettings = true
                                showGameMenu = false
                                showFullKeyboard = false
                                showSnapshotHistory = false
                            } label: {
                                topBarIcon("gearshape.fill")
                            }
                        }
                    }
                }

                if isLoaded {
                    HStack(spacing: 0) {
                        Button {
                            showGameMenu.toggle()
                            showFullKeyboard = false
                            showAssistSettings = false
                            showSnapshotHistory = false
                        } label: {
                            Image(systemName: showGameMenu ? "chevron.up.circle.fill" : "chevron.down.circle.fill")
                                .font(.system(size: 26))
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(.white, .black.opacity(0.55))
                                .padding(8)
                        }

                        if supportsSnapshotHistory {
                            Button {
                                openSnapshotHistory()
                            } label: {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 26))
                                    .symbolRenderingMode(.hierarchical)
                                    .foregroundStyle(.white, .black.opacity(0.55))
                                    .padding(8)
                            }
                            .accessibilityLabel("自动快照")
                        }
                    }
                }
            }
            Spacer()
        }
    }

    private func topBarIcon(_ name: String, active: Bool = false) -> some View {
        Image(systemName: name)
            .font(.system(size: 26))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(active ? Color.accentColor : Color.white, Color.black.opacity(0.55))
            .padding(8)
    }

    @ViewBuilder
    private var fullKeyboardPanel: some View {
        if showFullKeyboard {
            VStack {
                Spacer()
                FullKeyboardPanel(controller: controller) {
                    showFullKeyboard = false
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    private var rotateAction: (() -> Void)? {
        guard let onRotate else { return nil }
        return {
            showGameMenu = false
            onRotate()
        }
    }

    private var exitAction: (() -> Void)? {
        guard let onExit else { return nil }
        return {
            showGameMenu = false
            onExit()
        }
    }

    @ViewBuilder
    private var gameMenuPanel: some View {
        if showGameMenu {
            VStack {
                AssistGameMenu(
                    gamepadVisible: current.showsAssistGamepad,
                    onResume: { showGameMenu = false },
                    onFullKeyboard: {
                        showGameMenu = false
                        showFullKeyboard.toggle()
                    },
                    onSettings: {
                        showGameMenu = false
                        showFullKeyboard = false
                        showAssistSettings = true
                    },
                    onToggleGamepad: {
                        let next = !current.showsAssistGamepad
                        store.update(game) { $0.assistGamepad = next }
                        showGameMenu = false
                    },
                    onRotate: rotateAction,
                    onExit: exitAction
                )
                .padding(.top, 58)
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func settingsPanel(in size: CGSize) -> some View {
        if showAssistSettings {
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { showAssistSettings = false }
                AssistSettingsView(store: store, game: game) {
                    showAssistSettings = false
                }
                .frame(width: max(280, min(560, size.width - 32)),
                       height: max(240, min(390, size.height - 32)))
            }
        }
    }

    private func openSnapshotHistory() {
        showGameMenu = false
        showFullKeyboard = false
        showAssistSettings = false
        showSnapshotHistory = true
        refreshSnapshots()
    }

    private func refreshSnapshots() {
        snapshotController?.listSnapshots { list in
            DispatchQueue.main.async { self.snapshots = list }
        }
    }

    private func snapshotTimeText(_ milliseconds: Double) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: milliseconds / 1000.0))
    }

    private func snapshotDetailText(_ snapshot: AssistSnapshotInfo) -> String {
        var parts: [String] = []
        if let mapName = snapshot.mapName, !mapName.isEmpty {
            parts.append(mapName)
        } else if let mapId = snapshot.mapId, mapId > 0 {
            parts.append("地图 \(mapId)")
        }
        if let playtime = snapshot.playtime, !playtime.isEmpty {
            parts.append("游玩 \(playtime)")
        }
        if let size = snapshot.size, size > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        return parts.isEmpty ? "地图快照" : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func snapshotHistoryPanel(in size: CGSize) -> some View {
        if showSnapshotHistory {
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { showSnapshotHistory = false }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 14) {
                        Label("自动快照", systemImage: "clock.arrow.circlepath")
                            .font(.headline)
                            .foregroundColor(.white)
                        Spacer()
                        Button {
                            refreshSnapshots()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(.white.opacity(0.86))
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("刷新快照列表")

                        Button {
                            showSnapshotHistory = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 22))
                                .foregroundColor(.white.opacity(0.86))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭")
                    }

                    if snapshots.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("还没有可用快照")
                                .font(.subheadline)
                                .foregroundColor(.white)
                            Text("进入地图后每 60 秒自动保存一份，最多保留最近 10 份。")
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.66))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 6) {
                                ForEach(snapshots) { snapshot in
                                    HStack(spacing: 10) {
                                        Image(systemName: "clock")
                                            .font(.system(size: 14))
                                            .foregroundColor(.white.opacity(0.7))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(snapshotTimeText(snapshot.time))
                                                .font(.footnote.weight(.semibold))
                                                .foregroundColor(.white)
                                            Text(snapshotDetailText(snapshot))
                                                .font(.caption2)
                                                .foregroundColor(.white.opacity(0.66))
                                        }
                                        Spacer(minLength: 8)
                                        Button {
                                            selectedSnapshot = snapshot
                                            showLoadConfirmation = true
                                        } label: {
                                            Text("读取")
                                                .font(.footnote.weight(.semibold))
                                                .foregroundColor(.white)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(Capsule().fill(Color.white.opacity(0.16)))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 7)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.07)))
                                }
                            }
                        }
                    }

                    Text("每 60 秒保存一次，最多 10 份。读取会先重新加载游戏再恢复此快照；加载后建议使用游戏自身存档，避免覆盖原存档。")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.58))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(width: max(300, min(520, size.width - 32)),
                       height: max(220, min(400, size.height - 32)),
                       alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.86)))
            }
        }
    }
}
