import Foundation
import Combine

/// Global GameBox settings shared by the library, every player and the web
/// ModManager bridge. Future common options belong here instead of being stored
/// per game.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    static let lowMemoryKey = "gamebox.lowMemoryMode"

    @Published var lowMemoryMode: Bool {
        didSet {
            UserDefaults.standard.set(lowMemoryMode, forKey: Self.lowMemoryKey)
        }
    }

    private init() {
        lowMemoryMode = UserDefaults.standard.bool(forKey: Self.lowMemoryKey)
    }
}

enum AppInfo {
    static var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
    }

    static var build: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "?"
    }

    static var versionLine: String {
        "\(version) (\(build))"
    }
}
