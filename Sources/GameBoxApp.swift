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
        return true
    }
}
