import SwiftUI

@main
struct GameBoxApp: App {
    @StateObject private var store = GameStore()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(store)
        }
    }
}
