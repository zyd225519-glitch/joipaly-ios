import UIKit
import SwiftUI

/// UIKit entry point for GameBox's normal (library/HTML5) mode.
/// The native main.m chooses between this delegate and Ren'Py's SDL launcher.
@objc(GBAppDelegate)
final class GBAppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private let store = GameStore()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let root = LibraryView().environmentObject(store)
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window

        #if DEBUG
        // Debug-only simulator test hook: `--gb-test-import TestRenpy.zip`
        // imports a file from Documents through the same path as the UI picker.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--gb-test-import"), i + 1 < args.count {
            let fileName = args[i + 1]
            let playAfterImport = args.contains("--gb-test-play")
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent(fileName)
            let store = self.store
            Task { @MainActor in
                do {
                    let game = try await store.importArchiveAsync(from: url, displayName: fileName)
                    NSLog("GB_TEST_IMPORT_OK %@ %@ %@", game.name, game.engine, game.directory.path)
                    if playAfterImport, let root = self.window?.rootViewController {
                        let player = UIHostingController(rootView: PlayerView(game: game, store: store))
                        player.modalPresentationStyle = .fullScreen
                        root.present(player, animated: false)
                        NSLog("GB_TEST_PLAY %@", game.name)
                    }
                } catch {
                    NSLog("GB_TEST_IMPORT_FAIL %@", error.localizedDescription)
                }
            }
        }
        #endif

        return true
    }
}
