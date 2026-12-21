import SwiftUI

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
    let isLoaded: Bool
    let onExit: (() -> Void)?
    let onRotate: (() -> Void)?

    @State private var showGameMenu = false
    @State private var showAssistSettings = false
    @State private var showFullKeyboard = false

    private var current: Game {
        store.games.first(where: { $0.id == game.id }) ?? game
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                assistGamepad
                topBar
                fullKeyboardPanel
                gameMenuPanel
                settingsPanel(in: geometry.size)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .onChange(of: showGameMenu) { _ in controller.releaseAll() }
        .onChange(of: showFullKeyboard) { _ in controller.releaseAll() }
        .onChange(of: showAssistSettings) { _ in controller.releaseAll() }
    }

    @ViewBuilder
    private var assistGamepad: some View {
        if isLoaded,
           current.showsAssistGamepad,
           !showAssistSettings,
           !showGameMenu,
           !showFullKeyboard {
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
                            } label: {
                                topBarIcon("keyboard", active: showFullKeyboard)
                            }
                            Button {
                                showAssistSettings = true
                                showGameMenu = false
                                showFullKeyboard = false
                            } label: {
                                topBarIcon("gearshape.fill")
                            }
                        }
                    }
                }

                if isLoaded {
                    Button {
                        showGameMenu.toggle()
                    } label: {
                        Image(systemName: showGameMenu ? "chevron.up.circle.fill" : "chevron.down.circle.fill")
                            .font(.system(size: 26))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.white, .black.opacity(0.55))
                            .padding(8)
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
}
