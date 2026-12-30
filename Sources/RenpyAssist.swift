import Foundation
import UIKit
import SwiftUI

/// Native SDL event injection for the Ren'Py player. The assist overlays call the
/// same `AssistInputSink` methods used by the HTML5 WebController, so the UI layer
/// is engine-agnostic.
final class SDLAssistController: AssistInputSink {
    private var held = Set<Int>()

    private let shiftMap: [Character: Character] = [
        "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*",
        "9": "(", "0": ")", "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|", ";": ":",
        "'": "\"", ",": "<", ".": ">", "/": "?", "`": "~"
    ]

    private var shiftHeld: Bool { held.contains(16) || held.contains(20) }
    private var ctrlHeld: Bool { held.contains(17) }
    private var altHeld: Bool { held.contains(18) }

    func keyDown(_ code: Int) {
        guard !held.contains(code) else { return }
        held.insert(code)
        gb_sdl_emit_key(1, Int32(code), shiftHeld ? 1 : 0, ctrlHeld ? 1 : 0, altHeld ? 1 : 0)
    }

    func keyUp(_ code: Int) {
        guard held.contains(code) else { return }
        held.remove(code)
        gb_sdl_emit_key(0, Int32(code), shiftHeld ? 1 : 0, ctrlHeld ? 1 : 0, altHeld ? 1 : 0)
    }

    func tap(_ code: Int) {
        keyDown(code)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.keyUp(code)
        }
    }

    func releaseAll() {
        let keys = held
        held.removeAll()
        for code in keys {
            gb_sdl_emit_key(0, Int32(code), 0, 0, 0)
        }
    }

    func inputAction(_ action: String, text: String) {
        if action == "text" && !text.isEmpty {
            let output = applyShift(text)
            output.withCString { gb_sdl_emit_text($0) }
        }
        // Backspace and Enter are already delivered as keyDown/keyUp events.
    }

    private func applyShift(_ text: String) -> String {
        guard shiftHeld else { return text }
        var output = ""
        for character in text {
            if character.isLowercase {
                output += character.uppercased()
            } else if let mapped = shiftMap[character] {
                output.append(mapped)
            } else {
                output.append(character)
            }
        }
        return output
    }
}

/// Full-screen transparent container that only receives touches on its real
/// controls. Touches in empty areas return nil to UIKit and reach the SDL view
/// underneath.
final class AssistPassThroughContainer: UIView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// Native (UIKit-hosted) overlay used above SDL surfaces. Modal panels reuse the
/// existing SwiftUI components (full keyboard, menu, settings); the persistent
/// gamepad keys are compact child hosting controllers so they do not block the
/// game anywhere outside their own frames.
final class NativeAssistOverlayController: NSObject {
    private let root: UIViewController
    private let store: GameStore
    private let game: Game
    private let input = SDLAssistController()

    private let container = AssistPassThroughContainer()
    private var closeButton: UIButton!
    private var keyboardButton: UIButton!
    private var gearButton: UIButton!
    private var chevronButton: UIButton!

    private var dpadHost: UIHostingController<AnyView>?
    private var keyHosts: [UIHostingController<AnyView>] = []
    private var modalHost: UIHostingController<AnyView>?

    private var currentGame: Game {
        store.games.first(where: { $0.id == game.id }) ?? game
    }

    init(root: UIViewController, store: GameStore, game: Game) {
        self.root = root
        self.store = store
        self.game = game
        super.init()
        setup()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func tearDown() {
        input.releaseAll()
        removeModalOnly()
        removeGamepadHosts()
        container.onLayout = nil
        container.removeFromSuperview()
        NotificationCenter.default.removeObserver(self)
    }

    private func setup() {
        container.frame = root.view.bounds
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.backgroundColor = .clear
        container.isOpaque = false
        container.onLayout = { [weak self] in self?.layoutControls() }
        root.view.addSubview(container)

        closeButton = makeTopButton("xmark.circle.fill", action: #selector(closeTapped))
        keyboardButton = makeTopButton("keyboard", action: #selector(keyboardTapped))
        gearButton = makeTopButton("gearshape.fill", action: #selector(gearTapped))
        chevronButton = makeTopButton("chevron.down.circle.fill", action: #selector(chevronTapped))
        for button in [closeButton!, keyboardButton!, gearButton!, chevronButton!] {
            container.addSubview(button)
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(willResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )

        rebuildGamepad()
        layoutControls()
    }

    private func makeTopButton(_ symbol: String, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        let configuration = UIImage.SymbolConfiguration(pointSize: 24, weight: .regular)
        button.setImage(UIImage(systemName: symbol, withConfiguration: configuration), for: .normal)
        button.tintColor = .white
        button.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        button.addTarget(self, action: action, for: .touchUpInside)
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.7
        button.layer.shadowRadius = 2
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        return button
    }

    @objc private func willResignActive() {
        input.releaseAll()
    }

    @objc private func closeTapped() {
        input.releaseAll()
        gb_native_exit()
    }

    @objc private func keyboardTapped() {
        presentKeyboard()
    }

    @objc private func gearTapped() {
        presentSettings()
    }

    @objc private func chevronTapped() {
        presentMenu()
    }

    private func layoutControls() {
        guard container.bounds.width > 0, container.bounds.height > 0 else { return }
        guard closeButton != nil, keyboardButton != nil, gearButton != nil, chevronButton != nil else { return }
        if modalHost == nil {
            container.superview?.bringSubviewToFront(container)
        }
        let bounds = container.bounds
        let safe = container.safeAreaInsets
        let top = safe.top + 8
        closeButton.frame = CGRect(x: safe.left + 8, y: top, width: 44, height: 44)
        gearButton.frame = CGRect(x: bounds.width - safe.right - 8 - 44, y: top, width: 44, height: 44)
        keyboardButton.frame = CGRect(x: gearButton.frame.minX - 4 - 44, y: top, width: 44, height: 44)
        chevronButton.frame = CGRect(x: (bounds.width - 44) / 2, y: top, width: 44, height: 44)
        layoutGamepad()
    }

    private func layoutGamepad() {
        let bounds = container.bounds
        let safe = container.safeAreaInsets
        let area = CGRect(
            x: safe.left,
            y: safe.top,
            width: max(0, bounds.width - safe.left - safe.right),
            height: max(0, bounds.height - safe.top - safe.bottom)
        )
        guard area.width > 0, area.height > 0 else { return }

        let game = currentGame
        let isPortrait = area.width < area.height
        let positions = isPortrait ? AssistKeyCatalog.portraitPositions : AssistKeyCatalog.defaultPositions
        let dpadPoint = isPortrait ? CGPoint(x: 0.20, y: 0.64) : CGPoint(x: 0.155, y: 0.62)
        let scale = game.assistKeyScale

        if let host = dpadHost {
            let size = 138 * scale
            host.view.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            host.view.center = CGPoint(
                x: area.minX + area.width * dpadPoint.x,
                y: area.minY + area.height * dpadPoint.y
            )
        }

        guard keyHosts.count == 10 else { return }
        for (index, host) in keyHosts.enumerated() {
            let size: CGSize = index >= 4
                ? CGSize(width: 49 * scale, height: 49 * scale)
                : CGSize(width: 64 * scale, height: 30 * scale)
            let point = positions[index]
            host.view.bounds = CGRect(origin: .zero, size: size)
            host.view.center = CGPoint(
                x: area.minX + area.width * point.x,
                y: area.minY + area.height * point.y
            )
        }
    }

    private func removeGamepadHosts() {
        if let host = dpadHost {
            detachGamepadHost(host)
            dpadHost = nil
        }
        for host in keyHosts {
            detachGamepadHost(host)
        }
        keyHosts.removeAll()
    }

    private func detachGamepadHost(_ host: UIHostingController<AnyView>) {
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
    }

    private func addGamepadHost(_ view: AnyView) -> UIHostingController<AnyView> {
        let host = UIHostingController(rootView: view)
        host.view.backgroundColor = .clear
        host.view.isOpaque = false
        root.addChild(host)
        container.insertSubview(host.view, at: 0)
        host.didMove(toParent: root)
        return host
    }

    private func rebuildGamepad() {
        removeGamepadHosts()
        let game = currentGame
        guard game.showsAssistGamepad else { return }

        if game.wantsAssistDPad {
            let host = addGamepadHost(
                AnyView(JoiDPad(controller: input, opacity: game.assistOpacityValue).ignoresSafeArea())
            )
            dpadHost = host
        }

        if game.wantsAssistExtraKeys {
            let keys = game.assistKeyCodeValues
            for index in 0..<10 {
                let code = keys[index]
                let host = addGamepadHost(
                    AnyView(
                        JoiPadKey(
                            label: AssistKeyCatalog.label(for: code),
                            code: code,
                            controller: input,
                            circular: index >= 4,
                            opacity: game.assistOpacityValue,
                            scale: game.assistKeyScale
                        )
                        .ignoresSafeArea()
                    )
                )
                keyHosts.append(host)
            }
        }

        layoutGamepad()
    }

    // MARK: - Modal panels

    private func removeModalOnly() {
        guard let host = modalHost else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        modalHost = nil
    }

    private func dismissModal() {
        removeModalOnly()
        container.isHidden = false
        rebuildGamepad()
        layoutControls()
    }

    private func replaceModal<Content: View>(@ViewBuilder content: () -> Content) {
        removeModalOnly()
        input.releaseAll()
        container.isHidden = true

        let host = UIHostingController(rootView: AnyView(content()))
        host.view.backgroundColor = .clear
        host.view.isOpaque = false
        host.view.frame = root.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.addChild(host)
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        modalHost = host
    }

    private func presentKeyboard() {
        replaceModal {
            ZStack {
                Color.black.opacity(0.22)
                    .ignoresSafeArea()
                    .onTapGesture { [weak self] in self?.dismissModal() }
                VStack {
                    Spacer()
                    FullKeyboardPanel(controller: self.input) { [weak self] in
                        self?.dismissModal()
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
            }
        }
    }

    private func presentMenu() {
        replaceModal {
            ZStack(alignment: .top) {
                Color.black.opacity(0.20)
                    .ignoresSafeArea()
                    .onTapGesture { [weak self] in self?.dismissModal() }
                AssistGameMenu(
                    gamepadVisible: self.currentGame.showsAssistGamepad,
                    onResume: { [weak self] in self?.dismissModal() },
                    onFullKeyboard: { [weak self] in self?.presentKeyboard() },
                    onSettings: { [weak self] in self?.presentSettings() },
                    onToggleGamepad: { [weak self] in
                        guard let self else { return }
                        let next = !self.currentGame.showsAssistGamepad
                        self.store.update(self.game) { $0.assistGamepad = next }
                        self.dismissModal()
                    },
                    onRotate: { [weak self] in self?.rotateScreen() },
                    onExit: { [weak self] in
                        self?.input.releaseAll()
                        gb_native_exit()
                    }
                )
                .padding(.top, 64)
            }
        }
    }

    private func rotateScreen() {
        dismissModal()
        gb_sdl_allow_orientations()
        let scene = root.view.window?.windowScene ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first
        let landscape = scene.map { !$0.interfaceOrientation.isLandscape }
            ?? (root.view.bounds.height > root.view.bounds.width)
        let mask: UIInterfaceOrientationMask = landscape ? .landscape : .portrait
        if #available(iOS 16.0, *), let scene {
            root.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                DebugLog.write("renpy rotate error=\(error)")
            }
        } else {
            let orientation: UIInterfaceOrientation = landscape ? .landscapeRight : .portrait
            UIDevice.current.setValue(orientation.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
        DebugLog.write("renpy rotate requested landscape=\(landscape)")
    }

    private func presentSettings() {
        replaceModal {
            GeometryReader { geometry in
                ZStack {
                    Color.black.opacity(0.45)
                        .ignoresSafeArea()
                        .onTapGesture { [weak self] in self?.dismissModal() }
                    AssistSettingsView(store: self.store, game: self.game) { [weak self] in
                        self?.dismissModal()
                    }
                    .frame(width: max(280, min(560, geometry.size.width - 32)),
                           height: max(240, min(390, geometry.size.height - 32)))
                }
            }
        }
    }
}

/// Finds the SDL window after Ren'Py starts and installs the native assist layer.
/// Called from main.m through the C symbol `gb_install_assist_overlay`.
final class RenpyAssistInstaller {
    static let shared = RenpyAssistInstaller()

    private var attempts = 0
    private var installed = false
    private var generation = 0
    private var store: GameStore?
    private var overlay: NativeAssistOverlayController?

    func start() {
        stop()
        attempts = 0
        attemptInstall(generation: generation)
    }

    func stop() {
        generation += 1
        overlay?.tearDown()
        overlay = nil
        store = nil
        installed = false
    }

    private func attemptInstall(generation expected: Int) {
        if installed || generation != expected { return }
        attempts += 1

        if let root = findRootController(),
           let (store, game) = resolveGame() {
            let overlay = NativeAssistOverlayController(root: root, store: store, game: game)
            self.store = store
            self.overlay = overlay
            installed = true
            DebugLog.write("native assist overlay installed game=\(game.name)")
            return
        }

        if attempts < 80 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.attemptInstall(generation: expected)
            }
        } else {
            DebugLog.write("renpy assist overlay install timed out")
        }
    }

    private func findRootController() -> UIViewController? {
        let sceneWindows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .filter { !$0.isHidden }
        let legacyWindows = UIApplication.shared.windows.filter { !$0.isHidden }
        let all = (sceneWindows + legacyWindows).filter { window in
            guard gb_native_is_embedded() != 0 else { return true }
            guard let root = window.rootViewController else { return false }
            return NSStringFromClass(type(of: root)).lowercased().contains("sdl")
        }
        let window = all.first(where: { $0.isKeyWindow }) ?? all.first
        guard let root = window?.rootViewController, root.view.bounds.width > 0 else {
            return nil
        }
        return root
    }

    private func resolveGame() -> (GameStore, Game)? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if gb_is_rgss_mode() != 0,
           let data = try? Data(contentsOf: docs.appendingPathComponent("rgss_target.json")),
           let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let idText = info["gameID"] as? String, let id = UUID(uuidString: idText) {
            let store = GameStore()
            if let game = store.games.first(where: { $0.id == id && $0.rgssVersion != nil }) {
                return (store, game)
            }
        }
        if gb_is_rgss_mode() != 0 { return nil }
        let targetFile = docs.appendingPathComponent("renpy_target")
        guard let data = try? Data(contentsOf: targetFile),
              let relative = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !relative.isEmpty else {
            return nil
        }

        let targetURL = relative.hasPrefix("/")
            ? URL(fileURLWithPath: relative)
            : docs.appendingPathComponent(relative)
        let targetID = targetURL.lastPathComponent

        let store = GameStore()
        if let game = store.games.first(where: {
            guard $0.engine == "renpy" else { return false }
            return $0.id.uuidString.caseInsensitiveCompare(targetID) == .orderedSame ||
                $0.directory.standardizedFileURL.path == targetURL.standardizedFileURL.path
        }) {
            return (store, game)
        }

        // Legacy embedded games, CI test targets, or a target whose games.json
        // entry is missing still get the fixed assist overlay. Settings updates
        // for this transient fallback are in-memory only.
        guard FileManager.default.fileExists(atPath: targetURL.appendingPathComponent("game").path) else {
            return nil
        }
        let nameText = (try? String(contentsOf: targetURL.appendingPathComponent("name.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (nameText?.isEmpty == false) ? nameText! : targetID
        let transient = Game(
            id: UUID(),
            name: name,
            engine: "renpy",
            directory: targetURL,
            entry: "game/script.rpyc",
            addedAt: Date()
        )
        return (store, transient)
    }
}

@_cdecl("gb_install_assist_overlay")
public func gbInstallAssistOverlay() {
    DispatchQueue.main.async {
        RenpyAssistInstaller.shared.start()
    }
}


@_cdecl("gb_remove_assist_overlay")
public func gbRemoveAssistOverlay() {
    RenpyAssistInstaller.shared.stop()
}
