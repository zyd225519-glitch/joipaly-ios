import Foundation
import Combine

enum MemoryProfile: String, CaseIterable {
    case original, balanced, minimum

    var title: String {
        switch self {
        case .original: return "原画"
        case .balanced: return "均衡"
        case .minimum: return "极限省内存"
        }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private static let profileKey = "gamebox.memoryProfile"
    private static let skipKey = "gamebox.skipHeavyMods"

    @Published var profile: MemoryProfile {
        didSet { UserDefaults.standard.set(profile.rawValue, forKey: Self.profileKey) }
    }
    @Published var skipHeavyMods: Bool {
        didSet { UserDefaults.standard.set(skipHeavyMods, forKey: Self.skipKey) }
    }

    private init() {
        let defaults = UserDefaults.standard
        profile = defaults.string(forKey: Self.profileKey).flatMap(MemoryProfile.init(rawValue:)) ?? .original
        skipHeavyMods = (defaults.object(forKey: Self.skipKey) as? Bool)
            ?? defaults.bool(forKey: "gamebox.lowMemoryMode")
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
